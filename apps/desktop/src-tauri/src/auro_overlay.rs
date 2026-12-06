use serde::{Deserialize, Serialize};
use std::sync::Mutex;
use tauri::{AppHandle, Emitter, Manager, PhysicalPosition, PhysicalSize, WebviewUrl, WebviewWindowBuilder};
use tauri_plugin_global_shortcut::{GlobalShortcutExt, Shortcut};

fn default_reactivity() -> f32 {
    0.70
}

fn default_tempo_factor() -> f32 {
    1.0
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct AuroFramePayload {
    pub bass: f32,
    pub mid: f32,
    #[serde(default)]
    pub vocal_flux: f32,
    #[serde(default)]
    pub high: f32,
    pub energy: f32,
    pub beat: f32,
    #[serde(default)]
    pub high_beat: f32,
    #[serde(default = "default_tempo_factor")]
    pub tempo_factor: f32,
    pub is_playing: bool,
    pub color1: String,
    pub color2: String,
    pub style: String,
    pub thickness: f32,
    pub brightness: f32,
    #[serde(default = "default_reactivity")]
    pub reactivity: f32,
}

static LAST_FRAME: Mutex<Option<AuroFramePayload>> = Mutex::new(None);

/// Returns the last emitted state so newly mounted overlay window gets immediate state
#[tauri::command]
pub async fn get_auro_state() -> Result<Option<AuroFramePayload>, String> {
    let frame = LAST_FRAME.lock().ok().and_then(|guard| guard.clone());
    Ok(frame)
}

/// Create or show/hide the dedicated lightweight click-through desktop overlay window
#[tauri::command]
pub async fn set_auro_overlay_visible(app: AppHandle, visible: bool) -> Result<bool, String> {
    crate::log_to_melo_debug(&format!("[AURO_OVERLAY] set_auro_overlay_visible called: visible={}", visible));

    if visible {
        let monitor = app
            .primary_monitor()
            .map_err(|e| {
                let err = format!("Failed to get primary monitor: {}", e);
                crate::log_to_melo_debug(&format!("[AURO_OVERLAY] {}", err));
                err
            })?
            .or_else(|| {
                app.get_webview_window("main")
                    .and_then(|w| w.current_monitor().ok().flatten())
            });

        let (pos_x, pos_y, phys_w, phys_h) = if let Some(ref m) = monitor {
            let pos = m.position();
            let size = m.size();
            let h = if size.height > 1 { size.height - 1 } else { size.height };
            crate::log_to_melo_debug(&format!(
                "[AURO_OVERLAY] Monitor detected: pos=({}, {}), size=({}x{}), scale={}",
                pos.x, pos.y, size.width, size.height, m.scale_factor()
            ));
            (pos.x, pos.y, size.width, h)
        } else {
            crate::log_to_melo_debug("[AURO_OVERLAY] No monitor detected; using fallback 1920x1079");
            (0, 0, 1920, 1079)
        };

        if let Some(win) = app.get_webview_window("auro-overlay") {
            crate::log_to_melo_debug("[AURO_OVERLAY] Reusing existing auro-overlay window");
            let _ = win.set_position(PhysicalPosition::new(pos_x, pos_y));
            let _ = win.set_size(PhysicalSize::new(phys_w, phys_h));
            let _ = win.set_background_color(Some(tauri::window::Color(0, 0, 0, 0)));
            let _ = win.set_always_on_top(true);
            let _ = win.set_ignore_cursor_events(true);
            let show_res = win.show();
            if let Err(e) = show_res {
                crate::log_to_melo_debug(&format!("[AURO_OVERLAY] win.show() error: {}", e));
            } else {
                crate::log_to_melo_debug("[AURO_OVERLAY] Existing window shown successfully");
            }
            let _ = win.set_ignore_cursor_events(true);
            return Ok(true);
        }

        // Window does not exist yet: create lazily on monitor
        crate::log_to_melo_debug(&format!(
            "[AURO_OVERLAY] Building new auro-overlay window with size ({}x{}) at ({}, {})",
            phys_w, phys_h, pos_x, pos_y
        ));

        let builder = WebviewWindowBuilder::new(
            &app,
            "auro-overlay",
            WebviewUrl::App("index.html?overlay=auro".into()),
        )
        .title("AURØ")
        .transparent(true)
        .background_color(tauri::window::Color(0, 0, 0, 0))
        .decorations(false)
        .shadow(false) // CRITICAL: prevents Windows 1px dark frame border
        .always_on_top(true)
        .skip_taskbar(true)
        .focusable(false)
        .resizable(false)
        .visible(false);

        let win = match builder.build() {
            Ok(w) => {
                crate::log_to_melo_debug("[AURO_OVERLAY] Window built successfully");
                w
            }
            Err(e) => {
                let err_msg = format!("Failed to build auro-overlay window: {}", e);
                crate::log_to_melo_debug(&format!("[AURO_OVERLAY] {}", err_msg));
                return Err(err_msg);
            }
        };

        // Explicitly set exact physical bounds to prevent DPI distortion
        let _ = win.set_position(PhysicalPosition::new(pos_x, pos_y));
        let _ = win.set_size(PhysicalSize::new(phys_w, phys_h));
        let _ = win.set_background_color(Some(tauri::window::Color(0, 0, 0, 0)));
        let _ = win.set_always_on_top(true);
        let _ = win.set_ignore_cursor_events(true);

        if let Err(e) = win.show() {
            crate::log_to_melo_debug(&format!("[AURO_OVERLAY] win.show() error: {}", e));
        } else {
            crate::log_to_melo_debug("[AURO_OVERLAY] Window shown successfully");
        }
        let _ = win.set_ignore_cursor_events(true);

        Ok(true)
    } else {
        crate::log_to_melo_debug("[AURO_OVERLAY] Hiding auro-overlay window");
        if let Some(win) = app.get_webview_window("auro-overlay") {
            let _ = win.hide();
        }
        Ok(false)
    }
}

/// Send lightweight real-time audio telemetry and visual parameters strictly to the overlay
#[tauri::command]
pub async fn emit_auro_frame(app: AppHandle, payload: AuroFramePayload) -> Result<(), String> {
    if let Ok(mut lock) = LAST_FRAME.lock() {
        *lock = Some(payload.clone());
    }
    // Emit to overlay window directly and to global app bus so listeners always catch it
    let _ = app.emit_to("auro-overlay", "auro-frame", &payload);
    let _ = app.emit("auro-frame", payload);
    Ok(())
}

/// Toggle whole-screen overlay from tray or global shortcut
pub fn toggle_auro_overlay(app: &AppHandle) {
    let is_visible = app
        .get_webview_window("auro-overlay")
        .and_then(|w| w.is_visible().ok())
        .unwrap_or(false);

    // Notify main window to toggle its persisted store state
    let _ = app.emit("auro-toggle-request", ());

    if is_visible {
        if let Some(w) = app.get_webview_window("auro-overlay") {
            let _ = w.hide();
        }
    } else {
        let app_handle = app.clone();
        tauri::async_runtime::spawn(async move {
            let _ = set_auro_overlay_visible(app_handle, true).await;
        });
    }
}

/// Ensure overlay window is destroyed cleanly when main window closes or app quits
pub fn destroy_auro_overlay(app: &AppHandle) {
    if let Some(win) = app.get_webview_window("auro-overlay") {
        let _ = win.destroy();
    }
}

/// Register global shortcut Ctrl+Shift+L gracefully without ever crashing on failure
pub fn register_auro_global_shortcut(app: &AppHandle) {
    if let Ok(shortcut) = "ctrl+shift+l".parse::<Shortcut>() {
        if let Err(e) = app.global_shortcut().register(shortcut) {
            eprintln!("[AURØ] Global shortcut Ctrl+Shift+L registration note: {}", e);
        } else {
            println!("[AURØ] Global shortcut Ctrl+Shift+L registered successfully.");
        }
    }
}
