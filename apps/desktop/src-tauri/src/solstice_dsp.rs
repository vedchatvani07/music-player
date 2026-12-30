//! Clean-room Solstice DSP, ONNX post-processing, and mix planner.
//! Mirrors the tensor contracts of the bundled MIT models without sharing code:
//! - Beat This!  : 22,050 Hz mono, 1024 FFT, hop 441, 128 Slaney mels, 50 fps
//! - open-unmix  : 44,100 Hz (2x upsampled), 4096 FFT, hop 1024, 2049 bins, 960 frames

use serde::{Deserialize, Serialize};
use std::f64::consts::PI;

pub const BEAT_SAMPLE_RATE: usize = 22050;
pub const BEAT_FFT_SIZE: usize = 1024;
pub const BEAT_HOP: usize = 441;
pub const BEAT_MEL_COUNT: usize = 128;
pub const BEAT_FRAME_RATE: f64 = 50.0;
pub const VOCAL_SAMPLE_RATE: usize = 44100;
pub const VOCAL_FFT_SIZE: usize = 4096;
pub const VOCAL_HOP: usize = 1024;
pub const VOCAL_BINS: usize = 2049;
pub const VOCAL_FIXED_FRAMES: usize = 960;
pub const VOCAL_FRAME_RATE: f64 = 43.06640625;
pub const ANALYSIS_WINDOW_MS: i64 = 29_500;
pub const MIN_TRACK_DURATION_MS: i64 = 45_000;
pub const MIN_BEAT_CONFIDENCE: f64 = 0.55;
pub const MIN_TEMPO_MATCH_RATIO: f64 = 0.92;
pub const MAX_TEMPO_MATCH_RATIO: f64 = 1.10;
pub const VOCAL_ACTIVITY_THRESHOLD: f64 = 0.35;

#[derive(Serialize, Deserialize, Clone, Debug, Default)]
#[serde(rename_all = "camelCase")]
pub struct SolsticeTrackProfile {
    pub track_id: String,
    pub duration_ms: i64,
    pub bpm: f64,
    pub beat_confidence: f64,
    pub tail_beats_ms: Vec<i64>,
    pub tail_downbeats_ms: Vec<i64>,
    pub tail_vocal_mask: Vec<f64>,
    pub head_beats_ms: Vec<i64>,
    pub head_downbeats_ms: Vec<i64>,
    pub head_vocal_mask: Vec<f64>,
    pub analyzed_at_ms: i64,
    pub tail_window_start_ms: i64,
    pub tail_vocal_start_ms: i64,
    pub head_silence_end_ms: i64,
    pub tail_frame_rate_hz: f64,
    pub head_frame_rate_hz: f64,
    pub is_partial: bool,
}

impl SolsticeTrackProfile {
    pub fn normalize_defaults(&mut self) {
        if self.tail_frame_rate_hz <= 0.0 {
            self.tail_frame_rate_hz = VOCAL_FRAME_RATE;
        }
        if self.head_frame_rate_hz <= 0.0 {
            self.head_frame_rate_hz = VOCAL_FRAME_RATE;
        }
    }
}

#[derive(Clone, Debug, Default)]
pub struct BeatGrid {
    pub beats_ms: Vec<i64>,
    pub downbeats_ms: Vec<i64>,
    pub bpm: f64,
    pub confidence: f64,
}

/// In-place radix-2 Cooley-Tukey FFT.
fn fft_in_place(re: &mut [f64], im: &mut [f64]) {
    let n = re.len();
    if n <= 1 || (n & (n - 1)) != 0 {
        return;
    }
    let mut j = 0usize;
    for i in 0..n {
        if i < j {
            re.swap(i, j);
            im.swap(i, j);
        }
        let mut bit = n >> 1;
        while (j & bit) != 0 {
            j ^= bit;
            bit >>= 1;
        }
        j ^= bit;
    }
    let mut len = 2usize;
    while len <= n {
        let ang = -2.0 * PI / (len as f64);
        let wlen_re = ang.cos();
        let wlen_im = ang.sin();
        let half = len >> 1;
        let mut i = 0usize;
        while i < n {
            let mut w_re = 1.0f64;
            let mut w_im = 0.0f64;
            for k in 0..half {
                let u_re = re[i + k];
                let u_im = im[i + k];
                let v_re = re[i + k + half] * w_re - im[i + k + half] * w_im;
                let v_im = re[i + k + half] * w_im + im[i + k + half] * w_re;
                re[i + k] = u_re + v_re;
                im[i + k] = u_im + v_im;
                re[i + k + half] = u_re - v_re;
                im[i + k + half] = u_im - v_im;
                let next_re = w_re * wlen_re - w_im * wlen_im;
                let next_im = w_re * wlen_im + w_im * wlen_re;
                w_re = next_re;
                w_im = next_im;
            }
            i += len;
        }
        len <<= 1;
    }
}

fn hann_window(n: usize) -> Vec<f64> {
    let factor = 2.0 * PI / (n as f64);
    (0..n).map(|i| 0.5 * (1.0 - (factor * i as f64).cos())).collect()
}

fn hz_to_slaney_mel(hz: f64) -> f64 {
    let f_sp = 200.0 / 3.0;
    let min_log_hz = 1000.0;
    let min_log_mel = min_log_hz / f_sp;
    let log_step = (6.4f64).ln() / 27.0;
    if hz >= min_log_hz {
        min_log_mel + (hz / min_log_hz).ln() / log_step
    } else {
        hz / f_sp
    }
}

fn slaney_mel_to_hz(mel: f64) -> f64 {
    let f_sp = 200.0 / 3.0;
    let min_log_hz = 1000.0;
    let min_log_mel = min_log_hz / f_sp;
    let log_step = (6.4f64).ln() / 27.0;
    if mel >= min_log_mel {
        min_log_hz * (log_step * (mel - min_log_mel)).exp()
    } else {
        f_sp * mel
    }
}

fn slaney_mel_filterbank(sample_rate: f64, n_fft: usize, n_mels: usize, f_min: f64, f_max: f64) -> Vec<f64> {
    let half_bins = n_fft / 2 + 1;
    let mel_min = hz_to_slaney_mel(f_min);
    let mel_max = hz_to_slaney_mel(f_max);
    let mel_points: Vec<f64> = (0..(n_mels + 2))
        .map(|i| slaney_mel_to_hz(mel_min + (mel_max - mel_min) * i as f64 / (n_mels + 1) as f64))
        .collect();
    let fft_freqs: Vec<f64> = (0..half_bins).map(|k| (k as f64 * sample_rate) / n_fft as f64).collect();
    let mut fb = vec![0.0f64; n_mels * half_bins];
    for m in 0..n_mels {
        let left = mel_points[m];
        let center = mel_points[m + 1];
        let right = mel_points[m + 2];
        let enorm = 2.0 / (right - left).max(1e-9);
        let row = m * half_bins;
        for k in 0..half_bins {
            let hz = fft_freqs[k];
            if hz >= left && hz <= center && center > left {
                fb[row + k] = ((hz - left) / (center - left)) * enorm;
            } else if hz > center && hz <= right && right > center {
                fb[row + k] = ((right - hz) / (right - center)) * enorm;
            }
        }
    }
    fb
}

/// Builds the `Beat This!` log1p(1000 * mag) mel spectrogram `[frames, 128]`.
pub fn compute_beat_mel(mono22050: &[f32]) -> (Vec<f32>, usize, usize) {
    if mono22050.is_empty() {
        return (Vec::new(), 0, BEAT_MEL_COUNT);
    }
    let n_fft = BEAT_FFT_SIZE;
    let half_bins = n_fft / 2 + 1;
    let frames = (mono22050.len() / BEAT_HOP).max(1);
    let hann = hann_window(n_fft);
    let fb = slaney_mel_filterbank(BEAT_SAMPLE_RATE as f64, n_fft, BEAT_MEL_COUNT, 30.0, 11000.0);
    let mut out = vec![0.0f32; frames * BEAT_MEL_COUNT];
    let mut re = vec![0.0f64; n_fft];
    let mut im = vec![0.0f64; n_fft];
    let mut mag = vec![0.0f64; half_bins];
    let pad_half = (n_fft / 2) as i64;
    let src_len = mono22050.len() as i64;

    for f in 0..frames {
        let center = (f * BEAT_HOP) as i64;
        for i in 0..n_fft {
            let src_idx = center - pad_half + i as i64;
            let sample = if src_idx >= 0 && src_idx < src_len {
                mono22050[src_idx as usize] as f64
            } else {
                0.0
            };
            re[i] = sample * hann[i];
            im[i] = 0.0;
        }
        fft_in_place(&mut re, &mut im);
        for k in 0..half_bins {
            mag[k] = (re[k] * re[k] + im[k] * im[k]).sqrt();
        }
        let row_offset = f * BEAT_MEL_COUNT;
        for m in 0..BEAT_MEL_COUNT {
            let fb_row = m * half_bins;
            let mut energy = 0.0f64;
            for k in 0..half_bins {
                let w = fb[fb_row + k];
                if w > 0.0 {
                    energy += w * mag[k];
                }
            }
            out[row_offset + m] = (1.0 + 1000.0 * energy).ln() as f32;
        }
    }
    (out, frames, BEAT_MEL_COUNT)
}

fn upsample_2x_linear(mono22050: &[f32]) -> Vec<f32> {
    if mono22050.is_empty() {
        return Vec::new();
    }
    let mut out = vec![0.0f32; mono22050.len() * 2];
    for i in 0..mono22050.len().saturating_sub(1) {
        let a = mono22050[i];
        let b = mono22050[i + 1];
        out[i * 2] = a;
        out[i * 2 + 1] = (a + b) * 0.5;
    }
    let last = *mono22050.last().unwrap_or(&0.0);
    let n = out.len();
    out[n - 2] = last;
    out[n - 1] = last;
    out
}

/// Builds the open-unmix planar-stereo magnitude STFT tensor `[1, 2, 2049, 960]`.
pub fn compute_vocal_stft(mono22050: &[f32]) -> (Vec<f32>, usize) {
    let mono441 = upsample_2x_linear(mono22050);
    if mono441.is_empty() {
        return (vec![0.0f32; 2 * VOCAL_BINS * VOCAL_FIXED_FRAMES], 0);
    }
    let n_fft = VOCAL_FFT_SIZE;
    let pad_half = (n_fft / 2) as i64;
    let raw_frames = (mono441.len() / VOCAL_HOP).max(1);
    let usable_frames = raw_frames.min(VOCAL_FIXED_FRAMES);
    let hann = hann_window(n_fft);
    let mut re = vec![0.0f64; n_fft];
    let mut im = vec![0.0f64; n_fft];
    let mut tensor = vec![0.0f32; 2 * VOCAL_BINS * VOCAL_FIXED_FRAMES];
    let ch1_offset = VOCAL_BINS * VOCAL_FIXED_FRAMES;
    let src_len = mono441.len() as i64;

    for f in 0..usable_frames {
        let center = (f * VOCAL_HOP) as i64;
        for i in 0..n_fft {
            let src_idx = center - pad_half + i as i64;
            let sample = if src_idx >= 0 && src_idx < src_len {
                mono441[src_idx as usize] as f64
            } else {
                0.0
            };
            re[i] = sample * hann[i];
            im[i] = 0.0;
        }
        fft_in_place(&mut re, &mut im);
        for b in 0..VOCAL_BINS {
            let mag = ((re[b] * re[b] + im[b] * im[b]).sqrt()) as f32;
            let idx0 = b * VOCAL_FIXED_FRAMES + f;
            tensor[idx0] = mag;
            tensor[ch1_offset + idx0] = mag;
        }
    }
    (tensor, usable_frames)
}

/// Detects silent/ambient lead-in (`RMS < -42 dBFS`) in 50 ms chunks up to `max_trim_ms`.
pub fn detect_intro_silence_end_ms(mono22050: &[f32], max_trim_ms: i64) -> i64 {
    if mono22050.is_empty() {
        return 0;
    }
    let frame_samples = ((BEAT_SAMPLE_RATE as f64) * 0.05).round() as usize;
    let max_frames = (mono22050.len() / frame_samples).min((max_trim_ms / 50).max(0) as usize);
    let rms_threshold = 0.008f64;
    for f in 0..max_frames {
        let start = f * frame_samples;
        let mut sum_sq = 0.0f64;
        for i in 0..frame_samples {
            let s = mono22050[start + i] as f64;
            sum_sq += s * s;
        }
        let rms = (sum_sq / frame_samples as f64).sqrt();
        if rms >= rms_threshold {
            return (f * 50) as i64;
        }
    }
    0
}

/// Reduces open-unmix output into a `0..1` per-frame vocal activity curve over 200..4000 Hz.
pub fn reduce_vocal_output_to_curve(mix: &[f32], target: &[f32], usable_frames: usize) -> Vec<f64> {
    let expected = 2 * VOCAL_BINS * VOCAL_FIXED_FRAMES;
    if usable_frames == 0 || mix.len() < expected || target.len() < expected {
        return Vec::new();
    }
    let low_bin = ((200.0 * VOCAL_FFT_SIZE as f64) / VOCAL_SAMPLE_RATE as f64).floor() as usize;
    let high_bin = (((4000.0 * VOCAL_FFT_SIZE as f64) / VOCAL_SAMPLE_RATE as f64).ceil() as usize).min(VOCAL_BINS - 1);
    let ch_stride = VOCAL_BINS * VOCAL_FIXED_FRAMES;
    let mut curve = vec![0.0f64; usable_frames];
    for f in 0..usable_frames {
        let mut sum = 0.0f64;
        let mut count = 0usize;
        for c in 0..2 {
            let c_base = c * ch_stride;
            for b in low_bin..=high_bin {
                let idx = c_base + b * VOCAL_FIXED_FRAMES + f;
                let mix_val = mix[idx];
                if mix_val <= 1e-6 {
                    continue;
                }
                let ratio = ((target[idx] / mix_val) as f64).clamp(0.0, 1.0);
                sum += ratio;
                count += 1;
            }
        }
        curve[f] = if count > 0 { sum / count as f64 } else { 0.0 };
    }
    curve
}

fn median(values: &[f64]) -> f64 {
    if values.is_empty() {
        return 0.0;
    }
    let mut sorted = values.to_vec();
    sorted.sort_by(|a, b| a.partial_cmp(b).unwrap_or(std::cmp::Ordering::Equal));
    sorted[sorted.len() / 2]
}

fn pick_peaks(logits: &[f64]) -> Vec<f64> {
    let half_win = 3usize;
    let mut raw: Vec<usize> = Vec::new();
    for i in 0..logits.len() {
        let v = logits[i];
        if v <= 0.0 {
            continue;
        }
        let mut is_max = true;
        let start = i.saturating_sub(half_win);
        let end = (i + half_win).min(logits.len().saturating_sub(1));
        for n in start..=end {
            if logits[n] > v {
                is_max = false;
                break;
            }
        }
        if is_max {
            raw.push(i);
        }
    }
    let mut collapsed: Vec<f64> = Vec::new();
    let mut i = 0usize;
    while i < raw.len() {
        let mut mean = raw[i] as f64;
        let mut count = 1usize;
        while i + 1 < raw.len() && raw[i + 1] as f64 - mean <= 1.0 {
            i += 1;
            count += 1;
            mean += (raw[i] as f64 - mean) / count as f64;
        }
        let frame = mean.round() as i64;
        let refined = if frame <= 0 || (frame as usize) + 1 >= logits.len() {
            frame as f64
        } else {
            let l = logits[(frame - 1) as usize];
            let c = logits[frame as usize];
            let r = logits[(frame + 1) as usize];
            let denom = l - 2.0 * c + r;
            if denom.abs() <= 1e-9 {
                frame as f64
            } else {
                frame as f64 + (0.5 * (l - r) / denom).clamp(-0.5, 0.5)
            }
        };
        collapsed.push(refined);
        i += 1;
    }
    collapsed
}

fn estimate_tempo(beats_sec: &[f64]) -> f64 {
    if beats_sec.len() < 8 {
        return 0.0;
    }
    let gaps: Vec<f64> = beats_sec.windows(2).map(|w| w[1] - w[0]).collect();
    let rough = median(&gaps);
    if rough <= 0.0 {
        return 0.0;
    }
    let consistent: Vec<f64> = gaps.iter().copied().filter(|g| (g - rough).abs() <= rough * 0.2).collect();
    let interval = median(if consistent.len() >= 4 { &consistent } else { &gaps });
    if interval <= 0.0 {
        return 0.0;
    }
    let bpm = 60.0 / interval;
    if (40.0..=220.0).contains(&bpm) {
        bpm
    } else {
        0.0
    }
}

fn compute_grid_confidence(beats_sec: &[f64], peak_logits: &[f64]) -> f64 {
    if beats_sec.len() < 8 {
        return 0.0;
    }
    let gaps: Vec<f64> = beats_sec.windows(2).map(|w| w[1] - w[0]).collect();
    let interval = median(&gaps);
    if interval <= 0.0 {
        return 0.0;
    }
    let regular_count = gaps.iter().filter(|g| (*g - interval).abs() <= interval * 0.1).count();
    let regularity = regular_count as f64 / gaps.len() as f64;
    let med_peak = median(peak_logits);
    let strength = 1.0 / (1.0 + (-(med_peak - 0.5)).exp());
    (0.35 + 0.4 * regularity + 0.25 * strength).clamp(0.0, 0.95)
}

/// Extracts beats, snapped downbeats, BPM and regularity confidence from logits.
pub fn extract_grid_from_logits(beat_logits: &[f64], downbeat_logits: &[f64], window_offset_ms: i64) -> BeatGrid {
    let fps = BEAT_FRAME_RATE;
    let beat_frames = pick_peaks(beat_logits);
    if beat_frames.len() < 8 {
        return BeatGrid::default();
    }
    let beats_sec: Vec<f64> = beat_frames.iter().map(|f| f / fps).collect();
    let bpm = estimate_tempo(&beats_sec);
    if bpm <= 0.0 {
        return BeatGrid::default();
    }
    let beats_ms: Vec<i64> = beats_sec
        .iter()
        .map(|sec| window_offset_ms + (sec * 1000.0).round() as i64)
        .collect();
    let raw_downbeats: Vec<i64> = pick_peaks(downbeat_logits)
        .iter()
        .map(|f| window_offset_ms + ((f / fps) * 1000.0).round() as i64)
        .collect();
    let mut snapped: Vec<i64> = Vec::new();
    for db_ms in raw_downbeats {
        let mut best_beat = beats_ms[0];
        let mut best_dist = (best_beat - db_ms).abs();
        for &b in &beats_ms {
            let d = (b - db_ms).abs();
            if d < best_dist {
                best_dist = d;
                best_beat = b;
            }
        }
        if !snapped.contains(&best_beat) {
            snapped.push(best_beat);
        }
    }
    snapped.sort_unstable();
    let peak_strengths: Vec<f64> = beat_frames
        .iter()
        .map(|f| {
            let idx = (f.round() as i64).clamp(0, logits_len(beat_logits)) as usize;
            beat_logits[idx.min(beat_logits.len().saturating_sub(1))]
        })
        .collect();
    let confidence = compute_grid_confidence(&beats_sec, &peak_strengths);
    BeatGrid {
        beats_ms,
        downbeats_ms: snapped,
        bpm,
        confidence,
    }
}

fn logits_len(logits: &[f64]) -> i64 {
    logits.len().saturating_sub(1) as i64
}

#[derive(Serialize, Deserialize, Clone, Debug)]
#[serde(rename_all = "camelCase")]
pub struct SolsticePlan {
    pub mode: String, // "beatLock" | "phaseMix" | "smoothFade"
    pub used_solstice_ai: bool,
    pub fallback_code: Option<String>,
    pub overlap_duration_ms: i64,
    pub trigger_position_ms: i64,
    pub entry_position_ms: i64,
    pub start_offset_before_end_ms: i64,
    pub target_speed_ratio: f64,
    pub bpm_a: Option<f64>,
    pub bpm_b: Option<f64>,
    pub harmonic_ratio: Option<f64>,
    pub compact_badge_label: String,
    pub status_label: String,
    pub reason: String,
}

fn smooth_fade_plan(dur_a_ms: i64, fallback_secs: i64, code: &str) -> SolsticePlan {
    let secs = fallback_secs.clamp(1, 15);
    let overlap_ms = secs * 1000;
    let trigger = (dur_a_ms - overlap_ms).max(0);
    SolsticePlan {
        mode: "smoothFade".into(),
        used_solstice_ai: false,
        fallback_code: Some(code.into()),
        overlap_duration_ms: overlap_ms,
        trigger_position_ms: trigger,
        entry_position_ms: 0,
        start_offset_before_end_ms: overlap_ms,
        target_speed_ratio: 1.0,
        bpm_a: None,
        bpm_b: None,
        harmonic_ratio: None,
        compact_badge_label: format!("Smooth Fade · {}s", secs),
        status_label: "SOLSTICE · SMOOTH FADE".into(),
        reason: code.into(),
    }
}

fn window_vocal_mean(mask: &[f64], window_start_ms: i64, frame_rate_hz: f64, start_ms: i64, end_ms: i64) -> f64 {
    if mask.is_empty() || frame_rate_hz <= 0.0 || end_ms <= start_ms {
        return 0.0;
    }
    let max_idx = (mask.len() - 1) as i64;
    let start_frame = ((((start_ms - window_start_ms) as f64) / 1000.0) * frame_rate_hz).floor() as i64;
    let start_frame = start_frame.clamp(0, max_idx);
    let end_raw = ((((end_ms - window_start_ms) as f64) / 1000.0) * frame_rate_hz).ceil() as i64;
    let end_frame = end_raw.clamp(start_frame + 1, mask.len() as i64);
    let mut sum = 0.0f64;
    for i in start_frame..end_frame {
        sum += mask[i as usize];
    }
    sum / (end_frame - start_frame).max(1) as f64
}

#[allow(clippy::too_many_arguments)]
fn window_simultaneous_vocal_clash(
    mask_a: &[f64],
    start_a_ms: i64,
    fps_a: f64,
    exit_ms: i64,
    mask_b: &[f64],
    fps_b: f64,
    entry_ms: i64,
    overlap_ms: i64,
) -> f64 {
    if mask_a.is_empty() || mask_b.is_empty() || overlap_ms <= 0 {
        return 0.0;
    }
    let steps = 16usize;
    let mut clash = 0.0f64;
    for s in 0..steps {
        let offset_ms = ((s as f64 + 0.5) / steps as f64) * overlap_ms as f64;
        let t_a_ms = exit_ms as f64 + offset_ms;
        let t_b_ms = entry_ms as f64 + offset_ms;
        let idx_a = ((((t_a_ms - start_a_ms as f64) / 1000.0) * fps_a).round() as i64)
            .clamp(0, mask_a.len() as i64 - 1) as usize;
        let idx_b = (((t_b_ms / 1000.0) * fps_b).round() as i64)
            .clamp(0, mask_b.len() as i64 - 1) as usize;
        let a = mask_a[idx_a];
        let b = mask_b[idx_b];
        if a > VOCAL_ACTIVITY_THRESHOLD && b > VOCAL_ACTIVITY_THRESHOLD {
            clash += a * b;
        }
    }
    clash / steps as f64
}

/// Plans a downbeat-aligned, vocal-avoiding transition or steps down to Smooth Fade.
pub fn plan_solstice(
    profile_a: Option<&SolsticeTrackProfile>,
    profile_b: Option<&SolsticeTrackProfile>,
    duration_a_ms: i64,
    duration_b_ms: i64,
    fallback_crossfade_secs: i64,
) -> SolsticePlan {
    if duration_a_ms < MIN_TRACK_DURATION_MS || duration_b_ms < MIN_TRACK_DURATION_MS {
        return smooth_fade_plan(duration_a_ms, fallback_crossfade_secs, "TOO_SHORT");
    }
    let (prof_a, prof_b) = match (profile_a, profile_b) {
        (Some(a), Some(b)) => (a, b),
        _ => return smooth_fade_plan(duration_a_ms, fallback_crossfade_secs, "NO_PROFILE"),
    };
    if prof_a.beat_confidence < MIN_BEAT_CONFIDENCE
        || prof_b.beat_confidence < MIN_BEAT_CONFIDENCE
        || prof_a.bpm <= 0.0
        || prof_b.bpm <= 0.0
    {
        return smooth_fade_plan(duration_a_ms, fallback_crossfade_secs, "LOW_CONF");
    }

    // Harmonic BPM ratio matching across 1.0x, 0.5x, 2.0x bounded to [0.92, 1.10].
    let mut best_harmonic = 1.0f64;
    let mut best_rate_nudge: Option<f64> = None;
    let mut best_distance = f64::INFINITY;
    for mult in [1.0f64, 0.5, 2.0] {
        let effective_b = prof_b.bpm * mult;
        if effective_b <= 0.0 {
            continue;
        }
        let ratio = prof_a.bpm / effective_b;
        if (MIN_TEMPO_MATCH_RATIO..=MAX_TEMPO_MATCH_RATIO).contains(&ratio) {
            let dist = (ratio - 1.0).abs();
            if dist < best_distance {
                best_distance = dist;
                best_harmonic = mult;
                best_rate_nudge = Some(ratio.clamp(MIN_TEMPO_MATCH_RATIO, MAX_TEMPO_MATCH_RATIO));
            }
        }
    }

    let has_beat_lock = best_rate_nudge.is_some();
    let beat_ms = (60000.0 / prof_a.bpm).clamp(280.0, 1400.0);
    let overlap_ms: i64 = if has_beat_lock {
        let raw = (beat_ms * 8.0).round() as i64;
        if raw < 4500 {
            ((beat_ms * 16.0).round() as i64).clamp(4500, 12000)
        } else {
            raw.clamp(4500, 12000)
        }
    } else {
        ((beat_ms * 8.0).round() as i64).clamp(5500, 8000)
    };

    let min_exit_ms = (duration_a_ms - 28000).max(0);
    let max_exit_ms = duration_a_ms - overlap_ms.max(4000);
    if max_exit_ms <= min_exit_ms {
        return smooth_fade_plan(duration_a_ms, fallback_crossfade_secs, "TOO_SHORT");
    }

    let mut exit_candidates: Vec<i64> = prof_a
        .tail_downbeats_ms
        .iter()
        .copied()
        .filter(|ms| *ms >= min_exit_ms && *ms <= max_exit_ms)
        .collect();
    if exit_candidates.is_empty() {
        exit_candidates = prof_a
            .tail_beats_ms
            .iter()
            .copied()
            .filter(|ms| *ms >= min_exit_ms && *ms <= max_exit_ms)
            .collect();
    }
    if exit_candidates.is_empty() {
        exit_candidates.push(max_exit_ms);
    }

    let min_musical_entry_ms = prof_b.head_silence_end_ms.clamp(0, 12000);
    let mut entry_candidates: Vec<i64> = prof_b
        .head_beats_ms
        .iter()
        .copied()
        .filter(|ms| *ms >= min_musical_entry_ms && *ms <= 18000)
        .collect();
    if entry_candidates.is_empty() {
        entry_candidates = prof_b
            .head_beats_ms
            .iter()
            .copied()
            .filter(|ms| *ms >= 0 && *ms <= 18000)
            .collect();
    }
    if entry_candidates.is_empty() {
        entry_candidates.push(min_musical_entry_ms);
    }

    let mut chosen_exit = exit_candidates[0];
    let mut chosen_entry = entry_candidates[0];
    let mut best_score = f64::INFINITY;
    let mut best_vocal_a = 0.0f64;
    let mut best_vocal_b = 0.0f64;

    for &exit_ms in &exit_candidates {
        let vocal_a = window_vocal_mean(
            &prof_a.tail_vocal_mask,
            prof_a.tail_vocal_start_ms,
            prof_a.tail_frame_rate_hz,
            exit_ms,
            exit_ms + overlap_ms,
        );
        let late_penalty = (exit_ms - min_exit_ms) as f64 / 28000.0 * 0.08;
        let exit_vocal_penalty = if vocal_a > VOCAL_ACTIVITY_THRESHOLD {
            (vocal_a - VOCAL_ACTIVITY_THRESHOLD) * 3.0
        } else {
            0.0
        };
        for &entry_ms in &entry_candidates {
            let vocal_b = window_vocal_mean(
                &prof_b.head_vocal_mask,
                0,
                prof_b.head_frame_rate_hz,
                entry_ms,
                entry_ms + overlap_ms,
            );
            let entry_vocal_penalty = if vocal_b > VOCAL_ACTIVITY_THRESHOLD {
                (vocal_b - VOCAL_ACTIVITY_THRESHOLD) * 2.6
            } else {
                0.0
            };
            let clash = window_simultaneous_vocal_clash(
                &prof_a.tail_vocal_mask,
                prof_a.tail_vocal_start_ms,
                prof_a.tail_frame_rate_hz,
                exit_ms,
                &prof_b.head_vocal_mask,
                prof_b.head_frame_rate_hz,
                entry_ms,
                overlap_ms,
            ) * 4.5;
            let deep_intro_offset = (entry_ms - min_musical_entry_ms).max(0);
            let deep_intro_penalty = (deep_intro_offset as f64 / 18000.0) * 0.14;
            let total = vocal_a + vocal_b + exit_vocal_penalty + entry_vocal_penalty + clash + late_penalty + deep_intro_penalty;
            if total < best_score {
                best_score = total;
                chosen_exit = exit_ms;
                chosen_entry = entry_ms;
                best_vocal_a = vocal_a;
                best_vocal_b = vocal_b;
            }
        }
    }
    let _ = (best_vocal_a, best_vocal_b);

    let start_offset_before_end_ms = (duration_a_ms - chosen_exit).clamp(overlap_ms, 28000);
    let trigger_position_ms = (duration_a_ms - start_offset_before_end_ms).max(0);
    let overlap_sec = ((overlap_ms as f64) / 1000.0).round() as i64;
    let (mode, status, badge) = if has_beat_lock {
        (
            "beatLock",
            "SOLSTICE · BEAT LOCK",
            format!("{} → {} BPM · {}s", prof_a.bpm.round() as i64, prof_b.bpm.round() as i64, overlap_sec),
        )
    } else {
        ("phaseMix", "SOLSTICE · PHASE MIX", format!("Phase Mix · {}s", overlap_sec))
    };

    SolsticePlan {
        mode: mode.into(),
        used_solstice_ai: true,
        fallback_code: None,
        overlap_duration_ms: overlap_ms,
        trigger_position_ms,
        entry_position_ms: chosen_entry.clamp(0, 18000),
        start_offset_before_end_ms,
        target_speed_ratio: best_rate_nudge.unwrap_or(1.0),
        bpm_a: Some(prof_a.bpm),
        bpm_b: Some(prof_b.bpm),
        harmonic_ratio: Some(best_harmonic),
        compact_badge_label: badge,
        status_label: status.into(),
        reason: if has_beat_lock { "solsticeBeatVocalAligned".into() } else { "solsticeVocalPhaseMix".into() },
    }
}

pub fn is_spoken_word_eligible_text(title: &str, album: &str, artist: &str) -> bool {
    let haystack = format!("{} {} {}", title, album, artist).to_lowercase();
    let tokens = [
        "podcast",
        "audiobook",
        "spoken word",
        "interview",
        "monologue",
        "lecture",
        "radio show",
    ];
    if tokens.iter().any(|t| haystack.contains(t)) {
        return true;
    }
    // "episode <number>"
    if let Some(idx) = haystack.find("episode") {
        let rest = haystack[idx + "episode".len()..].trim_start();
        if rest.chars().next().map(|c| c.is_ascii_digit()).unwrap_or(false) {
            return true;
        }
    }
    false
}

#[cfg(test)]
mod tests {
    use super::*;

    fn make_profile(
        id: &str,
        bpm: f64,
        confidence: f64,
        duration_ms: i64,
        is_tail: bool,
    ) -> SolsticeTrackProfile {
        let beat_step = 60_000.0 / bpm.max(1.0);
        let mut beats = Vec::new();
        let mut downbeats = Vec::new();
        let mut t = if is_tail { 30_000.0 } else { 0.0 };
        let limit = if is_tail { duration_ms as f64 } else { 20_000.0 };
        let mut i = 0;
        while t < limit {
            beats.push(t.round() as i64);
            if i % 4 == 0 {
                downbeats.push(t.round() as i64);
            }
            t += beat_step;
            i += 1;
        }
        let mask = vec![0.0f64; 100];
        SolsticeTrackProfile {
            track_id: id.into(),
            duration_ms,
            bpm,
            beat_confidence: confidence,
            tail_beats_ms: if is_tail { beats.clone() } else { Vec::new() },
            tail_downbeats_ms: if is_tail { downbeats.clone() } else { Vec::new() },
            tail_vocal_mask: if is_tail { mask.clone() } else { Vec::new() },
            head_beats_ms: if is_tail { Vec::new() } else { beats },
            head_downbeats_ms: if is_tail { Vec::new() } else { downbeats },
            head_vocal_mask: if is_tail { Vec::new() } else { mask },
            analyzed_at_ms: 0,
            tail_window_start_ms: 0,
            tail_vocal_start_ms: if is_tail { 0 } else { 0 },
            head_silence_end_ms: 0,
            tail_frame_rate_hz: VOCAL_FRAME_RATE,
            head_frame_rate_hz: VOCAL_FRAME_RATE,
            is_partial: false,
        }
    }

    #[test]
    fn beat_lock_matches_close_bpm_within_safe_rate_bounds() {
        let a = make_profile("a", 120.0, 0.9, 200_000, true);
        let b = make_profile("b", 124.0, 0.9, 200_000, false);
        let plan = plan_solstice(Some(&a), Some(&b), 200_000, 200_000, 5);
        assert_eq!(plan.mode, "beatLock");
        assert!(plan.used_solstice_ai);
        assert_eq!(plan.status_label, "SOLSTICE · BEAT LOCK");
        assert!(plan.target_speed_ratio >= MIN_TEMPO_MATCH_RATIO);
        assert!(plan.target_speed_ratio <= MAX_TEMPO_MATCH_RATIO);
        assert!(plan.target_speed_ratio >= 0.96 && plan.target_speed_ratio <= 0.98);
        assert!(plan.trigger_position_ms > 0);
        assert!(plan.trigger_position_ms < 200_000);
        assert!(plan.overlap_duration_ms >= 4500 && plan.overlap_duration_ms <= 12_000);
        assert!(plan.compact_badge_label.contains("BPM"));
    }

    #[test]
    fn beat_lock_supports_half_and_double_time_matches() {
        let a = make_profile("a", 120.0, 0.9, 200_000, true);
        let b = make_profile("b", 240.0, 0.9, 200_000, false);
        let plan = plan_solstice(Some(&a), Some(&b), 200_000, 200_000, 5);
        assert_eq!(plan.mode, "beatLock");
        assert_eq!(plan.harmonic_ratio, Some(0.5));
        assert!((plan.target_speed_ratio - 1.0).abs() < 0.001);
    }

    #[test]
    fn incompatible_bpm_steps_to_phase_mix_without_tempo_warp() {
        let a = make_profile("a", 120.0, 0.9, 200_000, true);
        let b = make_profile("b", 100.0, 0.9, 200_000, false);
        let plan = plan_solstice(Some(&a), Some(&b), 200_000, 200_000, 5);
        assert_eq!(plan.mode, "phaseMix");
        assert_eq!(plan.status_label, "SOLSTICE · PHASE MIX");
        assert!((plan.target_speed_ratio - 1.0).abs() < 0.0001);
        assert!(plan.compact_badge_label.starts_with("Phase Mix"));
        assert!(plan.overlap_duration_ms >= 5500 && plan.overlap_duration_ms <= 8000);
    }

    #[test]
    fn short_tracks_and_low_confidence_step_to_smooth_fade() {
        let a = make_profile("a", 120.0, 0.9, 30_000, true);
        let b = make_profile("b", 120.0, 0.9, 200_000, false);
        let short = plan_solstice(Some(&a), Some(&b), 30_000, 200_000, 5);
        assert_eq!(short.mode, "smoothFade");
        assert!(!short.used_solstice_ai);
        assert_eq!(short.fallback_code.as_deref(), Some("TOO_SHORT"));

        let low_a = make_profile("a", 120.0, 0.3, 200_000, true);
        let low_b = make_profile("b", 120.0, 0.9, 200_000, false);
        let low = plan_solstice(Some(&low_a), Some(&low_b), 200_000, 200_000, 5);
        assert_eq!(low.mode, "smoothFade");
        assert_eq!(low.fallback_code.as_deref(), Some("LOW_CONF"));
    }

    #[test]
    fn spoken_word_text_is_detected() {
        assert!(is_spoken_word_eligible_text("Daily News Podcast", "", "Host"));
        assert!(is_spoken_word_eligible_text("Show Episode 12", "", "Host"));
        assert!(!is_spoken_word_eligible_text("Starboy", "Starboy", "The Weeknd"));
    }
}
