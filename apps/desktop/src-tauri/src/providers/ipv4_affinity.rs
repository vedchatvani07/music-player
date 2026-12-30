use std::collections::HashMap;
use std::hash::{Hash, Hasher};
use std::net::{IpAddr, Ipv4Addr, UdpSocket};
use std::sync::OnceLock;
use std::time::{Duration, Instant};
use tokio::sync::RwLock;

const MAX_NETWORK_SIGNATURES: usize = 16;
const AFFINITY_TTL: Duration = Duration::from_secs(30 * 60);

#[derive(Clone, Debug)]
struct NetworkAffinityEntry {
    prefer_ipv4: bool,
    recorded_at: Instant,
    last_used_at: Instant,
}

static AFFINITY_MAP: OnceLock<RwLock<HashMap<String, NetworkAffinityEntry>>> = OnceLock::new();
static DUAL_STACK_CLIENT: OnceLock<reqwest::Client> = OnceLock::new();
static IPV4_CLIENT: OnceLock<reqwest::Client> = OnceLock::new();

fn affinity_store() -> &'static RwLock<HashMap<String, NetworkAffinityEntry>> {
    AFFINITY_MAP.get_or_init(|| RwLock::new(HashMap::with_capacity(MAX_NETWORK_SIGNATURES)))
}

pub fn get_dual_stack_client() -> &'static reqwest::Client {
    DUAL_STACK_CLIENT.get_or_init(|| {
        reqwest::Client::builder()
            .connect_timeout(Duration::from_millis(3500))
            .timeout(Duration::from_secs(6))
            .tcp_keepalive(Duration::from_secs(45))
            .no_gzip()
            .no_brotli()
            .no_deflate()
            .build()
            .unwrap_or_else(|_| reqwest::Client::new())
    })
}

pub fn get_ipv4_client() -> &'static reqwest::Client {
    IPV4_CLIENT.get_or_init(|| {
        reqwest::Client::builder()
            .local_address(IpAddr::V4(Ipv4Addr::UNSPECIFIED))
            .connect_timeout(Duration::from_millis(3500))
            .timeout(Duration::from_secs(6))
            .tcp_keepalive(Duration::from_secs(45))
            .no_gzip()
            .no_brotli()
            .no_deflate()
            .build()
            .unwrap_or_else(|_| reqwest::Client::new())
    })
}

/// Computes a fast (<1ms), non-blocking signature identifying the active local network
/// interface / default route without spawning any OS subprocesses.
pub fn detect_network_signature() -> String {
    let mut v4_ip = String::new();
    if let Ok(sock) = UdpSocket::bind("0.0.0.0:0") {
        if sock.connect("8.8.8.8:80").is_ok() {
            if let Ok(addr) = sock.local_addr() {
                v4_ip = addr.ip().to_string();
            }
        }
    }

    let mut v6_prefix = String::new();
    if let Ok(sock) = UdpSocket::bind("[::]:0") {
        if sock.connect("[2001:4860:4860::8888]:80").is_ok() {
            if let Ok(addr) = sock.local_addr() {
                if let IpAddr::V6(ip6) = addr.ip() {
                    let segs = ip6.segments();
                    v6_prefix = format!("{:x}:{:x}:{:x}:{:x}", segs[0], segs[1], segs[2], segs[3]);
                }
            }
        }
    }

    let raw = format!("v4={};v6={}", v4_ip, v6_prefix);
    let mut hasher = std::collections::hash_map::DefaultHasher::new();
    raw.hash(&mut hasher);
    format!("net-{:016x}", hasher.finish())
}

pub async fn should_prefer_ipv4(signature: &str) -> bool {
    let store = affinity_store();
    let mut map = store.write().await;
    if let Some(entry) = map.get_mut(signature) {
        if entry.recorded_at.elapsed() < AFFINITY_TTL {
            entry.last_used_at = Instant::now();
            return entry.prefer_ipv4;
        }
        map.remove(signature);
    }
    false
}

pub async fn record_ipv4_affinity(signature: &str) {
    let store = affinity_store();
    let mut map = store.write().await;
    let now = Instant::now();

    map.retain(|_, v| v.recorded_at.elapsed() < AFFINITY_TTL);
    while map.len() >= MAX_NETWORK_SIGNATURES && !map.contains_key(signature) {
        if let Some(oldest_key) = map
            .iter()
            .min_by_key(|(_, v)| v.last_used_at)
            .map(|(k, _)| k.clone())
        {
            map.remove(&oldest_key);
        } else {
            break;
        }
    }

    map.insert(
        signature.to_string(),
        NetworkAffinityEntry {
            prefer_ipv4: true,
            recorded_at: now,
            last_used_at: now,
        },
    );
}

pub async fn clear_ipv4_affinity(signature: &str) {
    let store = affinity_store();
    let mut map = store.write().await;
    map.remove(signature);
}

pub async fn clear_all_affinity() {
    let store = affinity_store();
    let mut map = store.write().await;
    map.clear();
}

pub fn is_auth_block_status(status: u16) -> bool {
    status == 403 || status == 404 || status == 410
}

#[derive(Debug)]
pub struct AffinityProbeResponse {
    pub response: reqwest::Response,
    pub used_ipv4: bool,
}

/// Executes an HTTP request factory with per-network IPv4 affinity + anti-dead-end failover:
/// - If network currently prefers IPv4, starts on IPv4; if IPv4 fails locally with a transport/
///   socket error (no HTTP response, e.g. IPv6-only hotspot), IMMEDIATELY clears affinity and
///   retries on dual-stack HTTP.
/// - If dual-stack fails with HTTP 403/404/410, retries over IPv4 and remembers affinity for 30 min.
pub async fn send_with_ipv4_affinity<F>(
    build_req: F,
) -> Result<AffinityProbeResponse, reqwest::Error>
where
    F: Fn(&reqwest::Client) -> reqwest::RequestBuilder,
{
    let sig = detect_network_signature();
    let prefer_v4 = should_prefer_ipv4(&sig).await;

    if prefer_v4 {
        match build_req(get_ipv4_client()).send().await {
            Ok(resp) => {
                return Ok(AffinityProbeResponse {
                    response: resp,
                    used_ipv4: true,
                });
            }
            Err(_) => {
                // Critical anti-dead-end rule: forced IPv4 hit a local transport error
                // (e.g. IPv6-only hotspot). Clear affinity immediately and retry dual-stack.
                clear_ipv4_affinity(&sig).await;
                let resp = build_req(get_dual_stack_client()).send().await?;
                return Ok(AffinityProbeResponse {
                    response: resp,
                    used_ipv4: false,
                });
            }
        }
    }

    let first = build_req(get_dual_stack_client()).send().await;
    match first {
        Ok(resp) => {
            let st = resp.status().as_u16();
            if is_auth_block_status(st) {
                match build_req(get_ipv4_client()).send().await {
                    Ok(v4_resp) => {
                        let v4_st = v4_resp.status().as_u16();
                        if v4_st == 200 || v4_st == 206 {
                            record_ipv4_affinity(&sig).await;
                        }
                        return Ok(AffinityProbeResponse {
                            response: v4_resp,
                            used_ipv4: true,
                        });
                    }
                    Err(_) => {
                        clear_ipv4_affinity(&sig).await;
                        return Ok(AffinityProbeResponse {
                            response: resp,
                            used_ipv4: false,
                        });
                    }
                }
            }
            Ok(AffinityProbeResponse {
                response: resp,
                used_ipv4: false,
            })
        }
        Err(dual_err) => {
            // Try IPv4 once if dual-stack socket failed; if IPv4 also errors locally, ensure no affinity stays pinned.
            match build_req(get_ipv4_client()).send().await {
                Ok(v4_resp) => {
                    let v4_st = v4_resp.status().as_u16();
                    if v4_st == 200 || v4_st == 206 {
                        record_ipv4_affinity(&sig).await;
                    }
                    Ok(AffinityProbeResponse {
                        response: v4_resp,
                        used_ipv4: true,
                    })
                }
                Err(_) => {
                    clear_ipv4_affinity(&sig).await;
                    Err(dual_err)
                }
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    static TEST_LOCK: std::sync::Mutex<()> = std::sync::Mutex::new(());

    #[tokio::test]
    async fn affinity_map_is_capped_at_16_and_expires_after_30_minutes() {
        let _guard = TEST_LOCK.lock().unwrap_or_else(|e| e.into_inner());
        clear_all_affinity().await;
        for i in 0..20 {
            record_ipv4_affinity(&format!("net-test-{}", i)).await;
        }
        {
            let store = affinity_store();
            let map = store.read().await;
            assert_eq!(map.len(), MAX_NETWORK_SIGNATURES);
        }
        let sig = "net-test-19";
        assert!(should_prefer_ipv4(sig).await);
        {
            let store = affinity_store();
            let mut map = store.write().await;
            if let Some(entry) = map.get_mut(sig) {
                entry.recorded_at = Instant::now() - AFFINITY_TTL - Duration::from_secs(1);
            }
        }
        assert!(!should_prefer_ipv4(sig).await);
        {
            let store = affinity_store();
            let map = store.read().await;
            assert!(!map.contains_key(sig));
        }
        clear_all_affinity().await;
    }

    #[tokio::test]
    async fn local_ipv4_transport_failure_clears_affinity_and_falls_back_to_dual_stack() {
        let _guard = TEST_LOCK.lock().unwrap_or_else(|e| e.into_inner());
        clear_all_affinity().await;
        let sig = detect_network_signature();
        record_ipv4_affinity(&sig).await;
        assert!(should_prefer_ipv4(&sig).await);

        let outcome = send_with_ipv4_affinity(|client| client.get("http://127.0.0.1:1/never"))
            .await;
        assert!(outcome.is_err());
        assert!(!should_prefer_ipv4(&sig).await);
        clear_all_affinity().await;
    }
}
