import { create } from 'zustand';
import { persist } from 'zustand/middleware';

export type AuroStyle =
  | 'cadence'
  | 'liquid-edge'
  | 'smooth_flow'
  | 'calm'
  | 'music_sync'
  | 'music-sync'
  | 'sync'
  | 'liquid_edge';

export type CanonicalAuroStyle = 'cadence' | 'liquid-edge' | 'smooth_flow' | 'calm';

export function normalizeAuroStyle(style?: string | null): CanonicalAuroStyle {
  if (style === 'liquid-edge' || style === 'liquid_edge') return 'liquid-edge';
  if (style === 'smooth_flow') return 'smooth_flow';
  if (style === 'calm') return 'calm';
  return 'cadence';
}

export type AuroScope = 'screen' | 'window';
export type AuroColorMode = 'album' | 'custom';

export interface AuroState {
  enabled: boolean;
  scope: AuroScope;
  style: AuroStyle;
  colorMode: AuroColorMode;
  customColor1: string;
  customColor2: string;
  albumColor1: string;
  albumColor2: string;
  thickness: number; // 0.2 to 1.0, default 0.55
  brightness: number; // 0.2 to 1.0, default 0.75
  reactivity: number; // 0 to 100, default 70

  setEnabled: (enabled: boolean) => void;
  toggleEnabled: () => void;
  setScope: (scope: AuroScope) => void;
  setStyle: (style: AuroStyle) => void;
  setColorMode: (mode: AuroColorMode) => void;
  setCustomColor1: (color: string) => void;
  setCustomColor2: (color: string) => void;
  swapCustomColors: () => void;
  setAlbumColors: (color1: string, color2: string) => void;
  setThickness: (val: number) => void;
  setBrightness: (val: number) => void;
  setReactivity: (val: number) => void;
}

let overlaySyncInFlight = false;
let pendingOverlaySync: { enabled: boolean; scope: AuroScope } | null = null;
let framePushRaf: number | null = null;

function scheduleAuroFramePush() {
  if (typeof window === 'undefined') return;
  if (framePushRaf !== null) return;
  framePushRaf = requestAnimationFrame(() => {
    framePushRaf = null;
    import('../hooks/useAuroAudioTap')
      .then(({ pushAuroFrameToOverlay }) => {
        pushAuroFrameToOverlay();
      })
      .catch(() => {});
  });
}

// Sync Tauri overlay window visibility whenever enabled or scope changes
export function syncTauriOverlay(enabled: boolean, scope: AuroScope) {
  if (typeof window === 'undefined') return;
  const isDesktop = !!(window as any).__TAURI_INTERNALS__;
  if (!isDesktop) return;

  if (overlaySyncInFlight) {
    pendingOverlaySync = { enabled, scope };
    return;
  }

  overlaySyncInFlight = true;
  import('@tauri-apps/api/core')
    .then(({ invoke }) => {
      const showOverlay = enabled && scope === 'screen';
      return invoke('set_auro_overlay_visible', { visible: showOverlay }).then(() => {
        if (showOverlay) {
          scheduleAuroFramePush();
        }
      });
    })
    .catch((e) => {
      console.warn('[AURØ] Could not sync desktop overlay:', e);
    })
    .finally(() => {
      overlaySyncInFlight = false;
      if (pendingOverlaySync) {
        const next = pendingOverlaySync;
        pendingOverlaySync = null;
        if (next.enabled !== enabled || next.scope !== scope) {
          syncTauriOverlay(next.enabled, next.scope);
        }
      }
    });
}

export const useAuroStore = create<AuroState>()(
  persist(
    (set, get) => ({
      enabled: false,
      scope: 'screen',
      style: 'cadence',
      colorMode: 'album',
      customColor1: '#ff4d94',
      customColor2: '#4d88ff',
      albumColor1: '#FFFFFF',
      albumColor2: '#CBD5E1',
      thickness: 0.55,
      brightness: 0.75,
      reactivity: 70,

      setEnabled: (enabled: boolean) => {
        set({ enabled });
        syncTauriOverlay(enabled, get().scope);
      },

      toggleEnabled: () => {
        const next = !get().enabled;
        set({ enabled: next });
        syncTauriOverlay(next, get().scope);
      },

      setScope: (scope: AuroScope) => {
        set({ scope });
        syncTauriOverlay(get().enabled, scope);
      },

      setStyle: (style: AuroStyle) => {
        set({ style: normalizeAuroStyle(style) });
        scheduleAuroFramePush();
      },

      setColorMode: (colorMode: AuroColorMode) => {
        set({ colorMode });
        scheduleAuroFramePush();
      },

      setCustomColor1: (customColor1: string) => {
        set({ customColor1 });
        scheduleAuroFramePush();
      },

      setCustomColor2: (customColor2: string) => {
        set({ customColor2 });
        scheduleAuroFramePush();
      },

      swapCustomColors: () => {
        const { customColor1, customColor2 } = get();
        set({ customColor1: customColor2, customColor2: customColor1 });
        scheduleAuroFramePush();
      },

      setAlbumColors: (albumColor1: string, albumColor2: string) => {
        if (!albumColor1 || !albumColor2) return;
        set({ albumColor1, albumColor2 });
        scheduleAuroFramePush();
      },

      setThickness: (val: number) => {
        const clamped = Math.max(0.2, Math.min(1.0, val));
        set({ thickness: clamped });
        scheduleAuroFramePush();
      },

      setBrightness: (val: number) => {
        const clamped = Math.max(0.2, Math.min(1.0, val));
        set({ brightness: clamped });
        scheduleAuroFramePush();
      },

      setReactivity: (val: number) => {
        const clamped = Math.max(0, Math.min(100, Math.round(val)));
        set({ reactivity: clamped });
        scheduleAuroFramePush();
      },
    }),
    {
      name: 'melo-auro-settings',
      onRehydrateStorage: () => (state) => {
        if (state) {
          state.style = normalizeAuroStyle(state.style);
          if (state.enabled) {
            syncTauriOverlay(state.enabled, state.scope);
          }
        }
      },
    }
  )
);

// Listen to system tray / global shortcut (Ctrl+Shift+L) toggle events in Tauri desktop
if (typeof window !== 'undefined') {
  const isDesktop = !!(window as any).__TAURI_INTERNALS__;
  if (isDesktop) {
    import('@tauri-apps/api/event')
      .then(({ listen }) => {
        listen('auro-toggle-request', () => {
          useAuroStore.getState().toggleEnabled();
        });
      })
      .catch(() => {});
  }
}
