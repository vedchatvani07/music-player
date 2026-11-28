import React, { useState, useEffect, useRef, useCallback } from 'react';
import { createPortal } from 'react-dom';
import {
  Play,
  Pause,
  SkipBack,
  SkipForward,
  Heart,
  Sparkles,
  Minus,
  Plus,
  Palette,
  X,
  Sidebar,
  Music2,
} from 'lucide-react';
import { getCurrentWindow } from '@tauri-apps/api/window';
import { usePlayerStore } from '../store/usePlayerStore';
import { useAudioPlayer, getCurrentAudioTime, getAudioDuration } from '../hooks/useAudioPlayer';
import { useFavorites, useAddFavorite, useRemoveFavorite } from '../hooks/queries';
import { useAuroStore } from '../store/useAuroStore';
import { useLyricsStyleStore } from './useLyricsStyleStore';
import { LyricStylePicker } from './LyricStylePicker';
import { getLyricStyle } from './styles';
import { parseTimelineFromLrc, getPlaybackSnapshot } from './wordTimeline';
import { LyricsMeshBackdrop } from './LyricsMeshBackdrop';
import { AuroEdgeCanvas } from '../components/auro/AuroEdgeCanvas';
import { LyricTimeline, PlaybackSnapshot } from './types';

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
  const [sidebarVisible, setSidebarVisible] = useState(true);
  const [isPickerOpen, setIsPickerOpen] = useState(false);
  const [controlsVisible, setControlsVisible] = useState(true);
  const controlsTimeoutRef = useRef<NodeJS.Timeout | null>(null);

  const {
    cinemaFullscreen,
    setCinemaFullscreen,
    resolveStyleForTrack,
    timingOffsets,
    nudgeTimingOffset,
    resetTimingOffset,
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
    setCinemaFullscreen(false);
    try {
      const win = getCurrentWindow();
      await win.setFullscreen(false);
    } catch {
      if (document.exitFullscreen && document.fullscreenElement) {
        document.exitFullscreen().catch(() => {});
      }
    }
  }, [setCinemaFullscreen]);

  // Auto-hide controls and cursor after 2.0s of idle
  const handleMouseMove = useCallback(() => {
    setControlsVisible(true);
    if (controlsTimeoutRef.current) {
      clearTimeout(controlsTimeoutRef.current);
    }
    controlsTimeoutRef.current = setTimeout(() => {
      setControlsVisible(false);
    }, 2000);
  }, []);

  const trackId = currentTrack?.id || 'default';
  const timingOffset = timingOffsets[trackId] || 0;
  const currentStyleId = resolveStyleForTrack(currentTrack?.id);
  const styleDef = getLyricStyle(currentStyleId);
  const StyleComponent = styleDef.component;

  // Real-time audio snapshot driving 60fps lyric rendering
  const currentTimeRef = useRef<number>(0);
  const [snapshot, setSnapshot] = useState<PlaybackSnapshot>(() =>
    getPlaybackSnapshot(propTimeline || { mode: 'unsynced', lines: [], plainLines: [] }, 0, 0)
  );

  const timeline = React.useMemo(() => {
    if (propTimeline) return propTimeline;
    return parseTimelineFromLrc(propLyricsData);
  }, [propTimeline, propLyricsData]);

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

  const activeColor1 = colorMode === 'custom' ? customColor1 : albumColor1;
  const activeColor2 = colorMode === 'custom' ? customColor2 : albumColor2;

  if (!cinemaFullscreen || !mounted || typeof document === 'undefined') {
    return null;
  }

  const duration = getAudioDuration() || currentTrack?.duration || 0;
  const progressPercent = duration > 0 ? Math.min(100, (currentTimeRef.current / duration) * 100) : 0;

  const content = (
    <div
      onMouseMove={handleMouseMove}
      className={`fixed inset-0 z-[100] bg-black select-none flex flex-col overflow-hidden ${
        controlsVisible ? '' : 'cursor-none'
      }`}
    >
      {/* 1. Backdrop: Pitch-Black OLED or Subtle Living Album Mesh */}
      {blackoutMode ? (
        <div className="absolute inset-0 z-0 bg-[#000000] pointer-events-none" />
      ) : (
        <div className="absolute inset-0 z-0 pointer-events-none overflow-hidden">
          <LyricsMeshBackdrop
            coverUrl={currentTrack?.albumArt}
            className="w-full h-full"
          />
        </div>
      )}

      {/* 2. Neon AURØ Perimeter Glow framing all 4 screen edges */}
      <div className="absolute inset-0 z-[110] pointer-events-none">
        <AuroEdgeCanvas className="w-full h-full block" />
      </div>

      {/* 3. Subtle Floating Pill Bar at Top-Right */}
      <div
        className={`absolute top-6 right-8 z-[115] flex items-center gap-2 p-1 rounded-full bg-zinc-900/80 backdrop-blur-xl border border-white/10 shadow-2xl transition-opacity duration-300 ${
          controlsVisible ? 'opacity-100' : 'opacity-0 pointer-events-none'
        }`}
      >
        {/* Style Selector Pill */}
        <button
          onClick={() => setIsPickerOpen(true)}
          className="flex items-center gap-1.5 px-3 py-1.5 rounded-full text-xs font-medium text-white/90 hover:text-white hover:bg-white/10 transition-all cursor-pointer"
          title="Pick Lyric Animation Style"
        >
          <Sparkles className="w-3.5 h-3.5 text-white/80" />
          <span>{styleDef.name}</span>
        </button>

        {/* Timing Nudge */}
        <div className="flex items-center rounded-full bg-white/5 border border-white/10 p-0.5 text-xs text-white">
          <button
            onClick={() => nudgeTimingOffset(trackId, -0.1)}
            className="px-1.5 py-0.5 hover:bg-white/15 rounded-full text-white/70 hover:text-white transition-colors cursor-pointer"
            title="Earlier (-0.1s)"
          >
            <Minus className="w-3 h-3" />
          </button>
          <button
            onClick={() => resetTimingOffset(trackId)}
            className="px-1.5 py-0.5 font-mono text-[11px] text-white/90 hover:text-white cursor-pointer"
            title="Reset timing offset"
          >
            {timingOffset > 0 ? `+${timingOffset.toFixed(1)}s` : `${timingOffset.toFixed(1)}s`}
          </button>
          <button
            onClick={() => nudgeTimingOffset(trackId, 0.1)}
            className="px-1.5 py-0.5 hover:bg-white/15 rounded-full text-white/70 hover:text-white transition-colors cursor-pointer"
            title="Later (+0.1s)"
          >
            <Plus className="w-3 h-3" />
          </button>
        </div>

        {/* OLED Pure Black / Album Glow Toggle */}
        <button
          onClick={() => setBlackoutMode(!blackoutMode)}
          className="p-1.5 rounded-full text-white/70 hover:text-white hover:bg-white/10 transition-colors cursor-pointer"
          title={blackoutMode ? 'Switch to Album Glow Backdrop' : 'Switch to OLED Pitch Black'}
        >
          <Palette className="w-4 h-4 text-white/80" />
        </button>

        {/* Toggle Sidebar (Lyrics-Only Immersion) */}
        <button
          onClick={() => setSidebarVisible(!sidebarVisible)}
          className="p-1.5 rounded-full text-white/70 hover:text-white hover:bg-white/10 transition-colors cursor-pointer"
          title={sidebarVisible ? 'Collapse Left Sidebar (Pure Lyrics)' : 'Show Left Sidebar'}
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

      {/* 4. Main 2-Zone Widescreen Stage */}
      <div className="relative z-[105] flex-1 flex w-full h-full min-h-0 flex-row items-center p-8 md:p-14 overflow-hidden">
        {/* ── LEFT SIDE PANEL: Album Art + Essential Controls (~28%) ── */}
        {sidebarVisible && (
          <div
            className={`w-[28%] min-w-[300px] max-w-[400px] h-full flex flex-col justify-center items-center px-6 transition-opacity duration-300 ${
              controlsVisible ? 'opacity-100' : 'opacity-25 hover:opacity-100'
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
              {currentTrack?.albumArt ? (
                <img
                  src={currentTrack.albumArt}
                  alt={currentTrack.title}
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

            {/* Scrubber Progress Bar */}
            <div className="w-full mt-6 space-y-1.5">
              <div
                className="relative w-full h-1.5 bg-white/15 rounded-full cursor-pointer group"
                onClick={(e) => {
                  if (duration <= 0) return;
                  const rect = e.currentTarget.getBoundingClientRect();
                  const clickX = e.clientX - rect.left;
                  const ratio = Math.max(0, Math.min(1, clickX / rect.width));
                  seek(ratio * duration);
                }}
              >
                <div
                  className="h-full rounded-full bg-white transition-all duration-75 relative"
                  style={{ width: `${progressPercent}%` }}
                >
                  <div className="absolute right-0 top-1/2 -translate-y-1/2 w-3 h-3 rounded-full bg-white shadow-md opacity-0 group-hover:opacity-100 transition-opacity" />
                </div>
              </div>
              <div className="flex justify-between text-[11px] font-mono text-white/50">
                <span>{formatDuration(currentTimeRef.current)}</span>
                <span>{formatDuration(duration)}</span>
              </div>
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
                className="w-13 h-13 rounded-full bg-white text-zinc-950 flex items-center justify-center hover:scale-105 active:scale-95 shadow-xl transition-all cursor-pointer"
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
        )}

        {/* ── RIGHT MAIN STAGE: Big Animated Lyric Visualizer (~72%) ── */}
        <div className="flex-1 h-full flex items-center justify-center overflow-hidden p-4">
          <StyleComponent
            timeline={timeline}
            currentTimeRef={currentTimeRef}
            activeSnapshot={snapshot}
            onSeek={seek}
            showIcons={styleDef.showIcons}
          />
        </div>
      </div>

      {/* 5. Full-Window Portal LyricStylePicker */}
      <LyricStylePicker
        isOpen={isPickerOpen}
        onClose={() => setIsPickerOpen(false)}
        currentTrackId={currentTrack?.id}
      />
    </div>
  );

  return createPortal(content, document.body);
};
