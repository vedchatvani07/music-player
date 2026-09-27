import React, { useEffect } from 'react';
import { 
  useAlbum, 
  usePlayerStore, 
  getTrackId, 
  EqualizerBars,
  warmupStandbyTrack
} from '@melo/ui';
import { useParams, useRouter } from '../../../../packages/ui/src/shims/navigation';
import { Play, Shuffle, Clock, ChevronLeft, Disc3 } from 'lucide-react';
import { motion } from 'framer-motion';

function formatDuration(sec?: number) {
  if (!sec) return '0:00';
  const m = Math.floor(sec / 60);
  const s = Math.floor(sec % 60);
  return `${m}:${s < 10 ? '0' : ''}${s}`;
}

export function AlbumPage() {
  const params = useParams();
  const router = useRouter();
  const albumId = (params?.id as string) || '';
  const { data: album, isLoading, error } = useAlbum(albumId);

  const { currentTrack, isPlaying, setQueue } = usePlayerStore();
  const tracks = album?.tracks || [];

  // Speculative prefetching: preheat streams for first 3 album tracks without standby clash
  useEffect(() => {
    if (tracks.length > 0) {
      warmupStandbyTrack(tracks[0], { isSoleStandby: true });
      tracks.slice(1, 3).forEach((track) => {
        warmupStandbyTrack(track, { isSoleStandby: false });
      });
    }
  }, [tracks]);

  const handlePlayAll = () => {
    if (tracks.length === 0) return;
    setQueue(tracks, 0, { type: 'album' as any, name: album?.title || 'Album' });
  };

  const handleShuffle = () => {
    if (tracks.length === 0) return;
    const shuffled = [...tracks].sort(() => Math.random() - 0.5);
    setQueue(shuffled, 0, { type: 'album' as any, name: album?.title || 'Album' });
  };

  if (isLoading) {
    return (
      <div className="p-8 max-w-7xl mx-auto space-y-8 animate-pulse">
        <div className="h-64 bg-white/5 rounded-3xl" />
        <div className="space-y-3">
          {[1, 2, 3, 4, 5, 6].map((i) => (
            <div key={i} className="h-12 bg-white/5 rounded-xl" />
          ))}
        </div>
      </div>
    );
  }

  if (error || !album) {
    return (
      <div className="p-12 text-center space-y-4">
        <h3 className="text-xl font-bold text-white">Album not found</h3>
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
      className="p-6 sm:p-10 pb-36 max-w-7xl mx-auto space-y-8 select-none"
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

      {/* ── Album Header ─────────────────────────────────────────────── */}
      <div className="flex flex-col sm:flex-row items-center sm:items-end gap-8 pb-6 border-b border-white/5">
        <div className="w-48 h-48 sm:w-60 sm:h-60 rounded-3xl overflow-hidden shadow-2xl shrink-0 border border-white/15">
          <img src={album.thumbnail || ''} alt={album.title} className="w-full h-full object-cover" />
        </div>

        <div className="flex-1 space-y-3 text-center sm:text-left">
          <span className="text-xs font-bold uppercase tracking-widest text-primary">Album</span>
          <h1 className="text-3xl sm:text-5xl font-black text-white tracking-tight leading-tight">{album.title}</h1>
          <p className="text-sm font-medium text-zinc-300">
            {album.artist} • {album.year || '2024'} • {tracks.length} track{tracks.length !== 1 ? 's' : ''}
          </p>

          <div className="pt-2 flex items-center justify-center sm:justify-start gap-3">
            <button
              onClick={handlePlayAll}
              className="px-6 py-2.5 rounded-full bg-primary hover:bg-amber-300 text-zinc-950 font-bold text-xs flex items-center gap-2 shadow-lg shadow-primary/25 transition-all active:scale-95 cursor-pointer"
            >
              <Play className="w-4 h-4 fill-current" />
              <span>Play Album</span>
            </button>
            <button
              onClick={handleShuffle}
              className="p-2.5 rounded-full bg-white/10 hover:bg-white/20 text-white transition-all active:scale-95 cursor-pointer"
              title="Shuffle Album"
            >
              <Shuffle className="w-4 h-4" />
            </button>
          </div>
        </div>
      </div>

      {/* ── Tracks List ──────────────────────────────────────────────── */}
      <div className="space-y-1.5">
        {tracks.map((track, idx) => {
          const isCurrent = getTrackId(currentTrack) === getTrackId(track);
          return (
            <div
              key={idx}
              onClick={() => setQueue(tracks, idx, { type: 'album' as any, name: album.title })}
              className={`flex items-center justify-between p-3 rounded-2xl border transition-all cursor-pointer group ${
                isCurrent
                  ? 'bg-primary/20 border-primary/40 text-primary'
                  : 'bg-white/5 hover:bg-white/10 border-white/5 text-white'
              }`}
            >
              <div className="flex items-center gap-3.5 truncate">
                <span className="text-xs font-bold text-zinc-500 w-5 text-center">
                  {isCurrent && isPlaying ? <EqualizerBars isPlaying /> : idx + 1}
                </span>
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
    </motion.div>
  );
}
