import React, { useState, useEffect, useRef, useCallback } from 'react';
import { createPortal } from 'react-dom';
import {
  Play,
  Pause,
  SkipBack,
  SkipForward,
  Heart,
  Sparkles,
  Image as ImageIcon,
  X,
  Sidebar,
  Music2,
} from 'lucide-react';
import { getCurrentWindow } from '@tauri-apps/api/window';
import { usePlayerStore } from '../store/usePlayerStore';
import { useUIStore } from '../store/useUIStore';
import { LivingCoverCanvas } from '../components/visualizer/LivingCoverCanvas';
import { useAudioPlayer, getCurrentAudioTime } from '../hooks/useAudioPlayer';
import { useFavorites, useAddFavorite, useRemoveFavorite, useLyrics } from '../hooks/queries';
import { useAuroStore } from '../store/useAuroStore';
import { useListenTogetherStore } from '../store/useListenTogetherStore';
import { listenTogetherRelay } from '../lib/listenTogetherRelay';
import { FloatingReactionOverlay } from '../components/sync/FloatingReactionOverlay';
import { FluidWavyProgressBar } from '../components/ui/FluidWavyProgressBar';
import { isSpiderManTrack, getSpiderManEra } from './styles/spiderManEasterEgg';
import { resolveActiveAuroColors } from '../hooks/useAuroAudioTap';
import { useLyricsStyleStore } from './useLyricsStyleStore';
import { LyricStylePicker } from './LyricStylePicker';
import { getLyricStyle } from './styles';
import { parseTimelineFromLrc, getPlaybackSnapshot } from './wordTimeline';
import { BackingVocals, InstrumentalGapDots } from './KaraokeLineContent';
import { getHighResArtworkUrl, getArtworkFallbackUrl, fetchHighResCoverArt } from '../lib/artworkUtils';
import { AuroEdgeCanvas } from '../components/auro/AuroEdgeCanvas';
import { AuroControlPopover } from '../components/auro/AuroControlPopover';
import { LyricTimeline, PlaybackSnapshot } from './types';

export function isCinemaHidePlayerShortcut(e: {
  key?: string;
  ctrlKey?: boolean;
  metaKey?: boolean;
  altKey?: boolean;
  target?: EventTarget | null;
}): boolean {
  if (!e || (e.key !== 'h' && e.key !== 'H')) return false;
  if (e.ctrlKey || e.metaKey || e.altKey) return false;
  const el = e.target as HTMLElement | null;
  if (el) {
    const tag = (el.tagName || '').toLowerCase();
    if (tag === 'input' || tag === 'textarea' || tag === 'select' || el.isContentEditable) {
      return false;
    }
  }
  return true;
}

function formatDuration(seconds?: number): string {
  if (!seconds || isNaN(seconds) || seconds < 0) return '0:00';
  const mins = Math.floor(seconds / 60);
  const secs = Math.floor(seconds % 60);
  return `${mins}:${secs.toString().padStart(2, '0')}`;
}

export interface AuroCinemaPageProps {
  lyricsData?: any;
  timeline?: LyricTimeline;
}

export const AuroCinemaPage: React.FC<AuroCinemaPageProps> = ({
  lyricsData: propLyricsData,
  timeline: propTimeline,
}) => {
  const [mounted, setMounted] = useState(false);
  const [blackoutMode, setBlackoutMode] = useState(true);
  const [livingCoverSrc, setLivingCoverSrc] = useState('');
  const [coverReady, setCoverReady] = useState(false);
  const [hideLeftPanel, setHideLeftPanel] = useState(false);
  const [isPickerOpen, setIsPickerOpen] = useState(false);
  const [isAuroPopoverOpen, setIsAuroPopoverOpen] = useState(false);
  const [controlsVisible, setControlsVisible] = useState(true);
  const controlsTimeoutRef = useRef<NodeJS.Timeout | null>(null);
  const auroPopoverContainerRef = useRef<HTMLDivElement | null>(null);
  const isOverlayOpenRef = useRef(false);
  const idleActivatedAtRef = useRef<number>(0);
  const idleAnchorRef = useRef<{ x: number; y: number } | null>(null);

  const {
    isIdleScreensaverActive,
    setIsIdleScreensaverActive,
    isQueuePanelOpen,
  } = useUIStore();

  const {
    isInRoom: isJamInRoom,
    roomCode: jamRoomCode,
    members: jamMembers,
    openModal: openJamModal,
  } = useListenTogetherStore();

  const {
    cinemaFullscreen,
    setCinemaFullscreen,
    resolveStyleForTrack,
    timingOffsets,
  } = useLyricsStyleStore();

  const {
    currentTrack,
    isPlaying,
    nextTrack,
    playPrevious,
  } = usePlayerStore();

  const { togglePlay, seek } = useAudioPlayer();
  const { data: favorites } = useFavorites();
  const addFavorite = useAddFavorite();
  const removeFavorite = useRemoveFavorite();

  const {
    enabled: auroEnabled,
    toggleEnabled: toggleAuroEnabled,
    customColor1,
    customColor2,
    albumColor1,
    albumColor2,
    colorMode,
  } = useAuroStore();

  const isFavorite = Boolean(
    currentTrack &&
      favorites?.some(
        (f) =>
          f.id === currentTrack.id ||
          (f.title === currentTrack.title && f.artist === currentTrack.artist)
      )
  );

  const handleToggleFavorite = () => {
    if (!currentTrack) return;
    if (isFavorite) {
      if (currentTrack.id) {
        removeFavorite.mutate(currentTrack.id);
      }
    } else {
      addFavorite.mutate(currentTrack);
    }
  };

  useEffect(() => {
    setMounted(true);
  }, []);

  useEffect(() => {
    let cancelled = false;
    const instant = getHighResArtworkUrl(currentTrack?.albumArt);
    setLivingCoverSrc(instant);
    setCoverReady(Boolean(instant));

    if (currentTrack?.title) {
      fetchHighResCoverArt(
        currentTrack.title,
        currentTrack.artist || '',
        currentTrack.albumArt
      )
        .then((hiRes) => {
          if (cancelled || !hiRes || hiRes === instant) return;
          const preload = new Image();
          preload.onload = () => {
            if (!cancelled) {
              setLivingCoverSrc(hiRes);
              setCoverReady(true);
            }
          };
          preload.src = hiRes;
        })
        .catch(() => {});
    }

    return () => {
      cancelled = true;
    };
  }, [currentTrack?.title, currentTrack?.artist, currentTrack?.albumArt]);

  // Enter OS fullscreen on open, exit on close
  useEffect(() => {
    if (!cinemaFullscreen) return;

    const enterFs = async () => {
      try {
        const win = getCurrentWindow();
        await win.setFullscreen(true);
      } catch {
        if (document.documentElement.requestFullscreen) {
          document.documentElement.requestFullscreen().catch(() => {});
        }
      }
    };

    enterFs();

    const handleKeyDown = (e: KeyboardEvent) => {
      if (e.key === 'Escape') {
        handleExitCinema();
        return;
      }
      if (isCinemaHidePlayerShortcut(e)) {
        e.preventDefault();
        setHideLeftPanel((prev) => !prev);
      }
    };
    window.addEventListener('keydown', handleKeyDown);

    return () => {
      window.removeEventListener('keydown', handleKeyDown);
      try {
        const win = getCurrentWindow();
        win.setFullscreen(false).catch(() => {});
      } catch {
        if (document.exitFullscreen && document.fullscreenElement) {
          document.exitFullscreen().catch(() => {});
        }
      }
    };
  }, [cinemaFullscreen]);

  const handleExitCinema = useCallback(async () => {
    setIsIdleScreensaverActive(false);
    setCinemaFullscreen(false);
    try {
      const win = getCurrentWindow();
      await win.setFullscreen(false);
    } catch {
      if (document.exitFullscreen && document.fullscreenElement) {
        document.exitFullscreen().catch(() => {});
      }
    }
  }, [setCinemaFullscreen, setIsIdleScreensaverActive]);

  useEffect(() => {
    if (isIdleScreensaverActive) {
      idleActivatedAtRef.current = performance.now();
      idleAnchorRef.current = null;
    }
  }, [isIdleScreensaverActive]);

  useEffect(() => {
    isOverlayOpenRef.current = isAuroPopoverOpen || isPickerOpen;
    if (isAuroPopoverOpen || isPickerOpen) {
      setControlsVisible(true);
      if (controlsTimeoutRef.current) {
        clearTimeout(controlsTimeoutRef.current);
      }
    } else if (cinemaFullscreen) {
      if (controlsTimeoutRef.current) {
        clearTimeout(controlsTimeoutRef.current);
      }
      controlsTimeoutRef.current = setTimeout(() => {
        if (!isOverlayOpenRef.current) {
          setControlsVisible(false);
        }
      }, 2000);
    }
  }, [isAuroPopoverOpen, isPickerOpen, cinemaFullscreen]);

  // Observe AURØ popover open/close without modifying AuroControlPopover
  useEffect(() => {
    const container = auroPopoverContainerRef.current;
    if (!container || !cinemaFullscreen) {
      setIsAuroPopoverOpen(false);
      return;
    }

    const syncOpenState = () => {
      setIsAuroPopoverOpen(Boolean(container.querySelector('.liquid-glass-dropdown')));
    };
    syncOpenState();

    if (typeof MutationObserver === 'undefined') return;
    const observer = new MutationObserver(syncOpenState);
    observer.observe(container, { childList: true, subtree: true });
    return () => observer.disconnect();
  }, [cinemaFullscreen, mounted]);

  // Auto-hide controls and cursor after 2.0s of idle (stays pinned while AURØ popover or Style Picker is open)
  const handleMouseMove = useCallback((e?: React.MouseEvent<HTMLDivElement>) => {
    if (isIdleScreensaverActive && e && performance.now() - idleActivatedAtRef.current > 600) {
      if (!idleAnchorRef.current) {
        idleAnchorRef.current = { x: e.clientX, y: e.clientY };
      } else {
        const dx = e.clientX - idleAnchorRef.current.x;
        const dy = e.clientY - idleAnchorRef.current.y;
        if (Math.hypot(dx, dy) >= 8) {
          handleExitCinema();
          return;
        }
      }
    }
    setControlsVisible(true);
    if (controlsTimeoutRef.current) {
      clearTimeout(controlsTimeoutRef.current);
    }
    controlsTimeoutRef.current = setTimeout(() => {
      if (!isOverlayOpenRef.current) {
        setControlsVisible(false);
      }
    }, 2000);
  }, [isIdleScreensaverActive, handleExitCinema]);

  const trackId = currentTrack?.id || 'default';
  const timingOffset = timingOffsets[trackId] || 0;
  const currentStyleId = resolveStyleForTrack(currentTrack?.id, {
    title: currentTrack?.title,
    artist: currentTrack?.artist,
    album: (currentTrack as any)?.album,
  });
  const isSpiderMan = isSpiderManTrack(
    currentTrack?.title,
    currentTrack?.artist,
    (currentTrack as any)?.album
  );
  const styleDef = getLyricStyle(currentStyleId);
  const StyleComponent = styleDef.component;

  // Real-time audio snapshot driving 60fps lyric rendering
  const currentTimeRef = useRef<number>(0);
  const [snapshot, setSnapshot] = useState<PlaybackSnapshot>(() =>
    getPlaybackSnapshot(propTimeline || { mode: 'unsynced', lines: [], plainLines: [] }, 0, 0)
  );

  const shouldFetchLyrics = cinemaFullscreen && !propLyricsData && !propTimeline && Boolean(currentTrack?.title);
  const { data: fetchedLyricsData } = useLyrics(
    shouldFetchLyrics ? currentTrack?.title : undefined,
    shouldFetchLyrics ? currentTrack?.artist : undefined,
    shouldFetchLyrics ? currentTrack?.duration : undefined
  );

  const timeline = React.useMemo(() => {
    if (propTimeline) return propTimeline;
    return parseTimelineFromLrc(propLyricsData || fetchedLyricsData);
  }, [propTimeline, propLyricsData, fetchedLyricsData]);

  useEffect(() => {
    let animId: number;
    let lastRenderMs = 0;

    const tick = (now: number) => {
      if (now - lastRenderMs >= 16) {
        lastRenderMs = now;
        const cur = getCurrentAudioTime() || 0;
        currentTimeRef.current = cur;
        const nextSnapshot = getPlaybackSnapshot(timeline, cur, timingOffset);
        setSnapshot(nextSnapshot);
      }
      animId = requestAnimationFrame(tick);
    };

    animId = requestAnimationFrame(tick);
    return () => cancelAnimationFrame(animId);
  }, [timeline, timingOffset]);

  const [activeColor1, activeColor2] = resolveActiveAuroColors(
    { colorMode, albumColor1, albumColor2, customColor1, customColor2 },
    currentTrack
  );

  if (!cinemaFullscreen || !mounted || typeof document === 'undefined') {
    return null;
  }

  // Preserve user blackoutMode preference while auto-suspending Living Cover for Web style (unless in idle screensaver)
  const effectiveBlackout = !isIdleScreensaverActive && (blackoutMode || currentStyleId === 'web');
  const effectiveControlsVisible = controlsVisible || isAuroPopoverOpen || isPickerOpen;

  const content = (
    <div
      onMouseMove={handleMouseMove}
      onMouseDown={() => {
        if (isIdleScreensaverActive && performance.now() - idleActivatedAtRef.current > 600) {
          handleExitCinema();
        }
      }}
      className={`fixed inset-0 z-[100] bg-[#000000] select-none flex flex-col overflow-hidden ${
        effectiveControlsVisible ? '' : 'cursor-none'
      }`}
    >

      {/* 1. Backdrop: Default Pitch OLED Black (#000000) or GPU-Driven Living Cover */}
      {effectiveBlackout ? (
        <div className="absolute inset-0 z-0 bg-[#000000] pointer-events-none" />
      ) : (
        <div className="absolute inset-0 z-0 pointer-events-none overflow-hidden bg-[#000000]">
          <LivingCoverCanvas
            albumArtUrl={livingCoverSrc || currentTrack?.albumArt}
            isPlaying={isPlaying}
            accentPrimary={activeColor1}
            accentSecondary={activeColor2}
            className="w-full h-full"
          />
          {livingCoverSrc && (
            <img
              src={livingCoverSrc}
              alt=""
              className="hidden"
              onError={() => {
                const nextFallback = getArtworkFallbackUrl(livingCoverSrc, currentTrack?.albumArt);
                if (nextFallback) {
                  setLivingCoverSrc(nextFallback);
                } else {
                  setLivingCoverSrc('');
                }
              }}
            />
          )}
        </div>
      )}

      {/* 2. Neon AURØ Perimeter Glow framing all 4 screen edges */}
      <div className="absolute inset-0 z-[110] pointer-events-none">
        <AuroEdgeCanvas className="w-full h-full block" />
      </div>

      {/* 3. Subtle Floating Pill Bar at Top-Right (+ Live Jam HUD Pill when in a room) */}
      <div
        className={`absolute top-6 right-8 z-[120] flex items-center gap-2 transition-opacity duration-300 ${
          effectiveControlsVisible ? 'opacity-100' : 'opacity-0 pointer-events-none'
        }`}
      >
        {isJamInRoom && (
          <div className="flex items-center gap-1.5 px-2.5 py-1 rounded-full bg-zinc-900/80 backdrop-blur-xl border border-white/15 shadow-2xl">
            <button
              onClick={openJamModal}
              className="flex items-center gap-1.5 text-xs font-semibold text-white/90 hover:text-white cursor-pointer"
              title="Open Wavelength Room"
            >
              <span className="w-2 h-2 rounded-full bg-emerald-400 animate-pulse shadow-[0_0_8px_#34d399]" />
              <span className="font-mono tracking-wider">{jamRoomCode}</span>
              <span className="text-white/50 text-[11px]">· {jamMembers.length || 1}</span>
            </button>
            <button
              onClick={() => listenTogetherRelay.sendReaction('🔥')}
              className="ml-1 px-1.5 py-0.5 rounded-full hover:bg-white/10 text-xs transition-transform active:scale-125 cursor-pointer"
              title="Send Quick Reaction (🔥)"
            >
              🔥
            </button>
          </div>
        )}

        <div className="flex items-center gap-2 p-1 rounded-full bg-zinc-900/80 backdrop-blur-xl border border-white/10 shadow-2xl">
        {/* Style Selector Pill */}
        <button
          onClick={() => setIsPickerOpen(true)}
          className="flex items-center gap-1.5 px-3 py-1.5 rounded-full text-xs font-medium text-white/90 hover:text-white hover:bg-white/10 transition-all cursor-pointer"
          title="Pick Lyric Animation Style"
        >
          <Sparkles className="w-3.5 h-3.5 text-white/80" />
          <span>{styleDef.name}</span>
        </button>

        {/* OLED Black / Living Cover Toggle */}
        <button
          onClick={() => setBlackoutMode(!blackoutMode)}
          className={`flex items-center gap-1.5 px-2.5 py-1.5 rounded-full text-xs font-medium transition-colors cursor-pointer ${
            !effectiveBlackout
              ? 'bg-white/20 text-white'
              : 'text-white/75 hover:text-white hover:bg-white/10'
          }`}
          aria-label={effectiveBlackout ? 'OLED Black (Switch to Living Cover)' : 'Living Cover (Switch to OLED Black)'}
          title={effectiveBlackout ? 'OLED Black — Switch to Living Cover' : 'Living Cover — Switch to OLED Black'}
        >
          <ImageIcon className="w-3.5 h-3.5 text-white/90" />
          <span>{effectiveBlackout ? 'OLED Black' : 'Living Cover'}</span>
        </button>

        {/* Existing AURØ Edge Lighting Popover */}
        <div ref={auroPopoverContainerRef} className="relative flex items-center">
          <AuroControlPopover />
        </div>

        {/* Hide / Show Player Panel (Pure Stage) */}
        <button
          onClick={() => setHideLeftPanel((prev) => !prev)}
          className={`p-1.5 rounded-full transition-colors cursor-pointer ${
            hideLeftPanel
              ? 'bg-white/20 text-white'
              : 'text-white/70 hover:text-white hover:bg-white/10'
          }`}
          aria-label={hideLeftPanel ? 'Show player' : 'Hide player'}
          title={hideLeftPanel ? 'Show player (H)' : 'Hide player (H)'}
        >
          <Sidebar className="w-4 h-4" />
        </button>

        {/* Exit Fullscreen Button */}
        <button
          onClick={handleExitCinema}
          className="p-1.5 rounded-full text-white/70 hover:text-white hover:bg-white/10 transition-colors cursor-pointer"
          title="Exit Fullscreen (Esc)"
        >
          <X className="w-4 h-4" />
        </button>
        </div>
      </div>

      {/* 4. Main 2-Zone Widescreen Stage */}
      <div className={`relative z-[105] flex-1 flex w-full h-full min-h-0 flex-row items-center p-8 md:p-14 overflow-hidden ${isQueuePanelOpen ? 'melo-queue-host' : ''}`}>
        {/* ── LEFT SIDE PANEL: Album Art + Essential Controls (~28%, collapses smoothly for Pure Stage) ── */}
        <div
          aria-hidden={hideLeftPanel}
          className={`h-full flex flex-col justify-center items-center shrink-0 overflow-hidden transition-all duration-300 ease-out ${
            hideLeftPanel
              ? 'w-0 min-w-0 max-w-0 px-0 opacity-0 pointer-events-none'
              : `w-[28%] min-w-[300px] max-w-[400px] px-6 ${
                  effectiveControlsVisible ? 'opacity-100' : 'opacity-25 hover:opacity-100'
                }`
          }`}
        >
            {/* Square Album Art with Ambient Shadow */}
            <div className="relative group">
              <div
                className="absolute inset-0 rounded-2xl blur-2xl opacity-40 transition-opacity group-hover:opacity-70 pointer-events-none"
                style={{
                  background: `linear-gradient(135deg, ${activeColor1}, ${activeColor2})`,
                }}
              />
              {livingCoverSrc || currentTrack?.albumArt ? (
                <img
                  src={livingCoverSrc || currentTrack?.albumArt}
                  alt={currentTrack?.title || ''}
                  className="relative z-10 w-52 h-52 sm:w-60 sm:h-60 md:w-68 md:h-68 rounded-2xl object-cover shadow-2xl border border-white/10"
                />
              ) : (
                <div className="relative z-10 w-52 h-52 sm:w-60 sm:h-60 md:w-68 md:h-68 rounded-2xl bg-zinc-900 border border-white/10 flex items-center justify-center text-white/40 shadow-2xl">
                  <Music2 className="w-16 h-16" />
                </div>
              )}
            </div>

            {/* Song Title & Artist */}
            <div className="w-full text-center mt-6">
              <h2 className="text-xl sm:text-2xl font-bold text-white tracking-tight truncate">
                {currentTrack?.title || 'No Track Selected'}
              </h2>
              <p className="text-sm sm:text-base text-white/60 font-medium truncate mt-1">
                {currentTrack?.artist || 'Unknown Artist'}
              </p>
            </div>

            {/* Sine-Wave Progress Bar */}
            <div className="w-full mt-6">
              <FluidWavyProgressBar
                onSeek={seek}
                isPlaying={isPlaying}
                height={24}
                compact={true}
                adaptiveColors={isSpiderMan ? ['#E11D48', '#2563EB'] : [activeColor1, activeColor2]}
              />
            </div>

            {/* Row of Essential Playback Controls */}
            <div className="flex items-center justify-center gap-3 mt-4">
              {/* Like / Favorite */}
              <button
                onClick={handleToggleFavorite}
                className="p-2.5 rounded-full hover:bg-white/10 text-white/70 hover:text-white transition-all cursor-pointer active:scale-90"
                title={isFavorite ? 'Remove from Favorites' : 'Add to Favorites'}
              >
                <Heart
                  className={`w-5 h-5 ${
                    isFavorite ? 'text-red-500 fill-red-500' : 'text-white/70'
                  }`}
                />
              </button>

              {/* Previous */}
              <button
                onClick={playPrevious}
                className="p-2.5 rounded-full hover:bg-white/10 text-white/80 hover:text-white transition-all cursor-pointer active:scale-90"
                title="Previous Track"
              >
                <SkipBack className="w-5 h-5" />
              </button>

              {/* Play / Pause (Prominent White Circle) */}
              <button
                onClick={togglePlay}
                className={`w-13 h-13 rounded-full bg-white text-zinc-950 flex items-center justify-center hover:scale-105 active:scale-95 shadow-xl transition-all duration-300 cursor-pointer ${
                  isSpiderMan
                    ? 'ring-2 ring-[#E11D48]/80 shadow-[0_0_18px_rgba(225,29,72,0.55),0_0_18px_rgba(37,99,235,0.55)]'
                    : ''
                }`}
                title={isPlaying ? 'Pause' : 'Play'}
              >
                {isPlaying ? (
                  <Pause className="w-6 h-6 fill-zinc-950 text-zinc-950" />
                ) : (
                  <Play className="w-6 h-6 fill-zinc-950 text-zinc-950 ml-0.5" />
                )}
              </button>

              {/* Next */}
              <button
                onClick={nextTrack}
                className="p-2.5 rounded-full hover:bg-white/10 text-white/80 hover:text-white transition-all cursor-pointer active:scale-90"
                title="Next Track"
              >
                <SkipForward className="w-5 h-5" />
              </button>

              {/* Style Selector */}
              <button
                onClick={() => setIsPickerOpen(true)}
                className="p-2.5 rounded-full hover:bg-white/10 text-white/70 hover:text-white transition-all cursor-pointer active:scale-90"
                title="Change Lyric Style"
              >
                <Sparkles className="w-5 h-5 text-white/80" />
              </button>

              {/* AURØ Toggle / Color Dot */}
              <button
                onClick={toggleAuroEnabled}
                className="p-2.5 rounded-full hover:bg-white/10 transition-all cursor-pointer active:scale-90 flex items-center justify-center"
                title={auroEnabled ? 'AURØ Edge Lighting: ON' : 'AURØ Edge Lighting: OFF'}
              >
                <div
                  className={`w-3.5 h-3.5 rounded-full transition-all ${
                    auroEnabled ? 'shadow-md animate-pulse' : 'bg-zinc-600'
                  }`}
                  style={
                    auroEnabled
                      ? {
                          background: `linear-gradient(135deg, ${activeColor1}, ${activeColor2})`,
                          boxShadow: `0 0 10px ${activeColor1}`,
                        }
                      : undefined
                  }
                />
              </button>
            </div>
          </div>

        {/* ── RIGHT MAIN STAGE: Big Animated Lyric Visualizer (~72%, expands to 100% when player hidden) ── */}
        <div
          className="flex-1 h-full flex flex-col items-center justify-center overflow-hidden p-4 relative"
          style={
            !blackoutMode
              ? {
                  textShadow: '0 4px 28px rgba(0, 0, 0, 0.72)',
                }
              : undefined
          }
        >
          <div
            className={`w-full flex-1 min-h-0 flex items-center justify-center transition-transform duration-500 ease-out ${
              snapshot.activeLine?.align === 'right'
                ? 'translate-x-[3%]'
                : snapshot.activeLine?.align === 'left'
                ? '-translate-x-[3%]'
                : 'translate-x-0'
            }`}
            data-duet-align={snapshot.activeLine?.align || 'center'}
          >
            <StyleComponent
              timeline={timeline}
              currentTimeRef={currentTimeRef}
              activeSnapshot={snapshot}
              onSeek={seek}
              showIcons={styleDef.showIcons}
              trackTitle={currentTrack?.title}
              trackArtist={currentTrack?.artist}
              trackAlbum={currentTrack?.album}
              spiderManEra={getSpiderManEra(currentTrack?.title, currentTrack?.artist, currentTrack?.album)}
            />
          </div>

          {/* Monochrome Cinema Mode overlays: instrumental gap dots + stacked backing vocal sub-lines */}
          {(snapshot.isInstrumental || (snapshot.activeLine?.bg && snapshot.activeLine.bg.length > 0)) && (
            <div className="w-full max-w-3xl shrink-0 flex flex-col items-center gap-1.5 pb-2 pointer-events-none select-none z-20">
              {snapshot.isInstrumental && (
                <InstrumentalGapDots
                  active
                  compact
                  progress={snapshot.gapProgress}
                  className="text-white/80"
                />
              )}
              {snapshot.activeLine?.bg && snapshot.activeLine.bg.length > 0 && (
                <BackingVocals
                  lines={snapshot.activeLine.bg}
                  align={snapshot.activeLine.align || 'center'}
                  className="text-xl md:text-2xl text-white/90"
                />
              )}
            </div>
          )}
        </div>
      </div>

      {/* 5. Floating Jam Reactions over Cinema Lyrics */}
      {isJamInRoom && (
        <div className="fixed inset-0 z-[118] pointer-events-none">
          <FloatingReactionOverlay />
        </div>
      )}

      {/* 6. Full-Window Portal LyricStylePicker */}
      <LyricStylePicker
        isOpen={isPickerOpen}
        onClose={() => setIsPickerOpen(false)}
        currentTrackId={currentTrack?.id}
      />
    </div>
  );

  return createPortal(content, document.body);
};
