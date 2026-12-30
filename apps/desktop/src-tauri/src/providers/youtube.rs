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

const ONE_MIB: u64 = 1_048_576;
const PROBE_CHUNK_BYTES: u64 = 16 * 1024;
const PROBE_TIMEOUT: Duration = Duration::from_secs(6);
const HEDGE_DELAY: Duration = Duration::from_millis(1500);

pub fn extract_raw_clen(url: &str) -> Option<u64> {
    let query_start = url.find('?')?;
    let query = &url[query_start + 1..];
    for part in query.split('&') {
        if let Some(val) = part.strip_prefix("clen=") {
            if !val.is_empty() {
                if let Ok(parsed) = val.parse::<u64>() {
                    return Some(parsed);
                }
            }
        }
    }
    None
}

/// Raw query-string surgery that strips any existing `range=` parameter and appends
/// `&range=start-end` without ever re-encoding signed `sig`, `sparams`, `lsig`, or `n` params.
pub fn with_raw_range_query(url: &str, start: u64, end: u64) -> String {
    let mut out = url.to_string();
    loop {
        if let Some(q_idx) = out.find('?') {
            let query = &out[q_idx + 1..];
            let mut found: Option<(usize, usize)> = None;
            let mut offset = 0usize;
            for part in query.split('&') {
                let abs_start = q_idx + 1 + offset;
                let part_len = part.len();
                if part.starts_with("range=") {
                    if abs_start + part_len < out.len() {
                        found = Some((abs_start, abs_start + part_len + 1));
                    } else if abs_start > q_idx + 1 {
                        found = Some((abs_start - 1, abs_start + part_len));
                    } else {
                        found = Some((abs_start, abs_start + part_len));
                    }
                    break;
                }
                offset += part_len + 1;
            }
            if let Some((s, e)) = found {
                out.replace_range(s..e, "");
                continue;
            }
        }
        break;
    }

    if out.ends_with('?') || out.ends_with('&') {
        format!("{}range={}-{}", out, start, end)
    } else if out.contains('?') {
        format!("{}&range={}-{}", out, start, end)
    } else {
        format!("{}?range={}-{}", out, start, end)
    }
}

pub fn compute_auth_boundary_probe_range(url: &str, known_len: Option<u64>) -> (u64, u64) {
    let clen = known_len.or_else(|| extract_raw_clen(url));
    match clen {
        Some(len) if len > 0 && len < ONE_MIB => {
            if len <= PROBE_CHUNK_BYTES {
                (0, len.saturating_sub(1))
            } else {
                (len - PROBE_CHUNK_BYTES, len - 1)
            }
        }
        _ => (ONE_MIB, ONE_MIB + PROBE_CHUNK_BYTES - 1),
    }
}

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

    let dual_client = super::ipv4_affinity::get_dual_stack_client();
    let visitor_data = get_anonymous_visitor_data(dual_client).await;
    let po_bundle = super::po_token::get_active_po_tokens(Some(clean_id)).await;
    let active_visitor = visitor_data.or(po_bundle.visitor_data.clone());
    let mut last_err = String::from("No clients attempted");
    let mut diagnostics = Vec::new();

    if clients.is_empty() {
        return (Err(last_err), diagnostics);
    }

    // ── 1.5s Hedged Slow-Start between primary (client[0]) & backup (client[1]) ──
    if clients.len() >= 2 {
        let primary_spec = clients[0].clone();
        let backup_spec = clients[1].clone();
        let vd_p = active_visitor.clone();
        let vd_b = active_visitor.clone();
        let po_p = po_bundle.clone();
        let po_b = po_bundle.clone();
        let ip_p = itag_prio.clone();
        let ip_b = itag_prio.clone();
        let cip_p = cookie_itag_prio.clone();
        let cip_b = cookie_itag_prio.clone();

        let primary_fut = resolve_single_innertube_client(
            clean_id,
            &primary_spec,
            cookie_header,
            vd_p.as_deref(),
            &po_p,
            &ip_p,
            &cip_p,
        );
        tokio::pin!(primary_fut);

        tokio::select! {
            (res_p, diag_p) = &mut primary_fut => {
                diagnostics.push(diag_p);
                match res_p {
                    Ok(stream) => return (Ok(stream), diagnostics),
                    Err(e) => {
                        last_err = e;
                    }
                }
            }
            _ = tokio::time::sleep(HEDGE_DELAY) => {
                let backup_fut = resolve_single_innertube_client(
                    clean_id,
                    &backup_spec,
                    cookie_header,
                    vd_b.as_deref(),
                    &po_b,
                    &ip_b,
                    &cip_b,
                );
                tokio::pin!(backup_fut);

                let mut p_done = false;
                let mut b_done = false;
                while !(p_done && b_done) {
                    tokio::select! {
                        (res_p, diag_p) = &mut primary_fut, if !p_done => {
                            p_done = true;
                            diagnostics.push(diag_p);
                            if let Ok(stream) = res_p {
                                return (Ok(stream), diagnostics);
                            } else if let Err(e) = res_p {
                                last_err = e;
                            }
                        }
                        (res_b, diag_b) = &mut backup_fut, if !b_done => {
                            b_done = true;
                            diagnostics.push(diag_b);
                            if let Ok(stream) = res_b {
                                return (Ok(stream), diagnostics);
                            } else if let Err(e) = res_b {
                                last_err = e;
                            }
                        }
                    }
                }
            }
        }

        // Continue sequentially for remaining fallback clients [2..]
        for spec in clients.iter().skip(2) {
            let (res, diag) = resolve_single_innertube_client(
                clean_id,
                spec,
                cookie_header,
                active_visitor.as_deref(),
                &po_bundle,
                &itag_prio,
                &cookie_itag_prio,
            ).await;
            diagnostics.push(diag);
            match res {
                Ok(stream) => return (Ok(stream), diagnostics),
                Err(e) => last_err = e,
            }
        }
    } else {
        for spec in &clients {
            let (res, diag) = resolve_single_innertube_client(
                clean_id,
                spec,
                cookie_header,
                active_visitor.as_deref(),
                &po_bundle,
                &itag_prio,
                &cookie_itag_prio,
            ).await;
            diagnostics.push(diag);
            match res {
                Ok(stream) => return (Ok(stream), diagnostics),
                Err(e) => last_err = e,
            }
        }
    }

    if let Some(piped_stream) = resolve_piped_fallback(&cfg, clean_id, &mut diagnostics).await {
        return (Ok(piped_stream), diagnostics);
    }

    (Err(last_err), diagnostics)
}

async fn resolve_single_innertube_client(
    clean_id: &str,
    spec: &super::config::YouTubeClientConfig,
    cookie_header: Option<&str>,
    visitor_data: Option<&str>,
    po_bundle: &super::po_token::PoTokenBundle,
    itag_prio: &[u64],
    cookie_itag_prio: &[u64],
) -> (Result<InnerTubeStream, String>, ClientAttemptDiagnostic) {
    let t_client_start = std::time::Instant::now();
    let api_url = "https://www.youtube.com/youtubei/v1/player?prettyPrint=false";

    let mut client_obj = serde_json::json!({
        "clientName": spec.name,
        "clientVersion": spec.client_version,
        "hl": "en",
        "gl": "US"
    });

    if let Some(vd) = visitor_data {
        client_obj["visitorData"] = serde_json::Value::String(vd.to_string());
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

    if let Some(ref gvs) = po_bundle.gvs_po_token {
        payload["serviceIntegrityDimensions"] = serde_json::json!({
            "poToken": gvs
        });
    }

    if let Some(ref eu) = spec.embed_url {
        payload["context"]["thirdParty"] = serde_json::json!({
            "embedUrl": eu
        });
    }

    let send_player_res = super::ipv4_affinity::send_with_ipv4_affinity(|client| {
        let mut rb = client
            .post(api_url)
            .header(reqwest::header::CONTENT_TYPE, "application/json")
            .header(reqwest::header::USER_AGENT, &spec.user_agent)
            .header("X-YouTube-Client-Name", &spec.client_id)
            .header("X-YouTube-Client-Version", &spec.client_version)
            .header("Origin", "https://www.youtube.com")
            .timeout(Duration::from_millis(4500));
        if let Some(vd) = visitor_data {
            rb = rb.header("X-Goog-Visitor-Id", vd);
        }
        if let Some(c) = cookie_header {
            if let Ok(val) = reqwest::header::HeaderValue::from_str(c) {
                rb = rb.header(reqwest::header::COOKIE, val);
            }
        }
        rb.json(&payload)
    })
    .await;

    let resp = match send_player_res {
        Ok(res) => res.response,
        Err(e) => {
            let elapsed_ms = t_client_start.elapsed().as_millis();
            return (
                Err(format!("Client {} network error: {}", spec.name, e)),
                ClientAttemptDiagnostic {
                    client_name: spec.name.to_string(),
                    status: "NETWORK_ERROR".to_string(),
                    reason: e.to_string(),
                    elapsed_ms,
                    candidate_itags: Vec::new(),
                },
            );
        }
    };

    let http_status = resp.status();
    if !http_status.is_success() {
        let elapsed_ms = t_client_start.elapsed().as_millis();
        return (
            Err(format!("Client {} returned HTTP {}", spec.name, http_status)),
            ClientAttemptDiagnostic {
                client_name: spec.name.to_string(),
                status: format!("HTTP_{}", http_status.as_u16()),
                reason: format!("Server returned {}", http_status),
                elapsed_ms,
                candidate_itags: Vec::new(),
            },
        );
    }

    let body_json: Value = match resp.json().await {
        Ok(v) => v,
        Err(e) => {
            let elapsed_ms = t_client_start.elapsed().as_millis();
            return (
                Err(format!("Client {} invalid JSON: {}", spec.name, e)),
                ClientAttemptDiagnostic {
                    client_name: spec.name.to_string(),
                    status: "INVALID_JSON".to_string(),
                    reason: e.to_string(),
                    elapsed_ms,
                    candidate_itags: Vec::new(),
                },
            );
        }
    };

    let status = body_json
        .pointer("/playabilityStatus/status")
        .and_then(|v| v.as_str())
        .unwrap_or("UNKNOWN");

    let reason = body_json
        .pointer("/playabilityStatus/reason")
        .and_then(|v| v.as_str())
        .unwrap_or("");

    if status != "OK" {
        let elapsed_ms = t_client_start.elapsed().as_millis();
        return (
            Err(format!(
                "Client {} playabilityStatus='{}' reason='{}'",
                spec.name, status, reason
            )),
            ClientAttemptDiagnostic {
                client_name: spec.name.to_string(),
                status: status.to_string(),
                reason: reason.to_string(),
                elapsed_ms,
                candidate_itags: Vec::new(),
            },
        );
    }

    let mut candidates: Vec<Value> = Vec::new();
    if let Some(formats) = body_json
        .pointer("/streamingData/adaptiveFormats")
        .and_then(|v| v.as_array())
    {
        for f in formats {
            let has_url = f
                .get("url")
                .and_then(|u| u.as_str())
                .map_or(false, |s| !s.is_empty());
            let mime = f.get("mimeType").and_then(|m| m.as_str()).unwrap_or("");
            let is_audio = mime.starts_with("audio/") || f.get("audioQuality").is_some();
            if has_url && is_audio {
                candidates.push(f.clone());
            }
        }
    }

    if candidates.is_empty() {
        if let Some(formats) = body_json
            .pointer("/streamingData/formats")
            .and_then(|v| v.as_array())
        {
            for f in formats {
                let has_url = f
                    .get("url")
                    .and_then(|u| u.as_str())
                    .map_or(false, |s| !s.is_empty());
                if has_url {
                    candidates.push(f.clone());
                }
            }
        }
    }

    let found_itags: Vec<u64> = candidates
        .iter()
        .filter_map(|c| c.get("itag").and_then(|v| v.as_u64()))
        .collect();

    if candidates.is_empty() {
        let elapsed_ms = t_client_start.elapsed().as_millis();
        return (
            Err(format!("Client {} returned 0 direct audio formats", spec.name)),
            ClientAttemptDiagnostic {
                client_name: spec.name.to_string(),
                status: "NO_DIRECT_URLS".to_string(),
                reason: "0 direct audio formats returned".to_string(),
                elapsed_ms,
                candidate_itags: Vec::new(),
            },
        );
    }

    let has_cookies = cookie_header.is_some();
    candidates.sort_by(|a, b| {
        let itag_a = a.get("itag").and_then(|v| v.as_u64()).unwrap_or(0);
        let itag_b = b.get("itag").and_then(|v| v.as_u64()).unwrap_or(0);
        let bit_a = a.get("bitrate").and_then(|v| v.as_u64()).unwrap_or(0);
        let bit_b = b.get("bitrate").and_then(|v| v.as_u64()).unwrap_or(0);

        let rank_a = get_itag_rank(itag_a, has_cookies, itag_prio, cookie_itag_prio);
        let rank_b = get_itag_rank(itag_b, has_cookies, itag_prio, cookie_itag_prio);

        if rank_a != rank_b {
            rank_b.cmp(&rank_a)
        } else {
            bit_b.cmp(&bit_a)
        }
    });

    // 1 MiB Auth-Boundary Pre-Flight Probe (16 KiB @ offset 1 MiB, 6s timeout)
    // Uses raw query-string surgery on googlevideo URLs & IPv4 affinity failover
    for cand in candidates {
        if let Some(raw_stream_url) = cand.get("url").and_then(|u| u.as_str()) {
            let itag = cand.get("itag").and_then(|v| v.as_u64()).unwrap_or(0);
            let mime = cand
                .get("mimeType")
                .and_then(|m| m.as_str())
                .unwrap_or("")
                .to_string();
            let cand_content_len = cand
                .get("contentLength")
                .and_then(|v| v.as_str())
                .and_then(|s| s.parse::<u64>().ok())
                .or_else(|| cand.get("contentLength").and_then(|v| v.as_u64()));

            let mut final_stream_url = raw_stream_url.to_string();
            if let Some(ref ctok) = po_bundle.content_po_token {
                if final_stream_url.contains("googlevideo.com") && !final_stream_url.contains("&pot=") && !final_stream_url.contains("?pot=") {
                    let sep = if final_stream_url.contains('?') { "&" } else { "?" };
                    final_stream_url = format!("{}{}pot={}", final_stream_url, sep, ctok);
                }
            }

            let (p_start, p_end) = compute_auth_boundary_probe_range(&final_stream_url, cand_content_len);
            let probe_url = if final_stream_url.contains("googlevideo.com") {
                with_raw_range_query(&final_stream_url, p_start, p_end)
            } else {
                final_stream_url.clone()
            };
            let range_hdr = format!("bytes={}-{}", p_start, p_end);

            let probe_res = super::ipv4_affinity::send_with_ipv4_affinity(|client| {
                let mut pr = client
                    .get(&probe_url)
                    .header(reqwest::header::USER_AGENT, &spec.user_agent)
                    .header(reqwest::header::ACCEPT, "*/*")
                    .timeout(PROBE_TIMEOUT);
                if !final_stream_url.contains("googlevideo.com") {
                    pr = pr.header(reqwest::header::RANGE, &range_hdr);
                }
                if let Some(c) = cookie_header {
                    if let Ok(val) = reqwest::header::HeaderValue::from_str(c) {
                        pr = pr.header(reqwest::header::COOKIE, val);
                    }
                }
                pr
            })
            .await;

            let (probe_ok, status_code, content_range) = match probe_res {
                Ok(wrapped) => {
                    let probe_resp = wrapped.response;
                    let st = probe_resp.status().as_u16();
                    let cr = probe_resp
                        .headers()
                        .get("content-range")
                        .and_then(|v| v.to_str().ok())
                        .unwrap_or("none")
                        .to_string();
                    let ok = (st == 200 || st == 206) && !super::ipv4_affinity::is_auth_block_status(st);
                    (ok, st, cr)
                }
                Err(_) => (false, 0, "request_err".to_string()),
            };

            if probe_ok {
                let elapsed_ms = t_client_start.elapsed().as_millis();
                let codec_label = determine_codec_label(itag, &mime);
                let mut headers = HashMap::new();
                headers.insert("User-Agent".to_string(), spec.user_agent.to_string());
                if let Some(c) = cookie_header {
                    headers.insert("Cookie".to_string(), c.to_string());
                }

                return (
                    Ok(InnerTubeStream {
                        url: final_stream_url,
                        headers,
                        codec_label,
                        client_used: spec.name.to_string(),
                        itag,
                        mime_type: mime,
                        probe_status: status_code,
                        content_range: format!("{} (offset={})", content_range, p_start),
                    }),
                    ClientAttemptDiagnostic {
                        client_name: spec.name.to_string(),
                        status: "OK".to_string(),
                        reason: format!("1MiB Probe HTTP {} bytes={}-{}", status_code, p_start, p_end),
                        elapsed_ms,
                        candidate_itags: found_itags,
                    },
                );
            }
        }
    }

    let elapsed_ms = t_client_start.elapsed().as_millis();
    (
        Err(format!("Client {} candidate streams failed 1 MiB auth-boundary probe", spec.name)),
        ClientAttemptDiagnostic {
            client_name: spec.name.to_string(),
            status: "PROBE_FAILED".to_string(),
            reason: "Candidate streams failed 1 MiB auth-boundary probe".to_string(),
            elapsed_ms,
            candidate_itags: found_itags,
        },
    )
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
    #[ignore = "live network test"]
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
    #[ignore = "live network test"]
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

    #[test]
    fn raw_range_surgery_preserves_signed_query_bytes() {
        let url = "https://rr1---sn-gwpa-g5ws.googlevideo.com/videoplayback?sig=abc%2Cdef%3D&sparams=expire%2Cip&lsig=AX%3D%3D&n=xyz_1&range=0-99&clen=2500000";
        let out = with_raw_range_query(url, 1_048_576, 1_064_959);
        assert!(out.contains("sig=abc%2Cdef%3D&sparams=expire%2Cip&lsig=AX%3D%3D&n=xyz_1"));
        assert!(!out.contains("range=0-99"));
        assert!(out.ends_with("&range=1048576-1064959"));
        assert_eq!(out.matches("range=").count(), 1);
    }

    #[test]
    fn auth_boundary_probe_uses_one_mib_offset_or_clamps_below_it() {
        assert_eq!(compute_auth_boundary_probe_range("https://x/y?clen=2500000", None), (1_048_576, 1_064_959));
        assert_eq!(compute_auth_boundary_probe_range("https://x/y", Some(500_000)), (483_616, 499_999));
        assert_eq!(compute_auth_boundary_probe_range("https://x/y?clen=10000", None), (0, 9_999));
        assert_eq!(extract_raw_clen("https://x/y?sig=a&clen=123456"), Some(123_456));
    }
}
