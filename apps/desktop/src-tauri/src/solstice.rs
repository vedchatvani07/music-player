//! Desktop Solstice backend: bundled ONNX Runtime (`ort`) inference, lazy
//! sessions with 60 s idle unload, local SQLite profile cache, ephemeral
//! scratchpad orchestration, and Tauri command surface.

use crate::db::DbState;
use crate::solstice_audio;
use crate::solstice_dsp::{
    self, SolsticePlan, SolsticeTrackProfile, ANALYSIS_WINDOW_MS, BEAT_MEL_COUNT, BEAT_SAMPLE_RATE,
    VOCAL_BINS, VOCAL_FIXED_FRAMES, VOCAL_FRAME_RATE, VOCAL_SAMPLE_RATE,
};
use crate::solstice_scratch::{self, SCRATCH_DIR_NAME};
use ort::environment::Environment;
use ort::session::Session;
use ort::value::{Shape, Tensor};
use serde::{Deserialize, Serialize};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Mutex, OnceLock};
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};
use tauri::Manager;

pub const MODEL_VERSION: &str = "solstice_v1_beat_this_final0_q8_umxhq_int8";
const BEAT_MODEL_FILE: &str = "beat_this_final0_q8.onnx";
const VOCAL_MODEL_FILE: &str = "vocals_umxhq_int8.onnx";
const IDLE_UNLOAD_SECS: u64 = 60;
const BEAT_CHUNK_FRAMES: usize = 1500;
const BEAT_BORDER_FRAMES: usize = 6;
const TAIL_VOCAL_MAX_SAMPLES: usize = (VOCAL_FIXED_FRAMES * 1024) / 2; // 491,520 @ 22.05 kHz = 22.29 s
const SCRATCH_HEAD_RANGE_BYTES: (u64, u64) = (0, 1_048_575); // 1 MiB intro window
const SCRATCH_TAIL_RANGE_BYTES: u64 = 2_097_152; // 2 MiB outro window

static ACTIVE_GENERATION: AtomicU64 = AtomicU64::new(0);
static ONNX_MANAGER: OnceLock<Mutex<OnnxManager>> = OnceLock::new();

struct ManagedSession {
    session: Session,
    input_name: String,
    output_names: Vec<String>,
}

struct OnnxManager {
    env: Option<Environment>,
    beat: Option<ManagedSession>,
    vocal: Option<ManagedSession>,
    last_activity: Instant,
    paused_since: Option<Instant>,
    reaper_started: bool,
}

impl OnnxManager {
    fn new() -> Self {
        Self {
            env: None,
            beat: None,
            vocal: None,
            last_activity: Instant::now(),
            paused_since: None,
            reaper_started: false,
        }
    }
}

fn manager() -> &'static Mutex<OnnxManager> {
    ONNX_MANAGER.get_or_init(|| Mutex::new(OnnxManager::new()))
}

fn now_ms() -> i64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_millis() as i64)
        .unwrap_or(0)
}

// ── Model resource resolution ────────────────────────────────────────────────

fn resolve_model_dir(app: &tauri::AppHandle) -> Result<PathBuf, String> {
    let mut candidates: Vec<PathBuf> = Vec::new();
    if let Ok(res) = app.path().resource_dir() {
        candidates.push(res.join("models"));
        candidates.push(res.join("resources").join("models"));
        candidates.push(res);
    }
    candidates.push(PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("resources").join("models"));
    candidates
        .into_iter()
        .find(|dir| dir.join(BEAT_MODEL_FILE).exists() && dir.join(VOCAL_MODEL_FILE).exists())
        .ok_or_else(|| "MODEL_MISSING".to_string())
}

fn open_session(env: &Environment, path: &Path) -> Result<ManagedSession, String> {
    let mut builder = Session::builder(env)
        .map_err(|_| "ONNX_SESSION".to_string())?
        .with_intra_threads(2)
        .map_err(|_| "ONNX_SESSION".to_string())?;
    let session = builder
        .commit_from_file(path)
        .map_err(|_| "ONNX_SESSION".to_string())?;
    let input_name = session
        .inputs()
        .first()
        .map(|i| i.name().to_string())
        .unwrap_or_else(|| "input".to_string());
    let output_names = session.outputs().iter().map(|o| o.name().to_string()).collect();
    Ok(ManagedSession {
        session,
        input_name,
        output_names,
    })
}

fn ensure_sessions_locked(app: &tauri::AppHandle, mgr: &mut OnnxManager) -> Result<(), String> {
    if mgr.beat.is_some() && mgr.vocal.is_some() {
        mgr.last_activity = Instant::now();
        mgr.paused_since = None;
        return Ok(());
    }
    let model_dir = resolve_model_dir(app)?;
    if mgr.env.is_none() {
        let env = ort::init().build().map_err(|_| "ONNX_ENV".to_string())?;
        mgr.env = Some(env);
    }
    let env = mgr.env.as_ref().ok_or_else(|| "ONNX_ENV".to_string())?;
    if mgr.beat.is_none() {
        mgr.beat = Some(open_session(env, &model_dir.join(BEAT_MODEL_FILE))?);
    }
    if mgr.vocal.is_none() {
        mgr.vocal = Some(open_session(env, &model_dir.join(VOCAL_MODEL_FILE))?);
    }
    mgr.last_activity = Instant::now();
    mgr.paused_since = None;
    if !mgr.reaper_started {
        mgr.reaper_started = true;
        std::thread::Builder::new()
            .name("solstice-onnx-reaper".into())
            .spawn(|| loop {
                std::thread::sleep(Duration::from_secs(5));
                if let Some(lock) = ONNX_MANAGER.get() {
                    if let Ok(mut m) = lock.lock() {
                        let inactive = m.last_activity.elapsed() >= Duration::from_secs(IDLE_UNLOAD_SECS);
                        let paused_long = m
                            .paused_since
                            .map(|t| t.elapsed() >= Duration::from_secs(IDLE_UNLOAD_SECS))
                            .unwrap_or(false);
                        if (inactive || paused_long) && (m.beat.is_some() || m.vocal.is_some()) {
                            m.beat = None;
                            m.vocal = None;
                        }
                    }
                }
            })
            .ok();
    }
    Ok(())
}

// ── ONNX inference ───────────────────────────────────────────────────────────

fn run_beat_inference(
    mgr: &mut OnnxManager,
    mel: &[f32],
    frames: usize,
    mels: usize,
) -> Result<(Vec<f64>, Vec<f64>), String> {
    if frames == 0 || mels == 0 || mel.len() < frames * mels {
        return Err("TENSOR_ERR".to_string());
    }
    let mut beat_out = vec![-10.0f64; frames];
    let mut downbeat_out = vec![-10.0f64; frames];
    let stride = BEAT_CHUNK_FRAMES - 2 * BEAT_BORDER_FRAMES;
    let mut start = 0usize;
    while start < frames {
        let len = BEAT_CHUNK_FRAMES.min(frames - start);
        if len <= 2 * BEAT_BORDER_FRAMES && start > 0 {
            break;
        }
        let slice = &mel[start * mels..(start + len) * mels];
        let loaded = mgr.beat.as_mut().ok_or_else(|| "ONNX_SESSION".to_string())?;
        let input_name = loaded.input_name.clone();
        let beat_key = loaded
            .output_names
            .first()
            .cloned()
            .unwrap_or_else(|| "beat".to_string());
        let down_key = loaded
            .output_names
            .get(1)
            .cloned()
            .unwrap_or_else(|| "downbeat".to_string());
        let shape = Shape::new([1i64, len as i64, mels as i64]);
        let tensor = Tensor::from_array((shape, slice.to_vec()))
            .map_err(|_| "TENSOR_ERR".to_string())?;
        let outputs = loaded
            .session
            .run(ort::inputs![input_name.as_str() => tensor])
            .map_err(|_| "TENSOR_ERR".to_string())?;
        let (_, beat_flat) = outputs[beat_key.as_str()]
            .try_extract_tensor::<f32>()
            .map_err(|_| "TENSOR_ERR".to_string())?;
        let beat_vec: Vec<f32> = beat_flat.to_vec();
        let down_vec: Vec<f32> = outputs[down_key.as_str()]
            .try_extract_tensor::<f32>()
            .map(|(_, d)| d.to_vec())
            .map_err(|_| "TENSOR_ERR".to_string())?;

        let keep_from = if start == 0 { 0 } else { BEAT_BORDER_FRAMES };
        let keep_to = if start + len >= frames {
            len
        } else {
            len - BEAT_BORDER_FRAMES
        };
        for idx in keep_from..keep_to {
            let dst = start + idx;
            if dst >= frames {
                break;
            }
            if idx < beat_vec.len() {
                beat_out[dst] = beat_vec[idx] as f64;
            }
            if idx < down_vec.len() {
                downbeat_out[dst] = down_vec[idx] as f64;
            }
        }
        if start + len >= frames {
            break;
        }
        start += stride;
    }
    Ok((beat_out, downbeat_out))
}

fn run_vocal_inference(
    mgr: &mut OnnxManager,
    stft: &[f32],
    usable_frames: usize,
) -> Result<Vec<f64>, String> {
    if usable_frames == 0 {
        return Ok(Vec::new());
    }
    let loaded = mgr.vocal.as_mut().ok_or_else(|| "ONNX_SESSION".to_string())?;
    let input_name = loaded.input_name.clone();
    let out_key = loaded
        .output_names
        .first()
        .cloned()
        .unwrap_or_else(|| "target_magnitude".to_string());
    let shape = Shape::new([1i64, 2, VOCAL_BINS as i64, VOCAL_FIXED_FRAMES as i64]);
    let tensor = Tensor::from_array((shape, stft.to_vec()))
        .map_err(|_| "TENSOR_ERR".to_string())?;
    let outputs = loaded
        .session
        .run(ort::inputs![input_name.as_str() => tensor])
        .map_err(|_| "TENSOR_ERR".to_string())?;
    let (_, target) = outputs[out_key.as_str()]
        .try_extract_tensor::<f32>()
        .map_err(|_| "TENSOR_ERR".to_string())?;
    Ok(solstice_dsp::reduce_vocal_output_to_curve(
        stft,
        target,
        usable_frames,
    ))
}

// ── Local SQLite profile cache (zero D1 cost) ────────────────────────────────

fn canonical_profile_key(title: &str, artist: &str, track_id: &str) -> String {
    let norm = |s: &str| -> String {
        s.to_lowercase()
            .chars()
            .map(|c| if c.is_alphanumeric() { c } else { ' ' })
            .collect::<String>()
            .split_whitespace()
            .collect::<Vec<_>>()
            .join(" ")
    };
    let t = norm(title);
    let a = norm(artist);
    if !t.is_empty() && !a.is_empty() {
        format!("{}|{}", t, a)
    } else {
        track_id.trim().to_string()
    }
}

pub(crate) fn profile_cache_get(
    conn: &rusqlite::Connection,
    track_id: &str,
) -> Option<SolsticeTrackProfile> {
    let mut stmt = conn
        .prepare("SELECT profile_json FROM solstice_profiles WHERE track_id = ?1 AND model_version = ?2")
        .ok()?;
    let json: String = stmt
        .query_row(rusqlite::params![track_id, MODEL_VERSION], |row| row.get(0))
        .ok()?;
    let mut profile: SolsticeTrackProfile = serde_json::from_str(&json).ok()?;
    profile.normalize_defaults();
    Some(profile)
}

pub(crate) fn profile_cache_put(conn: &rusqlite::Connection, profile: &SolsticeTrackProfile) {
    profile_cache_put_key(conn, &profile.track_id, profile);
}

pub(crate) fn profile_cache_put_key(
    conn: &rusqlite::Connection,
    cache_key: &str,
    profile: &SolsticeTrackProfile,
) {
    let Ok(json) = serde_json::to_string(profile) else {
        return;
    };
    let _ = conn.execute(
        "INSERT INTO solstice_profiles (track_id, model_version, bpm, beat_confidence, duration_ms, profile_json, updated_at)
         VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7)
         ON CONFLICT(track_id, model_version) DO UPDATE SET
           bpm = excluded.bpm,
           beat_confidence = excluded.beat_confidence,
           duration_ms = excluded.duration_ms,
           profile_json = excluded.profile_json,
           updated_at = excluded.updated_at",
        rusqlite::params![
            cache_key,
            MODEL_VERSION,
            profile.bpm,
            profile.beat_confidence,
            profile.duration_ms,
            json,
            now_ms()
        ],
    );
    // Keep SQLite cache compact at 500 most recent entries.
    let _ = conn.execute(
        "DELETE FROM solstice_profiles WHERE rowid NOT IN (
           SELECT rowid FROM solstice_profiles ORDER BY updated_at DESC LIMIT 500
         )",
        [],
    );
}

fn db_get_profile(db: &DbState, key: &str) -> Option<SolsticeTrackProfile> {
    let conn = db.conn.lock().ok()?;
    profile_cache_get(&conn, key)
}

fn db_put_profile(db: &DbState, cache_key: &str, profile: &SolsticeTrackProfile) {
    let Ok(conn) = db.conn.lock() else {
        return;
    };
    profile_cache_put_key(&conn, cache_key, profile);
}

#[tauri::command]
pub fn solstice_get_cached_profile(
    db: tauri::State<'_, DbState>,
    track_id: String,
) -> Option<SolsticeTrackProfile> {
    db_get_profile(&db, &track_id)
}

// ── Scratchpad helpers ───────────────────────────────────────────────────────

pub fn scratch_dir_for_app(app: &tauri::AppHandle) -> Option<PathBuf> {
    app.path()
        .app_local_data_dir()
        .ok()
        .map(|dir| dir.join(SCRATCH_DIR_NAME))
}

pub fn sweep_scratchpad_for_app(app: &tauri::AppHandle) {
    if let Some(dir) = scratch_dir_for_app(app) {
        solstice_scratch::sweep_scratch_dir(&dir);
    }
}

#[tauri::command]
pub fn solstice_sweep_scratchpad(app: tauri::AppHandle) -> bool {
    sweep_scratchpad_for_app(&app);
    true
}

#[tauri::command]
pub fn solstice_cancel_generation(generation: u64) {
    ACTIVE_GENERATION.store(generation, Ordering::SeqCst);
}

pub fn set_playback_active_flag(active: bool) {
    if let Ok(mut mgr) = manager().lock() {
        if active {
            mgr.paused_since = None;
            mgr.last_activity = Instant::now();
        } else if mgr.paused_since.is_none() {
            mgr.paused_since = Some(Instant::now());
        }
    }
}

#[tauri::command]
pub fn solstice_set_playback_active(active: bool) {
    set_playback_active_flag(active);
}

#[tauri::command]
pub fn solstice_unload_sessions() {
    if let Ok(mut mgr) = manager().lock() {
        mgr.beat = None;
        mgr.vocal = None;
    }
}

#[tauri::command]
pub fn solstice_touch_activity() {
    if let Ok(mut mgr) = manager().lock() {
        mgr.last_activity = Instant::now();
        mgr.paused_since = None;
    }
}

// ── Track analysis ───────────────────────────────────────────────────────────

#[derive(Deserialize, Clone, Debug)]
#[serde(rename_all = "camelCase")]
pub struct SolsticeTrackInput {
    pub track_id: String,
    #[serde(default)]
    pub title: String,
    #[serde(default)]
    pub artist: String,
    #[serde(default)]
    pub album: String,
    #[serde(default)]
    pub duration_ms: i64,
    #[serde(default)]
    pub local_path: Option<String>,
    #[serde(default)]
    pub url: Option<String>,
}

struct ScratchGuard {
    path: Option<PathBuf>,
}

impl ScratchGuard {
    fn new(path: PathBuf) -> Self {
        Self { path: Some(path) }
    }
}

impl Drop for ScratchGuard {
    fn drop(&mut self) {
        if let Some(path) = self.path.take() {
            let _ = std::fs::remove_file(path);
        }
    }
}

fn is_generation_active(generation: u64) -> bool {
    ACTIVE_GENERATION.load(Ordering::SeqCst) == generation
}

/// Minimal executor used to drive the ephemeral scratchpad HTTP fetch from
/// the synchronous analysis path. Wakes the waiting thread without a runtime.
fn block_on<F: std::future::Future>(fut: F) -> F::Output {
    use std::task::{Context, Poll, Wake, Waker};
    struct ThreadWaker(std::thread::Thread);
    impl Wake for ThreadWaker {
        fn wake(self: std::sync::Arc<Self>) {
            self.0.unpark();
        }
    }
    let waker = Waker::from(std::sync::Arc::new(ThreadWaker(std::thread::current())));
    let mut cx = Context::from_waker(&waker);
    let mut fut = std::pin::pin!(fut);
    loop {
        match fut.as_mut().poll(&mut cx) {
            Poll::Ready(value) => return value,
            Poll::Pending => std::thread::park(),
        }
    }
}

fn local_file_exists(path: &str) -> bool {
    let trimmed = path.trim();
    if trimmed.is_empty() {
        return false;
    }
    let candidate = Path::new(trimmed.strip_prefix("file://").unwrap_or(trimmed));
    candidate.is_file()
}

fn resolve_local_path(app: &tauri::AppHandle, input: &SolsticeTrackInput) -> Option<PathBuf> {
    if let Some(local) = input.local_path.as_deref() {
        let cleaned = local.trim();
        if local_file_exists(cleaned) {
            return Some(PathBuf::from(cleaned.strip_prefix("file://").unwrap_or(cleaned)));
        }
    }
    // Check Desktop offline vault/cache locations by sanitized track id.
    if let Ok(data_dir) = app.path().app_data_dir() {
        let safe = solstice_scratch::sanitize_track_id(&input.track_id);
        let candidates = [
            data_dir.join("offline").join(format!("{}.melo", safe)),
            data_dir.join("offline").join(format!("{}.audio", safe)),
            data_dir.join("stream_cache").join(&safe),
        ];
        for cand in candidates {
            if cand.is_file() {
                return Some(cand);
            }
        }
    }
    None
}

struct TrackWindowFiles {
    head_file: PathBuf,
    head_guard: Option<ScratchGuard>,
    tail_file: Option<PathBuf>,
    tail_guard: Option<ScratchGuard>,
    source: &'static str,
    download_ms: u128,
}

fn prepare_track_windows(
    app: &tauri::AppHandle,
    input: &SolsticeTrackInput,
    generation: u64,
    offline: bool,
) -> Result<TrackWindowFiles, String> {
    if let Some(path) = resolve_local_path(app, input) {
        return Ok(TrackWindowFiles {
            head_file: path.clone(),
            head_guard: None,
            tail_file: Some(path),
            tail_guard: None,
            source: "local",
            download_ms: 0,
        });
    }
    if offline {
        return Err("OFFLINE_NO_LOCAL".to_string());
    }
    let url = input
        .url
        .as_deref()
        .map(|u| u.trim())
        .filter(|u| !u.is_empty())
        .ok_or_else(|| "NO_CACHE".to_string())?;
    let scratch_dir = scratch_dir_for_app(app).ok_or_else(|| "SCRATCH_DIR_ERR".to_string())?;
    let started = Instant::now();

    // Intro window: first ~1 MiB / 30 s.
    let head_outcome = block_on(solstice_scratch::fetch_to_scratch(
        &scratch_dir,
        &input.track_id,
        "intro",
        url,
        generation,
        &ACTIVE_GENERATION,
        Some(SCRATCH_HEAD_RANGE_BYTES),
    ))?;
    if !is_generation_active(generation) {
        let _ = std::fs::remove_file(&head_outcome.path);
        return Err("CANCELLED".to_string());
    }
    let head_guard = ScratchGuard::new(head_outcome.path.clone());

    // Outro window: estimated byte offset near the end of the stream.
    let mut tail_file: Option<PathBuf> = None;
    let mut tail_guard: Option<ScratchGuard> = None;
    if input.duration_ms >= solstice_dsp::MIN_TRACK_DURATION_MS {
        let approx_bytes_per_ms = 24.0f64; // ~192 kbps average for analysis streams
        let est_total = (input.duration_ms as f64 * approx_bytes_per_ms).max(0.0) as u64;
        let tail_start = est_total.saturating_sub(SCRATCH_TAIL_RANGE_BYTES);
        let tail_end = tail_start.saturating_add(SCRATCH_TAIL_RANGE_BYTES).saturating_add(262_144);
        if let Ok(tail_outcome) = block_on(solstice_scratch::fetch_to_scratch(
            &scratch_dir,
            &input.track_id,
            "outro",
            url,
            generation,
            &ACTIVE_GENERATION,
            Some((tail_start, tail_end)),
        )) {
            if is_generation_active(generation) {
                tail_file = Some(tail_outcome.path.clone());
                tail_guard = Some(ScratchGuard::new(tail_outcome.path));
            } else {
                let _ = std::fs::remove_file(&tail_outcome.path);
                return Err("CANCELLED".to_string());
            }
        }
    }
    let download_ms = started.elapsed().as_millis();
    Ok(TrackWindowFiles {
        head_file: head_outcome.path,
        head_guard: Some(head_guard),
        tail_file,
        tail_guard,
        source: "online",
        download_ms,
    })
}

#[derive(Clone, Copy, PartialEq, Eq)]
enum SolsticeWindowMode {
    TailOnly,
    HeadOnly,
}

#[allow(clippy::too_many_arguments)]
fn analyze_track(
    app: &tauri::AppHandle,
    db: &DbState,
    input: &SolsticeTrackInput,
    generation: u64,
    offline: bool,
    window_mode: SolsticeWindowMode,
) -> Result<(Option<SolsticeTrackProfile>, String), String> {
    if input.duration_ms > 0 && input.duration_ms < solstice_dsp::MIN_TRACK_DURATION_MS {
        return Err("TOO_SHORT".to_string());
    }
    if input.duration_ms <= 0 {
        return Err("TOO_SHORT".to_string());
    }
    if solstice_dsp::is_spoken_word_eligible_text(&input.title, &input.album, &input.artist) {
        return Err("SPOKEN_WORD".to_string());
    }
    let cache_key = canonical_profile_key(&input.title, &input.artist, &input.track_id);
    if let Some(cached) = db_get_profile(db, &cache_key).or_else(|| db_get_profile(db, &input.track_id)) {
        let satisfies = match window_mode {
            SolsticeWindowMode::TailOnly => !cached.tail_beats_ms.is_empty(),
            SolsticeWindowMode::HeadOnly => !cached.head_beats_ms.is_empty(),
        };
        if satisfies {
            return Ok((
                Some(cached.clone()),
                format!("source=cache,{}bpm", cached.bpm.round() as i64),
            ));
        }
    }
    if !is_generation_active(generation) {
        return Err("CANCELLED".to_string());
    }

    let mut windows = prepare_track_windows(app, input, generation, offline)?;
    let duration_ms = input.duration_ms;
    let tail_start = (duration_ms - ANALYSIS_WINDOW_MS).max(0);
    let tail_len = ANALYSIS_WINDOW_MS.min(duration_ms - tail_start);
    let head_len = ANALYSIS_WINDOW_MS.min(duration_ms);

    let dec_started = Instant::now();
    // Single-window decode only: Track A uses TailOnly, Track B uses HeadOnly (1 ONNX chunk each @ 29.5s).
    let head_pcm_result = if window_mode == SolsticeWindowMode::HeadOnly {
        solstice_audio::decode_pcm_window(
            &windows.head_file,
            0,
            head_len,
            BEAT_SAMPLE_RATE as u32,
        )
    } else {
        Ok(Vec::new())
    };
    let tail_pcm_result = if window_mode == SolsticeWindowMode::TailOnly {
        if let Some(tail_file) = windows.tail_file.as_ref() {
            let is_local_full_file = windows.source == "local";
            let (start_ms, len_ms) = if is_local_full_file {
                (tail_start, tail_len)
            } else {
                (0, ANALYSIS_WINDOW_MS.min(duration_ms))
            };
            solstice_audio::decode_pcm_window(tail_file, start_ms, len_ms, BEAT_SAMPLE_RATE as u32)
        } else {
            Err("DECODE_ERR(no_tail)".to_string())
        }
    } else {
        Err("SKIPPED".to_string())
    };
    let decode_ms = dec_started.elapsed().as_millis();

    // Ephemeral 0 MB guarantee: delete scratchpad audio immediately after PCM extraction.
    let _ = windows.head_guard.take();
    let _ = windows.tail_guard.take();

    if !is_generation_active(generation) {
        return Err("CANCELLED".to_string());
    }
    let head_pcm = if window_mode == SolsticeWindowMode::HeadOnly {
        head_pcm_result?
    } else {
        Vec::new()
    };
    let tail_pcm_opt = if window_mode == SolsticeWindowMode::TailOnly {
        Some(tail_pcm_result?)
    } else {
        None
    };

    let onnx_started = Instant::now();
    // DSP preprocessing (pure CPU, single window only).
    let head_data = if !head_pcm.is_empty() {
        let (head_mel, head_frames, head_mels) = solstice_dsp::compute_beat_mel(&head_pcm);
        let (head_stft, head_usable) = solstice_dsp::compute_vocal_stft(&head_pcm);
        let head_silence_end_ms = solstice_dsp::detect_intro_silence_end_ms(&head_pcm, 12000);
        Some((head_mel, head_frames, head_mels, head_stft, head_usable, head_silence_end_ms))
    } else {
        None
    };
    let head_silence_end_ms = head_data.as_ref().map(|d| d.5).unwrap_or(0);

    let tail_data = tail_pcm_opt.as_ref().map(|tail_pcm| {
        let (tail_mel, tail_frames, tail_mels) = solstice_dsp::compute_beat_mel(tail_pcm);
        let mut tail_vocal_start_ms = tail_start;
        let tail_vocal_slice: Vec<f32> = if tail_pcm.len() > TAIL_VOCAL_MAX_SAMPLES {
            let skip_samples = tail_pcm.len() - TAIL_VOCAL_MAX_SAMPLES;
            let skipped_ms = ((skip_samples as f64 / BEAT_SAMPLE_RATE as f64) * 1000.0).round() as i64;
            tail_vocal_start_ms = tail_start + skipped_ms;
            tail_pcm[skip_samples..].to_vec()
        } else {
            tail_pcm.clone()
        };
        let (tail_stft, tail_usable) = solstice_dsp::compute_vocal_stft(&tail_vocal_slice);
        (tail_mel, tail_frames, tail_mels, tail_vocal_start_ms, tail_stft, tail_usable)
    });

    // ONNX inference with a single lazy-loaded manager and 60 s idle unload.
    let (beat_grid_head, beat_grid_tail, head_vocal_curve, tail_vocal_curve) = {
        let mut mgr = manager().lock().map_err(|_| "ONNX_SESSION".to_string())?;
        ensure_sessions_locked(app, &mut mgr)?;
        let head_grid = if let Some((hmel, hframes, hmels, _, _, _)) = head_data.as_ref() {
            let (hb, hd) = run_beat_inference(&mut mgr, hmel, *hframes, *hmels)?;
            mgr.last_activity = Instant::now();
            solstice_dsp::extract_grid_from_logits(&hb, &hd, 0)
        } else {
            solstice_dsp::BeatGrid::default()
        };
        let tail_grid = if let Some((tmel, tframes, tmels, _, _, _)) = tail_data.as_ref() {
            if *tframes > 0 {
                let (tb, td) = run_beat_inference(&mut mgr, tmel, *tframes, *tmels)?;
                mgr.last_activity = Instant::now();
                solstice_dsp::extract_grid_from_logits(&tb, &td, tail_start)
            } else {
                solstice_dsp::BeatGrid::default()
            }
        } else {
            solstice_dsp::BeatGrid::default()
        };
        let hv = if let Some((_, _, _, hstft, husable, _)) = head_data.as_ref() {
            let res = run_vocal_inference(&mut mgr, hstft, *husable).unwrap_or_default();
            mgr.last_activity = Instant::now();
            res
        } else {
            Vec::new()
        };
        let tv = if let Some((_, _, _, _, tstft, tusable)) = tail_data.as_ref() {
            let res = run_vocal_inference(&mut mgr, tstft, *tusable).unwrap_or_default();
            mgr.last_activity = Instant::now();
            res
        } else {
            Vec::new()
        };
        (head_grid, tail_grid, hv, tv)
    };
    let onnx_ms = onnx_started.elapsed().as_millis();
    let _ = VOCAL_SAMPLE_RATE;
    let _ = VOCAL_FRAME_RATE;
    let _ = BEAT_MEL_COUNT;

    let effective_bpm = if beat_grid_head.bpm > 0.0 {
        beat_grid_head.bpm
    } else {
        beat_grid_tail.bpm
    };
    let effective_conf = if beat_grid_head.confidence > 0.0 && beat_grid_tail.confidence > 0.0 {
        beat_grid_head.confidence.min(beat_grid_tail.confidence)
    } else {
        beat_grid_head.confidence.max(beat_grid_tail.confidence)
    };
    let tail_vocal_start_ms = tail_data
        .as_ref()
        .map(|(_, _, _, start, _, _)| *start)
        .unwrap_or(tail_start);
    let existing = db_get_profile(db, &cache_key);
    let merged_head_beats = if !beat_grid_head.beats_ms.is_empty() {
        beat_grid_head.beats_ms
    } else {
        existing.as_ref().map(|p| p.head_beats_ms.clone()).unwrap_or_default()
    };
    let merged_head_downbeats = if !beat_grid_head.downbeats_ms.is_empty() {
        beat_grid_head.downbeats_ms
    } else {
        existing.as_ref().map(|p| p.head_downbeats_ms.clone()).unwrap_or_default()
    };
    let merged_head_vocal = if !head_vocal_curve.is_empty() {
        head_vocal_curve
    } else {
        existing.as_ref().map(|p| p.head_vocal_mask.clone()).unwrap_or_default()
    };
    let merged_tail_beats = if !beat_grid_tail.beats_ms.is_empty() {
        beat_grid_tail.beats_ms
    } else {
        existing.as_ref().map(|p| p.tail_beats_ms.clone()).unwrap_or_default()
    };
    let merged_tail_downbeats = if !beat_grid_tail.downbeats_ms.is_empty() {
        beat_grid_tail.downbeats_ms
    } else {
        existing.as_ref().map(|p| p.tail_downbeats_ms.clone()).unwrap_or_default()
    };
    let merged_tail_vocal = if !tail_vocal_curve.is_empty() {
        tail_vocal_curve
    } else {
        existing.as_ref().map(|p| p.tail_vocal_mask.clone()).unwrap_or_default()
    };
    let is_partial = merged_head_beats.is_empty() || merged_tail_beats.is_empty();
    let profile = SolsticeTrackProfile {
        track_id: input.track_id.clone(),
        duration_ms,
        bpm: effective_bpm,
        beat_confidence: effective_conf,
        tail_beats_ms: merged_tail_beats,
        tail_downbeats_ms: merged_tail_downbeats,
        tail_vocal_mask: merged_tail_vocal,
        head_beats_ms: merged_head_beats,
        head_downbeats_ms: merged_head_downbeats,
        head_vocal_mask: merged_head_vocal,
        analyzed_at_ms: now_ms(),
        tail_window_start_ms: tail_start,
        tail_vocal_start_ms,
        head_silence_end_ms,
        tail_frame_rate_hz: VOCAL_FRAME_RATE,
        head_frame_rate_hz: VOCAL_FRAME_RATE,
        is_partial,
    };
    if !is_generation_active(generation) {
        return Err("CANCELLED".to_string());
    }
    db_put_profile(db, &cache_key, &profile);
    let diag = format!(
        "source={},dl={}ms,dec={}ms,onnx={}ms,{}bpm",
        windows.source,
        windows.download_ms,
        decode_ms,
        onnx_ms,
        effective_bpm.round() as i64
    );
    Ok((Some(profile), diag))
}

// ── Plan command ─────────────────────────────────────────────────────────────

#[derive(Deserialize, Clone, Debug)]
#[serde(rename_all = "camelCase")]
pub struct SolsticePlanRequest {
    pub generation: u64,
    pub track_a: SolsticeTrackInput,
    pub track_b: SolsticeTrackInput,
    #[serde(default)]
    pub fallback_crossfade_secs: Option<i64>,
    #[serde(default)]
    pub offline: bool,
    #[serde(default)]
    pub remaining_secs: Option<i64>,
}

#[derive(Serialize, Clone, Debug)]
#[serde(rename_all = "camelCase")]
pub struct SolsticePlanResponse {
    #[serde(flatten)]
    pub plan: SolsticePlan,
    pub generation: u64,
    pub track_a_id: String,
    pub track_b_id: String,
    pub cancelled: bool,
    pub diagnostic: String,
    pub track_a_diag: String,
    pub track_b_diag: String,
}

fn cancelled_plan_response(req: &SolsticePlanRequest) -> SolsticePlanResponse {
    let dur_a = req.track_a.duration_ms;
    let fallback_secs = req.fallback_crossfade_secs.unwrap_or(5).clamp(1, 15);
    let overlap_ms = fallback_secs * 1000;
    let plan = SolsticePlan {
        mode: "smoothFade".into(),
        used_solstice_ai: false,
        fallback_code: Some("CANCELLED".into()),
        overlap_duration_ms: overlap_ms,
        trigger_position_ms: (dur_a - overlap_ms).max(0),
        entry_position_ms: 0,
        start_offset_before_end_ms: overlap_ms,
        target_speed_ratio: 1.0,
        bpm_a: None,
        bpm_b: None,
        harmonic_ratio: None,
        compact_badge_label: format!("Smooth Fade · {}s", fallback_secs),
        status_label: "SOLSTICE · SMOOTH FADE".into(),
        reason: "CANCELLED".into(),
    };
    SolsticePlanResponse {
        plan,
        generation: req.generation,
        track_a_id: req.track_a.track_id.clone(),
        track_b_id: req.track_b.track_id.clone(),
        cancelled: true,
        diagnostic: format!("gen={} | stage=CANCELLED | result=CANCELLED", req.generation),
        track_a_diag: "cancelled".into(),
        track_b_diag: "cancelled".into(),
    }
}

#[tauri::command]
pub async fn solstice_plan_transition(
    app: tauri::AppHandle,
    db: tauri::State<'_, DbState>,
    request: SolsticePlanRequest,
) -> Result<SolsticePlanResponse, String> {
    let started = Instant::now();
    let generation = request.generation;
    // Monotonic generation guard: never let an older job override a newer cancel token.
    let prev = ACTIVE_GENERATION.fetch_max(generation, Ordering::SeqCst);
    if prev > generation {
        return Ok(cancelled_plan_response(&request));
    }
    if !is_generation_active(generation) {
        return Ok(cancelled_plan_response(&request));
    }

    let fallback_secs = request.fallback_crossfade_secs.unwrap_or(5).clamp(1, 15);
    let dur_a = request.track_a.duration_ms;
    let dur_b = request.track_b.duration_ms;

    // Battery / budget guard: skip straight to smooth fade if < 10s remain.
    if request.remaining_secs.is_some_and(|r| r < 10) {
        let overlap_ms = fallback_secs * 1000;
        let plan = SolsticePlan {
            mode: "smoothFade".into(),
            used_solstice_ai: false,
            fallback_code: Some("LOW_TIME_BUDGET".into()),
            overlap_duration_ms: overlap_ms,
            trigger_position_ms: (dur_a - overlap_ms).max(0),
            entry_position_ms: 0,
            start_offset_before_end_ms: overlap_ms,
            target_speed_ratio: 1.0,
            bpm_a: None,
            bpm_b: None,
            harmonic_ratio: None,
            compact_badge_label: format!("Smooth Fade · {}s", fallback_secs),
            status_label: "SOLSTICE · SMOOTH FADE".into(),
            reason: "LOW_TIME_BUDGET".into(),
        };
        return Ok(SolsticePlanResponse {
            plan,
            generation,
            track_a_id: request.track_a.track_id.clone(),
            track_b_id: request.track_b.track_id.clone(),
            cancelled: false,
            diagnostic: format!("gen={} | stage=DONE | result=SMOOTH_FADE(LOW_TIME_BUDGET)", generation),
            track_a_diag: "skipped(LOW_TIME_BUDGET)".into(),
            track_b_diag: "skipped(LOW_TIME_BUDGET)".into(),
        });
    }

    let a_diag: String;
    let b_diag: String;
    let mut a_error: Option<String> = None;
    let mut b_error: Option<String> = None;

    // Fast eligibility guards before any network work.
    let a_eligible = dur_a >= solstice_dsp::MIN_TRACK_DURATION_MS
        && !solstice_dsp::is_spoken_word_eligible_text(
            &request.track_a.title,
            &request.track_a.album,
            &request.track_a.artist,
        );
    let b_eligible = dur_b >= solstice_dsp::MIN_TRACK_DURATION_MS
        && !solstice_dsp::is_spoken_word_eligible_text(
            &request.track_b.title,
            &request.track_b.album,
            &request.track_b.artist,
        );

    let mut profile_a: Option<SolsticeTrackProfile> = None;
    let mut profile_b: Option<SolsticeTrackProfile> = None;

    if a_eligible {
        match analyze_track(
            &app,
            &db,
            &request.track_a,
            generation,
            request.offline,
            SolsticeWindowMode::TailOnly,
        ) {
            Ok((p, d)) => {
                a_diag = d;
                profile_a = p;
            }
            Err(e) => {
                if e == "CANCELLED" {
                    return Ok(cancelled_plan_response(&request));
                }
                a_diag = format!("err={}", e);
                a_error = Some(e);
            }
        }
    } else {
        let code = if dur_a < solstice_dsp::MIN_TRACK_DURATION_MS { "TOO_SHORT" } else { "SPOKEN_WORD" };
        a_diag = format!("ineligible({})", code);
        a_error = Some(code.to_string());
    }

    if !is_generation_active(generation) {
        return Ok(cancelled_plan_response(&request));
    }

    // Short-circuit Track B immediately if Track A failed or is ineligible.
    if profile_a.is_none() {
        b_diag = "skipped(A_failed)".to_string();
    } else if b_eligible {
        tokio::time::sleep(Duration::from_millis(25)).await;
        if !is_generation_active(generation) {
            return Ok(cancelled_plan_response(&request));
        }
        match analyze_track(
            &app,
            &db,
            &request.track_b,
            generation,
            request.offline,
            SolsticeWindowMode::HeadOnly,
        ) {
            Ok((p, d)) => {
                b_diag = d;
                profile_b = p;
            }
            Err(e) => {
                if e == "CANCELLED" {
                    return Ok(cancelled_plan_response(&request));
                }
                b_diag = format!("err={}", e);
                b_error = Some(e);
            }
        }
    } else {
        let code = if dur_b < solstice_dsp::MIN_TRACK_DURATION_MS { "TOO_SHORT" } else { "SPOKEN_WORD" };
        b_diag = format!("ineligible({})", code);
        b_error = Some(code.to_string());
    }

    if !is_generation_active(generation) {
        return Ok(cancelled_plan_response(&request));
    }

    let mut plan = solstice_dsp::plan_solstice(
        profile_a.as_ref(),
        profile_b.as_ref(),
        dur_a,
        dur_b,
        fallback_secs,
    );
    if !plan.used_solstice_ai {
        // Preserve the specific download/decode/eligibility failure reason (never mask with NO_CACHE).
        let explicit_code = a_error
            .clone()
            .or_else(|| b_error.clone())
            .unwrap_or_else(|| plan.fallback_code.clone().unwrap_or_else(|| "LOW_CONF".into()));
        // Prefer the more specific track error over generic NO_PROFILE.
        let chosen = match plan.fallback_code.as_deref() {
            Some("NO_PROFILE") | Some("LOW_CONF") | None => explicit_code,
            Some(other) => other.to_string(),
        };
        plan.fallback_code = Some(chosen.clone());
        plan.reason = chosen;
    }

    let elapsed_ms = started.elapsed().as_millis();
    let rem_label = request
        .remaining_secs
        .map(|r| format!("{}s", r))
        .unwrap_or_else(|| "?".to_string());
    let result_label = if plan.used_solstice_ai {
        format!("READY({})", plan.mode)
    } else {
        format!("SMOOTH_FADE({})", plan.fallback_code.clone().unwrap_or_else(|| "LOW_CONF".into()))
    };
    let diagnostic = format!(
        "gen={} | stage={} | rem={} | t={}ms | A={} | B={} | result={}",
        generation,
        if plan.used_solstice_ai { "DONE" } else { "PLAN" },
        rem_label,
        elapsed_ms,
        a_diag,
        b_diag,
        result_label
    );

    Ok(SolsticePlanResponse {
        plan,
        generation,
        track_a_id: request.track_a.track_id.clone(),
        track_b_id: request.track_b.track_id.clone(),
        cancelled: false,
        diagnostic,
        track_a_diag: a_diag,
        track_b_diag: b_diag,
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    use rusqlite::Connection;

    #[test]
    fn solstice_profiles_sqlite_round_trip() {
        let conn = Connection::open_in_memory().unwrap();
        conn.execute(
            "CREATE TABLE solstice_profiles (
                track_id TEXT NOT NULL,
                model_version TEXT NOT NULL,
                bpm REAL NOT NULL DEFAULT 0,
                beat_confidence REAL NOT NULL DEFAULT 0,
                duration_ms INTEGER NOT NULL DEFAULT 0,
                profile_json TEXT NOT NULL,
                updated_at INTEGER NOT NULL,
                PRIMARY KEY (track_id, model_version)
            )",
            [],
        )
        .unwrap();
        assert!(profile_cache_get(&conn, "yt:test").is_none());
        let mut profile = SolsticeTrackProfile {
            track_id: "yt:test".into(),
            duration_ms: 200_000,
            bpm: 124.0,
            beat_confidence: 0.87,
            tail_beats_ms: vec![190_000, 190_500],
            tail_downbeats_ms: vec![190_000],
            tail_vocal_mask: vec![0.1, 0.2],
            head_beats_ms: vec![0, 484],
            head_downbeats_ms: vec![0],
            head_vocal_mask: vec![0.0, 0.0],
            analyzed_at_ms: 123456,
            tail_window_start_ms: 180_000,
            tail_vocal_start_ms: 180_000,
            head_silence_end_ms: 0,
            tail_frame_rate_hz: 0.0,
            head_frame_rate_hz: 0.0,
            is_partial: false,
        };
        profile_cache_put(&conn, &profile);
        let loaded = profile_cache_get(&conn, "yt:test").expect("cached profile");
        assert_eq!(loaded.bpm, 124.0);
        assert_eq!(loaded.beat_confidence, 0.87);
        assert_eq!(loaded.duration_ms, 200_000);
        assert_eq!(loaded.tail_beats_ms, vec![190_000, 190_500]);
        assert_eq!(loaded.tail_frame_rate_hz, solstice_dsp::VOCAL_FRAME_RATE);
        profile.bpm = 126.0;
        profile_cache_put(&conn, &profile);
        assert_eq!(profile_cache_get(&conn, "yt:test").unwrap().bpm, 126.0);
    }
}
