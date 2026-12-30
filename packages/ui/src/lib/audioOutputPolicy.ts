import { isTauriEnvironment } from './sqliteBridge';

export type AudioOutputKind =
  | 'wired_dac'
  | 'wired_analog'
  | 'hdmi_spdif'
  | 'speakers'
  | 'bluetooth_hires'
  | 'bluetooth_standard'
  | 'unknown';

export type LosslessOutputPolicy = 'auto' | 'always' | 'off';

export interface AudioOutputDeviceInfo {
  name: string;
  kind: AudioOutputKind;
  supportsLossless: boolean;
  displayLabel: string;
}

export interface VerifiedAudioTelemetry {
  codec: string;
  sampleRateHz: number | null;
  bitDepth: number | null;
  bitrateKbps: number | null;
  isLossless: boolean;
  verified: boolean;
  displayBadge: string;
  sourceId?: string;
}

const DEFAULT_DEVICE: AudioOutputDeviceInfo = {
  name: 'System Default',
  kind: 'unknown',
  supportsLossless: false,
  displayLabel: 'System Default',
};

let cachedDevice: { info: AudioOutputDeviceInfo; at: number } | null = null;
const DEVICE_CACHE_TTL_MS = 4000;

export async function fetchActiveAudioOutputDevice(forceRefresh = false): Promise<AudioOutputDeviceInfo> {
  if (!forceRefresh && cachedDevice && Date.now() - cachedDevice.at < DEVICE_CACHE_TTL_MS) {
    return cachedDevice.info;
  }
  if (!isTauriEnvironment()) {
    return DEFAULT_DEVICE;
  }
  try {
    const { invoke } = await import('@tauri-apps/api/core');
    const info = await invoke<AudioOutputDeviceInfo>('get_audio_output_device');
    if (info && info.name) {
      cachedDevice = { info, at: Date.now() };
      return info;
    }
  } catch {}
  return DEFAULT_DEVICE;
}

/**
 * Output-aware lossless gating:
 * - 'always': always allow lossless addon requests
 * - 'off': never request lossless addons
 * - 'auto': allow only when active output device benefits from lossless
 *   (wired headphones/line-out, USB DAC, HDMI/SPDIF, or high-res Bluetooth LDAC/LHDC/aptX Lossless)
 */
export function shouldRequestLosslessForOutput(
  policy: LosslessOutputPolicy,
  device?: AudioOutputDeviceInfo | null
): boolean {
  if (policy === 'always') return true;
  if (policy === 'off') return false;
  if (!device) return false;
  return (
    device.supportsLossless ||
    device.kind === 'wired_dac' ||
    device.kind === 'wired_analog' ||
    device.kind === 'hdmi_spdif' ||
    device.kind === 'bluetooth_hires'
  );
}

export function formatAudioTelemetryBadge(telemetry: {
  codec: string;
  sampleRateHz?: number | null;
  bitDepth?: number | null;
  bitrateKbps?: number | null;
  isLossless: boolean;
}): string {
  const codec = (telemetry.codec || 'AUDIO').toUpperCase();
  const sr = telemetry.sampleRateHz || null;
  const bd = telemetry.bitDepth || null;
  const br = telemetry.bitrateKbps || null;

  if (telemetry.isLossless) {
    const srText = sr
      ? sr % 1000 === 0
        ? `${sr / 1000} kHz`
        : `${(sr / 1000).toFixed(1)} kHz`
      : null;
    if (bd && srText) return `${codec} · ${bd}-bit / ${srText}`;
    if (srText) return `${codec} · ${srText}`;
    return codec;
  }

  if (br && br > 0) {
    return `${codec} · ${br} kbps`;
  }
  if (sr && sr > 0) {
    const srText = sr % 1000 === 0 ? `${sr / 1000} kHz` : `${(sr / 1000).toFixed(1)} kHz`;
    return `${codec} · ${srText}`;
  }
  return codec;
}

const LOSSY_CODECS = new Set(['OPUS', 'AAC', 'MP3', 'VORBIS', 'OGG', 'M4A', 'WEBM']);

/**
 * Guarantees we never render a fake "Lossless" / "Hi-Res" badge when the actual
 * decoded or container-verified stream silently fell back to a lossy codec or low rate.
 */
export function sanitizeVerifiedTelemetry(
  raw: Partial<VerifiedAudioTelemetry>,
  fallbackCodec = 'OPUS',
  fallbackBitrateKbps: number | null = 160
): VerifiedAudioTelemetry {
  const codec = String(raw.codec || fallbackCodec).toUpperCase().trim() || fallbackCodec;
  const isLossyCodec = LOSSY_CODECS.has(codec);
  const verified = Boolean(raw.verified);
  const isLossless = Boolean(raw.isLossless && verified && !isLossyCodec);
  const sampleRateHz =
    typeof raw.sampleRateHz === 'number' && isFinite(raw.sampleRateHz) && raw.sampleRateHz > 0
      ? Math.round(raw.sampleRateHz)
      : null;
  const bitDepth =
    isLossless && typeof raw.bitDepth === 'number' && isFinite(raw.bitDepth) && raw.bitDepth >= 8
      ? Math.round(raw.bitDepth)
      : null;
  const bitrateKbps =
    typeof raw.bitrateKbps === 'number' && isFinite(raw.bitrateKbps) && raw.bitrateKbps > 0
      ? Math.round(raw.bitrateKbps)
      : !isLossless
      ? fallbackBitrateKbps
      : null;

  return {
    codec,
    sampleRateHz,
    bitDepth,
    bitrateKbps,
    isLossless,
    verified,
    sourceId: raw.sourceId,
    displayBadge: formatAudioTelemetryBadge({
      codec,
      sampleRateHz,
      bitDepth,
      bitrateKbps,
      isLossless,
    }),
  };
}

export async function inspectVerifiedAudioTelemetry(
  playableUrl: string,
  options: {
    durationSec?: number;
    sourceId?: string;
    contextSampleRate?: number;
    rawInspectUrl?: string;
  } = {}
): Promise<VerifiedAudioTelemetry> {
  const sourceId = options.sourceId || 'studio_hd';
  const defaultCodec =
    sourceId === 'direct_320k'
      ? 'AAC'
      : sourceId === 'soundcloud' || sourceId === 'bandcamp'
      ? 'MP3'
      : 'OPUS';
  const defaultBitrate =
    sourceId === 'direct_320k'
      ? 320
      : sourceId === 'bandcamp'
      ? 128
      : sourceId === 'studio_hd'
      ? 160
      : null;

  const targetToInspect = (options.rawInspectUrl || playableUrl || '').trim();
  if (
    isTauriEnvironment() &&
    targetToInspect &&
    !targetToInspect.startsWith('blob:') &&
    !targetToInspect.startsWith('data:')
  ) {
    try {
      const normalizedPath = targetToInspect.startsWith('asset://localhost/')
        ? decodeURIComponent(targetToInspect.replace('asset://localhost/', ''))
        : targetToInspect.startsWith('https://asset.localhost/')
        ? decodeURIComponent(targetToInspect.replace('https://asset.localhost/', ''))
        : targetToInspect.startsWith('http://asset.localhost/')
        ? decodeURIComponent(targetToInspect.replace('http://asset.localhost/', ''))
        : targetToInspect;

      const { invoke } = await import('@tauri-apps/api/core');
      const inspected = await invoke<VerifiedAudioTelemetry>('inspect_url_audio_telemetry', {
        url: normalizedPath,
        durationSecs: options.durationSec && options.durationSec > 0 ? options.durationSec : null,
      });
      if (inspected) {
        return sanitizeVerifiedTelemetry(
          {
            ...inspected,
            sampleRateHz: inspected.sampleRateHz || options.contextSampleRate || null,
            sourceId,
          },
          defaultCodec,
          defaultBitrate
        );
      }
    } catch {}
  }

  return sanitizeVerifiedTelemetry(
    {
      codec: defaultCodec,
      sampleRateHz: options.contextSampleRate || null,
      bitrateKbps: defaultBitrate,
      isLossless: false,
      verified: false,
      sourceId,
    },
    defaultCodec,
    defaultBitrate
  );
}
