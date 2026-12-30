//! Pure-Rust 30-second audio window decoder for Solstice (no external FFmpeg).
//! - `symphonia` 0.6 handles MP3, AAC/M4A/ISO-MP4, ALAC, FLAC, Ogg Vorbis, WAV/PCM and MKV/WebM containers.
//! - `symphonia-opus` (pure-Rust Opus) adds WebM/MKV & Ogg Opus decoding with zero native libs or C toolchain.

use std::fs::File;
use std::io::ErrorKind;
use std::path::Path;
use symphonia::core::codecs::audio::AudioDecoderOptions;
use symphonia::core::codecs::registry::CodecRegistry;
use symphonia::core::common::Tier;
use symphonia::core::errors::Error as SymError;
use symphonia::core::formats::probe::Hint;
use symphonia::core::formats::{FormatOptions, SeekMode, SeekTo, TrackType};
use symphonia::core::io::MediaSourceStream;
use symphonia::core::meta::MetadataOptions;
use symphonia::core::units::Time;
use symphonia_opus::OpusDecoder;

fn build_codec_registry() -> CodecRegistry {
    let mut registry = CodecRegistry::new();
    symphonia::default::register_enabled_codecs(&mut registry);
    registry.register_audio_decoder_at_tier::<OpusDecoder>(Tier::Fallback);
    registry
}

fn resample_linear_mono(input: &[f32], src_rate: u32, dst_rate: u32) -> Vec<f32> {
    if input.is_empty() || src_rate == 0 {
        return Vec::new();
    }
    if src_rate == dst_rate {
        return input.to_vec();
    }
    let ratio = dst_rate as f64 / src_rate as f64;
    let out_len = ((input.len() as f64) * ratio).floor() as usize;
    let mut out = Vec::with_capacity(out_len);
    for i in 0..out_len {
        let src_pos = i as f64 / ratio;
        let idx = src_pos.floor() as usize;
        let frac = (src_pos - idx as f64) as f32;
        let a = input.get(idx).copied().unwrap_or(0.0);
        let b = input.get(idx + 1).copied().unwrap_or(a);
        out.push(a + (b - a) * frac);
    }
    out
}

/// Decodes a bounded PCM window `[start_ms, start_ms + duration_ms)` from `path`
/// into mono f32 samples at `target_rate`. Returns `DECODE_ERR` on failure.
pub fn decode_pcm_window(path: &Path, start_ms: i64, duration_ms: i64, target_rate: u32) -> Result<Vec<f32>, String> {
    if duration_ms <= 0 || target_rate == 0 {
        return Ok(Vec::new());
    }
    let ext = path.extension().and_then(|e| e.to_str()).unwrap_or("").to_lowercase();
    let file = File::open(path).map_err(|_| "DECODE_ERR(open)".to_string())?;
    let mss = MediaSourceStream::new(Box::new(file), Default::default());
    let mut hint = Hint::new();
    if !ext.is_empty() {
        hint.with_extension(&ext);
    }
    let mut format = symphonia::default::get_probe()
        .probe(&hint, mss, FormatOptions::default(), MetadataOptions::default())
        .map_err(|_| "DECODE_ERR(probe)".to_string())?;
    let track = format
        .default_track(TrackType::Audio)
        .ok_or_else(|| "DECODE_ERR(no_track)".to_string())?;
    let track_id = track.id;
    let codec_params = track
        .codec_params
        .as_ref()
        .and_then(|p| p.audio())
        .cloned()
        .ok_or_else(|| "DECODE_ERR(params)".to_string())?;
    let codecs = build_codec_registry();
    let mut decoder = codecs
        .make_audio_decoder(&codec_params, &AudioDecoderOptions::default())
        .map_err(|_| "DECODE_ERR(codec)".to_string())?;

    let mut skip_source_frames: usize = 0;
    if start_ms > 0 {
        let seek_ok = Time::try_from_secs_f64(start_ms as f64 / 1000.0)
            .map(|time| {
                format
                    .seek(
                        SeekMode::Coarse,
                        SeekTo::Time {
                            time,
                            track_id: Some(track_id),
                        },
                    )
                    .is_ok()
            })
            .unwrap_or(false);
        if !seek_ok {
            // Fallback: decode sequentially and drop leading samples.
            let fallback_rate = codec_params.sample_rate.unwrap_or(target_rate).max(1);
            skip_source_frames = ((start_ms as f64 / 1000.0) * fallback_rate as f64).round() as usize;
        }
    }

    let target_samples = ((duration_ms as f64 / 1000.0) * target_rate as f64).ceil() as usize;
    let mut source_rate: u32 = codec_params.sample_rate.unwrap_or(target_rate).max(1);
    let mut source_mono: Vec<f32> = Vec::new();
    let mut decoded_frames_total: usize = 0;
    let mut packet_errors: usize = 0;

    loop {
        let packet = match format.next_packet() {
            Ok(Some(p)) => p,
            Ok(None) => break,
            Err(SymError::IoError(ref e)) if e.kind() == ErrorKind::UnexpectedEof => break,
            Err(SymError::IoError(_)) => break,
            Err(_) => break,
        };
        if packet.track_id != track_id {
            continue;
        }
        let decoded = match decoder.decode(&packet) {
            Ok(d) => d,
            Err(SymError::DecodeError(_)) => {
                packet_errors += 1;
                if packet_errors > 8 {
                    break;
                }
                continue;
            }
            Err(SymError::IoError(ref e)) if e.kind() == ErrorKind::UnexpectedEof => break,
            Err(_) => continue,
        };
        let spec = decoded.spec();
        source_rate = spec.rate().max(1);
        let channels = spec.channels().count().max(1);
        let frames = decoded.frames();
        if frames == 0 {
            continue;
        }
        let mut interleaved: Vec<f32> = Vec::new();
        decoded.copy_to_vec_interleaved::<f32>(&mut interleaved);
        let start_frame = if skip_source_frames > decoded_frames_total {
            let remaining_skip = skip_source_frames - decoded_frames_total;
            if remaining_skip >= frames {
                decoded_frames_total += frames;
                continue;
            }
            remaining_skip
        } else {
            0
        };
        decoded_frames_total += frames;
        source_mono.reserve(frames - start_frame);
        for f in start_frame..frames {
            let base = f * channels;
            let mut sum = 0.0f32;
            for c in 0..channels {
                sum += interleaved.get(base + c).copied().unwrap_or(0.0);
            }
            source_mono.push(sum / channels as f32);
        }
        // Stop once we have enough source samples for the requested output window.
        let needed_source = ((target_samples as f64) * (source_rate as f64) / (target_rate as f64)).ceil() as usize + 2048;
        if source_mono.len() >= needed_source {
            break;
        }
    }

    if source_mono.is_empty() {
        return Err("DECODE_ERR(empty)".to_string());
    }
    let mut resampled = resample_linear_mono(&source_mono, source_rate, target_rate);
    if resampled.len() > target_samples {
        resampled.truncate(target_samples);
    }
    if resampled.len() < 256 {
        return Err("DECODE_ERR(short_window)".to_string());
    }
    Ok(resampled)
}
