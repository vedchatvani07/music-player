use std::collections::HashMap;
use std::hash::{BuildHasher, Hasher};
use std::sync::atomic::{AtomicU16, AtomicU64, Ordering};
use std::sync::{OnceLock, RwLock};
use std::time::{Duration, Instant};
use tokio::io::{AsyncReadExt, AsyncWriteExt};
use tokio::net::{TcpListener, TcpStream};

#[derive(Clone, Debug)]
pub struct StreamTarget {
    pub url: String,
    pub headers: HashMap<String, String>,
    pub created_at: Instant,
}

static PROXY_PORT: AtomicU16 = AtomicU16::new(0);
static SESSION_TOKEN: OnceLock<String> = OnceLock::new();
static TARGET_MAP: OnceLock<RwLock<HashMap<String, StreamTarget>>> = OnceLock::new();
static STREAM_ID_COUNTER: AtomicU64 = AtomicU64::new(1);

fn get_target_map() -> &'static RwLock<HashMap<String, StreamTarget>> {
    TARGET_MAP.get_or_init(|| RwLock::new(HashMap::with_capacity(128)))
}

fn parse_range_bounds(range: &str) -> Option<(u64, Option<u64>)> {
    let spec = range.trim().strip_prefix("bytes=")?;
    let (s_str, e_str) = spec.split_once('-')?;
    let start = s_str.trim().parse::<u64>().ok()?;
    let end = if e_str.trim().is_empty() {
        None
    } else {
        e_str.trim().parse::<u64>().ok()
    };
    Some((start, end))
}

pub fn get_session_token() -> &'static str {
    SESSION_TOKEN.get_or_init(|| {
        let bh = std::collections::hash_map::RandomState::new();
        let mut h1 = bh.build_hasher();
        let mut h2 = bh.build_hasher();
        h1.write_u128(Instant::now().elapsed().as_nanos());
        h1.write_usize(std::process::id() as usize);
        h2.write_u64(STREAM_ID_COUNTER.fetch_add(1, Ordering::Relaxed));
        h2.write_u128(
            std::time::SystemTime::now()
                .duration_since(std::time::UNIX_EPOCH)
                .unwrap_or_default()
                .as_nanos(),
        );
        format!("{:016x}{:016x}", h1.finish(), h2.finish())
    })
}

pub fn get_proxy_port() -> u16 {
    PROXY_PORT.load(Ordering::SeqCst)
}

pub fn register_stream_target(
    upstream_url: &str,
    headers: HashMap<String, String>,
) -> String {
    let port = get_proxy_port();
    let token = get_session_token();

    // Check if identical target already exists and is fresh (< 2 hours old)
    if let Ok(map) = get_target_map().read() {
        for (id, target) in map.iter() {
            if target.url == upstream_url && target.created_at.elapsed() < Duration::from_secs(7200) {
                return format!("http://127.0.0.1:{}/stream?id={}&token={}", port, id, token);
            }
        }
    }

    let id = format!(
        "{:x}{:x}",
        std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .unwrap_or_default()
            .as_millis(),
        STREAM_ID_COUNTER.fetch_add(1, Ordering::Relaxed)
    );

    if let Ok(mut map) = get_target_map().write() {
        // Evict targets older than 2 hours if capacity exceeds 64
        if map.len() >= 64 {
            let two_hours = Duration::from_secs(7200);
            map.retain(|_, v| v.created_at.elapsed() < two_hours);
        }
        map.insert(
            id.clone(),
            StreamTarget {
                url: upstream_url.to_string(),
                headers,
                created_at: Instant::now(),
            },
        );
    }

    format!("http://127.0.0.1:{}/stream?id={}&token={}", port, id, token)
}

pub fn get_or_create_stream_url(upstream_url: &str) -> String {
    if upstream_url.starts_with("http://127.0.0.1")
        || upstream_url.starts_with("http://localhost")
        || upstream_url.starts_with("asset:")
        || upstream_url.starts_with("blob:")
    {
        return upstream_url.to_string();
    }
    register_stream_target(upstream_url, HashMap::new())
}

pub async fn start_streaming_proxy() -> Result<u16, Box<dyn std::error::Error + Send + Sync>> {
    let listener = TcpListener::bind("127.0.0.1:0").await?;
    let local_addr = listener.local_addr()?;
    let port = local_addr.port();
    PROXY_PORT.store(port, Ordering::SeqCst);
    let _ = get_session_token(); // Ensure session token is initialized

    eprintln!(
        "[STREAM_PROXY] Native Loopback Streaming HTTP Proxy bound to 127.0.0.1:{} (token initialized)",
        port
    );

    tauri::async_runtime::spawn(async move {
        loop {
            match listener.accept().await {
                Ok((socket, _)) => {
                    tokio::spawn(async move {
                        if let Err(e) = handle_connection(socket).await {
                            // Connection errors (e.g. client disconnect / seek) are normal in media streaming
                            let _ = e;
                        }
                    });
                }
                Err(e) => {
                    eprintln!("[STREAM_PROXY] Accept error: {}", e);
                    tokio::time::sleep(Duration::from_millis(50)).await;
                }
            }
        }
    });

    Ok(port)
}

async fn handle_connection(mut socket: TcpStream) -> Result<(), Box<dyn std::error::Error + Send + Sync>> {
    let mut buf = [0u8; 4096];
    let n = socket.read(&mut buf).await?;
    if n == 0 {
        return Ok(());
    }

    let req_str = String::from_utf8_lossy(&buf[..n]);
    let mut lines = req_str.lines();
    let req_line = match lines.next() {
        Some(l) => l,
        None => return Ok(()),
    };

    let parts: Vec<&str> = req_line.split_whitespace().collect();
    if parts.len() < 2 {
        return Ok(());
    }

    let method = parts[0];
    let uri = parts[1];

    // Handle OPTIONS preflight
    if method == "OPTIONS" {
        let resp = "HTTP/1.1 204 No Content\r\n\
Access-Control-Allow-Origin: *\r\n\
Access-Control-Allow-Methods: GET, HEAD, OPTIONS\r\n\
Access-Control-Allow-Headers: Range, Content-Type, Accept\r\n\
Access-Control-Expose-Headers: Content-Range, Content-Length, Accept-Ranges\r\n\
Connection: close\r\n\r\n";
        socket.write_all(resp.as_bytes()).await?;
        return Ok(());
    }

    if method != "GET" && method != "HEAD" {
        let resp = "HTTP/1.1 405 Method Not Allowed\r\nContent-Length: 0\r\nConnection: close\r\n\r\n";
        socket.write_all(resp.as_bytes()).await?;
        return Ok(());
    }

    // Parse path and query parameters
    let (path, query) = match uri.find('?') {
        Some(idx) => (&uri[..idx], &uri[idx + 1..]),
        None => (uri, ""),
    };

    if path != "/stream" {
        let resp = "HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n";
        socket.write_all(resp.as_bytes()).await?;
        return Ok(());
    }

    let mut stream_id = "";
    let mut req_token = "";
    for param in query.split('&') {
        let mut kv = param.splitn(2, '=');
        let k = kv.next().unwrap_or("");
        let v = kv.next().unwrap_or("");
        if k == "id" {
            stream_id = v;
        } else if k == "token" {
            req_token = v;
        }
    }

    // Verify session token
    if req_token.is_empty() || req_token != get_session_token() {
        let resp = "HTTP/1.1 403 Forbidden\r\nAccess-Control-Allow-Origin: *\r\nContent-Length: 0\r\nConnection: close\r\n\r\n";
        socket.write_all(resp.as_bytes()).await?;
        return Ok(());
    }

    // Extract incoming Range header
    let mut range_header: Option<String> = None;
    for line in lines {
        if line.is_empty() {
            break;
        }
        if let Some(val) = line.strip_prefix("Range: ").or_else(|| line.strip_prefix("range: ")) {
            range_header = Some(val.trim().to_string());
        }
    }

    // Lookup stream target
    let target = {
        if let Ok(map) = get_target_map().read() {
            map.get(stream_id).cloned()
        } else {
            None
        }
    };

    let target = match target {
        Some(t) => t,
        None => {
            let resp = "HTTP/1.1 404 Not Found\r\nAccess-Control-Allow-Origin: *\r\nContent-Length: 0\r\nConnection: close\r\n\r\n";
            socket.write_all(resp.as_bytes()).await?;
            return Ok(());
        }
    };

    // Forward request upstream using IPv4 per-network affinity + dual-stack anti-dead-end failover
    let mut upstream_res = None;
    let mut last_err = None;
    let range_bounds = range_header.as_deref().and_then(parse_range_bounds);

    for attempt in 1..=2 {
        if attempt > 1 {
            tokio::time::sleep(Duration::from_millis(150)).await;
        }

        // On retry for googlevideo URLs with explicit closed range, use raw query surgery
        let use_raw_range = attempt == 2
            && target.url.contains("googlevideo.com")
            && matches!(range_bounds, Some((_, Some(_))));

        let effective_url = if use_raw_range {
            if let Some((start, Some(end))) = range_bounds {
                crate::providers::youtube::with_raw_range_query(&target.url, start, end)
            } else {
                target.url.clone()
            }
        } else {
            target.url.clone()
        };

        let send_res = crate::providers::ipv4_affinity::send_with_ipv4_affinity(|client| {
            let mut req = client.get(&effective_url).timeout(Duration::from_secs(30));

            if !target.headers.is_empty() {
                for (k, v) in &target.headers {
                    let lower = k.to_lowercase();
                    if lower == "origin" || lower == "referer" {
                        continue;
                    }
                    if let (Ok(hn), Ok(hv)) = (
                        reqwest::header::HeaderName::from_bytes(k.as_bytes()),
                        reqwest::header::HeaderValue::from_str(v),
                    ) {
                        req = req.header(hn, hv);
                    }
                }
            } else {
                req = req.header(
                    reqwest::header::USER_AGENT,
                    "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/130.0.0.0 Safari/537.36",
                );
            }

            req = req.header(reqwest::header::ACCEPT, "*/*");

            if !use_raw_range {
                if let Some(ref r) = range_header {
                    if let Ok(hv) = reqwest::header::HeaderValue::from_str(r) {
                        req = req.header(reqwest::header::RANGE, hv);
                    }
                }
            }
            req
        })
        .await;

        match send_res {
            Ok(wrapped) => {
                let resp = wrapped.response;
                let st = resp.status();
                if st.is_success() || st == reqwest::StatusCode::PARTIAL_CONTENT {
                    upstream_res = Some(resp);
                    break;
                } else if st == reqwest::StatusCode::FORBIDDEN || st == reqwest::StatusCode::TOO_MANY_REQUESTS {
                    last_err = Some(format!("Upstream HTTP {}", st));
                    if attempt == 2 {
                        break;
                    }
                } else {
                    last_err = Some(format!("Upstream HTTP {}", st));
                }
            }
            Err(e) => {
                last_err = Some(format!("Upstream error: {}", e));
            }
        }
    }

    let mut upstream = match upstream_res {
        Some(u) => u,
        None => {
            let err_body = last_err.unwrap_or_else(|| "Upstream request failed".to_string());
            let resp = format!(
                "HTTP/1.1 502 Bad Gateway\r\nAccess-Control-Allow-Origin: *\r\nContent-Type: text/plain\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{}",
                err_body.len(),
                err_body
            );
            socket.write_all(resp.as_bytes()).await?;
            return Ok(());
        }
    };

    let status = upstream.status();
    let content_type = upstream
        .headers()
        .get(reqwest::header::CONTENT_TYPE)
        .and_then(|v| v.to_str().ok())
        .unwrap_or("audio/mp4");
    let content_length = upstream
        .headers()
        .get(reqwest::header::CONTENT_LENGTH)
        .and_then(|v| v.to_str().ok());
    let content_range = upstream
        .headers()
        .get(reqwest::header::CONTENT_RANGE)
        .and_then(|v| v.to_str().ok());

    let mut header_resp = format!(
        "HTTP/1.1 {}\r\n\
Access-Control-Allow-Origin: *\r\n\
Access-Control-Allow-Methods: GET, HEAD, OPTIONS\r\n\
Access-Control-Allow-Headers: Range, Content-Type, Accept\r\n\
Access-Control-Expose-Headers: Content-Range, Content-Length, Accept-Ranges\r\n\
Accept-Ranges: bytes\r\n\
Content-Type: {}\r\n",
        if status == reqwest::StatusCode::PARTIAL_CONTENT {
            "206 Partial Content"
        } else {
            "200 OK"
        },
        content_type
    );

    if let Some(cl) = content_length {
        header_resp.push_str(&format!("Content-Length: {}\r\n", cl));
    }
    if let Some(cr) = content_range {
        header_resp.push_str(&format!("Content-Range: {}\r\n", cr));
    }
    header_resp.push_str("Connection: close\r\n\r\n");

    // Write HTTP response headers to socket
    socket.write_all(header_resp.as_bytes()).await?;

    if method == "HEAD" {
        return Ok(());
    }

    // Stream body chunk-by-chunk directly into socket (Zero RAM buffering)
    while let Ok(Some(chunk)) = upstream.chunk().await {
        if socket.write_all(&chunk).await.is_err() {
            // Client closed socket or seeked to new position
            break;
        }
    }

    let _ = socket.flush().await;
    Ok(())
}
