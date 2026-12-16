'use client';

import React, { useState, useRef, useEffect, useMemo } from 'react';
import {
  Play,
  Pause,
  SkipBack,
  SkipForward,
  Volume2,
  VolumeX,
  Mic2,
  Heart,
  Plus,
  Shuffle,
  ListMusic,
  Sparkles,
  ChevronUp,
  ChevronDown,
  MoreVertical,
  Share2,
  Disc,
  ExternalLink,
  User,
  Sliders,
  Moon,
  Download,
  DownloadCloud,
  Radio,
  Activity,
  Repeat,
  Repeat1,
} from 'lucide-react';
import Link from '../../shims/link';
import { usePathname, useRouter } from '../../shims/navigation';
import { motion, AnimatePresence } from 'framer-motion';
import { usePlayerStore } from '../../store/usePlayerStore';
import { useAudioPlayer } from '../../hooks/useAudioPlayer';
import { useFavorites, useAddFavorite, useRemoveFavorite, useLyrics } from '../../hooks/queries';
import { useUIStore } from '../../store/useUIStore';
import { AudioSourceSwitcher } from '../audio/AudioSourceSwitcher';
import { useEqualizerStore } from '../../store/useEqualizerStore';
import { useSleepTimerStore } from '../../store/useSleepTimerStore';
import { useOfflineSync } from '../../hooks/useOfflineSync';
import { useCoverColors } from '../../hooks/useCoverColors';
import { isSameTrack } from '../../lib/trackDeduplication';
import { EqualizerBars } from '../../components/ui/EqualizerBars';
import { ZigzagProgressBar } from '../../components/ui/ZigzagProgressBar';
import { FluidWavyProgressBar } from '../../components/ui/FluidWavyProgressBar';
import { EqualizerModal } from '../../components/audio/EqualizerModal';
import { SleepTimerModal } from '../../components/audio/SleepTimerModal';
import { fetchFastItunesArtwork, getCachedArtwork } from '../../lib/itunes';
import { rememberAlbumMetadata } from '../../lib/albumNavigationCache';
import { isSpiderManTrack } from '../../lyrics/styles/spiderManEasterEgg';
import { toast } from 'sonner';

export interface PlayerBarProps {
  forceShow?: boolean;
  cinemaMode?: boolean;
}

export function PlayerBar({ forceShow = false, cinemaMode = false }: PlayerBarProps = {}) {
  const router = useRouter();
  const pathname = usePathname();
  const isLyricsPage = pathname === '/lyrics';
  const isNowPlaying = pathname === '/now-playing';

  const [isMenuOpen, setIsMenuOpen] = useState(false);
  const [coverFailed, setCoverFailed] = useState(false);
  const menuRef = useRef<HTMLDivElement>(null);

  const { toggleModal: toggleEqualizerModal, isEnabled: isEqEnabled } = useEqualizerStore();
  const {
    isActive: isSleepTimerActive,
    remainingSeconds: sleepTimerSeconds,
    toggleModal: toggleSleepTimerModal,
  } = useSleepTimerStore();
  const {
    openPlaylistModal,
    previousPath,
    setPreviousPath,
    isNowPlayingClosing,
    setIsNowPlayingClosing,
  } = useUIStore();

  const shouldShowPlayerBar = forceShow || !isNowPlaying || isNowPlayingClosing;


  const {
    currentTrack,
    isPlaying,
    volume,
    setVolume,
    nextTrack,
    playPrevious,
    isShuffle,
    toggleShuffle,
    isAutoplayEnabled,
    toggleAutoplay,
    isLoudnessNormalizationEnabled,
    toggleLoudnessNormalization,
    isQueueOpen,
    toggleQueue,
    crossfadeDuration,
    setCrossfadeDuration,
    transitionMode,
    setTransitionMode,
    cycleTransitionMode,
    setDominantColors,
    repeatMode,
    toggleRepeatMode,
    queueSource,
    activeStreamSource,
  } = usePlayerStore();

  const { isLoading, togglePlay, seek } = useAudioPlayer();
  const { data: favorites } = useFavorites();
  const addFavorite = useAddFavorite();
  const removeFavorite = useRemoveFavorite();

  const { isDownloaded, isDownloading, downloadTrack, removeTrack } = useOfflineSync();
  const currentTrackId = currentTrack ? (currentTrack.providerTrackId || currentTrack.id) : null;
  const downloaded = currentTrackId ? isDownloaded(currentTrackId) : false;
  const downloading = currentTrackId ? isDownloading(currentTrackId) : false;

  const handleToggleRepeat = () => {
    toggleRepeatMode();
    const nextMode = repeatMode === 'off' ? 'all' : repeatMode === 'all' ? 'one' : 'off';
    if (nextMode === 'all') {
      toast.success('Repeat All enabled');
    } else if (nextMode === 'one') {
      toast.success('Repeat Current Track enabled');
    } else {
      toast.info('Repeat disabled');
    }
  };

  const handleToggleDownload = async (e: React.MouseEvent) => {
    e.stopPropagation();
    setIsMenuOpen(false);
    if (!currentTrack || !currentTrackId) return;
    if (downloaded) {
      await removeTrack(currentTrackId);
    } else {
      await downloadTrack(currentTrack);
    }
  };

  const { data: lyricsData, isLoading: isLyricsLoading } = useLyrics(
    currentTrack?.title,
    currentTrack?.artist,
    currentTrack?.duration
  );
  const hasLyrics = !!lyricsData && lyricsData.lyrics && lyricsData.lyrics.length > 0;

  const isFavorite = Boolean(
    currentTrack && (
      (queueSource?.type === 'favorites') ||
      favorites?.some((f) => isSameTrack(f, currentTrack))
    )
  );

  // Close 3-dots menu on click outside
  useEffect(() => {
    const handleClickOutside = (e: MouseEvent) => {
      if (menuRef.current && !menuRef.current.contains(e.target as Node)) {
        setIsMenuOpen(false);
      }
    };
    if (isMenuOpen) {
      document.addEventListener('mousedown', handleClickOutside);
    }
    return () => document.removeEventListener('mousedown', handleClickOutside);
  }, [isMenuOpen]);

  // Extract and sync dominant colors globally
  const dominantColors = useCoverColors(currentTrack?.albumArt);
  const isSpiderMan = useMemo(
    () =>
      isSpiderManTrack(
        currentTrack?.title,
        currentTrack?.artist,
        (currentTrack as any)?.album
      ),
    [currentTrack?.title, currentTrack?.artist, (currentTrack as any)?.album]
  );
  useEffect(() => {
    setDominantColors(dominantColors);
  }, [dominantColors, setDominantColors]);

  // Reset cover error on track change
  const trackId = currentTrack ? (currentTrack.providerTrackId || currentTrack.id || currentTrack.title) : '';
  useEffect(() => {
    setCoverFailed(false);
  }, [trackId]);

  // Instant resolved cover from state or synchronous cache (0ms)
  const resolvedCover = useMemo(() => {
    if (!currentTrack) return null;
    if (currentTrack.albumArt && !coverFailed && !currentTrack.albumArt.includes('ytimg.com')) {
      return currentTrack.albumArt;
    }
    const cached = getCachedArtwork(currentTrack.title, currentTrack.artist);
    if (cached) return cached;
    return currentTrack.albumArt || null;
  }, [currentTrack, coverFailed]);

  // Fast iTunes High-Resolution Album Artwork Enrichment
  useEffect(() => {
    if (!currentTrack) return;
    const isLowRes = !currentTrack.albumArt || currentTrack.albumArt.includes('ytimg.com');
    if (isLowRes) {
      // 1. Instant check from local cache
      const cached = getCachedArtwork(currentTrack.title, currentTrack.artist);
      if (cached) {
        usePlayerStore.setState((state) => {
          if (
            state.currentTrack &&
            (state.currentTrack.id === currentTrack.id ||
              state.currentTrack.title === currentTrack.title)
          ) {
            return {
              currentTrack: { ...state.currentTrack, albumArt: cached },
              queue: state.queue.map((t) =>
                t.id === currentTrack.id || t.title === currentTrack.title
                  ? { ...t, albumArt: cached }
                  : t
              ),
            };
          }
          return state;
        });
        return;
      }

      // 2. Query Apple CDN
      fetchFastItunesArtwork(currentTrack.title, currentTrack.artist).then((highResArt) => {
        if (highResArt) {
          usePlayerStore.setState((state) => {
            if (
              state.currentTrack &&
              (state.currentTrack.id === currentTrack.id ||
                state.currentTrack.title === currentTrack.title)
            ) {
              return {
                currentTrack: { ...state.currentTrack, albumArt: highResArt },
                queue: state.queue.map((t) =>
                  t.id === currentTrack.id || t.title === currentTrack.title
                    ? { ...t, albumArt: highResArt }
                    : t
                ),
              };
            }
            return state;
          });
        }
      });
    }
  }, [currentTrack?.title, currentTrack?.artist]);

  const handleFavoriteToggle = () => {
    if (!currentTrack) return;
    const trackId = currentTrack.providerTrackId || currentTrack.id || '';
    if (isFavorite) {
      const matchedFav = favorites?.find((f) => isSameTrack(f, currentTrack));
      const favId = matchedFav?.providerTrackId || matchedFav?.id || trackId;
      removeFavorite.mutate(favId, {
        onSuccess: () => toast.success('Removed from favorites'),
      });
    } else {
      addFavorite.mutate(currentTrack, {
        onSuccess: () => toast.success('Added to favorites'),
      });
    }
  };

  const [isDraggingVolume, setIsDraggingVolume] = useState(false);

  const handleVolumePointerDown = (e: React.PointerEvent<HTMLDivElement>) => {
    (e.target as HTMLElement).setPointerCapture?.(e.pointerId);
    setIsDraggingVolume(true);
    const bounds = e.currentTarget.getBoundingClientRect();
    const percent = (e.clientX - bounds.left) / bounds.width;
    setVolume(Math.max(0, Math.min(1, percent)));
  };

  const handleVolumePointerMove = (e: React.PointerEvent<HTMLDivElement>) => {
    if (!isDraggingVolume) return;
    const bounds = e.currentTarget.getBoundingClientRect();
    const percent = (e.clientX - bounds.left) / bounds.width;
    setVolume(Math.max(0, Math.min(1, percent)));
  };

  const handleVolumePointerUp = (e: React.PointerEvent<HTMLDivElement>) => {
    (e.target as HTMLElement).releasePointerCapture?.(e.pointerId);
    setIsDraggingVolume(false);
  };

  const toggleMute = () => {
    if (volume > 0) setVolume(0);
    else setVolume(1);
  };

  const [isAudioFxOpen, setIsAudioFxOpen] = useState(false);
  const audioFxRef = useRef<HTMLDivElement>(null);

  useEffect(() => {
    const handleOutsideClick = (e: MouseEvent) => {
      if (audioFxRef.current && !audioFxRef.current.contains(e.target as Node)) {
        setIsAudioFxOpen(false);
      }
    };
    if (isAudioFxOpen) {
      document.addEventListener('mousedown', handleOutsideClick);
    }
    return () => document.removeEventListener('mousedown', handleOutsideClick);
  }, [isAudioFxOpen]);

  const cycleCrossfade = () => {
    const durations = [0, 3, 5, 7, 10];
    const currentIndex = durations.indexOf(crossfadeDuration);
    const nextDuration = durations[(currentIndex + 1) % durations.length];
    setCrossfadeDuration(nextDuration);
    if (nextDuration === 0) {
      toast.info('MELØ Osmosis disabled');
    } else {
      toast.success(`MELØ Osmosis set to ${nextDuration}s`);
    }
  };

  const toggleNowPlaying = () => {
    if (isNowPlaying) {
      setIsNowPlayingClosing(true);
      const dest = previousPath && previousPath !== '/now-playing' ? previousPath : '/';
      setTimeout(() => {
        router.push(dest);
        setTimeout(() => setIsNowPlayingClosing(false), 150);
      }, 320);
    } else {
      setPreviousPath(pathname);
      router.push('/now-playing');
    }
  };

  const handleCopyLink = () => {
    if (!currentTrack) return;
    if (typeof window !== 'undefined') {
      navigator.clipboard.writeText(window.location.href);
      toast.success('Track link copied to clipboard');
      setIsMenuOpen(false);
    }
  };

  return (
    <div className="relative z-50 select-none">
      <AnimatePresence mode="wait">
        {shouldShowPlayerBar && (
          <motion.div
            key="player-bar-bottom-dock"
            initial={{ y: 90, opacity: 0, scale: 0.98 }}
            animate={{ y: 0, opacity: 1, scale: 1 }}
            exit={{ y: 90, opacity: 0, scale: 0.98 }}
            transition={{ type: 'spring', stiffness: 320, damping: 28, mass: 0.75 }}
            className="relative px-4 pb-4 pt-0"
          >
            {/* ── Apple iOS Liquid Glass Ambient Backdrop (Directly behind the Music Bar) ── */}
      {resolvedCover && !coverFailed ? (
        <div className="absolute inset-x-4 bottom-4 top-0 rounded-2xl overflow-hidden pointer-events-none z-0">
          <div
            className="absolute -inset-10 bg-cover bg-center filter blur-[20px] opacity-90 scale-110 transition-all duration-700 transform-gpu will-change-transform"
            style={{ backgroundImage: `url(${resolvedCover})` }}
          />
          {/* Subtle translucent scrim to maintain contrast while showing album art blurly */}
          <div className="absolute inset-0 bg-black/20" />
        </div>
      ) : (
        <div className="absolute inset-x-4 bottom-4 top-0 rounded-2xl overflow-hidden pointer-events-none z-0">
          <div className="absolute -inset-10 bg-zinc-900/20 blur-[20px]" />
          <div className="absolute inset-0 bg-zinc-950/40" />
        </div>
      )}

      {/* Refined Dock with Liquid Glass Optics */}
      <div
        className={`relative z-10 min-h-[86px] py-3 liquid-glass-dock rounded-2xl flex items-center justify-between px-4 sm:px-6 transition-all duration-300 transform-gpu will-change-transform ${
          cinemaMode ? 'bg-black/60 border border-white/10' : ''
        } ${
          isSpiderMan
            ? 'shadow-[0_0_24px_-6px_rgba(225,29,72,0.35),0_0_24px_-6px_rgba(37,99,235,0.35)]'
            : ''
        }`}
        style={{
          WebkitBackdropFilter: 'blur(20px) saturate(140%)',
          backdropFilter: 'blur(20px) saturate(140%)',
        }}
      >
        {/* Spider-Man Top Accent Border Glow */}
        <div
          className={`pointer-events-none absolute top-0 inset-x-4 h-[2px] rounded-full transition-opacity duration-300 ${
            isSpiderMan ? 'opacity-100' : 'opacity-0'
          }`}
          style={{
            background: 'linear-gradient(90deg, #E11D48 0%, #2563EB 100%)',
            boxShadow: '0 0 12px rgba(225, 29, 72, 0.7), 0 0 12px rgba(37, 99, 235, 0.7)',
          }}
        />
        {/* ── Left Section: Track Info, Favorite & 3-Dots Menu ──────────── */}
        <div className="w-[30%] sm:w-[26%] max-w-[240px] flex items-center gap-2 sm:gap-2.5 min-w-0 shrink-0">
          {/* Clickable Album Thumbnail (Opens Now Playing) */}
          <div
            onClick={toggleNowPlaying}
            className="relative w-11 h-11 rounded-xl overflow-hidden bg-white/5 border border-white/10 shadow-sm shrink-0 group cursor-pointer hover:border-primary/50 transition-all hover:scale-105 active:scale-95"
            title={isNowPlaying ? 'Now Playing screen open' : 'Click to open Now Playing'}
          >
            {resolvedCover && !coverFailed ? (
              <img
                key={resolvedCover}
                src={resolvedCover}
                alt=""
                fetchPriority="high"
                loading="eager"
                decoding="async"
                className="w-full h-full object-cover transition-transform duration-500 group-hover:scale-105"
                onError={(e) => {
                  const target = e.currentTarget;
                  // If YouTube maxres/sd thumbnail fails, fallback to hqdefault immediately
                  if (target.src.includes('maxresdefault.jpg') || target.src.includes('sddefault.jpg')) {
                    target.src = target.src.replace('/maxresdefault.jpg', '/hqdefault.jpg').replace('/sddefault.jpg', '/hqdefault.jpg');
                    return;
                  }
                  // Otherwise trigger iTunes lookup or fallback
                  fetchFastItunesArtwork(currentTrack?.title || '', currentTrack?.artist).then((highRes) => {
                    if (highRes) {
                      usePlayerStore.setState((s) => s.currentTrack ? ({ currentTrack: { ...s.currentTrack, albumArt: highRes } }) : s);
                    } else {
                      setCoverFailed(true);
                    }
                  }).catch(() => setCoverFailed(true));
                }}
              />
            ) : (
              <div className="w-full h-full flex items-center justify-center bg-zinc-900 border border-white/5">
                <Disc className="w-5 h-5 text-white/40 group-hover:text-primary transition-colors" />
              </div>
            )}
            <div className="absolute inset-0 bg-black/20 opacity-0 group-hover:opacity-100 transition-opacity flex items-center justify-center">
              <ChevronUp className="w-3.5 h-3.5 text-white" />
            </div>
          </div>

          {/* Title & Artist */}
          <div className="flex flex-col min-w-0 justify-center flex-1">
            <div className="flex items-center gap-2 min-w-0">
              {currentTrack && (
                <div className="shrink-0 flex items-center" title={isPlaying ? 'Playing' : 'Paused'}>
                  <EqualizerBars isPlaying={isPlaying} size="xs" />
                </div>
              )}
              <span
                onClick={toggleNowPlaying}
                className="text-sm font-semibold text-white truncate tracking-tight hover:text-amber-200 transition-colors cursor-pointer"
                title={currentTrack?.title || 'No track playing'}
              >
                {currentTrack?.title || 'No track selected'}
              </span>
            </div>

            <div className="text-xs text-zinc-400 truncate mt-0.5">
              {currentTrack?.artist ? (
                <Link
                  href={`/artist/${encodeURIComponent(currentTrack.artist.split(/[,&]/)[0].trim())}`}
                  className="hover:text-white hover:underline transition-colors"
                >
                  {currentTrack.artist}
                </Link>
              ) : (
                'Choose a song to start listening'
              )}
            </div>
          </div>

          {/* Quick Actions (Favorite & 3-Dots Menu) beside track info */}
          {currentTrack && (
            <div className="flex items-center gap-1 shrink-0 ml-1">
              {/* Favorite Heart Button with Haptic Spring Pop */}
              <motion.button
                whileHover={{ scale: 1.15 }}
                whileTap={{ scale: 0.82 }}
                animate={isFavorite ? { scale: [1, 1.32, 0.92, 1] } : { scale: 1 }}
                transition={{ duration: 0.28, ease: 'easeOut' }}
                onClick={handleFavoriteToggle}
                className="p-1.5 text-zinc-400 hover:text-white transition-colors cursor-pointer"
                title={isFavorite ? 'Remove from Favorites' : 'Add to Favorites'}
              >
                <Heart className={`w-4 h-4 ${isFavorite ? 'fill-primary text-primary' : ''}`} />
              </motion.button>

              {/* 3-Dots Options Menu Button */}
              <div className="relative" ref={menuRef}>
                <button
                  onClick={() => setIsMenuOpen(!isMenuOpen)}
                  className={`p-1.5 rounded-lg transition-all duration-200 hover:scale-110 active:scale-95 ${
                    isMenuOpen ? 'text-primary bg-white/10' : 'text-zinc-400 hover:text-white'
                  }`}
                  title="More Options"
                >
                  <MoreVertical className="w-4 h-4" />
                </button>

                {/* Liquid Glass Dropdown Popup Menu */}
                {isMenuOpen && (
                  <div
                    className="absolute bottom-12 left-0 w-56 rounded-2xl p-1.5 z-50 overflow-hidden shadow-[0_20px_50px_rgba(0,0,0,0.85)] border border-white/20 animate-in fade-in zoom-in-95 duration-150 transform-gpu will-change-transform"
                    style={{
                      WebkitBackdropFilter: 'blur(20px) saturate(140%)',
                      backdropFilter: 'blur(20px) saturate(140%)',
                      background: 'linear-gradient(135deg, rgba(255, 255, 255, 0.16) 0%, rgba(255, 255, 255, 0.04) 100%), rgba(20, 12, 36, 0.45)',
                    }}
                  >
                    {/* Apple iOS Deep Blurred Album Art inside Dropdown */}
                    {currentTrack?.albumArt && (
                      <div className="absolute -inset-10 overflow-hidden pointer-events-none -z-10">
                        <div
                          className="absolute -inset-8 bg-cover bg-center filter blur-[18px] opacity-85 scale-120 transition-all duration-500"
                          style={{ backgroundImage: `url(${currentTrack.albumArt})` }}
                        />
                        <div className="absolute inset-0 bg-black/25" />
                      </div>
                    )}
                    <button
                      onClick={() => {
                        openPlaylistModal(currentTrack);
                        setIsMenuOpen(false);
                      }}
                      className="w-full flex items-center gap-2.5 px-3 py-2 text-xs font-medium text-zinc-300 hover:text-white hover:bg-white/10 rounded-xl transition-colors"
                    >
                      <Plus className="w-4 h-4 text-primary" />
                      <span>Add to Playlist</span>
                    </button>

                    <button
                      onClick={() => {
                        handleFavoriteToggle();
                        setIsMenuOpen(false);
                      }}
                      className="w-full flex items-center gap-2.5 px-3 py-2 text-xs font-medium text-zinc-300 hover:text-white hover:bg-white/10 rounded-xl transition-colors"
                    >
                      <Heart className={`w-4 h-4 ${isFavorite ? 'fill-primary text-primary' : 'text-zinc-400'}`} />
                      <span>{isFavorite ? 'Remove Favorite' : 'Add to Favorites'}</span>
                    </button>

                    {currentTrack.artist ? (
                      <Link
                        href={`/artist/${encodeURIComponent(currentTrack.artist.split(/[,&]/)[0].trim())}`}
                        onClick={() => setIsMenuOpen(false)}
                        className="w-full flex items-center gap-2.5 px-3 py-2 text-xs font-medium text-zinc-300 hover:text-white hover:bg-white/10 rounded-xl transition-colors"
                      >
                        <User className="w-4 h-4 text-zinc-400" />
                        <span>Go to Artist</span>
                      </Link>
                    ) : null}

                    {currentTrack.albumId ? (
                      <Link
                        href={`/album/${encodeURIComponent(currentTrack.albumId)}`}
                        onClick={() => {
                          rememberAlbumMetadata({
                            id: currentTrack.albumId!,
                            title: currentTrack.album || '',
                            artist: currentTrack.artist,
                            coverUrl: currentTrack.albumArt,
                            provider: currentTrack.provider,
                          });
                          setIsMenuOpen(false);
                        }}
                        className="w-full flex items-center gap-2.5 px-3 py-2 text-xs font-medium text-zinc-300 hover:text-white hover:bg-white/10 rounded-xl transition-colors"
                      >
                        <Disc className="w-4 h-4 text-zinc-400" />
                        <span>Go to Album</span>
                      </Link>
                    ) : null}

                    <div className="w-full h-px bg-white/10 my-1" />

                    <button
                      onClick={handleToggleDownload}
                      disabled={downloading}
                      className="w-full flex items-center gap-2.5 px-3 py-2 text-xs font-medium text-zinc-300 hover:text-white hover:bg-white/10 rounded-xl transition-colors disabled:opacity-50"
                    >
                      {downloaded ? (
                        <>
                          <DownloadCloud className="w-4 h-4 text-cyan-400" />
                          <span className="text-cyan-400">Remove Download</span>
                        </>
                      ) : (
                        <>
                          <Download className="w-4 h-4 text-zinc-400" />
                          <span>{downloading ? 'Downloading...' : 'Download Offline'}</span>
                        </>
                      )}
                    </button>

                    <div className="w-full h-px bg-white/10 my-1" />

                    <button
                      onClick={() => {
                        toggleNowPlaying();
                        setIsMenuOpen(false);
                      }}
                      className="w-full flex items-center gap-2.5 px-3 py-2 text-xs font-medium text-zinc-300 hover:text-white hover:bg-white/10 rounded-xl transition-colors"
                    >
                      <ExternalLink className="w-4 h-4 text-zinc-400" />
                      <span>{isNowPlaying ? 'Minimize Now Playing' : 'Open Now Playing'}</span>
                    </button>

                    <div className="w-full h-px bg-white/10 my-1" />

                    <button
                      onClick={handleCopyLink}
                      className="w-full flex items-center gap-2.5 px-3 py-2 text-xs font-medium text-zinc-300 hover:text-white hover:bg-white/10 rounded-xl transition-colors"
                    >
                      <Share2 className="w-4 h-4 text-zinc-400" />
                      <span>Copy Share Link</span>
                    </button>
                  </div>
                )}
              </div>
            </div>
          )}
        </div>

        {/* ── Center Section: Controls & Aesthetic Zigzag Progress Bar ── */}
        <div className="flex flex-col items-center justify-center flex-1 min-w-0 max-w-2xl px-3 sm:px-6 gap-2 overflow-hidden">
          {/* Playback Button Row */}
          <div className="flex items-center gap-2 sm:gap-3.5 shrink-0">
            {/* Shuffle */}
            <button
              onClick={toggleShuffle}
              className={`hidden md:inline-flex p-1.5 rounded-lg transition-all duration-200 hover:scale-110 active:scale-95 ${
                isShuffle
                  ? 'text-primary'
                  : 'text-zinc-400 hover:text-white'
              }`}
              title={isShuffle ? 'Shuffle is ON (Click to turn OFF)' : 'Shuffle is OFF (Click to turn ON)'}
            >
              <Shuffle className="w-3.5 h-3.5" />
            </button>

            {/* Auto-DJ Infinite Radio */}
            <button
              onClick={toggleAutoplay}
              className={`hidden md:inline-flex p-1.5 rounded-lg transition-all duration-200 hover:scale-110 active:scale-95 ${
                isAutoplayEnabled
                  ? 'text-cyan-400 bg-cyan-500/15 border border-cyan-500/30'
                  : 'text-zinc-500 hover:text-zinc-300'
              }`}
              title={isAutoplayEnabled ? 'Auto-DJ Infinite Radio is ON (Uninterrupted discovery)' : 'Auto-DJ Infinite Radio is OFF (Click to turn ON)'}
            >
              <Radio className="w-3.5 h-3.5" />
            </button>

            {/* Previous Track */}
            <motion.button
              whileHover={{ scale: 1.12 }}
              whileTap={{ scale: 0.86 }}
              onClick={playPrevious}
              className="text-zinc-300 hover:text-white transition-colors p-1 cursor-pointer"
              title="Previous Track"
            >
              <SkipBack className="w-4 h-4 fill-current" />
            </motion.button>

            {/* Minimalist White Play/Pause Button (with Spider-Man crimson/cobalt ring when active) */}
            <motion.button
              whileHover={{ scale: 1.07 }}
              whileTap={{ scale: 0.9 }}
              transition={{ type: 'spring', stiffness: 500, damping: 25 }}
              onClick={togglePlay}
              disabled={!currentTrack || isLoading}
              className={`w-9 h-9 flex items-center justify-center rounded-full bg-white text-black shadow-md hover:bg-zinc-100 transition-all duration-300 disabled:opacity-50 cursor-pointer ${
                isSpiderMan
                  ? 'ring-2 ring-[#E11D48]/80 shadow-[0_0_14px_rgba(225,29,72,0.55),0_0_14px_rgba(37,99,235,0.55)]'
                  : ''
              }`}
              title={isPlaying ? 'Pause' : 'Play'}
            >
              {isLoading ? (
                <div className="w-3.5 h-3.5 border-2 border-slate-900 border-t-transparent rounded-full animate-spin" />
              ) : isPlaying ? (
                <Pause className="w-4 h-4 fill-current" />
              ) : (
                <Play className="w-4 h-4 fill-current translate-x-0.5" />
              )}
            </motion.button>

            {/* Next Track */}
            <motion.button
              whileHover={{ scale: 1.12 }}
              whileTap={{ scale: 0.86 }}
              onClick={() => nextTrack()}
              className="text-zinc-300 hover:text-white transition-colors p-1 cursor-pointer"
              title="Next Track"
            >
              <SkipForward className="w-4 h-4 fill-current" />
            </motion.button>

            {/* Repeat Mode (off -> all -> one -> off) */}
            <button
              onClick={handleToggleRepeat}
              className={`p-1.5 rounded-lg transition-all duration-300 hover:scale-110 active:scale-95 relative ${
                repeatMode !== 'off'
                  ? isSpiderMan
                    ? 'text-[#60A5FA] bg-[#2563EB]/20 border border-[#E11D48]/45 shadow-sm'
                    : 'text-primary bg-primary/15 border border-primary/25 shadow-sm'
                  : 'text-zinc-400 hover:text-white'
              }`}
              title={
                repeatMode === 'all'
                  ? 'Repeat All is ON (Click for Repeat One)'
                  : repeatMode === 'one'
                  ? 'Repeat One Track is ON (Click to turn OFF)'
                  : 'Repeat is OFF (Click to Repeat All)'
              }
            >
              {repeatMode === 'one' ? (
                <Repeat1 className="w-3.5 h-3.5 text-primary stroke-[2.2]" />
              ) : (
                <Repeat className="w-3.5 h-3.5" />
              )}
              {repeatMode === 'all' && (
                <span className="absolute bottom-0.5 right-0.5 w-1.5 h-1.5 rounded-full bg-primary ring-1 ring-black" />
              )}
            </button>
          </div>

          {/* Fluid Liquid Waveform Progression Bar */}
          <div className="w-full min-w-0 overflow-hidden flex items-center justify-center">
            <FluidWavyProgressBar
              onSeek={seek}
              isPlaying={isPlaying}
              height={24}
              compact={true}
              adaptiveColors={isSpiderMan ? ['#E11D48', '#2563EB'] : dominantColors}
            />
          </div>
        </div>

        {/* ── Right Section: Audio Tools & Utilities ────────────── */}
        <div className="flex items-center justify-end gap-1.5 sm:gap-2.5 min-w-0 shrink-0">
          {/* Active Audio Stream Source Switcher Popover */}
          <div className="hidden sm:block">
            <AudioSourceSwitcher />
          </div>

          {/* Unified Sound Studio / Audio FX Quick Dropup Menu */}
          <div className="relative" ref={audioFxRef}>
            <button
              onClick={() => setIsAudioFxOpen(!isAudioFxOpen)}
              className={`flex items-center gap-1.5 px-2.5 py-1 rounded-full text-[11px] font-medium border transition-all duration-200 hover:scale-105 active:scale-95 cursor-pointer ${
                transitionMode === 'osmosis' && crossfadeDuration > 0
                  ? 'bg-cyan-500/15 text-cyan-200 border-cyan-400/30'
                  : crossfadeDuration > 0 || isEqEnabled || isSleepTimerActive
                  ? 'bg-white/10 text-white border-white/20'
                  : 'bg-white/5 text-zinc-400 border-white/10 hover:text-white'
              }`}
              title="Audio Transitions & Sound Studio"
            >
              <Sparkles className={`w-3.5 h-3.5 ${transitionMode === 'osmosis' && crossfadeDuration > 0 ? 'text-cyan-300' : 'text-zinc-300'}`} />
              <span className="font-semibold text-[11px]">
                {transitionMode === 'off' || crossfadeDuration === 0
                  ? 'Fade Off'
                  : transitionMode === 'timed'
                  ? `Fade ${crossfadeDuration}s`
                  : 'Osmosis'}
              </span>
              {(isEqEnabled || isSleepTimerActive) && (
                <span className="w-1.5 h-1.5 rounded-full bg-cyan-400 animate-pulse" />
              )}
            </button>

            {/* Audio FX Popover Dropup */}
            <AnimatePresence>
              {isAudioFxOpen && (
                <motion.div
                  initial={{ opacity: 0, y: 10, scale: 0.95 }}
                  animate={{ opacity: 1, y: 0, scale: 1 }}
                  exit={{ opacity: 0, y: 10, scale: 0.95 }}
                  transition={{ duration: 0.15 }}
                  className="absolute bottom-full right-0 mb-3 w-64 p-3 rounded-2xl liquid-glass-card border border-white/15 shadow-2xl backdrop-blur-2xl z-50 space-y-2 select-none"
                  style={{
                    WebkitBackdropFilter: 'blur(30px) saturate(140%)',
                    backdropFilter: 'blur(30px) saturate(140%)',
                  }}
                >
                  <div className="flex items-center justify-between pb-2 border-b border-white/10">
                    <span className="text-xs font-bold text-white flex items-center gap-1.5">
                      <Sparkles className="w-3.5 h-3.5 text-primary" />
                      Sound Studio
                    </span>
                    <span className="text-[10px] text-zinc-400">High Fidelity</span>
                  </div>

                  {/* Osmosis Crossfade */}
                  <div className="p-2 rounded-xl bg-white/[0.04] space-y-2">
                    <div className="flex items-center justify-between gap-2">
                      <div className="min-w-0">
                        <p className="text-xs font-semibold text-white">Intelligent Osmosis</p>
                        <p className="text-[10px] text-zinc-400">
                          {transitionMode === 'off' || crossfadeDuration === 0
                            ? 'Off · Instant gapless switches'
                            : transitionMode === 'timed'
                            ? `Fade · Fixed ${crossfadeDuration}s overlap`
                            : `Beat & album-aware (${crossfadeDuration}s max)`}
                        </p>
                      </div>
                      {transitionMode !== 'off' && (
                        <button
                          onClick={cycleCrossfade}
                          className="px-2 py-0.5 rounded-md text-[10px] font-bold bg-primary/20 text-amber-200 border border-primary/30 hover:bg-primary/30 transition-all cursor-pointer shrink-0"
                        >
                          {crossfadeDuration}s
                        </button>
                      )}
                    </div>
                    <div className="grid grid-cols-3 gap-1 p-0.5 rounded-lg bg-black/40 border border-white/10">
                      {(
                        [
                          { id: 'off', label: 'Off' },
                          { id: 'timed', label: 'Fade' },
                          { id: 'osmosis', label: 'Osmosis' },
                        ] as const
                      ).map((opt) => (
                        <button
                          key={opt.id}
                          onClick={() => setTransitionMode(opt.id)}
                          className={`py-1 rounded-md text-[10px] font-bold transition-all cursor-pointer ${
                            transitionMode === opt.id
                              ? opt.id === 'osmosis'
                                ? 'bg-cyan-500/25 text-cyan-200 border border-cyan-400/35'
                                : 'bg-white/15 text-white'
                              : 'text-zinc-400 hover:text-white'
                          }`}
                        >
                          {opt.label}
                        </button>
                      ))}
                    </div>
                  </div>

                  {/* 10-Band Graphic Equalizer */}
                  <div className="flex items-center justify-between p-2 rounded-xl bg-white/[0.04] hover:bg-white/[0.08] transition-colors">
                    <div>
                      <p className="text-xs font-semibold text-white">10-Band Equalizer</p>
                      <p className="text-[10px] text-zinc-400">{isEqEnabled ? 'Active • Custom Profile' : 'Bypassed'}</p>
                    </div>
                    <button
                      onClick={() => {
                        setIsAudioFxOpen(false);
                        toggleEqualizerModal();
                      }}
                      className="p-1.5 rounded-lg bg-white/10 hover:bg-white/20 text-white transition-colors cursor-pointer"
                      title="Open Equalizer"
                    >
                      <Sliders className="w-3.5 h-3.5" />
                    </button>
                  </div>

                  {/* EBU R128 Loudness Normalization */}
                  <div className="flex items-center justify-between p-2 rounded-xl bg-white/[0.04] hover:bg-white/[0.08] transition-colors">
                    <div>
                      <p className="text-xs font-semibold text-white flex items-center gap-1">
                        <Activity className="w-3 h-3 text-emerald-400" />
                        Loudness Leveling
                      </p>
                      <p className="text-[10px] text-zinc-400">
                        {isLoudnessNormalizationEnabled ? 'EBU R128 • Auto Balanced' : 'Raw dynamic peaks'}
                      </p>
                    </div>
                    <button
                      onClick={toggleLoudnessNormalization}
                      className={`px-2.5 py-1 rounded-lg text-xs font-bold transition-all cursor-pointer ${
                        isLoudnessNormalizationEnabled
                          ? 'bg-emerald-500/20 text-emerald-300 border border-emerald-500/30'
                          : 'bg-white/10 hover:bg-white/20 text-zinc-400'
                      }`}
                      title={isLoudnessNormalizationEnabled ? 'EBU R128 Normalization Active' : 'Normalization Disabled'}
                    >
                      {isLoudnessNormalizationEnabled ? 'On' : 'Off'}
                    </button>
                  </div>

                  {/* Sleep Timer */}
                  <div className="flex items-center justify-between p-2 rounded-xl bg-white/[0.04] hover:bg-white/[0.08] transition-colors">
                    <div>
                      <p className="text-xs font-semibold text-white">Sleep Timer</p>
                      <p className="text-[10px] text-zinc-400">
                        {isSleepTimerActive
                          ? `${Math.floor(sleepTimerSeconds / 60)}:${(sleepTimerSeconds % 60).toString().padStart(2, '0')} remaining`
                          : 'Smooth audio fadeout'}
                      </p>
                    </div>
                    <button
                      onClick={() => {
                        setIsAudioFxOpen(false);
                        toggleSleepTimerModal();
                      }}
                      className={`p-1.5 rounded-lg transition-colors cursor-pointer ${
                        isSleepTimerActive ? 'bg-cyan-500/20 text-cyan-300' : 'bg-white/10 hover:bg-white/20 text-white'
                      }`}
                      title="Set Sleep Timer"
                    >
                      <Moon className="w-3.5 h-3.5" />
                    </button>
                  </div>
                </motion.div>
              )}
            </AnimatePresence>
          </div>

          {/* Lyrics Button */}
          {isLyricsPage ? (
            <button
              onClick={() => {
                if (typeof window !== 'undefined' && window.history.length > 1) {
                  router.back();
                } else {
                  router.push('/');
                }
              }}
              className="p-1.5 rounded-lg flex items-center justify-center hover:scale-110 active:scale-95 text-primary bg-primary/20 transition-all cursor-pointer"
              title="Minimize Lyrics"
            >
              <Mic2 className="w-4.5 h-4.5 text-primary" />
            </button>
          ) : (
            <Link
              href="/lyrics"
              className="p-1.5 rounded-lg flex items-center justify-center hover:scale-110 active:scale-95 transition-all text-zinc-400 hover:text-white cursor-pointer"
              title="Lyrics"
            >
              <Mic2 className="w-4.5 h-4.5" />
            </Link>
          )}

          {/* Playback Queue Drawer */}
          <button
            onClick={toggleQueue}
            className={`p-1.5 rounded-lg transition-all duration-200 hover:scale-110 active:scale-95 ${
              isQueueOpen
                ? 'text-primary bg-primary/20'
                : 'text-zinc-400 hover:text-white'
            }`}
            title="Queue"
          >
            <ListMusic className="w-4.5 h-4.5" />
          </button>

          {/* Subtle Vertical Divider */}
          <div className="hidden sm:block w-px h-4 bg-white/10 mx-0.5" />


          {/* Volume Control */}
          <div className="flex items-center gap-1.5 sm:gap-2">
            <button
              onClick={toggleMute}
              className="text-zinc-400 hover:text-white transition-colors"
              title={volume === 0 ? 'Unmute' : 'Mute'}
            >
              {volume === 0 ? <VolumeX className="w-4.5 h-4.5" /> : <Volume2 className="w-4.5 h-4.5" />}
            </button>
            <div
              className="hidden sm:block w-16 lg:w-20 h-1.5 bg-white/10 rounded-full overflow-hidden cursor-pointer group relative shadow-inner"
              onPointerDown={handleVolumePointerDown}
              onPointerMove={handleVolumePointerMove}
              onPointerUp={handleVolumePointerUp}
              onPointerCancel={handleVolumePointerUp}
              onDoubleClick={toggleMute}
              title={`Volume: ${Math.round(volume * 100)}%`}
            >
              <div
                className="absolute top-0 left-0 h-full bg-zinc-200 group-hover:bg-primary rounded-full transition-colors"
                style={{ width: `${volume * 100}%` }}
              />
            </div>
          </div>

          {/* Subtle Vertical Divider */}
          <div className="w-px h-4 bg-white/10 mx-0.5" />

          {/* ── Bidirectional Now Playing Arrow Button ─────────────── */}
          <button
            onClick={toggleNowPlaying}
            className={`p-2 rounded-xl transition-all duration-200 hover:scale-110 active:scale-95 border cursor-pointer ${
              isNowPlaying
                ? 'bg-white/15 text-white border-white/25'
                : 'liquid-glass-pill text-zinc-300 hover:text-white'
            }`}
            title={
              isNowPlaying
                ? 'Minimize - Return to previous page'
                : 'Open Now Playing screen'
            }
          >
            {isNowPlaying ? (
              <ChevronDown className="w-4.5 h-4.5 text-white" />
            ) : (
              <ChevronUp className="w-4.5 h-4.5 text-zinc-300 group-hover:text-white transition-colors" />
            )}
          </button>
        </div>
      </div>
          </motion.div>
        )}
      </AnimatePresence>

      {/* Feature Modals */}
      <EqualizerModal />
      <SleepTimerModal />
    </div>
  );
}
