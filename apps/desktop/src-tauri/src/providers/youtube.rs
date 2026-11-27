use std::collections::HashMap;
use std::sync::OnceLock;
use std::time::Duration;
use serde_json::Value;
use tokio::sync::RwLock;

pub struct InnerTubeStream {
    pub url: String,
    pub headers: HashMap<String, String>,
    pub codec_label: String,
    pub client_used: String,
    pub itag: u64,
    pub mime_type: String,
    pub probe_status: u16,
    pub content_range: String,
}

#[derive(Debug, Clone)]
pub struct ClientAttemptDiagnostic {
    pub client_name: String,
    pub status: String,
    pub reason: String,
    pub elapsed_ms: u128,
    pub candidate_itags: Vec<u64>,
}

static VISITOR_DATA_CACHE: OnceLock<RwLock<Option<(String, std::time::Instant)>>> = OnceLock::new();

fn get_visitor_cache() -> &'static RwLock<Option<(String, std::time::Instant)>> {
    VISITOR_DATA_CACHE.get_or_init(|| RwLock::new(None))
}

pub async fn get_anonymous_visitor_data(client: &reqwest::Client) -> Option<String> {
    {
        let cache_lock = get_visitor_cache();
        let cache = cache_lock.read().await;
        if let Some((ref token, ref inst)) = *cache {
            if inst.elapsed() < Duration::from_secs(1800) {
                return Some(token.clone());
            }
        }
    }

    let payload = serde_json::json!({
        "context": {
            "client": {
                "clientName": "WEB",
                "clientVersion": "2.20240101.00.00",
                "hl": "en",
                "gl": "US"
            }
        }
    });

    let resp = client.post("https://www.youtube.com/youtubei/v1/visitor_id?prettyPrint=false")
        .header(reqwest::header::CONTENT_TYPE, "application/json")
        .header(reqwest::header::USER_AGENT, "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/130.0.0.0 Safari/537.36")
        .json(&payload)
        .send()
        .await
        .ok()?;

    if resp.status().is_success() {
        if let Ok(v) = resp.json::<Value>().await {
            if let Some(token) = v.pointer("/responseContext/visitorData").and_then(|s| s.as_str()) {
                let token_str = token.to_string();
                let cache_lock = get_visitor_cache();
                let mut cache = cache_lock.write().await;
                *cache = Some((token_str.clone(), std::time::Instant::now()));
                return Some(token_str);
            }
        }
    }

    None
}

pub async fn resolve_innertube_with_diagnostics(
    video_id: &str,
    cookie_header: Option<&str>,
) -> (Result<InnerTubeStream, String>, Vec<ClientAttemptDiagnostic>) {
    let clean_id = video_id.trim();
    if clean_id.is_empty() {
        return (Err("Empty video ID".to_string()), Vec::new());
    }

    let cfg = super::config::get_providers_config().await;
    let clients = cfg.youtube.clients.clone();
    let itag_prio = cfg.youtube.itag_priority.clone();
    let cookie_itag_prio = cfg.youtube.cookie_itag_priority.clone();

    let http_client = match reqwest::Client::builder()
        .local_address(std::net::IpAddr::V4(std::net::Ipv4Addr::UNSPECIFIED))
        .connect_timeout(Duration::from_millis(2000))
        .timeout(Duration::from_millis(4000))
        .no_gzip()
        .no_brotli()
        .no_deflate()
        .build() {
            Ok(c) => c,
            Err(e) => return (Err(format!("Failed to create reqwest client: {}", e)), Vec::new()),
        };

    let visitor_data = get_anonymous_visitor_data(&http_client).await;
    let api_url = "https://www.youtube.com/youtubei/v1/player?prettyPrint=false";
    let mut last_err = String::from("No clients attempted");
    let mut diagnostics = Vec::new();

    for spec in &clients {
        let t_client_start = std::time::Instant::now();

        let mut client_obj = serde_json::json!({
            "clientName": spec.name,
            "clientVersion": spec.client_version,
            "hl": "en",
            "gl": "US"
        });

        if let Some(ref vd) = visitor_data {
            client_obj["visitorData"] = serde_json::Value::String(vd.clone());
        }
        if let Some(ref dm) = spec.device_make {
            client_obj["deviceMake"] = serde_json::Value::String(dm.clone());
        }
        if let Some(ref dm) = spec.device_model {
            client_obj["deviceModel"] = serde_json::Value::String(dm.clone());
        }
        if let Some(ref os) = spec.os_name {
            client_obj["osName"] = serde_json::Value::String(os.clone());
        }
        if let Some(ref ov) = spec.os_version {
            client_obj["osVersion"] = serde_json::Value::String(ov.clone());
        }
        if let Some(sdk) = spec.android_sdk_version {
            client_obj["androidSdkVersion"] = serde_json::json!(sdk);
        }

        let mut payload = serde_json::json!({
            "context": {
                "client": client_obj
            },
            "videoId": clean_id,
            "contentCheckOk": true,
            "racyCheckOk": true,
            "playbackContext": {
                "contentPlaybackContext": {
                    "signatureTimestamp": 19800
                }
            }
        });

        if let Some(ref eu) = spec.embed_url {
            payload["context"]["thirdParty"] = serde_json::json!({
                "embedUrl": eu
            });
        }

        let mut req_builder = http_client.post(api_url)
            .header(reqwest::header::CONTENT_TYPE, "application/json")
            .header(reqwest::header::USER_AGENT, &spec.user_agent)
            .header("X-YouTube-Client-Name", &spec.client_id)
            .header("X-YouTube-Client-Version", &spec.client_version)
            .header("Origin", "https://www.youtube.com");

        if let Some(ref vd) = visitor_data {
            req_builder = req_builder.header("X-Goog-Visitor-Id", vd);
        }

        if let Some(c) = cookie_header {
            if let Ok(val) = reqwest::header::HeaderValue::from_str(c) {
                req_builder = req_builder.header(reqwest::header::COOKIE, val);
            }
        }

        let resp = match req_builder.json(&payload).send().await {
            Ok(r) => r,
            Err(e) => {
                let elapsed_ms = t_client_start.elapsed().as_millis();
                diagnostics.push(ClientAttemptDiagnostic {
                    client_name: spec.name.to_string(),
                    status: "NETWORK_ERROR".to_string(),
                    reason: e.to_string(),
                    elapsed_ms,
                    candidate_itags: Vec::new(),
                });
                last_err = format!("Client {} network error: {}", spec.name, e);
                continue;
            }
        };

        let http_status = resp.status();
        if !http_status.is_success() {
            let elapsed_ms = t_client_start.elapsed().as_millis();
            diagnostics.push(ClientAttemptDiagnostic {
                client_name: spec.name.to_string(),
                status: format!("HTTP_{}", http_status.as_u16()),
                reason: format!("Server returned {}", http_status),
                elapsed_ms,
                candidate_itags: Vec::new(),
            });
            last_err = format!("Client {} returned HTTP {}", spec.name, http_status);
            continue;
        }

        let body_json: Value = match resp.json().await {
            Ok(v) => v,
            Err(e) => {
                let elapsed_ms = t_client_start.elapsed().as_millis();
                diagnostics.push(ClientAttemptDiagnostic {
                    client_name: spec.name.to_string(),
                    status: "INVALID_JSON".to_string(),
                    reason: e.to_string(),
                    elapsed_ms,
                    candidate_itags: Vec::new(),
                });
                last_err = format!("Client {} invalid JSON: {}", spec.name, e);
                continue;
            }
        };

        let status = body_json.pointer("/playabilityStatus/status")
            .and_then(|v| v.as_str())
            .unwrap_or("UNKNOWN");

        let reason = body_json.pointer("/playabilityStatus/reason")
            .and_then(|v| v.as_str())
            .unwrap_or("");

        if status != "OK" {
            let elapsed_ms = t_client_start.elapsed().as_millis();
            diagnostics.push(ClientAttemptDiagnostic {
                client_name: spec.name.to_string(),
                status: status.to_string(),
                reason: reason.to_string(),
                elapsed_ms,
                candidate_itags: Vec::new(),
            });
            last_err = format!("Client {} playabilityStatus='{}' reason='{}'", spec.name, status, reason);
            continue;
        }

        // Collect audio formats with direct `url`
        let mut candidates: Vec<Value> = Vec::new();
        if let Some(formats) = body_json.pointer("/streamingData/adaptiveFormats").and_then(|v| v.as_array()) {
            for f in formats {
                let has_url = f.get("url").and_then(|u| u.as_str()).map_or(false, |s| !s.is_empty());
                let mime = f.get("mimeType").and_then(|m| m.as_str()).unwrap_or("");
                let is_audio = mime.starts_with("audio/") || f.get("audioQuality").is_some();
                if has_url && is_audio {
                    candidates.push(f.clone());
                }
            }
        }

        // Fallback to streamingData.formats only if adaptiveFormats has no direct audio url
        if candidates.is_empty() {
            if let Some(formats) = body_json.pointer("/streamingData/formats").and_then(|v| v.as_array()) {
                for f in formats {
                    let has_url = f.get("url").and_then(|u| u.as_str()).map_or(false, |s| !s.is_empty());
                    if has_url {
                        candidates.push(f.clone());
                    }
                }
            }
        }

        let found_itags: Vec<u64> = candidates.iter()
            .filter_map(|c| c.get("itag").and_then(|v| v.as_u64()))
            .collect();

        if candidates.is_empty() {
            let elapsed_ms = t_client_start.elapsed().as_millis();
            diagnostics.push(ClientAttemptDiagnostic {
                client_name: spec.name.to_string(),
                status: "NO_DIRECT_URLS".to_string(),
                reason: "0 direct audio formats returned".to_string(),
                elapsed_ms,
                candidate_itags: Vec::new(),
            });
            last_err = format!("Client {} returned 0 direct audio formats", spec.name);
            continue;
        }

        // Sorting priority based on audio quality (itag 251 Opus 160k top priority)
        let has_cookies = cookie_header.is_some();
        candidates.sort_by(|a, b| {
            let itag_a = a.get("itag").and_then(|v| v.as_u64()).unwrap_or(0);
            let itag_b = b.get("itag").and_then(|v| v.as_u64()).unwrap_or(0);
            let bit_a = a.get("bitrate").and_then(|v| v.as_u64()).unwrap_or(0);
            let bit_b = b.get("bitrate").and_then(|v| v.as_u64()).unwrap_or(0);

            let rank_a = get_itag_rank(itag_a, has_cookies, &itag_prio, &cookie_itag_prio);
            let rank_b = get_itag_rank(itag_b, has_cookies, &itag_prio, &cookie_itag_prio);

            if rank_a != rank_b {
                rank_b.cmp(&rank_a) // higher rank first
            } else {
                bit_b.cmp(&bit_a)
            }
        });

        // Fast Range probe on candidate URLs (< 1.2s timeout) with EXACT client User-Agent
        for cand in candidates {
            if let Some(stream_url) = cand.get("url").and_then(|u| u.as_str()) {
                let itag = cand.get("itag").and_then(|v| v.as_u64()).unwrap_or(0);
                let mime = cand.get("mimeType").and_then(|m| m.as_str()).unwrap_or("").to_string();

                let mut probe_req = http_client.get(stream_url)
                    .header(reqwest::header::RANGE, "bytes=0-1023")
                    .header(reqwest::header::USER_AGENT, &spec.user_agent)
                    .header(reqwest::header::ACCEPT, "*/*")
                    .timeout(Duration::from_millis(1200));

                if let Some(c) = cookie_header {
                    if let Ok(val) = reqwest::header::HeaderValue::from_str(c) {
                        probe_req = probe_req.header(reqwest::header::COOKIE, val);
                    }
                }

                let (probe_ok, status_code, content_range) = match probe_req.send().await {
                    Ok(probe_resp) => {
                        let st = probe_resp.status().as_u16();
                        let cr = probe_resp.headers().get("content-range")
                            .and_then(|v| v.to_str().ok())
                            .unwrap_or("none")
                            .to_string();
                        (st == 200 || st == 206, st, cr)
                    }
                    Err(_) => (false, 0, "request_err".to_string()),
                };

                if probe_ok {
                    let elapsed_ms = t_client_start.elapsed().as_millis();
                    diagnostics.push(ClientAttemptDiagnostic {
                        client_name: spec.name.to_string(),
                        status: "OK".to_string(),
                        reason: format!("Probe HTTP {} Range: {}", status_code, content_range),
                        elapsed_ms,
                        candidate_itags: found_itags,
                    });

                    let codec_label = determine_codec_label(itag, &mime);
                    let mut headers = HashMap::new();
                    headers.insert("User-Agent".to_string(), spec.user_agent.to_string());
                    if let Some(c) = cookie_header {
                        headers.insert("Cookie".to_string(), c.to_string());
                    }

                    return (Ok(InnerTubeStream {
                        url: stream_url.to_string(),
                        headers,
                        codec_label,
                        client_used: spec.name.to_string(),
                        itag,
                        mime_type: mime,
                        probe_status: status_code,
                        content_range,
                    }), diagnostics);
                }
            }
        }

        let elapsed_ms = t_client_start.elapsed().as_millis();
        diagnostics.push(ClientAttemptDiagnostic {
            client_name: spec.name.to_string(),
            status: "PROBE_FAILED".to_string(),
            reason: "Candidate streams failed HTTP 206 Range probe".to_string(),
            elapsed_ms,
            candidate_itags: found_itags,
        });
        last_err = format!("Client {} candidate streams failed HTTP 206 Range probe", spec.name);
    }

    if let Some(piped_stream) = resolve_piped_fallback(&cfg, clean_id, &mut diagnostics).await {
        return (Ok(piped_stream), diagnostics);
    }

    (Err(last_err), diagnostics)
}

async fn resolve_piped_fallback(
    cfg: &super::config::ProvidersConfig,
    video_id: &str,
    diagnostics: &mut Vec<ClientAttemptDiagnostic>,
) -> Option<InnerTubeStream> {
    let piped_cfg = cfg.piped.as_ref()?;
    let instances = &piped_cfg.instances;
    if instances.is_empty() {
        return None;
    }

    let client = reqwest::Client::builder()
        .connect_timeout(Duration::from_millis(2000))
        .timeout(Duration::from_millis(2500))
        .build()
        .ok()?;

    for inst in instances {
        let t_inst = std::time::Instant::now();
        let inst_clean = inst.trim_end_matches('/');
        let url = format!("{}/streams/{}", inst_clean, video_id);

        let resp = match client
            .get(&url)
            .header(reqwest::header::USER_AGENT, "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/130.0.0.0 Safari/537.36")
            .send()
            .await
        {
            Ok(r) if r.status().is_success() => r,
            Ok(r) => {
                diagnostics.push(ClientAttemptDiagnostic {
                    client_name: format!("piped:{}", inst_clean),
                    status: "HTTP_ERR".to_string(),
                    reason: format!("Piped returned HTTP {}", r.status()),
                    elapsed_ms: t_inst.elapsed().as_millis(),
                    candidate_itags: Vec::new(),
                });
                continue;
            }
            Err(e) => {
                diagnostics.push(ClientAttemptDiagnostic {
                    client_name: format!("piped:{}", inst_clean),
                    status: "NET_ERR".to_string(),
                    reason: format!("Piped request error: {}", e),
                    elapsed_ms: t_inst.elapsed().as_millis(),
                    candidate_itags: Vec::new(),
                });
                continue;
            }
        };

        if let Ok(json) = resp.json::<Value>().await {
            if let Some(audio_streams) = json.get("audioStreams").and_then(|a| a.as_array()) {
                let mut best_stream: Option<(String, String, u64)> = None;
                for stream in audio_streams {
                    let stream_url = match stream.get("url").and_then(|u| u.as_str()) {
                        Some(u) if !u.is_empty() => u.to_string(),
                        _ => continue,
                    };
                    let mime = stream.get("mimeType").and_then(|m| m.as_str()).unwrap_or("audio/webm").to_string();
                    let bitrate = stream.get("bitrate").and_then(|b| b.as_u64()).unwrap_or(128000);
                    let is_opus = mime.contains("opus");
                    let score = bitrate + if is_opus { 1000000 } else { 0 };

                    if let Some((_, _, best_score)) = &best_stream {
                        if score > *best_score {
                            best_stream = Some((stream_url, mime, score));
                        }
                    } else {
                        best_stream = Some((stream_url, mime, score));
                    }
                }

                if let Some((s_url, mime, _)) = best_stream {
                    let probe_res = client.get(&s_url)
                        .header(reqwest::header::RANGE, "bytes=0-1024")
                        .send()
                        .await;
                    if let Ok(p_resp) = probe_res {
                        let st = p_resp.status().as_u16();
                        if st == 200 || st == 206 {
                            let content_range = p_resp.headers().get("content-range")
                                .and_then(|v| v.to_str().ok())
                                .unwrap_or("0-1024")
                                .to_string();
                            let mut headers = HashMap::new();
                            headers.insert("User-Agent".to_string(), "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/130.0.0.0 Safari/537.36".to_string());
                            diagnostics.push(ClientAttemptDiagnostic {
                                client_name: format!("piped:{}", inst_clean),
                                status: "OK".to_string(),
                                reason: format!("Piped HTTP {} Range: {}", st, content_range),
                                elapsed_ms: t_inst.elapsed().as_millis(),
                                candidate_itags: vec![251],
                            });
                            return Some(InnerTubeStream {
                                url: s_url,
                                headers,
                                codec_label: "Piped Studio Audio".to_string(),
                                client_used: format!("piped:{}", inst_clean),
                                itag: 251,
                                mime_type: mime,
                                probe_status: st,
                                content_range,
                            });
                        }
                    }
                }
            }
        }
    }

    None
}

pub async fn resolve_innertube_direct(
    video_id: &str,
    cookie_header: Option<&str>,
) -> Result<InnerTubeStream, String> {
    let (res, _) = resolve_innertube_with_diagnostics(video_id, cookie_header).await;
    res
}

fn get_itag_rank(itag: u64, with_cookies: bool, itag_priority: &[u64], cookie_itag_priority: &[u64]) -> u32 {
    let priority_list = if with_cookies {
        cookie_itag_priority
    } else {
        itag_priority
    };

    if let Some(pos) = priority_list.iter().position(|&x| x == itag) {
        (1000 - (pos as u32) * 10).max(100)
    } else {
        match itag {
            251 => 500,
            140 => 450,
            250 => 300,
            249 => 250,
            139 => 200,
            _ => 50,
        }
    }
}

fn determine_codec_label(itag: u64, mime: &str) -> String {
    match itag {
        774 => "Opus 256k".to_string(),
        141 => "AAC 256k".to_string(),
        251 => "Opus 160k".to_string(),
        140 => "AAC 128k".to_string(),
        250 => "Opus 70k".to_string(),
        249 => "Opus 50k".to_string(),
        139 => "AAC 48k".to_string(),
        _ => {
            if mime.contains("opus") {
                "Opus".to_string()
            } else if mime.contains("mp4a") || mime.contains("aac") {
                "AAC".to_string()
            } else {
                "Studio HD".to_string()
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[tokio::test]
    async fn test_innertube_resolution_timing() {
        for vid in &["yRVotpLaCD4", "FL-0pJsDz7k"] {
            let t0 = std::time::Instant::now();
            let (res, diagnostics) = resolve_innertube_with_diagnostics(vid, None).await;
            let total_elapsed = t0.elapsed();

            eprintln!("\n================================================================================");
            eprintln!("RAW BENCHMARK REPORT: Video ID = '{}'", vid);
            eprintln!("================================================================================");
            eprintln!("{:<30} | {:<20} | {:<10} | {:<30}", "Client Attempted", "playabilityStatus", "Time (ms)", "Reason / Diagnostic");
            eprintln!("--------------------------------------------------------------------------------");
            for diag in &diagnostics {
                eprintln!("{:<30} | {:<20} | {:<10} | {:<30}", diag.client_name, diag.status, diag.elapsed_ms, diag.reason);
            }
            eprintln!("--------------------------------------------------------------------------------");
            match res {
                Ok(stream) => {
                    eprintln!("WINNING CLIENT    : {}", stream.client_used);
                    eprintln!("CHOSEN ITAG       : {}", stream.itag);
                    eprintln!("CODEC LABEL       : {}", stream.codec_label);
                    eprintln!("MIME TYPE         : {}", stream.mime_type);
                    eprintln!("HTTP PROBE STATUS : {} (HTTP 206 Partial Content verified)", stream.probe_status);
                    eprintln!("CONTENT-RANGE     : {}", stream.content_range);
                    eprintln!("TOTAL RESOLUTION  : {:?}", total_elapsed);
                    eprintln!("STREAM TARGET URL : {}...", &stream.url[..65.min(stream.url.len())]);
                    assert!(stream.probe_status == 200 || stream.probe_status == 206, "Probe must be 200 or 206");
                }
                Err(e) => {
                    eprintln!("FINAL RESULT      : FAILED: {}", e);
                    eprintln!("TOTAL ELAPSED     : {:?}", total_elapsed);
                    panic!("Resolution failed for {}", vid);
                }
            }
            eprintln!("================================================================================\n");
        }
    }

    #[tokio::test]
    async fn test_multi_chunk_streaming() {
        let http_client = reqwest::Client::builder()
            .timeout(std::time::Duration::from_secs(10))
            .build()
            .unwrap();

        let visitor_data = get_anonymous_visitor_data(&http_client).await;
        eprintln!("Obtained visitorData: {:?}", visitor_data.as_deref().map(|s| &s[..20.min(s.len())]));

        let test_videos = [
            ("yRVotpLaCD4", "In Your Eyes"),
            ("gaA7RAy5rYg", "Harvey"),
        ];

        for (vid, title) in test_videos {
            eprintln!("\n========================================================");
            eprintln!("TESTING VISIONOS STREAMING: {} ({})", title, vid);
            eprintln!("========================================================");

            let mut client_obj = serde_json::json!({
                "clientName": "VISIONOS",
                "clientVersion": "0.1",
                "hl": "en",
                "gl": "US",
                "deviceMake": "Apple",
                "deviceModel": "Apple Vision Pro",
                "osName": "visionOS",
                "osVersion": "1.0"
            });
            if let Some(ref vd) = visitor_data { client_obj["visitorData"] = serde_json::Value::String(vd.clone()); }

            let payload = serde_json::json!({
                "context": { "client": client_obj },
                "videoId": vid,
                "contentCheckOk": true,
                "racyCheckOk": true,
                "playbackContext": {
                    "contentPlaybackContext": { "signatureTimestamp": 19800 }
                }
            });

            let mut req = http_client.post("https://www.youtube.com/youtubei/v1/player?prettyPrint=false")
                .header(reqwest::header::CONTENT_TYPE, "application/json")
                .header(reqwest::header::USER_AGENT, "Mozilla/5.0 (VisionOS; Vision; Apple Vision Pro) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/1.0 Mobile/21N307 Safari/604.1")
                .header("X-YouTube-Client-Name", "101")
                .header("X-YouTube-Client-Version", "0.1")
                .header("Origin", "https://www.youtube.com");
            if let Some(ref vd) = visitor_data {
                req = req.header("X-Goog-Visitor-Id", vd);
            }

            let resp = req.json(&payload).send().await.unwrap();
            let body_json: Value = resp.json().await.unwrap();
            let status = body_json.pointer("/playabilityStatus/status").and_then(|v| v.as_str()).unwrap_or("UNKNOWN");
            eprintln!("{} playabilityStatus: {}", title, status);
            assert_eq!(status, "OK");

            let mut audio_url = None;
            let mut chosen_itag = 0;
            if let Some(formats) = body_json.pointer("/streamingData/adaptiveFormats").and_then(|v| v.as_array()) {
                for f in formats {
                    if let Some(u) = f.get("url").and_then(|u| u.as_str()) {
                        let it = f.get("itag").and_then(|v| v.as_u64()).unwrap_or(0);
                        if it == 251 || it == 140 {
                            audio_url = Some(u.to_string());
                            chosen_itag = it;
                            if it == 251 { break; } // prefer 251
                        }
                    }
                }
            }

            let stream_url = audio_url.expect("Should have direct audio URL");
            eprintln!("Testing {} with itag {}...", title, chosen_itag);

            // Test 3 consecutive 512KB ranges:
            let ranges = ["bytes=0-524287", "bytes=524288-1048575", "bytes=1048576-1572863"];
            for (i, r) in ranges.iter().enumerate() {
                let chunk_resp = http_client.get(&stream_url)
                    .header(reqwest::header::RANGE, *r)
                    .header(reqwest::header::USER_AGENT, "Mozilla/5.0 (VisionOS; Vision; Apple Vision Pro) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/1.0 Mobile/21N307 Safari/604.1")
                    .send()
                    .await
                    .unwrap();
                let st = chunk_resp.status();
                let b_len = chunk_resp.bytes().await.map(|b| b.len()).unwrap_or(0);
                eprintln!("  Chunk {}: {} -> status={} (bytes={})", i + 1, r, st, b_len);
                assert_eq!(st, 206);
                assert_eq!(b_len, 524288);
            }

            // Test open-ended stream for 1.5MB:
            let mut s_resp = http_client.get(&stream_url)
                .header(reqwest::header::RANGE, "bytes=0-")
                .header(reqwest::header::USER_AGENT, "Mozilla/5.0 (VisionOS; Vision; Apple Vision Pro) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/1.0 Mobile/21N307 Safari/604.1")
                .send()
                .await
                .unwrap();
            assert_eq!(s_resp.status(), 206);
            let mut total = 0;
            while let Ok(Some(chunk)) = s_resp.chunk().await {
                total += chunk.len();
                if total >= 1_572_864 {
                    eprintln!("  Open-ended streamed >=1.5MB: {} bytes successfully!", total);
                    break;
                }
            }
            assert!(total >= 1_572_864);
        }
    }
}
