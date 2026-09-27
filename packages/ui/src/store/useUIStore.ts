import { create } from 'zustand';
import { Track } from './usePlayerStore';

export type ThemePalette = 'amber' | 'cyberpunk' | 'tokyo' | 'nordic' | 'emerald' | 'oled' | 'chameleon';
export type BackgroundStyle = 'ambient' | 'matte';
export type NowPlayingVisualizer = 'pulse' | 'orb';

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
}

const getInitialTheme = (): ThemePalette => {
  if (typeof window !== 'undefined') {
    const saved = localStorage.getItem('melo_theme_palette') as ThemePalette;
    if (saved && ['amber', 'cyberpunk', 'tokyo', 'nordic', 'emerald', 'oled', 'chameleon'].includes(saved)) {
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
    const saved = localStorage.getItem('melo_np_visualizer') as NowPlayingVisualizer;
    if (saved && ['pulse', 'orb'].includes(saved)) {
      return saved;
    }
  }
  return 'pulse';
};

export const useUIStore = create<UIState>((set) => ({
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
}));
