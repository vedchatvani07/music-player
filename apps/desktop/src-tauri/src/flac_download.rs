use serde::{Deserialize, Serialize};
use std::collections::HashMap;
use std::io::{Read, Seek, SeekFrom};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Arc, OnceLock};
use std::time::{Duration, Instant, UNIX_EPOCH};
use tauri::{Emitter, Manager};
use tokio::io::{AsyncWriteExt, BufWriter};

const DISK_BUF_SIZE: usize = 512 * 1024;
const PARALLEL_THRESHOLD_BYTES: u64 = 2 * 1024 * 1024;
const PARALLEL_CHUNKS: usize = 4;
const CHUNK_IDLE_TIMEOUT: Duration = Duration::from_secs(15);
const PROGRESS_THROTTLE_MS: u64 = 150;
const SINGLE_STREAM_MAX_RETRIES: usize = 4; // 1 initial attempt + 4 retries

static SHARED_DOWNLOAD_CLIENT: OnceLock<reqwest::Client> = OnceLock::new();

pub fn shared_download_client() -> &'static reqwest::Client {
    SHARED_DOWNLOAD_CLIENT.get_or_init(|| {
        reqwest::Client::builder()
            .pool_max_idle_per_host(8)
            .tcp_nodelay(true)
            .tcp_keepalive(Some(Duration::from_secs(30)))
            .http2_keep_alive_interval(Some(Duration::from_secs(15)))
            .connect_timeout(Duration::from_secs(15))
            // No global total-request timeout so large 200+ MB Hi-Res FLAC downloads stream unimpeded
            .build()
            .unwrap_or_else(|_| reqwest::Client::new())
    })
}

#[derive(Serialize, Deserialize, Clone, Debug)]
pub struct DownloadedFlacEntry {
    pub title: String,
    pub artist: String,
    #[serde(default)]
    pub album: Option<String>,
    #[serde(default)]
    pub thumbnail: Option<String>,
    pub file_name: String,
    pub file_size: u64,
    pub modified_ms: u64,
    pub local_path: String,
    #[serde(default)]
    pub track_id: Option<String>,
}

#[derive(Serialize, Deserialize, Clone, Debug, Default)]
struct FlacMetaRecord {
    #[serde(default)]
    track_id: Option<String>,
    #[serde(default)]
    title: Option<String>,
    #[serde(default)]
    artist: Option<String>,
    #[serde(default)]
    album: Option<String>,
    #[serde(default)]
    thumbnail: Option<String>,
    #[serde(default)]
    local_path: Option<String>,
}

#[derive(Serialize, Deserialize, Clone, Debug)]
struct FlacSidecarRecord {
    track_id: Option<String>,
    title: String,
    artist: String,
    local_path: String,
}

#[derive(Serialize, Clone, Debug)]
#[serde(rename_all = "camelCase")]
struct DownloadProgressPayload {
    track_id: String,
    kind: &'static str,
    status: &'static str,
    bytes_downloaded: u64,
    total_bytes: u64,
    percent: f64,
    #[serde(skip_serializing_if = "Option::is_none")]
    error: Option<String>,
}

#[derive(Default, Debug, Clone)]
pub struct EmbeddedFlacMeta {
    pub title: Option<String>,
    pub artist: Option<String>,
    pub album: Option<String>,
    pub thumbnail: Option<String>,
}

const FLAC_META_MANIFEST: &str = ".melo_flac_meta.json";
const FLAC_SIDECAR_INDEX: &str = ".melo_flac_index.json";

fn read_flac_meta_manifest(dir: &Path) -> HashMap<String, FlacMetaRecord> {
    let manifest_path = dir.join(FLAC_META_MANIFEST);
    let Ok(raw) = std::fs::read_to_string(&manifest_path) else {
        return HashMap::new();
    };
    serde_json::from_str::<HashMap<String, FlacMetaRecord>>(&raw).unwrap_or_default()
}

fn write_flac_meta_manifest(dir: &Path, map: &HashMap<String, FlacMetaRecord>) {
    let manifest_path = dir.join(FLAC_META_MANIFEST);
    if let Ok(json) = serde_json::to_string_pretty(map) {
        let _ = std::fs::write(&manifest_path, json);
    }
}

fn read_flac_sidecar_index(dir: &Path) -> HashMap<String, FlacSidecarRecord> {
    let index_path = dir.join(FLAC_SIDECAR_INDEX);
    let Ok(raw) = std::fs::read_to_string(&index_path) else {
        return HashMap::new();
    };
    serde_json::from_str::<HashMap<String, FlacSidecarRecord>>(&raw).unwrap_or_default()
}

fn write_flac_sidecar_index(dir: &Path, map: &HashMap<String, FlacSidecarRecord>) {
    let index_path = dir.join(FLAC_SIDECAR_INDEX);
    if let Ok(json) = serde_json::to_string_pretty(map) {
        let _ = std::fs::write(&index_path, json);
    }
}

fn clean_opt_str(val: Option<String>) -> Option<String> {
    val.map(|s| s.trim().to_string()).filter(|s| !s.is_empty())
}

pub fn base64_encode(input: &[u8]) -> String {
    const TABLE: &[u8; 64] = b"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
    if input.is_empty() {
        return String::new();
    }
    let mut out = String::with_capacity(((input.len() + 2) / 3) * 4);
    let mut i = 0;
    while i < input.len() {
        let b0 = input[i];
        let b1 = if i + 1 < input.len() { input[i + 1] } else { 0 };
        let b2 = if i + 2 < input.len() { input[i + 2] } else { 0 };
        let triple = ((b0 as u32) << 16) | ((b1 as u32) << 8) | (b2 as u32);

        out.push(TABLE[((triple >> 18) & 0x3F) as usize] as char);
        out.push(TABLE[((triple >> 12) & 0x3F) as usize] as char);
        if i + 1 < input.len() {
            out.push(TABLE[((triple >> 6) & 0x3F) as usize] as char);
        } else {
            out.push('=');
        }
        if i + 2 < input.len() {
            out.push(TABLE[(triple & 0x3F) as usize] as char);
        } else {
            out.push('=');
        }
        i += 3;
    }
    out
}

fn read_u32_le(buf: &[u8], offset: usize) -> Option<usize> {
    let slice = buf.get(offset..offset + 4)?;
    Some(u32::from_le_bytes([slice[0], slice[1], slice[2], slice[3]]) as usize)
}

fn read_u32_be(buf: &[u8], offset: usize) -> Option<usize> {
    let slice = buf.get(offset..offset + 4)?;
    Some(u32::from_be_bytes([slice[0], slice[1], slice[2], slice[3]]) as usize)
}

fn parse_vorbis_comment_block(data: &[u8], meta: &mut EmbeddedFlacMeta) {
    let Some(vendor_len) = read_u32_le(data, 0) else {
        return;
    };
    let mut pos = 4usize.saturating_add(vendor_len);
    let Some(comment_count) = read_u32_le(data, pos) else {
        return;
    };
    pos = pos.saturating_add(4);

    let mut fallback_album_artist: Option<String> = None;
    for _ in 0..comment_count.min(512) {
        let Some(len) = read_u32_le(data, pos) else {
            break;
        };
        pos = pos.saturating_add(4);
        let Some(comment_bytes) = data.get(pos..pos.saturating_add(len)) else {
            break;
        };
        pos = pos.saturating_add(len);

        if let Ok(entry) = std::str::from_utf8(comment_bytes) {
            if let Some((k, v)) = entry.split_once('=') {
                let value = v.trim();
                if value.is_empty() {
                    continue;
                }
                if k.eq_ignore_ascii_case("TITLE") && meta.title.is_none() {
                    meta.title = Some(value.to_string());
                } else if k.eq_ignore_ascii_case("ARTIST") && meta.artist.is_none() {
                    meta.artist = Some(value.to_string());
                } else if k.eq_ignore_ascii_case("ALBUMARTIST") && fallback_album_artist.is_none() {
                    fallback_album_artist = Some(value.to_string());
                } else if k.eq_ignore_ascii_case("ALBUM") && meta.album.is_none() {
                    meta.album = Some(value.to_string());
                }
            }
        }
    }
    if meta.artist.is_none() {
        meta.artist = fallback_album_artist;
    }
}

fn parse_flac_picture_block(data: &[u8]) -> Option<(u32, String)> {
    let pic_type = u32::from_be_bytes([
        *data.first()?,
        *data.get(1)?,
        *data.get(2)?,
        *data.get(3)?,
    ]);
    let mut pos = 4usize;

    let mime_len = read_u32_be(data, pos)?;
    pos = pos.saturating_add(4);
    let mime_bytes = data.get(pos..pos.saturating_add(mime_len))?;
    pos = pos.saturating_add(mime_len);
    let mime_raw = std::str::from_utf8(mime_bytes).unwrap_or("image/jpeg").trim();

    let desc_len = read_u32_be(data, pos)?;
    pos = pos.saturating_add(4).saturating_add(desc_len);
    // width(4) + height(4) + depth(4) + colors(4) = 16 bytes
    pos = pos.saturating_add(16);

    let data_len = read_u32_be(data, pos)?;
    pos = pos.saturating_add(4);
    let img_bytes = data.get(pos..pos.saturating_add(data_len))?;
    if img_bytes.is_empty() {
        return None;
    }

    if mime_raw == "-->" {
        let link = std::str::from_utf8(img_bytes).ok()?.trim().to_string();
        if link.starts_with("http://") || link.starts_with("https://") {
            return Some((pic_type, link));
        }
        return None;
    }

    let mime = if mime_raw.starts_with("image/") {
        mime_raw
    } else if img_bytes.starts_with(&[0x89, 0x50, 0x4E, 0x47]) {
        "image/png"
    } else {
        "image/jpeg"
    };

    Some((pic_type, format!("data:{};base64,{}", mime, base64_encode(img_bytes))))
}

/// Reads native FLAC `VORBIS_COMMENT` (type 4) and `PICTURE` (type 6) blocks directly from file headers.
pub fn parse_flac_embedded_metadata(path: &Path) -> EmbeddedFlacMeta {
    let mut meta = EmbeddedFlacMeta::default();
    let Ok(mut file) = std::fs::File::open(path) else {
        return meta;
    };

    let mut magic = [0u8; 4];
    if file.read_exact(&mut magic).is_err() || magic != [0x66, 0x4C, 0x61, 0x43] {
        return meta;
    }

    let mut parsed_comments = false;
    let mut has_front_cover = false;

    for _ in 0..64 {
        let mut header = [0u8; 4];
        if file.read_exact(&mut header).is_err() {
            break;
        }
        let is_last = (header[0] & 0x80) != 0;
        let block_type = header[0] & 0x7F;
        let block_len =
            ((header[1] as usize) << 16) | ((header[2] as usize) << 8) | (header[3] as usize);

        let should_read = (block_type == 4 && !parsed_comments && block_len <= 1024 * 1024)
            || (block_type == 6 && !has_front_cover && block_len <= 16 * 1024 * 1024);

        if should_read && block_len > 0 {
            let mut buf = vec![0u8; block_len];
            if file.read_exact(&mut buf).is_err() {
                break;
            }
            if block_type == 4 {
                parse_vorbis_comment_block(&buf, &mut meta);
                parsed_comments = true;
            } else if block_type == 6 {
                if let Some((pic_type, uri)) = parse_flac_picture_block(&buf) {
                    if pic_type == 3 {
                        meta.thumbnail = Some(uri);
                        has_front_cover = true;
                    } else if meta.thumbnail.is_none() {
                        meta.thumbnail = Some(uri);
                    }
                }
            }
        } else if file.seek(SeekFrom::Current(block_len as i64)).is_err() {
            break;
        }

        if is_last || (parsed_comments && has_front_cover) {
            break;
        }
    }

    meta
}

/// Sanitizes an arbitrary track/artist title into a valid `.flac` filename for Windows & macOS.
pub fn sanitize_flac_filename(raw_name: &str) -> String {
    let trimmed = raw_name.trim().replace("..", "");
    let without_ext = if trimmed.to_ascii_lowercase().ends_with(".flac") {
        &trimmed[..trimmed.len() - 5]
    } else {
        &trimmed
    };

    let cleaned: String = without_ext
        .chars()
        .map(|ch| match ch {
            '<' | '>' | ':' | '"' | '/' | '\\' | '|' | '?' | '*' => '_',
            c if c.is_control() => ' ',
            c => c,
        })
        .collect();

    let collapsed = cleaned
        .split_whitespace()
        .collect::<Vec<_>>()
        .join(" ")
        .trim_matches(|c: char| c == '.' || c == ' ')
        .to_string();

    let base = if collapsed.is_empty() || collapsed.chars().all(|c| c == '_' || c == '.' || c == ' ')
    {
        "Track".to_string()
    } else if collapsed.chars().count() > 140 {
        collapsed.chars().take(140).collect()
    } else {
        collapsed
    };

    format!("{}.flac", base)
}

pub fn parse_flac_artist_title(stem: &str) -> (String, String) {
    if let Some((artist, title)) = stem.split_once(" - ") {
        let a = artist.trim();
        let t = title.trim();
        if !a.is_empty() && !t.is_empty() {
            return (a.to_string(), t.to_string());
        }
    }
    ("Local FLAC".to_string(), stem.trim().to_string())
}

pub fn verify_flac_magic_header(path: &Path) -> Result<bool, String> {
    let mut file =
        std::fs::File::open(path).map_err(|e| format!("Could not verify downloaded file: {}", e))?;
    let meta_len = file.metadata().map(|m| m.len()).unwrap_or(0);
    if meta_len < 64 {
        return Ok(false);
    }
    let mut header = [0u8; 4];
    if file.read_exact(&mut header).is_err() {
        return Ok(false);
    }
    Ok(header == [0x66, 0x4C, 0x61, 0x43]) // "fLaC"
}

fn parse_content_range_total(header_val: &str) -> Option<u64> {
    let slash_pos = header_val.rfind('/')?;
    let total_str = header_val[slash_pos + 1..].trim();
    if total_str == "*" {
        return None;
    }
    total_str.parse::<u64>().ok()
}

pub fn compute_parallel_ranges(total_len: u64, parts: usize) -> Vec<(u64, u64)> {
    if total_len == 0 || parts <= 1 {
        return vec![(0, total_len.saturating_sub(1))];
    }
    let chunk_size = total_len / parts as u64;
    if chunk_size == 0 {
        return vec![(0, total_len - 1)];
    }
    let mut ranges = Vec::with_capacity(parts);
    let mut start = 0u64;
    for idx in 0..parts {
        let end = if idx == parts - 1 {
            total_len - 1
        } else {
            start + chunk_size - 1
        };
        ranges.push((start, end));
        start = end + 1;
    }
    ranges
}

fn compute_progress_percent(bytes_downloaded: u64, total_bytes: u64) -> f64 {
    if total_bytes == 0 {
        return 0.0;
    }
    let pct = (bytes_downloaded as f64 / total_bytes as f64) * 100.0;
    pct.clamp(0.0, 100.0)
}

fn resolve_downloads_dir(app: &tauri::AppHandle) -> Result<PathBuf, String> {
    if let Ok(dir) = app.path().download_dir() {
        return Ok(dir);
    }
    if let Ok(profile) = std::env::var("USERPROFILE") {
        return Ok(PathBuf::from(profile).join("Downloads"));
    }
    if let Ok(home) = std::env::var("HOME") {
        return Ok(PathBuf::from(home).join("Downloads"));
    }
    Err("Could not locate your Downloads folder.".to_string())
}

fn resolve_flac_target_dir(
    app: &tauri::AppHandle,
    custom_dir: Option<String>,
) -> Result<PathBuf, String> {
    if let Some(dir) = custom_dir {
        let clean = dir.trim();
        if !clean.is_empty() {
            return Ok(PathBuf::from(clean));
        }
    }
    Ok(resolve_downloads_dir(app)?.join("MELØ FLAC"))
}

fn unique_target_path(dir: &Path, filename: &str) -> PathBuf {
    let candidate = dir.join(filename);
    if !candidate.exists() {
        return candidate;
    }

    let stem = Path::new(filename)
        .file_stem()
        .and_then(|s| s.to_str())
        .unwrap_or("Track");

    for idx in 1..=999 {
        let alt = dir.join(format!("{} ({}).flac", stem, idx));
        if !alt.exists() {
            return alt;
        }
    }
    dir.join(format!(
        "{}_{}.flac",
        stem,
        std::time::SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .map(|d| d.as_secs())
            .unwrap_or(0)
    ))
}

fn emit_download_event(
    app: &tauri::AppHandle,
    progress_id: &str,
    kind: &'static str,
    status: &'static str,
    bytes_downloaded: u64,
    total_bytes: u64,
    error: Option<String>,
) {
    let percent = if status == "complete" {
        100.0
    } else {
        compute_progress_percent(bytes_downloaded, total_bytes)
    };
    let _ = app.emit(
        "download-progress",
        DownloadProgressPayload {
            track_id: progress_id.to_string(),
            kind,
            status,
            bytes_downloaded,
            total_bytes,
            percent,
            error,
        },
    );
}

async fn probe_parallel_support(
    client: &reqwest::Client,
    url: &str,
    user_agent: Option<&str>,
) -> Option<u64> {
    let mut head_req = client.head(url);
    if let Some(ua) = user_agent {
        if !url.contains("127.0.0.1") {
            head_req = head_req.header("User-Agent", ua);
        }
    }

    if let Ok(resp) = tokio::time::timeout(Duration::from_secs(5), head_req.send()).await {
        if let Ok(r) = resp {
            if r.status().is_success() {
                let accepts_bytes = r
                    .headers()
                    .get(reqwest::header::ACCEPT_RANGES)
                    .and_then(|v| v.to_str().ok())
                    .map(|v| v.to_ascii_lowercase().contains("bytes"))
                    .unwrap_or(false);
                if accepts_bytes {
                    if let Some(len) = r
                        .headers()
                        .get(reqwest::header::CONTENT_LENGTH)
                        .and_then(|v| v.to_str().ok())
                        .and_then(|s| s.parse::<u64>().ok())
                    {
                        if len >= PARALLEL_THRESHOLD_BYTES {
                            return Some(len);
                        }
                    }
                }
            }
        }
    }

    None
}

async fn download_parallel_to_path(
    app: &tauri::AppHandle,
    client: &reqwest::Client,
    url: &str,
    dest_path: &Path,
    total_len: u64,
    progress_id: &str,
    kind: &'static str,
    user_agent: Option<&str>,
) -> Result<u64, String> {
    let ranges = compute_parallel_ranges(total_len, PARALLEL_CHUNKS);
    let chunk_paths: Vec<PathBuf> = (0..ranges.len())
        .map(|i| PathBuf::from(format!("{}.chunk{}", dest_path.to_string_lossy(), i)))
        .collect();

    let total_downloaded = Arc::new(AtomicU64::new(0));
    let last_emit_ms = Arc::new(AtomicU64::new(0));
    let start_instant = Instant::now();

    let mut handles = Vec::with_capacity(ranges.len());
    for (idx, &(start, end)) in ranges.iter().enumerate() {
        let client_ref = client.clone();
        let url_owned = url.to_string();
        let chunk_path = chunk_paths[idx].clone();
        let ua_owned = user_agent.map(|s| s.to_string());
        let app_handle = app.clone();
        let progress_counter = Arc::clone(&total_downloaded);
        let emit_tracker = Arc::clone(&last_emit_ms);
        let pid = progress_id.to_string();

        handles.push(tokio::spawn(async move {
            let expected_chunk_len = end - start + 1;
            for attempt in 0..3usize {
                if attempt > 0 {
                    tokio::time::sleep(Duration::from_millis(250 * attempt as u64)).await;
                }
                let mut req = client_ref
                    .get(&url_owned)
                    .header(reqwest::header::RANGE, format!("bytes={}-{}", start, end));
                if let Some(ref ua) = ua_owned {
                    if !url_owned.contains("127.0.0.1") {
                        req = req.header("User-Agent", ua);
                    }
                }

                let Ok(Ok(mut resp)) =
                    tokio::time::timeout(CHUNK_IDLE_TIMEOUT, req.send()).await
                else {
                    continue;
                };
                if resp.status() != reqwest::StatusCode::PARTIAL_CONTENT {
                    return Err("Server rejected parallel byte range.".to_string());
                }

                let raw_file = tokio::fs::File::create(&chunk_path)
                    .await
                    .map_err(|e| format!("Chunk create failed: {}", e))?;
                let mut writer = BufWriter::with_capacity(DISK_BUF_SIZE, raw_file);
                let mut written_this_attempt = 0u64;
                let mut ok = true;

                loop {
                    match tokio::time::timeout(CHUNK_IDLE_TIMEOUT, resp.chunk()).await {
                        Ok(Ok(Some(chunk))) => {
                            if writer.write_all(&chunk).await.is_err() {
                                ok = false;
                                break;
                            }
                            let len = chunk.len() as u64;
                            written_this_attempt += len;
                            let total_now =
                                progress_counter.fetch_add(len, Ordering::Relaxed) + len;
                            let elapsed_ms = start_instant.elapsed().as_millis() as u64;
                            let prev_emit = emit_tracker.load(Ordering::Relaxed);
                            if elapsed_ms.saturating_sub(prev_emit) >= PROGRESS_THROTTLE_MS
                                && emit_tracker
                                    .compare_exchange(
                                        prev_emit,
                                        elapsed_ms,
                                        Ordering::Relaxed,
                                        Ordering::Relaxed,
                                    )
                                    .is_ok()
                            {
                                emit_download_event(
                                    &app_handle,
                                    &pid,
                                    kind,
                                    "progress",
                                    total_now.min(total_len),
                                    total_len,
                                    None,
                                );
                            }
                        }
                        Ok(Ok(None)) => break,
                        Ok(Err(_)) | Err(_) => {
                            ok = false;
                            break;
                        }
                    }
                }

                let _ = writer.flush().await;
                if ok && written_this_attempt == expected_chunk_len {
                    return Ok::<u64, String>(written_this_attempt);
                }

                if written_this_attempt > 0 {
                    progress_counter.fetch_sub(written_this_attempt, Ordering::Relaxed);
                }
            }

            Err("Parallel chunk download failed.".to_string())
        }));
    }

    let mut all_ok = true;
    for handle in handles {
        match handle.await {
            Ok(Ok(_)) => {}
            _ => all_ok = false,
        }
    }

    if !all_ok {
        for p in &chunk_paths {
            let _ = tokio::fs::remove_file(p).await;
        }
        return Err("Parallel chunk transfer incomplete.".to_string());
    }

    // Merge chunk temp files sequentially into `.part` via 512 KB buffered I/O
    let out_file = tokio::fs::File::create(dest_path)
        .await
        .map_err(|e| format!("Could not create target file: {}", e))?;
    let mut writer = BufWriter::with_capacity(DISK_BUF_SIZE, out_file);
    let mut merged_bytes = 0u64;

    for p in &chunk_paths {
        let mut src = tokio::fs::File::open(p)
            .await
            .map_err(|e| format!("Chunk read failed: {}", e))?;
        let copied = tokio::io::copy(&mut src, &mut writer)
            .await
            .map_err(|e| format!("Chunk merge failed: {}", e))?;
        merged_bytes += copied;
        drop(src);
        let _ = tokio::fs::remove_file(p).await;
    }

    writer
        .flush()
        .await
        .map_err(|e| format!("Flush failed: {}", e))?;

    if merged_bytes != total_len {
        let _ = tokio::fs::remove_file(dest_path).await;
        return Err("Downloaded size mismatch after chunk merge.".to_string());
    }

    Ok(merged_bytes)
}

async fn download_single_stream_with_resume(
    app: &tauri::AppHandle,
    client: &reqwest::Client,
    url: &str,
    dest_path: &Path,
    progress_id: &str,
    kind: &'static str,
    user_agent: Option<&str>,
) -> Result<(u64, u64), String> {
    let mut bytes_written: u64 = 0;
    let mut expected_total: Option<u64> = None;
    let mut completed = false;
    let mut last_err = String::from("Download interrupted before completion.");
    let mut last_emit = Instant::now() - Duration::from_millis(PROGRESS_THROTTLE_MS + 50);

    let max_attempts = SINGLE_STREAM_MAX_RETRIES + 1;
    for attempt in 0..max_attempts {
        if attempt > 0 {
            let backoff_ms = 400 * (attempt as u64);
            tokio::time::sleep(Duration::from_millis(backoff_ms)).await;
        }

        let mut req = client.get(url);
        if let Some(ua) = user_agent {
            if !url.contains("127.0.0.1") {
                req = req.header("User-Agent", ua);
            }
        }
        let requesting_range = bytes_written > 0;
        if requesting_range {
            req = req.header(reqwest::header::RANGE, format!("bytes={}-", bytes_written));
        }

        let mut response = match tokio::time::timeout(CHUNK_IDLE_TIMEOUT, req.send()).await {
            Ok(Ok(r)) => r,
            Ok(Err(_)) => {
                last_err = "Could not connect to download server.".to_string();
                continue;
            }
            Err(_) => {
                last_err = "Download connection timed out waiting for server.".to_string();
                continue;
            }
        };

        let status = response.status();
        if status == reqwest::StatusCode::RANGE_NOT_SATISFIABLE {
            if let Some(total) = expected_total {
                if bytes_written >= total {
                    completed = true;
                    break;
                }
            }
            bytes_written = 0;
            let _ = tokio::fs::remove_file(dest_path).await;
            continue;
        }

        if !status.is_success() {
            last_err = "Server could not provide the requested audio file.".to_string();
            continue;
        }

        let is_partial = status == reqwest::StatusCode::PARTIAL_CONTENT;
        if let Some(cr) = response
            .headers()
            .get(reqwest::header::CONTENT_RANGE)
            .and_then(|v| v.to_str().ok())
        {
            if let Some(total) = parse_content_range_total(cr) {
                expected_total = Some(total);
            }
        } else if !is_partial {
            if let Some(cl) = response.content_length() {
                expected_total = Some(cl);
            }
        }

        let raw_file = if requesting_range && is_partial {
            tokio::fs::OpenOptions::new()
                .create(true)
                .append(true)
                .open(dest_path)
                .await
                .map_err(|e| format!("Could not resume file: {}", e))?
        } else {
            // Restart cleanly on HTTP 200 OK
            bytes_written = 0;
            tokio::fs::File::create(dest_path)
                .await
                .map_err(|e| format!("Could not create file: {}", e))?
        };
        let mut writer = BufWriter::with_capacity(DISK_BUF_SIZE, raw_file);

        let mut stream_ok = true;
        loop {
            match tokio::time::timeout(CHUNK_IDLE_TIMEOUT, response.chunk()).await {
                Ok(Ok(Some(chunk))) => {
                    if let Err(e) = writer.write_all(&chunk).await {
                        let _ = tokio::fs::remove_file(dest_path).await;
                        return Err(format!("Could not write file: {}", e));
                    }
                    bytes_written += chunk.len() as u64;
                    if last_emit.elapsed() >= Duration::from_millis(PROGRESS_THROTTLE_MS) {
                        last_emit = Instant::now();
                        emit_download_event(
                            app,
                            progress_id,
                            kind,
                            "progress",
                            bytes_written,
                            expected_total.unwrap_or(0),
                            None,
                        );
                    }
                }
                Ok(Ok(None)) => break,
                Ok(Err(_)) => {
                    stream_ok = false;
                    last_err = "Download interrupted before completion.".to_string();
                    break;
                }
                Err(_) => {
                    stream_ok = false;
                    last_err = "Download stalled for 15s waiting for data.".to_string();
                    break;
                }
            }
        }

        let _ = writer.flush().await;
        drop(writer);

        let all_bytes_received = match expected_total {
            Some(total) => bytes_written >= total,
            None => stream_ok && bytes_written > 0,
        };

        if stream_ok && all_bytes_received {
            completed = true;
            break;
        }
    }

    if !completed || expected_total.map_or(false, |total| bytes_written != total) {
        let _ = tokio::fs::remove_file(dest_path).await;
        return Err(last_err);
    }

    Ok((bytes_written, expected_total.unwrap_or(bytes_written)))
}

/// Downloads an audio stream to `dest_path` using a pooled HTTP client, 4-way parallel
/// range chunks when supported (>= 2 MB), 512 KB buffered disk I/O, and clean single-stream
/// resume with per-chunk 15s stall recovery.
pub async fn stream_url_to_file_fast(
    app: &tauri::AppHandle,
    url: &str,
    dest_path: &Path,
    progress_id: &str,
    kind: &'static str,
    user_agent: Option<&str>,
) -> Result<(u64, u64), String> {
    emit_download_event(app, progress_id, kind, "progress", 0, 0, None);
    let client = shared_download_client();

    if let Some(total_len) = probe_parallel_support(client, url, user_agent).await {
        if let Ok(written) = download_parallel_to_path(
            app,
            client,
            url,
            dest_path,
            total_len,
            progress_id,
            kind,
            user_agent,
        )
        .await
        {
            return Ok((written, total_len));
        }
    }

    download_single_stream_with_resume(
        app,
        client,
        url,
        dest_path,
        progress_id,
        kind,
        user_agent,
    )
    .await
}

#[tauri::command]
pub async fn download_flac_track(
    app: tauri::AppHandle,
    url: String,
    file_name: String,
    custom_dir: Option<String>,
    track_id: Option<String>,
    album: Option<String>,
    thumbnail: Option<String>,
) -> Result<String, String> {
    let clean_url = url.trim().to_string();
    let safe_name = sanitize_flac_filename(&file_name);
    let progress_id = track_id
        .as_deref()
        .map(|s| s.trim())
        .filter(|s| !s.is_empty())
        .unwrap_or(safe_name.as_str())
        .to_string();

    if !clean_url.starts_with("http://") && !clean_url.starts_with("https://") {
        let err = "Invalid download address.".to_string();
        emit_download_event(&app, &progress_id, "flac", "error", 0, 0, Some(err.clone()));
        return Err(err);
    }

    let target_dir = match resolve_flac_target_dir(&app, custom_dir) {
        Ok(dir) => dir,
        Err(err) => {
            emit_download_event(&app, &progress_id, "flac", "error", 0, 0, Some(err.clone()));
            return Err(err);
        }
    };
    if let Err(e) = std::fs::create_dir_all(&target_dir) {
        let err = format!("Could not create downloads folder: {}", e);
        emit_download_event(&app, &progress_id, "flac", "error", 0, 0, Some(err.clone()));
        return Err(err);
    }

    let final_path = unique_target_path(&target_dir, &safe_name);
    let final_file_name = final_path
        .file_name()
        .and_then(|s| s.to_str())
        .unwrap_or(&safe_name)
        .to_string();
    let part_path = target_dir.join(format!("{}.part", final_file_name));
    let _ = tokio::fs::remove_file(&part_path).await;

    let (bytes_written, total_bytes) =
        match stream_url_to_file_fast(&app, &clean_url, &part_path, &progress_id, "flac", None)
            .await
        {
            Ok(res) => res,
            Err(err) => {
                let _ = tokio::fs::remove_file(&part_path).await;
                emit_download_event(&app, &progress_id, "flac", "error", 0, 0, Some(err.clone()));
                return Err(err);
            }
        };

    let is_valid_flac = verify_flac_magic_header(&part_path).unwrap_or(false);
    if !is_valid_flac {
        let _ = tokio::fs::remove_file(&part_path).await;
        let err = "Downloaded file was incomplete or not a valid FLAC audio track.".to_string();
        emit_download_event(&app, &progress_id, "flac", "error", 0, 0, Some(err.clone()));
        return Err(err);
    }

    if let Err(e) = tokio::fs::rename(&part_path, &final_path).await {
        let _ = tokio::fs::remove_file(&part_path).await;
        let err = format!("Could not save downloaded file: {}", e);
        emit_download_event(&app, &progress_id, "flac", "error", 0, 0, Some(err.clone()));
        return Err(err);
    }

    emit_download_event(
        &app,
        &progress_id,
        "flac",
        "complete",
        bytes_written,
        total_bytes.max(bytes_written),
        None,
    );

    let final_path_str = final_path.to_string_lossy().to_string();
    let stem = final_path
        .file_stem()
        .and_then(|s| s.to_str())
        .unwrap_or("Track");
    let (fallback_artist, fallback_title) = parse_flac_artist_title(stem);
    let embedded = parse_flac_embedded_metadata(&final_path);

    let final_title = embedded.title.unwrap_or(fallback_title);
    let final_artist = embedded.artist.unwrap_or(fallback_artist);
    let final_album = clean_opt_str(album).or(embedded.album);
    let final_thumbnail = clean_opt_str(thumbnail).or(embedded.thumbnail);
    let clean_track_id = clean_opt_str(track_id);

    let mut manifest = read_flac_meta_manifest(&target_dir);
    manifest.insert(
        final_file_name.clone(),
        FlacMetaRecord {
            track_id: clean_track_id.clone(),
            title: Some(final_title.clone()),
            artist: Some(final_artist.clone()),
            album: final_album,
            thumbnail: final_thumbnail,
            local_path: Some(final_path_str.clone()),
        },
    );
    write_flac_meta_manifest(&target_dir, &manifest);

    let mut sidecar = read_flac_sidecar_index(&target_dir);
    sidecar.insert(
        final_path_str.clone(),
        FlacSidecarRecord {
            track_id: clean_track_id,
            title: final_title,
            artist: final_artist,
            local_path: final_path_str.clone(),
        },
    );
    write_flac_sidecar_index(&target_dir, &sidecar);

    Ok(final_path_str)
}

#[tauri::command]
pub async fn list_downloaded_flacs(
    app: tauri::AppHandle,
    custom_dir: Option<String>,
) -> Result<Vec<DownloadedFlacEntry>, String> {
    let target_dir = resolve_flac_target_dir(&app, custom_dir)?;
    if !target_dir.exists() {
        return Ok(Vec::new());
    }

    let mut manifest = read_flac_meta_manifest(&target_dir);
    let manifest_before = manifest.len();
    let mut sidecar = read_flac_sidecar_index(&target_dir);
    let sidecar_before = sidecar.len();

    let entries = std::fs::read_dir(&target_dir)
        .map_err(|e| format!("Could not read FLAC downloads folder: {}", e))?;

    let mut out = Vec::new();
    for entry in entries.flatten() {
        let path = entry.path();
        if !path.is_file() {
            continue;
        }
        let ext_ok = path
            .extension()
            .and_then(|s| s.to_str())
            .map(|e| e.eq_ignore_ascii_case("flac"))
            .unwrap_or(false);
        if !ext_ok {
            continue;
        }

        let file_name = path
            .file_name()
            .and_then(|s| s.to_str())
            .unwrap_or("")
            .to_string();
        if file_name.starts_with('.') || file_name.to_ascii_lowercase().ends_with(".part") {
            continue;
        }

        let stem = path
            .file_stem()
            .and_then(|s| s.to_str())
            .unwrap_or("Track");
        let (parsed_artist, parsed_title) = parse_flac_artist_title(stem);
        let meta = entry.metadata().ok();
        let file_size = meta.as_ref().map(|m| m.len()).unwrap_or(0);
        let modified_ms = meta
            .and_then(|m| m.modified().ok())
            .and_then(|t| t.duration_since(UNIX_EPOCH).ok())
            .map(|d| d.as_millis() as u64)
            .unwrap_or(0);
        let local_path = path.to_string_lossy().to_string();

        let manifest_entry = manifest.get(&file_name).cloned();
        let sidecar_entry = sidecar.get(&local_path).cloned();

        let mut album = manifest_entry
            .as_ref()
            .and_then(|m| clean_opt_str(m.album.clone()));
        let mut thumbnail = manifest_entry
            .as_ref()
            .and_then(|m| clean_opt_str(m.thumbnail.clone()));
        let mut title = manifest_entry
            .as_ref()
            .and_then(|m| clean_opt_str(m.title.clone()))
            .or_else(|| sidecar_entry.as_ref().map(|s| s.title.clone()))
            .unwrap_or(parsed_title);
        let mut artist = manifest_entry
            .as_ref()
            .and_then(|m| clean_opt_str(m.artist.clone()))
            .or_else(|| sidecar_entry.as_ref().map(|s| s.artist.clone()))
            .unwrap_or(parsed_artist);
        let track_id = manifest_entry
            .as_ref()
            .and_then(|m| clean_opt_str(m.track_id.clone()))
            .or_else(|| sidecar_entry.as_ref().and_then(|s| s.track_id.clone()));

        if album.is_none() || thumbnail.is_none() {
            let embedded = parse_flac_embedded_metadata(&path);
            if album.is_none() {
                album = embedded.album;
            }
            if thumbnail.is_none() {
                thumbnail = embedded.thumbnail;
            }
            if let Some(t) = embedded.title {
                if !t.is_empty() && manifest_entry.is_none() {
                    title = t;
                }
            }
            if let Some(a) = embedded.artist {
                if !a.is_empty() && manifest_entry.is_none() {
                    artist = a;
                }
            }
        }

        out.push(DownloadedFlacEntry {
            title,
            artist,
            album,
            thumbnail,
            file_name,
            file_size,
            modified_ms,
            local_path,
            track_id,
        });
    }

    manifest.retain(|name, _| target_dir.join(name).is_file());
    if manifest.len() != manifest_before {
        write_flac_meta_manifest(&target_dir, &manifest);
    }

    sidecar.retain(|p, _| Path::new(p).is_file());
    if sidecar.len() != sidecar_before {
        write_flac_sidecar_index(&target_dir, &sidecar);
    }

    out.sort_by(|a, b| b.modified_ms.cmp(&a.modified_ms));
    Ok(out)
}

#[tauri::command]
pub async fn update_flac_metadata(
    local_path: String,
    album: Option<String>,
    thumbnail: Option<String>,
) -> Result<(), String> {
    let p = PathBuf::from(local_path.trim());
    let Some(parent) = p.parent() else {
        return Ok(());
    };
    let Some(file_name) = p.file_name().and_then(|s| s.to_str()) else {
        return Ok(());
    };
    let clean_album = clean_opt_str(album);
    let clean_thumb = clean_opt_str(thumbnail);
    if clean_album.is_none() && clean_thumb.is_none() {
        return Ok(());
    }

    let mut manifest = read_flac_meta_manifest(parent);
    let existing = manifest.get(file_name).cloned().unwrap_or_default();
    manifest.insert(
        file_name.to_string(),
        FlacMetaRecord {
            track_id: existing.track_id,
            title: existing.title,
            artist: existing.artist,
            album: existing.album.or(clean_album),
            thumbnail: existing.thumbnail.or(clean_thumb),
            local_path: existing.local_path.or_else(|| Some(local_path.trim().to_string())),
        },
    );
    write_flac_meta_manifest(parent, &manifest);
    Ok(())
}

#[derive(Serialize, Deserialize, Clone, Debug)]
pub struct FallbackFlacMeta {
    pub album: Option<String>,
    pub thumbnail: Option<String>,
}

#[tauri::command]
pub async fn lookup_flac_fallback_meta(
    artist: String,
    title: String,
) -> Result<FallbackFlacMeta, String> {
    let q = format!("{} {}", artist.trim(), title.trim()).trim().to_string();
    if q.is_empty() {
        return Ok(FallbackFlacMeta {
            album: None,
            thumbnail: None,
        });
    }

    let client = shared_download_client();
    let resp = client
        .get("https://api.deezer.com/search")
        .query(&[("q", q.as_str()), ("limit", "1")])
        .header("User-Agent", "MELO-Desktop/0.1.0")
        .timeout(Duration::from_secs(4))
        .send()
        .await
        .map_err(|e| format!("Metadata search failed: {}", e))?;

    if !resp.status().is_success() {
        return Ok(FallbackFlacMeta {
            album: None,
            thumbnail: None,
        });
    }

    let json: serde_json::Value = resp
        .json()
        .await
        .map_err(|e| format!("Metadata parse failed: {}", e))?;

    let first = json
        .get("data")
        .and_then(|v| v.as_array())
        .and_then(|arr| arr.first());

    let album = first
        .and_then(|item| item.get("album"))
        .and_then(|a| a.get("title"))
        .and_then(|v| v.as_str())
        .map(|s| s.trim().to_string())
        .filter(|s| !s.is_empty());

    let thumbnail = first
        .and_then(|item| item.get("album"))
        .and_then(|a| {
            a.get("cover_xl")
                .or_else(|| a.get("cover_big"))
                .or_else(|| a.get("cover_medium"))
                .or_else(|| a.get("cover"))
        })
        .and_then(|v| v.as_str())
        .map(|s| s.trim().to_string())
        .filter(|s| !s.is_empty());

    Ok(FallbackFlacMeta { album, thumbnail })
}

#[tauri::command]
pub async fn delete_downloaded_flac(local_path: String) -> Result<(), String> {
    let trimmed = local_path.trim();
    let p = PathBuf::from(trimmed);
    let ext_ok = p
        .extension()
        .and_then(|s| s.to_str())
        .map(|e| e.eq_ignore_ascii_case("flac"))
        .unwrap_or(false);
    if !ext_ok || !p.is_file() {
        return Err("Selected FLAC file could not be found.".to_string());
    }
    std::fs::remove_file(&p).map_err(|e| format!("Could not delete file: {}", e))?;

    if let Some(parent) = p.parent() {
        if let Some(name) = p.file_name().and_then(|s| s.to_str()) {
            let mut manifest = read_flac_meta_manifest(parent);
            if manifest.remove(name).is_some() {
                write_flac_meta_manifest(parent, &manifest);
            }
        }
        let mut sidecar = read_flac_sidecar_index(parent);
        if sidecar.remove(trimmed).is_some() {
            write_flac_sidecar_index(parent, &sidecar);
        }
    }
    Ok(())
}

#[tauri::command]
pub async fn open_flac_folder(app: tauri::AppHandle, path: Option<String>) -> Result<(), String> {
    let resolved = match path {
        Some(raw) if !raw.trim().is_empty() => PathBuf::from(raw.trim()),
        _ => {
            let dir = resolve_flac_target_dir(&app, None)?;
            std::fs::create_dir_all(&dir).ok();
            dir
        }
    };

    #[cfg(target_os = "windows")]
    {
        use std::process::Command;
        if resolved.is_file() {
            Command::new("explorer")
                .arg(format!("/select,{}", resolved.to_string_lossy()))
                .spawn()
                .map_err(|e| format!("Could not open folder: {}", e))?;
        } else {
            if !resolved.exists() {
                std::fs::create_dir_all(&resolved).ok();
            }
            Command::new("explorer")
                .arg(&resolved)
                .spawn()
                .map_err(|e| format!("Could not open folder: {}", e))?;
        }
    }

    #[cfg(target_os = "macos")]
    {
        use std::process::Command;
        let dir_to_open = if resolved.is_file() {
            resolved.parent().unwrap_or(&resolved).to_path_buf()
        } else {
            resolved
        };
        Command::new("open")
            .arg(dir_to_open)
            .spawn()
            .map_err(|e| format!("Could not open folder: {}", e))?;
    }

    #[cfg(target_os = "linux")]
    {
        use std::process::Command;
        let dir_to_open = if resolved.is_file() {
            resolved.parent().unwrap_or(&resolved).to_path_buf()
        } else {
            resolved
        };
        Command::new("xdg-open")
            .arg(dir_to_open)
            .spawn()
            .map_err(|e| format!("Could not open folder: {}", e))?;
    }

    Ok(())
}

#[cfg(test)]
mod tests {
    use super::{
        base64_encode, compute_parallel_ranges, parse_content_range_total,
        parse_flac_artist_title, parse_flac_embedded_metadata, sanitize_flac_filename,
    };

    fn push_le32(buf: &mut Vec<u8>, v: u32) {
        buf.extend_from_slice(&v.to_le_bytes());
    }

    fn push_be32(buf: &mut Vec<u8>, v: u32) {
        buf.extend_from_slice(&v.to_be_bytes());
    }

    #[test]
    fn sanitizes_invalid_chars_and_appends_flac() {
        assert_eq!(
            sanitize_flac_filename("The Weeknd - Blinding Lights? / <Explicit>"),
            "The Weeknd - Blinding Lights_ _ _Explicit_.flac"
        );
        assert_eq!(sanitize_flac_filename("Track.FLAC"), "Track.flac");
        assert_eq!(sanitize_flac_filename("   ../..   "), "Track.flac");
    }

    #[test]
    fn parses_artist_and_title_and_content_range() {
        assert_eq!(
            parse_flac_artist_title("The Weeknd - After Hours"),
            ("The Weeknd".to_string(), "After Hours".to_string())
        );
        assert_eq!(parse_content_range_total("bytes 1024-2047/987654"), Some(987654));
        assert_eq!(parse_content_range_total("bytes 0-100/*"), None);
    }

    #[test]
    fn splits_parallel_ranges_contiguously() {
        assert_eq!(
            compute_parallel_ranges(10_000_003, 4),
            vec![
                (0, 2_499_999),
                (2_500_000, 4_999_999),
                (5_000_000, 7_499_999),
                (7_500_000, 10_000_002),
            ]
        );
    }

    #[test]
    fn parses_embedded_vorbis_comment_and_picture_block() {
        let mut vc_payload = Vec::new();
        let vendor = b"libFLAC";
        push_le32(&mut vc_payload, vendor.len() as u32);
        vc_payload.extend_from_slice(vendor);
        let comments = [b"TITLE=After Hours".as_slice(), b"ARTIST=The Weeknd", b"ALBUM=After Hours (Deluxe)"];
        push_le32(&mut vc_payload, comments.len() as u32);
        for c in comments {
            push_le32(&mut vc_payload, c.len() as u32);
            vc_payload.extend_from_slice(c);
        }

        let mut pic_payload = Vec::new();
        push_be32(&mut pic_payload, 3); // front cover
        let mime = b"image/png";
        push_be32(&mut pic_payload, mime.len() as u32);
        pic_payload.extend_from_slice(mime);
        push_be32(&mut pic_payload, 0); // description len
        push_be32(&mut pic_payload, 0); // width
        push_be32(&mut pic_payload, 0); // height
        push_be32(&mut pic_payload, 0); // depth
        push_be32(&mut pic_payload, 0); // colors
        let fake_png = [0x89u8, 0x50, 0x4E, 0x47];
        push_be32(&mut pic_payload, fake_png.len() as u32);
        pic_payload.extend_from_slice(&fake_png);

        let mut flac = Vec::from(b"fLaC".as_slice());
        // Vorbis comment block (type 4, not last)
        let vc_len = vc_payload.len() as u32;
        flac.push(4);
        flac.push(((vc_len >> 16) & 0xFF) as u8);
        flac.push(((vc_len >> 8) & 0xFF) as u8);
        flac.push((vc_len & 0xFF) as u8);
        flac.extend_from_slice(&vc_payload);

        // Picture block (type 6, last => 0x86)
        let pic_len = pic_payload.len() as u32;
        flac.push(0x86);
        flac.push(((pic_len >> 16) & 0xFF) as u8);
        flac.push(((pic_len >> 8) & 0xFF) as u8);
        flac.push((pic_len & 0xFF) as u8);
        flac.extend_from_slice(&pic_payload);

        let tmp = std::env::temp_dir().join("melo_flac_meta_test.flac");
        std::fs::write(&tmp, &flac).unwrap();
        let meta = parse_flac_embedded_metadata(&tmp);
        let _ = std::fs::remove_file(&tmp);

        assert_eq!(meta.title.as_deref(), Some("After Hours"));
        assert_eq!(meta.artist.as_deref(), Some("The Weeknd"));
        assert_eq!(meta.album.as_deref(), Some("After Hours (Deluxe)"));
        assert_eq!(
            meta.thumbnail.as_deref(),
            Some(format!("data:image/png;base64,{}", base64_encode(&fake_png)).as_str())
        );
    }
}
