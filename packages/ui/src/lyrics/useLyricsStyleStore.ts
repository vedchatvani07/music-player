import { create } from 'zustand';
import { persist } from 'zustand/middleware';
import { LyricStyleId } from './types';
import { isSpiderManTrack } from './styles/spiderManEasterEgg';

export const ALL_LYRIC_STYLES: LyricStyleId[] = [
  'ship',
  'visual',
  'codestyle',
  'codestyle_visual',
  'branches',
  'web',
  'constellation',
  'native',
  'split_flap',
  'redacted',
  'liquid_morph',
  'glass_lens',
  'gravity_drop',
  'starlight',
  'ink_water',
  'hyperspace',
];

const REMOVED_STYLE_FALLBACK: LyricStyleId = 'native';

export function sanitizeLyricStyleId(id: string | undefined): LyricStyleId {
  if (
    !id ||
    id === 'fisheye' ||
    id === 'fisheye_visual' ||
    id === 'fisheye-visual' ||
    id === 'swiss_grid' ||
    id === 'oscilloscope' ||
    id === 'dot_matrix' ||
    id === 'spotlight_sweep' ||
    id === 'camera_shutter' ||
    id === 'midnight_rain' ||
    id === 'ember'
  ) {
    return REMOVED_STYLE_FALLBACK;
  }
  return (ALL_LYRIC_STYLES as string[]).includes(id)
    ? (id as LyricStyleId)
    : REMOVED_STYLE_FALLBACK;
}

interface LyricsStyleState {
  selectionMode: 'auto' | 'fixed';
  fixedStyleId: LyricStyleId;
  pinnedTrackStyles: Record<string, LyricStyleId>;
  viewMode: 'animated' | 'classic';
  timingOffsets: Record<string, number>; // in seconds, e.g. -0.2 or +0.1
  cinemaFullscreen: boolean;

  setSelectionMode: (mode: 'auto' | 'fixed') => void;
  setFixedStyleId: (style: LyricStyleId) => void;
  pinTrackStyle: (trackId: string, style: LyricStyleId) => void;
  unpinTrackStyle: (trackId: string) => void;
  setViewMode: (mode: 'animated' | 'classic') => void;
  toggleViewMode: () => void;
  setTimingOffset: (trackId: string, offsetSeconds: number) => void;
  nudgeTimingOffset: (trackId: string, deltaSeconds: number) => void;
  resetTimingOffset: (trackId: string) => void;
  setCinemaFullscreen: (fullscreen: boolean) => void;
  toggleCinemaFullscreen: () => void;
  resolveStyleForTrack: (
    trackId?: string,
    trackMeta?: { title?: string; artist?: string; album?: string }
  ) => LyricStyleId;
}

/**
 * Fast deterministic 32-bit FNV-1a hash
 */
function fnv1a(str: string): number {
  let hash = 2166136261;
  for (let i = 0; i < str.length; i++) {
    hash ^= str.charCodeAt(i);
    hash = Math.imul(hash, 16777619);
  }
  return hash >>> 0;
}

export const useLyricsStyleStore = create<LyricsStyleState>()(
  persist(
    (set, get) => ({
      selectionMode: 'auto',
      fixedStyleId: 'ship',
      pinnedTrackStyles: {},
      viewMode: 'classic',
      timingOffsets: {},
      cinemaFullscreen: false,

      setSelectionMode: (selectionMode) => set({ selectionMode }),
      setFixedStyleId: (fixedStyleId) => set({ fixedStyleId }),

      pinTrackStyle: (trackId, style) => {
        if (!trackId) return;
        const current = { ...get().pinnedTrackStyles };
        current[trackId] = style;

        // LRU cap at 300 entries
        const keys = Object.keys(current);
        if (keys.length > 300) {
          delete current[keys[0]];
        }
        set({ pinnedTrackStyles: current });
        import('../lib/cloudSync')
          .then(({ markCloudSyncItemDirty }) => markCloudSyncItemDirty('pinned_styles', trackId))
          .catch(() => {});
      },

      unpinTrackStyle: (trackId) => {
        if (!trackId) return;
        const current = { ...get().pinnedTrackStyles };
        delete current[trackId];
        set({ pinnedTrackStyles: current });
        import('../lib/cloudSync')
          .then(({ markCloudSyncItemDirty }) =>
            markCloudSyncItemDirty('pinned_styles', trackId, true)
          )
          .catch(() => {});
      },

      setViewMode: (viewMode) => set({ viewMode }),
      toggleViewMode: () =>
        set((state) => ({ viewMode: state.viewMode === 'animated' ? 'classic' : 'animated' })),

      setTimingOffset: (trackId, offsetSeconds) => {
        if (!trackId) return;
        const clamped = Math.max(-3.0, Math.min(3.0, Math.round(offsetSeconds * 10) / 10));
        set((state) => ({
          timingOffsets: { ...state.timingOffsets, [trackId]: clamped },
        }));
      },

      nudgeTimingOffset: (trackId, deltaSeconds) => {
        if (!trackId) return;
        const current = get().timingOffsets[trackId] || 0;
        const next = Math.max(-3.0, Math.min(3.0, Math.round((current + deltaSeconds) * 10) / 10));
        set((state) => ({
          timingOffsets: { ...state.timingOffsets, [trackId]: next },
        }));
      },

      resetTimingOffset: (trackId) => {
        if (!trackId) return;
        const current = { ...get().timingOffsets };
        delete current[trackId];
        set({ timingOffsets: current });
      },

      setCinemaFullscreen: (cinemaFullscreen) => set({ cinemaFullscreen }),
      toggleCinemaFullscreen: () =>
        set((state) => ({ cinemaFullscreen: !state.cinemaFullscreen })),

      resolveStyleForTrack: (
        trackId?: string,
        trackMeta?: { title?: string; artist?: string; album?: string }
      ): LyricStyleId => {
        const safeFixed = sanitizeLyricStyleId(get().fixedStyleId);
        if (!trackId) return safeFixed;
        const pinned = get().pinnedTrackStyles[trackId];
        if (pinned) return sanitizeLyricStyleId(pinned);

        if (get().selectionMode === 'fixed') {
          return safeFixed;
        }

        // Spider-Man Easter Egg: Auto mode resolves directly to Web
        if (
          trackMeta &&
          isSpiderManTrack(trackMeta.title, trackMeta.artist, trackMeta.album)
        ) {
          return 'web';
        }

        // Auto-Variety: deterministic distribution across all 18 styles
        const idx = fnv1a(trackId) % ALL_LYRIC_STYLES.length;
        return ALL_LYRIC_STYLES[idx];
      },
    }),
    {
      name: 'melo-lyrics-style-settings',
      onRehydrateStorage: () => (state) => {
        if (!state) return;
        state.fixedStyleId = sanitizeLyricStyleId(state.fixedStyleId);
        if (state.pinnedTrackStyles) {
          const nextPinned: Record<string, LyricStyleId> = {};
          for (const [k, v] of Object.entries(state.pinnedTrackStyles)) {
            nextPinned[k] = sanitizeLyricStyleId(v);
          }
          state.pinnedTrackStyles = nextPinned;
        }
      },
    }
  )
);

if (typeof window !== 'undefined' && typeof window.addEventListener === 'function') {
  window.addEventListener('melo_cloud_pinned_styles_applied', (ev: any) => {
    const incoming = ev?.detail;
    if (!incoming || typeof incoming !== 'object') return;
    const sanitized: Record<string, LyricStyleId> = {};
    for (const [k, v] of Object.entries(incoming)) {
      if (typeof v === 'string') sanitized[k] = sanitizeLyricStyleId(v);
    }
    useLyricsStyleStore.setState({ pinnedTrackStyles: sanitized });
  });
}
