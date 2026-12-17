import { create } from 'zustand';
import { Track } from './usePlayerStore';
import type { MoodDial } from '../lib/recEngine';
import { setPrivateSessionActive } from '../lib/privateSession';

export type ThemePalette = 'amber' | 'cyberpunk' | 'tokyo' | 'nordic' | 'emerald' | 'oled' | 'chameleon' | 'minimal';
export type BackgroundStyle = 'ambient' | 'matte';
export type NowPlayingVisualizer = 'turntable' | 'orb';

export interface PinnedSidebarItem {
  id: string;
  type: 'playlist' | 'album' | 'artist' | 'favorites';
  title: string;
  subtitle?: string;
  art?: string;
  href: string;
}

export interface SavedQueueSession {
  id: string;
  name: string;
  createdAt: number;
  tracks: any[];
  currentIndex: number;
  progressSeconds: number;
}

export interface SavedArtistItem {
  id: string;
  name: string;
  thumbnail: string;
  subscribers?: string;
  addedAt: number;
}

export interface SavedAlbumItem {
  id: string;
  title: string;
  artist: string;
  thumbnail: string;
  year?: string;
  addedAt: number;
}

interface UIState {
  isPlaylistModalOpen: boolean;
  playlistModalTrack: Track | Track[] | null;
  previousPath: string;
  isVisualizerOpen: boolean;
  visualizerMode: 'waves' | 'bars' | 'radial';
  isNowPlayingClosing: boolean;
  isSidebarCollapsed: boolean;
  isSettingsModalOpen: boolean;

  // Customizable Themes & Visuals
  themePalette: ThemePalette;
  backgroundStyle: BackgroundStyle;
  nowPlayingVisualizer: NowPlayingVisualizer;
  areAnimationsEnabled: boolean;
  sponsorBlockEnabled: boolean;
  externalLosslessUrl: string;
  externalLosslessQuality: 'HIGH' | 'LOSSLESS';
  flacDownloadPath: string | null;
  jamServerUrl: string;
  moodDial: MoodDial;
  cinemaClockEnabled: boolean;
  idleScreensaverMinutes: 0 | 2 | 5;
  isIdleScreensaverActive: boolean;
  isPrivateSession: boolean;

  // Pinned Quick-Access & Saved Queue Snapshots
  pinnedItems: PinnedSidebarItem[];
  savedSessions: SavedQueueSession[];

  // Unlimited Followed Artists & Saved Albums in Your Library
  followedArtists: SavedArtistItem[];
  savedAlbums: SavedAlbumItem[];

  openPlaylistModal: (track?: Track | Track[] | null) => void;
  closePlaylistModal: () => void;
  setPreviousPath: (path: string) => void;
  openVisualizer: () => void;
  closeVisualizer: () => void;
  toggleVisualizer: () => void;
  setVisualizerMode: (mode: 'waves' | 'bars' | 'radial') => void;
  setIsNowPlayingClosing: (closing: boolean) => void;
  toggleSidebar: () => void;
  setSidebarCollapsed: (collapsed: boolean) => void;
  openSettingsModal: () => void;
  closeSettingsModal: () => void;
  toggleSettingsModal: () => void;
  setThemePalette: (palette: ThemePalette) => void;
  setBackgroundStyle: (style: BackgroundStyle) => void;
  setNowPlayingVisualizer: (mode: NowPlayingVisualizer) => void;
  setAreAnimationsEnabled: (enabled: boolean) => void;
  toggleAnimations: () => void;
  setSponsorBlockEnabled: (enabled: boolean) => void;
  setExternalLosslessUrl: (url: string) => void;
  setExternalLosslessQuality: (quality: 'HIGH' | 'LOSSLESS') => void;
  setFlacDownloadPath: (path: string | null) => void;
  setJamServerUrl: (url: string) => void;
  setMoodDial: (mood: MoodDial) => void;
  setCinemaClockEnabled: (enabled: boolean) => void;
  setIdleScreensaverMinutes: (minutes: 0 | 2 | 5) => void;
  setIsIdleScreensaverActive: (active: boolean) => void;
  setPrivateSession: (enabled: boolean) => void;
  togglePrivateSession: () => boolean;
  togglePinItem: (item: PinnedSidebarItem) => void;
  isItemPinned: (id: string) => boolean;
  saveQueueSession: (name: string, tracks: any[], currentIndex: number, progressSeconds: number) => void;
  deleteQueueSession: (id: string) => void;
  toggleFollowArtist: (artist: Omit<SavedArtistItem, 'addedAt'>) => boolean;
  isArtistFollowed: (artistNameOrId: string) => boolean;
  toggleSaveAlbum: (album: Omit<SavedAlbumItem, 'addedAt'>) => boolean;
  isAlbumSaved: (albumId: string, title?: string, artist?: string) => boolean;
}

const getInitialTheme = (): ThemePalette => {
  if (typeof window !== 'undefined') {
    const saved = localStorage.getItem('melo_theme_palette') as ThemePalette;
    if (saved && ['amber', 'cyberpunk', 'tokyo', 'nordic', 'emerald', 'oled', 'chameleon', 'minimal'].includes(saved)) {
      return saved;
    }
  }
  return 'amber';
};

const getInitialBgStyle = (): BackgroundStyle => {
  if (typeof window !== 'undefined') {
    const saved = localStorage.getItem('melo_bg_style') as BackgroundStyle;
    if (saved && ['ambient', 'matte'].includes(saved)) {
      return saved;
    }
  }
  return 'ambient';
};

const getInitialNowPlayingVisualizer = (): NowPlayingVisualizer => {
  if (typeof window !== 'undefined') {
    const saved = localStorage.getItem('melo_np_visualizer');
    if (saved === 'turntable' || saved === 'orb') {
      return saved;
    }
  }
  return 'turntable';
};

const getInitialAnimationsEnabled = (): boolean => {
  if (typeof window !== 'undefined') {
    const saved = localStorage.getItem('melo_animations_enabled');
    if (saved !== null) {
      return saved !== 'false';
    }
  }
  return true; // Default ON
};

const getInitialSponsorBlockEnabled = (): boolean => {
  if (typeof window !== 'undefined') {
    const saved = localStorage.getItem('melo_sponsorblock_enabled');
    if (saved !== null) {
      return saved === 'true';
    }
  }
  return false; // Default OFF
};

const getInitialExternalLosslessUrl = (): string => {
  const fallback =
    (typeof import.meta !== 'undefined' && (import.meta as any).env?.VITE_LOSSLESS_ADDON_URL) ||
    'https://lossless-extension-azure-mu.vercel.app';
  const cleanFallback = fallback.trim().replace(/\/+$/, '');
  if (typeof window !== 'undefined') {
    const saved = localStorage.getItem('melo_external_lossless_url');
    if (saved !== null) return saved;
  }
  return cleanFallback;
};

const getInitialExternalLosslessQuality = (): 'HIGH' | 'LOSSLESS' => {
  if (typeof window !== 'undefined') {
    const saved = localStorage.getItem('melo_external_lossless_quality');
    if (saved === 'LOSSLESS' || saved === 'HIGH') return saved;
  }
  return 'HIGH';
};

const getInitialFlacDownloadPath = (): string | null => {
  if (typeof window !== 'undefined') {
    const saved = localStorage.getItem('melo_flac_download_path');
    return saved && saved.trim() ? saved.trim() : null;
  }
  return null;
};

const getInitialJamServerUrl = (): string => {
  if (typeof window !== 'undefined') {
    return localStorage.getItem('melo_jam_server_url') || '';
  }
  return '';
};

const getInitialMoodDial = (): MoodDial => {
  if (typeof window !== 'undefined') {
    const saved = localStorage.getItem('melo_mood_dial');
    if (saved === 'chill' || saved === 'balanced' || saved === 'hype') {
      return saved;
    }
  }
  return 'balanced';
};

const getInitialPinnedItems = (): PinnedSidebarItem[] => {
  if (typeof window !== 'undefined') {
    try {
      const saved = localStorage.getItem('melo_pinned_items');
      if (saved) return JSON.parse(saved).slice(0, 6);
    } catch {}
  }
  return [];
};

const getInitialSavedSessions = (): SavedQueueSession[] => {
  if (typeof window !== 'undefined') {
    try {
      const saved = localStorage.getItem('melo_saved_sessions');
      if (saved) return JSON.parse(saved).slice(0, 8);
    } catch {}
  }
  return [];
};

const getInitialFollowedArtists = (): SavedArtistItem[] => {
  if (typeof window !== 'undefined') {
    try {
      const saved = localStorage.getItem('melo_followed_artists');
      if (saved) return JSON.parse(saved);
    } catch {}
  }
  return [];
};

const getInitialSavedAlbums = (): SavedAlbumItem[] => {
  if (typeof window !== 'undefined') {
    try {
      const saved = localStorage.getItem('melo_saved_albums');
      if (saved) return JSON.parse(saved);
    } catch {}
  }
  return [];
};

const getInitialCinemaClockEnabled = (): boolean => {
  if (typeof window !== 'undefined') {
    const saved = localStorage.getItem('melo_cinema_clock_enabled');
    if (saved === 'false') return false;
  }
  return true;
};

const getInitialIdleScreensaverMinutes = (): 0 | 2 | 5 => {
  if (typeof window !== 'undefined') {
    const saved = Number(localStorage.getItem('melo_idle_screensaver_minutes'));
    if (saved === 2 || saved === 5) return saved;
  }
  return 0;
};

export const useUIStore = create<UIState>((set, get) => ({
  isPlaylistModalOpen: false,
  playlistModalTrack: null,
  previousPath: '/',
  isVisualizerOpen: false,
  visualizerMode: 'waves',
  isNowPlayingClosing: false,
  isSidebarCollapsed: false,
  isSettingsModalOpen: false,

  themePalette: getInitialTheme(),
  backgroundStyle: getInitialBgStyle(),
  nowPlayingVisualizer: getInitialNowPlayingVisualizer(),
  areAnimationsEnabled: getInitialAnimationsEnabled(),
  sponsorBlockEnabled: getInitialSponsorBlockEnabled(),
  externalLosslessUrl: getInitialExternalLosslessUrl(),
  externalLosslessQuality: getInitialExternalLosslessQuality(),
  flacDownloadPath: getInitialFlacDownloadPath(),
  jamServerUrl: getInitialJamServerUrl(),
  moodDial: getInitialMoodDial(),
  cinemaClockEnabled: getInitialCinemaClockEnabled(),
  idleScreensaverMinutes: getInitialIdleScreensaverMinutes(),
  isIdleScreensaverActive: false,
  isPrivateSession: false,

  pinnedItems: getInitialPinnedItems(),
  savedSessions: getInitialSavedSessions(),
  followedArtists: getInitialFollowedArtists(),
  savedAlbums: getInitialSavedAlbums(),

  openPlaylistModal: (track = null) =>
    set({ isPlaylistModalOpen: true, playlistModalTrack: track || null }),
  closePlaylistModal: () =>
    set({ isPlaylistModalOpen: false, playlistModalTrack: null }),
  setPreviousPath: (path: string) => set({ previousPath: path }),

  openVisualizer: () => set({ isVisualizerOpen: true }),
  closeVisualizer: () => set({ isVisualizerOpen: false }),
  toggleVisualizer: () => set((state) => ({ isVisualizerOpen: !state.isVisualizerOpen })),
  setVisualizerMode: (mode) => set({ visualizerMode: mode }),
  setIsNowPlayingClosing: (closing) => set({ isNowPlayingClosing: closing }),
  setPrivateSession: (enabled: boolean) => {
    setPrivateSessionActive(enabled);
    set({ isPrivateSession: Boolean(enabled) });
  },
  togglePrivateSession: () => {
    const next = !get().isPrivateSession;
    setPrivateSessionActive(next);
    set({ isPrivateSession: next });
    return next;
  },
  toggleSidebar: () => set((state) => ({ isSidebarCollapsed: !state.isSidebarCollapsed })),
  setSidebarCollapsed: (collapsed) => set({ isSidebarCollapsed: collapsed }),
  openSettingsModal: () => set({ isSettingsModalOpen: true }),
  closeSettingsModal: () => set({ isSettingsModalOpen: false }),
  toggleSettingsModal: () => set((state) => ({ isSettingsModalOpen: !state.isSettingsModalOpen })),

  setThemePalette: (palette: ThemePalette) => {
    if (typeof window !== 'undefined') {
      localStorage.setItem('melo_theme_palette', palette);
    }
    set({ themePalette: palette });
  },

  setBackgroundStyle: (style: BackgroundStyle) => {
    if (typeof window !== 'undefined') {
      localStorage.setItem('melo_bg_style', style);
    }
    set({ backgroundStyle: style });
  },

  setNowPlayingVisualizer: (mode: NowPlayingVisualizer) => {
    if (typeof window !== 'undefined') {
      localStorage.setItem('melo_np_visualizer', mode);
    }
    set({ nowPlayingVisualizer: mode });
  },

  setAreAnimationsEnabled: (enabled: boolean) => {
    if (typeof window !== 'undefined') {
      localStorage.setItem('melo_animations_enabled', String(enabled));
    }
    if (typeof document !== 'undefined') {
      document.documentElement.dataset.motion = enabled ? 'on' : 'off';
    }
    set({ areAnimationsEnabled: enabled });
  },

  toggleAnimations: () =>
    set((state) => {
      const next = !state.areAnimationsEnabled;
      if (typeof window !== 'undefined') {
        localStorage.setItem('melo_animations_enabled', String(next));
      }
      if (typeof document !== 'undefined') {
        document.documentElement.dataset.motion = next ? 'on' : 'off';
      }
      return { areAnimationsEnabled: next };
    }),

  setSponsorBlockEnabled: (enabled: boolean) => {
    if (typeof window !== 'undefined') {
      localStorage.setItem('melo_sponsorblock_enabled', String(enabled));
    }
    set({ sponsorBlockEnabled: enabled });
  },

  setExternalLosslessUrl: (url: string) => {
    const trimmed = url.trim().replace(/\/+$/, '');
    if (typeof window !== 'undefined') {
      localStorage.setItem('melo_external_lossless_url', trimmed);
    }
    set({ externalLosslessUrl: trimmed });
  },

  setExternalLosslessQuality: (quality: 'HIGH' | 'LOSSLESS') => {
    if (typeof window !== 'undefined') {
      localStorage.setItem('melo_external_lossless_quality', quality);
    }
    set({ externalLosslessQuality: quality });
  },

  setFlacDownloadPath: (path: string | null) => {
    const clean = path && path.trim() ? path.trim() : null;
    if (typeof window !== 'undefined') {
      if (clean) {
        localStorage.setItem('melo_flac_download_path', clean);
      } else {
        localStorage.removeItem('melo_flac_download_path');
      }
    }
    set({ flacDownloadPath: clean });
  },

  setJamServerUrl: (url: string) => {
    const clean = url.trim().replace(/\/+$/, '');
    if (typeof window !== 'undefined') {
      if (clean) {
        localStorage.setItem('melo_jam_server_url', clean);
      } else {
        localStorage.removeItem('melo_jam_server_url');
      }
    }
    set({ jamServerUrl: clean });
  },

  setMoodDial: (mood: MoodDial) => {
    if (typeof window !== 'undefined') {
      localStorage.setItem('melo_mood_dial', mood);
    }
    set({ moodDial: mood });
  },

  setCinemaClockEnabled: (enabled: boolean) => {
    if (typeof window !== 'undefined') {
      localStorage.setItem('melo_cinema_clock_enabled', String(enabled));
    }
    set({ cinemaClockEnabled: enabled });
  },

  setIdleScreensaverMinutes: (minutes: 0 | 2 | 5) => {
    if (typeof window !== 'undefined') {
      localStorage.setItem('melo_idle_screensaver_minutes', String(minutes));
    }
    set({ idleScreensaverMinutes: minutes });
  },

  setIsIdleScreensaverActive: (active: boolean) => {
    set({ isIdleScreensaverActive: active });
  },

  togglePinItem: (item: PinnedSidebarItem) =>
    set((state) => {
      const exists = state.pinnedItems.some((p) => p.id === item.id);
      let updated: PinnedSidebarItem[];
      if (exists) {
        updated = state.pinnedItems.filter((p) => p.id !== item.id);
      } else {
        updated = [item, ...state.pinnedItems.filter((p) => p.id !== item.id)].slice(0, 6);
      }
      if (typeof window !== 'undefined') {
        localStorage.setItem('melo_pinned_items', JSON.stringify(updated));
      }
      return { pinnedItems: updated };
    }),

  isItemPinned: (id: string) => {
    return get().pinnedItems.some((p) => p.id === id);
  },

  saveQueueSession: (name: string, tracks: any[], currentIndex: number, progressSeconds: number) =>
    set((state) => {
      const newSession: SavedQueueSession = {
        id: `sess-${Date.now()}-${Math.random().toString(36).substring(2, 7)}`,
        name: name || `Queue Session ${state.savedSessions.length + 1}`,
        createdAt: Date.now(),
        tracks,
        currentIndex,
        progressSeconds,
      };
      const updated = [newSession, ...state.savedSessions].slice(0, 8);
      if (typeof window !== 'undefined') {
        localStorage.setItem('melo_saved_sessions', JSON.stringify(updated));
      }
      return { savedSessions: updated };
    }),

  deleteQueueSession: (id: string) =>
    set((state) => {
      const updated = state.savedSessions.filter((s) => s.id !== id);
      if (typeof window !== 'undefined') {
        localStorage.setItem('melo_saved_sessions', JSON.stringify(updated));
      }
      return { savedSessions: updated };
    }),

  toggleFollowArtist: (artist: Omit<SavedArtistItem, 'addedAt'>) => {
    const norm = (artist.name || artist.id || '').toLowerCase().trim();
    const current = get().followedArtists;
    const exists = current.some((a) => (a.name || '').toLowerCase().trim() === norm || a.id === artist.id);
    let updated: SavedArtistItem[];
    let isNowFollowed = false;

    if (exists) {
      updated = current.filter((a) => (a.name || '').toLowerCase().trim() !== norm && a.id !== artist.id);
      isNowFollowed = false;
    } else {
      const newItem: SavedArtistItem = {
        ...artist,
        addedAt: Date.now(),
      };
      updated = [newItem, ...current];
      isNowFollowed = true;
    }

    if (typeof window !== 'undefined') {
      localStorage.setItem('melo_followed_artists', JSON.stringify(updated));
      if (typeof window.dispatchEvent === 'function') {
        window.dispatchEvent(
          new CustomEvent('melo_followed_artist_mutated', {
            detail: {
              artistName: artist.name,
              artistId: artist.id,
              followed: isNowFollowed,
              timestampMs: Date.now(),
            },
          })
        );
      }
    }
    set({ followedArtists: updated });
    return isNowFollowed;
  },

  isArtistFollowed: (artistNameOrId: string) => {
    if (!artistNameOrId) return false;
    const norm = artistNameOrId.toLowerCase().trim();
    return get().followedArtists.some(
      (a) => (a.name || '').toLowerCase().trim() === norm || a.id === artistNameOrId
    );
  },

  toggleSaveAlbum: (album: Omit<SavedAlbumItem, 'addedAt'>) => {
    const current = get().savedAlbums;
    const albTitleNorm = (album.title || '').toLowerCase().trim();
    const albArtistNorm = (album.artist || '').toLowerCase().trim();
    const exists = current.some(
      (a) =>
        a.id === album.id ||
        (albTitleNorm &&
          (a.title || '').toLowerCase().trim() === albTitleNorm &&
          (!albArtistNorm || (a.artist || '').toLowerCase().trim() === albArtistNorm))
    );
    let updated: SavedAlbumItem[];
    let isNowSaved = false;

    if (exists) {
      updated = current.filter(
        (a) =>
          a.id !== album.id &&
          !((a.title || '').toLowerCase().trim() === albTitleNorm &&
            (!albArtistNorm || (a.artist || '').toLowerCase().trim() === albArtistNorm))
      );
      isNowSaved = false;
    } else {
      const newItem: SavedAlbumItem = {
        ...album,
        addedAt: Date.now(),
      };
      updated = [newItem, ...current];
      isNowSaved = true;
    }

    if (typeof window !== 'undefined') {
      localStorage.setItem('melo_saved_albums', JSON.stringify(updated));
    }
    set({ savedAlbums: updated });
    return isNowSaved;
  },

  isAlbumSaved: (albumId: string, title?: string, artist?: string) => {
    const albTitleNorm = (title || '').toLowerCase().trim();
    const albArtistNorm = (artist || '').toLowerCase().trim();
    return get().savedAlbums.some(
      (a) =>
        a.id === albumId ||
        (albTitleNorm &&
          (a.title || '').toLowerCase().trim() === albTitleNorm &&
          (!albArtistNorm || (a.artist || '').toLowerCase().trim() === albArtistNorm))
    );
  },
}));
