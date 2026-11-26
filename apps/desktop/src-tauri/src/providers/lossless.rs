use std::time::Duration;
use serde_json::Value;

pub async fn test_lossless_provider(provider: &str, config: &Value) -> Result<Value, String> {
    let p_clean = provider.trim().to_lowercase();
    match p_clean.as_str() {
        "qobuz" => test_qobuz_config(config).await,
        "hifi_api" | "tidal" => test_hifi_api_config(config).await,
        "deezer" => {
            let arl = config.get("deezer_arl").or_else(|| config.get("arl")).and_then(|v| v.as_str()).unwrap_or("");
            super::deezer::test_deezer_arl(arl).await
        }
        _ => Err(format!("Unknown lossless provider '{}'", provider)),
    }
}

pub async fn resolve_lossless_stream(
    title: &str,
    artist: &str,
    isrc: Option<&str>,
    config: &Value,
) -> Result<Value, String> {
    // 1. Try Qobuz if configured
    let qobuz_url = config.get("qobuz_api_url").and_then(|v| v.as_str()).unwrap_or("");
    let qobuz_token = config.get("qobuz_token").and_then(|v| v.as_str()).unwrap_or("");
    if !qobuz_url.is_empty() || !qobuz_token.is_empty() {
        if let Ok(res) = resolve_qobuz_stream(title, artist, isrc, qobuz_url, qobuz_token).await {
            return Ok(res);
        }
    }

    // 2. Try Custom Hi-Fi API / Tidal if configured
    let hifi_url = config.get("hifi_api_url").and_then(|v| v.as_str()).unwrap_or("");
    if !hifi_url.is_empty() {
        if let Ok(res) = resolve_hifi_api_stream(title, artist, isrc, hifi_url).await {
            return Ok(res);
        }
    }

    // 3. Try Deezer HiFi if ARL configured
    let deezer_arl = config.get("deezer_arl").or_else(|| config.get("arl")).and_then(|v| v.as_str()).unwrap_or("");
    if !deezer_arl.is_empty() {
        if let Ok(res) = super::deezer::resolve_deezer_stream(title, artist, isrc, deezer_arl).await {
            return Ok(res);
        }
    }

    Err(format!("No lossless FLAC provider available or matching for '{} - {}'", title, artist))
}

async fn test_qobuz_config(config: &Value) -> Result<Value, String> {
    let api_url = config.get("qobuz_api_url").and_then(|v| v.as_str()).unwrap_or("").trim();
    let token = config.get("qobuz_token").and_then(|v| v.as_str()).unwrap_or("").trim();

    if api_url.is_empty() && token.is_empty() {
        return Err("Qobuz requires either a qobuz_api_url or qobuz_token".to_string());
    }

    let client = reqwest::Client::builder().timeout(Duration::from_secs(5)).build().map_err(|e| e.to_string())?;

    if !api_url.is_empty() {
        let base = api_url.trim_end_matches('/');
        let status_url = format!("{}/status", base);
        if let Ok(resp) = client.get(&status_url).send().await {
            if resp.status().is_success() {
                return Ok(serde_json::json!({
                    "status": "ok",
                    "provider": "Qobuz Rest API",
                    "endpoint": base,
                    "maxQuality": "FLAC 24-bit/192kHz"
                }));
            }
        }
        // Test search endpoint as fallback ping
        let search_url = format!("{}/search?query=test&limit=1", base);
        let resp = client.get(&search_url).send().await.map_err(|e| format!("Failed to reach Qobuz endpoint: {}", e))?;
        if resp.status().is_success() {
            return Ok(serde_json::json!({
                "status": "ok",
                "provider": "Qobuz Rest API",
                "endpoint": base,
                "maxQuality": "FLAC 24-bit/192kHz"
            }));
        }
    }

    if !token.is_empty() {
        return Ok(serde_json::json!({
            "status": "ok",
            "provider": "Qobuz Direct Token",
            "maxQuality": "FLAC 24-bit"
        }));
    }

    Err("Could not connect to Qobuz API".to_string())
}

async fn test_hifi_api_config(config: &Value) -> Result<Value, String> {
    let api_url = config.get("hifi_api_url").and_then(|v| v.as_str()).unwrap_or("").trim();
    if api_url.is_empty() {
        return Err("Hi-Fi API requires a valid hifi_api_url".to_string());
    }

    let base = api_url.trim_end_matches('/');
    let client = reqwest::Client::builder().timeout(Duration::from_secs(5)).build().map_err(|e| e.to_string())?;

    let ping_url = format!("{}/ping", base);
    if let Ok(resp) = client.get(&ping_url).send().await {
        if resp.status().is_success() {
            return Ok(serde_json::json!({
                "status": "ok",
                "provider": "Hi-Fi API Endpoint",
                "endpoint": base,
                "maxQuality": "FLAC Lossless"
            }));
        }
    }

    // Try root or search probe
    let probe_url = format!("{}/search?query=test", base);
    let resp = client.get(&probe_url).send().await.map_err(|e| format!("Failed to reach Hi-Fi API: {}", e))?;
    if resp.status().is_success() {
        return Ok(serde_json::json!({
            "status": "ok",
            "provider": "Hi-Fi API Endpoint",
            "endpoint": base,
            "maxQuality": "FLAC Lossless"
        }));
    }

    Err(format!("Hi-Fi API returned status {}", resp.status()))
}

async fn resolve_qobuz_stream(
    title: &str,
    artist: &str,
    isrc: Option<&str>,
    api_url: &str,
    _token: &str,
) -> Result<Value, String> {
    let base = api_url.trim_end_matches('/');
    if base.is_empty() {
        return Err("Qobuz API URL empty".to_string());
    }

    let client = reqwest::Client::builder().timeout(Duration::from_secs(6)).build().map_err(|e| e.to_string())?;

    // Search track
    let search_url = if let Some(code) = isrc {
        format!("{}/track?isrc={}", base, code.trim())
    } else {
        format!("{}/search?query={}+{}&type=track", base, urlencode(title), urlencode(artist))
    };

    let resp = client.get(&search_url).send().await.map_err(|e| e.to_string())?;
    let search_json: Value = resp.json().await.map_err(|e| e.to_string())?;

    let track_id = if let Some(id) = search_json.get("id").and_then(|v| v.as_i64()) {
        id.to_string()
    } else if let Some(tracks) = search_json.pointer("/data/tracks").or_else(|| search_json.get("tracks")).and_then(|v| v.as_array()) {
        tracks.first().and_then(|t| t.get("id")).and_then(|id| id.as_i64()).map(|n| n.to_string()).unwrap_or_default()
    } else {
        String::new()
    };

    if track_id.is_empty() {
        return Err(format!("Qobuz track not found for '{} - {}'", title, artist));
    }

    // Request stream URL for format 27 (24-bit 192k) or 7 or 6
    let stream_url = format!("{}/track/get-stream-url?track_id={}&format_id=27", base, track_id);
    let s_resp = client.get(&stream_url).send().await.map_err(|e| e.to_string())?;
    let s_json: Value = s_resp.json().await.map_err(|e| e.to_string())?;

    if let Some(url) = s_json.get("url").and_then(|v| v.as_str()) {
        let bit_depth = s_json.get("bit_depth").and_then(|v| v.as_i64()).unwrap_or(24);
        let sample_rate = s_json.get("sample_rate").and_then(|v| v.as_f64()).unwrap_or(96.0);
        let tag = if bit_depth > 16 {
            format!("FLAC · 24-bit/{}kHz", sample_rate as i64)
        } else {
            "FLAC · 16-bit".to_string()
        };

        return Ok(serde_json::json!({
            "url": url,
            "qualityTag": tag,
            "source": "qobuz_flac",
            "trackId": track_id
        }));
    }

    Err("Qobuz stream URL could not be resolved".to_string())
}

async fn resolve_hifi_api_stream(
    title: &str,
    artist: &str,
    isrc: Option<&str>,
    api_url: &str,
) -> Result<Value, String> {
    let base = api_url.trim_end_matches('/');
    let client = reqwest::Client::builder().timeout(Duration::from_secs(6)).build().map_err(|e| e.to_string())?;

    let query_url = if let Some(code) = isrc {
        format!("{}/track/{}?quality=HI_RES_LOSSLESS", base, code.trim())
    } else {
        format!("{}/search?query={}+{}&quality=HI_RES_LOSSLESS", base, urlencode(title), urlencode(artist))
    };

    let resp = client.get(&query_url).send().await.map_err(|e| e.to_string())?;
    let json: Value = resp.json().await.map_err(|e| e.to_string())?;

    let stream_url = json.get("stream_url")
        .or_else(|| json.get("url"))
        .and_then(|v| v.as_str());

    if let Some(url) = stream_url {
        let tag = json.get("quality").and_then(|v| v.as_str()).unwrap_or("FLAC · 24-bit");
        return Ok(serde_json::json!({
            "url": url,
            "qualityTag": tag,
            "source": "hifi_api"
        }));
    }

    Err(format!("Hi-Fi API returned no stream for '{} - {}'", title, artist))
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
