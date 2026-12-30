import type { Track } from '../store/usePlayerStore';
import { isTauriEnvironment } from './sqliteBridge';

export type SolsticeMeteredDataPolicy = 'always' | 'wifi_only';

export type SolsticeGuardrailReason =
  | 'BATTERY_SAVER'
  | 'LOW_BATTERY'
  | 'METERED_DATA_WIFI_ONLY';

export interface SolsticeGuardrailInput {
  isCharging: boolean;
  batteryPercent: number | null;
  powerSaverActive: boolean;
  isMeteredNetwork: boolean;
  policy: SolsticeMeteredDataPolicy;
  requiresNetworkBytes: boolean;
}

export interface SolsticeGuardrailDecision {
  allow: boolean;
  reason: SolsticeGuardrailReason | null;
}

export interface SystemPowerNetworkState {
  isCharging: boolean;
  batteryPercent: number | null;
  powerSaverActive: boolean;
  isMeteredNetwork: boolean;
}

export const SOLSTICE_LOW_BATTERY_THRESHOLD = 15;
export const POWER_STATE_CACHE_TTL_MS = 15000;

export const DEFAULT_SYSTEM_POWER_STATE: SystemPowerNetworkState = {
  isCharging: true,
  batteryPercent: null,
  powerSaverActive: false,
  isMeteredNetwork: false,
};

/**
 * Pure Solstice guardrail evaluator.
 * - Battery Saver always steps down, even while plugged in.
 * - Low battery (< 15%) steps down only when not charging.
 * - Metered policy `wifi_only` steps down only when network bytes are required;
 *   local/cached tracks ALWAYS keep full Solstice (0-byte exception).
 */
export function evaluateSolsticeGuardrail(input: SolsticeGuardrailInput): SolsticeGuardrailDecision {
  if (input.powerSaverActive === true) {
    return { allow: false, reason: 'BATTERY_SAVER' };
  }
  if (
    !input.isCharging &&
    input.batteryPercent !== null &&
    Number.isFinite(input.batteryPercent) &&
    input.batteryPercent < SOLSTICE_LOW_BATTERY_THRESHOLD
  ) {
    return { allow: false, reason: 'LOW_BATTERY' };
  }
  if (
    input.policy === 'wifi_only' &&
    input.isMeteredNetwork === true &&
    input.requiresNetworkBytes === true
  ) {
    return { allow: false, reason: 'METERED_DATA_WIFI_ONLY' };
  }
  return { allow: true, reason: null };
}

function trackHasLocalSource(track: Track | null | undefined): boolean {
  if (!track) return false;
  const anyT = track as any;
  if (
    track.provider === 'local' ||
    track.provider === 'local_flac' ||
    anyT.isLocal ||
    anyT.isLocalFlac ||
    anyT.isOffline ||
    anyT.isDownloaded ||
    anyT.downloaded ||
    Boolean(anyT.localPath) ||
    Boolean(anyT.filePath) ||
    Boolean(anyT.file_path) ||
    Boolean(anyT.localFilePath) ||
    Boolean(anyT.offlinePath) ||
    Boolean(anyT.cachePath)
  ) {
    return true;
  }
  const url = track.streamUrl || track.audioUrl || anyT.url || '';
  if (
    typeof url === 'string' &&
    (url.startsWith('blob:') ||
      url.startsWith('asset:') ||
      url.startsWith('file:') ||
      url.startsWith('melovault:'))
  ) {
    return true;
  }
  return false;
}

/** Returns true only if at least one of the two tracks needs network bytes for Solstice analysis. */
export function solsticeRequiresNetworkBytes(
  trackA: Track | null | undefined,
  trackB: Track | null | undefined
): boolean {
  return !(trackHasLocalSource(trackA) && trackHasLocalSource(trackB));
}

let cachedPowerState: { state: SystemPowerNetworkState; at: number } | null = null;
let inflightPowerFetch: Promise<SystemPowerNetworkState> | null = null;

export function clearCachedSystemPowerState(): void {
  cachedPowerState = null;
  inflightPowerFetch = null;
}

export async function getCachedSystemPowerState(
  options: { forceRefresh?: boolean; nowMs?: number } = {}
): Promise<SystemPowerNetworkState> {
  const now = options.nowMs ?? Date.now();
  if (
    !options.forceRefresh &&
    cachedPowerState &&
    now - cachedPowerState.at < POWER_STATE_CACHE_TTL_MS
  ) {
    return cachedPowerState.state;
  }
  if (inflightPowerFetch) return inflightPowerFetch;

  inflightPowerFetch = (async () => {
    let state = DEFAULT_SYSTEM_POWER_STATE;
    if (isTauriEnvironment()) {
      try {
        const { invoke } = await import('@tauri-apps/api/core');
        const raw = await invoke<any>('get_system_power_and_network_state');
        if (raw && typeof raw === 'object') {
          state = {
            isCharging: raw.isCharging !== false,
            batteryPercent:
              typeof raw.batteryPercent === 'number' && Number.isFinite(raw.batteryPercent)
                ? Math.max(0, Math.min(100, Math.round(raw.batteryPercent)))
                : null,
            powerSaverActive: Boolean(raw.powerSaverActive),
            isMeteredNetwork: Boolean(raw.isMeteredNetwork),
          };
        }
      } catch {
        state = DEFAULT_SYSTEM_POWER_STATE;
      }
    }
    cachedPowerState = { state, at: Date.now() };
    return state;
  })();

  try {
    return await inflightPowerFetch;
  } finally {
    inflightPowerFetch = null;
  }
}

/** Synchronous evaluator fed to setSolsticeGuardrailEvaluator in useAudioPlayer. */
export function evaluateSolsticeGuardrailSync(params: {
  isCharging?: boolean;
  batteryPercent?: number | null;
  powerSaverActive?: boolean;
  isMeteredNetwork?: boolean;
  policy: SolsticeMeteredDataPolicy;
  requiresNetworkBytes: boolean;
}): SolsticeGuardrailDecision {
  const cached = cachedPowerState?.state ?? DEFAULT_SYSTEM_POWER_STATE;
  return evaluateSolsticeGuardrail({
    isCharging: params.isCharging ?? cached.isCharging,
    batteryPercent:
      params.batteryPercent !== undefined ? params.batteryPercent : cached.batteryPercent,
    powerSaverActive: params.powerSaverActive ?? cached.powerSaverActive,
    isMeteredNetwork: params.isMeteredNetwork ?? cached.isMeteredNetwork,
    policy: params.policy,
    requiresNetworkBytes: params.requiresNetworkBytes,
  });
}
