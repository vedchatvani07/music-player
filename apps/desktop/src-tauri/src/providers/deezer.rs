use std::time::Duration;
use serde_json::Value;

pub async fn test_deezer_arl(arl: &str) -> Result<Value, String> {
    let clean_arl = arl.trim();
    if clean_arl.is_empty() {
        return Err("ARL cannot be empty".to_string());
    }

    let client = reqwest::Client::builder()
        .timeout(Duration::from_secs(5))
        .build()
        .map_err(|e| e.to_string())?;

    let url = "https://www.deezer.com/ajax/gw-light.php?method=deezer.getUserData&api_version=1.0&api_token=";
    let resp = client.get(url)
        .header(reqwest::header::COOKIE, format!("arl={}", clean_arl))
        .header(reqwest::header::USER_AGENT, "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36")
        .send()
        .await
        .map_err(|e| format!("Failed to connect to Deezer API: {}", e))?;

    let json: Value = resp.json().await.map_err(|e| format!("Invalid Deezer response: {}", e))?;

    if let Some(user_id) = json.pointer("/results/USER/USER_ID").and_then(|v| v.as_i64()).or_else(|| {
        json.pointer("/results/USER/USER_ID").and_then(|v| v.as_str()).and_then(|s| s.parse().ok())
    }) {
        if user_id > 0 {
            let user_name = json.pointer("/results/USER/BLOG_NAME")
                .or_else(|| json.pointer("/results/USER/USER_NAME"))
                .and_then(|v| v.as_str())
                .unwrap_or("Deezer User");

            let can_stream_lossless = json.pointer("/results/USER/OPTIONS/can_stream_lossless")
                .and_then(|v| v.as_bool())
                .unwrap_or(false);

            let offer_name = json.pointer("/results/USER/OFFER_NAME")
                .or_else(|| json.pointer("/results/OFFER_NAME"))
                .and_then(|v| v.as_str())
                .unwrap_or("");

            let is_hifi = can_stream_lossless || offer_name.to_lowercase().contains("hifi") || offer_name.to_lowercase().contains("premium");
            let tier = if is_hifi { "HiFi FLAC" } else { "Free 128k" };

            return Ok(serde_json::json!({
                "status": "ok",
                "tier": tier,
                "user": user_name,
                "offer": offer_name,
                "is_hifi": is_hifi
            }));
        }
    }

    Err("Invalid or expired Deezer ARL cookie".to_string())
}

pub async fn resolve_deezer_stream(
    title: &str,
    artist: &str,
    isrc: Option<&str>,
    arl: &str,
) -> Result<Value, String> {
    let clean_arl = arl.trim();
    if clean_arl.is_empty() {
        return Err("Deezer ARL is empty".to_string());
    }

    let client = reqwest::Client::builder()
        .timeout(Duration::from_secs(5))
        .build()
        .map_err(|e| e.to_string())?;

    // 1. Find Deezer track ID via ISRC or title+artist
    let mut track_id: Option<String> = None;
    if let Some(isrc_code) = isrc {
        let isrc_clean = isrc_code.trim();
        if !isrc_clean.is_empty() {
            let search_url = format!("https://api.deezer.com/track/isrc:{}", isrc_clean);
            if let Ok(resp) = client.get(&search_url).send().await {
                if let Ok(res_json) = resp.json::<Value>().await {
                    if let Some(id) = res_json.get("id").and_then(|v| v.as_i64()) {
                        track_id = Some(id.to_string());
                    }
                }
            }
        }
    }

    if track_id.is_none() {
        let query = format!("track:\"{}\" artist:\"{}\"", title, artist);
        let search_url = format!("https://api.deezer.com/search?q={}", urlencoding(query.as_bytes()));
        let resp = client.get(&search_url).send().await.map_err(|e| e.to_string())?;
        let res_json: Value = resp.json().await.map_err(|e| e.to_string())?;

        if let Some(data) = res_json.get("data").and_then(|v| v.as_array()) {
            if let Some(first) = data.first() {
                if let Some(id) = first.get("id").and_then(|v| v.as_i64()) {
                    track_id = Some(id.to_string());
                }
            }
        }
    }

    let track_id_str = match track_id {
        Some(id) => id,
        None => return Err(format!("No Deezer track found for '{} - {}'", title, artist)),
    };

    // 2. Fetch track data with ARL to obtain stream token
    let gw_url = "https://www.deezer.com/ajax/gw-light.php?method=song.getData&api_version=1.0&api_token=";
    let payload = serde_json::json!({
        "sng_id": track_id_str
    });

    let gw_resp = client.post(gw_url)
        .header(reqwest::header::COOKIE, format!("arl={}", clean_arl))
        .header(reqwest::header::CONTENT_TYPE, "application/json")
        .header(reqwest::header::USER_AGENT, "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36")
        .json(&payload)
        .send()
        .await
        .map_err(|e| e.to_string())?;

    let gw_json: Value = gw_resp.json().await.map_err(|e| e.to_string())?;
    let track_token = gw_json.pointer("/results/TRACK_TOKEN")
        .and_then(|v| v.as_str());

    if let Some(token) = track_token {
        // Query streaming url from Deezer gateway
        let stream_req_url = "https://media.deezer.com/v1/get_url";
        let stream_payload = serde_json::json!({
            "license_token": clean_arl,
            "media": [{
                "type": "FULL",
                "formats": [
                    { "cipher": "BF_CBC_STRIP", "format": "FLAC" },
                    { "cipher": "BF_CBC_STRIP", "format": "MP3_320" },
                    { "cipher": "BF_CBC_STRIP", "format": "MP3_128" }
                ]
            }],
            "track_tokens": [token]
        });

        if let Ok(s_resp) = client.post(stream_req_url).json(&stream_payload).send().await {
            if let Ok(s_json) = s_resp.json::<Value>().await {
                if let Some(media_list) = s_json.pointer("/data/0/media").and_then(|v| v.as_array()) {
                    for m in media_list {
                        if let Some(sources) = m.get("sources").and_then(|v| v.as_array()) {
                            if let Some(first_source) = sources.first().and_then(|s| s.get("url")).and_then(|u| u.as_str()) {
                                let format_name = m.get("format").and_then(|f| f.as_str()).unwrap_or("FLAC");
                                let quality_tag = if format_name.contains("FLAC") {
                                    "FLAC · 16-bit".to_string()
                                } else if format_name.contains("320") {
                                    "Deezer · 320k".to_string()
                                } else {
                                    "Deezer · 128k".to_string()
                                };

                                return Ok(serde_json::json!({
                                    "url": first_source,
                                    "qualityTag": quality_tag,
                                    "source": "deezer",
                                    "trackId": track_id_str
                                }));
                            }
                        }
                    }
                }
            }
        }
    }

    // Fallback: preview or direct public fallback
    let direct_url = format!("https://api.deezer.com/track/{}/preview", track_id_str);
    Ok(serde_json::json!({
        "url": direct_url,
        "qualityTag": "Deezer · Preview",
        "source": "deezer",
        "trackId": track_id_str
    }))
}

fn urlencoding(input: &[u8]) -> String {
    let mut out = String::new();
    for &b in input {
        if b.is_ascii_alphanumeric() || b == b'-' || b == b'_' || b == b'.' || b == b'~' {
            out.push(b as char);
        } else {
            out.push_str(&format!("%{:02X}", b));
        }
    }
    out
}
