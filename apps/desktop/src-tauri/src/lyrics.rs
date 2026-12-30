use std::fs;
use std::path::{Path, PathBuf};
use std::time::Duration;

use rusqlite::params;
use serde::Serialize;

#[derive(Serialize, Clone)]
pub struct LocalLyricsResult {
    pub origin: String,
    pub synced: bool,
    pub lrc: Option<String>,
    pub plain: Option<String>,
}

fn find_subslice(haystack: &[u8], needle: &[u8]) -> Option<usize> {
    if needle.is_empty() || haystack.len() < needle.len() {
        return None;
    }
    haystack.windows(needle.len()).position(|w| w == needle)
}

fn looks_synced(text: &str) -> bool {
    let bytes = text.as_bytes();
    let mut i = 0usize;
    while i + 4 < bytes.len() {
        if bytes[i] == b'[' && bytes[i + 1].is_ascii_digit() && bytes[i + 2].is_ascii_digit() && bytes[i + 3] == b':' {
            return true;
        }
        i += 1;
    }
    false
}

fn find_sidecar(path: &Path) -> Option<PathBuf> {
    let dir = path.parent()?;
    let stem = path.file_stem()?.to_string_lossy().to_string();
    let candidates = [
        dir.join(format!("{}.lrc", stem)),
        dir.join(format!("{}.LRC", stem)),
        dir.join("lyrics.lrc"),
        dir.join("Lyrics.lrc"),
    ];
    for candidate in candidates {
        if candidate.is_file() {
            return Some(candidate);
        }
    }
    None
}

fn decode_utf16(data: &[u8], big_endian: bool) -> String {
    let mut bytes: Vec<u8> = data.to_vec();
    let mut be = big_endian;
    if bytes.len() >= 2 {
        if bytes[0] == 0xFF && bytes[1] == 0xFE {
            be = false;
            bytes.drain(..2);
        } else if bytes[0] == 0xFE && bytes[1] == 0xFF {
            be = true;
            bytes.drain(..2);
        }
    }
    let units: Vec<u16> = bytes
        .chunks_exact(2)
        .map(|c| {
            if be {
                u16::from_be_bytes([c[0], c[1]])
            } else {
                u16::from_le_bytes([c[0], c[1]])
            }
        })
        .collect();
    String::from_utf16_lossy(&units)
        .trim_matches('\u{0}')
        .to_string()
}

fn decode_text(enc: u8, data: &[u8]) -> String {
    match enc {
        1 => decode_utf16(data, false),
        2 => decode_utf16(data, true),
        3 => String::from_utf8_lossy(data).to_string(),
        _ => data
            .iter()
            .map(|&b| if b == 0 { ' ' } else if b < 0x80 { b as char } else { ' ' })
            .collect::<String>(),
    }
}

fn find_desc_end(bytes: &[u8], wide: bool) -> usize {
    if wide {
        let mut i = 0usize;
        while i + 1 < bytes.len() {
            if bytes[i] == 0 && bytes[i + 1] == 0 {
                return i;
            }
            i += 1;
        }
        bytes.len()
    } else {
        bytes.iter().position(|&b| b == 0).unwrap_or(bytes.len())
    }
}

fn read_terminated_string(bytes: &[u8], start: usize, enc: u8) -> Option<(String, usize)> {
    let wide = enc == 1 || enc == 2;
    let slice = bytes.get(start..)?;
    let end = find_desc_end(slice, wide);
    let text = decode_text(enc, &slice[..end]);
    let next = start + end + if wide { 2 } else { 1 };
    Some((text, next.min(bytes.len())))
}

fn format_lrc_timestamp(ms: u32) -> String {
    let total_cs = (ms as u64) / 10;
    let mm = total_cs / 6000;
    let ss = (total_cs % 6000) / 100;
    let cs = total_cs % 100;
    format!("[{:02}:{:02}.{:02}]", mm, ss, cs)
}

fn parse_id3_lyrics(data: &[u8]) -> Option<(bool, String)> {
    if data.len() < 16 || &data[0..3] != b"ID3" {
        return None;
    }
    let major = data[3];
    let flags = data[5];
    let tag_size = ((data[6] as usize & 0x7f) << 21)
        | ((data[7] as usize & 0x7f) << 14)
        | ((data[8] as usize & 0x7f) << 7)
        | (data[9] as usize & 0x7f);
    let end = (10 + tag_size).min(data.len());
    let mut pos = 10usize;
    if flags & 0x40 != 0 && pos + 4 <= end {
        if major == 4 {
            pos += 4;
        } else {
            let ext = ((data[pos] as usize) << 24)
                | ((data[pos + 1] as usize) << 16)
                | ((data[pos + 2] as usize) << 8)
                | data[pos + 3] as usize;
            pos += ext + 4;
        }
    }

    let mut uslt: Option<String> = None;
    let mut sylt: Option<String> = None;

    while pos + 10 <= end {
        let (id, size, header_len) = if major == 2 {
            if pos + 6 > end || data[pos] == 0 {
                break;
            }
            let id = data[pos..pos + 3].to_vec();
            let sz = ((data[pos + 3] as usize) << 16)
                | ((data[pos + 4] as usize) << 8)
                | data[pos + 5] as usize;
            (id, sz, 6usize)
        } else {
            if data[pos] == 0 {
                break;
            }
            let id = data[pos..pos + 4].to_vec();
            let raw = &data[pos + 4..pos + 8];
            let sz = if major == 4 {
                ((raw[0] as usize & 0x7f) << 21)
                    | ((raw[1] as usize & 0x7f) << 14)
                    | ((raw[2] as usize & 0x7f) << 7)
                    | (raw[3] as usize & 0x7f)
            } else {
                ((raw[0] as usize) << 24)
                    | ((raw[1] as usize) << 16)
                    | ((raw[2] as usize) << 8)
                    | (raw[3] as usize)
            };
            (id, sz, 10usize)
        };

        let body_start = pos + header_len;
        let body_end = body_start.saturating_add(size).min(end);
        if size == 0 || body_end <= body_start || body_end > data.len() {
            break;
        }
        let body = &data[body_start..body_end];
        let id_str = String::from_utf8_lossy(&id);
        let is_uslt = id_str == "USLT" || id_str == "ULT";
        let is_sylt = id_str == "SYLT" || id_str == "SLT";

        if is_uslt && body.len() > 4 {
            let enc = body[0];
            let wide = enc == 1 || enc == 2;
            let rest = &body[4..];
            let desc_end = find_desc_end(rest, wide);
            let text_start = (desc_end + if wide { 2 } else { 1 }).min(rest.len());
            let text = decode_text(enc, &rest[text_start..]).trim().to_string();
            if !text.is_empty() {
                uslt = Some(text);
            }
        } else if is_sylt && body.len() > 7 {
            let enc = body[0];
            let ts_format = body[4];
            let rest = &body[6..];
            let wide = enc == 1 || enc == 2;
            let desc_end = find_desc_end(rest, wide);
            let mut cursor = (desc_end + if wide { 2 } else { 1 }).min(rest.len());
            let mut out: Vec<(u32, String)> = Vec::new();
            while cursor < rest.len() && out.len() < 4000 {
                let (text, next) = match read_terminated_string(rest, cursor, enc) {
                    Some(v) => v,
                    None => break,
                };
                if next + 4 > rest.len() {
                    break;
                }
                let ts = u32::from_be_bytes([rest[next], rest[next + 1], rest[next + 2], rest[next + 3]]);
                cursor = next + 4;
                let clean = text.trim().to_string();
                if clean.is_empty() {
                    continue;
                }
                let ms = if ts_format == 2 { ts / 10 } else { ts };
                out.push((ms, clean));
            }
            if !out.is_empty() {
                let lrc = out
                    .iter()
                    .map(|(ms, text)| format!("{}{}", format_lrc_timestamp(*ms), text))
                    .collect::<Vec<_>>()
                    .join("\n");
                sylt = Some(lrc);
            }
        }

        pos = body_end;
    }

    if let Some(s) = sylt {
        return Some((true, s));
    }
    uslt.map(|t| (looks_synced(&t), t))
}

fn parse_mp4_lyrics(data: &[u8]) -> Option<String> {
    let sig: [u8; 4] = [0xA9, b'l', b'y', b'r'];
    let mut i = 0usize;
    while i + 20 < data.len() {
        if data[i..i + 4] == sig {
            let size_pos = i + 4;
            let atom_size = u32::from_be_bytes([
                data[size_pos],
                data[size_pos + 1],
                data[size_pos + 2],
                data[size_pos + 3],
            ]) as usize;
            if atom_size >= 16 && size_pos + atom_size <= data.len() {
                if &data[size_pos + 4..size_pos + 8] == b"data" {
                    let payload_start = size_pos + 16;
                    let payload_end = size_pos + atom_size;
                    if payload_start < payload_end {
                        let slice = &data[payload_start..payload_end];
                        let txt = if slice.len() >= 2 && slice[0] == 0xFE && slice[1] == 0xFF {
                            decode_utf16(&slice[2..], true)
                        } else {
                            String::from_utf8_lossy(slice).to_string()
                        };
                        let trimmed = txt.trim_matches('\u{0}').trim().to_string();
                        if !trimmed.is_empty() {
                            return Some(trimmed);
                        }
                    }
                }
            }
        }
        i += 1;
    }
    None
}

fn parse_vorbis_comments(buf: &[u8]) -> Option<String> {
    if buf.len() < 8 {
        return None;
    }
    let vendor_len = u32::from_le_bytes([buf[0], buf[1], buf[2], buf[3]]) as usize;
    if vendor_len > buf.len() {
        return None;
    }
    let mut p = 4 + vendor_len;
    if p + 4 > buf.len() {
        return None;
    }
    let count = u32::from_le_bytes([buf[p], buf[p + 1], buf[p + 2], buf[p + 3]]) as usize;
    p += 4;
    let mut fallback: Option<String> = None;
    for _ in 0..count.min(512) {
        if p + 4 > buf.len() {
            break;
        }
        let len = u32::from_le_bytes([buf[p], buf[p + 1], buf[p + 2], buf[p + 3]]) as usize;
        p += 4;
        if len == 0 || p + len > buf.len() {
            if len == 0 {
                continue;
            }
            break;
        }
        let entry = String::from_utf8_lossy(&buf[p..p + len]).to_string();
        p += len;
        if let Some(eq) = entry.find('=') {
            let key = entry[..eq].trim().to_ascii_uppercase();
            let val = entry[eq + 1..].trim().to_string();
            if val.is_empty() {
                continue;
            }
            if key == "LYRICS" {
                return Some(val);
            }
            if key == "UNSYNCEDLYRICS" {
                fallback = Some(val);
            }
        }
    }
    fallback
}

fn parse_flac_lyrics(data: &[u8]) -> Option<String> {
    if data.len() < 8 || &data[0..4] != b"fLaC" {
        return None;
    }
    let mut p = 4usize;
    let mut fallback: Option<String> = None;
    while p + 4 <= data.len() {
        let header = data[p];
        let last = header & 0x80 != 0;
        let block_type = header & 0x7f;
        let len = ((data[p + 1] as usize) << 16)
            | ((data[p + 2] as usize) << 8)
            | (data[p + 3] as usize);
        p += 4;
        if p + len > data.len() {
            break;
        }
        if block_type == 4 {
            if let Some(t) = parse_vorbis_comments(&data[p..p + len]) {
                if looks_synced(&t) {
                    return Some(t);
                }
                fallback = Some(t);
            }
        }
        p += len;
        if last {
            break;
        }
    }
    fallback
}

fn parse_ogg_lyrics(data: &[u8]) -> Option<String> {
    let scan_len = data.len().min(512 * 1024);
    let head = &data[..scan_len];
    for marker in [&b"OpusTags"[..], &b"\x03vorbis"[..]] {
        if let Some(pos) = find_subslice(head, marker) {
            let start = pos + marker.len();
            if start < data.len() {
                if let Some(t) = parse_vorbis_comments(&data[start..]) {
                    return Some(t);
                }
            }
        }
    }
    None
}

fn read_ebml_vint(data: &[u8], pos: usize) -> Option<(usize, usize)> {
    if pos >= data.len() {
        return None;
    }
    let first = data[pos];
    if first == 0 {
        return None;
    }
    let leading = first.leading_zeros() as usize;
    let total = leading + 1;
    if total > 8 || pos + total > data.len() {
        return None;
    }
    let mask: u8 = if total == 8 { 0 } else { 0xFFu8 >> total };
    let mut value = (first & mask) as usize;
    for i in 1..total {
        value = (value << 8) | data[pos + i] as usize;
    }
    Some((value, total))
}

fn parse_matroska_lyrics(data: &[u8]) -> Option<String> {
    if data.len() < 4 || data[0..4] != [0x1A, 0x45, 0xDF, 0xA3] {
        return None;
    }
    let scan_len = data.len().min(2 * 1024 * 1024);
    let scan = &data[..scan_len];
    let mut pos = 0usize;
    while let Some(found) = find_subslice(&scan[pos..], b"LYRICS") {
        let idx = pos + found;
        let start = idx + 6;
        if start + 8 < scan.len() {
            if let Some(rel) = find_subslice(&scan[start..start + 24.min(scan.len() - start)], &[0x44, 0x87]) {
                let size_pos = start + rel + 2;
                if let Some((len, consumed)) = read_ebml_vint(scan, size_pos) {
                    let payload_start = size_pos + consumed;
                    let payload_end = (payload_start + len).min(scan.len());
                    if len > 0 && payload_start < payload_end {
                        let text = String::from_utf8_lossy(&scan[payload_start..payload_end])
                            .trim_matches('\u{0}')
                            .trim()
                            .to_string();
                        if !text.is_empty() {
                            return Some(text);
                        }
                    }
                }
            }
        }
        pos = idx + 6;
        if pos >= scan.len() {
            break;
        }
    }
    None
}

fn extract_embedded_lyrics(path: &Path) -> Option<(bool, String)> {
    let data = fs::read(path).ok()?;
    if data.len() > 48 * 1024 * 1024 {
        let head = &data[..2 * 1024 * 1024];
        if let Some(r) = parse_id3_lyrics(head) {
            return Some(r);
        }
        let tail = &data[data.len().saturating_sub(6 * 1024 * 1024)..];
        if let Some(t) = parse_mp4_lyrics(tail) {
            return Some((looks_synced(&t), t));
        }
        return None;
    }
    if let Some(r) = parse_id3_lyrics(&data) {
        return Some(r);
    }
    if let Some(t) = parse_mp4_lyrics(&data) {
        return Some((looks_synced(&t), t));
    }
    if let Some(t) = parse_flac_lyrics(&data) {
        return Some((looks_synced(&t), t));
    }
    if let Some(t) = parse_ogg_lyrics(&data) {
        return Some((looks_synced(&t), t));
    }
    if let Some(t) = parse_matroska_lyrics(&data) {
        return Some((looks_synced(&t), t));
    }
    None
}

fn read_local_lyrics_blocking(file_path: &str) -> Option<LocalLyricsResult> {
    let path = PathBuf::from(file_path);
    if !path.is_file() {
        return None;
    }
    if let Some(sidecar) = find_sidecar(&path) {
        if let Ok(raw) = fs::read(&sidecar) {
            let text = decode_text(3, &raw).trim().to_string();
            if !text.is_empty() {
                let synced = looks_synced(&text);
                return Some(LocalLyricsResult {
                    origin: "sidecar".to_string(),
                    synced,
                    lrc: if synced { Some(text.clone()) } else { None },
                    plain: if synced { None } else { Some(text) },
                });
            }
        }
    }
    if let Some((synced, text)) = extract_embedded_lyrics(&path) {
        return Some(LocalLyricsResult {
            origin: "embedded".to_string(),
            synced,
            lrc: if synced { Some(text.clone()) } else { None },
            plain: if synced { None } else { Some(text) },
        });
    }
    None
}

#[tauri::command]
pub async fn read_local_lyrics(file_path: String) -> Result<Option<LocalLyricsResult>, String> {
    tauri::async_runtime::spawn_blocking(move || read_local_lyrics_blocking(&file_path))
        .await
        .map_err(|e| e.to_string())
}

pub(crate) fn lyrics_cache_get_conn(
    conn: &rusqlite::Connection,
    track_id: &str,
) -> Result<Option<String>, String> {
    let res = conn.query_row(
        "SELECT lyrics_json FROM lyrics_cache WHERE track_id = ?1",
        params![track_id],
        |r| r.get::<_, String>(0),
    );
    match res {
        Ok(val) => Ok(Some(val)),
        Err(rusqlite::Error::QueryReturnedNoRows) => Ok(None),
        Err(e) => Err(e.to_string()),
    }
}

pub(crate) fn lyrics_cache_set_conn(
    conn: &rusqlite::Connection,
    track_id: &str,
    lyrics_json: &str,
    updated_at: i64,
) -> Result<(), String> {
    conn.execute(
        "INSERT INTO lyrics_cache (track_id, lyrics_json, updated_at) VALUES (?1, ?2, ?3) ON CONFLICT(track_id) DO UPDATE SET lyrics_json = ?2, updated_at = ?3",
        params![track_id, lyrics_json, updated_at],
    )
    .map_err(|e| e.to_string())?;
    Ok(())
}

#[tauri::command]
pub async fn lyrics_cache_get(
    state: tauri::State<'_, crate::db::DbState>,
    track_id: String,
) -> Result<Option<String>, String> {
    let conn = state.conn.lock().map_err(|e| e.to_string())?;
    lyrics_cache_get_conn(&conn, &track_id)
}

#[tauri::command]
pub async fn lyrics_cache_set(
    state: tauri::State<'_, crate::db::DbState>,
    track_id: String,
    lyrics_json: String,
) -> Result<(), String> {
    let conn = state.conn.lock().map_err(|e| e.to_string())?;
    let now = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map(|d| d.as_millis() as i64)
        .unwrap_or(0);
    lyrics_cache_set_conn(&conn, &track_id, &lyrics_json, now)
}

fn is_allowed_lyrics_url(url: &str) -> bool {
    let lower = url.trim().to_ascii_lowercase();
    let rest = if let Some(r) = lower.strip_prefix("https://") {
        r
    } else if let Some(r) = lower.strip_prefix("http://") {
        r
    } else {
        return false;
    };
    let authority = rest.split('/').next().unwrap_or("");
    let host_port = authority.split('@').last().unwrap_or("");
    let host = if host_port.starts_with('[') {
        host_port.split(']').next().unwrap_or("").trim_start_matches('[')
    } else {
        host_port.split(':').next().unwrap_or("")
    };
    if host.is_empty()
        || host == "localhost"
        || host.ends_with(".local")
        || host == "::1"
        || host == "0.0.0.0"
        || host.starts_with("127.")
        || host.starts_with("10.")
        || host.starts_with("192.168.")
        || host.starts_with("169.254.")
    {
        return false;
    }
    if let Some(rest2) = host.strip_prefix("172.") {
        if let Some(second) = rest2.split('.').next().and_then(|s| s.parse::<u8>().ok()) {
            if (16..=31).contains(&second) {
                return false;
            }
        }
    }
    true
}

#[tauri::command]
pub async fn fetch_lyrics_text(url: String) -> Result<String, String> {
    if !is_allowed_lyrics_url(&url) {
        return Err("Blocked lyrics URL".to_string());
    }
    let client = reqwest::Client::builder()
        .connect_timeout(Duration::from_secs(5))
        .timeout(Duration::from_secs(10))
        .user_agent("MELO")
        .build()
        .map_err(|e| e.to_string())?;
    let resp = client
        .get(&url)
        .header(reqwest::header::ACCEPT, "text/html,application/json,text/plain,*/*")
        .send()
        .await
        .map_err(|e| e.to_string())?;
    if !resp.status().is_success() {
        return Err(format!("HTTP {}", resp.status().as_u16()));
    }
    let bytes = resp.bytes().await.map_err(|e| e.to_string())?;
    if bytes.len() > 3 * 1024 * 1024 {
        return Err("Lyrics response too large".to_string());
    }
    Ok(String::from_utf8_lossy(&bytes).to_string())
}

#[cfg(test)]
mod tests {
    use super::*;
    use rusqlite::Connection;

    #[test]
    fn local_sidecar_lrc_is_parsed_as_synced() {
        let dir = std::env::temp_dir().join(format!(
            "melo_lyrics_sidecar_{}",
            std::time::SystemTime::now()
                .duration_since(std::time::UNIX_EPOCH)
                .unwrap()
                .as_nanos()
        ));
        std::fs::create_dir_all(&dir).unwrap();
        let audio = dir.join("song.mp3");
        std::fs::write(&audio, b"not-real-audio").unwrap();
        std::fs::write(dir.join("song.lrc"), b"[00:01.00]Hello\n[00:04.00]World\n").unwrap();
        let result = read_local_lyrics_blocking(audio.to_str().unwrap());
        let _ = std::fs::remove_dir_all(&dir);
        let res = result.expect("sidecar lyrics should load");
        assert_eq!(res.origin, "sidecar");
        assert!(res.synced);
        assert!(res.lrc.unwrap_or_default().contains("[00:01.00]Hello"));
    }

    #[test]
    fn lyrics_cache_sqlite_round_trip() {
        let conn = Connection::open_in_memory().unwrap();
        conn.execute(
            "CREATE TABLE lyrics_cache (track_id TEXT PRIMARY KEY, lyrics_json TEXT NOT NULL, updated_at INTEGER NOT NULL)",
            [],
        )
        .unwrap();
        assert_eq!(lyrics_cache_get_conn(&conn, "yt:abc").unwrap(), None);
        lyrics_cache_set_conn(&conn, "yt:abc", "{\"lyrics\":[]}", 1000).unwrap();
        assert_eq!(
            lyrics_cache_get_conn(&conn, "yt:abc").unwrap(),
            Some("{\"lyrics\":[]}".to_string())
        );
        lyrics_cache_set_conn(&conn, "yt:abc", "{\"lyrics\":[1]}", 2000).unwrap();
        let updated: (String, i64) = conn
            .query_row(
                "SELECT lyrics_json, updated_at FROM lyrics_cache WHERE track_id = ?1",
                params!["yt:abc"],
                |r| Ok((r.get(0)?, r.get(1)?)),
            )
            .unwrap();
        assert_eq!(updated.0, "{\"lyrics\":[1]}");
        assert_eq!(updated.1, 2000);
    }
}
