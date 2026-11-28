import { create } from 'zustand';
import { persist } from 'zustand/middleware';

export type AuroStyle = 'music_sync' | 'smooth_flow' | 'calm';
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
}

// Sync Tauri overlay window visibility whenever enabled or scope changes
function syncTauriOverlay(enabled: boolean, scope: AuroScope) {
  if (typeof window === 'undefined') return;
  const isDesktop = !!(window as any).__TAURI_INTERNALS__;
  if (!isDesktop) return;

  import('@tauri-apps/api/core')
    .then(({ invoke }) => {
      const showOverlay = enabled && scope === 'screen';
      invoke('set_auro_overlay_visible', { visible: showOverlay })
        .then(() => {
          if (showOverlay) {
            import('../hooks/useAuroAudioTap').then(({ pushAuroFrameToOverlay }) => {
              pushAuroFrameToOverlay();
            });
          }
        })
        .catch((e) => {
          console.warn('[AURØ] Could not sync desktop overlay:', e);
        });
    })
    .catch(() => {});
}

export const useAuroStore = create<AuroState>()(
  persist(
    (set, get) => ({
      enabled: false,
      scope: 'screen',
      style: 'music_sync',
      colorMode: 'album',
      customColor1: '#ff4d94',
      customColor2: '#4d88ff',
      albumColor1: '#ff4d94',
      albumColor2: '#4d88ff',
      thickness: 0.55,
      brightness: 0.75,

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

      setStyle: (style: AuroStyle) => set({ style }),
      setColorMode: (colorMode: AuroColorMode) => set({ colorMode }),
      setCustomColor1: (customColor1: string) => set({ customColor1 }),
      setCustomColor2: (customColor2: string) => set({ customColor2 }),

      swapCustomColors: () => {
        const { customColor1, customColor2 } = get();
        set({ customColor1: customColor2, customColor2: customColor1 });
      },

      setAlbumColors: (albumColor1: string, albumColor2: string) => {
        if (!albumColor1 || !albumColor2) return;
        set({ albumColor1, albumColor2 });
      },

      setThickness: (val: number) => {
        const clamped = Math.max(0.2, Math.min(1.0, val));
        set({ thickness: clamped });
      },

      setBrightness: (val: number) => {
        const clamped = Math.max(0.2, Math.min(1.0, val));
        set({ brightness: clamped });
      },
    }),
    {
      name: 'melo-auro-settings',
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
