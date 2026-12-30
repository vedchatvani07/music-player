import type { SolsticeMixTelemetry } from '../store/useSolsticeStore';

export interface SolsticeProgressMixNotch {
  fraction: number;
  leftPercent: number;
  tooltipLabel: string;
  telemetry: SolsticeMixTelemetry;
}

export interface SolsticeQueueMixBridge {
  label: string;
  telemetry: SolsticeMixTelemetry;
}

function matchesTrackId(track: any, trackId: string | undefined | null): boolean {
  if (!track || !trackId) return false;
  return (
    String(track.id || '') === String(trackId) ||
    String(track.providerTrackId || '') === String(trackId) ||
    String(track.providerTrackId || '').replace(/^yt-/, '') === String(trackId)
  );
}

/**
 * Computes the subtle monochrome progress-bar notch for the active Solstice mix.
 * Returns null unless the telemetry belongs to the current outgoing track and duration is valid.
 */
export function resolveSolsticeProgressMixNotch(
  telemetry: SolsticeMixTelemetry | null | undefined,
  currentTrack: any,
  durationSec: number
): SolsticeProgressMixNotch | null {
  if (!telemetry || !currentTrack || !(durationSec > 0) || !Number.isFinite(durationSec)) {
    return null;
  }
  if (!matchesTrackId(currentTrack, telemetry.trackAId)) return null;
  const rawFraction = (Number(telemetry.triggerPositionMs) || 0) / (durationSec * 1000);
  if (!Number.isFinite(rawFraction)) return null;
  const fraction = Math.max(0.05, Math.min(0.98, rawFraction));
  return {
    fraction,
    leftPercent: fraction * 100,
    tooltipLabel: telemetry.compactBadgeLabel || 'Solstice Mix',
    telemetry,
  };
}

/**
 * Returns bridge pill data strictly between Track A (current) and Track B (immediately next).
 */
export function resolveSolsticeQueueMixBridge(
  telemetry: SolsticeMixTelemetry | null | undefined,
  currentTrack: any,
  nextTrack: any
): SolsticeQueueMixBridge | null {
  if (!telemetry || !currentTrack || !nextTrack) return null;
  if (!matchesTrackId(currentTrack, telemetry.trackAId)) return null;
  if (!matchesTrackId(nextTrack, telemetry.trackBId)) return null;
  return {
    label: telemetry.compactBadgeLabel || 'Solstice Mix',
    telemetry,
  };
}

/** True when a telemetry object still matches the current generation and track boundary. */
export function isSolsticeTelemetryFresh(
  telemetry: SolsticeMixTelemetry | null | undefined,
  expected: { trackAId?: string; trackBId?: string; generation?: number }
): boolean {
  if (!telemetry) return false;
  if (expected.trackAId !== undefined && telemetry.trackAId !== expected.trackAId) return false;
  if (expected.trackBId !== undefined && telemetry.trackBId !== expected.trackBId) return false;
  if (expected.generation !== undefined && telemetry.generation !== expected.generation) return false;
  return true;
}
