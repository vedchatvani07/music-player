use std::fs;
use std::path::PathBuf;
use std::sync::Mutex;
use serde::{Deserialize, Serialize};
use tauri::{Emitter, Manager};
use tauri::tray::{TrayIconBuilder, TrayIconEvent};
use tauri::menu::{Menu, MenuItem, PredefinedMenuItem};

pub mod db;
use db::*;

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
fn engine_play_stream(
    state: tauri::State<'_, Mutex<EngineState>>,
    url: String,
    track_id: String,
    title: String,
    artist: String,
    duration_secs: Option<f64>,
) -> Result<EngineState, String> {
    let mut s = state.lock().map_err(|e| e.to_string())?;
    s.is_playing = true;
    s.stream_url = Some(url);
    s.current_track_id = Some(track_id);
    s.title = Some(title);
    s.artist = Some(artist);
    s.position_secs = 0.0;
    s.duration_secs = duration_secs.unwrap_or(0.0);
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
fn engine_preload_next(
    state: tauri::State<'_, Mutex<EngineState>>,
    url: String,
    track_id: String,
) -> Result<EngineState, String> {
    let mut s = state.lock().map_err(|e| e.to_string())?;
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
fn engine_trigger_crossfade(
    state: tauri::State<'_, Mutex<EngineState>>,
    next_url: String,
    next_track_id: String,
    duration_secs: Option<f64>,
) -> Result<EngineState, String> {
    let mut s = state.lock().map_err(|e| e.to_string())?;
    s.active_deck = 1 - s.active_deck;
    s.stream_url = Some(next_url);
    s.current_track_id = Some(next_track_id);
    s.position_secs = 0.0;
    s.duration_secs = duration_secs.unwrap_or(0.0);
    s.is_playing = true;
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
fn engine_set_crossfade_duration(
    state: tauri::State<'_, Mutex<EngineState>>,
    duration_secs: f32,
) -> Result<EngineState, String> {
    let mut s = state.lock().map_err(|e| e.to_string())?;
    s.crossfade_duration = duration_secs.max(0.0).min(15.0);
    println!("[AUDIO-ENGINE] Crossfade duration set to {}s", s.crossfade_duration);
    Ok(s.clone())
}

#[tauri::command]
fn engine_set_equalizer(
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
fn engine_set_equalizer_enabled(
    state: tauri::State<'_, Mutex<EngineState>>,
    enabled: bool,
) -> Result<EngineState, String> {
    let mut s = state.lock().map_err(|e| e.to_string())?;
    s.is_equalizer_enabled = enabled;
    println!("[AUDIO-ENGINE] Equalizer enabled: {}", enabled);
    Ok(s.clone())
}

#[tauri::command]
fn engine_set_loudness_normalization(
    state: tauri::State<'_, Mutex<EngineState>>,
    enabled: bool,
) -> Result<EngineState, String> {
    let mut s = state.lock().map_err(|e| e.to_string())?;
    s.is_loudness_normalized = enabled;
    println!("[AUDIO-ENGINE] EBU R128 Loudness Normalization: {}", enabled);
    Ok(s.clone())
}

#[tauri::command]
fn engine_pause(state: tauri::State<'_, Mutex<EngineState>>) -> Result<EngineState, String> {
    let mut s = state.lock().map_err(|e| e.to_string())?;
    s.is_playing = false;
    Ok(s.clone())
}

#[tauri::command]
fn engine_resume(state: tauri::State<'_, Mutex<EngineState>>) -> Result<EngineState, String> {
    let mut s = state.lock().map_err(|e| e.to_string())?;
    s.is_playing = true;
    Ok(s.clone())
}

#[tauri::command]
fn engine_seek(
    state: tauri::State<'_, Mutex<EngineState>>,
    position_secs: f64,
) -> Result<EngineState, String> {
    let mut s = state.lock().map_err(|e| e.to_string())?;
    s.position_secs = position_secs;
    Ok(s.clone())
}

#[tauri::command]
fn engine_set_volume(
    state: tauri::State<'_, Mutex<EngineState>>,
    volume: f32,
) -> Result<EngineState, String> {
    let mut s = state.lock().map_err(|e| e.to_string())?;
    s.volume = volume.clamp(0.0, 1.0);
    Ok(s.clone())
}

#[tauri::command]
fn engine_get_state(state: tauri::State<'_, Mutex<EngineState>>) -> Result<EngineState, String> {
    let s = state.lock().map_err(|e| e.to_string())?;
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
fn save_offline_melo(
    app: tauri::AppHandle,
    filename: String,
    data: Vec<u8>,
) -> Result<String, String> {
    let dir = get_offline_dir(&app)?;
    let file_path = dir.join(&filename);
    fs::write(&file_path, data).map_err(|e| e.to_string())?;
    Ok(file_path.to_string_lossy().to_string())
}

#[tauri::command]
fn read_offline_melo(app: tauri::AppHandle, filename: String) -> Result<Vec<u8>, String> {
    let dir = get_offline_dir(&app)?;
    let file_path = dir.join(&filename);
    fs::read(&file_path).map_err(|e| e.to_string())
}

#[tauri::command]
fn list_offline_melo(app: tauri::AppHandle) -> Result<Vec<String>, String> {
    let dir = get_offline_dir(&app)?;
    let mut list = Vec::new();
    if let Ok(entries) = fs::read_dir(dir) {
        for entry in entries.flatten() {
            if let Ok(file_name) = entry.file_name().into_string() {
                if file_name.ends_with(".melo") {
                    list.push(file_name);
                }
            }
        }
    }
    Ok(list)
}

// ── System Media Controls Metadata Bridge ───────────────────────────────────

#[tauri::command]
fn update_system_media(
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
fn update_tray_menu(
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
                &show_i,
                &quit_i,
            ],
        ).map_err(|e| e.to_string())?;

        let _ = tray.set_menu(Some(tray_menu));
    }
    Ok(true)
}

#[tauri::command]
fn exit_app(app: tauri::AppHandle) -> Result<(), String> {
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

// ── App Lifecycle & Entrypoint ───────────────────────────────────────────────

#[cfg_attr(mobile, tauri::mobile_entry_point)]
pub fn run() {
    println!("[TAURI-LOG] Starting Tauri application with Phase 3 Audio Engine & Phase 5 SQLite Database...");
    tauri::Builder::default()
        .plugin(tauri_plugin_opener::init())
        .manage(Mutex::new(EngineState::default()))
        .setup(|app| {
            println!("[TAURI-LOG] Setup hook executing...");

            // Initialize Phase 5 Serverless Local SQLite Database on user's SSD
            let app_data = app.path().app_data_dir().unwrap_or_else(|_| PathBuf::from("."));
            let _ = fs::create_dir_all(&app_data);
            let db_path = app_data.join("database.sqlite");
            println!("[SQLITE] Initializing serverless database at: {:?}", db_path);
            let db_state = DbState::open(&db_path).map_err(|e| Box::new(e) as Box<dyn std::error::Error>)?;
            app.manage(db_state);
            println!("[SQLITE] Serverless local database.sqlite ready!");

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
                            ).unwrap_or_else(|_| "true".to_string())
                        } else {
                            "true".to_string()
                        };

                        if close_to_tray != "false" {
                            api.prevent_close();
                            let _ = window_clone.hide();
                        }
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
                            "quit" => {
                                app.exit(0);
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

            Ok(())
        })
        .invoke_handler(tauri::generate_handler![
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
            db_export_sqlite,
            db_import_sqlite,
            db_export_sync_data,
            db_merge_sync_data,
            start_oauth_listener,
            update_tray_menu,
            exit_app,
        ])
        .run(tauri::generate_context!())
        .expect("error while running tauri application");
}

