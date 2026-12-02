import React, { useState, useMemo, useEffect } from 'react';
import {
  Link,
  useRouter,
  usePlayerStore,
  getTrackId,
  useUIStore,
  useEqualizerStore,
  useSleepTimerStore,
  useAudioPlayer,
  useFavorites,
  useAddFavorite,
  useRemoveFavorite,
  useLyrics,
  MusicReactiveOrbVisualizer,
  addAlpha,
  useCoverColors,
  EqualizerBars,
  LyricsView,
  AnimatedLyricsStage,
  NowPlayingProgressBar,
  fetchFastItunesArtwork,
  getCachedArtwork,
  TurntableVisualizer,
  isSameTrack,
  AudioSourceSwitcher,
  isSpiderManTrack,
  rememberAlbumMetadata,
} from '@melo/ui';
import {
  Play,
  Pause,
  SkipBack,
  SkipForward,
  Shuffle,
  Infinity as InfinityIcon,
  Heart,
  Plus,
  Radio,
  Mic2,
  Sparkles,
  CornerDownRight,
  X,
  Music2,
  Disc3,
  Share2,
  Check,
  Volume2,
  VolumeX,
  Waves,
  Sliders,
  Moon,
  ChevronUp,
  ChevronDown,
  Repeat,
  Repeat1,
} from 'lucide-react';
import { toast } from 'sonner';
import { motion, AnimatePresence } from 'framer-motion';

function formatDuration(seconds?: number): string {
  if (!seconds || isNaN(seconds) || seconds < 0) return '0:00';
  const mins = Math.floor(seconds / 60);
  const secs = Math.floor(seconds % 60);
  return `${mins}:${secs.toString().padStart(2, '0')}`;
}

export function NowPlayingPage() {
  const router = useRouter();
  const [activeTab, setActiveTab] = useState<'upnext' | 'lyrics' | 'related'>('upnext');
  const [copied, setCopied] = useState(false);

  const {
    currentTrack,
    queue,
    currentIndex,
    isPlaying,
    isShuffle,
    isAutoplayEnabled,
    queueSource,
    volume,
    setVolume,
    toggleShuffle,
    toggleAutoplay,
    jumpToIndex,
    removeFromQueue,
    clearQueue,
    playNext,
    nextTrack,
    playPrevious,
    crossfadeDuration,
    setCrossfadeDuration,
    dominantColors,
    setDominantColors,
    repeatMode,
    toggleRepeatMode,
    reorderQueue,
  } = usePlayerStore();

  const [coverFailed, setCoverFailed] = useState(false);
  const trackId = currentTrack ? (currentTrack.providerTrackId || currentTrack.id || currentTrack.title) : '';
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
    setCoverFailed(false);
  }, [trackId]);

  // Fast iTunes High-Resolution Album Artwork Enrichment
  useEffect(() => {
    if (!currentTrack) return;
    const isLowRes = !currentTrack.albumArt || currentTrack.albumArt.includes('ytimg.com');
    if (isLowRes) {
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

  const extractedColors = useCoverColors(currentTrack?.albumArt);
  useEffect(() => {
    if (extractedColors) {
      setDominantColors(extractedColors);
    }
  }, [extractedColors, setDominantColors]);

  const {
    openPlaylistModal,
    openVisualizer,
    previousPath,
    isNowPlayingClosing,
    setIsNowPlayingClosing,
    nowPlayingVisualizer,
    setNowPlayingVisualizer,
    areAnimationsEnabled,
  } = useUIStore();
  const [isExiting, setIsExiting] = useState(false);
  const { toggleModal: toggleEqualizerModal, isEnabled: isEqEnabled } = useEqualizerStore();
  const {
    isActive: isSleepTimerActive,
    remainingSeconds: sleepTimerSeconds,
    toggleModal: toggleSleepTimerModal,
  } = useSleepTimerStore();

  const { isLoading, togglePlay, seek } = useAudioPlayer();
  const { data: favorites } = useFavorites();
  const addFavorite = useAddFavorite();
  const removeFavorite = useRemoveFavorite();

  // Lyrics query
  const { data: lyricsData, isLoading: isLyricsLoading } = useLyrics(
    currentTrack?.title,
    currentTrack?.artist,
    currentTrack?.duration
  );

  const isFavorite = Boolean(
    currentTrack && (
      (queueSource?.type === 'favorites') ||
      favorites?.some((f) => isSameTrack(f, currentTrack))
    )
  );

  const handleToggleRepeat = () => {
    toggleRepeatMode();
    const nextMode = repeatMode === 'off' ? 'all' : repeatMode === 'all' ? 'one' : 'off';
    if (nextMode === 'all') {
      toast.success('Repeat All enabled', { icon: '🔁' });
    } else if (nextMode === 'one') {
      toast.success('Repeat Current Track enabled', { icon: '🔂' });
    } else {
      toast.info('Repeat disabled');
    }
  };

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

  const handleShare = () => {
    if (!currentTrack) return;
    if (typeof window !== 'undefined') {
      navigator.clipboard.writeText(window.location.href);
      setCopied(true);
      toast.success('Now playing link copied to clipboard');
      setTimeout(() => setCopied(false), 2000);
    }
  };

  const [prevVolume, setPrevVolume] = useState(volume || 1);
  const toggleMute = () => {
    if (volume > 0) {
      setPrevVolume(volume);
      setVolume(0);
    } else {
      setVolume(prevVolume || 0.8);
    }
  };

  const [isDraggingVolume, setIsDraggingVolume] = useState(false);

  const handleVolumePointerDown = (e: React.PointerEvent<HTMLDivElement>) => {
    (e.target as HTMLElement).setPointerCapture?.(e.pointerId);
    setIsDraggingVolume(true);
    const bounds = e.currentTarget.getBoundingClientRect();
    const percent = Math.max(0, Math.min(1, (e.clientX - bounds.left) / bounds.width));
    setVolume(percent);
  };

  const handleVolumePointerMove = (e: React.PointerEvent<HTMLDivElement>) => {
    if (!isDraggingVolume) return;
    const bounds = e.currentTarget.getBoundingClientRect();
    const percent = Math.max(0, Math.min(1, (e.clientX - bounds.left) / bounds.width));
    setVolume(percent);
  };

  const handleVolumePointerUp = (e: React.PointerEvent<HTMLDivElement>) => {
    (e.target as HTMLElement).releasePointerCapture?.(e.pointerId);
    setIsDraggingVolume(false);
  };

  const cycleCrossfade = () => {
    const durations = [0, 3, 5, 7, 10];
    const curIdx = durations.indexOf(crossfadeDuration);
    const nextDuration = durations[(curIdx + 1) % durations.length];
    setCrossfadeDuration(nextDuration);
    if (nextDuration === 0) {
      toast.info('MELØ Osmosis disabled');
    } else {
      toast.success(`MELØ Osmosis set to ${nextDuration}s`);
    }
  };

  const handleExitNowPlaying = () => {
    if (isExiting) return;
    setIsExiting(true);
    setIsNowPlayingClosing(true);
    const hasValidPrev = previousPath && previousPath !== '/now-playing';
    setTimeout(() => {
      if (hasValidPrev) {
        router.back();
      } else {
        router.push('/');
      }
      setTimeout(() => {
        setIsNowPlayingClosing(false);
        setIsExiting(false);
      }, 150);
    }, 320);
  };

  // Segregate upcoming queue into User Queue (Up Next) and Autoplay
  const upcomingWithIndex = useMemo(() => {
    return queue
      .map((track, idx) => ({ track, actualIndex: idx }))
      .slice(currentIndex + 1);
  }, [queue, currentIndex]);

  const userQueueItems = useMemo(
    () => upcomingWithIndex.filter(({ track }) => !track.isAutoplay),
    [upcomingWithIndex]
  );

  const autoplayItems = useMemo(
    () => upcomingWithIndex.filter(({ track }) => !!track.isAutoplay),
    [upcomingWithIndex]
  );

  // Derive human-readable Playing from title
  const playingFromTitle = useMemo(() => {
    if (queueSource?.name) return queueSource.name;
    if (currentTrack?.album) return currentTrack.album;
    if (currentTrack?.artist) return `${currentTrack.artist} Radio`;
    return 'MELØ Music';
  }, [queueSource, currentTrack]);

  // If no track is loaded, show welcoming fallback
  if (!currentTrack) {
    return (
      <div className="flex flex-col items-center justify-center min-h-[70vh] p-8 text-center select-none">
        <div className="w-24 h-24 rounded-full bg-zinc-900/60 border border-amber-500/20 flex items-center justify-center mb-6 shadow-2xl">
          <Disc3 className="w-12 h-12 text-primary animate-spin-slow" />
        </div>
        <h2 className="text-2xl font-bold text-white mb-2">Nothing is playing right now</h2>
        <p className="text-sm text-zinc-400 max-w-md mb-6">
          Pick a song, album, or playlist from your home feed or library to immerse in the full Now Playing experience.
        </p>
        <Link
          href="/"
          className="px-6 py-2.5 rounded-full bg-primary text-black font-semibold text-sm hover:scale-105 active:scale-95 transition-all shadow-lg"
        >
          Explore Music
        </Link>
      </div>
    );
  }

  return (
    <motion.div
      initial={areAnimationsEnabled ? { y: 20, opacity: 0, scale: 0.985 } : false}
      animate={isExiting ? { y: 24, opacity: 0, scale: 0.98 } : { y: 0, opacity: 1, scale: 1 }}
      transition={{ duration: 0.2, ease: [0.22, 1, 0.36, 1] }}
      className="relative isolate min-h-[calc(100vh-4.5rem)] h-auto lg:h-[calc(100vh-4.5rem)] max-h-none lg:max-h-[calc(100vh-4.5rem)] flex flex-col lg:flex-row gap-6 lg:gap-8 p-4 md:p-6 lg:p-8 overflow-y-auto lg:overflow-hidden select-none transform-gpu"
    >
      {/* ── Dynamic Cover Art Color Transition Background (Restored) ── */}
      <div className="absolute inset-0 pointer-events-none overflow-hidden -z-10 select-none">
        <AnimatePresence mode="popLayout">
          {currentTrack.albumArt ? (
            <motion.div
              key={getTrackId(currentTrack) || currentTrack.title}
              initial={{ opacity: 0 }}
              animate={{ opacity: 0.8 }}
              exit={{ opacity: 0 }}
              transition={{ duration: 0.3, ease: 'easeInOut' }}
              className="absolute -inset-24 bg-cover bg-center scale-125 filter blur-[32px] saturate-[150%] transform-gpu"
              style={{ backgroundImage: `url(${currentTrack.albumArt})`, contain: 'strict' }}
            />
          ) : (
            <motion.div
              key="fallback-ambient"
              initial={{ opacity: 0 }}
              animate={{ opacity: 1 }}
              exit={{ opacity: 0 }}
              className="absolute inset-0 bg-gradient-to-br from-zinc-900/60 via-zinc-950/90 to-black"
            />
          )}
        </AnimatePresence>

        {/* Dynamic Vignette for depth */}
        <div className="absolute inset-0 bg-[radial-gradient(ellipse_at_center,transparent_0%,rgba(0,0,0,0.5)_100%)] pointer-events-none" />
        <div className="absolute inset-0 bg-gradient-to-b from-black/40 via-zinc-950/60 to-zinc-950/90 pointer-events-none" />
      </div>

      {/* ── Left Half: Centerpiece & Living Player Controls ── */}
      <div className="flex-1 flex flex-col justify-between min-w-0 py-2 relative z-10 min-h-[460px] lg:min-h-0 shrink-0 lg:shrink overflow-visible lg:overflow-y-auto scrollbar-none pr-1">
        {/* 1. Top Status Badge & Visualizer Switcher */}
        <motion.div
          initial={{ opacity: 0, y: -20 }}
          animate={isExiting ? { opacity: 0, y: 30 } : { opacity: 1, y: 0 }}
          transition={{ type: 'spring', stiffness: 350, damping: 25 }}
          className="flex items-center justify-between w-full max-w-[500px] mx-auto px-2"
        >
          <div className="flex items-center gap-2 px-3 py-1 rounded-full bg-white/10 border border-white/15 text-[11px] font-bold uppercase tracking-wider text-white/90 backdrop-blur-md shadow-sm">
            <EqualizerBars isPlaying={isPlaying} size="xs" />
            <span>Now Playing</span>
          </div>

          {/* 1-Click Visualizer Switcher: Vinyl Turntable vs Chromatic Orb */}
          <div className="flex items-center p-0.5 rounded-full bg-black/60 border border-white/10 backdrop-blur-md">
            <button
              onClick={() => {
                setNowPlayingVisualizer('turntable');
                toast.success('Visualizer: Vinyl Gramophone active 💿');
              }}
              className={`px-3 py-0.5 rounded-full text-[10px] font-bold transition-all duration-200 flex items-center gap-1 cursor-pointer ${
                nowPlayingVisualizer !== 'orb'
                  ? 'bg-white text-zinc-950 shadow-sm'
                  : 'text-zinc-400 hover:text-white'
              }`}
              title="Vinyl Gramophone"
            >
              <span>💿</span>
              <span>Vinyl</span>
            </button>
            <button
              onClick={() => {
                setNowPlayingVisualizer('orb');
                toast.success('Visualizer: Chromatic Orb active 🔮');
              }}
              className={`px-3 py-0.5 rounded-full text-[10px] font-bold transition-all duration-200 flex items-center gap-1 cursor-pointer ${
                nowPlayingVisualizer === 'orb'
                  ? 'bg-white text-zinc-950 shadow-sm'
                  : 'text-zinc-400 hover:text-white'
              }`}
              title="Orb Visualizer"
            >
              <span>🔮</span>
              <span>Orb</span>
            </button>
          </div>

          <div className="text-xs text-zinc-400 font-medium truncate max-w-[140px] hidden sm:block" title={playingFromTitle}>
            {playingFromTitle}
          </div>
        </motion.div>

        {/* 2. Centerpiece: Vinyl Gramophone vs Chromatic Orb */}
        <div className="relative w-full max-w-[480px] h-60 sm:h-64 mx-auto flex items-center justify-center my-1 group">
          {nowPlayingVisualizer === 'orb' ? (
            <MusicReactiveOrbVisualizer
              track={currentTrack}
              isPlaying={isPlaying}
              size={155}
            />
          ) : (
            <TurntableVisualizer
              coverUrl={currentTrack.albumArt || ''}
              isPlaying={isPlaying}
              trackKey={trackId}
            />
          )}
        </div>

        {/* 3. Track Details & Action Pills */}
        <motion.div
          initial={{ opacity: 0, y: 55, scale: 0.9 }}
          animate={isExiting ? { opacity: 0, y: 80, scale: 0.85 } : { opacity: 1, y: 0, scale: 1 }}
          transition={{ type: 'spring', stiffness: 360, damping: 24, delay: isExiting ? 0 : 0.12 }}
          className="w-full max-w-[500px] mx-auto flex flex-col items-center text-center mt-1"
        >
          <div className="flex items-center gap-2 max-w-full">
            <h1
              className="text-2xl sm:text-3xl font-black text-white tracking-tight truncate hover:text-zinc-200 transition-colors"
              title={currentTrack.title}
            >
              {currentTrack.title}
            </h1>
            {currentTrack.explicit && (
              <span className="px-1.5 py-0.5 text-[10px] font-bold uppercase rounded bg-white/20 text-white/90">
                E
              </span>
            )}
          </div>

          <div className="text-sm sm:text-base text-zinc-300 mt-1 truncate max-w-full">
            {currentTrack.artist ? (
              <Link
                href={`/artist/${encodeURIComponent(currentTrack.artist.split(/[,&]/)[0].trim())}`}
                className="hover:text-amber-300 hover:underline transition-colors font-medium"
              >
                {currentTrack.artist}
              </Link>
            ) : (
              'Unknown Artist'
            )}
            {currentTrack.album && (
              <span className="text-zinc-500 font-normal">
                {' '}
                •{' '}
                {currentTrack.albumId ? (
                  <Link
                    href={`/album/${encodeURIComponent(currentTrack.albumId)}`}
                    onClick={() =>
                      rememberAlbumMetadata({
                        id: currentTrack.albumId!,
                        title: currentTrack.album || '',
                        artist: currentTrack.artist,
                        coverUrl: currentTrack.albumArt,
                        provider: currentTrack.provider,
                      })
                    }
                    className="hover:text-white transition-colors"
                  >
                    {currentTrack.album}
                  </Link>
                ) : (
                  currentTrack.album
                )}
              </span>
            )}
          </div>

          {/* Action Pills Row */}
          <div className="flex items-center gap-3 mt-3">
            <motion.button
              whileHover={{ scale: 1.15, y: -2 }}
              whileTap={{ scale: 0.9 }}
              onClick={handleFavoriteToggle}
              className={`p-2 rounded-full border transition-all duration-200 cursor-pointer ${
                isFavorite
                  ? 'bg-white/15 border-white/30 text-white'
                  : 'liquid-glass-pill text-zinc-400 hover:text-white'
              }`}
              title={isFavorite ? 'Remove from Favorites' : 'Add to Favorites'}
            >
              <Heart className={`w-4 h-4 ${isFavorite ? 'fill-white' : ''}`} />
            </motion.button>

            <motion.button
              whileHover={{ scale: 1.15, y: -2 }}
              whileTap={{ scale: 0.9 }}
              onClick={() => openPlaylistModal(currentTrack)}
              className="p-2 rounded-full liquid-glass-pill text-zinc-400 hover:text-white transition-all cursor-pointer"
              title="Add to Playlist"
            >
              <Plus className="w-4 h-4" />
            </motion.button>

            <motion.button
              whileHover={{ scale: 1.15, y: -2 }}
              whileTap={{ scale: 0.9 }}
              onClick={handleShare}
              className="p-2 rounded-full liquid-glass-pill text-zinc-400 hover:text-white transition-all cursor-pointer"
              title="Copy link"
            >
              {copied ? <Check className="w-4 h-4 text-primary" /> : <Share2 className="w-4 h-4" />}
            </motion.button>
          </div>
        </motion.div>

        {/* 4. Living Progress Bar with Live Timestamps & Smooth Scrubbing */}
        <NowPlayingProgressBar isExiting={isExiting} lyrics={lyricsData?.lyrics} />

        {/* 5. Living Main Playback Controls Cluster */}
        <motion.div
          initial={{ opacity: 0, y: 45, scale: 0.88 }}
          animate={isExiting ? { opacity: 0, y: 50, scale: 0.85 } : { opacity: 1, y: 0, scale: 1 }}
          transition={{ type: 'spring', stiffness: 400, damping: 23, delay: isExiting ? 0 : 0.24 }}
          className="w-full max-w-[500px] mx-auto flex items-center justify-center gap-6 sm:gap-7 mt-3"
        >
          {/* Shuffle Button */}
          <motion.button
            whileHover={{ scale: 1.15, y: -2 }}
            whileTap={{ scale: 0.9 }}
            onClick={toggleShuffle}
            className={`p-2 rounded-xl transition-all duration-200 cursor-pointer ${
              isShuffle
                ? 'text-white bg-white/15 border border-white/20'
                : 'text-zinc-400 hover:text-white'
            }`}
            title={isShuffle ? 'Shuffle is ON' : 'Shuffle is OFF'}
          >
            <Shuffle className="w-5 h-5" />
          </motion.button>

          {/* Previous Track */}
          <motion.button
            whileHover={{ scale: 1.15, y: -2 }}
            whileTap={{ scale: 0.9 }}
            onClick={playPrevious}
            className="text-zinc-300 hover:text-white transition-all p-2 rounded-xl hover:bg-white/10 cursor-pointer"
            title="Previous Track"
          >
            <SkipBack className="w-6 h-6 fill-current" />
          </motion.button>

          {/* Centerpiece Luminescent Play/Pause Button */}
          <motion.button
            whileHover={{ scale: 1.1, y: -2 }}
            whileTap={{ scale: 0.92 }}
            onClick={togglePlay}
            disabled={isLoading}
            className={`w-14 h-14 flex items-center justify-center rounded-full bg-white text-black shadow-xl shadow-black/50 hover:bg-zinc-100 transition-all duration-300 disabled:opacity-50 cursor-pointer ${
              isSpiderMan
                ? 'ring-2 ring-[#E11D48]/85 shadow-[0_0_22px_rgba(225,29,72,0.55),0_0_22px_rgba(37,99,235,0.55)]'
                : ''
            }`}
            title={isPlaying ? 'Pause' : 'Play'}
          >
            {isLoading ? (
              <div className="w-5 h-5 border-2 border-slate-900 border-t-transparent rounded-full animate-spin" />
            ) : isPlaying ? (
              <Pause className="w-6 h-6 fill-current" />
            ) : (
              <Play className="w-6 h-6 fill-current translate-x-0.5" />
            )}
          </motion.button>

          {/* Next Track */}
          <motion.button
            whileHover={{ scale: 1.15, y: -2 }}
            whileTap={{ scale: 0.9 }}
            onClick={() => nextTrack()}
            className="text-zinc-300 hover:text-white transition-all p-2 rounded-xl hover:bg-white/10 cursor-pointer"
            title="Next Track"
          >
            <SkipForward className="w-6 h-6 fill-current" />
          </motion.button>

          {/* Autoplay / Infinite Loop */}
          <motion.button
            whileHover={{ scale: 1.15, y: -2 }}
            whileTap={{ scale: 0.9 }}
            onClick={toggleAutoplay}
            className={`p-2 rounded-xl transition-all duration-300 cursor-pointer ${
              isAutoplayEnabled
                ? isSpiderMan
                  ? 'text-[#E11D48] bg-[#E11D48]/15 border border-[#2563EB]/45 shadow-[0_0_12px_rgba(225,29,72,0.3)]'
                  : 'text-cyan-400 bg-cyan-500/15 border border-cyan-500/30'
                : 'text-zinc-400 hover:text-white'
            }`}
            title={isAutoplayEnabled ? 'Autoplay is active' : 'Autoplay is paused'}
          >
            <InfinityIcon className="w-5 h-5" />
          </motion.button>

          {/* Repeat Mode (off -> all -> one -> off) */}
          <motion.button
            whileHover={{ scale: 1.15, y: -2 }}
            whileTap={{ scale: 0.9 }}
            onClick={handleToggleRepeat}
            className={`p-2 rounded-xl transition-all duration-300 cursor-pointer relative ${
              repeatMode !== 'off'
                ? isSpiderMan
                  ? 'text-[#60A5FA] bg-[#2563EB]/20 border border-[#E11D48]/45 shadow-[0_0_12px_rgba(37,99,235,0.3)]'
                  : 'text-primary bg-primary/20 border border-primary/30 shadow-sm'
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
              <Repeat1 className="w-5 h-5 text-primary stroke-[2.2]" />
            ) : (
              <Repeat className="w-5 h-5" />
            )}
            {repeatMode === 'all' && (
              <span className="absolute bottom-1 right-1 w-1.5 h-1.5 rounded-full bg-primary ring-1 ring-black" />
            )}
          </motion.button>
        </motion.div>

        {/* 6. Living Utilities Control Dock (Volume, EQ, Sleep Timer, Osmosis, Visualizer) */}
        <motion.div
          initial={{ opacity: 0, y: 40, scale: 0.92 }}
          animate={isExiting ? { opacity: 0, y: 40, scale: 0.88 } : { opacity: 1, y: 0, scale: 1 }}
          transition={{ type: 'spring', stiffness: 420, damping: 25, delay: isExiting ? 0 : 0.3 }}
          className="w-full max-w-[500px] mx-auto flex items-center justify-between gap-3 p-2.5 rounded-2xl bg-zinc-900/80 border border-white/10 shadow-xl mt-3 transform-gpu"
        >
          {/* Volume Control */}
          <div className="flex items-center gap-2">
            <button
              onClick={toggleMute}
              className="text-zinc-400 hover:text-white transition-colors p-1 cursor-pointer"
              title={volume === 0 ? 'Unmute' : 'Mute'}
            >
              {volume === 0 ? <VolumeX className="w-4 h-4" /> : <Volume2 className="w-4 h-4" />}
            </button>
            <div
              className="w-16 sm:w-20 h-1.5 bg-white/10 rounded-full overflow-hidden cursor-pointer group relative shadow-inner"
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

          <div className="w-px h-4 bg-white/15" />

          {/* 10-Band Graphic Equalizer */}
          <motion.button
            whileHover={{ scale: 1.15, y: -1 }}
            whileTap={{ scale: 0.9 }}
            onClick={toggleEqualizerModal}
            className={`p-1.5 rounded-lg transition-all cursor-pointer ${
              isEqEnabled ? 'text-primary hover:text-amber-300' : 'text-zinc-400 hover:text-white'
            }`}
            title="Equalizer"
          >
            <Sliders className="w-4 h-4" />
          </motion.button>

          {/* Sleep Timer */}
          {isSleepTimerActive ? (
            <motion.button
              whileHover={{ scale: 1.1, y: -1 }}
              whileTap={{ scale: 0.9 }}
              onClick={toggleSleepTimerModal}
              className="flex items-center gap-1.5 px-2 py-0.5 rounded-full text-[10px] font-bold bg-cyan-500/15 text-cyan-300 border border-cyan-500/30 cursor-pointer"
              title={`Sleep Timer: ${Math.floor(sleepTimerSeconds / 60)}:${(sleepTimerSeconds % 60).toString().padStart(2, '0')} remaining`}
            >
              <Moon className="w-3 h-3" />
              <span>{Math.floor(sleepTimerSeconds / 60)}:{(sleepTimerSeconds % 60).toString().padStart(2, '0')}</span>
            </motion.button>
          ) : (
            <motion.button
              whileHover={{ scale: 1.15, y: -1 }}
              whileTap={{ scale: 0.9 }}
              onClick={toggleSleepTimerModal}
              className="p-1.5 rounded-lg text-zinc-400 hover:text-white transition-all cursor-pointer"
              title="Sleep Timer"
            >
              <Moon className="w-4 h-4" />
            </motion.button>
          )}

          {/* Audio Source Switcher */}
          <AudioSourceSwitcher />

          {/* MELØ Osmosis Seamless Crossfade */}
          <motion.button
            whileHover={{ scale: 1.08, y: -1 }}
            whileTap={{ scale: 0.92 }}
            onClick={cycleCrossfade}
            className={`flex items-center gap-1 px-2 py-0.5 rounded-full text-[10px] font-medium border transition-all cursor-pointer ${
              crossfadeDuration > 0
                ? 'bg-white/10 text-white border-white/20'
                : 'bg-white/5 text-zinc-400 border-white/10 hover:text-white'
            }`}
            title={crossfadeDuration === 0 ? 'Crossfade: Off' : `Crossfade: ${crossfadeDuration}s`}
          >
            <Sparkles className="w-3 h-3 text-zinc-300" />
            <span className="font-semibold">{crossfadeDuration === 0 ? 'Fade Off' : `Fade ${crossfadeDuration}s`}</span>
          </motion.button>

          {/* Real-time Fullscreen Visualizer Modal Button */}
          <motion.button
            whileHover={{ scale: 1.15, y: -1 }}
            whileTap={{ scale: 0.9 }}
            onClick={openVisualizer}
            className="p-1.5 rounded-lg text-zinc-400 hover:text-white transition-all cursor-pointer"
            title="Visualizer Studio"
          >
            <Waves className="w-4 h-4" />
          </motion.button>
        </motion.div>
      </div>

      {/* ── Right Half: Tabs & Up Next / Autoplay Queue in Liquid Glass ──── */}
      <motion.div
        animate={isExiting ? { y: 60, opacity: 0, scale: 0.96 } : { y: 0, opacity: 1, scale: 1 }}
        transition={{ type: 'spring', stiffness: 320, damping: 28 }}
        className="w-full lg:w-[440px] xl:w-[500px] flex flex-col min-h-[500px] h-[520px] lg:h-full shrink-0 lg:shrink bg-zinc-900/75 rounded-3xl border border-white/10 overflow-hidden shadow-2xl relative z-10 transform-gpu will-change-transform"
      >
        {/* Navigation Tabs (UP NEXT | LYRICS | RELATED) with Liquid Sliding Pill */}
        <div className="flex items-center justify-between px-6 pt-5 pb-3 border-b border-white/10 shrink-0">
          <div className="flex items-center gap-1.5 p-1 rounded-full bg-white/[0.04] border border-white/10">
            {(['upnext', 'lyrics', 'related'] as const).map((tab) => {
              const label = tab === 'upnext' ? 'Up Next' : tab === 'lyrics' ? 'Lyrics' : 'Related';
              const isActive = activeTab === tab;
              return (
                <button
                  key={tab}
                  onClick={() => setActiveTab(tab)}
                  className={`relative px-4 py-1.5 rounded-full text-xs font-bold uppercase tracking-wider transition-colors z-10 cursor-pointer ${
                    isActive ? 'text-white' : 'text-zinc-400 hover:text-zinc-200'
                  }`}
                >
                  {isActive && (
                    <motion.div
                      layoutId="nowPlayingTabPill"
                      className="absolute inset-0 rounded-full bg-primary/25 border border-primary/40 shadow-[0_0_15px_var(--primary-glow-subtle)]"
                      transition={{ type: 'spring', stiffness: 420, damping: 34, mass: 0.5 }}
                    />
                  )}
                  <span className="relative z-20">{label}</span>
                </button>
              );
            })}
          </div>

          {/* Autoplay status indicator pill */}
          <button
            onClick={toggleAutoplay}
            className={`flex items-center gap-1.5 px-3 py-1.5 rounded-full text-[11px] font-semibold transition-all cursor-pointer ${
              isAutoplayEnabled
                ? 'bg-primary/15 text-primary border border-primary/30 shadow-[0_0_12px_var(--primary-glow-subtle)]'
                : 'liquid-glass-pill text-zinc-400 hover:text-white'
            }`}
            title={isAutoplayEnabled ? 'Infinite Autoplay is active' : 'Autoplay is paused'}
          >
            <InfinityIcon className="w-3.5 h-3.5" />
            <span>{isAutoplayEnabled ? 'Autoplay On' : 'Autoplay Off'}</span>
          </button>
        </div>

        {/* ── TAB 1: UP NEXT & AUTOPLAY ─────────────────────────────────── */}
        {activeTab === 'upnext' && (
          <div className="flex-1 overflow-y-auto px-5 py-4 space-y-6 scrollbar-thin scrollbar-thumb-white/10">
            {/* Header: Playing From Context */}
            <div className="flex items-center justify-between pb-2 border-b border-white/5">
              <div className="min-w-0 flex-1">
                <span className="text-[10px] font-bold uppercase tracking-widest text-zinc-500 block">
                  Playing from
                </span>
                <h3 className="text-sm font-bold text-primary truncate mt-0.5">
                  {playingFromTitle}
                </h3>
              </div>

              <div className="flex items-center gap-1">
                <button
                  onClick={() => {
                    const tracksToSave = [currentTrack, ...userQueueItems.map((i) => i.track)];
                    openPlaylistModal(tracksToSave);
                  }}
                  className="text-xs text-zinc-400 hover:text-white transition-colors px-2 py-1 rounded-lg hover:bg-white/10 cursor-pointer"
                  title="Save queue as playlist"
                >
                  Save Queue
                </button>
                {queue.length > 1 && (
                  <button
                    onClick={clearQueue}
                    className="text-xs text-zinc-400 hover:text-rose-400 transition-colors px-2 py-1 rounded-lg hover:bg-rose-500/10 cursor-pointer"
                    title="Clear remaining upcoming tracks"
                  >
                    Clear
                  </button>
                )}
              </div>
            </div>

            {/* 1. Currently Playing Highlight Card */}
            <div>
              <div className="text-[11px] font-bold uppercase tracking-wider text-zinc-400 mb-2">
                Now Playing
              </div>
              <div className="flex items-center gap-3.5 p-3 rounded-2xl bg-zinc-900/80 border border-primary/30 shadow-[0_0_20px_var(--primary-glow-subtle)] relative overflow-hidden group">
                <div className="absolute left-0 top-0 bottom-0 w-1 bg-primary" />

                {currentTrack.albumArt ? (
                  <img
                    src={currentTrack.albumArt}
                    alt={currentTrack.title}
                    className="w-12 h-12 rounded-xl object-cover shadow flex-shrink-0"
                  />
                ) : (
                  <div className="w-12 h-12 rounded-xl bg-white/10 flex items-center justify-center flex-shrink-0">
                    <Music2 className="w-5 h-5 text-white/40" />
                  </div>
                )}

                <div className="flex-1 min-w-0">
                  <h4 className="text-sm font-bold text-white truncate group-hover:text-primary transition-colors">
                    {currentTrack.title}
                  </h4>
                  <p className="text-xs text-zinc-400 truncate mt-0.5">{currentTrack.artist}</p>
                </div>

                <div className="flex items-center gap-2 pr-1">
                  <EqualizerBars isPlaying={isPlaying} size="sm" />
                </div>
              </div>
            </div>

            {/* 2. Up Next Section (Album / Playlist / Favorites / User Queue) */}
            {userQueueItems.length > 0 ? (
              <div>
                <div className="flex items-center justify-between text-[11px] font-bold uppercase tracking-wider text-zinc-400 mb-2.5">
                  <span>Up Next ({userQueueItems.length})</span>
                  {isShuffle && <span className="text-primary font-semibold text-[10px]">Shuffled</span>}
                </div>

                <div className="space-y-1.5">
                  {userQueueItems.map(({ track, actualIndex }, relIdx) => (
                    <div
                      key={`${getTrackId(track)}-${actualIndex}`}
                      className="group flex items-center justify-between p-2 rounded-xl hover:bg-white/[0.06] transition-colors border border-transparent hover:border-white/5 cursor-pointer"
                      onClick={() => jumpToIndex(actualIndex)}
                    >
                      <div className="flex items-center gap-3 min-w-0 flex-1">
                        <div className="w-5 text-center text-xs text-zinc-500 group-hover:hidden font-mono">
                          {relIdx + 1}
                        </div>
                        <div className="w-5 text-center hidden group-hover:flex items-center justify-center text-white">
                          <Play className="w-3.5 h-3.5 fill-white" />
                        </div>

                        {track.albumArt ? (
                          <img
                            src={track.albumArt}
                            alt={track.title}
                            className="w-10 h-10 rounded-lg object-cover flex-shrink-0"
                          />
                        ) : (
                          <div className="w-10 h-10 rounded-lg bg-white/10 flex items-center justify-center flex-shrink-0">
                            <Music2 className="w-4 h-4 text-white/30" />
                          </div>
                        )}

                        <div className="min-w-0 flex-1">
                          <h5 className="text-xs font-semibold text-white truncate group-hover:text-primary transition-colors">
                            {track.title}
                          </h5>
                          <p className="text-[11px] text-zinc-400 truncate">{track.artist}</p>
                        </div>
                      </div>

                      <div className="flex items-center gap-1.5 ml-2">
                        <span className="text-xs text-zinc-500 group-hover:hidden font-mono">
                          {formatDuration(track.duration)}
                        </span>

                        <div className="hidden group-hover:flex items-center gap-1">
                          <button
                            onClick={(e) => {
                              e.stopPropagation();
                              if (actualIndex > currentIndex + 1) {
                                reorderQueue(actualIndex, actualIndex - 1);
                              }
                            }}
                            disabled={actualIndex <= currentIndex + 1}
                            className="p-1.5 rounded-md hover:bg-white/10 text-zinc-400 hover:text-white disabled:opacity-25 transition-colors cursor-pointer"
                            title="Move Up in Queue"
                          >
                            <ChevronUp className="w-3.5 h-3.5" />
                          </button>
                          <button
                            onClick={(e) => {
                              e.stopPropagation();
                              if (actualIndex < queue.length - 1) {
                                reorderQueue(actualIndex, actualIndex + 1);
                              }
                            }}
                            disabled={actualIndex >= queue.length - 1}
                            className="p-1.5 rounded-md hover:bg-white/10 text-zinc-400 hover:text-white disabled:opacity-25 transition-colors cursor-pointer"
                            title="Move Down in Queue"
                          >
                            <ChevronDown className="w-3.5 h-3.5" />
                          </button>
                          <button
                            onClick={(e) => {
                              e.stopPropagation();
                              playNext(track);
                            }}
                            className="p-1.5 rounded-md hover:bg-white/10 text-zinc-400 hover:text-white transition-colors cursor-pointer"
                            title="Play Immediately Next"
                          >
                            <CornerDownRight className="w-3.5 h-3.5" />
                          </button>
                          <button
                            onClick={(e) => {
                              e.stopPropagation();
                              removeFromQueue(actualIndex);
                            }}
                            className="p-1.5 rounded-md hover:bg-rose-500/20 text-zinc-400 hover:text-rose-400 transition-colors cursor-pointer"
                            title="Remove from Queue"
                          >
                            <X className="w-3.5 h-3.5" />
                          </button>
                        </div>
                      </div>
                    </div>
                  ))}
                </div>
              </div>
            ) : (
              <div className="p-3.5 rounded-xl bg-white/[0.03] border border-white/5 text-center">
                <p className="text-xs text-zinc-400">
                  You&apos;ve reached the end of {playingFromTitle}.
                </p>
                <p className="text-[11px] text-zinc-500 mt-0.5">
                  Autoplay recommendations will seamlessly continue below.
                </p>
              </div>
            )}

            {/* 3. Autoplay Section (Infinite Recommendations) */}
            {autoplayItems.length > 0 && (
              <div>
                <div className="flex items-center justify-between text-[11px] font-bold uppercase tracking-wider text-primary mb-2.5">
                  <div className="flex items-center gap-1.5">
                    <Radio className="w-3.5 h-3.5 text-primary animate-pulse" />
                    <span>Infinite DJ • Autoplay ({autoplayItems.length})</span>
                  </div>
                  <span className="text-[10px] text-zinc-500 lowercase font-normal">
                    similar to current song
                  </span>
                </div>

                <div className="space-y-1.5">
                  {autoplayItems.map(({ track, actualIndex }) => (
                    <div
                      key={`${getTrackId(track)}-${actualIndex}`}
                      className="group flex items-center justify-between p-2 rounded-xl hover:bg-white/[0.06] transition-colors border border-transparent hover:border-primary/20 cursor-pointer"
                      onClick={() => jumpToIndex(actualIndex)}
                    >
                      <div className="flex items-center gap-3 min-w-0 flex-1">
                        <div className="w-5 text-center flex items-center justify-center text-zinc-500 group-hover:text-white">
                          <Play className="w-3.5 h-3.5 group-hover:fill-current opacity-70 group-hover:opacity-100" />
                        </div>

                        {track.albumArt ? (
                          <img
                            src={track.albumArt}
                            alt={track.title}
                            className="w-10 h-10 rounded-lg object-cover flex-shrink-0"
                          />
                        ) : (
                          <div className="w-10 h-10 rounded-lg bg-white/10 flex items-center justify-center flex-shrink-0">
                            <Music2 className="w-4 h-4 text-white/30" />
                          </div>
                        )}

                        <div className="min-w-0 flex-1">
                          <h5 className="text-xs font-semibold text-white truncate group-hover:text-primary transition-colors">
                            {track.title}
                          </h5>
                          <p className="text-[11px] text-zinc-400 truncate">{track.artist}</p>
                        </div>
                      </div>

                      <div className="flex items-center gap-1.5 ml-2">
                        <span className="text-xs text-zinc-500 group-hover:hidden font-mono">
                          {formatDuration(track.duration)}
                        </span>

                        <div className="hidden group-hover:flex items-center gap-1">
                          <button
                            onClick={(e) => {
                              e.stopPropagation();
                              playNext(track);
                            }}
                            className="p-1.5 rounded-md hover:bg-white/10 text-zinc-400 hover:text-white transition-colors cursor-pointer"
                            title="Play Immediately Next"
                          >
                            <CornerDownRight className="w-3.5 h-3.5" />
                          </button>
                        </div>
                      </div>
                    </div>
                  ))}
                </div>
              </div>
            )}
          </div>
        )}

        {/* ── TAB 2: LYRICS ─────────────────────────────────────────────── */}
        {activeTab === 'lyrics' && (
          <div className="flex-1 min-h-0 h-full relative overflow-hidden flex flex-col">
            <AnimatedLyricsStage
              lyricsData={lyricsData}
              currentTrack={currentTrack}
              isPlaying={isPlaying}
              onSeek={seek}
              isLoading={isLyricsLoading}
            />
          </div>
        )}

        {/* ── TAB 3: RELATED & ARTIST INFO ──────────────────────────────── */}
        {activeTab === 'related' && (
          <div className="flex-1 overflow-y-auto p-6 space-y-6 scrollbar-thin scrollbar-thumb-white/10">
            {/* Artist Card Banner */}
            <div className="p-5 rounded-2xl bg-white/[0.04] border border-white/10 flex items-center justify-between">
              <div className="min-w-0 flex-1">
                <span className="text-[10px] uppercase tracking-widest text-zinc-500 font-bold">
                  Artist Profile
                </span>
                <h4 className="text-base font-bold text-white truncate mt-0.5">
                  {currentTrack.artist}
                </h4>
                <p className="text-xs text-zinc-400 mt-0.5">
                  Discover more releases and top tracks from this artist.
                </p>
              </div>

              <Link
                href={`/artist/${encodeURIComponent(currentTrack.artist.split(/[,&]/)[0].trim())}`}
                className="px-4 py-2 rounded-full bg-primary/20 text-primary border border-primary/40 hover:bg-primary hover:text-black transition-all text-xs font-semibold shrink-0 ml-3"
              >
                View Artist
              </Link>
            </div>

            {/* Album Card Banner (If Available) */}
            {currentTrack.album && (
              <div className="p-5 rounded-2xl bg-white/[0.04] border border-white/10 flex items-center justify-between">
                <div className="min-w-0 flex-1">
                  <span className="text-[10px] uppercase tracking-widest text-zinc-500 font-bold">
                    Album Release
                  </span>
                  <h4 className="text-base font-bold text-white truncate mt-0.5">
                    {currentTrack.album}
                  </h4>
                  <p className="text-xs text-zinc-400 mt-0.5">
                    Listen to the full album experience.
                  </p>
                </div>

                {currentTrack.albumId ? (
                  <Link
                    href={`/album/${encodeURIComponent(currentTrack.albumId)}`}
                    onClick={() =>
                      rememberAlbumMetadata({
                        id: currentTrack.albumId!,
                        title: currentTrack.album || '',
                        artist: currentTrack.artist,
                        coverUrl: currentTrack.albumArt,
                        provider: currentTrack.provider,
                      })
                    }
                    className="px-4 py-2 rounded-full bg-white/10 text-white border border-white/10 hover:bg-white hover:text-black transition-all text-xs font-semibold shrink-0 ml-3"
                  >
                    View Album
                  </Link>
                ) : (
                  <span className="text-xs text-zinc-500 px-3 py-1">Album Track</span>
                )}
              </div>
            )}
          </div>
        )}
      </motion.div>

      {/* ── Living Return Down Arrow at Bottom-Right ────────────────────── */}
      <motion.button
        onClick={handleExitNowPlaying}
        initial={{ opacity: 0, scale: 0, y: 30 }}
        animate={isExiting ? { opacity: 0, scale: 0, y: 30 } : { opacity: 1, scale: 1, y: 0 }}
        exit={{ opacity: 0, scale: 0, y: 30 }}
        whileHover={{ scale: 1.15, y: -3 }}
        whileTap={{ scale: 0.9 }}
        transition={{ type: 'spring', stiffness: 420, damping: 22, delay: isExiting ? 0 : 0.35 }}
        className="fixed bottom-6 right-8 z-50 flex items-center gap-2.5 px-4 py-3 rounded-full bg-zinc-900/90 border border-primary/40 text-primary hover:text-white hover:bg-zinc-800/90 shadow-[0_10px_35px_var(--primary-glow-subtle)] backdrop-blur-xl group transition-all cursor-pointer"
        title="Back to Previous Page (Esc)"
      >
        <span className="text-xs font-bold uppercase tracking-wider hidden sm:inline-block">Return</span>
        <ChevronDown className="w-5 h-5 text-primary group-hover:translate-y-1 transition-transform animate-bounce" />
      </motion.button>
    </motion.div>
  );
}
