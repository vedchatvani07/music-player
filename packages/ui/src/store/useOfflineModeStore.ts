import { create } from 'zustand';
import { getTrackId, type Track } from './usePlayerStore';
import { isTauriEnvironment, sqliteGetSetting, sqliteSetSetting } from '../lib/sqliteBridge';
import type { DownloadedFlacEntry } from '../lib/externalLosslessAddon';

export const OFFLINE_LOSS_DEBOUNCE_MS = 3000;
const MANUAL_OFFLINE_STORAGE_KEY = 'melo_manual_offline_mode';

function readInitialManualOffline(): boolean {
  if (typeof window === 'undefined') return false;
  try {
    return localStorage.getItem(MANUAL_OFFLINE_STORAGE_KEY) === 'true';
  } catch {
    return false;
  }
}

interface OfflineModeState {
  manualOfflineMode: boolean;
  autoOfflineMode: boolean;
  effectiveOfflineMode: boolean;
  lastReachableAt: number;
  initialized: boolean;

  setManualOfflineMode: (enabled: boolean) => void;
  toggleManualOfflineMode: () => boolean;
  setAutoOfflineMode: (auto: boolean) => void;
  reportConnectivityLost: () => void;
  reportConnectivityRestored: () => void;
  verifyReachabilityNow: () => Promise<boolean>;
  initMonitor: () => () => void;
}

let lossDebounceTimer: ReturnType<typeof setTimeout> | null = null;
let monitorStopFn: (() => void) | null = null;
let verifyInFlight: Promise<boolean> | null = null;

function cancelLossDebounce() {
  if (lossDebounceTimer) {
    clearTimeout(lossDebounceTimer);
    lossDebounceTimer = null;
  }
}

async function probeDesktopReachability(): Promise<boolean> {
  if (typeof navigator !== 'undefined' && navigator.onLine === false) {
    return false;
  }
  if (isTauriEnvironment()) {
    try {
      const { invoke } = await import('@tauri-apps/api/core');
      return await invoke<boolean>('check_network_reachability');
    } catch {
      return typeof navigator !== 'undefined' ? navigator.onLine !== false : true;
    }
  }
  return typeof navigator !== 'undefined' ? navigator.onLine !== false : true;
}

export const useOfflineModeStore = create<OfflineModeState>((set, get) => {
  const initialManual = readInitialManualOffline();
  const initialAuto = typeof navigator !== 'undefined' && navigator.onLine === false;

  return {
    manualOfflineMode: initialManual,
    autoOfflineMode: initialAuto,
    effectiveOfflineMode: initialManual || initialAuto,
    lastReachableAt: Date.now(),
    initialized: false,

    setManualOfflineMode: (enabled: boolean) => {
      const nextManual = Boolean(enabled);
      if (typeof window !== 'undefined') {
        try {
          localStorage.setItem(MANUAL_OFFLINE_STORAGE_KEY, String(nextManual));
        } catch {}
      }
      if (isTauriEnvironment()) {
        sqliteSetSetting(MANUAL_OFFLINE_STORAGE_KEY, String(nextManual)).catch(() => {});
      }
      const auto = get().autoOfflineMode;
      set({
        manualOfflineMode: nextManual,
        effectiveOfflineMode: nextManual || auto,
      });
    },

    toggleManualOfflineMode: () => {
      const next = !get().manualOfflineMode;
      get().setManualOfflineMode(next);
      return next;
    },

    setAutoOfflineMode: (auto: boolean) => {
      const manual = get().manualOfflineMode;
      set({
        autoOfflineMode: auto,
        effectiveOfflineMode: manual || auto,
      });
    },

    reportConnectivityLost: () => {
      if (get().autoOfflineMode || lossDebounceTimer) return;
      lossDebounceTimer = setTimeout(async () => {
        lossDebounceTimer = null;
        // Re-verify reachability before flipping UI so transient Wi-Fi glitches don't flicker
        const reachable = await probeDesktopReachability();
        if (!reachable) {
          get().setAutoOfflineMode(true);
        }
      }, OFFLINE_LOSS_DEBOUNCE_MS);
    },

    reportConnectivityRestored: () => {
      cancelLossDebounce();
      if (get().autoOfflineMode) {
        set({
          autoOfflineMode: false,
          effectiveOfflineMode: get().manualOfflineMode,
          lastReachableAt: Date.now(),
        });
      } else {
        set({ lastReachableAt: Date.now() });
      }
    },

    verifyReachabilityNow: async () => {
      if (verifyInFlight) return verifyInFlight;
      verifyInFlight = (async () => {
        try {
          const ok = await probeDesktopReachability();
          if (ok) {
            get().reportConnectivityRestored();
          } else {
            get().reportConnectivityLost();
          }
          return ok;
        } finally {
          verifyInFlight = null;
        }
      })();
      return verifyInFlight;
    },

    initMonitor: () => {
      if (typeof window === 'undefined') return () => {};
      if (monitorStopFn) return monitorStopFn;

      set({ initialized: true });

      if (isTauriEnvironment()) {
        sqliteGetSetting(MANUAL_OFFLINE_STORAGE_KEY)
          .then((saved) => {
            if (saved === 'true' || saved === 'false') {
              const val = saved === 'true';
              try {
                localStorage.setItem(MANUAL_OFFLINE_STORAGE_KEY, String(val));
              } catch {}
              set({
                manualOfflineMode: val,
                effectiveOfflineMode: val || get().autoOfflineMode,
              });
            }
          })
          .catch(() => {});
      }

      const handleOnline = () => {
        void get().verifyReachabilityNow();
      };
      const handleOffline = () => {
        get().reportConnectivityLost();
      };
      const handleFocus = () => {
        if (get().autoOfflineMode || (typeof navigator !== 'undefined' && navigator.onLine === false)) {
          void get().verifyReachabilityNow();
        }
      };

      window.addEventListener('online', handleOnline);
      window.addEventListener('offline', handleOffline);
      window.addEventListener('focus', handleFocus);

      // Initial startup check (3s debounced if unreachable, catches captive/disconnected Wi-Fi)
      if (typeof navigator !== 'undefined' && navigator.onLine === false) {
        get().reportConnectivityLost();
      } else {
        void probeDesktopReachability().then((ok) => {
          if (!ok) get().reportConnectivityLost();
        });
      }

      // Lightweight periodic re-check ONLY while autoOfflineMode is active so recovery is automatic
      const pollInterval = setInterval(() => {
        if (get().autoOfflineMode) {
          void get().verifyReachabilityNow();
        }
      }, 8000);

      monitorStopFn = () => {
        cancelLossDebounce();
        clearInterval(pollInterval);
        window.removeEventListener('online', handleOnline);
        window.removeEventListener('offline', handleOffline);
        window.removeEventListener('focus', handleFocus);
        monitorStopFn = null;
      };

      return monitorStopFn;
    },
  };
});

/**
 * Pure predicate returning true if a track can play immediately without internet access:
 * downloaded vault tracks, downloaded local FLAC files, local music folder files,
 * cached local blobs, or already-loaded blob/asset URLs.
 */
export function isTrackLocallyPlayable(
  track: Track | null | undefined,
  options: {
    downloadedIds?: Record<string, any> | Set<string>;
    downloadedFlacs?: DownloadedFlacEntry[];
    localTrackIds?: Set<string>;
    cachedTrackIds?: Set<string>;
  } = {}
): boolean {
  if (!track) return false;

  if (
    track.provider === 'local' ||
    track.provider === 'local_flac' ||
    (track as any).isLocal ||
    (track as any).isLocalFlac ||
    (track as any).isOffline ||
    Boolean((track as any).localPath) ||
    Boolean((track as any).file_path) ||
    Boolean((track as any).filePath)
  ) {
    return true;
  }

  const streamUrl = track.streamUrl || track.audioUrl || '';
  if (
    streamUrl.startsWith('blob:') ||
    streamUrl.startsWith('asset:') ||
    streamUrl.startsWith('file:')
  ) {
    return true;
  }

  const tid = getTrackId(track);
  const rawId = track.id || '';
  const pid = track.providerTrackId || '';
  const stripped = tid.startsWith('yt-') ? tid.slice(3) : tid;
  const candidateKeys = [tid, rawId, pid, stripped, `yt-${stripped}`].filter(Boolean);

  if (options.downloadedIds) {
    if (options.downloadedIds instanceof Set) {
      if (candidateKeys.some((k) => options.downloadedIds!.has(k))) return true;
    } else {
      if (candidateKeys.some((k) => Boolean((options.downloadedIds as Record<string, any>)[k]))) {
        return true;
      }
    }
  }

  if (options.localTrackIds) {
    if (candidateKeys.some((k) => options.localTrackIds!.has(k))) return true;
  }

  if (options.cachedTrackIds) {
    if (candidateKeys.some((k) => options.cachedTrackIds!.has(k))) return true;
  }

  if (options.downloadedFlacs && options.downloadedFlacs.length > 0) {
    for (const entry of options.downloadedFlacs) {
      if (entry.track_id && candidateKeys.includes(entry.track_id)) return true;
      const entryTitle = (entry.title || '').toLowerCase().trim();
      const trTitle = (track.title || '').toLowerCase().trim();
      if (entryTitle && trTitle && entryTitle === trTitle) {
        return true;
      }
    }
  }

  return false;
}
