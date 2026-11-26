use serde_json::Value;
use std::time::Duration;

pub async fn resolve_bandcamp_stream(
    title: &str,
    artist: &str,
) -> Result<String, String> {
    let clean_title = title.trim();
    let clean_artist = artist.trim();
    if clean_title.is_empty() {
        return Err("Title cannot be empty".to_string());
    }

    let client = reqwest::Client::builder()
        .connect_timeout(Duration::from_millis(3000))
        .timeout(Duration::from_millis(5000))
        .build()
        .map_err(|e| e.to_string())?;

    let query = format!("{} {}", clean_title, clean_artist);
    let search_resp = client
        .get("https://bandcamp.com/search")
        .query(&[("q", query.as_str()), ("item_type", "t")])
        .header(reqwest::header::USER_AGENT, "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/130.0.0.0 Safari/537.36")
        .send()
        .await
        .map_err(|e| format!("Bandcamp search error: {}", e))?;

    if !search_resp.status().is_success() {
        return Err(format!("Bandcamp search HTTP {}", search_resp.status()));
    }

    let search_html = search_resp.text().await.map_err(|e| e.to_string())?;
    let track_url = extract_bandcamp_track_url(&search_html)
        .ok_or_else(|| "No matching track found on Bandcamp".to_string())?;

    let track_resp = client
        .get(&track_url)
        .header(reqwest::header::USER_AGENT, "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/130.0.0.0 Safari/537.36")
        .send()
        .await
        .map_err(|e| format!("Bandcamp track fetch error: {}", e))?;

    if !track_resp.status().is_success() {
        return Err(format!("Bandcamp track HTTP {}", track_resp.status()));
    }

    let track_html = track_resp.text().await.map_err(|e| e.to_string())?;
    extract_bandcamp_stream_from_html(&track_html)
        .ok_or_else(|| "Bandcamp stream audio URL not found in page data".to_string())
}

fn extract_bandcamp_track_url(html: &str) -> Option<String> {
    // Look for <div class="itemurl"><a href="https://*.bandcamp.com/track/*"
    let marker = "class=\"itemurl\"";
    if let Some(pos) = html.find(marker) {
        let rest = &html[pos..];
        if let Some(href_idx) = rest.find("href=\"") {
            let start = href_idx + 6;
            if let Some(end_idx) = rest[start..].find('\"') {
                let candidate = &rest[start..start + end_idx];
                if candidate.contains(".bandcamp.com/track/") {
                    let clean = candidate.split('?').next().unwrap_or(candidate);
                    return Some(clean.to_string());
                }
            }
        }
    }

    // Fallback: search for any bandcamp.com/track/ URL
    let mut search_pos = 0;
    while let Some(idx) = html[search_pos..].find("https://") {
        let abs_start = search_pos + idx;
        if let Some(end_idx) = html[abs_start..].find(|c| c == '\"' || c == '\'' || c == ' ' || c == '<') {
            let candidate = &html[abs_start..abs_start + end_idx];
            if candidate.contains(".bandcamp.com/track/") {
                let clean = candidate.split('?').next().unwrap_or(candidate);
                return Some(clean.to_string());
            }
            search_pos = abs_start + end_idx;
        } else {
            break;
        }
    }

    None
}

fn extract_bandcamp_stream_from_html(html: &str) -> Option<String> {
    // 1. Try data-tralbum
    if let Some(idx) = html.find("data-tralbum=\"") {
        let start = idx + "data-tralbum=\"".len();
        if let Some(end_idx) = html[start..].find('\"') {
            let raw_json = &html[start..start + end_idx];
            let unescaped = raw_json
                .replace("&quot;", "\"")
                .replace("&amp;", "&")
                .replace("&lt;", "<")
                .replace("&gt;", ">");
            if let Ok(v) = serde_json::from_str::<Value>(&unescaped) {
                if let Some(mp3) = v.pointer("/trackinfo/0/file/mp3-128").and_then(|s| s.as_str()) {
                    if !mp3.is_empty() {
                        return Some(mp3.to_string());
                    }
                }
            }
        }
    }

    // 2. Direct regex / substring fallback: "mp3-128":"https://..."
    let mp3_marker = "\"mp3-128\":\"";
    if let Some(idx) = html.find(mp3_marker) {
        let start = idx + mp3_marker.len();
        if let Some(end_idx) = html[start..].find('\"') {
            let url = &html[start..start + end_idx];
            if url.starts_with("http") {
                return Some(url.replace("\\/", "/"));
            }
        }
    }

    None
}
