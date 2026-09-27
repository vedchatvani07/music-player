import React from 'react';
import { useFavorites, TrackCard, usePlayerStore } from '@melo/ui';
import Link from '../../../../packages/ui/src/shims/link';
import { Heart, ChevronLeft, Play, Shuffle } from 'lucide-react';
import { motion } from 'framer-motion';

export function FavoritesPage() {
  const { data: favorites, isLoading } = useFavorites();
  const { setQueue } = usePlayerStore();

  const tracks = favorites || [];
  const favoritesSource = { type: 'favorites' as const, name: 'Liked Music' };

  const handlePlayAll = () => {
    if (tracks.length === 0) return;
    setQueue(tracks, 0, favoritesSource);
  };

  const handleShuffle = () => {
    if (tracks.length === 0) return;
    const shuffled = [...tracks].sort(() => Math.random() - 0.5);
    setQueue(shuffled, 0, favoritesSource);
  };

  return (
    <motion.div 
      initial={{ opacity: 0, y: 15 }} 
      animate={{ opacity: 1, y: 0 }} 
      exit={{ opacity: 0 }} 
      transition={{ duration: 0.25 }}
      className="p-6 sm:p-10 pb-36 max-w-7xl mx-auto space-y-8 select-none"
    >
      <div>
        <Link
          href="/library"
          className="inline-flex w-fit px-3.5 py-1.5 bg-white/5 hover:bg-white/10 rounded-full transition-colors text-white items-center gap-2 text-xs font-semibold"
        >
          <ChevronLeft className="w-4 h-4" />
          <span>Back to Library</span>
        </Link>
      </div>

      {/* Hero Header */}
      <div className="flex flex-col sm:flex-row items-center sm:items-end gap-6 pb-4 border-b border-white/5">
        <div className="w-40 h-40 sm:w-48 sm:h-48 rounded-3xl bg-gradient-to-br from-amber-500 via-orange-500 to-rose-600 shadow-2xl flex items-center justify-center shrink-0 border border-white/20">
          <Heart className="w-20 h-20 text-white fill-current drop-shadow-lg" />
        </div>
        <div className="flex flex-col items-center sm:items-start text-center sm:text-left space-y-2">
          <span className="text-xs font-bold uppercase tracking-widest text-primary">Playlist</span>
          <h1 className="text-4xl sm:text-6xl font-black text-white tracking-tight">Favorites</h1>
          <p className="text-xs text-zinc-400">
            Your collection • {tracks.length} track{tracks.length !== 1 ? 's' : ''}
          </p>

          {tracks.length > 0 && (
            <div className="pt-2 flex items-center gap-3">
              <button
                onClick={handlePlayAll}
                className="px-6 py-2.5 rounded-full bg-primary hover:bg-amber-300 text-zinc-950 font-bold text-xs flex items-center gap-2 shadow-lg shadow-primary/25 transition-all active:scale-95 cursor-pointer"
              >
                <Play className="w-4 h-4 fill-current" />
                <span>Play All</span>
              </button>
              <button
                onClick={handleShuffle}
                className="p-2.5 rounded-full bg-white/10 hover:bg-white/20 text-white transition-all active:scale-95 cursor-pointer"
                title="Shuffle Favorites"
              >
                <Shuffle className="w-4 h-4" />
              </button>
            </div>
          )}
        </div>
      </div>

      {/* Tracks Grid */}
      {isLoading ? (
        <div className="grid grid-cols-2 sm:grid-cols-3 md:grid-cols-4 lg:grid-cols-5 xl:grid-cols-6 gap-4">
          {[1, 2, 3, 4, 5, 6].map((i) => (
            <div key={i} className="h-64 bg-white/5 animate-pulse rounded-2xl" />
          ))}
        </div>
      ) : tracks.length > 0 ? (
        <div className="grid grid-cols-2 sm:grid-cols-3 md:grid-cols-4 lg:grid-cols-5 xl:grid-cols-6 gap-4">
          {tracks.map((track, idx) => (
            <TrackCard
              key={`${track.providerTrackId || track.id}-${idx}`}
              track={track}
              contextQueue={tracks}
              trackIndex={idx}
              queueSource={favoritesSource}
            />
          ))}
        </div>
      ) : (
        <div className="p-16 rounded-3xl border border-dashed border-white/10 flex flex-col items-center justify-center text-center space-y-3 bg-white/[0.02]">
          <Heart className="w-12 h-12 text-zinc-600 mb-2 opacity-50" />
          <h3 className="text-xl font-bold text-white">No favorite tracks yet</h3>
          <p className="text-xs text-zinc-400 max-w-sm">
            Click the heart icon on any song you love to build your personal favorites collection!
          </p>
        </div>
      )}
    </motion.div>
  );
}
