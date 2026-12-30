import React, { useEffect } from 'react';
import { 
  useAlbum, 
  usePlayerStore, 
  useOfflineSync,
  useUIStore,
  getTrackId, 
  EqualizerBars,
  TrackMenu,
  warmupStandbyTrack,
  useRouteState,
  getRememberedAlbumMetadata,
} from '@melo/ui';
import { useParams, useRouter } from '../../../../packages/ui/src/shims/navigation';
import { Play, Shuffle, Clock, ChevronLeft, Disc3, DownloadCloud, Pin, Heart, CornerDownRight, ListPlus } from 'lucide-react';
import { motion } from 'framer-motion';
import { toast } from 'sonner';

function formatDuration(sec?: number) {
  if (!sec) return '0:00';
  const m = Math.floor(sec / 60);
  const s = Math.floor(sec % 60);
  return `${m}:${s < 10 ? '0' : ''}${s}`;
}

export function AlbumPage() {
  const params = useParams();
  const router = useRouter();
  const routeState = useRouteState<{ album?: any }>();
  const albumId = (params?.id as string) || '';
  const { data: album, isLoading, error } = useAlbum(albumId);
  const { downloadPlaylistOrAlbum } = useOfflineSync();

  const { currentTrack, isPlaying, setQueue, playNext, addToQueue } = usePlayerStore();
  const { pinnedItems, togglePinItem, savedAlbums, toggleSaveAlbum } = useUIStore();

  const knownMeta = React.useMemo(() => {
    const cached = getRememberedAlbumMetadata(albumId);
    const fromRoute = routeState?.album;
    const saved = savedAlbums.find((a) => a.id === albumId);
    return {
      id: albumId,
      title: fromRoute?.title || cached?.title || saved?.title || '',
      artist: fromRoute?.artist || cached?.artist || saved?.artist || '',
      thumbnail: fromRoute?.coverUrl || fromRoute?.thumbnail || cached?.coverUrl || cached?.thumbnail || saved?.thumbnail || '',
      year: fromRoute?.year || cached?.year || saved?.year || '',
    };
  }, [albumId, routeState, savedAlbums]);

  const effectiveAlbum = album || (knownMeta.title ? {
    id: albumId,
    title: knownMeta.title,
    artist: knownMeta.artist || 'Various Artists',
    year: knownMeta.year || '2024',
    thumbnail: knownMeta.thumbnail || '',
    trackCount: 0,
    tracks: [] as any[],
  } : null);

  const tracks = album?.tracks || [];

  const isSaved = React.useMemo(
    () =>
      savedAlbums.some(
        (a) =>
          a.id === (effectiveAlbum?.id || albumId) ||
          (effectiveAlbum?.title &&
            a.title.toLowerCase().trim() === effectiveAlbum.title.toLowerCase().trim() &&
            a.artist.toLowerCase().trim() === (effectiveAlbum.artist || '').toLowerCase().trim())
      ),
    [savedAlbums, effectiveAlbum, albumId]
  );

  const isPinned = pinnedItems.some((p) => p.id === `album-${albumId}`);
  const handleTogglePin = () => {
    togglePinItem({
      id: `album-${albumId}`,
      type: 'album',
      title: effectiveAlbum?.title || 'Album',
      subtitle: effectiveAlbum?.artist || 'Album',
      art: albumImg,
      href: `/album/${albumId}`,
    });
  };

  let albumImg = effectiveAlbum?.thumbnail || (effectiveAlbum as any)?.coverArt || tracks[0]?.albumArt || '';
  if (albumImg.startsWith('//')) {
    albumImg = `https:${albumImg}`;
  }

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
    setQueue(tracks, 0, { type: 'album' as any, name: effectiveAlbum?.title || 'Album' });
  };

  const handleShuffle = () => {
    if (tracks.length === 0) return;
    const shuffled = [...tracks].sort(() => Math.random() - 0.5);
    setQueue(shuffled, 0, { type: 'album' as any, name: effectiveAlbum?.title || 'Album' });
  };

  if (isLoading && !effectiveAlbum) {
    return (
      <div className="p-8 max-w-7xl mx-auto space-y-8">
        <div className="h-64 melo-skeleton rounded-3xl" />
        <div className="space-y-3">
          {[1, 2, 3, 4, 5, 6].map((i) => (
            <div key={i} className="h-12 melo-skeleton rounded-xl" />
          ))}
        </div>
      </div>
    );
  }

  if (!isLoading && (!album || tracks.length === 0) && !effectiveAlbum) {
    return (
      <div className="p-12 text-center space-y-4">
        <h3 className="text-xl font-bold text-white">Album not found</h3>
        <button onClick={() => router.back()} className="px-4 py-2 bg-white/10 rounded-full text-xs text-white">
          Go Back
        </button>
      </div>
    );
  }

  const displayAlbum = effectiveAlbum!;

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
        <div className="w-48 h-48 sm:w-60 sm:h-60 rounded-3xl overflow-hidden shadow-2xl shrink-0 border border-white/15 bg-zinc-900">
          <img 
            src={albumImg} 
            alt={displayAlbum?.title || 'Album'} 
            referrerPolicy="no-referrer"
            loading="eager"
            decoding="async"
            className="w-full h-full object-cover" 
            onError={(e) => {
              const fallback = tracks[0]?.albumArt || '';
              if (fallback && e.currentTarget.src !== fallback) {
                e.currentTarget.src = fallback;
              }
            }}
          />
        </div>

        <div className="flex-1 space-y-3 text-center sm:text-left">
          <span className="text-xs font-bold uppercase tracking-widest text-primary">Album</span>
          <h1 className="text-3xl sm:text-5xl font-black text-white tracking-tight leading-tight">{displayAlbum.title}</h1>
          <p className="text-sm font-medium text-zinc-300">
            {displayAlbum.artist} • {displayAlbum.year || '2024'} • {tracks.length} track{tracks.length !== 1 ? 's' : ''}
          </p>

          <div className="pt-2 flex flex-wrap items-center justify-center sm:justify-start gap-3">
            <button
              onClick={handlePlayAll}
              disabled={tracks.length === 0}
              className="px-6 py-2.5 rounded-full bg-primary hover:bg-amber-300 disabled:opacity-50 text-zinc-950 font-bold text-xs flex items-center gap-2 shadow-lg shadow-primary/25 transition-all active:scale-95 cursor-pointer"
            >
              <Play className="w-4 h-4 fill-current" />
              <span>Play Album</span>
            </button>
            <button
              onClick={handleShuffle}
              disabled={tracks.length === 0}
              className="p-2.5 rounded-full bg-white/10 hover:bg-white/20 disabled:opacity-50 text-white transition-all active:scale-95 cursor-pointer"
              title="Shuffle Album"
            >
              <Shuffle className="w-4 h-4" />
            </button>
            <button
              onClick={handleTogglePin}
              className={`p-2.5 rounded-full border transition-all active:scale-95 cursor-pointer ${
                isPinned
                  ? 'bg-primary/20 border-primary text-primary'
                  : 'bg-white/10 hover:bg-white/20 border-white/10 text-white'
              }`}
              title={isPinned ? 'Unpin Album from Sidebar' : 'Pin Album to Sidebar'}
            >
              <Pin className="w-4 h-4" />
            </button>
            <button
              onClick={() => {
                if (!displayAlbum) return;
                const nowSaved = toggleSaveAlbum({
                  id: displayAlbum.id || albumId,
                  title: displayAlbum.title,
                  artist: displayAlbum.artist || 'Various Artists',
                  thumbnail: albumImg,
                  year: displayAlbum.year,
                });
                toast.success(
                  nowSaved
                    ? `Saved ${displayAlbum.title} to Your Library`
                    : `Removed ${displayAlbum.title} from Your Library`
                );
              }}
              className={`p-2.5 rounded-full border transition-all active:scale-95 cursor-pointer ${
                isSaved
                  ? 'bg-primary/20 border-primary text-primary'
                  : 'bg-white/10 hover:bg-white/20 border-white/10 text-white'
              }`}
              title={isSaved ? 'Remove from Your Library' : 'Save Album to Your Library'}
            >
              <Heart className={`w-4 h-4 ${isSaved ? 'fill-current text-primary' : ''}`} />
            </button>
            {tracks.length > 0 && (
              <button
                onClick={() => downloadPlaylistOrAlbum(tracks, displayAlbum?.title || 'Album')}
                className="px-4 py-2.5 rounded-full bg-cyan-500/15 hover:bg-cyan-500/25 border border-cyan-500/30 text-cyan-300 font-medium text-xs flex items-center gap-2 transition-all active:scale-95 cursor-pointer shadow-md"
                title="Download all tracks in this album as encrypted .melo files for 100% offline playback"
              >
                <DownloadCloud className="w-3.5 h-3.5 text-cyan-400" />
                <span>Download Album</span>
              </button>
            )}
          </div>
        </div>
      </div>

      {/* ── Tracks List ──────────────────────────────────────────────── */}
      <div className="space-y-1.5">
        {isLoading && tracks.length === 0 ? (
          <div className="space-y-2.5 pt-2">
            {[1, 2, 3, 4, 5, 6].map((i) => (
              <div key={i} className="h-12 melo-skeleton rounded-xl" />
            ))}
          </div>
        ) : tracks.length === 0 ? (
          <div className="p-10 text-center rounded-2xl bg-white/[0.02] border border-white/5 space-y-2">
            <p className="text-sm font-semibold text-white/80">No playable tracks found for this release.</p>
            <p className="text-xs text-zinc-500">All metadata providers returned 0 tracks.</p>
          </div>
        ) : (
          tracks.map((track, idx) => {
            const isCurrent = getTrackId(currentTrack) === getTrackId(track);
            const fullTrack = {
              ...track,
              albumArt: track.albumArt || (displayAlbum as any)?.coverArt || (displayAlbum as any)?.thumbnail || '',
            };
            return (
              <div
                key={idx}
                onClick={() => setQueue(tracks, idx, { type: 'album' as any, name: displayAlbum.title })}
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

                <div className="flex items-center gap-3 shrink-0 ml-4 mr-1">
                  <span className="text-xs text-zinc-500 font-medium">
                    {formatDuration(track.duration)}
                  </span>
                  <div
                    onClick={(e) => e.stopPropagation()}
                    className="hidden group-hover:flex items-center gap-1"
                  >
                    <button
                      type="button"
                      data-testid="track-quick-play-next"
                      title="Play Next"
                      aria-label="Play Next"
                      onClick={(e) => {
                        e.stopPropagation();
                        playNext(fullTrack);
                      }}
                      className="p-1.5 rounded-lg text-zinc-400 hover:text-white hover:bg-white/10 transition-colors cursor-pointer"
                    >
                      <CornerDownRight className="w-3.5 h-3.5" />
                    </button>
                    <button
                      type="button"
                      data-testid="track-quick-add-queue"
                      title="Add to Queue"
                      aria-label="Add to Queue"
                      onClick={(e) => {
                        e.stopPropagation();
                        addToQueue(fullTrack);
                      }}
                      className="p-1.5 rounded-lg text-zinc-400 hover:text-white hover:bg-white/10 transition-colors cursor-pointer"
                    >
                      <ListPlus className="w-3.5 h-3.5" />
                    </button>
                  </div>
                  <div
                    onClick={(e) => e.stopPropagation()}
                    className="opacity-70 group-hover:opacity-100 hover:text-white transition-opacity"
                  >
                    <TrackMenu track={fullTrack} />
                  </div>
                </div>
              </div>
            );
          })
        )}
      </div>
    </motion.div>
  );
}
