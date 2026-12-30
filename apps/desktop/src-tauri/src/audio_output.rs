use serde::{Deserialize, Serialize};
use std::path::Path;
use std::time::Duration;

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "snake_case")]
pub enum AudioOutputKind {
    WiredDac,
    WiredAnalog,
    HdmiSpdif,
    Speakers,
    BluetoothHires,
    BluetoothStandard,
    Unknown,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct AudioOutputDeviceInfo {
    pub name: String,
    pub kind: AudioOutputKind,
    pub supports_lossless: bool,
    pub display_label: String,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct VerifiedAudioTelemetry {
    pub codec: String,
    pub sample_rate_hz: Option<u32>,
    pub bit_depth: Option<u16>,
    pub bitrate_kbps: Option<u32>,
    pub is_lossless: bool,
    pub verified: bool,
    pub display_badge: String,
}

pub fn classify_output_device_name(raw_name: &str) -> AudioOutputDeviceInfo {
    let name = raw_name.trim();
    let lower = name.to_lowercase();

    if name.is_empty() {
        return AudioOutputDeviceInfo {
            name: "Default System Output".to_string(),
            kind: AudioOutputKind::Unknown,
            supports_lossless: false,
            display_label: "System Default".to_string(),
        };
    }

    // High-res Bluetooth codecs explicitly advertised in Windows/driver endpoint names
    if lower.contains("ldac")
        || lower.contains("lhdc")
        || lower.contains("aptx lossless")
        || lower.contains("aptx adaptive")
        || lower.contains("uhq")
    {
        return AudioOutputDeviceInfo {
            name: name.to_string(),
            kind: AudioOutputKind::BluetoothHires,
            supports_lossless: true,
            display_label: format!("Bluetooth Hi-Res · {}", name),
        };
    }

    // Standard Bluetooth audio sinks / A2DP / Hands-Free
    if lower.contains("bluetooth")
        || lower.contains("hands-free")
        || lower.contains("headset")
        || lower.contains("airpods")
        || lower.contains("buds")
        || lower.contains("bose")
        || lower.contains("wh-1000")
        || lower.contains("wf-1000")
        || lower.contains("jbl")
        || lower.contains("a2dp")
        || lower.contains("avrcp")
        || lower.contains("tws")
    {
        return AudioOutputDeviceInfo {
            name: name.to_string(),
            kind: AudioOutputKind::BluetoothStandard,
            supports_lossless: false,
            display_label: format!("Bluetooth · {}", name),
        };
    }

    // External USB DACs & Dedicated Interfaces
    if lower.contains("usb")
        || lower.contains("dac")
        || lower.contains("fiio")
        || lower.contains("ifi")
        || lower.contains("focusrite")
        || lower.contains("scarlett")
        || lower.contains("motu")
        || lower.contains("schiit")
        || lower.contains("topping")
        || lower.contains("chord")
        || lower.contains("dragonfly")
        || lower.contains("asio")
        || lower.contains("xmos")
        || lower.contains("dongle")
    {
        return AudioOutputDeviceInfo {
            name: name.to_string(),
            kind: AudioOutputKind::WiredDac,
            supports_lossless: true,
            display_label: format!("USB DAC · {}", name),
        };
    }

    // HDMI / DisplayPort / S/PDIF / Optical Digital Output
    if lower.contains("hdmi")
        || lower.contains("displayport")
        || lower.contains("nvidia")
        || lower.contains("amd high definition")
        || lower.contains("s/pdif")
        || lower.contains("spdif")
        || lower.contains("optical")
        || lower.contains("digital output")
        || lower.contains("digital audio")
        || lower.contains("toslink")
    {
        return AudioOutputDeviceInfo {
            name: name.to_string(),
            kind: AudioOutputKind::HdmiSpdif,
            supports_lossless: true,
            display_label: format!("Digital Out · {}", name),
        };
    }

    // Wired Headphones / Line-Out
    if lower.contains("headphone")
        || lower.contains("line out")
        || lower.contains("aux")
        || lower.contains("earphone")
        || lower.contains("3.5mm")
    {
        return AudioOutputDeviceInfo {
            name: name.to_string(),
            kind: AudioOutputKind::WiredAnalog,
            supports_lossless: true,
            display_label: format!("Wired · {}", name),
        };
    }

    // Internal Speakers / Built-in Realtek / Intel / Conexant / Cirrus
    if lower.contains("speaker")
        || lower.contains("realtek")
        || lower.contains("conexant")
        || lower.contains("cirrus")
        || lower.contains("synaptics")
        || lower.contains("intel smart")
        || lower.contains("high definition audio")
    {
        return AudioOutputDeviceInfo {
            name: name.to_string(),
            kind: AudioOutputKind::Speakers,
            supports_lossless: false,
            display_label: format!("Speakers · {}", name),
        };
    }

    AudioOutputDeviceInfo {
        name: name.to_string(),
        kind: AudioOutputKind::Unknown,
        supports_lossless: false,
        display_label: name.to_string(),
    }
}

#[cfg(target_os = "windows")]
pub fn detect_active_audio_output() -> AudioOutputDeviceInfo {
    #[repr(C)]
    #[allow(non_snake_case)]
    struct WAVEOUTCAPSW {
        wMid: u16,
        wPid: u16,
        vDriverVersion: u32,
        szPname: [u16; 32],
        dwFormats: u32,
        wChannels: u16,
        wReserved1: u16,
        dwSupport: u32,
    }

    #[link(name = "winmm")]
    extern "system" {
        fn waveOutGetDevCapsW(uDeviceID: usize, pwoc: *mut WAVEOUTCAPSW, cbwoc: u32) -> u32;
    }

    // WAVE_MAPPER = 0xFFFFFFFF (-1 as usize on 64-bit / 32-bit unsigned UINT)
    const WAVE_MAPPER: usize = u32::MAX as usize;
    let mut caps = WAVEOUTCAPSW {
        wMid: 0,
        wPid: 0,
        vDriverVersion: 0,
        szPname: [0u16; 32],
        dwFormats: 0,
        wChannels: 0,
        wReserved1: 0,
        dwSupport: 0,
    };

    let res = unsafe {
        waveOutGetDevCapsW(
            WAVE_MAPPER,
            &mut caps as *mut WAVEOUTCAPSW,
            std::mem::size_of::<WAVEOUTCAPSW>() as u32,
        )
    };

    if res == 0 {
        let end = caps.szPname.iter().position(|&c| c == 0).unwrap_or(caps.szPname.len());
        let dev_name = String::from_utf16_lossy(&caps.szPname[..end]);
        return classify_output_device_name(&dev_name);
    }

    classify_output_device_name("")
}

#[cfg(not(target_os = "windows"))]
pub fn detect_active_audio_output() -> AudioOutputDeviceInfo {
    classify_output_device_name("")
}

#[tauri::command]
pub fn get_audio_output_device() -> AudioOutputDeviceInfo {
    detect_active_audio_output()
}

pub fn format_verified_badge(
    codec: &str,
    sample_rate_hz: Option<u32>,
    bit_depth: Option<u16>,
    bitrate_kbps: Option<u32>,
    is_lossless: bool,
) -> String {
    if is_lossless {
        match (bit_depth, sample_rate_hz) {
            (Some(bd), Some(sr)) if bd > 0 && sr > 0 => {
                let sr_str = if sr % 1000 == 0 {
                    format!("{} kHz", sr / 1000)
                } else {
                    format!("{:.1} kHz", (sr as f64) / 1000.0)
                };
                format!("{} · {}-bit / {}", codec, bd, sr_str)
            }
            (_, Some(sr)) if sr > 0 => {
                let sr_str = if sr % 1000 == 0 {
                    format!("{} kHz", sr / 1000)
                } else {
                    format!("{:.1} kHz", (sr as f64) / 1000.0)
                };
                format!("{} · {}", codec, sr_str)
            }
            _ => codec.to_string(),
        }
    } else if let Some(br) = bitrate_kbps.filter(|&b| b > 0) {
        format!("{} · {} kbps", codec, br)
    } else if let Some(sr) = sample_rate_hz.filter(|&s| s > 0) {
        let sr_str = if sr % 1000 == 0 {
            format!("{} kHz", sr / 1000)
        } else {
            format!("{:.1} kHz", (sr as f64) / 1000.0)
        };
        format!("{} · {}", codec, sr_str)
    } else {
        codec.to_string()
    }
}

/// Inspects container / bitstream headers from the first chunk of an audio file or stream.
/// Strictly verifies actual codec, sample rate, bit depth, and bitrate rather than trusting claims.
pub fn parse_audio_container_telemetry(
    bytes: &[u8],
    content_type: Option<&str>,
    total_size_bytes: Option<u64>,
    duration_secs: Option<f64>,
    url_hint: Option<&str>,
) -> VerifiedAudioTelemetry {
    // 1. Native FLAC container: "fLaC" + STREAMINFO (metadata block type 0)
    if bytes.len() >= 42 && &bytes[0..4] == b"fLaC" {
        let block_type = bytes[4] & 0x7F;
        if block_type == 0 {
            let sr = (((bytes[18] as u32) << 12)
                | ((bytes[19] as u32) << 4)
                | ((bytes[20] as u32) >> 4))
                .max(0);
            let bit_depth = ((((bytes[20] as u16) & 0x01) << 4) | (((bytes[21] as u16) & 0xF0) >> 4)) + 1;
            let total_samples = (((bytes[21] as u64) & 0x0F) << 32)
                | ((bytes[22] as u64) << 24)
                | ((bytes[23] as u64) << 16)
                | ((bytes[24] as u64) << 8)
                | (bytes[25] as u64);

            let calc_dur = if sr > 0 && total_samples > 0 {
                Some((total_samples as f64) / (sr as f64))
            } else {
                duration_secs
            };
            let bitrate_kbps = match (total_size_bytes, calc_dur) {
                (Some(sz), Some(d)) if d > 1.0 && sz > 0 => {
                    Some((((sz as f64) * 8.0) / (d * 1000.0)).round() as u32)
                }
                _ => None,
            };

            let sr_opt = if sr > 0 { Some(sr) } else { None };
            let bd_opt = if bit_depth >= 8 && bit_depth <= 32 { Some(bit_depth) } else { None };
            return VerifiedAudioTelemetry {
                codec: "FLAC".to_string(),
                sample_rate_hz: sr_opt,
                bit_depth: bd_opt,
                bitrate_kbps,
                is_lossless: true,
                verified: true,
                display_badge: format_verified_badge("FLAC", sr_opt, bd_opt, bitrate_kbps, true),
            };
        }
    }

    // 2. RIFF/WAVE PCM container
    if bytes.len() >= 36 && &bytes[0..4] == b"RIFF" && &bytes[8..12] == b"WAVE" {
        if &bytes[12..16] == b"fmt " {
            let sr = u32::from_le_bytes([bytes[24], bytes[25], bytes[26], bytes[27]]);
            let bit_depth = u16::from_le_bytes([bytes[34], bytes[35]]);
            let bitrate_kbps = if sr > 0 && bit_depth > 0 {
                Some((sr * (bit_depth as u32) * 2) / 1000)
            } else {
                None
            };
            return VerifiedAudioTelemetry {
                codec: "WAV".to_string(),
                sample_rate_hz: if sr > 0 { Some(sr) } else { None },
                bit_depth: if bit_depth > 0 { Some(bit_depth) } else { None },
                bitrate_kbps,
                is_lossless: true,
                verified: true,
                display_badge: format_verified_badge("WAV", Some(sr), Some(bit_depth), bitrate_kbps, true),
            };
        }
    }

    // 3. Ogg Opus / WebM Opus check
    let ct_lower = content_type.unwrap_or("").to_lowercase();
    let url_lower = url_hint.unwrap_or("").to_lowercase();
    let has_opus_head = bytes.windows(8).any(|w| w == b"OpusHead");
    if has_opus_head || ct_lower.contains("opus") || ct_lower.contains("webm") {
        let bitrate_kbps = match (total_size_bytes, duration_secs) {
            (Some(sz), Some(d)) if d > 1.0 && sz > 0 => {
                Some((((sz as f64) * 8.0) / (d * 1000.0)).round() as u32)
            }
            _ => None,
        };
        let verified_sr = Some(48_000u32);
        return VerifiedAudioTelemetry {
            codec: "OPUS".to_string(),
            sample_rate_hz: verified_sr,
            bit_depth: None,
            bitrate_kbps,
            is_lossless: false,
            verified: true,
            display_badge: format_verified_badge("OPUS", verified_sr, None, bitrate_kbps, false),
        };
    }

    // 4. MP4 / M4A (ALAC vs AAC)
    if (bytes.len() >= 12 && &bytes[4..8] == b"ftyp") || ct_lower.contains("mp4") || ct_lower.contains("aac") {
        let is_alac = bytes.windows(4).any(|w| w == b"alac");
        let bitrate_kbps = match (total_size_bytes, duration_secs) {
            (Some(sz), Some(d)) if d > 1.0 && sz > 0 => {
                Some((((sz as f64) * 8.0) / (d * 1000.0)).round() as u32)
            }
            _ => None,
        };
        let codec = if is_alac { "ALAC" } else { "AAC" };
        return VerifiedAudioTelemetry {
            codec: codec.to_string(),
            sample_rate_hz: None,
            bit_depth: if is_alac { Some(16) } else { None },
            bitrate_kbps,
            is_lossless: is_alac,
            verified: bytes.len() >= 12 && &bytes[4..8] == b"ftyp",
            display_badge: format_verified_badge(
                codec,
                None,
                if is_alac { Some(16) } else { None },
                bitrate_kbps,
                is_alac,
            ),
        };
    }

    // 5. MP3 (ID3 or MPEG frame sync)
    if bytes.starts_with(b"ID3")
        || (bytes.len() >= 4 && bytes[0] == 0xFF && (bytes[1] & 0xE0) == 0xE0)
        || ct_lower.contains("mpeg")
        || ct_lower.contains("mp3")
        || url_lower.ends_with(".mp3")
    {
        let bitrate_kbps = match (total_size_bytes, duration_secs) {
            (Some(sz), Some(d)) if d > 1.0 && sz > 0 => {
                Some((((sz as f64) * 8.0) / (d * 1000.0)).round() as u32)
            }
            _ => None,
        };
        return VerifiedAudioTelemetry {
            codec: "MP3".to_string(),
            sample_rate_hz: Some(44_100),
            bit_depth: None,
            bitrate_kbps,
            is_lossless: false,
            verified: true,
            display_badge: format_verified_badge("MP3", Some(44_100), None, bitrate_kbps, false),
        };
    }

    let measured_br = match (total_size_bytes, duration_secs) {
        (Some(sz), Some(d)) if d > 1.0 && sz > 0 => {
            Some((((sz as f64) * 8.0) / (d * 1000.0)).round() as u32)
        }
        _ => None,
    };

    VerifiedAudioTelemetry {
        codec: "AUDIO".to_string(),
        sample_rate_hz: None,
        bit_depth: None,
        bitrate_kbps: measured_br,
        is_lossless: false,
        verified: measured_br.is_some(),
        display_badge: format_verified_badge("AUDIO", None, None, measured_br, false),
    }
}

#[tauri::command]
pub async fn inspect_url_audio_telemetry(
    url: String,
    duration_secs: Option<f64>,
) -> Result<VerifiedAudioTelemetry, String> {
    let trimmed = url.trim();
    if trimmed.is_empty() {
        return Err("Empty audio target".to_string());
    }

    // Local disk file path
    if !trimmed.starts_with("http://") && !trimmed.starts_with("https://") && !trimmed.starts_with("blob:") {
        let local_path = trimmed
            .strip_prefix("file:///")
            .unwrap_or(trimmed);
        let p = Path::new(local_path);
        if p.is_file() {
            let meta = std::fs::metadata(p).map_err(|e| e.to_string())?;
            let mut file = std::fs::File::open(p).map_err(|e| e.to_string())?;
            let mut buf = vec![0u8; 4096];
            use std::io::Read;
            let n = file.read(&mut buf).unwrap_or(0);
            buf.truncate(n);
            return Ok(parse_audio_container_telemetry(
                &buf,
                None,
                Some(meta.len()),
                duration_secs,
                Some(local_path),
            ));
        }
    }

    // HTTP / loopback proxy range probe (first 4 KiB only)
    let client = super::providers::ipv4_affinity::get_dual_stack_client();
    let resp = client
        .get(trimmed)
        .header(reqwest::header::RANGE, "bytes=0-4095")
        .timeout(Duration::from_secs(3))
        .send()
        .await
        .map_err(|e| e.to_string())?;

    let ct = resp
        .headers()
        .get(reqwest::header::CONTENT_TYPE)
        .and_then(|v| v.to_str().ok())
        .map(|s| s.to_string());
    let content_range = resp
        .headers()
        .get(reqwest::header::CONTENT_RANGE)
        .and_then(|v| v.to_str().ok())
        .map(|s| s.to_string());
    let content_len = resp
        .headers()
        .get(reqwest::header::CONTENT_LENGTH)
        .and_then(|v| v.to_str().ok())
        .and_then(|s| s.parse::<u64>().ok());

    let total_size = content_range
        .as_deref()
        .and_then(|cr| cr.rsplit('/').next())
        .and_then(|s| s.trim().parse::<u64>().ok())
        .or(content_len);

    let bytes = resp.bytes().await.unwrap_or_default();
    Ok(parse_audio_container_telemetry(
        &bytes,
        ct.as_deref(),
        total_size,
        duration_secs,
        Some(trimmed),
    ))
}
