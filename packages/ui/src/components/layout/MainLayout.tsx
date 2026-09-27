'use client';

import { useEffect } from 'react';
import { Sidebar } from './Sidebar';
import { Header } from './Header';
import { PlayerBar } from './PlayerBar';
import { PlaylistModal } from '../ui/PlaylistModal';
import { QueueDrawer } from '../ui/QueueDrawer';
import { SettingsModal } from '../ui/SettingsModal';
import { useUIStore } from '../../store/useUIStore';
import { usePlayerStore } from '../../store/usePlayerStore';
import { useAutoplayObserver } from '../../hooks/useAutoplay';
import { useMediaSession } from '../../hooks/useMediaSession';
import api from '../../lib/api';

import { THEME_PALETTES } from '../../lib/themePalettes';
import { useCoverColors } from '../../hooks/useCoverColors';
import { sqliteGetSetting } from '../../lib/sqliteBridge';

import { useNavigationStore } from '../../store/useNavigationStore';

export function MainLayout({ children }: { children?: React.ReactNode }) {
  const { isPlaylistModalOpen, closePlaylistModal, playlistModalTrack, backgroundStyle, themePalette } = useUIStore();
  const { currentTrack, setCurrentTrack, setIsPlaying } = usePlayerStore();
  const currentPath = useNavigationStore((s) => s.currentPath);
  const isLoginPage = currentPath.startsWith('/login');

  const coverUrl = currentTrack?.albumArt || (currentTrack as any)?.thumbnail || '';
  const coverColors = useCoverColors(coverUrl);

  // Synchronize dynamic theme accent color to root CSS variables
  useEffect(() => {
    if (typeof document === 'undefined') return;
    let accent = '#f59e0b';
    if (themePalette === 'chameleon') {
      accent = coverColors ? coverColors[0] : '#f59e0b';
    } else if (THEME_PALETTES[themePalette]) {
      accent = THEME_PALETTES[themePalette].accent;
    }
    document.documentElement.style.setProperty('--color-primary', accent);
    document.documentElement.dataset.theme = themePalette;
  }, [themePalette, coverColors]);

  // Restore saved visual settings from SQLite database on startup
  useEffect(() => {
    async function loadSavedVisualPreferences() {
      try {
        const savedPalette = await sqliteGetSetting('melo_theme_palette');
        if (savedPalette && ['amber', 'cyberpunk', 'tokyo', 'nordic', 'emerald', 'oled', 'chameleon'].includes(savedPalette)) {
          useUIStore.getState().setThemePalette(savedPalette as any);
        }
        const savedBg = await sqliteGetSetting('melo_bg_style');
        if (savedBg && ['liquid', 'ambient', 'matte'].includes(savedBg)) {
          useUIStore.getState().setBackgroundStyle(savedBg as any);
        }
      } catch {}
    }
    loadSavedVisualPreferences();
  }, []);

  // Run infinite autoplay observer in the background
  useAutoplayObserver();

  // Connect Windows 10/11 physical media keys and lockscreen/taskbar flyout
  useMediaSession();

  useEffect(() => {
    if (!currentTrack) {
      api.get('/history').then(res => {
        const history = res.data?.data;
        if (history && history.length > 0) {
          usePlayerStore.setState({ currentTrack: history[0], isPlaying: false });
        }
      }).catch(() => {});
    }
  }, []);

  if (isLoginPage) {
    return (
      <div className="h-screen w-full flex flex-col bg-background text-foreground overflow-hidden relative select-none">
        <div className="absolute top-0 left-1/2 -translate-x-1/2 w-[900px] h-[600px] bg-primary/15 rounded-full blur-[140px] pointer-events-none" />
        <div className="flex-1 overflow-y-auto z-10 flex items-center justify-center">
          {children}
        </div>
      </div>
    );
  }

  return (
    <div className="h-screen w-full flex bg-background text-foreground overflow-hidden relative">
      <Sidebar />
      <div className="flex-1 flex flex-col overflow-hidden relative min-w-0 z-10">
        {backgroundStyle === 'ambient' && (
          <div className="absolute top-0 left-1/2 -translate-x-1/2 w-[800px] h-[500px] bg-primary/10 rounded-full blur-[120px] pointer-events-none" />
        )}
        
        <Header />
        <div className="flex-1 overflow-y-auto z-10 min-w-0">
          {children}
        </div>
        <PlayerBar />
      </div>

      <PlaylistModal 
        isOpen={isPlaylistModalOpen} 
        onClose={closePlaylistModal} 
        track={playlistModalTrack} 
      />
      <QueueDrawer />
      <SettingsModal />
    </div>
  );
}
