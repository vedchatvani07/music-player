import React, { useState, useEffect } from 'react';
import { 
  useArtist, 
  usePlayerStore, 
  useUIStore,
  getTrackId, 
  getTrackArt,
  AlbumCard, 
  EqualizerBars,
  TrackCard,
  TrackMenu,
  warmupStandbyTrack,
  deduplicateTracks
} from '@melo/ui';
import { useParams, useRouter } from '../../../../packages/ui/src/shims/navigation';
import { Play, Shuffle, Disc3, Clock, ChevronLeft, Heart } from 'lucide-react';
import { motion } from 'framer-motion';
import { toast } from 'sonner';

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

  const followedArtists = useUIStore((s) => s.followedArtists);
  const toggleFollowArtist = useUIStore((s) => s.toggleFollowArtist);
  const isFollowing = React.useMemo(
    () =>
      followedArtists.some(
        (a) => a.name.toLowerCase().trim() === (artist?.name || '').toLowerCase().trim()
      ),
    [followedArtists, artist?.name]
  );

  const topSongs = React.useMemo(() => {
    return deduplicateTracks(artist?.topSongs || [], 15);
  }, [artist?.topSongs]);
  const albums = artist?.albums || [];
  const singles = artist?.singles || [];

  let artistImg = artist?.thumbnail || (topSongs[0] ? getTrackArt(topSongs[0]) : '') || (singles[0]?.thumbnail) || (albums[0]?.thumbnail) || '';
  if (artistImg.startsWith('//')) {
    artistImg = `https:${artistImg}`;
  }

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
      <div className="p-8 max-w-7xl mx-auto space-y-8">
        <div className="h-64 melo-skeleton rounded-3xl" />
        <div className="space-y-4">
          {[1, 2, 3, 4, 5].map((i) => (
            <div key={i} className="h-14 melo-skeleton rounded-2xl" />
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

      {/* ── Cinematic Artist Banner (Ken Burns Effect) ─────────────────────── */}
      <style>{`
        @keyframes cinematic-pan {
          0% { transform: scale(1) translate(0, 0); }
          50% { transform: scale(1.15) translate(-1.5%, -1.5%); }
          100% { transform: scale(1) translate(0, 0); }
        }
        .animate-cinematic-pan {
          animation: cinematic-pan 35s ease-in-out infinite;
          will-change: transform;
        }
      `}</style>
      <div className="relative overflow-hidden rounded-3xl min-h-[420px] bg-zinc-950 border border-white/10 flex flex-col justify-end p-8 sm:p-12 shadow-2xl">
        {/* Background Ken Burns Layer (100% GPU Accelerated) */}
        <div className="absolute inset-0 pointer-events-none overflow-hidden">
          <div 
            className="absolute -inset-8 bg-cover bg-center bg-no-repeat opacity-40 animate-cinematic-pan transform-gpu"
            style={{ backgroundImage: `url(${artistImg})` }}
          />
          {/* Deep Gradient Overlay for UI Legibility */}
          <div className="absolute inset-0 bg-gradient-to-t from-zinc-950 via-zinc-950/60 to-transparent" />
          <div className="absolute inset-0 bg-gradient-to-r from-zinc-950/80 via-transparent to-transparent" />
        </div>

        {/* Content */}
        <div className="relative z-10 flex flex-col md:flex-row items-center md:items-end gap-8 text-center md:text-left">
          <div className="w-36 h-36 sm:w-52 sm:h-52 rounded-full overflow-hidden shrink-0 shadow-[0_20px_50px_rgba(0,0,0,0.6)] border-4 border-zinc-950 bg-zinc-900">
          <img 
            src={artistImg} 
            alt={artist?.name || 'Artist'} 
            referrerPolicy="no-referrer"
            loading="eager"
            decoding="async"
            className="w-full h-full object-cover" 
            onError={(e) => {
              const fallback = topSongs[0]?.albumArt || '';
              if (fallback && e.currentTarget.src !== fallback) {
                e.currentTarget.src = fallback;
              }
            }}
          />
        </div>

          <div className="flex-1 space-y-3">
            <div className="flex items-center gap-2 justify-center md:justify-start">
              <span className="px-2 py-1 rounded bg-white/10 text-[10px] font-bold uppercase tracking-widest text-primary backdrop-blur-md">
                Verified Artist
              </span>
            </div>
            <h1 className="text-5xl sm:text-7xl font-black text-white tracking-tight drop-shadow-2xl">{artist.name}</h1>
            <p className="text-xs sm:text-sm text-zinc-300 font-medium">
              {/followers|listeners|subscribers|artist/i.test(String(artist.subscribers || ''))
                ? artist.subscribers
                : artist.subscribers
                ? `${artist.subscribers} Followers`
                : 'High Fidelity Artist'}
            </p>

            <div className="pt-4 flex items-center justify-center md:justify-start gap-4">
              <button
                onClick={handlePlayTopSongs}
                className="px-8 py-3.5 rounded-full bg-primary hover:brightness-110 text-zinc-950 font-black text-sm flex items-center gap-2 shadow-[0_0_20px_var(--primary-glow-subtle)] transition-all active:scale-95 cursor-pointer"
              >
                <Play className="w-5 h-5 fill-current" />
                <span>Play Popular</span>
              </button>
              <button
                onClick={handleShuffle}
                className="p-3.5 rounded-full bg-white/10 hover:bg-white/20 text-white transition-all active:scale-95 cursor-pointer backdrop-blur-md border border-white/10"
                title="Shuffle"
              >
                <Shuffle className="w-5 h-5" />
              </button>
              <button
                onClick={() => {
                  if (!artist) return;
                  const nowFollowing = toggleFollowArtist({
                    id: artist.name,
                    name: artist.name,
                    thumbnail: artistImg || artist.thumbnail || '',
                    subscribers: artist.subscribers || 'Verified Artist',
                  });
                  toast.success(
                    nowFollowing
                      ? `Following ${artist.name} — saved to Your Library`
                      : `Unfollowed ${artist.name}`
                  );
                }}
                className={`px-5 py-2.5 rounded-full text-xs sm:text-sm font-bold border transition-all flex items-center gap-2 cursor-pointer ${
                  isFollowing
                    ? 'bg-primary/20 border-primary text-primary hover:bg-primary/30'
                    : 'bg-white/10 border-white/20 text-white hover:bg-white/20'
                }`}
              >
                <Heart className={`w-4 h-4 ${isFollowing ? 'fill-current text-primary' : ''}`} />
                <span>{isFollowing ? 'Following' : 'Follow'}</span>
              </button>
            </div>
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
              const fullTrack = {
                ...track,
                albumArt: getTrackArt(track) || track.albumArt || (track as any).thumbnail || artist?.thumbnail || '',
              };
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
                    <img src={fullTrack.albumArt} alt={track.title} className="w-11 h-11 rounded-xl object-cover shrink-0" />
                    <div className="truncate">
                      <p className={`text-sm font-semibold truncate ${isCurrent ? 'text-primary' : 'text-white group-hover:text-primary transition-colors'}`}>
                        {track.title}
                      </p>
                      <p className="text-xs text-zinc-400 truncate">{track.artist}</p>
                    </div>
                  </div>

                  <div className="flex items-center gap-3 shrink-0 ml-4 mr-1">
                    <span className="text-xs text-zinc-500 font-medium">
                      {formatDuration(track.duration)}
                    </span>
                    <div
                      onClick={(e) => e.stopPropagation()}
                      className="opacity-70 group-hover:opacity-100 hover:text-white transition-opacity"
                    >
                      <TrackMenu track={fullTrack} />
                    </div>
                  </div>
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
