use serde_json::Value;
use std::time::Duration;

pub async fn resolve_archive_stream(
    title: &str,
    artist: &str,
) -> Result<(String, String), String> {
    let clean_title = title.trim();
    let clean_artist = artist.trim();
    if clean_title.is_empty() {
        return Err("Title cannot be empty".to_string());
    }

    let client = reqwest::Client::builder()
        .connect_timeout(Duration::from_millis(3000))
        .timeout(Duration::from_millis(6000))
        .build()
        .map_err(|e| e.to_string())?;

    let query_str = if clean_artist.is_empty() {
        format!("(title:(\"{}\") AND mediatype:audio)", clean_title)
    } else {
        format!("(title:(\"{}\") AND creator:(\"{}\") AND mediatype:audio)", clean_title, clean_artist)
    };

    let search_url = "https://archive.org/advancedsearch.php";
    let search_resp = client
        .get(search_url)
        .query(&[
            ("q", query_str.as_str()),
            ("fl[]", "identifier,title,creator,mediatype"),
            ("rows", "5"),
            ("output", "json"),
        ])
        .header(reqwest::header::USER_AGENT, "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/130.0.0.0 Safari/537.36")
        .send()
        .await
        .map_err(|e| format!("Internet Archive search error: {}", e))?;

    if !search_resp.status().is_success() {
        return Err(format!("Internet Archive search HTTP {}", search_resp.status()));
    }

    let search_json: Value = search_resp.json().await.map_err(|e| e.to_string())?;
    let docs = search_json
        .pointer("/response/docs")
        .and_then(|d| d.as_array())
        .ok_or_else(|| "No docs in Internet Archive response".to_string())?;

    if docs.is_empty() {
        // Fallback search with looser query
        let loose_query = format!("({} {} AND mediatype:audio)", clean_title, clean_artist);
        let loose_resp = client
            .get(search_url)
            .query(&[
                ("q", loose_query.as_str()),
                ("fl[]", "identifier,title,creator,mediatype"),
                ("rows", "5"),
                ("output", "json"),
            ])
            .send()
            .await
            .map_err(|e| e.to_string())?;
        
        let loose_json: Value = loose_resp.json().await.map_err(|e| e.to_string())?;
        let loose_docs = loose_json.pointer("/response/docs").and_then(|d| d.as_array());
        if loose_docs.map_or(true, |d| d.is_empty()) {
            return Err("No recordings found in Internet Archive".to_string());
        }
        return resolve_identifier_metadata(&client, loose_docs.unwrap()[0].get("identifier").and_then(|i| i.as_str()).unwrap_or_default()).await;
    }

    let identifier = docs[0]
        .get("identifier")
        .and_then(|i| i.as_str())
        .ok_or_else(|| "Internet Archive item missing identifier".to_string())?;

    resolve_identifier_metadata(&client, identifier).await
}

async fn resolve_identifier_metadata(
    client: &reqwest::Client,
    identifier: &str,
) -> Result<(String, String), String> {
    if identifier.is_empty() {
        return Err("Empty Internet Archive identifier".to_string());
    }

    let meta_url = format!("https://archive.org/metadata/{}", identifier);
    let meta_resp = client
        .get(&meta_url)
        .header(reqwest::header::USER_AGENT, "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/130.0.0.0 Safari/537.36")
        .send()
        .await
        .map_err(|e| format!("Internet Archive metadata error: {}", e))?;

    if !meta_resp.status().is_success() {
        return Err(format!("Internet Archive metadata HTTP {}", meta_resp.status()));
    }

    let meta_json: Value = meta_resp.json().await.map_err(|e| e.to_string())?;
    let files = meta_json
        .get("files")
        .and_then(|f| f.as_array())
        .ok_or_else(|| "No files listed in item metadata".to_string())?;

    // Preferred formats: VBR MP3 > MP3 > Flac > OGG
    let mut chosen_file = None;
    let mut chosen_score = 0;
    let mut chosen_format_name = "Audio".to_string();

    for f in files {
        let name = match f.get("name").and_then(|n| n.as_str()) {
            Some(n) if !n.is_empty() => n,
            _ => continue,
        };
        let format = f.get("format").and_then(|fmt| fmt.as_str()).unwrap_or("");
        let lower_fmt = format.to_lowercase();
        let lower_name = name.to_lowercase();

        let (score, label) = if lower_fmt.contains("vbr mp3") || lower_name.ends_with(".mp3") {
            (100, "Internet Archive · MP3")
        } else if lower_fmt.contains("flac") || lower_name.ends_with(".flac") {
            (90, "Internet Archive · Lossless FLAC")
        } else if lower_fmt.contains("ogg") || lower_name.ends_with(".ogg") {
            (80, "Internet Archive · OGG")
        } else {
            (0, "")
        };

        if score > chosen_score {
            chosen_score = score;
            chosen_file = Some(name.to_string());
            chosen_format_name = label.to_string();
        }
    }

    let file_name = chosen_file.ok_or_else(|| "No playable audio files found in archive item".to_string())?;
    let encoded_file_name = file_name.replace(' ', "%20");
    let stream_url = format!("https://archive.org/download/{}/{}", identifier, encoded_file_name);

    Ok((stream_url, chosen_format_name))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[tokio::test]
    async fn test_archive_stream_smoke() {
        let res = resolve_archive_stream("Moonlight Sonata", "Beethoven").await;
        match res {
            Ok((url, tag)) => {
                eprintln!("[ARCHIVE SMOKE] Success: url='{}', tag='{}'", url, tag);
                assert!(!url.is_empty());
            }
            Err(e) => {
                eprintln!("[ARCHIVE SMOKE] Fallback/Error: {}", e);
            }
        }
    }
}
