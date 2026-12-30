//! Ephemeral 0 MB online scratchpad for Solstice analysis.
//! - Sanitized filenames + create_dir_all before every temp file write.
//! - Raw query-string `range=` surgery that never re-encodes signed YouTube params.
//! - HTTP 200 partial-read budget, HTTP 206 range read, 8 s idle-stall watchdog.
//! - Forced-IPv4 -> dual-stack fallback and range -> bounded direct-stream fallback.
//! - Generation-first cancellation for every in-flight request.

use futures_util::StreamExt;
use reqwest::Client;
use std::fs::File;
use std::io::Write;
use std::net::{IpAddr, Ipv4Addr};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU64, Ordering};
use std::time::Duration;
use tokio::io::AsyncWriteExt;

pub const SCRATCH_DIR_NAME: &str = "solstice_scratch";
const STALL_TIMEOUT_SECS: u64 = 8;
const CONNECT_TIMEOUT_SECS: u64 = 6;
const MAX_DIRECT_DOWNLOAD_BYTES: u64 = 18 * 1024 * 1024;

/// Sanitizes a track identifier so it is safe as a scratch filename.
pub fn sanitize_track_id(raw: &str) -> String {
    let cleaned: String = raw
        .chars()
        .map(|c| if c.is_ascii_alphanumeric() || c == '_' || c == '-' { c } else { '_' })
        .take(80)
        .collect();
    if cleaned.trim_matches('_').is_empty() {
        "track".to_string()
    } else {
        cleaned
    }
}

/// Removes all ephemeral files/folders inside `solstice_scratch/` (never touches siblings).
pub fn sweep_scratch_dir(scratch_dir: &Path) {
    let Ok(entries) = std::fs::read_dir(scratch_dir) else {
        return;
    };
    for entry in entries.flatten() {
        let path = entry.path();
        if path.is_dir() {
            let _ = std::fs::remove_dir_all(&path);
        } else {
            let _ = std::fs::remove_file(&path);
        }
    }
}

/// Strips any existing `range=` query parameter using raw string surgery only.
/// Signed parameters (`sig`, `sparams`, `lsig`, `n`, ...) keep their exact bytes.
pub fn strip_range_param(raw_url: &str) -> String {
    let (base, fragment) = match raw_url.find('#') {
        Some(idx) => (&raw_url[..idx], &raw_url[idx..]),
        None => (raw_url, ""),
    };
    let Some(q_idx) = base.find('?') else {
        return format!("{}{}", base, fragment);
    };
    let (prefix, query) = base.split_at(q_idx + 1);
    let mut kept: Vec<&str> = Vec::new();
    for part in query.split('&') {
        if part.is_empty() {
            continue;
        }
        let is_range = part.len() >= 6 && part[..6].eq_ignore_ascii_case("range=");
        if !is_range {
            kept.push(part);
        }
    }
    if kept.is_empty() {
        format!("{}{}", prefix.trim_end_matches('?'), fragment)
    } else {
        format!("{}{}{}", prefix, kept.join("&"), fragment)
    }
}

/// Appends `&range=start-end` without re-encoding the signed query string.
pub fn append_range_param(clean_raw_url: &str, start: u64, end: u64) -> String {
    let (base, fragment) = match clean_raw_url.find('#') {
        Some(idx) => (&clean_raw_url[..idx], &clean_raw_url[idx..]),
        None => (clean_raw_url, ""),
    };
    let sep = if base.contains('?') { '&' } else { '?' };
    format!("{}{}range={}-{}{}", base, sep, start, end, fragment)
}

fn build_client(force_ipv4: bool) -> Result<Client, String> {
    let mut builder = Client::builder()
        .connect_timeout(Duration::from_secs(CONNECT_TIMEOUT_SECS))
        .timeout(Duration::from_secs(30));
    if force_ipv4 {
        builder = builder.local_address(IpAddr::V4(Ipv4Addr::UNSPECIFIED));
    }
    builder.build().map_err(|e| format!("DOWNLOAD_ERR(client:{})", e.is_connect()))
}

fn check_cancelled(active_gen: &AtomicU64, generation: u64) -> Result<(), String> {
    if active_gen.load(Ordering::SeqCst) != generation {
        Err("CANCELLED".into())
    } else {
        Ok(())
    }
}

fn scratch_file_path(scratch_dir: &Path, track_id: &str, role: &str, generation: u64, is_partial: bool) -> Result<PathBuf, String> {
    std::fs::create_dir_all(scratch_dir).map_err(|_| "SCRATCH_DIR_ERR".to_string())?;
    let safe_id = sanitize_track_id(track_id);
    let safe_role = if role == "outro" { "outro" } else { "intro" };
    let suffix = if is_partial { "part" } else { "bin" };
    Ok(scratch_dir.join(format!("{}_{}_{}.{}", safe_id, safe_role, generation, suffix)))
}

async fn stream_response_to_file(
    resp: reqwest::Response,
    path: &Path,
    max_bytes: u64,
    active_gen: &AtomicU64,
    generation: u64,
) -> Result<u64, String> {
    // Parent dir guard immediately before creating any temp file.
    if let Some(parent) = path.parent() {
        std::fs::create_dir_all(parent).map_err(|_| "SCRATCH_DIR_ERR".to_string())?;
    }
    let mut file = tokio::fs::File::create(path)
        .await
        .map_err(|_| "SCRATCH_WRITE_ERR".to_string())?;
    let mut stream = resp.bytes_stream();
    let mut written = 0u64;
    loop {
        check_cancelled(active_gen, generation)?;
        let next = tokio::time::timeout(Duration::from_secs(STALL_TIMEOUT_SECS), stream.next()).await;
        let chunk = match next {
            Err(_) => {
                let _ = tokio::fs::remove_file(path).await;
                return Err("STALL_TIMEOUT".into());
            }
            Ok(None) => break,
            Ok(Some(Err(_))) => {
                let _ = tokio::fs::remove_file(path).await;
                return Err("DOWNLOAD_ERR(STREAM)".into());
            }
            Ok(Some(Ok(chunk))) => chunk,
        };
        if chunk.is_empty() {
            continue;
        }
        let remaining = max_bytes.saturating_sub(written);
        if remaining == 0 {
            // Bounded budget reached: drop the connection cleanly without waiting for EOF.
            break;
        }
        let take_len = (chunk.len() as u64).min(remaining) as usize;
        if let Err(_) = file.write_all(&chunk[..take_len]).await {
            let _ = tokio::fs::remove_file(path).await;
            return Err("SCRATCH_WRITE_ERR".into());
        }
        written += take_len as u64;
        if written >= max_bytes {
            break;
        }
    }
    let _ = file.flush().await;
    if written == 0 {
        let _ = tokio::fs::remove_file(path).await;
        return Err("DOWNLOAD_ERR(EMPTY)".into());
    }
    Ok(written)
}

async fn try_fetch(
    url: &str,
    force_ipv4: bool,
    path: &Path,
    max_bytes: u64,
    active_gen: &AtomicU64,
    generation: u64,
) -> Result<(u64, u16), String> {
    check_cancelled(active_gen, generation)?;
    let client = build_client(force_ipv4)?;
    let request = client.get(url);
    let send = tokio::time::timeout(Duration::from_secs(STALL_TIMEOUT_SECS + CONNECT_TIMEOUT_SECS), request.send()).await;
    let resp = match send {
        Err(_) => return Err("STALL_TIMEOUT".into()),
        Ok(Err(e)) => {
            let is_timeout = e.is_timeout();
            let is_connect = e.is_connect();
            return Err(format!(
                "DOWNLOAD_ERR({}{})",
                if is_timeout { "timeout:" } else if is_connect { "connect:" } else { "transport:" },
                if force_ipv4 { "ipv4" } else { "dual" }
            ));
        }
        Ok(Ok(resp)) => resp,
    };
    let status = resp.status();
    if status.as_u16() == 400 {
        return Err("DOWNLOAD_ERR(400)".into());
    }
    if !(status.is_success() || status.as_u16() == 206) {
        return Err(format!("DOWNLOAD_ERR({})", status.as_u16()));
    }
    let is_partial = status.as_u16() == 206;
    // HTTP 200 on a range request: stream-read only the bounded budget, never wait for full EOF.
    let budget = if status.as_u16() == 200 {
        max_bytes
    } else {
        max_bytes
    };
    let bytes = stream_response_to_file(resp, path, budget, active_gen, generation).await?;
    if bytes < 512 {
        let _ = tokio::fs::remove_file(path).await;
        return Err("DOWNLOAD_ERR(TINY)".into());
    }
    Ok((bytes, if is_partial { 206 } else { 200 }))
}

pub struct ScratchFetchOutcome {
    pub path: PathBuf,
    pub bytes: u64,
    pub http_status: u16,
    pub used_range: bool,
}

/// Fetches a bounded audio window into `solstice_scratch/` for `track_id`.
/// `range` is `Some((start_byte, end_byte))` for segmented streams, or `None` for direct bounded download.
pub async fn fetch_to_scratch(
    scratch_dir: &Path,
    track_id: &str,
    role: &str,
    url: &str,
    generation: u64,
    active_gen: &AtomicU64,
    range: Option<(u64, u64)>,
) -> Result<ScratchFetchOutcome, String> {
    check_cancelled(active_gen, generation)?;
    let request_url = match range {
        Some((start, end)) => append_range_param(&strip_range_param(url), start, end),
        None => strip_range_param(url),
    };
    let budget = match range {
        Some((start, end)) => end.saturating_sub(start).saturating_add(4096),
        None => MAX_DIRECT_DOWNLOAD_BYTES,
    };

    // Attempt 1: forced IPv4. If it fails with zero status / transport error, fall back to dual-stack.
    let path_v4 = scratch_file_path(scratch_dir, track_id, role, generation, range.is_some())?;
    let mut last_err: Option<String>;
    match try_fetch(&request_url, true, &path_v4, budget, active_gen, generation).await {
        Ok((bytes, status)) => {
            return Ok(ScratchFetchOutcome {
                path: path_v4,
                bytes,
                http_status: status,
                used_range: range.is_some(),
            });
        }
        Err(e) if e == "CANCELLED" => return Err(e),
        Err(e) => {
            let _ = e;
            let _ = std::fs::remove_file(&path_v4);
        }
    }

    // Attempt 2: dual-stack HTTP fallback (handles IPv6-only hotspots and TLS/transport quirks).
    let path_dual = scratch_file_path(scratch_dir, track_id, role, generation, range.is_some())?;
    match try_fetch(&request_url, false, &path_dual, budget, active_gen, generation).await {
        Ok((bytes, status)) => {
            return Ok(ScratchFetchOutcome {
                path: path_dual,
                bytes,
                http_status: status,
                used_range: range.is_some(),
            });
        }
        Err(e) if e == "CANCELLED" => return Err(e),
        Err(e) => {
            let _ = std::fs::remove_file(&path_dual);
            last_err = Some(e);
        }
    }

    // Attempt 3: if a range download failed (transport / HTTP 400 / tiny body), fall back to bounded direct download.
    if range.is_some() {
        let direct_url = strip_range_param(url);
        let path_direct = scratch_file_path(scratch_dir, track_id, role, generation, false)?;
        for force_ipv4 in [true, false] {
            if let Err(e) = check_cancelled(active_gen, generation) {
                return Err(e);
            }
            match try_fetch(&direct_url, force_ipv4, &path_direct, MAX_DIRECT_DOWNLOAD_BYTES, active_gen, generation).await {
                Ok((bytes, status)) => {
                    return Ok(ScratchFetchOutcome {
                        path: path_direct,
                        bytes,
                        http_status: status,
                        used_range: false,
                    });
                }
                Err(e) if e == "CANCELLED" => return Err(e),
                Err(e) => {
                    let _ = std::fs::remove_file(&path_direct);
                    last_err = Some(e);
                }
            }
        }
    }

    Err(last_err.unwrap_or_else(|| "DOWNLOAD_ERR(UNKNOWN)".into()))
}

/// Writes a bounded byte slice into `solstice_scratch/` (used for local vault decryption buffers if needed).
#[allow(dead_code)]
pub fn write_scratch_bytes(scratch_dir: &Path, track_id: &str, role: &str, generation: u64, data: &[u8]) -> Result<PathBuf, String> {
    let path = scratch_file_path(scratch_dir, track_id, role, generation, false)?;
    let mut f = File::create(&path).map_err(|_| "SCRATCH_WRITE_ERR".to_string())?;
    f.write_all(data).map_err(|_| "SCRATCH_WRITE_ERR".to_string())?;
    Ok(path)
}

#[cfg(test)]
mod tests {
    use super::*;
    use tokio::io::{AsyncReadExt, AsyncWriteExt};

    fn unique_dir(tag: &str) -> PathBuf {
        std::env::temp_dir().join(format!(
            "melo_solstice_scratch_{}_{}",
            tag,
            std::time::SystemTime::now()
                .duration_since(std::time::UNIX_EPOCH)
                .unwrap()
                .as_nanos()
        ))
    }

    #[test]
    fn sanitize_track_id_keeps_only_safe_ascii_chars() {
        assert_eq!(sanitize_track_id("yt:abc/../def?x=1"), "yt_abc____def_x_1");
        assert_eq!(sanitize_track_id("safe-id_123"), "safe-id_123");
        assert_eq!(sanitize_track_id("!!!"), "track");
        assert_eq!(sanitize_track_id(""), "track");
    }

    #[test]
    fn signed_query_range_surgery_preserves_exact_bytes() {
        let signed = "https://rr1---sn.googlevideo.com/videoplayback?sig=abc%2Cdef%3D&sparams=expire%2Cip&lsig=AX%3D%3D&n=xyz_1&range=0-99&clen=2500000#frag";
        let stripped = strip_range_param(signed);
        assert!(stripped.contains("sig=abc%2Cdef%3D&sparams=expire%2Cip&lsig=AX%3D%3D&n=xyz_1"));
        assert!(stripped.contains("clen=2500000#frag"));
        assert!(!stripped.contains("range="));
        let with_range = append_range_param(&stripped, 1_048_576, 1_064_959);
        assert!(with_range.contains("sig=abc%2Cdef%3D&sparams=expire%2Cip&lsig=AX%3D%3D&n=xyz_1"));
        assert!(with_range.ends_with("&range=1048576-1064959#frag"));
    }

    #[test]
    fn scratch_write_creates_missing_parent_directories() {
        let dir = unique_dir("parent").join("nested").join("solstice_scratch");
        assert!(!dir.exists());
        let path = write_scratch_bytes(&dir, "track:one/two", "intro", 9, b"abc").unwrap();
        assert!(path.exists());
        assert_eq!(std::fs::read(&path).unwrap(), b"abc");
        let _ = std::fs::remove_dir_all(dir.parent().unwrap().parent().unwrap());
    }

    #[tokio::test]
    async fn http_200_partial_read_is_bounded_to_budget_without_waiting_for_eof() {
        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let addr = listener.local_addr().unwrap();
        let server = tokio::spawn(async move {
            let (mut sock, _) = listener.accept().await.unwrap();
            let mut buf = [0u8; 1024];
            let _ = sock.read(&mut buf).await;
            let body = vec![b'A'; 4096];
            let header = format!(
                "HTTP/1.1 200 OK\r\nContent-Length: {}\r\nConnection: close\r\n\r\n",
                body.len()
            );
            let _ = sock.write_all(header.as_bytes()).await;
            let _ = sock.write_all(&body).await;
            tokio::time::sleep(Duration::from_millis(600)).await;
        });

        let client = reqwest::Client::new();
        let resp = client
            .get(format!("http://{}/audio", addr))
            .send()
            .await
            .unwrap();
        assert_eq!(resp.status().as_u16(), 200);

        let dir = unique_dir("http200");
        let path = dir.join("bounded.bin");
        let active_gen = AtomicU64::new(7);
        let started = std::time::Instant::now();
        let bytes = stream_response_to_file(resp, &path, 256, &active_gen, 7)
            .await
            .unwrap();
        assert_eq!(bytes, 256);
        assert_eq!(std::fs::metadata(&path).unwrap().len(), 256);
        assert!(started.elapsed() < Duration::from_millis(500));
        let _ = std::fs::remove_dir_all(&dir);
        server.abort();
    }

    #[tokio::test]
    async fn cancelled_generation_aborts_stream_immediately() {
        let dir = unique_dir("cancel");
        let path = dir.join("cancel.bin");
        let active_gen = AtomicU64::new(11);
        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let addr = listener.local_addr().unwrap();
        let server = tokio::spawn(async move {
            let (mut sock, _) = listener.accept().await.unwrap();
            let mut buf = [0u8; 1024];
            let _ = sock.read(&mut buf).await;
            let header = "HTTP/1.1 206 Partial Content\r\nContent-Length: 2048\r\nConnection: close\r\n\r\n";
            let _ = sock.write_all(header.as_bytes()).await;
            tokio::time::sleep(Duration::from_millis(400)).await;
        });
        let client = reqwest::Client::new();
        let resp = client
            .get(format!("http://{}/audio", addr))
            .send()
            .await
            .unwrap();
        let err = stream_response_to_file(resp, &path, 1024, &active_gen, 12)
            .await
            .unwrap_err();
        assert_eq!(err, "CANCELLED");
        let _ = std::fs::remove_dir_all(&dir);
        server.abort();
    }
}
