import React, { useState, useMemo } from 'react';
import { 
  useFavorites, 
  TrackCard, 
  usePlayerStore, 
  useUIStore, 
  CollectionToolbar, 
  CollectionSortBy, 
  CollectionViewMode, 
  getTrackId, 
  EqualizerBars, 
  TrackMenu,
  DownloadProgressRing,
  useDownloadProgressStore,
  getActiveDownloadForTrack,
  normalizeExternalAddonBaseUrl,
  startTrackRadio,
} from '@melo/ui';
import Link from '../../../../packages/ui/src/shims/link';
import { Heart, ChevronLeft, Play, Shuffle, Clock, Disc, Loader2, Radio } from 'lucide-react';
import { motion } from 'framer-motion';

function formatDuration(sec?: number) {
  if (!sec) return '0:00';
  const m = Math.floor(sec / 60);
  const s = Math.floor(sec % 60);
  return `${m}:${s < 10 ? '0' : ''}${s}`;
}

export function FavoritesPage() {
  const { data: favorites, isLoading } = useFavorites();
  const { setQueue, currentTrack, isPlaying } = usePlayerStore();
  const { pinnedItems, togglePinItem, externalLosslessUrl } = useUIStore();
  const activeDownloads = useDownloadProgressStore((s) => s.activeDownloads);
  const batchFlac = useDownloadProgressStore((s) => s.batchFlac);
  const startBatchFlacDownload = useDownloadProgressStore((s) => s.startBatchFlacDownload);
  const cancelBatchFlacDownload = useDownloadProgressStore((s) => s.cancelBatchFlacDownload);
  const hasLosslessServer = Boolean(normalizeExternalAddonBaseUrl(externalLosslessUrl));

  const [filterQuery, setFilterQuery] = useState('');
  const [sortBy, setSortBy] = useState<CollectionSortBy>('default');
  const [viewMode, setViewMode] = useState<CollectionViewMode>('grid');

  const rawTracks = favorites || [];
  const favoritesSource = { type: 'favorites' as const, name: 'Liked Music' };

  const isPinned = pinnedItems.some((p) => p.id === 'favorites-page');
  const handleTogglePin = () => {
    togglePinItem({
      id: 'favorites-page',
      type: 'favorites',
      title: 'Favorites',
      subtitle: 'Liked Music',
      href: '/favorites',
    });
  };

  const displayedTracks = useMemo(() => {
    let list = [...rawTracks];
    if (filterQuery.trim()) {
      const q = filterQuery.toLowerCase().trim();
      list = list.filter(
        (t) =>
          (t.title && t.title.toLowerCase().includes(q)) ||
          (t.artist && t.artist.toLowerCase().includes(q)) ||
          (t.album && t.album.toLowerCase().includes(q))
      );
    }
    if (sortBy === 'title') {
      list.sort((a, b) => a.title.localeCompare(b.title));
    } else if (sortBy === 'artist') {
      list.sort((a, b) => (a.artist || '').localeCompare(b.artist || ''));
    } else if (sortBy === 'duration') {
      list.sort((a, b) => (b.duration || 0) - (a.duration || 0));
    }
    return list;
  }, [rawTracks, filterQuery, sortBy]);

  const handlePlayAll = () => {
    if (displayedTracks.length === 0) return;
    setQueue(displayedTracks, 0, favoritesSource);
  };

  const handleShuffle = () => {
    if (displayedTracks.length === 0) return;
    const shuffled = [...displayedTracks].sort(() => Math.random() - 0.5);
    setQueue(shuffled, 0, favoritesSource);
    usePlayerStore.setState({ isShuffle: true });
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
            Your collection • {rawTracks.length} track{rawTracks.length !== 1 ? 's' : ''}
          </p>

          {rawTracks.length > 0 && (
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
              {rawTracks.length > 0 && (
                <button
                  onClick={() => void startTrackRadio(rawTracks[0])}
                  className="px-4 py-2.5 rounded-full bg-cyan-500/15 hover:bg-cyan-500/25 border border-cyan-500/30 text-cyan-200 font-medium text-xs flex items-center gap-2 transition-all active:scale-95 cursor-pointer"
                  title="Start Radio from Favorites"
                >
                  <Radio className="w-3.5 h-3.5 text-cyan-400" />
                  <span>Start Radio</span>
                </button>
              )}
              {hasLosslessServer && (
                <button
                  onClick={() =>
                    batchFlac?.isRunning
                      ? cancelBatchFlacDownload()
                      : startBatchFlacDownload(rawTracks)
                  }
                  className="px-4 py-2.5 rounded-full bg-emerald-500/15 hover:bg-emerald-500/25 border border-emerald-500/30 text-emerald-300 font-medium text-xs flex items-center gap-2 transition-all active:scale-95 cursor-pointer shadow-md"
                  title="Download all favorites sequentially as FLAC (skips tracks already saved)"
                >
                  {batchFlac?.isRunning ? (
                    <>
                      <Loader2 className="w-3.5 h-3.5 animate-spin text-emerald-300" />
                      <span>
                        FLAC {batchFlac.completed}/{batchFlac.total} (Cancel)
                      </span>
                    </>
                  ) : (
                    <>
                      <Disc className="w-3.5 h-3.5 text-emerald-400" />
                      <span>Download All as FLAC</span>
                    </>
                  )}
                </button>
              )}
            </div>
          )}
        </div>
      </div>

      {/* In-Collection Search, Sort & View Toolbar */}
      {rawTracks.length > 0 && (
        <CollectionToolbar
          filterQuery={filterQuery}
          onFilterChange={setFilterQuery}
          sortBy={sortBy}
          onSortChange={setSortBy}
          viewMode={viewMode}
          onViewModeChange={setViewMode}
          isPinned={isPinned}
          onTogglePin={handleTogglePin}
          totalCount={rawTracks.length}
        />
      )}

      {/* Tracks Display */}
      {isLoading ? (
        <div className="grid grid-cols-2 sm:grid-cols-3 md:grid-cols-4 lg:grid-cols-5 xl:grid-cols-6 gap-4">
          {[1, 2, 3, 4, 5, 6].map((i) => (
            <div key={i} className="h-64 melo-skeleton rounded-2xl" />
          ))}
        </div>
      ) : displayedTracks.length > 0 ? (
        viewMode === 'grid' ? (
          <div className="grid grid-cols-2 sm:grid-cols-3 md:grid-cols-4 lg:grid-cols-5 xl:grid-cols-6 gap-4">
            {displayedTracks.map((track, idx) => (
              <TrackCard
                key={`${track.providerTrackId || track.id}-${idx}`}
                track={track}
                contextQueue={displayedTracks}
                trackIndex={idx}
                queueSource={favoritesSource}
              />
            ))}
          </div>
        ) : (
          <div className="space-y-1.5">
            <div className="flex items-center justify-between px-4 py-2 text-xs font-semibold uppercase tracking-wider text-zinc-400 border-b border-white/5">
              <div className="flex items-center gap-4">
                <span className="w-6 text-center">#</span>
                <span>Title</span>
              </div>
              <div className="flex items-center gap-6">
                <span className="hidden md:inline">Album</span>
                <Clock className="w-3.5 h-3.5" />
                <span className="w-6" />
              </div>
            </div>

            {displayedTracks.map((track, idx) => {
              const isCurrent = getTrackId(currentTrack) === getTrackId(track);
              return (
                <div
                  key={`${track.providerTrackId || track.id}-${idx}`}
                  onClick={() => setQueue(displayedTracks, idx, favoritesSource)}
                  className={`flex items-center justify-between p-3 rounded-2xl border transition-all cursor-pointer group ${
                    isCurrent
                      ? 'bg-primary/20 border-primary/40 text-primary'
                      : 'bg-white/5 hover:bg-white/10 border-white/5 text-white'
                  }`}
                >
                  <div className="flex items-center gap-3.5 truncate">
                    <span className="text-xs font-bold text-zinc-500 w-6 text-center shrink-0">
                      {isCurrent && isPlaying ? <EqualizerBars isPlaying /> : idx + 1}
                    </span>
                    <div className="w-10 h-10 rounded-lg overflow-hidden bg-zinc-900 shrink-0 border border-white/10">
                      {track.albumArt && (
                        <img src={track.albumArt} alt={track.title} className="w-full h-full object-cover" />
                      )}
                    </div>
                    <div className="truncate">
                      <p className={`text-sm font-semibold truncate ${isCurrent ? 'text-primary' : 'text-white group-hover:text-primary transition-colors'}`}>
                        {track.title}
                      </p>
                      <p className="text-xs text-zinc-400 truncate mt-0.5">
                        {track.artist}
                      </p>
                    </div>
                  </div>

                  <div className="flex items-center gap-4 sm:gap-6 shrink-0" onClick={(e) => e.stopPropagation()}>
                    {getActiveDownloadForTrack(activeDownloads, track) && (
                      <DownloadProgressRing
                        progress={getActiveDownloadForTrack(activeDownloads, track)!}
                        compact
                      />
                    )}
                    <span className="text-xs text-zinc-400 hidden md:inline max-w-[180px] truncate">
                      {track.album || '—'}
                    </span>
                    <span className="text-xs font-mono text-zinc-400">
                      {formatDuration(track.duration)}
                    </span>
                    <TrackMenu track={track} />
                  </div>
                </div>
              );
            })}
          </div>
        )
      ) : rawTracks.length > 0 && filterQuery ? (
        <div className="p-16 rounded-3xl border border-dashed border-white/10 flex flex-col items-center justify-center text-center space-y-3 bg-white/[0.02]">
          <Heart className="w-10 h-10 text-zinc-600 mb-1 opacity-50" />
          <h3 className="text-lg font-bold text-white">No tracks matching &ldquo;{filterQuery}&rdquo;</h3>
          <p className="text-xs text-zinc-400 max-w-sm">
            Try adjusting your search query or reset the filter.
          </p>
          <button
            onClick={() => setFilterQuery('')}
            className="px-4 py-1.5 rounded-xl bg-white/10 hover:bg-white/20 text-xs text-white font-semibold transition-colors cursor-pointer"
          >
            Clear Filter
          </button>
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
