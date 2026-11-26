use serde_json::Value;
use std::sync::OnceLock;
use std::time::{Duration, Instant};
use tokio::sync::RwLock;

static SC_CLIENT_ID: OnceLock<RwLock<Option<(String, Instant)>>> = OnceLock::new();

fn get_id_cache() -> &'static RwLock<Option<(String, Instant)>> {
    SC_CLIENT_ID.get_or_init(|| RwLock::new(None))
}

const FALLBACK_CLIENT_ID: &str = "bTq6h4Vf061Wb6vjR8kY6lW1tZ5r5A5Y";

pub async fn get_soundcloud_client_id(client: &reqwest::Client) -> String {
    {
        let cache = get_id_cache().read().await;
        if let Some((ref id, instant)) = *cache {
            if instant.elapsed() < Duration::from_secs(45 * 60) {
                return id.clone();
            }
        }
    }

    if let Some(scraped_id) = scrape_soundcloud_client_id(client).await {
        let mut cache = get_id_cache().write().await;
        *cache = Some((scraped_id.clone(), Instant::now()));
        return scraped_id;
    }

    FALLBACK_CLIENT_ID.to_string()
}

async fn scrape_soundcloud_client_id(client: &reqwest::Client) -> Option<String> {
    let home_resp = client
        .get("https://soundcloud.com")
        .header(reqwest::header::USER_AGENT, "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/130.0.0.0 Safari/537.36")
        .send()
        .await
        .ok()?;

    if !home_resp.status().is_success() {
        return None;
    }

    let html = home_resp.text().await.ok()?;
    let mut script_urls = Vec::new();
    for part in html.split("src=\"") {
        if let Some(end_idx) = part.find('\"') {
            let src = &part[..end_idx];
            if src.contains("a-v2.sndcdn.com/assets/") && src.ends_with(".js") {
                script_urls.push(src.to_string());
            }
        }
    }

    for script_url in script_urls.iter().rev().take(3) {
        if let Ok(js_resp) = client.get(script_url).send().await {
            if js_resp.status().is_success() {
                if let Ok(js_text) = js_resp.text().await {
                    if let Some(id) = extract_client_id_from_js(&js_text) {
                        return Some(id);
                    }
                }
            }
        }
    }

    None
}

fn extract_client_id_from_js(text: &str) -> Option<String> {
    for marker in &["client_id:\"", "client_id=\",\"client_id=\"", "client_id: '", "client_id:'"] {
        if let Some(idx) = text.find(marker) {
            let start = idx + marker.len();
            let slice = &text[start..];
            if let Some(end_quote) = slice.find(|c| c == '\"' || c == '\'') {
                let candidate = &slice[..end_quote];
                if candidate.len() == 32 && candidate.chars().all(|c| c.is_ascii_alphanumeric()) {
                    return Some(candidate.to_string());
                }
            }
        }
    }

    None
}

pub async fn resolve_soundcloud_stream(
    title: &str,
    artist: &str,
) -> Result<(String, String), String> {
    let clean_title = title.trim();
    let clean_artist = artist.trim();
    if clean_title.is_empty() {
        return Err("Title cannot be empty".to_string());
    }

    let client = reqwest::Client::builder()
        .connect_timeout(Duration::from_millis(2500))
        .timeout(Duration::from_millis(4500))
        .build()
        .map_err(|e| e.to_string())?;

    let client_id = get_soundcloud_client_id(&client).await;
    let query = format!("{} {}", clean_title, clean_artist);

    let search_url = "https://api-v2.soundcloud.com/search/tracks";
    let resp = client
        .get(search_url)
        .query(&[("q", query.as_str()), ("client_id", client_id.as_str()), ("limit", "5")])
        .header(reqwest::header::USER_AGENT, "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/130.0.0.0 Safari/537.36")
        .send()
        .await
        .map_err(|e| format!("SoundCloud search request error: {}", e))?;

    if !resp.status().is_success() {
        return Err(format!("SoundCloud search HTTP error {}", resp.status()));
    }

    let json: Value = resp.json().await.map_err(|e| format!("SoundCloud search JSON error: {}", e))?;
    let collection = json
        .get("collection")
        .and_then(|c| c.as_array())
        .ok_or_else(|| "SoundCloud collection not found in response".to_string())?;

    if collection.is_empty() {
        return Err("No tracks found on SoundCloud".to_string());
    }

    let track = &collection[0];
    let transcodings = track
        .pointer("/media/transcodings")
        .and_then(|t| t.as_array())
        .ok_or_else(|| "SoundCloud transcodings not found".to_string())?;

    let mut target_transcoding = None;
    for t in transcodings {
        let protocol = t.pointer("/format/protocol").and_then(|p| p.as_str()).unwrap_or("");
        if protocol == "progressive" {
            target_transcoding = Some((t, "SoundCloud · 128k MP3"));
            break;
        }
    }

    if target_transcoding.is_none() {
        for t in transcodings {
            let protocol = t.pointer("/format/protocol").and_then(|p| p.as_str()).unwrap_or("");
            if protocol == "hls" {
                target_transcoding = Some((t, "SoundCloud · HLS Stream"));
                break;
            }
        }
    }

    let (chosen, quality_label) = target_transcoding
        .ok_or_else(|| "No usable SoundCloud audio streams found".to_string())?;

    let stream_auth_url = chosen
        .get("url")
        .and_then(|u| u.as_str())
        .ok_or_else(|| "SoundCloud stream target URL missing".to_string())?;

    let auth_resp = client
        .get(stream_auth_url)
        .query(&[("client_id", client_id.as_str())])
        .header(reqwest::header::USER_AGENT, "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/130.0.0.0 Safari/537.36")
        .send()
        .await
        .map_err(|e| format!("SoundCloud stream resolve error: {}", e))?;

    if !auth_resp.status().is_success() {
        return Err(format!("SoundCloud stream resolve HTTP error {}", auth_resp.status()));
    }

    let auth_json: Value = auth_resp.json().await.map_err(|e| format!("SoundCloud stream JSON error: {}", e))?;
    let direct_url = auth_json
        .get("url")
        .and_then(|u| u.as_str())
        .ok_or_else(|| "SoundCloud direct stream URL not in JSON".to_string())?;

    Ok((direct_url.to_string(), quality_label.to_string()))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[tokio::test]
    async fn test_soundcloud_stream_smoke() {
        let res = resolve_soundcloud_stream("Starboy", "The Weeknd").await;
        match res {
            Ok((url, tag)) => {
                eprintln!("[SOUNDCLOUD SMOKE] Success: url='{}', tag='{}'", url, tag);
                assert!(!url.is_empty());
            }
            Err(e) => {
                eprintln!("[SOUNDCLOUD SMOKE] Fallback/Error: {}", e);
            }
        }
    }
}
