'use client';

import React, { useEffect, useState } from 'react';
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
import { useSponsorBlock } from '../../hooks/useSponsorBlock';
import api from '../../lib/api';

import { THEME_PALETTES, colorToRgba } from '../../lib/themePalettes';
import { useCoverColors } from '../../hooks/useCoverColors';
import { sqliteGetSetting } from '../../lib/sqliteBridge';
import { ListenTogetherModal } from '../sync/ListenTogetherModal';
import { CloudSyncModal } from '../sync/CloudSyncModal';
import { FloatingReactionOverlay } from '../sync/FloatingReactionOverlay';
import { useListenTogetherSync } from '../../hooks/useListenTogetherSync';
import { useListenTogetherStore } from '../../store/useListenTogetherStore';
import { useCloudSyncStore } from '../../store/useCloudSyncStore';
import { listenTogetherRelay } from '../../lib/listenTogetherRelay';
import { useQueryClient } from '@tanstack/react-query';
import { initDownloadProgressListener } from '../../store/useDownloadProgressStore';
import { useAuroStore } from '../../store/useAuroStore';
import { useAuroAudioTap } from '../../hooks/useAuroAudioTap';
import { AuroEdgeCanvas } from '../auro/AuroEdgeCanvas';
import { AuroCinemaPage } from '../../lyrics/AuroCinemaPage';
import { useLyricsStyleStore } from '../../lyrics/useLyricsStyleStore';
import { useScreensaverBridgeSync } from '../../hooks/useScreensaverBridgeSync';
import { OfflineBannerStrip } from './OfflineBannerStrip';

import { useNavigationStore } from '../../store/useNavigationStore';
import { useSleepTimerStore } from '../../store/useSleepTimerStore';

export function shouldApplyFloatingPlayerBarClearance(currentPath: string): boolean {
  const cleanPath = (currentPath || '/').split('?')[0].replace(/\/+$/, '') || '/';
  return (
    cleanPath !== '/now-playing' &&
    !cleanPath.startsWith('/now-playing/') &&
    cleanPath !== '/dig' &&
    !cleanPath.startsWith('/dig/') &&
    !cleanPath.startsWith('/login')
  );
}

export function MainLayout({ children }: { children?: React.ReactNode }) {
  const {
    isPlaylistModalOpen,
    closePlaylistModal,
    playlistModalTrack,
    backgroundStyle,
    themePalette,
    areAnimationsEnabled,
    idleScreensaverMinutes,
    setIsIdleScreensaverActive,
    isQueuePanelOpen,
  } = useUIStore();
  const { currentTrack, isPlaying, setCurrentTrack, setIsPlaying } = usePlayerStore();
  const cinemaFullscreen = useLyricsStyleStore((s) => s.cinemaFullscreen);
  const setCinemaFullscreen = useLyricsStyleStore((s) => s.setCinemaFullscreen);
  const currentPath = useNavigationStore((s) => s.currentPath);
  const isLoginPage = currentPath.startsWith('/login');
  const hasFloatingPlayerBarClearance = shouldApplyFloatingPlayerBarClearance(currentPath);

  // Sync live playback + synced lyrics to localhost-only screensaver bridge
  useScreensaverBridgeSync();

  // Pause expensive CSS blur/ambient animations while the Queue panel is open
  useEffect(() => {
    if (typeof document === 'undefined') return;
    document.documentElement.dataset.queuePanel = isQueuePanelOpen ? 'open' : 'closed';
  }, [isQueuePanelOpen]);

  const queryClient = useQueryClient();

  // Optional MELØ Cloud Sync lifecycle (auto pull on open, dirty flush on close)
  useEffect(() => {
    const store = useCloudSyncStore.getState();
    store.syncOnOpen().catch(() => {});

    const onBeforeUnload = () => {
      useCloudSyncStore.getState().flushOnClose().catch(() => {});
    };
    const onVisibilityChange = () => {
      if (document.visibilityState === 'hidden') {
        useCloudSyncStore.getState().flushOnClose().catch(() => {});
      }
    };
    const onMetaChanged = () => {
      useCloudSyncStore.getState().refreshMeta();
    };
    const onSyncApplied = () => {
      queryClient.invalidateQueries({ queryKey: ['favorites'] });
      queryClient.invalidateQueries({ queryKey: ['playlists'] });
      useCloudSyncStore.getState().refreshMeta();
    };
    let unlistenFlush: (() => void) | null = null;
    const isTauri = Boolean((window as any).__TAURI_INTERNALS__ || (window as any).__TAURI__);
    if (isTauri) {
      import('@tauri-apps/api/event')
        .then(({ listen }) =>
          listen('melo-cloud-flush', () => {
            useCloudSyncStore.getState().flushOnClose().catch(() => {});
          })
        )
        .then((fn) => {
          unlistenFlush = fn;
        })
        .catch(() => {});
    }
    window.addEventListener('beforeunload', onBeforeUnload);
    window.addEventListener('pagehide', onBeforeUnload);
    document.addEventListener('visibilitychange', onVisibilityChange);
    window.addEventListener('melo_cloud_sync_meta_changed', onMetaChanged);
    window.addEventListener('melo_cloud_sync_applied', onSyncApplied);
    return () => {
      unlistenFlush?.();
      window.removeEventListener('beforeunload', onBeforeUnload);
      window.removeEventListener('pagehide', onBeforeUnload);
      document.removeEventListener('visibilitychange', onVisibilityChange);
      window.removeEventListener('melo_cloud_sync_meta_changed', onMetaChanged);
      window.removeEventListener('melo_cloud_sync_applied', onSyncApplied);
    };
  }, [queryClient]);

  // Activate real-time synced playback for Listen Together / Jam sessions
  useListenTogetherSync();

  // Run AURØ audio sampler and album art color extraction in parallel
  useAuroAudioTap();

  const auroEnabled = useAuroStore((s) => s.enabled);
  const auroScope = useAuroStore((s) => s.scope);

  const coverUrl = currentTrack?.albumArt || (currentTrack as any)?.thumbnail || '';
  const coverColors = useCoverColors(coverUrl);

  // Synchronize dynamic theme accent color & matte/ambient mode to root CSS variables
  useEffect(() => {
    if (typeof document === 'undefined') return;
    const currentPalette = THEME_PALETTES[themePalette] || THEME_PALETTES.chameleon;
    let accent = currentPalette.accent;
    let glow = currentPalette.glow;
    let glowSubtle = colorToRgba(accent, 0.25);

    if (themePalette === 'chameleon') {
      // Album Chameleon theme: dynamically adapt strictly according to the color of the album art!
      if (coverColors && coverColors[0]) {
        accent = coverColors[0];
        glow = colorToRgba(coverColors[0], 0.5);
        glowSubtle = coverColors[1] ? colorToRgba(coverColors[1], 0.3) : colorToRgba(coverColors[0], 0.2);
      } else {
        accent = '#FFFFFF';
        glow = 'rgba(255, 255, 255, 0.45)';
        glowSubtle = 'rgba(203, 213, 225, 0.2)';
      }
    } else if (THEME_PALETTES[themePalette]) {
      // All other themes: strictly according to the color in that specific theme!
      const p = THEME_PALETTES[themePalette];
      accent = p.accent;
      glow = p.glow;
      glowSubtle = colorToRgba(p.accent, 0.25);
    }

    const isMatte = backgroundStyle === 'matte' || themePalette === 'minimal';

    if (isMatte) {
      // Minimalist Matte: pure flat aesthetics, zero artificial glow
      document.documentElement.style.setProperty('--color-primary', '#f4f4f5');
      document.documentElement.style.setProperty('--primary-glow', 'transparent');
      document.documentElement.style.setProperty('--primary-glow-subtle', 'transparent');
    } else {
      // Ambient Glow: keep rich radiant ambient lighting according to active theme or song artwork
      document.documentElement.style.setProperty('--color-primary', accent);
      document.documentElement.style.setProperty('--primary-glow', glow);
      document.documentElement.style.setProperty('--primary-glow-subtle', glowSubtle);
    }

    document.documentElement.dataset.theme = themePalette;
    document.documentElement.dataset.bg = backgroundStyle;
    document.documentElement.dataset.motion = areAnimationsEnabled ? 'on' : 'off';

    document.documentElement.classList.toggle('theme-matte', isMatte);
    document.documentElement.classList.toggle('theme-minimal', isMatte);
  }, [themePalette, coverColors, backgroundStyle, areAnimationsEnabled]);

  // Restore saved visual settings from SQLite database on startup
  useEffect(() => {
    async function loadSavedVisualPreferences() {
      try {
        const savedPalette = await sqliteGetSetting('melo_theme_palette');
        if (savedPalette && ['amber', 'cyberpunk', 'tokyo', 'nordic', 'emerald', 'oled', 'chameleon', 'minimal'].includes(savedPalette)) {
          useUIStore.getState().setThemePalette(savedPalette as any);
        }
        const savedBg = await sqliteGetSetting('melo_bg_style');
        if (savedBg && ['liquid', 'ambient', 'matte'].includes(savedBg)) {
          useUIStore.getState().setBackgroundStyle(savedBg as any);
        }
        const savedMotion = await sqliteGetSetting('melo_animations_enabled');
        if (savedMotion !== null) {
          useUIStore.getState().setAreAnimationsEnabled(savedMotion !== 'false');
        }
        const savedSponsorBlock = await sqliteGetSetting('melo_sponsorblock_enabled');
        if (savedSponsorBlock !== null) {
          useUIStore.getState().setSponsorBlockEnabled(savedSponsorBlock === 'true');
        }
        const savedLosslessUrl = await sqliteGetSetting('melo_external_lossless_url');
        if (savedLosslessUrl) {
          useUIStore.getState().setExternalLosslessUrl(savedLosslessUrl);
        }
      } catch {}
    }
    loadSavedVisualPreferences();
  }, []);

  // Run infinite autoplay observer in the background
  useAutoplayObserver();

  // Connect Windows 10/11 physical media keys and lockscreen/taskbar flyout
  useMediaSession();

  // Auto-skip non-music intros/skits on YouTube tracks when SponsorBlock is enabled
  useSponsorBlock();

  // Pass 4 guarded global ergonomics shortcuts: Space, Shift+Arrow, Q, M, Escape
  useEffect(() => {
    if (typeof window === 'undefined') return;
    let restoreVolume = 1;
    const onKeyDown = (e: KeyboardEvent) => {
      const target = e.target as HTMLElement | null;
      if (target) {
        const tag = (target.tagName || '').toLowerCase();
        if (
          tag === 'input' ||
          tag === 'textarea' ||
          tag === 'select' ||
          target.isContentEditable ||
          target.getAttribute?.('role') === 'textbox'
        ) {
          return;
        }
      }
      if (e.ctrlKey || e.metaKey || e.altKey) return;
      const player = usePlayerStore.getState();
      const sleep = useSleepTimerStore.getState();

      if (e.code === 'Space' && !e.shiftKey && !e.repeat) {
        const navPath = useNavigationStore.getState().currentPath || '/';
        if (navPath.startsWith('/dig')) return;
        e.preventDefault();
        if (!player.currentTrack) return;
        player.setIsPlaying(!player.isPlaying);
        return;
      }
      if (e.shiftKey && e.code === 'ArrowRight') {
        e.preventDefault();
        player.nextTrack();
        return;
      }
      if (e.shiftKey && e.code === 'ArrowLeft') {
        e.preventDefault();
        player.playPrevious();
        return;
      }
      if ((e.key === 'q' || e.key === 'Q') && !e.shiftKey && !e.repeat) {
        e.preventDefault();
        player.toggleQueue();
        return;
      }
      if ((e.key === 'm' || e.key === 'M') && !e.shiftKey && !e.repeat) {
        e.preventDefault();
        if (player.volume > 0) {
          restoreVolume = player.volume;
          player.setVolume(0);
        } else {
          player.setVolume(restoreVolume > 0 ? restoreVolume : 1);
        }
        return;
      }
      if (e.key === 'Escape') {
        if (player.isQueueOpen) player.setIsQueueOpen(false);
        if (sleep.isPopoverOpen) sleep.setPopoverOpen(false);
      }
    };
    window.addEventListener('keydown', onKeyDown);
    return () => window.removeEventListener('keydown', onKeyDown);
  }, []);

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

  useEffect(() => {
    initDownloadProgressListener();
  }, []);

  useEffect(() => {
    if (typeof window === 'undefined') return;
    const title =
      currentTrack && isPlaying
        ? `${currentTrack.title} — ${currentTrack.artist || 'Unknown Artist'} | MELØ`
        : 'MELØ';
    document.title = title;
    const isTauri = Boolean((window as any).__TAURI_INTERNALS__ || (window as any).__TAURI__);
    if (isTauri) {
      import('@tauri-apps/api/window')
        .then(({ getCurrentWindow }) => getCurrentWindow().setTitle(title))
        .catch(() => {});
    }
  }, [currentTrack?.title, currentTrack?.artist, isPlaying]);

  useEffect(() => {
    if (typeof window !== 'undefined') {
      const params = new URLSearchParams(window.location.search);
      const jamCode = params.get('jam');
      if (jamCode) {
        useListenTogetherStore.getState().openModal();
        listenTogetherRelay.joinRoom(jamCode, useListenTogetherStore.getState().userName);
      }
    }
  }, []);

  const [flyingDisc, setFlyingDisc] = useState<{ id: number; x: number; y: number; art: string } | null>(null);

  useEffect(() => {
    const onFly = (ev: any) => {
      if (!ev.detail) return;
      setFlyingDisc({ id: Date.now(), x: ev.detail.x, y: ev.detail.y, art: ev.detail.art });
      setTimeout(() => setFlyingDisc(null), 550);
    };
    window.addEventListener('melo_fly_to_queue', onFly);
    return () => window.removeEventListener('melo_fly_to_queue', onFly);
  }, []);

  // Auto-Idle Cinema Screensaver Detector
  useEffect(() => {
    if (typeof window === 'undefined') return;
    if (!idleScreensaverMinutes || idleScreensaverMinutes <= 0 || !isPlaying || cinemaFullscreen || isLoginPage) {
      return;
    }

    const delayMs = idleScreensaverMinutes * 60_000;
    let timer: ReturnType<typeof setTimeout> | null = null;

    const resetIdleTimer = () => {
      if (timer) clearTimeout(timer);
      timer = setTimeout(() => {
        setIsIdleScreensaverActive(true);
        setCinemaFullscreen(true);
      }, delayMs);
    };

    const events: (keyof WindowEventMap)[] = ['mousemove', 'mousedown', 'keydown', 'wheel', 'touchstart'];
    events.forEach((ev) => window.addEventListener(ev, resetIdleTimer, { passive: true }));
    resetIdleTimer();

    return () => {
      if (timer) clearTimeout(timer);
      events.forEach((ev) => window.removeEventListener(ev, resetIdleTimer));
    };
  }, [idleScreensaverMinutes, isPlaying, cinemaFullscreen, isLoginPage, setIsIdleScreensaverActive, setCinemaFullscreen]);

  if (isLoginPage) {
    return (
      <div className="h-screen w-full flex flex-col bg-background text-foreground overflow-hidden relative select-none">
        {backgroundStyle === 'ambient' && (
          <div
            className="absolute top-0 left-1/2 -translate-x-1/2 w-[900px] h-[600px] rounded-full pointer-events-none"
            style={{
              background: 'radial-gradient(ellipse at center, var(--primary-glow-subtle, rgba(245, 158, 11, 0.14)) 0%, transparent 70%)',
              contain: 'strict',
            }}
          />
        )}
        <div className="flex-1 overflow-y-auto z-10 flex items-center justify-center transform-gpu will-change-scroll">
          {children}
        </div>
      </div>
    );
  }

  return (
    <div className="h-screen w-screen flex bg-background text-foreground overflow-hidden relative">
      <Sidebar />
      <div className="flex-1 flex flex-col overflow-hidden relative min-w-0 min-h-0 z-10">
        {backgroundStyle === 'ambient' && (
          <div
            className="absolute top-0 left-1/2 -translate-x-1/2 w-[800px] h-[500px] rounded-full pointer-events-none"
            style={{
              background: 'radial-gradient(ellipse at center, var(--primary-glow-subtle, rgba(245, 158, 11, 0.12)) 0%, transparent 70%)',
              contain: 'strict',
            }}
          />
        )}
        
        <Header />
        <OfflineBannerStrip />
        <div
          className="flex-1 overflow-y-auto overflow-x-hidden min-h-0 z-10 min-w-0 transform-gpu will-change-scroll"
          style={{ scrollbarGutter: 'stable' }}
        >
          <div className={hasFloatingPlayerBarClearance ? 'pb-32 min-h-full' : 'h-full'}>
            {children}
          </div>
        </div>
        {flyingDisc && (
          <div
            key={flyingDisc.id}
            className="fixed z-[9999] w-9 h-9 rounded-full overflow-hidden border-2 border-primary shadow-xl pointer-events-none"
            style={{
              left: 0,
              top: 0,
              transform: `translate3d(${flyingDisc.x - 18}px, ${flyingDisc.y - 18}px, 0) scale(1)`,
              animation: 'melo-fly-queue 0.52s cubic-bezier(0.22, 1, 0.36, 1) forwards',
            }}
          >
            {flyingDisc.art ? (
              <img src={flyingDisc.art} alt="" className="w-full h-full object-cover" />
            ) : (
              <div className="w-full h-full bg-primary" />
            )}
          </div>
        )}
        <PlayerBar />
      </div>

      <PlaylistModal 
        isOpen={isPlaylistModalOpen} 
        onClose={closePlaylistModal} 
        track={playlistModalTrack} 
      />
      <QueueDrawer />
      <SettingsModal />
      <ListenTogetherModal />
      <CloudSyncModal />
      <FloatingReactionOverlay />

      {/* AURØ In-Window Edge Lighting */}
      {auroEnabled && auroScope === 'window' && (
        <div className="fixed inset-0 pointer-events-none z-50 overflow-hidden">
          <AuroEdgeCanvas />
        </div>
      )}

      {/* Global AURØ Cinema Mode Portal */}
      <AuroCinemaPage />
    </div>
  );
}

