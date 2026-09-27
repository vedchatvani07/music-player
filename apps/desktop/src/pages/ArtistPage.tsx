import React, { useState, useEffect } from 'react';
import { 
  useArtist, 
  usePlayerStore, 
  getTrackId, 
  AlbumCard, 
  EqualizerBars,
  TrackCard,
  warmupStandbyTrack
} from '@melo/ui';
import { useParams, useRouter } from '../../../../packages/ui/src/shims/navigation';
import { Play, Shuffle, Disc3, Clock, ChevronLeft } from 'lucide-react';
import { motion } from 'framer-motion';

function formatDuration(sec?: number) {
  if (!sec) return '0:00';
  const m = Math.floor(sec / 60);
  const s = Math.floor(sec % 60);
  return `${m}:${s < 10 ? '0' : ''}${s}`;
}

export function ArtistPage() {
  const params = useParams();
  const router = useRouter();
  const artistId = (params?.id as string) || '';
  const { data: artist, isLoading, error } = useArtist(artistId);

  const { currentTrack, isPlaying, setQueue, setIsPlaying } = usePlayerStore();
  const [showFullBio, setShowFullBio] = useState(false);

  const topSongs = artist?.topSongs || [];
  const albums = artist?.albums || [];
  const singles = artist?.singles || [];

  // Speculative prefetching: preheat streams for top songs without standby clash
  useEffect(() => {
    if (topSongs.length > 0) {
      warmupStandbyTrack(topSongs[0], { isSoleStandby: true });
      topSongs.slice(1, 3).forEach((track) => {
        warmupStandbyTrack(track, { isSoleStandby: false });
      });
    }
  }, [topSongs]);

  const handlePlayTopSongs = () => {
    if (topSongs.length === 0) return;
    setQueue(topSongs, 0, { type: 'custom', name: `${artist?.name || 'Artist'} Radio` });
  };

  const handleShuffle = () => {
    if (topSongs.length === 0) return;
    const shuffled = [...topSongs].sort(() => Math.random() - 0.5);
    setQueue(shuffled, 0, { type: 'custom', name: `${artist?.name || 'Artist'} Radio` });
  };

  if (isLoading) {
    return (
      <div className="p-8 max-w-7xl mx-auto space-y-8 animate-pulse">
        <div className="h-64 bg-white/5 rounded-3xl" />
        <div className="space-y-4">
          {[1, 2, 3, 4, 5].map((i) => (
            <div key={i} className="h-14 bg-white/5 rounded-2xl" />
          ))}
        </div>
      </div>
    );
  }

  if (error || !artist) {
    return (
      <div className="p-12 text-center space-y-4">
        <h3 className="text-xl font-bold text-white">Artist not found</h3>
        <button onClick={() => router.back()} className="px-4 py-2 bg-white/10 rounded-full text-xs text-white">
          Go Back
        </button>
      </div>
    );
  }

  return (
    <motion.div 
      initial={{ opacity: 0, y: 15 }} 
      animate={{ opacity: 1, y: 0 }} 
      exit={{ opacity: 0 }} 
      transition={{ duration: 0.25 }}
      className="p-6 sm:p-10 pb-36 max-w-7xl mx-auto space-y-10 select-none"
    >
      <div>
        <button
          onClick={() => router.back()}
          className="inline-flex w-fit px-3.5 py-1.5 bg-white/5 hover:bg-white/10 rounded-full transition-colors text-white items-center gap-2 text-xs font-semibold cursor-pointer"
        >
          <ChevronLeft className="w-4 h-4" />
          <span>Back</span>
        </button>
      </div>

      {/* ── Artist Banner ────────────────────────────────────────────── */}
      <div className="relative overflow-hidden rounded-3xl p-6 sm:p-10 bg-zinc-900/90 border border-white/10 flex flex-col md:flex-row items-center md:items-end gap-8 shadow-2xl">
        <div className="w-44 h-44 sm:w-56 sm:h-56 rounded-full overflow-hidden shrink-0 shadow-2xl border-2 border-white/20">
          <img src={artist.thumbnail || ''} alt={artist.name} className="w-full h-full object-cover" />
        </div>

        <div className="flex-1 space-y-3 text-center md:text-left">
          <span className="text-xs font-bold uppercase tracking-widest text-primary">Verified Artist</span>
          <h1 className="text-4xl sm:text-6xl font-black text-white tracking-tight">{artist.name}</h1>
          <p className="text-xs sm:text-sm text-zinc-400">
            {artist.subscribers ? `${artist.subscribers} listeners` : 'High Fidelity Artist'}
          </p>

          <div className="pt-2 flex items-center justify-center md:justify-start gap-3">
            <button
              onClick={handlePlayTopSongs}
              className="px-6 py-2.5 rounded-full bg-primary hover:bg-amber-300 text-zinc-950 font-bold text-xs flex items-center gap-2 shadow-lg shadow-primary/25 transition-all active:scale-95 cursor-pointer"
            >
              <Play className="w-4 h-4 fill-current" />
              <span>Play Popular</span>
            </button>
            <button
              onClick={handleShuffle}
              className="p-2.5 rounded-full bg-white/10 hover:bg-white/20 text-white transition-all active:scale-95 cursor-pointer"
              title="Shuffle"
            >
              <Shuffle className="w-4 h-4" />
            </button>
          </div>
        </div>
      </div>

      {/* ── Popular Tracks ───────────────────────────────────────────── */}
      {topSongs.length > 0 && (
        <div className="space-y-4">
          <h3 className="text-xl font-bold text-white tracking-tight">Popular Releases (Top 15)</h3>
          <div className="space-y-1.5">
            {topSongs.slice(0, 15).map((track, idx) => {
              const isCurrent = getTrackId(currentTrack) === getTrackId(track);
              return (
                <div
                  key={idx}
                  onClick={() => setQueue(topSongs, idx, { type: 'custom', name: `${artist.name} Releases` })}
                  className={`flex items-center justify-between p-2.5 sm:p-3 rounded-2xl border transition-all cursor-pointer group ${
                    isCurrent
                      ? 'bg-primary/20 border-primary/40 text-primary'
                      : 'bg-white/5 hover:bg-white/10 border-white/5 text-white'
                  }`}
                >
                  <div className="flex items-center gap-3.5 truncate">
                    <span className="text-xs font-bold text-zinc-500 w-5 text-center">
                      {isCurrent && isPlaying ? <EqualizerBars isPlaying /> : idx + 1}
                    </span>
                    <img src={track.albumArt || (track as any).thumbnail || ''} alt={track.title} className="w-11 h-11 rounded-xl object-cover shrink-0" />
                    <div className="truncate">
                      <p className={`text-sm font-semibold truncate ${isCurrent ? 'text-primary' : 'text-white group-hover:text-primary transition-colors'}`}>
                        {track.title}
                      </p>
                      <p className="text-xs text-zinc-400 truncate">{track.artist}</p>
                    </div>
                  </div>

                  <span className="text-xs text-zinc-500 font-medium shrink-0 ml-4 mr-2">
                    {formatDuration(track.duration)}
                  </span>
                </div>
              );
            })}
          </div>
        </div>
      )}

      {/* ── Albums & Discography ─────────────────────────────────────── */}
      {albums.length > 0 && (
        <div className="space-y-4">
          <h3 className="text-xl font-bold text-white tracking-tight">Albums & EPs</h3>
          <div className="grid grid-cols-2 sm:grid-cols-3 md:grid-cols-4 lg:grid-cols-6 gap-4">
            {albums.map((album, idx) => (
              <AlbumCard key={idx} album={album} />
            ))}
          </div>
        </div>
      )}

      {/* ── Singles ─────────────────────────────────────────────────── */}
      {singles.length > 0 && (
        <div className="space-y-4">
          <h3 className="text-xl font-bold text-white tracking-tight">Singles</h3>
          <div className="grid grid-cols-2 sm:grid-cols-3 md:grid-cols-4 lg:grid-cols-6 gap-4">
            {singles.map((album, idx) => (
              <AlbumCard key={idx} album={album} />
            ))}
          </div>
        </div>
      )}
    </motion.div>
  );
}
