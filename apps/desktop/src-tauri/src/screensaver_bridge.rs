use serde::{Deserialize, Serialize};
use std::sync::{Arc, OnceLock, RwLock};
use std::time::{Duration, SystemTime, UNIX_EPOCH};
use tokio::io::{AsyncReadExt, AsyncWriteExt};
use tokio::net::TcpListener;

const BRIDGE_BIND_ADDR: &str = "127.0.0.1:47890";

#[derive(Debug, Clone, Serialize, Deserialize, Default, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct ScreensaverNowPlayingState {
    pub title: String,
    pub artist: String,
    pub album_art: String,
    pub is_playing: bool,
    pub current_time: f64,
    pub duration: f64,
    pub updated_at: u64,
    pub current_lyric: String,
    pub next_lyric: String,
}

static SHARED_STATE: OnceLock<Arc<RwLock<ScreensaverNowPlayingState>>> = OnceLock::new();

fn state_handle() -> &'static Arc<RwLock<ScreensaverNowPlayingState>> {
    SHARED_STATE.get_or_init(|| Arc::new(RwLock::new(ScreensaverNowPlayingState::default())))
}

pub fn update_state_internal(mut next: ScreensaverNowPlayingState) {
    if next.updated_at == 0 {
        next.updated_at = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .map(|d| d.as_millis() as u64)
            .unwrap_or(0);
    }
    if let Ok(mut guard) = state_handle().write() {
        *guard = next;
    }
}

pub fn snapshot_state() -> ScreensaverNowPlayingState {
    state_handle()
        .read()
        .map(|g| g.clone())
        .unwrap_or_default()
}

#[tauri::command]
pub fn update_screensaver_state(state: ScreensaverNowPlayingState) {
    update_state_internal(state);
}

pub fn build_http_response(request: &str, state: &ScreensaverNowPlayingState) -> Vec<u8> {
    let first_line = request.lines().next().unwrap_or("");
    let mut parts = first_line.split_whitespace();
    let method = parts.next().unwrap_or("");
    let raw_target = parts.next().unwrap_or("");
    let path = raw_target.split('?').next().unwrap_or("");

    if method.eq_ignore_ascii_case("OPTIONS") {
        return concat!(
            "HTTP/1.1 204 No Content\r\n",
            "Access-Control-Allow-Origin: *\r\n",
            "Access-Control-Allow-Methods: GET, OPTIONS\r\n",
            "Access-Control-Allow-Headers: Content-Type\r\n",
            "Content-Length: 0\r\n",
            "Connection: close\r\n\r\n"
        )
        .as_bytes()
        .to_vec();
    }

    if method.eq_ignore_ascii_case("GET") && path == "/now-playing" {
        let json = serde_json::to_string(state).unwrap_or_else(|_| "{}".to_string());
        let headers = format!(
            concat!(
                "HTTP/1.1 200 OK\r\n",
                "Content-Type: application/json; charset=utf-8\r\n",
                "Cache-Control: no-store, no-cache, must-revalidate\r\n",
                "Access-Control-Allow-Origin: *\r\n",
                "Content-Length: {}\r\n",
                "Connection: close\r\n\r\n"
            ),
            json.len()
        );
        let mut bytes = headers.into_bytes();
        bytes.extend_from_slice(json.as_bytes());
        return bytes;
    }

    let body = r#"{"error":"not_found"}"#;
    format!(
        concat!(
            "HTTP/1.1 404 Not Found\r\n",
            "Content-Type: application/json; charset=utf-8\r\n",
            "Access-Control-Allow-Origin: *\r\n",
            "Content-Length: {}\r\n",
            "Connection: close\r\n\r\n",
            "{}"
        ),
        body.len(),
        body
    )
    .into_bytes()
}

pub async fn start_screensaver_bridge() {
    let listener = match TcpListener::bind(BRIDGE_BIND_ADDR).await {
        Ok(l) => {
            println!(
                "[SCREENSAVER_BRIDGE] Listening strictly on http://{}",
                BRIDGE_BIND_ADDR
            );
            l
        }
        Err(e) => {
            eprintln!(
                "[SCREENSAVER_BRIDGE] Port {} unavailable ({}); continuing without screensaver bridge.",
                BRIDGE_BIND_ADDR, e
            );
            return;
        }
    };

    loop {
        let Ok((mut stream, _addr)) = listener.accept().await else {
            continue;
        };

        tauri::async_runtime::spawn(async move {
            let mut buf = [0u8; 4096];
            let read_res =
                tokio::time::timeout(Duration::from_millis(500), stream.read(&mut buf)).await;
            let req = match read_res {
                Ok(Ok(n)) if n > 0 => String::from_utf8_lossy(&buf[..n]).to_string(),
                _ => String::new(),
            };
            let state = snapshot_state();
            let resp = build_http_response(&req, &state);
            let _ = tokio::time::timeout(Duration::from_millis(500), stream.write_all(&resp)).await;
            let _ = stream.shutdown().await;
        });
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn test_now_playing_http_response_contains_cors_and_camelcase_json() {
        let sample = ScreensaverNowPlayingState {
            title: "Oh Yeah?".to_string(),
            artist: "Steve Lacy".to_string(),
            album_art: "https://example.com/cover.jpg".to_string(),
            is_playing: true,
            current_time: 42.5,
            duration: 180.0,
            updated_at: 1700000000000,
            current_lyric: "Sample line".to_string(),
            next_lyric: "Next line".to_string(),
        };
        let raw = build_http_response("GET /now-playing HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n", &sample);
        let text = String::from_utf8(raw).expect("valid utf8");
        assert!(text.starts_with("HTTP/1.1 200 OK\r\n"));
        assert!(text.contains("Access-Control-Allow-Origin: *\r\n"));
        let (_, body) = text.split_once("\r\n\r\n").expect("http separator");
        let parsed: serde_json::Value = serde_json::from_str(body).expect("valid json");
        assert_eq!(parsed["title"], "Oh Yeah?");
        assert_eq!(parsed["albumArt"], "https://example.com/cover.jpg");
        assert_eq!(parsed["isPlaying"], true);
        assert_eq!(parsed["currentLyric"], "Sample line");
        assert_eq!(parsed["nextLyric"], "Next line");
    }

    #[test]
    fn test_options_and_not_found_responses() {
        let state = ScreensaverNowPlayingState::default();
        let opt = String::from_utf8(build_http_response("OPTIONS /now-playing HTTP/1.1\r\n\r\n", &state)).unwrap();
        assert!(opt.starts_with("HTTP/1.1 204 No Content\r\n"));
        assert!(opt.contains("Access-Control-Allow-Origin: *\r\n"));

        let missing = String::from_utf8(build_http_response("GET /other HTTP/1.1\r\n\r\n", &state)).unwrap();
        assert!(missing.starts_with("HTTP/1.1 404 Not Found\r\n"));
    }
}
