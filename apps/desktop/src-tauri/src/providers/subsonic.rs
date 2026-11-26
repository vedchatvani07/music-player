use std::time::Duration;
use serde_json::Value;

pub async fn test_personal_server(
    server_type: &str,
    url: &str,
    username: Option<&str>,
    token_or_key: Option<&str>,
) -> Result<Value, String> {
    let clean_url = url.trim().trim_end_matches('/');
    if clean_url.is_empty() {
        return Err("Server URL cannot be empty".to_string());
    }

    let client = reqwest::Client::builder()
        .timeout(Duration::from_secs(5))
        .build()
        .map_err(|e| e.to_string())?;

    let s_type = server_type.trim().to_lowercase();
    if s_type == "jellyfin" {
        let key = token_or_key.unwrap_or("").trim();
        let ping_url = format!("{}/System/Info", clean_url);
        let resp = client.get(&ping_url)
            .header("X-Emby-Token", key)
            .send()
            .await
            .map_err(|e| format!("Jellyfin connection error: {}", e))?;

        if resp.status().is_success() {
            let info: Value = resp.json().await.unwrap_or_default();
            let server_name = info.get("ServerName").and_then(|v| v.as_str()).unwrap_or("Jellyfin Server");
            let version = info.get("Version").and_then(|v| v.as_str()).unwrap_or("");
            return Ok(serde_json::json!({
                "status": "ok",
                "server": "Jellyfin",
                "name": server_name,
                "version": version
            }));
        } else {
            return Err(format!("Jellyfin returned status {}", resp.status()));
        }
    } else {
        // Default to Subsonic / Navidrome API
        let u = username.unwrap_or("").trim();
        let p = token_or_key.unwrap_or("").trim();
        let ping_url = format!("{}/rest/ping.view?u={}&p={}&v=1.16.1&c=MELO&f=json", clean_url, u, p);
        let resp = client.get(&ping_url).send().await.map_err(|e| format!("Subsonic connection error: {}", e))?;

        if resp.status().is_success() {
            let json: Value = resp.json().await.map_err(|e| format!("Invalid Subsonic response: {}", e))?;
            let status = json.pointer("/subsonic-response/status").and_then(|v| v.as_str()).unwrap_or("");
            if status == "ok" {
                let version = json.pointer("/subsonic-response/version").and_then(|v| v.as_str()).unwrap_or("1.16.1");
                let server_type = json.pointer("/subsonic-response/type").and_then(|v| v.as_str()).unwrap_or("Navidrome/Subsonic");
                return Ok(serde_json::json!({
                    "status": "ok",
                    "server": server_type,
                    "version": version
                }));
            } else {
                let err_msg = json.pointer("/subsonic-response/error/message").and_then(|v| v.as_str()).unwrap_or("Authentication failed");
                return Err(format!("Subsonic error: {}", err_msg));
            }
        }
        Err(format!("Subsonic server returned status {}", resp.status()))
    }
}

pub async fn resolve_personal_server_stream(
    server_type: &str,
    url: &str,
    username: Option<&str>,
    token_or_key: Option<&str>,
    title: &str,
    artist: &str,
) -> Result<Value, String> {
    let clean_url = url.trim().trim_end_matches('/');
    if clean_url.is_empty() {
        return Err("Server URL is empty".to_string());
    }

    let client = reqwest::Client::builder()
        .timeout(Duration::from_secs(6))
        .build()
        .map_err(|e| e.to_string())?;

    let s_type = server_type.trim().to_lowercase();
    if s_type == "jellyfin" {
        let key = token_or_key.unwrap_or("").trim();
        let query_url = format!("{}/Items?searchTerm={}&includeItemTypes=Audio&recursive=true&limit=5", clean_url, urlencode(title));
        let resp = client.get(&query_url)
            .header("X-Emby-Token", key)
            .send()
            .await
            .map_err(|e| e.to_string())?;

        let json: Value = resp.json().await.map_err(|e| e.to_string())?;
        if let Some(items) = json.get("Items").and_then(|v| v.as_array()) {
            let lower_artist = artist.to_lowercase();
            let mut matched_id = None;
            for item in items {
                let item_artists = item.get("Artists").and_then(|v| v.as_array());
                let artist_matches = item_artists.map_or(true, |arr| {
                    arr.iter().any(|a| a.as_str().map_or(false, |s| lower_artist.contains(&s.to_lowercase())))
                });
                if artist_matches {
                    if let Some(id) = item.get("Id").and_then(|v| v.as_str()) {
                        matched_id = Some(id.to_string());
                        break;
                    }
                }
            }
            if matched_id.is_none() && !items.is_empty() {
                matched_id = items.first().and_then(|it| it.get("Id")).and_then(|v| v.as_str()).map(|s| s.to_string());
            }

            if let Some(id) = matched_id {
                let stream_url = format!("{}/Audio/{}/stream?static=true&api_key={}", clean_url, id, key);
                return Ok(serde_json::json!({
                    "url": stream_url,
                    "qualityTag": "Lossless FLAC",
                    "source": "personal_server",
                    "server": "Jellyfin"
                }));
            }
        }
        Err(format!("No audio item found in Jellyfin for '{} - {}'", title, artist))
    } else {
        // Subsonic / Navidrome
        let u = username.unwrap_or("").trim();
        let p = token_or_key.unwrap_or("").trim();
        let query = format!("{} {}", title, artist);
        let search_url = format!("{}/rest/search3.view?query={}&songCount=5&u={}&p={}&v=1.16.1&c=MELO&f=json", clean_url, urlencode(&query), u, p);

        let resp = client.get(&search_url).send().await.map_err(|e| e.to_string())?;
        let json: Value = resp.json().await.map_err(|e| e.to_string())?;

        if let Some(songs) = json.pointer("/subsonic-response/searchResult3/song").and_then(|v| v.as_array()) {
            if let Some(first_song) = songs.first() {
                if let Some(id) = first_song.get("id").and_then(|v| v.as_str()) {
                    let suffix = first_song.get("suffix").and_then(|v| v.as_str()).unwrap_or("flac");
                    let quality_tag = if suffix.eq_ignore_ascii_case("flac") || suffix.eq_ignore_ascii_case("alac") || suffix.eq_ignore_ascii_case("wav") {
                        "Lossless FLAC".to_string()
                    } else {
                        format!("Server · {}", suffix.to_uppercase())
                    };

                    let stream_url = format!("{}/rest/stream.view?id={}&u={}&p={}&v=1.16.1&c=MELO&format=raw", clean_url, id, u, p);
                    return Ok(serde_json::json!({
                        "url": stream_url,
                        "qualityTag": quality_tag,
                        "source": "personal_server",
                        "server": "Subsonic"
                    }));
                }
            }
        }
        Err(format!("No matching track found on Subsonic/Navidrome for '{} - {}'", title, artist))
    }
}

fn urlencode(s: &str) -> String {
    let mut out = String::new();
    for &b in s.as_bytes() {
        if b.is_ascii_alphanumeric() || b == b'-' || b == b'_' || b == b'.' {
            out.push(b as char);
        } else if b == b' ' {
            out.push('+');
        } else {
            out.push_str(&format!("%{:02X}", b));
        }
    }
    out
}
