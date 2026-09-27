import React, { useEffect } from 'react';
import { usePlayerStore, useAudioPlayer, useLyrics, LyricsView, Track } from '@melo/ui';
import { useRouter } from '../../../../packages/ui/src/shims/navigation';
import { Music2, Sparkles, ChevronDown, Disc3 } from 'lucide-react';
import { motion } from 'framer-motion';

const SAMPLE_TRACK: Track = {
  id: 'trending-1',
  providerTrackId: '4NRHQqQn3Xw',
  provider: 'youtube',
  title: 'Starboy',
  artist: 'The Weeknd ft. Daft Punk',
  albumArt: 'https://images.unsplash.com/photo-1514525253161-7a46d19cd819?w=500&auto=format&fit=crop&q=80',
  duration: 230,
};

export function LyricsPage() {
  const router = useRouter();
  const { currentTrack, isPlaying, setCurrentTrack } = usePlayerStore();
  const { seek } = useAudioPlayer();

  const activeTrack = currentTrack || SAMPLE_TRACK;

  const { data: lyricsData, isLoading } = useLyrics(
    activeTrack?.title,
    activeTrack?.artist,
    activeTrack?.duration
  );

  const handleClose = () => {
    if (typeof window !== 'undefined' && window.history.length > 1) {
      router.back();
    } else {
      router.push('/');
    }
  };

  useEffect(() => {
    const onKeyDown = (e: KeyboardEvent) => {
      if (e.key === 'Escape') {
        handleClose();
      }
    };
    window.addEventListener('keydown', onKeyDown);
    return () => window.removeEventListener('keydown', onKeyDown);
  }, []);

  const albumArt = activeTrack?.albumArt || (activeTrack as any)?.thumbnail || '';

  return (
    <motion.div 
      initial={{ opacity: 0, scale: 0.98 }}
      animate={{ opacity: 1, scale: 1 }}
      exit={{ opacity: 0 }}
      transition={{ duration: 0.22 }}
      className="max-w-5xl mx-auto h-full flex flex-col relative select-none pb-32"
    >
      {/* Background ambient aura */}
      <div className="absolute top-10 left-1/2 -translate-x-1/2 w-96 h-96 bg-primary/20 rounded-full blur-[140px] pointer-events-none -z-10" />

      {/* Header bar */}
      <div className="flex-shrink-0 flex items-center justify-between gap-6 p-6 sm:p-8 pb-4 border-b border-white/5">
        <div className="flex items-center gap-4 min-w-0">
          {albumArt ? (
            <img
              src={albumArt}
              alt={activeTrack.title}
              className="w-16 h-16 sm:w-20 sm:h-20 rounded-2xl shadow-2xl object-cover ring-1 ring-white/10 flex-shrink-0"
            />
          ) : (
            <div className="w-16 h-16 sm:w-20 sm:h-20 rounded-2xl bg-white/10 flex items-center justify-center shadow-2xl flex-shrink-0">
              <Music2 className="w-8 h-8 text-white/30" />
            </div>
          )}
          <div className="min-w-0">
            <h1 className="text-xl sm:text-2xl md:text-3xl font-bold text-white truncate">{activeTrack.title}</h1>
            <p className="text-sm sm:text-base text-primary font-medium truncate">{activeTrack.artist}</p>
          </div>
        </div>

        <div className="flex items-center gap-3 flex-shrink-0">
          {lyricsData && lyricsData.isLineSynced && (
            <div className="hidden sm:flex items-center gap-1.5 px-3 py-1.5 rounded-full bg-primary/20 text-primary border border-primary/30 text-xs font-semibold uppercase tracking-wider">
              <Sparkles className="w-3.5 h-3.5" />
              <span>Time-Synced</span>
            </div>
          )}

          <button
            onClick={handleClose}
            className="flex items-center gap-2 px-3.5 py-1.5 rounded-full bg-white/10 hover:bg-white/20 text-white/80 hover:text-white transition-all duration-200 hover:scale-105 active:scale-95 border border-white/10 shadow-lg group cursor-pointer"
            title="Minimize Lyrics (Esc)"
          >
            <ChevronDown className="w-4 h-4 group-hover:translate-y-0.5 transition-transform text-white/90" />
            <span className="text-xs font-medium">Minimize</span>
          </button>
        </div>
      </div>

      {/* Main Lyrics Area */}
      <div className="flex-grow overflow-hidden relative">
        {isLoading ? (
          <div className="p-8 space-y-5 animate-pulse max-w-xl">
            {[1, 2, 3, 4, 5, 6, 7].map((i) => (
              <div
                key={i}
                className="h-8 bg-white/5 rounded-lg"
                style={{ width: `${Math.min(95, 40 + i * 9)}%` }}
              />
            ))}
          </div>
        ) : lyricsData && lyricsData.lyrics && lyricsData.lyrics.length > 0 ? (
          <LyricsView
            lyricsData={lyricsData}
            isPlaying={isPlaying}
            onSeek={seek}
          />
        ) : (
          <div className="flex flex-col items-center justify-center h-3/4 text-center p-8">
            <div className="p-8 sm:p-10 rounded-3xl max-w-md border border-white/10 bg-white/[0.02] shadow-2xl">
              <div className="w-12 h-12 rounded-full bg-white/5 flex items-center justify-center mx-auto mb-4">
                <Music2 className="w-6 h-6 text-zinc-500" />
              </div>
              <h3 className="text-xl font-bold text-white mb-2">Lyrics not found</h3>
              <p className="text-xs sm:text-sm text-zinc-400">
                Time-synced lyrics are unavailable for this specific track. Try another song or enjoy the audio visualizer!
              </p>
            </div>
          </div>
        )}
      </div>
    </motion.div>
  );
}
