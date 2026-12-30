use std::collections::HashMap;
use std::fs;
use std::path::{Path, PathBuf};
use std::sync::{LazyLock, Mutex, RwLock};
use serde::{Deserialize, Serialize};
use tauri::{Emitter, Manager};
use tauri::tray::{TrayIconBuilder, TrayIconEvent};
use tauri::menu::{Menu, MenuItem, PredefinedMenuItem};

mod lyrics;

#[derive(Clone, Debug)]
pub struct StreamTarget {
    pub url: String,
    pub headers: HashMap<String, String>,
}

#[derive(Clone, Debug)]
pub struct YtdlpStreamInfo {
    pub url: String,
    pub http_headers: HashMap<String, String>,
}

static AUDIO_TARGET_MAP: LazyLock<RwLock<HashMap<String, StreamTarget>>> =
    LazyLock::new(|| RwLock::new(HashMap::new()));
static AUDIO_PROXY_KEY_COUNTER: std::sync::atomic::AtomicU64 = std::sync::atomic::AtomicU64::new(1);

static RESOLVE_STREAM_CACHE: LazyLock<RwLock<HashMap<String, (serde_json::Value, std::time::Instant)>>> =
    LazyLock::new(|| RwLock::new(HashMap::new()));

static IN_FLIGHT_RESOLUTIONS: LazyLock<tokio::sync::Mutex<HashMap<String, tokio::sync::broadcast::Sender<Result<serde_json::Value, String>>>>> =
    LazyLock::new(|| tokio::sync::Mutex::new(HashMap::new()));

pub fn register_audio_stream_target(upstream_url: &str, headers: HashMap<String, String>) -> String {
    // Keep legacy AUDIO_TARGET_MAP populated as harmless fallback
    if let Ok(mut map) = AUDIO_TARGET_MAP.write() {
        if map.len() > 100 {
            map.clear();
        }
        let counter = AUDIO_PROXY_KEY_COUNTER.fetch_add(1, std::sync::atomic::Ordering::Relaxed);
        let key = format!("{:x}{:x}", std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).unwrap_or_default().as_millis(), counter);
        map.insert(key, StreamTarget {
            url: upstream_url.to_string(),
            headers: headers.clone(),
        });
    }

    // Register with native loopback streaming proxy (Zero-Stutter byte streaming on 127.0.0.1)
    stream_proxy::register_stream_target(upstream_url, headers)
}

pub fn get_or_create_audio_proxy_url(upstream_url: &str) -> String {
    if upstream_url.starts_with("http://127.0.0.1")
        || upstream_url.starts_with("http://localhost")
        || upstream_url.starts_with("http://melostream.localhost")
        || upstream_url.starts_with("https://melostream.localhost")
        || upstream_url.starts_with("asset:")
        || upstream_url.starts_with("blob:")
    {
        return upstream_url.to_string();
    }
    register_audio_stream_target(upstream_url, HashMap::new())
}

pub fn direct_url(url: &str) -> String {
    url.to_string()
}

pub fn proxy_if_needed(url: &str) -> String {
    if url.starts_with("http://127.0.0.1")
        || url.starts_with("http://localhost")
        || url.starts_with("http://melostream.localhost")
        || url.starts_with("https://melostream.localhost")
        || url.starts_with("asset:")
        || url.starts_with("blob:")
    {
        url.to_string()
    } else {
        get_or_create_audio_proxy_url(url)
    }
}

#[tauri::command]
async fn proxy_audio_url(url: String) -> Result<String, String> {
    if url.starts_with("http://127.0.0.1")
        || url.starts_with("http://localhost")
        || url.starts_with("http://melostream.localhost")
        || url.starts_with("https://melostream.localhost")
        || url.starts_with("asset:")
        || url.starts_with("blob:")
    {
        return Ok(url);
    }
    Ok(register_audio_stream_target(&url, HashMap::new()))
}

#[tauri::command]
async fn fetch_jiosaavn_api(url: String) -> Result<String, String> {
    let client = reqwest::Client::builder()
        .connect_timeout(std::time::Duration::from_secs(5))
        .timeout(std::time::Duration::from_secs(5))
        .local_address(std::net::IpAddr::V4(std::net::Ipv4Addr::UNSPECIFIED))
        .build()
        .map_err(|e| e.to_string())?;
    let res = client.get(&url)
        .header(reqwest::header::USER_AGENT, "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/130.0.0.0 Safari/537.36")
        .header(reqwest::header::REFERER, "https://www.jiosaavn.com/")
        .header(reqwest::header::ACCEPT, "application/json, text/plain, */*")
        .send().await.map_err(|e| e.to_string())?;
    res.text().await.map_err(|e| e.to_string())
}

pub mod db;
use db::*;

pub mod providers;
pub mod stream_proxy;
pub mod auro_overlay;
pub mod flac_download;
pub mod rec_candidates;
pub mod screensaver_bridge;
pub mod audio_output;
pub mod solstice;
pub mod solstice_audio;
pub mod solstice_dsp;
pub mod solstice_scratch;
pub mod system_health;

#[derive(Serialize, Deserialize, Clone)]
pub struct EngineState {
    pub is_playing: bool,
    pub current_track_id: Option<String>,
    pub title: Option<String>,
    pub artist: Option<String>,
    pub stream_url: Option<String>,
    pub position_secs: f64,
    pub duration_secs: f64,
    pub volume: f32,
    pub crossfade_duration: f32,
    pub is_gapless_enabled: bool,
    pub lookahead_track_id: Option<String>,
    pub lookahead_url: Option<String>,
    pub is_lookahead_primed: bool,
    pub active_deck: usize, // 0 = Deck A, 1 = Deck B
    pub is_loudness_normalized: bool, // EBU R128 standard
    pub is_equalizer_enabled: bool,
    pub equalizer_gains: Vec<f32>, // 10-band gains in dB
    pub audio_pitch_correction: bool,
    pub solstice_active: bool,
    pub solstice_playback_rate: f32,
    pub master_attenuation: f32,
}

impl Default for EngineState {
    fn default() -> Self {
        Self {
            is_playing: false,
            current_track_id: None,
            title: None,
            artist: None,
            stream_url: None,
            position_secs: 0.0,
            duration_secs: 0.0,
            volume: 1.0,
            crossfade_duration: 5.0, // 5s Apple Music sweet-spot
            is_gapless_enabled: true,
            lookahead_track_id: None,
            lookahead_url: None,
            is_lookahead_primed: false,
            active_deck: 0,
            is_loudness_normalized: true,
            is_equalizer_enabled: false,
            equalizer_gains: vec![0.0; 10], // 32Hz, 64Hz, 125Hz, 250Hz, 500Hz, 1kHz, 2kHz, 4kHz, 8kHz, 16kHz
            audio_pitch_correction: true,
            solstice_active: false,
            solstice_playback_rate: 1.0,
            master_attenuation: 1.0,
        }
    }
}

// ── Native Window Controls ───────────────────────────────────────────────────

#[tauri::command]
fn minimize_window(window: tauri::WebviewWindow) -> Result<(), String> {
    window.minimize().map_err(|e| e.to_string())
}

#[tauri::command]
fn maximize_window(window: tauri::WebviewWindow) -> Result<bool, String> {
    let is_max = window.is_maximized().unwrap_or(false);
    if is_max {
        window.unmaximize().map_err(|e| e.to_string())?;
        Ok(false)
    } else {
        window.maximize().map_err(|e| e.to_string())?;
        Ok(true)
    }
}

#[tauri::command]
fn close_window(window: tauri::WebviewWindow) -> Result<(), String> {
    window.close().map_err(|e| e.to_string())
}

#[tauri::command]
fn is_window_maximized(window: tauri::WebviewWindow) -> Result<bool, String> {
    window.is_maximized().map_err(|e| e.to_string())
}

// ── Audio Engine State & Playback Bridge (libmpv Architecture) ──────────────

#[tauri::command]
async fn engine_play_stream(
    state: tauri::State<'_, Mutex<EngineState>>,
    url: String,
    track_id: String,
    title: String,
    artist: String,
    duration_secs: Option<f64>,
    deck: Option<usize>,
) -> Result<EngineState, String> {
    let mut s = state.lock().map_err(|e| e.to_string())?;
    if let Some(d) = deck {
        s.active_deck = d;
    }
    s.is_playing = true;
    s.stream_url = Some(url);
    s.current_track_id = Some(track_id);
    s.title = Some(title);
    s.artist = Some(artist);
    s.position_secs = 0.0;
    s.duration_secs = duration_secs.unwrap_or(0.0);
    // Never leave a song stuck at a temporary Solstice tempo-lock speed
    s.solstice_playback_rate = 1.0;
    s.solstice_active = false;
    s.audio_pitch_correction = true;
    solstice::set_playback_active_flag(true);
    // Reset lookahead when explicitly starting a new track
    s.is_lookahead_primed = false;
    s.lookahead_track_id = None;
    s.lookahead_url = None;
    println!(
        "[AUDIO-ENGINE] Deck {} playback started: {:?} by {:?}",
        s.active_deck, s.title, s.artist
    );
    Ok(s.clone())
}

/// Primes the 1-track lookahead into the idle deck or mpv playlist for gapless transitions
#[tauri::command]
async fn engine_preload_next(
    state: tauri::State<'_, Mutex<EngineState>>,
    url: String,
    track_id: String,
) -> Result<EngineState, String> {
    let mut s = state.lock().map_err(|e| e.to_string())?;
    if s.is_lookahead_primed && s.lookahead_track_id.as_deref() == Some(&track_id) {
        return Ok(s.clone());
    }
    let idle_deck = 1 - s.active_deck;
    s.lookahead_url = Some(url);
    s.lookahead_track_id = Some(track_id);
    s.is_lookahead_primed = true;
    println!(
        "[AUDIO-ENGINE] Lookahead primed on Deck {}: {:?}",
        idle_deck, s.lookahead_track_id
    );
    Ok(s.clone())
}

/// Swaps decks and executes a dual-deck crossfade curve
#[tauri::command]
async fn engine_trigger_crossfade(
    state: tauri::State<'_, Mutex<EngineState>>,
    next_url: String,
    next_track_id: String,
    duration_secs: Option<f64>,
    target_deck: Option<usize>,
) -> Result<EngineState, String> {
    let mut s = state.lock().map_err(|e| e.to_string())?;
    if let Some(td) = target_deck {
        s.active_deck = td;
    } else {
        s.active_deck = 1 - s.active_deck;
    }
    s.stream_url = Some(next_url);
    s.current_track_id = Some(next_track_id);
    s.position_secs = 0.0;
    s.duration_secs = duration_secs.unwrap_or(0.0);
    s.is_playing = true;
    s.solstice_playback_rate = 1.0;
    s.solstice_active = false;
    s.audio_pitch_correction = true;
    s.is_lookahead_primed = false;
    s.lookahead_track_id = None;
    s.lookahead_url = None;
    println!(
        "[AUDIO-ENGINE] Crossfade complete. Active deck is now Deck {}: {:?}",
        s.active_deck, s.current_track_id
    );
    Ok(s.clone())
}

#[tauri::command]
async fn engine_set_crossfade_duration(
    state: tauri::State<'_, Mutex<EngineState>>,
    duration_secs: f32,
) -> Result<EngineState, String> {
    let mut s = state.lock().map_err(|e| e.to_string())?;
    s.crossfade_duration = duration_secs.max(0.0).min(15.0);
    println!("[AUDIO-ENGINE] Crossfade duration set to {}s", s.crossfade_duration);
    Ok(s.clone())
}

#[tauri::command]
async fn engine_set_equalizer(
    state: tauri::State<'_, Mutex<EngineState>>,
    gains: Vec<f32>,
) -> Result<EngineState, String> {
    let mut s = state.lock().map_err(|e| e.to_string())?;
    if gains.len() == 10 {
        s.equalizer_gains = gains.iter().map(|g| g.clamp(-12.0, 12.0)).collect();
        println!("[AUDIO-ENGINE] 10-band equalizer updated: {:?}", s.equalizer_gains);
    }
    Ok(s.clone())
}

#[tauri::command]
async fn engine_set_equalizer_enabled(
    state: tauri::State<'_, Mutex<EngineState>>,
    enabled: bool,
) -> Result<EngineState, String> {
    let mut s = state.lock().map_err(|e| e.to_string())?;
    s.is_equalizer_enabled = enabled;
    println!("[AUDIO-ENGINE] Equalizer enabled: {}", enabled);
    Ok(s.clone())
}

#[tauri::command]
async fn engine_set_loudness_normalization(
    state: tauri::State<'_, Mutex<EngineState>>,
    enabled: bool,
) -> Result<EngineState, String> {
    let mut s = state.lock().map_err(|e| e.to_string())?;
    s.is_loudness_normalized = enabled;
    println!("[AUDIO-ENGINE] EBU R128 Loudness Normalization: {}", enabled);
    Ok(s.clone())
}

#[tauri::command]
async fn engine_pause(state: tauri::State<'_, Mutex<EngineState>>) -> Result<EngineState, String> {
    let mut s = state.lock().map_err(|e| e.to_string())?;
    s.is_playing = false;
    solstice::set_playback_active_flag(false);
    Ok(s.clone())
}

#[tauri::command]
async fn engine_resume(state: tauri::State<'_, Mutex<EngineState>>) -> Result<EngineState, String> {
    let mut s = state.lock().map_err(|e| e.to_string())?;
    s.is_playing = true;
    solstice::set_playback_active_flag(true);
    Ok(s.clone())
}

#[tauri::command]
async fn engine_seek(
    state: tauri::State<'_, Mutex<EngineState>>,
    position_secs: f64,
) -> Result<EngineState, String> {
    let mut s = state.lock().map_err(|e| e.to_string())?;
    s.position_secs = position_secs;
    s.solstice_playback_rate = 1.0;
    Ok(s.clone())
}

#[tauri::command]
async fn engine_set_volume(
    state: tauri::State<'_, Mutex<EngineState>>,
    volume: f32,
) -> Result<EngineState, String> {
    let mut s = state.lock().map_err(|e| e.to_string())?;
    s.volume = volume.clamp(0.0, 1.0);
    Ok(s.clone())
}

#[tauri::command]
async fn engine_get_state(state: tauri::State<'_, Mutex<EngineState>>) -> Result<EngineState, String> {
    let s = state.lock().map_err(|e| e.to_string())?;
    Ok(s.clone())
}

/// Pitch-preserved Solstice tempo-lock speed (strictly clamped to 0.92x..=1.10x).
#[tauri::command]
async fn engine_set_playback_rate(
    state: tauri::State<'_, Mutex<EngineState>>,
    rate: f32,
) -> Result<EngineState, String> {
    let mut s = state.lock().map_err(|e| e.to_string())?;
    s.solstice_playback_rate = rate.clamp(0.92, 1.10);
    s.audio_pitch_correction = true;
    s.solstice_active = true;
    Ok(s.clone())
}

/// Resets playback speed cleanly back to 1.0x (skip, seek, track end, mode change).
#[tauri::command]
async fn engine_reset_playback_rate(state: tauri::State<'_, Mutex<EngineState>>) -> Result<EngineState, String> {
    let mut s = state.lock().map_err(|e| e.to_string())?;
    s.solstice_playback_rate = 1.0;
    s.audio_pitch_correction = true;
    s.solstice_active = false;
    Ok(s.clone())
}

/// Master sleep-timer attenuation multiplier (1.0 = full volume, 0.0 = silent).
#[tauri::command]
async fn engine_set_master_attenuation(
    state: tauri::State<'_, Mutex<EngineState>>,
    attenuation: f32,
) -> Result<EngineState, String> {
    let mut s = state.lock().map_err(|e| e.to_string())?;
    s.master_attenuation = attenuation.clamp(0.0, 1.0);
    Ok(s.clone())
}

/// Early-handoff Solstice deck promotion: starts incoming deck at entry position
/// with pitch-preserved tempo ratio, without resetting playback to 0:00.
#[tauri::command]
async fn engine_solstice_handoff(
    state: tauri::State<'_, Mutex<EngineState>>,
    next_url: String,
    next_track_id: String,
    duration_secs: Option<f64>,
    entry_position_secs: Option<f64>,
    overlap_secs: Option<f64>,
    playback_rate: Option<f32>,
    target_deck: Option<usize>,
) -> Result<EngineState, String> {
    let mut s = state.lock().map_err(|e| e.to_string())?;
    if let Some(td) = target_deck {
        s.active_deck = td;
    } else {
        s.active_deck = 1 - s.active_deck;
    }
    s.stream_url = Some(next_url);
    s.current_track_id = Some(next_track_id);
    s.position_secs = entry_position_secs.unwrap_or(0.0).max(0.0);
    s.duration_secs = duration_secs.unwrap_or(0.0);
    s.is_playing = true;
    s.solstice_playback_rate = playback_rate.unwrap_or(1.0).clamp(0.92, 1.10);
    s.audio_pitch_correction = true;
    s.solstice_active = true;
    s.is_lookahead_primed = false;
    s.lookahead_track_id = None;
    s.lookahead_url = None;
    let _ = overlap_secs;
    solstice::set_playback_active_flag(true);
    Ok(s.clone())
}

// ── Native Offline .melo Storage Bridge ──────────────────────────────────────

fn get_offline_dir(app: &tauri::AppHandle) -> Result<PathBuf, String> {
    let path = app
        .path()
        .app_data_dir()
        .map_err(|e| e.to_string())?
        .join("offline_melo");
    if !path.exists() {
        fs::create_dir_all(&path).map_err(|e| e.to_string())?;
    }
    Ok(path)
}

#[tauri::command]
async fn save_offline_melo(
    app: tauri::AppHandle,
    filename: String,
    data: Vec<u8>,
    folder_name: Option<String>,
) -> Result<String, String> {
    tokio::task::spawn_blocking(move || {
        let base_dir = get_offline_dir(&app)?;
        let target_dir = match folder_name {
            Some(f) if !f.trim().is_empty() => {
                let sub = base_dir.join(f.trim());
                if !sub.exists() {
                    let _ = fs::create_dir_all(&sub);
                }
                sub
            }
            _ => base_dir,
        };
        let file_path = target_dir.join(&filename);
        fs::write(&file_path, data).map_err(|e| e.to_string())?;
        Ok(file_path.to_string_lossy().to_string())
    })
    .await
    .map_err(|e| e.to_string())?
}

#[tauri::command]
async fn read_offline_melo(app: tauri::AppHandle, filename: String) -> Result<Vec<u8>, String> {
    tokio::task::spawn_blocking(move || {
        let base_dir = get_offline_dir(&app)?;
        let direct_path = base_dir.join(&filename);
        if direct_path.exists() {
            return fs::read(&direct_path).map_err(|e| e.to_string());
        }
        // Search subdirectories for the file
        if let Ok(entries) = fs::read_dir(&base_dir) {
            for entry in entries.flatten() {
                if let Ok(file_type) = entry.file_type() {
                    if file_type.is_dir() {
                        let sub_file = entry.path().join(&filename);
                        if sub_file.exists() {
                            return fs::read(&sub_file).map_err(|e| e.to_string());
                        }
                    }
                }
            }
        }
        Err(format!("File {} not found in offline storage", filename))
    })
    .await
    .map_err(|e| e.to_string())?
}

#[tauri::command]
async fn list_offline_melo(app: tauri::AppHandle) -> Result<Vec<String>, String> {
    tokio::task::spawn_blocking(move || {
        let base_dir = get_offline_dir(&app)?;
        let mut list = Vec::new();
        fn scan_dir(dir: &Path, list: &mut Vec<String>) {
            if let Ok(entries) = fs::read_dir(dir) {
                for entry in entries.flatten() {
                    let p = entry.path();
                    if p.is_dir() {
                        scan_dir(&p, list);
                    } else if p.extension().map_or(false, |ext| ext == "melo") {
                        if let Some(name) = p.file_name().and_then(|n| n.to_str()) {
                            list.push(name.to_string());
                        }
                    }
                }
            }
        }
        scan_dir(&base_dir, &mut list);
        Ok(list)
    })
    .await
    .map_err(|e| e.to_string())?
}

// ── Local Folder Music Importer (.mp3, .flac, .wav, .m4a) ────────────────────

#[derive(Serialize, Deserialize, Clone, Debug)]
pub struct ScannedLocalTrack {
    pub id: String,
    pub title: String,
    pub artist: String,
    pub album: String,
    pub duration: f64,
    pub audio_url: String,
    pub file_path: String,
    pub file_size: u64,
    pub format: String,
}

#[tauri::command]
async fn pick_music_folder() -> Result<Option<String>, String> {
    tokio::task::spawn_blocking(move || {
        #[cfg(target_os = "windows")]
        {
            use std::process::Command;
            use std::os::windows::process::CommandExt;
            const CREATE_NO_WINDOW: u32 = 0x08000000;
            let mut cmd = Command::new("powershell");
            cmd.args(&[
                "-NoProfile",
                "-Command",
                "[System.Reflection.Assembly]::LoadWithPartialName('System.windows.forms') | Out-Null; $f = New-Object System.Windows.Forms.FolderBrowserDialog; $f.Description = 'Select Music Folder for MELØ'; if ($f.ShowDialog() -eq 'OK') { Write-Output $f.SelectedPath }",
            ]);
            cmd.creation_flags(CREATE_NO_WINDOW);
            let output = cmd.output().map_err(|e| e.to_string())?;
            let res = String::from_utf8_lossy(&output.stdout).trim().to_string();
            if !res.is_empty() {
                return Ok(Some(res));
            }
        }
        Ok(None)
    })
    .await
    .map_err(|e| e.to_string())?
}

fn scan_dir_recursive(dir: &Path, depth: usize, max_depth: usize, tracks: &mut Vec<ScannedLocalTrack>) {
    if depth > max_depth {
        return;
    }
    let entries = match fs::read_dir(dir) {
        Ok(e) => e,
        Err(_) => return,
    };

    for entry in entries.flatten() {
        let path = entry.path();
        if path.is_dir() {
            scan_dir_recursive(&path, depth + 1, max_depth, tracks);
        } else if let Some(ext) = path.extension().and_then(|s| s.to_str()) {
            let ext_lower = ext.to_lowercase();
            if matches!(ext_lower.as_str(), "mp3" | "flac" | "wav" | "m4a" | "ogg" | "aac" | "opus") {
                let file_name = path.file_stem().and_then(|s| s.to_str()).unwrap_or("Unknown Track");
                let parent_dir_name = path.parent().and_then(|p| p.file_name()).and_then(|s| s.to_str()).unwrap_or("Local Music");
                let meta = fs::metadata(&path).ok();
                let file_size = meta.map(|m| m.len()).unwrap_or(0);

                let (title, artist) = if let Some(pos) = file_name.find(" - ") {
                    let first = file_name[..pos].trim();
                    let second = file_name[pos + 3..].trim();
                    if first.chars().all(|c| c.is_ascii_digit()) {
                        (second.to_string(), parent_dir_name.to_string())
                    } else {
                        (second.to_string(), first.to_string())
                    }
                } else if let Some(stripped) = file_name.strip_prefix(|c: char| c.is_ascii_digit()) {
                    let mut s = stripped;
                    while let Some(more) = s.strip_prefix(|c: char| c.is_ascii_digit() || c == '.' || c == ' ' || c == '_' || c == '-') {
                        s = more;
                    }
                    let t = if !s.is_empty() { s.trim().to_string() } else { file_name.to_string() };
                    (t, parent_dir_name.to_string())
                } else {
                    (file_name.to_string(), parent_dir_name.to_string())
                };

                let estimated_duration = match ext_lower.as_str() {
                    "wav" => (file_size as f64 / 176400.0).max(10.0),
                    "flac" => (file_size as f64 / 100000.0).max(10.0),
                    _ => (file_size as f64 / 24000.0).max(10.0),
                };

                let path_str = path.to_string_lossy().to_string();
                use std::collections::hash_map::DefaultHasher;
                use std::hash::{Hash, Hasher};
                let mut hasher = DefaultHasher::new();
                path_str.hash(&mut hasher);
                let track_id = format!("local_{:x}", hasher.finish());

                tracks.push(ScannedLocalTrack {
                    id: track_id,
                    title,
                    artist,
                    album: parent_dir_name.to_string(),
                    duration: estimated_duration,
                    audio_url: path_str.clone(),
                    file_path: path_str,
                    file_size,
                    format: ext_lower,
                });
            }
        }
    }
}

#[tauri::command]
async fn scan_local_music_folder(
    state: tauri::State<'_, DbState>,
    folder_path: String,
) -> Result<Vec<ScannedLocalTrack>, String> {
    let p = PathBuf::from(&folder_path);
    if !p.exists() || !p.is_dir() {
        return Err(format!("Directory does not exist: {}", folder_path));
    }

    let _ = db_set_setting(state, "local_music_folder".to_string(), folder_path.clone()).await;

    let target_path = p.clone();
    let tracks = tokio::task::spawn_blocking(move || {
        let mut trs = Vec::new();
        scan_dir_recursive(&target_path, 0, 4, &mut trs);
        trs
    })
    .await
    .map_err(|e| e.to_string())?;

    println!("[LOCAL-MUSIC] Scanned {} audio tracks from {:?}", tracks.len(), folder_path);
    Ok(tracks)
}

#[tauri::command]
async fn read_local_file_bytes(file_path: String) -> Result<Vec<u8>, String> {
    tokio::task::spawn_blocking(move || {
        let p = PathBuf::from(&file_path);
        if !p.exists() {
            return Err(format!("File does not exist: {}", file_path));
        }
        fs::read(&p).map_err(|e| format!("Failed to read file: {}", e))
    })
    .await
    .map_err(|e| e.to_string())?
}

// ── System Media Controls Metadata Bridge ───────────────────────────────────

#[tauri::command]
async fn update_system_media(
    app: tauri::AppHandle,
    title: String,
    artist: String,
    album: String,
    cover_url: Option<String>,
    duration_secs: u64,
) -> Result<bool, String> {
    println!(
        "[TAURI-MEDIA] System media updated: {} - {} [{}] ({}s, cover: {:?})",
        title, artist, album, duration_secs, cover_url
    );
    if let Some(tray) = app.tray_by_id("melo-tray") {
        let _ = tray.set_tooltip(Some(format!("MELØ: {} — {}", title, artist)));
    }
    Ok(true)
}

#[tauri::command]
async fn update_tray_menu(
    app: tauri::AppHandle,
    title: String,
    artist: String,
    is_playing: bool,
) -> Result<bool, String> {
    if let Some(tray) = app.tray_by_id("melo-tray") {
        let _ = tray.set_tooltip(Some(format!("MELØ: {} — {}", title, artist)));

        let now_playing_text = if title.is_empty() {
            "Now Playing: Nothing playing".to_string()
        } else {
            format!("Now Playing: {} — {}", title, artist)
        };
        let play_pause_text = if is_playing { "Pause" } else { "Play" };

        let now_playing_i = MenuItem::with_id(&app, "now_playing", &now_playing_text, false, None::<&str>).map_err(|e| e.to_string())?;
        let sep1 = PredefinedMenuItem::separator(&app).map_err(|e| e.to_string())?;
        let play_pause_i = MenuItem::with_id(&app, "play_pause", play_pause_text, true, None::<&str>).map_err(|e| e.to_string())?;
        let next_i = MenuItem::with_id(&app, "next", "Next Track", true, None::<&str>).map_err(|e| e.to_string())?;
        let prev_i = MenuItem::with_id(&app, "prev", "Previous Track", true, None::<&str>).map_err(|e| e.to_string())?;
        let sep2 = PredefinedMenuItem::separator(&app).map_err(|e| e.to_string())?;
        let auro_toggle_i = MenuItem::with_id(&app, "toggle_auro", "Toggle AURØ", true, None::<&str>).map_err(|e| e.to_string())?;
        let show_i = MenuItem::with_id(&app, "show", "Show MELØ", true, None::<&str>).map_err(|e| e.to_string())?;
        let quit_i = MenuItem::with_id(&app, "quit", "Quit", true, None::<&str>).map_err(|e| e.to_string())?;

        let tray_menu = Menu::with_items(
            &app,
            &[
                &now_playing_i,
                &sep1,
                &play_pause_i,
                &next_i,
                &prev_i,
                &sep2,
                &auro_toggle_i,
                &show_i,
                &quit_i,
            ],
        ).map_err(|e| e.to_string())?;

        let _ = tray.set_menu(Some(tray_menu));
    }
    Ok(true)
}

#[tauri::command]
async fn exit_app(app: tauri::AppHandle) -> Result<(), String> {
    let _ = app.emit("melo-cloud-flush", ());
    tokio::time::sleep(std::time::Duration::from_millis(120)).await;
    auro_overlay::destroy_auro_overlay(&app);
    app.exit(0);
    Ok(())
}


// ── Automated OAuth Loopback HTTP Server (1-Click Google Sign-In) ───────────

fn urlencoding_decode(s: &str) -> String {
    let mut result = String::new();
    let mut chars = s.chars().peekable();
    while let Some(c) = chars.next() {
        if c == '%' {
            let h1 = chars.next();
            let h2 = chars.next();
            if let (Some(h1), Some(h2)) = (h1, h2) {
                if let Ok(byte) = u8::from_str_radix(&format!("{}{}", h1, h2), 16) {
                    result.push(byte as char);
                    continue;
                }
            }
        } else if c == '+' {
            result.push(' ');
        } else {
            result.push(c);
        }
    }
    result
}

fn extract_code_from_http_request(req: &str) -> Option<String> {
    let first_line = req.lines().next()?;
    let path = first_line.split_whitespace().nth(1)?;
    let query = path.split('?').nth(1)?;
    for pair in query.split('&') {
        let mut parts = pair.splitn(2, '=');
        let key = parts.next()?;
        let val = parts.next().unwrap_or("");
        if key == "code" {
            let decoded = urlencoding_decode(val);
            return Some(decoded);
        }
    }
    None
}

#[tauri::command]
async fn start_oauth_listener(app: tauri::AppHandle) -> Result<String, String> {
    println!("[OAUTH-SERVER] Starting loopback listener on 127.0.0.1:80...");

    tauri::async_runtime::spawn_blocking(move || {
        use std::io::{Read, Write};
        use std::net::TcpListener;
        use tauri::Emitter;

        // Try port 80 first (standard http://localhost), fallback to 8421
        let listener = TcpListener::bind("127.0.0.1:80")
            .or_else(|_| {
                println!("[OAUTH-SERVER] Port 80 not available, binding 127.0.0.1:8421...");
                TcpListener::bind("127.0.0.1:8421")
            })
            .map_err(|e| format!("Failed to bind loopback OAuth listener: {}", e))?;

        println!("[OAUTH-SERVER] Listening for Google OAuth redirect on {:?}", listener.local_addr());

        for stream in listener.incoming() {
            match stream {
                Ok(mut stream) => {
                    let mut buffer = [0u8; 8192];
                    let bytes_read = stream.read(&mut buffer).unwrap_or(0);
                    let req_str = String::from_utf8_lossy(&buffer[..bytes_read]);

                    if let Some(code) = extract_code_from_http_request(&req_str) {
                        println!("[OAUTH-SERVER] Successfully captured OAuth authorization code!");

                        let html = r#"<!DOCTYPE html>
<html lang="en">
<head>
  <meta charset="utf-8">
  <meta name="viewport" content="width=device-width, initial-scale=1">
  <title>MELØ - Signed In Successfully</title>
  <style>
    * { box-sizing: border-box; margin: 0; padding: 0; }
    body {
      background: #09090b;
      color: #fafafa;
      font-family: -apple-system, BlinkMacSystemFont, 'Segoe UI', Roboto, sans-serif;
      display: flex;
      align-items: center;
      justify-content: center;
      min-height: 100vh;
      overflow: hidden;
      position: relative;
    }
    .glow {
      position: absolute;
      width: 450px;
      height: 450px;
      background: radial-gradient(circle, rgba(168, 85, 247, 0.25) 0%, rgba(236, 72, 153, 0.1) 50%, transparent 70%);
      border-radius: 50%;
      filter: blur(60px);
      pointer-events: none;
    }
    .card {
      position: relative;
      z-index: 10;
      background: rgba(24, 24, 27, 0.85);
      border: 1px solid rgba(255, 255, 255, 0.12);
      border-radius: 28px;
      padding: 48px 40px;
      text-align: center;
      max-width: 420px;
      width: 90%;
      box-shadow: 0 25px 60px rgba(0, 0, 0, 0.7);
      backdrop-filter: blur(24px);
      animation: popIn 0.35s cubic-bezier(0.16, 1, 0.3, 1);
    }
    @keyframes popIn {
      from { opacity: 0; transform: scale(0.92) translateY(12px); }
      to { opacity: 1; transform: scale(1) translateY(0); }
    }
    .badge {
      display: inline-flex;
      align-items: center;
      justify-content: center;
      width: 68px;
      height: 68px;
      border-radius: 50%;
      background: linear-gradient(135deg, #a855f7, #ec4899);
      margin-bottom: 20px;
      font-size: 32px;
      box-shadow: 0 10px 30px rgba(168, 85, 247, 0.4);
    }
    h1 {
      font-size: 24px;
      font-weight: 800;
      margin-bottom: 8px;
      background: linear-gradient(135deg, #ffffff, #c084fc);
      -webkit-background-clip: text;
      -webkit-text-fill-color: transparent;
    }
    p {
      color: #a1a1aa;
      font-size: 14px;
      line-height: 1.6;
      margin-bottom: 24px;
    }
    .status {
      display: inline-block;
      padding: 8px 18px;
      border-radius: 9999px;
      background: rgba(34, 197, 94, 0.15);
      border: 1px solid rgba(34, 197, 94, 0.3);
      color: #4ade80;
      font-size: 13px;
      font-weight: 600;
    }
  </style>
</head>
<body>
  <div class="glow"></div>
  <div class="card">
    <div class="badge">✨</div>
    <h1>Signed In to MELØ!</h1>
    <p>Authentication was successful. Your account and cloud sync are now active.</p>
    <div class="status">✓ You can close this tab and return to MELØ</div>
  </div>
  <script>
    setTimeout(() => {
      try { window.close(); } catch(e) {}
    }, 2000);
  </script>
</body>
</html>"#;
                        let response = format!(
                            "HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{}",
                            html.len(),
                            html
                        );
                        let _ = stream.write_all(response.as_bytes());
                        let _ = stream.flush();

                        let _ = app.emit("oauth_code_received", &code);
                        return Ok(code);
                    }
                }
                Err(e) => {
                    eprintln!("[OAUTH-SERVER] Connection error: {}", e);
                    break;
                }
            }
        }
        Err("OAuth listener closed without receiving authorization code".to_string())
    })
    .await
    .map_err(|e| e.to_string())?
}

// ── Native yt-dlp Sidecar Engine (Repack Standalone Architecture) ───────────

#[derive(Serialize, Deserialize, Clone, Debug)]
pub struct YtDlpSearchResult {
    pub id: String,
    pub title: String,
    pub uploader: String,
    pub duration: Option<f64>,
}

#[derive(Serialize, Deserialize, Clone, Debug)]
pub struct YtDlpPlaylistResult {
    pub playlist_title: Option<String>,
    pub tracks: Vec<YtDlpSearchResult>,
}

fn get_writable_ytdlp_path(app: &tauri::AppHandle) -> Option<PathBuf> {
    let app_data = app.path().app_data_dir().ok()?;
    let _ = fs::create_dir_all(&app_data);
    #[cfg(target_os = "windows")]
    {
        Some(app_data.join("yt-dlp.exe"))
    }
    #[cfg(not(target_os = "windows"))]
    {
        Some(app_data.join("yt-dlp"))
    }
}

async fn ensure_fresh_ytdlp(app: &tauri::AppHandle) -> Option<PathBuf> {
    let target_path = get_writable_ytdlp_path(app)?;
    if target_path.exists() {
        if let Ok(meta) = fs::metadata(&target_path) {
            if let Ok(modified) = meta.modified() {
                if let Ok(elapsed) = modified.elapsed() {
                    if elapsed < std::time::Duration::from_secs(7 * 86400) {
                        return Some(target_path);
                    }
                }
            }
        }
    }

    println!("[YT-DLP] Checking / updating yt-dlp binary from GitHub releases...");
    let client = reqwest::Client::builder()
        .timeout(std::time::Duration::from_secs(30))
        .build()
        .ok()?;

    let download_url = if cfg!(target_os = "windows") {
        "https://github.com/yt-dlp/yt-dlp/releases/latest/download/yt-dlp.exe"
    } else if cfg!(target_os = "macos") {
        "https://github.com/yt-dlp/yt-dlp/releases/latest/download/yt-dlp_macos"
    } else {
        "https://github.com/yt-dlp/yt-dlp/releases/latest/download/yt-dlp"
    };

    if let Ok(res) = client.get(download_url).send().await {
        if res.status().is_success() {
            if let Ok(bytes) = res.bytes().await {
                if bytes.len() > 1_000_000 {
                    let tmp_path = target_path.with_extension("tmp");
                    if fs::write(&tmp_path, &bytes).is_ok() {
                        #[cfg(unix)]
                        {
                            use std::os::unix::fs::PermissionsExt;
                            let _ = fs::set_permissions(&tmp_path, fs::Permissions::from_mode(0o755));
                        }
                        if fs::rename(&tmp_path, &target_path).is_ok() {
                            println!("[YT-DLP] Successfully installed latest yt-dlp binary to {:?}", target_path);
                            return Some(target_path);
                        }
                    }
                }
            }
        }
    }

    if target_path.exists() {
        Some(target_path)
    } else {
        None
    }
}

fn resolve_ytdlp_binary_path(app: &tauri::AppHandle) -> Result<PathBuf, String> {
    let bin_names: &[&str] = if cfg!(target_os = "windows") {
        &["yt-dlp.exe", "yt-dlp-x86_64-pc-windows-msvc.exe"]
    } else if cfg!(target_os = "macos") {
        &[
            "yt-dlp",
            "yt-dlp-aarch64-apple-darwin",
            "yt-dlp-universal-apple-darwin",
            "yt-dlp-x86_64-apple-darwin",
        ]
    } else {
        &["yt-dlp", "yt-dlp-x86_64-unknown-linux-gnu"]
    };

    // 1. Writable app_data_dir copy
    if let Ok(app_data) = app.path().app_data_dir() {
        for name in bin_names {
            let p = app_data.join(name);
            if p.exists() {
                return Ok(p);
            }
        }
    }

    // 2. Beside running executable & binaries/
    if let Ok(exe_path) = std::env::current_exe() {
        if let Some(parent) = exe_path.parent() {
            for name in bin_names {
                let p = parent.join(name);
                if p.exists() {
                    return Ok(p);
                }
                let p_sub = parent.join("binaries").join(name);
                if p_sub.exists() {
                    return Ok(p_sub);
                }
            }
            if cfg!(target_os = "macos") {
                if let Some(contents) = parent.parent() {
                    for name in bin_names {
                        let mac_res = contents.join("Resources").join("binaries").join(name);
                        if mac_res.exists() {
                            return Ok(mac_res);
                        }
                    }
                }
            }
        }
    }

    // 3. Tauri Resource directory
    if let Ok(res_dir) = app.path().resource_dir() {
        for name in bin_names {
            let r_sub = res_dir.join("binaries").join(name);
            if r_sub.exists() {
                return Ok(r_sub);
            }
            let r_root = res_dir.join(name);
            if r_root.exists() {
                return Ok(r_root);
            }
        }
    }

    // 4. Dev project fallback
    #[cfg(target_os = "windows")]
    {
        let dev_bin = PathBuf::from(r"g:\music-player\apps\desktop\src-tauri\binaries\yt-dlp-x86_64-pc-windows-msvc.exe");
        if dev_bin.exists() {
            return Ok(dev_bin);
        }
    }

    Err("yt-dlp binary not found in any expected directory".to_string())
}

fn find_ytdlp_bin(app: &tauri::AppHandle) -> Option<PathBuf> {
    resolve_ytdlp_binary_path(app).ok()
}

#[allow(dead_code)]
async fn fetch_direct_innertube_audio_url(video_id: &str) -> Option<String> {
    if video_id.len() != 11 || video_id.starts_with("ytsearch") {
        return None;
    }

    let client = reqwest::Client::builder()
        .timeout(std::time::Duration::from_secs(4))
        .build()
        .ok()?;

    let clients = [
        serde_json::json!({
            "clientName": "ANDROID_VR",
            "clientVersion": "1.61.48",
            "androidSdkVersion": 34,
            "userAgent": "com.google.android.apps.youtube.vr.oculus/1.61.48 (Linux; U; Android 14; en_US; Quest 3; Build/UP1A.231005.007.A1; Cronet/132.0.6808.3)",
            "osName": "Android",
            "osVersion": "14",
            "hl": "en",
            "gl": "IN"
        }),
        serde_json::json!({
            "clientName": "IOS",
            "clientVersion": "20.10.4",
            "deviceMake": "Apple",
            "deviceModel": "iPhone16,2",
            "userAgent": "com.google.ios.youtube/20.10.4 (iPhone16,2; U; CPU iOS 18_1_0 like Mac OS X;)",
            "osName": "iPhone",
            "osVersion": "18.1.0.22B83",
            "hl": "en",
            "gl": "IN"
        }),
        serde_json::json!({
            "clientName": "TVHTML5_SIMPLY_EMBEDDED_PLAYER",
            "clientVersion": "2.0",
            "userAgent": "Mozilla/5.0 (PlayStation 4 3.11) AppleWebKit/537.78 (KHTML, like Gecko)",
            "hl": "en",
            "gl": "IN"
        }),
    ];

    for client_ctx in clients {
        let ua = client_ctx
            .get("userAgent")
            .and_then(|v| v.as_str())
            .unwrap_or("Mozilla/5.0");

        let body = serde_json::json!({
            "context": { "client": client_ctx },
            "videoId": video_id,
            "contentCheckOk": true,
            "racyCheckOk": true
        });

        if let Ok(res) = client
            .post("https://www.youtube.com/youtubei/v1/player?prettyPrint=false")
            .header("User-Agent", ua)
            .header("Content-Type", "application/json")
            .json(&body)
            .send()
            .await
        {
            if let Ok(json_val) = res.json::<serde_json::Value>().await {
                if let Some(formats) = json_val
                    .pointer("/streamingData/adaptiveFormats")
                    .and_then(|v| v.as_array())
                {
                    let mut best_m4a: Option<(u64, String)> = None;
                    let mut best_any_audio: Option<(u64, String)> = None;

                    for fmt in formats {
                        let mime = fmt.get("mimeType").and_then(|v| v.as_str()).unwrap_or("");
                        if !mime.starts_with("audio/") {
                            continue;
                        }
                        if let Some(url) = fmt.get("url").and_then(|v| v.as_str()) {
                            let bitrate = fmt.get("bitrate").and_then(|v| v.as_u64()).unwrap_or(0);
                            if mime.contains("mp4") {
                                if best_m4a.as_ref().map_or(true, |(b, _)| bitrate > *b) {
                                    best_m4a = Some((bitrate, url.to_string()));
                                }
                            }
                            if best_any_audio.as_ref().map_or(true, |(b, _)| bitrate > *b) {
                                best_any_audio = Some((bitrate, url.to_string()));
                            }
                        }
                    }

                    if let Some((_, url)) = best_m4a.or(best_any_audio) {
                        return Some(url);
                    }
                }
            }
        }
    }

    None
}

fn extract_clen_from_url(url: &str) -> Option<String> {
    if let Some(idx) = url.find("clen=") {
        let after = &url[idx + 5..];
        let end_idx = after.find('&').unwrap_or(after.len());
        let clen = &after[..end_idx];
        if !clen.is_empty() && clen.chars().all(|c| c.is_ascii_digit()) {
            return Some(clen.to_string());
        }
    }
    None
}

async fn melostream_handler(
    id: &str,
    range_val: Option<String>,
) -> Result<http::Response<Vec<u8>>, String> {
    let target = {
        match AUDIO_TARGET_MAP.read() {
            Ok(map) => map.get(id).cloned(),
            Err(_) => None,
        }
    };

    let target = match target {
        Some(t) => t,
        None => {
            let msg = format!("[MELOSTREAM] Stream id '{}' not found in map", id);
            log_to_melo_debug(&msg);
            return Ok(http::Response::builder()
                .status(404)
                .header("Access-Control-Allow-Origin", "*")
                .header("Access-Control-Allow-Methods", "GET, HEAD, OPTIONS")
                .header("Access-Control-Allow-Headers", "Range, Content-Type, Accept")
                .header("Access-Control-Expose-Headers", "Content-Range, Content-Length, Accept-Ranges")
                .body(b"Stream id not found".to_vec())
                .unwrap());
        }
    };

    let timeout_secs = if range_val.is_none() { 60 } else { 20 };

    // Process and cap Range header:
    // When incoming Range is open-ended (e.g. `bytes=0-`),
    // cap initial request to 512 KB chunk (`bytes=0-524287`) for instant start (<50ms),
    // and subsequent requests to 1 MB chunks (`bytes={start}-{start + 1048575}`).
    // CRITICAL: When range_val is None (e.g. full download / background cache), DO NOT cap to 512 KB!
    // Fetch the complete file (200 OK, full Content-Length).
    let mut range_nums: Option<(u64, u64)> = None;
    let effective_range = if let Some(ref range) = range_val {
        let trimmed_range = range.trim();
        if let Some(spec) = trimmed_range.strip_prefix("bytes=") {
            let parts: Vec<&str> = spec.split('-').collect();
            if parts.len() == 2 && parts[1].is_empty() {
                if let Ok(start) = parts[0].parse::<u64>() {
                    let chunk_size = if start == 0 { 524_287 } else { 1_048_575 };
                    let end = start + chunk_size;
                    range_nums = Some((start, end));
                    Some(format!("bytes={}-{}", start, end))
                } else {
                    Some(trimmed_range.to_string())
                }
            } else if parts.len() == 2 && !parts[1].is_empty() {
                if let (Ok(start), Ok(end)) = (parts[0].parse::<u64>(), parts[1].parse::<u64>()) {
                    range_nums = Some((start, end));
                }
                Some(trimmed_range.to_string())
            } else {
                Some(trimmed_range.to_string())
            }
        } else {
            Some(trimmed_range.to_string())
        }
    } else {
        None
    };

    let mut last_error: Option<String> = None;
    let mut upstream_res: Option<(u16, Option<String>, Option<String>, Option<String>, Vec<u8>)> = None;

    for attempt in 1..=3 {
        if attempt > 1 {
            let backoff = if attempt == 2 { 200 } else { 500 };
            tokio::time::sleep(tokio::time::Duration::from_millis(backoff)).await;
        }

        let use_query_range = attempt >= 2 && target.url.contains("googlevideo.com") && range_nums.is_some();
        let attempt_url = if use_query_range {
            if let Some((start, end)) = range_nums {
                providers::youtube::with_raw_range_query(&target.url, start, end)
            } else {
                target.url.clone()
            }
        } else {
            target.url.clone()
        };

        let send_result = providers::ipv4_affinity::send_with_ipv4_affinity(|client| {
            let mut req = client
                .get(&attempt_url)
                .timeout(std::time::Duration::from_secs(timeout_secs));

            // Forward exact headers, strip Origin/Referer
            if !target.headers.is_empty() {
                for (name, val) in &target.headers {
                    let lower = name.to_lowercase();
                    if lower == "origin" || lower == "referer" {
                        continue;
                    }
                    if let Ok(hn) = reqwest::header::HeaderName::from_bytes(name.as_bytes()) {
                        if let Ok(hv) = reqwest::header::HeaderValue::from_str(val) {
                            req = req.header(hn, hv);
                        }
                    }
                }
            } else {
                req = req.header(
                    reqwest::header::USER_AGENT,
                    "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/150.0.0.0 Safari/537.36",
                );
                req = req.header(reqwest::header::ACCEPT, "*/*");
            }

            if !use_query_range {
                if let Some(ref range_str) = effective_range {
                    if let Ok(hv) = reqwest::header::HeaderValue::from_str(range_str) {
                        req = req.header(reqwest::header::RANGE, hv);
                    }
                }
            }
            req
        })
        .await;

        let upstream = match send_result {
            Ok(w) => w.response,
            Err(e) => {
                let msg = format!("[MELOSTREAM] Attempt {}/3 send error for id={}: {}", attempt, id, e);
                log_to_melo_debug(&msg);
                last_error = Some(format!("Upstream send error: {}", e));
                continue;
            }
        };

        let status = upstream.status().as_u16();
        if status == 403 || status == 429 || status >= 500 {
            let msg = format!("[MELOSTREAM] Attempt {}/3 status {} for id={} (use_query_range={})", attempt, status, id, use_query_range);
            log_to_melo_debug(&msg);
            last_error = Some(format!("Upstream HTTP {}", status));
            continue;
        }

        let content_type = upstream
            .headers()
            .get(reqwest::header::CONTENT_TYPE)
            .and_then(|v| v.to_str().ok())
            .map(|s| s.to_string());
        let content_length = upstream
            .headers()
            .get(reqwest::header::CONTENT_LENGTH)
            .and_then(|v| v.to_str().ok())
            .map(|s| s.to_string());
        let content_range = upstream
            .headers()
            .get(reqwest::header::CONTENT_RANGE)
            .and_then(|v| v.to_str().ok())
            .map(|s| s.to_string());

        // Reject text/plain or text/html error bodies
        if let Some(ref ct) = content_type {
            if ct.contains("text/plain") || ct.contains("text/html") {
                let msg = format!("[MELOSTREAM] Attempt {}/3 rejected text content-type {:?} for id={}", attempt, ct, id);
                log_to_melo_debug(&msg);
                last_error = Some(format!("Invalid content-type: {}", ct));
                continue;
            }
        }

        let body = match upstream.bytes().await {
            Ok(b) => b.to_vec(),
            Err(e) => {
                let msg = format!("[MELOSTREAM] Attempt {}/3 body read error for id={}: {}", attempt, id, e);
                log_to_melo_debug(&msg);
                last_error = Some(format!("Body read error: {}", e));
                continue;
            }
        };

        // Reject 0-byte responses
        if body.is_empty() {
            let msg = format!("[MELOSTREAM] Attempt {}/3 received 0 bytes for id={}", attempt, id);
            log_to_melo_debug(&msg);
            last_error = Some("0 bytes received from upstream".to_string());
            continue;
        }

        upstream_res = Some((status, content_type, content_length, content_range, body));
        break;
    }

    let (status, content_type, content_length, content_range, body) = match upstream_res {
        Some(res) => res,
        None => {
            let err_str = last_error.unwrap_or_else(|| "All 3 upstream attempts failed".to_string());
            log_to_melo_debug(&format!("[MELOSTREAM_ALL_FAILED] id={} err={}", id, err_str));
            return Ok(http::Response::builder()
                .status(502)
                .header("Access-Control-Allow-Origin", "*")
                .header("Access-Control-Allow-Methods", "GET, HEAD, OPTIONS")
                .header("Access-Control-Allow-Headers", "Range, Content-Type, Accept")
                .header("Access-Control-Expose-Headers", "Content-Range, Content-Length, Accept-Ranges")
                .body(err_str.into_bytes())
                .unwrap());
        }
    };

    let (final_status, final_content_range) = if (status == 200 || status == 206) && range_nums.is_some() {
        let (s, _) = range_nums.unwrap();
        let body_len = body.len() as u64;
        let end_byte = if body_len > 0 { s + body_len - 1 } else { s };
        let cr = match content_range {
            Some(cr) if cr.starts_with("bytes ") && !cr.ends_with(&format!("/{}", body_len)) => cr,
            _ => {
                let real_total = extract_clen_from_url(&target.url).unwrap_or_else(|| "*".to_string());
                format!("bytes {}-{}/{}", s, end_byte, real_total)
            }
        };
        (206, Some(cr))
    } else {
        (status, content_range)
    };

    println!(
        "[MELOSTREAM] id={} req_range={:?} -> status={} content_type={:?} content_range={:?} bytes={}",
        id, range_val, final_status, content_type, final_content_range, body.len()
    );

    let mut builder = http::Response::builder()
        .status(final_status)
        .header("Content-Type", content_type.as_deref().unwrap_or("audio/mp4"))
        .header("Accept-Ranges", "bytes")
        .header("Access-Control-Allow-Origin", "*")
        .header("Access-Control-Allow-Methods", "GET, HEAD, OPTIONS")
        .header("Access-Control-Allow-Headers", "Range, Content-Type, Accept")
        .header("Access-Control-Expose-Headers", "Content-Range, Content-Length, Accept-Ranges");

    let chunk_len_str = body.len().to_string();
    if final_status == 206 {
        builder = builder.header("Content-Length", &chunk_len_str);
    } else if let Some(ref cl) = content_length {
        builder = builder.header("Content-Length", cl);
    } else {
        builder = builder.header("Content-Length", &chunk_len_str);
    }
    if let Some(ref cr) = final_content_range {
        builder = builder.header("Content-Range", cr);
    }

    Ok(builder.body(body).unwrap_or_else(|_| {
        http::Response::builder()
            .status(500)
            .header("Access-Control-Allow-Origin", "*")
            .body(b"Build error".to_vec())
            .unwrap()
    }))
}

async fn run_ytdlp_extract(
    ytdlp_bin: &Path,
    target_arg: &str,
    with_js_runtimes: bool,
    cookie_path: Option<&str>,
) -> Result<YtdlpStreamInfo, String> {
    let mut cmd = tokio::process::Command::new(ytdlp_bin);
    let mut args = vec![
        "--force-ipv4",
        "-f",
        "140/251/139/250/249/bestaudio[ext=m4a]/bestaudio[ext=webm]/bestaudio",
        "--extractor-args",
        "youtube:player_client=visionos,android_music;player_skip=webpage,configs",
        "--no-check-formats",
    ];
    if let Some(cp) = cookie_path {
        if Path::new(cp).is_file() {
            args.push("--cookies");
            args.push(cp);
        }
    }
    if with_js_runtimes {
        args.push("--js-runtimes");
        args.push("deno");
        args.push("--js-runtimes");
        args.push("node");
    }
    args.extend([
        "--print",
        "%(url)s",
        "--print",
        "%(http_headers)j",
        "--no-playlist",
        "--no-warnings",
        "--no-check-certificates",
        "--geo-bypass",
        "--socket-timeout",
        "10",
        target_arg,
    ]);
    cmd.args(&args);
    cmd.stdout(std::process::Stdio::piped());
    cmd.stderr(std::process::Stdio::piped());
    cmd.kill_on_drop(true);
    #[cfg(target_os = "windows")]
    {
        const CREATE_NO_WINDOW: u32 = 0x08000000;
        cmd.creation_flags(CREATE_NO_WINDOW);
    }

    eprintln!("[YT-DLP] Spawning {:?} with target_arg: {}", ytdlp_bin, target_arg);
    let child = cmd.spawn().map_err(|e| format!("Failed to spawn yt-dlp at {:?}: {}", ytdlp_bin, e))?;
    let output = tokio::time::timeout(
        std::time::Duration::from_secs(12),
        child.wait_with_output(),
    )
    .await
    .map_err(|_| "yt-dlp timed out after 12s".to_string())?
    .map_err(|e| format!("yt-dlp execution failed: {}", e))?;

    let stdout = String::from_utf8_lossy(&output.stdout).trim().to_string();
    let lines: Vec<&str> = stdout.lines().map(|l| l.trim()).filter(|l| !l.is_empty()).collect();
    if let Some(first_url) = lines.iter().find(|l| l.starts_with("http")) {
        let first_url = (*first_url).to_string();
        if first_url.contains(".m3u8") {
            eprintln!("[YT-DLP] Rejecting HLS manifest URL (WebView2 cannot play it): {}", &first_url[..std::cmp::min(80, first_url.len())]);
            return Err("HLS m3u8 not supported".into());
        }
        let headers: HashMap<String, String> = lines
            .iter()
            .find(|l| l.starts_with('{') && l.ends_with('}'))
            .and_then(|s| serde_json::from_str::<HashMap<String, String>>(s).ok())
            .unwrap_or_default();
        eprintln!("[YT-DLP] Extracted direct progressive stream URL: {} (headers: {} keys)", &first_url[..std::cmp::min(80, first_url.len())], headers.len());
        return Ok(YtdlpStreamInfo {
            url: first_url,
            http_headers: headers,
        });
    }

    let stderr = String::from_utf8_lossy(&output.stderr).trim().to_string();
    eprintln!("[YT-DLP] Failed. Stderr: {}", stderr);
    Err(format!("yt-dlp failed: {}", if stderr.is_empty() { stdout } else { stderr }))
}

pub fn log_to_melo_debug(msg: &str) {
    eprintln!("{}", msg);
    let msg_owned = msg.to_string();
    tokio::task::spawn_blocking(move || {
        let log_path = if let Ok(appdata) = std::env::var("APPDATA") {
            let dir = std::path::PathBuf::from(appdata).join("com.melo.desktop");
            let _ = std::fs::create_dir_all(&dir);
            dir.join("melo_debug.log")
        } else if let Ok(profile) = std::env::var("USERPROFILE") {
            std::path::PathBuf::from(profile).join("melo_debug.log")
        } else {
            std::path::PathBuf::from("melo_debug.log")
        };

        use std::io::Write;
        if let Ok(mut file) = std::fs::OpenOptions::new().create(true).append(true).open(log_path) {
            let now = std::time::SystemTime::now()
                .duration_since(std::time::UNIX_EPOCH)
                .unwrap_or_default()
                .as_millis();
            let _ = writeln!(file, "[{}] {}", now, msg_owned);
        }
    });
}

#[tauri::command]
async fn append_debug_log(msg: String) -> Result<(), ()> {
    log_to_melo_debug(&format!("[DEBUG_LOG] {}", msg));
    Ok(())
}

fn extract_youtube_video_id(input: &str) -> Option<String> {
    let s = input.trim();
    let s = s.strip_prefix("yt-").unwrap_or(s);
    if s.len() == 11 && s.chars().all(|c| c.is_ascii_alphanumeric() || c == '-' || c == '_') {
        return Some(s.to_string());
    }
    if let Some(pos) = s.find("v=") {
        let after_v = &s[pos + 2..];
        let id: String = after_v.chars().take_while(|c| c.is_ascii_alphanumeric() || *c == '-' || *c == '_').collect();
        if id.len() == 11 {
            return Some(id);
        }
    }
    if let Some(pos) = s.find("youtu.be/") {
        let after = &s[pos + 9..];
        let id: String = after.chars().take_while(|c| c.is_ascii_alphanumeric() || *c == '-' || *c == '_').collect();
        if id.len() == 11 {
            return Some(id);
        }
    }
    None
}

#[tauri::command]
async fn evict_resolve_cache(target: String) {
    let trimmed = target.trim();
    if trimmed == "*" {
        if let Ok(mut cache) = RESOLVE_STREAM_CACHE.write() {
            cache.clear();
        }
        providers::ipv4_affinity::clear_all_affinity().await;
        return;
    }
    let clean_id = trimmed.strip_prefix("yt-").unwrap_or(trimmed).trim();
    if let Ok(mut cache) = RESOLVE_STREAM_CACHE.write() {
        cache.remove(trimmed);
        cache.remove(clean_id);
        cache.remove(&format!("yt:{}", clean_id));
        let keys_to_remove: Vec<String> = cache
            .keys()
            .filter(|k| k.starts_with(&format!("yt:{}::", clean_id)) || k.starts_with(&format!("{}::", trimmed)))
            .cloned()
            .collect();
        for k in keys_to_remove {
            cache.remove(&k);
        }
        if let Some(vid) = extract_youtube_video_id(trimmed) {
            cache.remove(&vid);
            cache.remove(&format!("yt:{}", vid));
        }
    }
}

const STREAM_HEAD_SPAN_BYTES: u64 = 4 * 1024 * 1024; // 4 MiB head-span protection
const STREAM_HEAD_POOL_MAX_BYTES: u64 = 192 * 1024 * 1024;

fn resolve_stream_cache_dir(app: &tauri::AppHandle) -> Option<PathBuf> {
    if let Ok(local_data) = app.path().app_local_data_dir() {
        return Some(local_data.join("stream_cache"));
    }
    app.path().app_data_dir().ok().map(|p| p.join("stream_cache"))
}

fn resolve_legacy_audio_cache_dir(app: &tauri::AppHandle) -> Option<PathBuf> {
    app.path().app_data_dir().ok().map(|p| p.join("audio_cache"))
}

fn sanitize_filename(name: &str) -> String {
    name.chars()
        .map(|c| if c.is_alphanumeric() || c == '-' || c == '_' { c } else { '_' })
        .collect()
}

/// Bounded LRU disk cleanup with 4 MiB head-span protection:
/// When full-stream storage exceeds `max_bytes`, preserves the first 4 MiB (`<stem>.head`)
/// of recently evicted tracks inside a separate bounded head pool so intro analysis and
/// instant track restarts stay fast while reclaiming the tail bytes.
fn enforce_audio_cache_lru(cache_dir: &std::path::Path, max_bytes: u64) {
    let mut full_files = Vec::new();
    let mut head_files = Vec::new();
    let mut total_full_size: u64 = 0;
    let mut total_head_size: u64 = 0;

    if let Ok(entries) = std::fs::read_dir(cache_dir) {
        for entry in entries.flatten() {
            let path = entry.path();
            let ext = path.extension().and_then(|e| e.to_str()).unwrap_or("");
            if ext == "audio" || ext == "m4a" || ext == "mp3" || ext == "webm" {
                if let Ok(meta) = entry.metadata() {
                    let size = meta.len();
                    total_full_size += size;
                    let mtime = meta.modified().unwrap_or(std::time::SystemTime::UNIX_EPOCH);
                    full_files.push((path, size, mtime));
                }
            } else if ext == "head" {
                if let Ok(meta) = entry.metadata() {
                    let size = meta.len();
                    total_head_size += size;
                    let mtime = meta.modified().unwrap_or(std::time::SystemTime::UNIX_EPOCH);
                    head_files.push((path, size, mtime));
                }
            } else if path.to_string_lossy().contains(".tmp") {
                if let Ok(meta) = entry.metadata() {
                    if let Ok(mtime) = meta.modified() {
                        if let Ok(elapsed) = std::time::SystemTime::now().duration_since(mtime) {
                            if elapsed.as_secs() > 600 {
                                let _ = std::fs::remove_file(&path);
                            }
                        }
                    }
                }
            }
        }
    }

    if total_full_size > max_bytes {
        full_files.sort_by_key(|(_, _, mtime)| *mtime);
        for (path, size, _) in full_files {
            if total_full_size <= max_bytes {
                break;
            }
            // Protect tracks smaller than or equal to 4 MiB while room exists, or extract their
            // 4 MiB head span before removing the tail.
            if size <= STREAM_HEAD_SPAN_BYTES {
                if let Some(stem) = path.file_stem().and_then(|s| s.to_str()) {
                    let head_path = cache_dir.join(format!("{}.head", stem));
                    if std::fs::rename(&path, &head_path).is_ok() {
                        total_full_size = total_full_size.saturating_sub(size);
                        total_head_size += size;
                        continue;
                    }
                }
            } else if let Some(stem) = path.file_stem().and_then(|s| s.to_str()) {
                let head_path = cache_dir.join(format!("{}.head", stem));
                if !head_path.exists() {
                    if let Ok(mut src) = std::fs::File::open(&path) {
                        use std::io::{Read, Write};
                        let mut buf = vec![0u8; STREAM_HEAD_SPAN_BYTES as usize];
                        if let Ok(n) = src.read(&mut buf) {
                            if n > 0 {
                                if let Ok(mut dst) = std::fs::File::create(&head_path) {
                                    if dst.write_all(&buf[..n]).is_ok() {
                                        total_head_size += n as u64;
                                    }
                                }
                            }
                        }
                    }
                }
            }

            if std::fs::remove_file(&path).is_ok() {
                total_full_size = total_full_size.saturating_sub(size);
            }
        }
    }

    if total_head_size > STREAM_HEAD_POOL_MAX_BYTES {
        head_files.sort_by_key(|(_, _, mtime)| *mtime);
        for (path, size, _) in head_files {
            if total_head_size <= STREAM_HEAD_POOL_MAX_BYTES {
                break;
            }
            if std::fs::remove_file(&path).is_ok() {
                total_head_size = total_head_size.saturating_sub(size);
            }
        }
    }
}

#[tauri::command]
async fn get_cached_audio_path(app: tauri::AppHandle, track_id: String) -> Option<String> {
    tokio::task::spawn_blocking(move || {
        let mut candidate_dirs = Vec::new();
        if let Some(d) = resolve_stream_cache_dir(&app) {
            candidate_dirs.push(d);
        }
        if let Some(d) = resolve_legacy_audio_cache_dir(&app) {
            candidate_dirs.push(d);
        }

        let clean_id = track_id.strip_prefix("yt-").unwrap_or(&track_id);
        let safe_id = {
            let s = sanitize_filename(clean_id);
            if s.len() > 80 {
                use std::hash::{Hash, Hasher};
                let mut hasher = std::collections::hash_map::DefaultHasher::new();
                clean_id.hash(&mut hasher);
                format!("{}_{:x}", &s[..60], hasher.finish())
            } else {
                s
            }
        };

        for cache_dir in candidate_dirs {
            let audio_path = cache_dir.join(format!("{}.audio", safe_id));
            if audio_path.exists() {
                if let Ok(meta) = std::fs::metadata(&audio_path) {
                    if meta.len() > 600 * 1024 {
                        let now = std::time::SystemTime::now();
                        let _ = std::fs::File::open(&audio_path).and_then(|f| f.set_modified(now));
                        return Some(audio_path.to_string_lossy().to_string());
                    }
                }
            }

            let m4a_path = cache_dir.join(format!("{}.m4a", safe_id));
            if m4a_path.exists() {
                if let Ok(meta) = std::fs::metadata(&m4a_path) {
                    if meta.len() > 600 * 1024 {
                        let now = std::time::SystemTime::now();
                        let _ = std::fs::File::open(&m4a_path).and_then(|f| f.set_modified(now));
                        return Some(m4a_path.to_string_lossy().to_string());
                    }
                }
            }
        }

        None
    })
    .await
    .ok()
    .flatten()
}

#[tauri::command]
async fn delete_cached_audio(app: tauri::AppHandle, track_id: String) -> Result<(), String> {
    let tid = track_id.clone();
    tokio::task::spawn_blocking(move || {
        let mut candidate_dirs = Vec::new();
        if let Some(d) = resolve_stream_cache_dir(&app) {
            candidate_dirs.push(d);
        }
        if let Some(d) = resolve_legacy_audio_cache_dir(&app) {
            candidate_dirs.push(d);
        }
        let clean_id = tid.strip_prefix("yt-").unwrap_or(&tid);
        let safe_id = {
            let s = sanitize_filename(clean_id);
            if s.len() > 80 {
                use std::hash::{Hash, Hasher};
                let mut hasher = std::collections::hash_map::DefaultHasher::new();
                clean_id.hash(&mut hasher);
                format!("{}_{:x}", &s[..60], hasher.finish())
            } else {
                s
            }
        };
        for cache_dir in candidate_dirs {
            let _ = std::fs::remove_file(cache_dir.join(format!("{}.audio", safe_id)));
            let _ = std::fs::remove_file(cache_dir.join(format!("{}.m4a", safe_id)));
            let _ = std::fs::remove_file(cache_dir.join(format!("{}.audio.tmp", safe_id)));
            let _ = std::fs::remove_file(cache_dir.join(format!("{}.head", safe_id)));
        }
        Ok::<(), String>(())
    })
    .await
    .map_err(|e| e.to_string())??;

    evict_resolve_cache(track_id).await;
    Ok(())
}

#[tauri::command]
async fn cache_audio_stream(app: tauri::AppHandle, track_id: String, url: String) -> Result<(), String> {
    if url.is_empty() || url.starts_with("asset:") || url.starts_with("blob:") || url.starts_with("file:") {
        return Ok(());
    }

    tauri::async_runtime::spawn(async move {
        if let Some(cache_dir) = resolve_stream_cache_dir(&app) {
            let _ = std::fs::create_dir_all(&cache_dir);

            let clean_id = track_id.strip_prefix("yt-").unwrap_or(&track_id);
            let safe_id = {
                let s = sanitize_filename(clean_id);
                if s.len() > 80 {
                    use std::hash::{Hash, Hasher};
                    let mut hasher = std::collections::hash_map::DefaultHasher::new();
                    clean_id.hash(&mut hasher);
                    format!("{}_{:x}", &s[..60], hasher.finish())
                } else {
                    s
                }
            };
            let final_path = cache_dir.join(format!("{}.audio", safe_id));
            let tmp_path = cache_dir.join(format!("{}.audio.tmp", safe_id));

            if final_path.exists() {
                if let Ok(meta) = std::fs::metadata(&final_path) {
                    if meta.len() > 600 * 1024 {
                        let _ = std::fs::File::open(&final_path).and_then(|f| f.set_modified(std::time::SystemTime::now()));
                        return;
                    }
                }
            }

            let event_track_id = if track_id.trim().is_empty() {
                clean_id.to_string()
            } else {
                track_id.clone()
            };

            let ua = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36";
            let Ok((bytes_written, total_bytes)) = crate::flac_download::stream_url_to_file_fast(
                &app,
                &url,
                &tmp_path,
                &event_track_id,
                "standard",
                Some(ua),
            )
            .await
            else {
                let _ = tokio::fs::remove_file(&tmp_path).await;
                return;
            };

            if bytes_written <= 600_000 {
                let _ = tokio::fs::remove_file(&tmp_path).await;
                return;
            }

            if std::fs::rename(&tmp_path, &final_path).is_ok() {
                let _ = app.emit(
                    "download-progress",
                    serde_json::json!({
                        "trackId": event_track_id,
                        "kind": "standard",
                        "bytesDownloaded": bytes_written,
                        "totalBytes": total_bytes,
                        "percent": 100.0,
                    }),
                );
                eprintln!("[AUDIO_CACHE] Successfully cached track '{}' ({} bytes) in {:?}", clean_id, bytes_written, final_path);
            } else {
                let _ = tokio::fs::remove_file(&tmp_path).await;
            }

            enforce_audio_cache_lru(&cache_dir, 750 * 1024 * 1024);
        }
    });

    Ok(())
}

#[tauri::command]
async fn resolve_ytdlp_stream(
    app: tauri::AppHandle,
    _state: tauri::State<'_, DbState>,
    video_id: Option<String>,
    id_or_url: Option<String>,
    force_refresh: Option<bool>,
    quality_policy: Option<String>,
) -> Result<serde_json::Value, String> {
    let raw_input = video_id.or(id_or_url).unwrap_or_default();
    let trimmed = raw_input.trim().to_string();
    if trimmed.is_empty() {
        let _ = append_debug_log("[RUST_RESOLVE_ERR] Empty video_id".to_string()).await;
        return Err("Empty video_id".to_string());
    }

    let policy = quality_policy
        .as_deref()
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .unwrap_or("default")
        .to_string();
    let should_force_refresh = force_refresh.unwrap_or(false);

    let maybe_yt_id = extract_youtube_video_id(&trimmed);
    let canonical_base = if let Some(ref vid) = maybe_yt_id {
        format!("yt:{}", vid)
    } else {
        trimmed.clone()
    };
    let canonical_key = format!("{}::{}", canonical_base, policy);
    let clean_id = maybe_yt_id.as_deref().unwrap_or_else(|| trimmed.strip_prefix("yt-").unwrap_or(&trimmed).trim());

    if should_force_refresh {
        if let Ok(mut cache) = RESOLVE_STREAM_CACHE.write() {
            cache.remove(&trimmed);
            cache.remove(&canonical_base);
            cache.remove(&canonical_key);
            cache.remove(clean_id);
            if let Some(ref vid) = maybe_yt_id {
                cache.remove(vid);
            }
        }
    } else {
        // 1. Check Local LRU Disk Cache (stream_cache / legacy audio_cache)
        if let Some(cached_path) = get_cached_audio_path(app.clone(), clean_id.to_string()).await {
            return Ok(serde_json::json!({
                "url": cached_path,
                "source": "local-cache-hit"
            }));
        }

        // 2. Check Short-lived Memory Resolution Cache (< 15 min old)
        if let Ok(cache) = RESOLVE_STREAM_CACHE.read() {
            if let Some((val, inst)) = cache
                .get(&canonical_key)
                .or_else(|| cache.get(&canonical_base))
                .or_else(|| cache.get(&trimmed))
            {
                if inst.elapsed().as_secs() < 900 {
                    return Ok(val.clone());
                }
            }
        }
    }

    // 3. Global Request Coalescing across InnerTube + yt-dlp keyed by (canonical_base, quality_policy)
    let inflight_key = canonical_key.clone();
    let mut in_flight_rx = None;
    let mut is_leader = false;
    let mut leader_tx = None;
    {
        let mut inflight = IN_FLIGHT_RESOLUTIONS.lock().await;
        if let Some(sender) = inflight.get(&inflight_key) {
            in_flight_rx = Some(sender.subscribe());
        } else {
            let (tx, _) = tokio::sync::broadcast::channel(8);
            inflight.insert(inflight_key.clone(), tx.clone());
            leader_tx = Some(tx);
            is_leader = true;
        }
    }

    if let Some(mut rx) = in_flight_rx {
        match rx.recv().await {
            Ok(res) => return res,
            Err(_) => {
                // Fall through if leader dropped unexpectedly
            }
        }
    }

    let final_res: Result<serde_json::Value, String> = (async {
        // 3.5. Native Rust InnerTube Fast-Path (1.5s Hedged Slow-Start + 1 MiB Probe + IPv4 Affinity)
        if let Some(ref vid) = maybe_yt_id {
            let t0 = std::time::Instant::now();
            match providers::youtube::resolve_innertube_direct(vid, None).await {
                Ok(inner) => {
                    let stream_url = register_audio_stream_target(&inner.url, inner.headers);
                    let elapsed_ms = t0.elapsed().as_millis();
                    let val = serde_json::json!({
                        "url": stream_url,
                        "source": "innertube-fast",
                        "codec": inner.codec_label,
                        "mimeType": inner.mime_type,
                        "client": inner.client_used,
                        "itag": inner.itag,
                        "timeMs": elapsed_ms
                    });

                    if let Ok(mut cache) = RESOLVE_STREAM_CACHE.write() {
                        if cache.len() > 100 { cache.clear(); }
                        cache.insert(canonical_key.clone(), (val.clone(), std::time::Instant::now()));
                        cache.insert(canonical_base.clone(), (val.clone(), std::time::Instant::now()));
                        if canonical_base != trimmed {
                            cache.insert(trimmed.clone(), (val.clone(), std::time::Instant::now()));
                        }
                        cache.insert(vid.clone(), (val.clone(), std::time::Instant::now()));
                    }

                    return Ok(val);
                }
                Err(e) => {
                    let elapsed_ms = t0.elapsed().as_millis();
                    eprintln!("[RESOLVE_STREAM] InnerTube fast-path failed for '{}' in {}ms ({}). Falling back to yt-dlp...", vid, elapsed_ms, e);
                }
            }
        }

        // 4. Prepare target_arg for yt-dlp
        let target_arg = if trimmed.starts_with("ytsearch")
            || trimmed.starts_with("scsearch")
        {
            trimmed.clone()
        } else if let Some(ref vid) = maybe_yt_id {
            format!("https://www.youtube.com/watch?v={}", vid)
        } else if trimmed.starts_with("http://") || trimmed.starts_with("https://") {
            trimmed.clone()
        } else {
            format!("https://www.youtube.com/watch?v={}", clean_id)
        };

        let ytdlp_bin = resolve_ytdlp_binary_path(&app)?;
        let mut extract_result = run_ytdlp_extract(&ytdlp_bin, &target_arg, true, None).await;

        if let Err(ref err_msg) = extract_result {
            if err_msg.contains("no such option")
                || err_msg.contains("unrecognized option")
                || err_msg.contains("unknown option")
            {
                extract_result = run_ytdlp_extract(&ytdlp_bin, &target_arg, false, None).await;
                let updater_app = app.clone();
                tauri::async_runtime::spawn(async move {
                    let _ = ensure_fresh_ytdlp(&updater_app).await;
                });
            }
        }

        if extract_result.is_err() {
            let is_timeout = extract_result.as_ref().err().map_or(false, |e| e.contains("timed out"));
            if !is_timeout {
                if let Some(fresh_bin) = ensure_fresh_ytdlp(&app).await {
                    if fresh_bin != ytdlp_bin {
                        extract_result = run_ytdlp_extract(&fresh_bin, &target_arg, true, None).await;
                    }
                }
            }
        }

        match extract_result {
            Ok(stream_info) => {
                if stream_info.url.contains(".m3u8") {
                    Err("HLS .m3u8 manifest rejected".into())
                } else {
                    let stream_url = if stream_info.url.contains("googlevideo.com") {
                        register_audio_stream_target(&stream_info.url, stream_info.http_headers)
                    } else {
                        stream_info.url
                    };

                    let val = serde_json::json!({
                        "url": stream_url,
                        "source": "melostream-proxy"
                    });

                    if let Ok(mut cache) = RESOLVE_STREAM_CACHE.write() {
                        if cache.len() > 100 { cache.clear(); }
                        cache.insert(canonical_key.clone(), (val.clone(), std::time::Instant::now()));
                        cache.insert(canonical_base.clone(), (val.clone(), std::time::Instant::now()));
                        if canonical_base != trimmed {
                            cache.insert(trimmed.clone(), (val.clone(), std::time::Instant::now()));
                        }
                        if let Some(ref vid) = maybe_yt_id {
                            cache.insert(vid.clone(), (val.clone(), std::time::Instant::now()));
                        }
                    }

                    Ok(val)
                }
            }
            Err(err_msg) => Err(err_msg),
        }
    })
    .await;

    if is_leader {
        let mut inflight = IN_FLIGHT_RESOLUTIONS.lock().await;
        inflight.remove(&inflight_key);
        if let Some(tx) = leader_tx {
            let _ = tx.send(final_res.clone());
        }
    }

    final_res
}

fn find_first_video_id(node: &serde_json::Value) -> Option<String> {
    if let Some(obj) = node.as_object() {
        if let Some(vid) = obj.get("videoId").and_then(|v| v.as_str()) {
            if vid.len() == 11 {
                return Some(vid.to_string());
            }
        }
        for val in obj.values() {
            if let Some(found) = find_first_video_id(val) {
                return Some(found);
            }
        }
    } else if let Some(arr) = node.as_array() {
        for item in arr {
            if let Some(found) = find_first_video_id(item) {
                return Some(found);
            }
        }
    }
    None
}

fn extract_ytm_songs_recursive(node: &serde_json::Value, out: &mut Vec<serde_json::Value>) {
    if let Some(obj) = node.as_object() {
        if let Some(renderer) = obj.get("musicResponsiveListItemRenderer") {
            let video_id = renderer
                .pointer("/playlistItemData/videoId")
                .and_then(|v| v.as_str())
                .map(|s| s.to_string())
                .or_else(|| {
                    renderer
                        .pointer("/overlay/musicItemThumbnailOverlayRenderer/content/musicPlayButtonRenderer/playNavigationEndpoint/watchEndpoint/videoId")
                        .and_then(|v| v.as_str())
                        .map(|s| s.to_string())
                })
                .or_else(|| {
                    renderer
                        .pointer("/flexColumns/0/musicResponsiveListItemFlexColumnRenderer/text/runs/0/navigationEndpoint/watchEndpoint/videoId")
                        .and_then(|v| v.as_str())
                        .map(|s| s.to_string())
                })
                .or_else(|| find_first_video_id(renderer))
                .unwrap_or_default();

            if video_id.len() == 11 {
                let title = renderer
                    .pointer("/flexColumns/0/musicResponsiveListItemFlexColumnRenderer/text/runs/0/text")
                    .and_then(|v| v.as_str())
                    .unwrap_or("")
                    .trim()
                    .to_string();

                let mut artist_parts: Vec<String> = Vec::new();
                let mut album = String::new();
                let mut duration_secs: u64 = 0;

                if let Some(flex_cols) = renderer.get("flexColumns").and_then(|v| v.as_array()) {
                    for col in flex_cols.iter().skip(1) {
                        if let Some(runs) = col
                            .pointer("/musicResponsiveListItemFlexColumnRenderer/text/runs")
                            .and_then(|v| v.as_array())
                        {
                            for run in runs {
                                let txt = run.get("text").and_then(|v| v.as_str()).unwrap_or("").trim();
                                if txt.is_empty()
                                    || txt == "•"
                                    || txt == ","
                                    || txt == "&"
                                    || txt.eq_ignore_ascii_case("Song")
                                    || txt.eq_ignore_ascii_case("Video")
                                    || txt.contains("views")
                                    || txt.contains("plays")
                                {
                                    continue;
                                }

                                let parts: Vec<&str> = txt.split(':').collect();
                                if (parts.len() == 2 || parts.len() == 3)
                                    && parts.iter().all(|p| !p.is_empty() && p.chars().all(|c| c.is_ascii_digit()))
                                {
                                    if parts.len() == 2 {
                                        let m = parts[0].parse::<u64>().unwrap_or(0);
                                        let s = parts[1].parse::<u64>().unwrap_or(0);
                                        duration_secs = m * 60 + s;
                                    } else if parts.len() == 3 {
                                        let h = parts[0].parse::<u64>().unwrap_or(0);
                                        let m = parts[1].parse::<u64>().unwrap_or(0);
                                        let s = parts[2].parse::<u64>().unwrap_or(0);
                                        duration_secs = h * 3600 + m * 60 + s;
                                    }
                                    continue;
                                }

                                let page_type = run
                                    .pointer("/navigationEndpoint/browseEndpoint/browseEndpointContextSupportedConfigs/browseEndpointContextMusicConfig/pageType")
                                    .and_then(|v| v.as_str())
                                    .unwrap_or("");

                                if page_type == "MUSIC_PAGE_TYPE_ALBUM" {
                                    album = txt.to_string();
                                } else if page_type == "MUSIC_PAGE_TYPE_ARTIST"
                                    || page_type == "MUSIC_PAGE_TYPE_USER_CHANNEL"
                                {
                                    if !artist_parts.contains(&txt.to_string()) {
                                        artist_parts.push(txt.to_string());
                                    }
                                } else if artist_parts.is_empty() {
                                    artist_parts.push(txt.to_string());
                                }
                            }
                        }
                    }
                }

                let mut thumb = renderer
                    .pointer("/thumbnail/musicThumbnailRenderer/thumbnail/thumbnails")
                    .and_then(|v| v.as_array())
                    .and_then(|arr| arr.last())
                    .and_then(|t| t.get("url"))
                    .and_then(|v| v.as_str())
                    .unwrap_or("")
                    .to_string();

                if thumb.contains("=w") && thumb.contains("-h") {
                    if let Some(idx) = thumb.find("=w") {
                        thumb = format!("{}=w544-h544-l90-rj", &thumb[..idx]);
                    }
                }

                if !title.is_empty() {
                    let artist_str = if artist_parts.is_empty() {
                        "Unknown Artist".to_string()
                    } else {
                        artist_parts.join(", ")
                    };

                    let video_type = renderer
                        .pointer("/overlay/musicItemThumbnailOverlayRenderer/content/musicPlayButtonRenderer/playNavigationEndpoint/watchEndpoint/watchEndpointMusicSupportedConfigs/watchEndpointMusicConfig/musicVideoType")
                        .and_then(|v| v.as_str())
                        .or_else(|| {
                            renderer
                                .pointer("/flexColumns/0/musicResponsiveListItemFlexColumnRenderer/text/runs/0/navigationEndpoint/watchEndpoint/watchEndpointMusicSupportedConfigs/watchEndpointMusicConfig/musicVideoType")
                                .and_then(|v| v.as_str())
                        })
                        .unwrap_or("UNKNOWN")
                        .to_string();
                    let is_master = video_type == "MUSIC_VIDEO_TYPE_ATV";

                    out.push(serde_json::json!({
                        "id": format!("yt-{}", video_id),
                        "providerTrackId": format!("yt-{}", video_id),
                        "videoId": video_id,
                        "title": title,
                        "artist": artist_str,
                        "album": if album.is_empty() { title.clone() } else { album },
                        "albumArt": thumb,
                        "duration": duration_secs,
                        "source": "youtube",
                        "videoType": video_type,
                        "isStudioMaster": is_master
                    }));
                }
            }
        }

        for val in obj.values() {
            extract_ytm_songs_recursive(val, out);
        }
    } else if let Some(arr) = node.as_array() {
        for item in arr {
            extract_ytm_songs_recursive(item, out);
        }
    }
}

#[tauri::command]
async fn search_ytmusic_native(query: String, gl: Option<String>, hl: Option<String>) -> Result<Vec<serde_json::Value>, String> {
    let trimmed = query.trim().to_string();
    if trimmed.is_empty() {
        return Ok(vec![]);
    }
    let gl_value = gl.unwrap_or_else(|| "IN".to_string());
    let hl_value = hl.unwrap_or_else(|| "en".to_string());

    let client = reqwest::Client::builder()
        .timeout(std::time::Duration::from_secs(7))
        .build()
        .map_err(|e| e.to_string())?;

    let songs_body = serde_json::json!({
        "context": {
            "client": {
                "clientName": "WEB_REMIX",
                "clientVersion": "1.20250101.01.00",
                "hl": hl_value,
                "gl": gl_value
            }
        },
        "query": trimmed,
        "params": "EgWKAQIIAWoKEAkQBRAKEAMQBA=="
    });

    let general_body = serde_json::json!({
        "context": {
            "client": {
                "clientName": "WEB_REMIX",
                "clientVersion": "1.20250101.01.00",
                "hl": hl_value,
                "gl": gl_value
            }
        },
        "query": trimmed
    });

    let req1 = client
        .post("https://music.youtube.com/youtubei/v1/search?prettyPrint=false")
        .header("User-Agent", "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36")
        .header("Origin", "https://music.youtube.com")
        .header("Referer", "https://music.youtube.com/")
        .json(&songs_body)
        .send();

    let req2 = client
        .post("https://music.youtube.com/youtubei/v1/search?prettyPrint=false")
        .header("User-Agent", "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36")
        .header("Origin", "https://music.youtube.com")
        .header("Referer", "https://music.youtube.com/")
        .json(&general_body)
        .send();

    let (res1, res2) = tokio::join!(req1, req2);
    let mut songs = Vec::new();

    if let Ok(r1) = res1 {
        if let Ok(j1) = r1.json::<serde_json::Value>().await {
            extract_ytm_songs_recursive(&j1, &mut songs);
        }
    }
    if let Ok(r2) = res2 {
        if let Ok(j2) = r2.json::<serde_json::Value>().await {
            extract_ytm_songs_recursive(&j2, &mut songs);
        }
    }

    let q_lower = trimmed.to_lowercase();
    let allows_ugc = q_lower.contains("cover")
        || q_lower.contains("remix")
        || q_lower.contains("lofi")
        || q_lower.contains("lo-fi")
        || q_lower.contains("unplugged");

    let mut seen = std::collections::HashSet::new();
    songs.retain(|s| {
        let vid = s.get("videoId").and_then(|v| v.as_str()).unwrap_or("").to_string();
        let dur = s.get("duration").and_then(|v| v.as_u64()).unwrap_or(0);
        let v_type = s.get("videoType").and_then(|v| v.as_str()).unwrap_or("");
        if vid.is_empty() || seen.contains(&vid) || dur > 900 {
            return false;
        }
        if !allows_ugc && v_type == "MUSIC_VIDEO_TYPE_UGC" {
            return false;
        }
        seen.insert(vid);
        true
    });

    songs.sort_by(|a, b| {
        let a_master = a.get("isStudioMaster").and_then(|v| v.as_bool()).unwrap_or(false);
        let b_master = b.get("isStudioMaster").and_then(|v| v.as_bool()).unwrap_or(false);
        b_master.cmp(&a_master)
    });

    Ok(songs)
}

fn encode_uri(s: &str) -> String {
    let mut encoded = String::new();
    for b in s.bytes() {
        match b {
            b'a'..=b'z' | b'A'..=b'Z' | b'0'..=b'9' | b'-' | b'_' | b'.' | b'~' => {
                encoded.push(b as char);
            }
            b' ' => {
                encoded.push('+');
            }
            _ => {
                encoded.push_str(&format!("%{:02X}", b));
            }
        }
    }
    encoded
}

async fn fetch_saavn_songs_native(client: &reqwest::Client, query: &str) -> Vec<serde_json::Value> {
    let mut out = Vec::new();
    let q_lower = query.to_lowercase();
    let allows_versions = q_lower.contains("cover")
        || q_lower.contains("instrumental")
        || q_lower.contains("karaoke")
        || q_lower.contains("lofi")
        || q_lower.contains("lo-fi")
        || q_lower.contains("slowed")
        || q_lower.contains("remix")
        || q_lower.contains("mashup");

    let url = format!(
        "https://saavn.dev/api/search/songs?query={}&limit=20",
        encode_uri(query)
    );
    if let Ok(res) = client
        .get(&url)
        .header("User-Agent", "Mozilla/5.0 (Windows NT 10.0; Win64; x64)")
        .send()
        .await
    {
        if let Ok(json_val) = res.json::<serde_json::Value>().await {
            if let Some(results) = json_val.pointer("/data/results").and_then(|v| v.as_array()) {
                for item in results {
                    let id = item.get("id").and_then(|v| v.as_str()).unwrap_or("");
                    let title = item
                        .get("name")
                        .and_then(|v| v.as_str())
                        .unwrap_or("")
                        .replace("&quot;", "\"")
                        .replace("&amp;", "&");
                    if id.is_empty() || title.is_empty() {
                        continue;
                    }

                    // Extract primary artists
                    let mut artists: Vec<String> = Vec::new();
                    if let Some(prim) = item.pointer("/artists/primary").and_then(|v| v.as_array()) {
                        for a in prim {
                            if let Some(n) = a.get("name").and_then(|v| v.as_str()) {
                                if !n.is_empty() && !artists.contains(&n.to_string()) {
                                    artists.push(n.to_string());
                                }
                            }
                        }
                    }
                    let artist_str = if artists.is_empty() {
                        "Unknown Artist".to_string()
                    } else {
                        artists.join(", ")
                    };

                    let album = item
                        .pointer("/album/name")
                        .and_then(|v| v.as_str())
                        .unwrap_or(&title)
                        .replace("&quot;", "\"")
                        .replace("&amp;", "&");

                    if !allows_versions {
                        let cand_text = format!("{} {} {}", title, album, artist_str).to_lowercase();
                        let banned = [
                            "cover", "instrumental", "karaoke", "tribute", "lofi", "lo-fi",
                            "slowed", "reverb", "mashup", "8d",
                        ];
                        if banned.iter().any(|b| cand_text.contains(b)) {
                            continue;
                        }
                    }

                    let album_id = item
                        .pointer("/album/id")
                        .and_then(|v| v.as_str())
                        .map(|aid| format!("jio-album-{}", aid));

                    let duration = item.get("duration").and_then(|v| v.as_u64()).unwrap_or(0);

                    let thumb = item
                        .get("image")
                        .and_then(|v| v.as_array())
                        .and_then(|arr| arr.last())
                        .and_then(|img| img.get("url"))
                        .and_then(|v| v.as_str())
                        .unwrap_or("")
                        .to_string();

                    // Extract 320kbps or 160kbps direct stream URL
                    let stream_url = item
                        .get("downloadUrl")
                        .and_then(|v| v.as_array())
                        .and_then(|arr| arr.last())
                        .and_then(|dl| dl.get("url"))
                        .and_then(|v| v.as_str())
                        .unwrap_or("")
                        .to_string();

                    out.push(serde_json::json!({
                        "id": format!("jio-{}", id),
                        "providerTrackId": format!("jio-{}", id),
                        "provider": "jiosaavn",
                        "title": title,
                        "artist": artist_str,
                        "album": album,
                        "albumId": album_id,
                        "albumArt": thumb,
                        "duration": duration,
                        "source": "jiosaavn",
                        "streamUrl": if stream_url.is_empty() { serde_json::Value::Null } else { serde_json::Value::String(stream_url) }
                    }));
                }
            }
        }
    }
    out
}

async fn fetch_itunes_songs_native(client: &reqwest::Client, query: &str) -> Vec<serde_json::Value> {
    let mut out = Vec::new();
    let url = format!(
        "https://itunes.apple.com/search?term={}&media=music&entity=song&country=IN&limit=20",
        encode_uri(query)
    );
    if let Ok(res) = client.get(&url).send().await {
        if let Ok(json_val) = res.json::<serde_json::Value>().await {
            if let Some(results) = json_val.get("results").and_then(|v| v.as_array()) {
                for item in results {
                    let tid = item.get("trackId").and_then(|v| v.as_u64()).unwrap_or(0);
                    let title = item.get("trackName").and_then(|v| v.as_str()).unwrap_or("");
                    if tid == 0 || title.is_empty() {
                        continue;
                    }
                    let artist = item.get("artistName").and_then(|v| v.as_str()).unwrap_or("Unknown Artist");
                    let album = item.get("collectionName").and_then(|v| v.as_str()).unwrap_or(title);
                    let cid = item.get("collectionId").and_then(|v| v.as_u64()).unwrap_or(0);
                    let art = item
                        .get("artworkUrl100")
                        .and_then(|v| v.as_str())
                        .unwrap_or("")
                        .replace("100x100bb", "600x600bb");
                    let dur_ms = item.get("trackTimeMillis").and_then(|v| v.as_u64()).unwrap_or(0);

                    out.push(serde_json::json!({
                        "id": format!("itunes-{}", tid),
                        "providerTrackId": format!("itunes-{}", tid),
                        "provider": "itunes",
                        "title": title,
                        "artist": artist,
                        "album": album,
                        "albumId": if cid > 0 { serde_json::Value::String(format!("itunes-album-{}", cid)) } else { serde_json::Value::Null },
                        "albumArt": art,
                        "duration": dur_ms / 1000,
                        "source": "itunes"
                    }));
                }
            }
        }
    }
    out
}

async fn fetch_deezer_artists_native(client: &reqwest::Client, query: &str) -> Vec<serde_json::Value> {
    let mut out = Vec::new();
    let url = format!(
        "https://api.deezer.com/search/artist?q={}&limit=15",
        encode_uri(query)
    );
    if let Ok(res) = client.get(&url).send().await {
        if let Ok(json_val) = res.json::<serde_json::Value>().await {
            if let Some(items) = json_val.get("data").and_then(|v| v.as_array()) {
                for item in items {
                    let name = item.get("name").and_then(|v| v.as_str()).unwrap_or("").trim();
                    if name.is_empty() {
                        continue;
                    }
                    let fans = item.get("nb_fan").and_then(|v| v.as_u64()).unwrap_or(0);
                    let pic = item
                        .get("picture_xl")
                        .or_else(|| item.get("picture_big"))
                        .or_else(|| item.get("picture_medium"))
                        .and_then(|v| v.as_str())
                        .unwrap_or("");
                    let clean_pic = if pic.contains("/artist//") || pic.ends_with("/image") {
                        ""
                    } else {
                        pic
                    };
                    out.push(serde_json::json!({
                        "id": name,
                        "name": name,
                        "followerCount": fans,
                        "subscribers": if fans > 0 { format!("{} Followers", fans) } else { "Verified Artist".to_string() },
                        "thumbnail": clean_pic
                    }));
                }
            }
        }
    }
    out
}

async fn fetch_itunes_and_deezer_albums_native(client: &reqwest::Client, query: &str) -> Vec<serde_json::Value> {
    let mut out = Vec::new();
    let url = format!(
        "https://itunes.apple.com/search?term={}&media=music&entity=album&country=IN&limit=18",
        encode_uri(query)
    );
    if let Ok(res) = client.get(&url).send().await {
        if let Ok(json_val) = res.json::<serde_json::Value>().await {
            if let Some(results) = json_val.get("results").and_then(|v| v.as_array()) {
                for item in results {
                    let cid = item.get("collectionId").and_then(|v| v.as_u64()).unwrap_or(0);
                    let title = item.get("collectionName").and_then(|v| v.as_str()).unwrap_or("");
                    if cid == 0 || title.is_empty() {
                        continue;
                    }
                    let artist = item.get("artistName").and_then(|v| v.as_str()).unwrap_or("Unknown Artist");
                    let art = item
                        .get("artworkUrl100")
                        .and_then(|v| v.as_str())
                        .unwrap_or("")
                        .replace("100x100bb", "600x600bb");
                    let release = item.get("releaseDate").and_then(|v| v.as_str()).unwrap_or("");
                    let year = if release.len() >= 4 { &release[..4] } else { "" };

                    out.push(serde_json::json!({
                        "id": format!("itunes-album-{}", cid),
                        "title": title,
                        "artist": artist,
                        "year": year,
                        "thumbnail": art
                    }));
                }
            }
        }
    }
    out
}

#[tauri::command]
async fn search_all_catalog_native(query: String, filter: Option<String>) -> Result<serde_json::Value, String> {
    let trimmed = query.trim().to_string();
    if trimmed.is_empty() {
        return Ok(serde_json::json!({
            "songs": [],
            "artists": [],
            "albums": [],
            "playlists": []
        }));
    }

    let mode = filter.unwrap_or_else(|| "all".to_string()).to_lowercase();
    let client = reqwest::Client::builder()
        .timeout(std::time::Duration::from_secs(4))
        .build()
        .map_err(|e| e.to_string())?;

    let is_all = mode == "all";
    let want_songs = is_all || mode == "songs" || mode == "song";
    let want_artists = is_all || mode == "artists" || mode == "artist";
    let want_albums = is_all || mode == "albums" || mode == "album";

    let (saavn_songs, ytm_songs, itunes_songs, deezer_artists, itunes_albums) = tokio::join!(
        async {
            if want_songs {
                fetch_saavn_songs_native(&client, &trimmed).await
            } else {
                vec![]
            }
        },
        async {
            if want_songs {
                search_ytmusic_native(trimmed.clone(), None, None).await.unwrap_or_default()
            } else {
                vec![]
            }
        },
        async {
            if want_songs {
                fetch_itunes_songs_native(&client, &trimmed).await
            } else {
                vec![]
            }
        },
        async {
            if want_artists {
                fetch_deezer_artists_native(&client, &trimmed).await
            } else {
                vec![]
            }
        },
        async {
            if want_albums {
                fetch_itunes_and_deezer_albums_native(&client, &trimmed).await
            } else {
                vec![]
            }
        }
    );

    // Combine songs: Saavn (has instant 320kbps streamUrl!) + YTM Official Songs + iTunes India
    let mut combined_songs = Vec::new();
    combined_songs.extend(saavn_songs);
    combined_songs.extend(ytm_songs);
    combined_songs.extend(itunes_songs);

    Ok(serde_json::json!({
        "songs": if want_songs { combined_songs } else { vec![] },
        "artists": if want_artists { deezer_artists } else { vec![] },
        "albums": if want_albums { itunes_albums } else { vec![] },
        "playlists": []
    }))
}



#[tauri::command]
async fn get_search_suggestions(query: String) -> Result<Vec<String>, String> {
    let trimmed = query.trim();
    if trimmed.is_empty() {
        return Ok(vec![]);
    }

    let client = crate::flac_download::shared_download_client();
    let resp = client
        .get("https://suggestqueries.google.com/complete/search")
        .query(&[("client", "firefox"), ("ds", "yt"), ("q", trimmed)])
        .header("User-Agent", "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36")
        .timeout(std::time::Duration::from_secs(3))
        .send()
        .await
        .map_err(|e| format!("Autocomplete request failed: {}", e))?;

    if !resp.status().is_success() {
        return Ok(vec![]);
    }

    let body: serde_json::Value = resp
        .json()
        .await
        .map_err(|e| format!("Autocomplete JSON parse failed: {}", e))?;

    let suggestions = body
        .get(1)
        .and_then(|v| v.as_array())
        .map(|arr| {
            arr.iter()
                .filter_map(|v| v.as_str().map(|s| s.trim().to_string()))
                .filter(|s| !s.is_empty())
                .take(6)
                .collect::<Vec<_>>()
        })
        .unwrap_or_default();

    Ok(suggestions)
}

#[tauri::command]
async fn search_ytdlp(app: tauri::AppHandle, query: String, limit: Option<usize>) -> Result<Vec<YtDlpSearchResult>, String> {
    let fallback_bin = if cfg!(target_os = "windows") { "yt-dlp.exe" } else { "yt-dlp" };
    let bin_path = find_ytdlp_bin(&app).unwrap_or_else(|| PathBuf::from(fallback_bin));
    let n = limit.unwrap_or(10);
    let search_arg = format!("ytsearch{}:{}", n, query);

    let mut cmd = std::process::Command::new(bin_path);
    cmd.args(&[
        &search_arg,
        "--dump-json",
        "--flat-playlist",
        "--no-warnings",
    ]);

    #[cfg(target_os = "windows")]
    {
        use std::os::windows::process::CommandExt;
        const CREATE_NO_WINDOW: u32 = 0x08000000;
        cmd.creation_flags(CREATE_NO_WINDOW);
    }

    let output = cmd.output().map_err(|e| format!("Failed to spawn yt-dlp: {}", e))?;
    let out_str = String::from_utf8_lossy(&output.stdout);
    let mut results = Vec::new();
    for line in out_str.lines() {
        if line.trim().is_empty() { continue; }
        if let Ok(v) = serde_json::from_str::<serde_json::Value>(line) {
            let id = v.get("id").and_then(|x| x.as_str()).unwrap_or("").to_string();
            let title = v.get("title").and_then(|x| x.as_str()).unwrap_or("").to_string();
            let uploader = v.get("uploader").and_then(|x| x.as_str()).unwrap_or("YouTube Artist").to_string();
            let duration = v.get("duration").and_then(|x| x.as_f64());
            if !id.is_empty() && !title.is_empty() {
                results.push(YtDlpSearchResult { id, title, uploader, duration });
            }
        }
    }
    Ok(results)
}

#[tauri::command]
async fn import_ytdlp_playlist(app: tauri::AppHandle, url: String) -> Result<YtDlpPlaylistResult, String> {
    let fallback_bin = if cfg!(target_os = "windows") { "yt-dlp.exe" } else { "yt-dlp" };
    let bin_path = find_ytdlp_bin(&app).unwrap_or_else(|| PathBuf::from(fallback_bin));

    let mut cmd = std::process::Command::new(bin_path);
    cmd.args(&[
        &url,
        "--dump-json",
        "--flat-playlist",
        "--no-warnings",
    ]);

    #[cfg(target_os = "windows")]
    {
        use std::os::windows::process::CommandExt;
        const CREATE_NO_WINDOW: u32 = 0x08000000;
        cmd.creation_flags(CREATE_NO_WINDOW);
    }

    let output = cmd.output().map_err(|e| format!("Failed to spawn yt-dlp: {}", e))?;
    let out_str = String::from_utf8_lossy(&output.stdout);
    let mut results = Vec::new();
    let mut playlist_title: Option<String> = None;
    for line in out_str.lines() {
        if line.trim().is_empty() { continue; }
        if let Ok(v) = serde_json::from_str::<serde_json::Value>(line) {
            if playlist_title.is_none() {
                if let Some(pt) = v.get("playlist_title").and_then(|x| x.as_str()) {
                    if !pt.is_empty() {
                        playlist_title = Some(pt.to_string());
                    }
                }
            }
            let id = v.get("id").and_then(|x| x.as_str()).unwrap_or("").to_string();
            let title = v.get("title").and_then(|x| x.as_str()).unwrap_or("").to_string();
            let uploader = v.get("uploader").and_then(|x| x.as_str()).unwrap_or("YouTube").to_string();
            let duration = v.get("duration").and_then(|x| x.as_f64());
            if !id.is_empty() && !title.is_empty() && title != "[Private video]" && title != "[Deleted video]" {
                results.push(YtDlpSearchResult { id, title, uploader, duration });
            }
        }
    }
    Ok(YtDlpPlaylistResult {
        playlist_title,
        tracks: results,
    })
}

// ── Multi-Source Lossless & Extra Providers ────────────────────────────────

// ── Free Native Audio Providers ─────────────────────────────────────────────

#[tauri::command]
async fn resolve_soundcloud_stream(
    title: String,
    artist: String,
) -> Result<serde_json::Value, String> {
    let (stream_url, quality_tag) = providers::soundcloud::resolve_soundcloud_stream(&title, &artist).await?;
    let proxy_url = register_audio_stream_target(&stream_url, HashMap::new());
    Ok(serde_json::json!({
        "url": proxy_url,
        "qualityTag": quality_tag,
        "source": "soundcloud"
    }))
}

#[tauri::command]
async fn resolve_bandcamp_stream(
    title: String,
    artist: String,
) -> Result<serde_json::Value, String> {
    let stream_url = providers::bandcamp::resolve_bandcamp_stream(&title, &artist).await?;
    let proxy_url = register_audio_stream_target(&stream_url, HashMap::new());
    Ok(serde_json::json!({
        "url": proxy_url,
        "qualityTag": "Bandcamp · 128k MP3",
        "source": "bandcamp"
    }))
}

#[tauri::command]
async fn resolve_archive_stream(
    title: String,
    artist: String,
) -> Result<serde_json::Value, String> {
    let (stream_url, quality_tag) = providers::archive::resolve_archive_stream(&title, &artist).await?;
    let proxy_url = register_audio_stream_target(&stream_url, HashMap::new());
    Ok(serde_json::json!({
        "url": proxy_url,
        "qualityTag": quality_tag,
        "source": "archive"
    }))
}

#[tauri::command]
async fn search_radio_stations(
    query: Option<String>,
    tag: Option<String>,
    country: Option<String>,
    limit: Option<u32>,
) -> Result<Vec<providers::radio::RadioStation>, String> {
    providers::radio::search_radio_stations(query, tag, country, limit).await
}

#[tauri::command]
async fn register_radio_click(station_id: String) -> Result<(), String> {
    providers::radio::register_radio_click(&station_id).await
}

#[tauri::command]
async fn resolve_innertube_stream(
    video_id: String,
    quality_policy: Option<String>,
) -> Result<serde_json::Value, String> {
    let clean = video_id.trim().to_string();
    let policy = quality_policy
        .as_deref()
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .unwrap_or("default");
    let inflight_key = format!("innertube::{}::{}", clean, policy);

    let mut in_flight_rx = None;
    let mut is_leader = false;
    let mut leader_tx = None;
    {
        let mut inflight = IN_FLIGHT_RESOLUTIONS.lock().await;
        if let Some(sender) = inflight.get(&inflight_key) {
            in_flight_rx = Some(sender.subscribe());
        } else {
            let (tx, _) = tokio::sync::broadcast::channel(8);
            inflight.insert(inflight_key.clone(), tx.clone());
            leader_tx = Some(tx);
            is_leader = true;
        }
    }

    if let Some(mut rx) = in_flight_rx {
        if let Ok(res) = rx.recv().await {
            return res;
        }
    }

    let t0 = std::time::Instant::now();
    let result = match providers::youtube::resolve_innertube_direct(&clean, None).await {
        Ok(inner) => {
            let stream_url = register_audio_stream_target(&inner.url, inner.headers);
            Ok(serde_json::json!({
                "url": stream_url,
                "source": "innertube-fast",
                "codec": inner.codec_label,
                "mimeType": inner.mime_type,
                "client": inner.client_used,
                "itag": inner.itag,
                "timeMs": t0.elapsed().as_millis()
            }))
        }
        Err(e) => Err(e),
    };

    if is_leader {
        let mut inflight = IN_FLIGHT_RESOLUTIONS.lock().await;
        inflight.remove(&inflight_key);
        if let Some(tx) = leader_tx {
            let _ = tx.send(result.clone());
        }
    }

    result
}

#[tauri::command]
async fn reset_network_transport() -> Result<(), String> {
    if let Ok(mut cache) = RESOLVE_STREAM_CACHE.write() {
        cache.clear();
    }
    providers::ipv4_affinity::clear_all_affinity().await;
    Ok(())
}

#[tauri::command]
async fn check_network_reachability() -> bool {
    let probe = tokio::time::timeout(std::time::Duration::from_millis(1800), async {
        for addr in ["1.1.1.1:443", "8.8.8.8:443"] {
            if tokio::net::TcpStream::connect(addr).await.is_ok() {
                return true;
            }
        }
        false
    })
    .await;
    matches!(probe, Ok(true))
}

#[tauri::command]
async fn set_po_token_cache(
    gvs_po_token: Option<String>,
    content_po_token: Option<String>,
    video_id: Option<String>,
    visitor_data: Option<String>,
) -> Result<(), String> {
    providers::po_token::set_cached_po_tokens(
        gvs_po_token,
        content_po_token,
        video_id,
        visitor_data,
    )
    .await;
    Ok(())
}

#[tauri::command]
async fn get_po_token_status(
    video_id: Option<String>,
) -> Result<providers::po_token::PoTokenBundle, String> {
    Ok(providers::po_token::get_active_po_tokens(video_id.as_deref()).await)
}

#[tauri::command]
async fn fetch_po_jnn_challenge(
    request_key: Option<String>,
) -> Result<providers::po_token::JnnChallengePayload, String> {
    providers::po_token::fetch_jnn_create_challenge(request_key.as_deref()).await
}

#[tauri::command]
async fn submit_po_integrity_token(
    request_key: String,
    botguard_response: String,
    identifier: Option<String>,
    is_content_token: Option<bool>,
    visitor_data: Option<String>,
) -> Result<String, String> {
    providers::po_token::generate_integrity_token(
        &request_key,
        &botguard_response,
        identifier.as_deref(),
        is_content_token.unwrap_or(false),
        visitor_data.as_deref(),
    )
    .await
}

#[tauri::command]
async fn get_providers_config_status(
    state: tauri::State<'_, DbState>,
) -> Result<serde_json::Value, String> {
    let remote_url = {
        let conn_res = state.conn.lock();
        if let Ok(conn) = conn_res {
            conn.query_row(
                "SELECT value FROM settings WHERE key = 'providers_config_url'",
                [],
                |r| r.get::<_, String>(0),
            ).ok()
        } else {
            None
        }
    };
    let status = providers::config::get_status(remote_url).await;
    serde_json::to_value(&status).map_err(|e| e.to_string())
}

#[tauri::command]
async fn sync_providers_config(
    state: tauri::State<'_, DbState>,
    remote_url: Option<String>,
) -> Result<serde_json::Value, String> {
    let target_url = {
        if let Some(ref u) = remote_url {
            let trimmed = u.trim();
            if !trimmed.is_empty() {
                trimmed.to_string()
            } else {
                providers::config::DEFAULT_PROVIDERS_CONFIG_URL.to_string()
            }
        } else {
            let conn_res = state.conn.lock().map_err(|e| e.to_string())?;
            conn_res.query_row(
                "SELECT value FROM settings WHERE key = 'providers_config_url'",
                [],
                |r| r.get::<_, String>(0),
            ).unwrap_or_else(|_| providers::config::DEFAULT_PROVIDERS_CONFIG_URL.to_string())
        }
    };

    let (new_cfg, raw_text, now_str) = providers::config::fetch_remote_config(&target_url).await?;
    providers::config::apply_config(new_cfg.clone(), Some(now_str.clone())).await;

    {
        if let Ok(conn) = state.conn.lock() {
            let _ = conn.execute(
                "INSERT INTO settings (key, value) VALUES ('providers_config_json', ?1) ON CONFLICT(key) DO UPDATE SET value = ?1",
                rusqlite::params![raw_text],
            );
            let _ = conn.execute(
                "INSERT INTO settings (key, value) VALUES ('providers_config_synced_at', ?1) ON CONFLICT(key) DO UPDATE SET value = ?1",
                rusqlite::params![now_str],
            );
            let _ = conn.execute(
                "INSERT INTO settings (key, value) VALUES ('providers_config_url', ?1) ON CONFLICT(key) DO UPDATE SET value = ?1",
                rusqlite::params![target_url],
            );
        }
    }

    let status = providers::config::ProvidersConfigStatus {
        version: new_cfg.version,
        updated_at: new_cfg.updated_at,
        synced_at: Some(now_str),
        remote_url: Some(target_url),
        active_youtube_clients: new_cfg.youtube.clients.iter().map(|c| c.name.clone()).collect(),
    };

    serde_json::to_value(&status).map_err(|e| e.to_string())
}

// ── App Lifecycle & Entrypoint ───────────────────────────────────────────────

#[cfg_attr(mobile, tauri::mobile_entry_point)]
pub fn run() {
    println!("[TAURI-LOG] Starting Tauri application with Phase 3 Audio Engine & Phase 5 SQLite Database...");
    tauri::Builder::default()
        .plugin(tauri_plugin_single_instance::init(|app, _args, _cwd| {
            if let Some(window) = app.get_webview_window("main") {
                let _ = window.unminimize();
                let _ = window.show();
                let _ = window.set_focus();
            }
        }))
        .plugin(tauri_plugin_opener::init())
        .plugin(tauri_plugin_http::init())
        .plugin(tauri_plugin_updater::Builder::new().build())
        .plugin(tauri_plugin_process::init())
        .plugin(
            tauri_plugin_global_shortcut::Builder::new()
                .with_handler(|app, shortcut, event| {
                    if event.state() == tauri_plugin_global_shortcut::ShortcutState::Pressed {
                        if let Ok(target) = "ctrl+shift+l".parse::<tauri_plugin_global_shortcut::Shortcut>() {
                            if shortcut == &target {
                                auro_overlay::toggle_auro_overlay(app);
                            }
                        }
                    }
                })
                .build(),
        )
        .manage(Mutex::new(EngineState::default()))
        .register_asynchronous_uri_scheme_protocol("melostream", |_ctx, request, responder| {
            // Handle OPTIONS preflight requests immediately with 204 No Content
            if request.method() == http::Method::OPTIONS {
                let resp = http::Response::builder()
                    .status(http::StatusCode::NO_CONTENT)
                    .header("Access-Control-Allow-Origin", "*")
                    .header("Access-Control-Allow-Methods", "GET, HEAD, OPTIONS")
                    .header("Access-Control-Allow-Headers", "Range, Content-Type, Accept")
                    .header("Access-Control-Max-Age", "86400")
                    .body(vec![])
                    .unwrap();
                responder.respond(resp);
                return;
            }

            // Parse ?id= from the request URI
            let uri = request.uri().to_string();
            let id = uri
                .split("?id=")
                .nth(1)
                .map(|s| s.split('&').next().unwrap_or(s).to_string())
                .unwrap_or_default();

            if id.is_empty() {
                eprintln!("[MELOSTREAM] Request missing ?id= parameter: {}", uri);
                let resp = http::Response::builder()
                    .status(400)
                    .header("Access-Control-Allow-Origin", "*")
                    .header("Access-Control-Allow-Methods", "GET, HEAD, OPTIONS")
                    .header("Access-Control-Allow-Headers", "Range, Content-Type, Accept")
                    .header("Access-Control-Expose-Headers", "Content-Range, Content-Length, Accept-Ranges")
                    .body(b"Missing id parameter".to_vec())
                    .unwrap();
                responder.respond(resp);
                return;
            }

            // Extract Range header from the incoming request if present
            let range_val = request
                .headers()
                .get("range")
                .and_then(|v| v.to_str().ok())
                .map(|s| s.to_string());

            eprintln!("[MELOSTREAM] Request for id='{}' range={:?}", id, range_val);

            tauri::async_runtime::spawn(async move {
                match melostream_handler(&id, range_val).await {
                    Ok(resp) => responder.respond(resp),
                    Err(e) => {
                        eprintln!("[MELOSTREAM] Handler error: {}", e);
                        let resp = http::Response::builder()
                            .status(500)
                            .header("Access-Control-Allow-Origin", "*")
                            .header("Access-Control-Allow-Methods", "GET, HEAD, OPTIONS")
                            .header("Access-Control-Allow-Headers", "Range, Content-Type, Accept")
                            .header("Access-Control-Expose-Headers", "Content-Range, Content-Length, Accept-Ranges")
                            .body(e.into_bytes())
                            .unwrap();
                        responder.respond(resp);
                    }
                }
            });
        })
        .setup(|app| {
            println!("[TAURI-LOG] Setup hook executing...");

            // Solstice 0 MB guarantee: sweep any orphaned ephemeral scratchpad files on startup.
            solstice::sweep_scratchpad_for_app(app.handle());

            // Start Native Loopback Zero-Stutter Streaming Proxy on 127.0.0.1
            tauri::async_runtime::spawn(async {
                if let Err(e) = stream_proxy::start_streaming_proxy().await {
                    eprintln!("[STREAM_PROXY] Error starting local proxy: {}", e);
                }
            });

            // Start Localhost-Only Screensaver Now-Playing Bridge on 127.0.0.1:47890
            tauri::async_runtime::spawn(async {
                screensaver_bridge::start_screensaver_bridge().await;
            });

            // One-time cache migration: purge corrupted/truncated audio files from previous versions
            if let Ok(app_data) = app.path().app_data_dir() {
                let cache_dir = app_data.join("audio_cache");
                let clean_marker = cache_dir.join(".cache_v3_clean");
                if cache_dir.exists() && !clean_marker.exists() {
                    println!("[CACHE_MIGRATION] Purging old audio_cache files for v3 clean...");
                    if let Ok(entries) = std::fs::read_dir(&cache_dir) {
                        for entry in entries.flatten() {
                            let p = entry.path();
                            if p.is_file() && p != clean_marker {
                                let _ = std::fs::remove_file(&p);
                            }
                        }
                    }
                    let _ = std::fs::File::create(&clean_marker);
                    println!("[CACHE_MIGRATION] audio_cache purged and marked clean.");
                } else if !clean_marker.exists() {
                    let _ = std::fs::create_dir_all(&cache_dir);
                    let _ = std::fs::File::create(&clean_marker);
                }
            }

            // Initialize Phase 5 Serverless Local SQLite Database on user's SSD
            let app_data = app.path().app_data_dir().unwrap_or_else(|_| PathBuf::from("."));
            let _ = fs::create_dir_all(&app_data);
            let db_path = app_data.join("database.sqlite");
            println!("[SQLITE] Initializing serverless database at: {:?}", db_path);
            let db_state = DbState::open(&db_path).map_err(|e| Box::new(e) as Box<dyn std::error::Error>)?;
            if let Ok(conn) = db_state.conn.lock() {
                tauri::async_runtime::block_on(providers::config::init_from_db_or_embedded(&conn));
            }
            app.manage(db_state);
            println!("[SQLITE] Serverless local database.sqlite ready!");
            // Serverless mode: Local SQLite handles all database persistence directly.
            // Avoid auto-spawning NestJS node.exe backend to save CPU/memory and prevent crashes.

            if let Some(window) = app.get_webview_window("main") {
                println!("[TAURI-LOG] 'main' window found, configuring background tray close...");
                let window_clone = window.clone();
                let app_handle = app.handle().clone();
                window.on_window_event(move |event| {
                    if let tauri::WindowEvent::CloseRequested { api, .. } = event {
                        let db_state = app_handle.state::<DbState>();
                        let close_to_tray = if let Ok(conn) = db_state.conn.lock() {
                            conn.query_row(
                                "SELECT value FROM settings WHERE key = 'close_to_tray'",
                                [],
                                |r| r.get::<_, String>(0),
                            ).unwrap_or_else(|_| "false".to_string())
                        } else {
                            "false".to_string()
                        };

                        if close_to_tray == "true" {
                            let _ = app_handle.emit("melo-cloud-flush", ());
                            api.prevent_close();
                            let _ = window_clone.hide();
                        } else {
                            let _ = app_handle.emit("melo-cloud-flush", ());
                            auro_overlay::destroy_auro_overlay(&app_handle);
                        }
                    } else if let tauri::WindowEvent::Destroyed = event {
                        auro_overlay::destroy_auro_overlay(&app_handle);
                    }
                });

                let _ = window.show();
                let _ = window.set_focus();
            } else {
                println!("[TAURI-LOG] WARNING: 'main' window was NOT found in app config!");
            }

            // ── System Tray Menu & Tray Icon ─────────────────────────────
            let now_playing_i = MenuItem::with_id(app, "now_playing", "Now Playing: Nothing playing", false, None::<&str>)?;
            let sep1 = PredefinedMenuItem::separator(app)?;
            let play_pause_i = MenuItem::with_id(app, "play_pause", "Play / Pause", true, None::<&str>)?;
            let next_i = MenuItem::with_id(app, "next", "Next Track", true, None::<&str>)?;
            let prev_i = MenuItem::with_id(app, "prev", "Previous Track", true, None::<&str>)?;
            let sep2 = PredefinedMenuItem::separator(app)?;
            let auro_toggle_i = MenuItem::with_id(app, "toggle_auro", "Toggle AURØ", true, None::<&str>)?;
            let show_i = MenuItem::with_id(app, "show", "Show MELØ", true, None::<&str>)?;
            let quit_i = MenuItem::with_id(app, "quit", "Quit", true, None::<&str>)?;

            let tray_menu = Menu::with_items(
                app,
                &[
                    &now_playing_i,
                    &sep1,
                    &play_pause_i,
                    &next_i,
                    &prev_i,
                    &sep2,
                    &auro_toggle_i,
                    &show_i,
                    &quit_i,
                ],
            )?;

            if let Some(icon) = app.default_window_icon() {
                let _tray = TrayIconBuilder::with_id("melo-tray")
                    .icon(icon.clone())
                    .menu(&tray_menu)
                    .show_menu_on_left_click(false)
                    .tooltip("MELØ Music")
                    .on_menu_event(|app, event| {
                        match event.id.as_ref() {
                            "show" => {
                                if let Some(window) = app.get_webview_window("main") {
                                    let _ = window.show();
                                    let _ = window.unminimize();
                                    let _ = window.set_focus();
                                }
                            }
                            "toggle_auro" => {
                                auro_overlay::toggle_auro_overlay(app);
                            }
                            "quit" => {
                                let _ = app.emit("melo-cloud-flush", ());
                                let app_quit = app.clone();
                                tauri::async_runtime::spawn(async move {
                                    tokio::time::sleep(std::time::Duration::from_millis(120)).await;
                                    auro_overlay::destroy_auro_overlay(&app_quit);
                                    app_quit.exit(0);
                                });
                            }
                            "play_pause" => {
                                let _ = app.emit("tray-play-pause", ());
                            }
                            "next" => {
                                let _ = app.emit("tray-next", ());
                            }
                            "prev" => {
                                let _ = app.emit("tray-prev", ());
                            }
                            _ => {}
                        }
                    })
                    .on_tray_icon_event(|tray, event| {
                        if let TrayIconEvent::Click {
                            button: tauri::tray::MouseButton::Left,
                            button_state: tauri::tray::MouseButtonState::Up,
                            ..
                        } = event
                        {
                            let app = tray.app_handle();
                            if let Some(window) = app.get_webview_window("main") {
                                if window.is_visible().unwrap_or(false) {
                                    let _ = window.hide();
                                } else {
                                    let _ = window.show();
                                    let _ = window.unminimize();
                                    let _ = window.set_focus();
                                }
                            }
                        }
                    })
                    .build(app)?;
            }

            // Background yt-dlp auto-updater on startup (ensures writable %APPDATA% copy is fresh)
            let ytdlp_updater_app = app.handle().clone();
            tauri::async_runtime::spawn(async move {
                let _ = ensure_fresh_ytdlp(&ytdlp_updater_app).await;
            });

            // Silent remote providers.json auto-update check (5s timeout)
            let cfg_updater_app = app.handle().clone();
            tauri::async_runtime::spawn(async move {
                let db = cfg_updater_app.state::<DbState>();
                let target_url = {
                    let maybe_url = if let Ok(conn) = db.conn.lock() {
                        conn.query_row(
                            "SELECT value FROM settings WHERE key = 'providers_config_url'",
                            [],
                            |r| r.get::<_, String>(0),
                        ).ok()
                    } else {
                        None
                    };
                    maybe_url.unwrap_or_else(|| providers::config::DEFAULT_PROVIDERS_CONFIG_URL.to_string())
                };

                let trimmed = target_url.trim().to_string();
                if !trimmed.is_empty() {
                    let _ = tokio::time::timeout(
                        std::time::Duration::from_secs(5),
                        async {
                            if let Ok((new_cfg, raw_text, now_str)) = providers::config::fetch_remote_config(&trimmed).await {
                                providers::config::apply_config(new_cfg, Some(now_str.clone())).await;
                                if let Ok(conn) = db.conn.lock() {
                                    let _ = conn.execute(
                                        "INSERT INTO settings (key, value) VALUES ('providers_config_json', ?1) ON CONFLICT(key) DO UPDATE SET value = ?1",
                                        rusqlite::params![raw_text],
                                    );
                                    let _ = conn.execute(
                                        "INSERT INTO settings (key, value) VALUES ('providers_config_synced_at', ?1) ON CONFLICT(key) DO UPDATE SET value = ?1",
                                        rusqlite::params![now_str],
                                    );
                                }
                            }
                        }
                    ).await;
                }
            });

            // Register AURØ global shortcut (Ctrl+Shift+L)
            auro_overlay::register_auro_global_shortcut(app.handle());

            Ok(())
        })
        .invoke_handler(tauri::generate_handler![
            auro_overlay::set_auro_overlay_visible,
            auro_overlay::emit_auro_frame,
            auro_overlay::get_auro_state,
            minimize_window,
            maximize_window,
            close_window,
            is_window_maximized,
            engine_play_stream,
            engine_preload_next,
            engine_trigger_crossfade,
            engine_set_crossfade_duration,
            engine_set_equalizer,
            engine_set_equalizer_enabled,
            engine_set_loudness_normalization,
            engine_pause,
            engine_resume,
            engine_seek,
            engine_set_volume,
            engine_get_state,
            save_offline_melo,
            read_offline_melo,
            list_offline_melo,
            update_system_media,
            db_get_setting,
            db_set_setting,
            db_save_playlist,
            update_playlist_name,
            db_get_playlists,
            db_delete_playlist,
            db_add_track_to_playlist,
            db_remove_track_from_playlist,
            db_set_playlist_tracks,
            db_get_playlist_tracks,
            db_toggle_favorite,
            db_get_favorites,
            db_add_history,
            db_get_history,
            db_get_most_played_month,
            db_get_forgotten_favorites,
            pick_music_folder,
            scan_local_music_folder,
            read_local_file_bytes,
            db_export_sqlite,
            db_import_sqlite,
            db_export_sync_data,
            db_merge_sync_data,
            start_oauth_listener,
            update_tray_menu,
            resolve_ytdlp_stream,
            evict_resolve_cache,
            append_debug_log,
            get_cached_audio_path,
            cache_audio_stream,
            delete_cached_audio,
            search_ytmusic_native,
            search_all_catalog_native,
            get_search_suggestions,
            search_ytdlp,
            import_ytdlp_playlist,
            proxy_audio_url,
            fetch_jiosaavn_api,
            exit_app,
            resolve_soundcloud_stream,
            resolve_bandcamp_stream,
            resolve_archive_stream,
            search_radio_stations,
            register_radio_click,
            resolve_innertube_stream,
            get_providers_config_status,
            sync_providers_config,
            flac_download::download_flac_track,
            flac_download::list_downloaded_flacs,
            flac_download::update_flac_metadata,
            flac_download::lookup_flac_fallback_meta,
            flac_download::delete_downloaded_flac,
            flac_download::open_flac_folder,
            rec_candidates::fetch_clean_rec_candidates,
            rec_candidates::fetch_similar_tracks,
            screensaver_bridge::update_screensaver_state,
            audio_output::get_audio_output_device,
            audio_output::inspect_url_audio_telemetry,
            lyrics::read_local_lyrics,
            lyrics::fetch_lyrics_text,
            lyrics::lyrics_cache_get,
            lyrics::lyrics_cache_set,
            reset_network_transport,
            check_network_reachability,
            set_po_token_cache,
            get_po_token_status,
            fetch_po_jnn_challenge,
            submit_po_integrity_token,
            engine_set_playback_rate,
            engine_reset_playback_rate,
            engine_set_master_attenuation,
            engine_solstice_handoff,
            solstice::solstice_plan_transition,
            solstice::solstice_cancel_generation,
            solstice::solstice_sweep_scratchpad,
            solstice::solstice_get_cached_profile,
            solstice::solstice_set_playback_active,
            solstice::solstice_unload_sessions,
            solstice::solstice_touch_activity,
            system_health::get_system_power_and_network_state,
        ])
        .build(tauri::generate_context!())
        .expect("error while building tauri application")
        .run(|app_handle, event| {
            match event {
                tauri::RunEvent::ExitRequested { .. } => {
                    let _ = app_handle.emit("melo-cloud-flush", ());
                    solstice::set_playback_active_flag(false);
                    solstice::sweep_scratchpad_for_app(app_handle);
                }
                tauri::RunEvent::Exit => {
                    solstice::sweep_scratchpad_for_app(app_handle);
                }
                _ => {}
            }
        });
}

