import React, { useState, useEffect } from 'react';
import { 
  usePlaylist, 
  usePlayerStore, 
  useUIStore,
  TrackCard,
  PlaylistCover,
  EditPlaylistModal,
  EditablePlaylistTitle,
  useRemoveTrackFromPlaylist,
  useReorderPlaylistTracks,
  useOfflineSync,
  useMostPlayedMonth,
  useForgottenFavorites,
  useLocalMusicStore,
  Track,
  exportPlaylistToM3U8,
  exportPlaylistToJson,
  exportPlaylistToText,
  ImportPlaylistModal,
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
  useCloudSyncStore,
  useAuthStore,
  createCollabPlaylist,
  getCollabPlaylist,
  syncCollabPlaylist,
  CollabManageModal,
  QrCodeModal,
  isTauriEnvironment,
  sqliteSavePlaylist,
  sqliteSetPlaylistTracks,
  markLocalCollabEnded,
  recordActiveCollabPlaylist,
  hasActiveCollab,
  saveLocalCollabMeta,
  markLocalCollabEndedMeta,
  collabPillLabel,
  type CollabPlaylistDetails,
} from '@melo/ui';
import { useParams, useRouter } from '../../../../packages/ui/src/shims/navigation';
import { 
  ChevronLeft, 
  Play, 
  Shuffle, 
  Music2, 
  Edit3, 
  ArrowUpDown, 
  Check, 
  Trash2, 
  ChevronUp, 
  ChevronDown,
  Save,
  Disc,
  Loader2,
  X,
  Download,
  DownloadCloud,
  FileText,
  FileCode,
  Share2,
  Sparkles,
  Clock,
  Users,
  Lock,
  RefreshCw,
  QrCode,
} from 'lucide-react';
import { motion, AnimatePresence } from 'framer-motion';
import { toast } from 'sonner';
import { useQueryClient } from '@tanstack/react-query';

function DownloadAllFlacButton({ tracks }: { tracks: Track[] }) {
  const externalLosslessUrl = useUIStore((s) => s.externalLosslessUrl);
  const batchFlac = useDownloadProgressStore((s) => s.batchFlac);
  const startBatchFlacDownload = useDownloadProgressStore((s) => s.startBatchFlacDownload);
  const cancelBatchFlacDownload = useDownloadProgressStore((s) => s.cancelBatchFlacDownload);

  if (!normalizeExternalAddonBaseUrl(externalLosslessUrl)) return null;

  return (
    <button
      onClick={() =>
        batchFlac?.isRunning ? cancelBatchFlacDownload() : startBatchFlacDownload(tracks)
      }
      className="px-4 py-2.5 rounded-full bg-emerald-500/15 hover:bg-emerald-500/25 border border-emerald-500/30 text-emerald-300 font-medium text-xs flex items-center gap-2 transition-all active:scale-95 cursor-pointer shadow-md"
      title="Download all playlist tracks sequentially as FLAC (skips tracks already saved)"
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
  );
}

function PlaylistRowProgress({ track }: { track: Track }) {
  const activeDownloads = useDownloadProgressStore((s) => s.activeDownloads);
  const progress = getActiveDownloadForTrack(activeDownloads, track);
  if (!progress) return null;
  return (
    <div className="shrink-0 mr-2" onClick={(e) => e.stopPropagation()}>
      <DownloadProgressRing progress={progress} compact />
    </div>
  );
}

export function PlaylistDetailPage() {
  const params = useParams();
  const router = useRouter();
  const playlistId = (params?.id as string) || '';

  const isMostPlayedMonth = playlistId === 'most-played-month';
  const isForgottenFavorites = playlistId === 'forgotten-favorites';
  const isLocalMusic = playlistId === 'local-music';
  const isDynamic = isMostPlayedMonth || isForgottenFavorites || isLocalMusic;

  const { data: dbPlaylist, isLoading: isDbLoading } = usePlaylist(isDynamic ? '' : playlistId);
  const { data: mostPlayedTracks, isLoading: isMostPlayedLoading } = useMostPlayedMonth();
  const { data: forgottenTracks, isLoading: isForgottenLoading } = useForgottenFavorites();
  const { tracks: localTracks } = useLocalMusicStore();
  const { downloadPlaylistOrAlbum } = useOfflineSync();

  const { setQueue } = usePlayerStore();
  const removeTrackMutation = useRemoveTrackFromPlaylist();
  const reorderMutation = useReorderPlaylistTracks();
  const queryClient = useQueryClient();

  const [isEditModalOpen, setIsEditModalOpen] = useState(false);
  const [isImportModalOpen, setIsImportModalOpen] = useState(false);
  const [isExportMenuOpen, setIsExportMenuOpen] = useState(false);
  const [isReorderMode, setIsReorderMode] = useState(false);
  const [orderedTracks, setOrderedTracks] = useState<Track[]>([]);
  const [collabDetails, setCollabDetails] = useState<CollabPlaylistDetails | null>(null);
  const [isCollabManageOpen, setIsCollabManageOpen] = useState(false);
  const [isCollabQrOpen, setIsCollabQrOpen] = useState(false);
  const [isCollabBusy, setIsCollabBusy] = useState(false);
  const isCloudSignedIn = useCloudSyncStore((s) => s.isSignedIn);
  const openCloudSyncModal = useCloudSyncStore((s) => s.openModal);
  const currentAuthUser = useAuthStore((s) => s.user);

  const [filterQuery, setFilterQuery] = useState('');
  const [sortBy, setSortBy] = useState<CollectionSortBy>('default');
  const [viewMode, setViewMode] = useState<CollectionViewMode>('grid');

  const { currentTrack, isPlaying } = usePlayerStore();
  const { pinnedItems, togglePinItem } = useUIStore();

  const refreshCollabState = React.useCallback(async () => {
    if (isDynamic || !playlistId || !isCloudSignedIn) {
      setCollabDetails(null);
      return;
    }
    const res = await getCollabPlaylist(playlistId);
    if (res.ok && res.data) {
      if (res.data.playlist.status === 'ended') {
        markLocalCollabEnded(playlistId);
        if (isTauriEnvironment()) {
          await sqliteSavePlaylist({
            id: res.data.playlist.id,
            name: res.data.playlist.name,
            description: 'Personal copy',
          }).catch(() => {});
          await sqliteSetPlaylistTracks(res.data.playlist.id, res.data.tracks || []).catch(() => {});
        }
        setCollabDetails(null);
        queryClient.invalidateQueries({ queryKey: ['playlist', playlistId] });
        queryClient.invalidateQueries({ queryKey: ['playlists'] });
        toast.info('Collaboration ended — saved as a personal copy');
      } else {
        recordActiveCollabPlaylist(playlistId);
        setCollabDetails(res.data);
      }
    }
  }, [isDynamic, playlistId, isCloudSignedIn, queryClient]);

  useEffect(() => {
    void refreshCollabState();
  }, [refreshCollabState]);

  const isPinned = pinnedItems.some((p) => p.id === `playlist-${playlistId}`);
  const handleTogglePin = () => {
    togglePinItem({
      id: `playlist-${playlistId}`,
      type: 'playlist',
      title: playlist?.name || 'Playlist',
      subtitle: `${tracks.length} songs`,
      art: playlist?.coverImage,
      href: `/playlist/${playlistId}`,
    });
  };

  // Synthesize dynamic playlist metadata
  const playlist = isMostPlayedMonth
    ? {
        name: 'Most Played This Month',
        description: 'Your top 25 most played tracks from the past 30 days',
        coverImage: mostPlayedTracks?.[0]?.albumArt || undefined,
        tracks: mostPlayedTracks || [],
      }
    : isForgottenFavorites
    ? {
        name: 'Forgotten Favorites',
        description: 'Songs in your Liked Songs that you haven\'t played in over 3 weeks',
        coverImage: forgottenTracks?.[0]?.albumArt || undefined,
        tracks: forgottenTracks || [],
      }
    : isLocalMusic
    ? {
        name: 'Local Music',
        description: 'Personal offline music files scanned from your computer',
        coverImage: localTracks?.[0]?.albumArt || undefined,
        tracks: localTracks || [],
      }
    : collabDetails
    ? {
        ...(dbPlaylist || {}),
        id: collabDetails.playlist.id,
        _id: collabDetails.playlist.id,
        name: collabDetails.playlist.name,
        description: `${collabDetails.members.length} collaborator${collabDetails.members.length !== 1 ? 's' : ''}`,
        tracks: collabDetails.tracks,
      }
    : dbPlaylist;

  const isLoading = isDynamic
    ? (isMostPlayedMonth ? isMostPlayedLoading : isForgottenFavorites ? isForgottenLoading : false)
    : (isDbLoading && !collabDetails);

  const tracks: Track[] = playlist?.tracks || [];

  const displayedTracks = React.useMemo(() => {
    let list = [...tracks];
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
  }, [tracks, filterQuery, sortBy]);

  const formatSec = (sec?: number) => {
    if (!sec) return '0:00';
    const m = Math.floor(sec / 60);
    const s = Math.floor(sec % 60);
    return `${m}:${s < 10 ? '0' : ''}${s}`;
  };

  useEffect(() => {
    if (!isReorderMode) {
      setOrderedTracks(tracks);
    }
  }, [tracks, isReorderMode]);

  const handlePlayAll = () => {
    if (tracks.length === 0) return;
    setQueue(tracks, 0, { type: 'custom', name: playlist?.name || 'Playlist' });
  };

  const handleShuffle = () => {
    if (tracks.length === 0) return;
    const shuffled = [...tracks].sort(() => Math.random() - 0.5);
    setQueue(shuffled, 0, { type: 'custom', name: playlist?.name || 'Playlist' });
  };

  const handleRemoveTrack = (trackId: string, trackKeyOverride?: string) => {
    if (!playlistId || !trackId) return;

    // Optimistic local update for Reorder Mode
    setOrderedTracks((prev) => prev.filter((t) => (t.providerTrackId || t.id) !== trackId));

    if (collabDetails) {
      const key = trackKeyOverride || trackId;
      syncCollabPlaylist(playlistId, {
        changes: [{ trackKey: key, isDeleted: true, updatedAt: Date.now() }],
      }).then((res) => {
        if (res.ok && res.data) {
          setCollabDetails(res.data);
          toast.success('Removed from collaborative playlist');
        } else {
          toast.error(res.error || 'Could not remove track');
        }
      });
      if (!dbPlaylist) return;
    }

    removeTrackMutation.mutate(
      { playlistId, trackId },
      {
        onSuccess: () => {
          toast.success('Track removed from playlist');
        },
        onError: () => {
          setOrderedTracks(tracks);
          toast.error('Failed to remove track');
        },
      }
    );
  };

  const handleMakeCollaborative = async () => {
    if (!isCloudSignedIn) {
      openCloudSyncModal();
      return;
    }
    if (!playlist || isCollabBusy) return;
    setIsCollabBusy(true);
    const res = await createCollabPlaylist({
      name: playlist.name,
      playlistId,
      tracks,
    });
    setIsCollabBusy(false);
    if (!res.ok || !res.data) {
      toast.error(res.error || 'Could not enable collaboration.');
      return;
    }
    recordActiveCollabPlaylist(playlistId);
    saveLocalCollabMeta({
      playlistId,
      status: (res.data.playlist.status as any) ?? 'active',
      memberCount: Math.max(1, res.data.members?.length || 1),
      name: res.data.playlist.name || playlist.name,
      updatedAt: Date.now(),
    });
    setCollabDetails(res.data);
    setIsCollabManageOpen(true);
    toast.success(`Collaborative invite ready: ${res.data.playlist.inviteCode}`);
  };

  const handleMoveTrack = (from: number, to: number) => {
    if (to < 0 || to >= orderedTracks.length || from === to) return;
    const updated = [...orderedTracks];
    const [moved] = updated.splice(from, 1);
    updated.splice(to, 0, moved);
    setOrderedTracks(updated);
  };

  const handleSaveReorder = () => {
    reorderMutation.mutate(
      { playlistId, tracks: orderedTracks },
      {
        onSuccess: () => {
          toast.success('Track order saved successfully');
          setIsReorderMode(false);
        },
        onError: () => toast.error('Failed to save order'),
      }
    );
  };

  if (isLoading) {
    return (
      <div className="p-8 max-w-7xl mx-auto space-y-8">
        <div className="h-48 melo-skeleton rounded-3xl" />
        <div className="grid grid-cols-2 sm:grid-cols-4 gap-4">
          {[1, 2, 3, 4].map((i) => (
            <div key={i} className="h-64 melo-skeleton rounded-2xl" />
          ))}
        </div>
      </div>
    );
  }

  if (!playlist) {
    return (
      <div className="p-12 text-center space-y-4">
        <h3 className="text-xl font-bold text-white">Playlist not found</h3>
        <button onClick={() => router.push('/library')} className="px-4 py-2 bg-white/10 rounded-full text-xs text-white">
          Back to Library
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
      {/* Navigation bar */}
      <div className="flex items-center justify-between">
        <button
          onClick={() => router.push('/library')}
          className="inline-flex w-fit px-3.5 py-1.5 bg-white/5 hover:bg-white/10 rounded-full transition-colors text-white items-center gap-2 text-xs font-semibold cursor-pointer"
        >
          <ChevronLeft className="w-4 h-4" />
          <span>Back to Library</span>
        </button>

        {tracks.length > 1 && (
          <button
            onClick={() => {
              if (isReorderMode) {
                handleSaveReorder();
              } else {
                setOrderedTracks(tracks);
                setIsReorderMode(true);
              }
            }}
            className={`inline-flex items-center gap-2 px-4 py-1.5 rounded-full text-xs font-semibold transition-all cursor-pointer ${
              isReorderMode
                ? 'bg-primary text-black hover:bg-primary/90 shadow-lg shadow-primary/20'
                : 'bg-white/5 hover:bg-white/10 text-white'
            }`}
          >
            {isReorderMode ? (
              <>
                <Check className="w-3.5 h-3.5" />
                <span>Save Reordering</span>
              </>
            ) : (
              <>
                <ArrowUpDown className="w-3.5 h-3.5" />
                <span>Reorder Songs</span>
              </>
            )}
          </button>
        )}
      </div>

      {/* Playlist Hero Header */}
      <div className="flex flex-col sm:flex-row items-center sm:items-end gap-6 pb-6 border-b border-white/5">
        <div className="w-40 h-40 sm:w-48 sm:h-48 rounded-2xl overflow-hidden shadow-2xl shrink-0 bg-zinc-900 border border-white/10">
          {playlist.coverImage ? (
            <img src={playlist.coverImage} alt={playlist.name} className="w-full h-full object-cover" />
          ) : (
            <PlaylistCover tracks={tracks} className="w-full h-full rounded-2xl" />
          )}
        </div>

        <div className="flex-1 space-y-2 text-center sm:text-left">
          <div className="flex flex-wrap items-center justify-center sm:justify-start gap-2">
            <span className="text-xs font-bold uppercase tracking-widest text-primary">
              {isDynamic ? 'Smart Playlist' : collabDetails ? 'Collaborative Playlist' : 'Custom Playlist'}
            </span>
            {collabDetails && hasActiveCollab({ collabId: collabDetails.playlist.id, status: collabDetails.playlist.status }) && (
              <span className="px-2.5 py-0.5 rounded-full bg-white/[0.06] border border-white/10 text-white/65 text-[11px] font-semibold inline-flex items-center gap-1">
                <Users className="w-3 h-3" />
                <span>{collabPillLabel(collabDetails.members?.length || 1)}</span>
                {collabDetails.playlist.isLocked && <Lock className="w-3 h-3 text-white/50 ml-0.5" />}
              </span>
            )}
          </div>
          {isDynamic ? (
            <h1 className="text-3xl sm:text-5xl font-black text-white tracking-tight">{playlist.name}</h1>
          ) : (
            <EditablePlaylistTitle
              playlistId={playlistId}
              initialTitle={playlist.name}
              onUpdateTitle={() => {
                queryClient.invalidateQueries({ queryKey: ['playlist', playlistId] });
                queryClient.invalidateQueries({ queryKey: ['playlists'] });
              }}
            />
          )}
          <p className="text-xs text-zinc-400">
            {playlist.description || 'Created by you'} • {tracks.length} track{tracks.length !== 1 ? 's' : ''}
          </p>

          <div className="pt-2 flex flex-wrap items-center justify-center sm:justify-start gap-2.5">
            {tracks.length > 0 && (
              <>
                <button
                  onClick={handlePlayAll}
                  className="px-6 py-2.5 rounded-full bg-primary hover:bg-accent text-zinc-950 font-bold text-xs flex items-center gap-2 shadow-lg shadow-primary/30 transition-all active:scale-95 cursor-pointer"
                >
                  <Play className="w-4 h-4 fill-current" />
                  <span>Play All</span>
                </button>
                <button
                  onClick={handleShuffle}
                  className="p-2.5 rounded-full bg-white/10 hover:bg-white/20 text-white transition-all active:scale-95 cursor-pointer"
                  title="Shuffle"
                >
                  <Shuffle className="w-4 h-4" />
                </button>
              </>
            )}

            {/* One-Click Offline & FLAC Downloaders */}
            {tracks.length > 0 && (
              <>
                <button
                  onClick={() => downloadPlaylistOrAlbum(tracks, playlist.name)}
                  className="px-4 py-2.5 rounded-full bg-cyan-500/15 hover:bg-cyan-500/25 border border-cyan-500/30 text-cyan-300 font-medium text-xs flex items-center gap-2 transition-all active:scale-95 cursor-pointer shadow-md"
                  title="Queue and download all tracks into folder as encrypted .melo files for 100% offline playback"
                >
                  <DownloadCloud className="w-3.5 h-3.5 text-cyan-400" />
                  <span>Download Offline</span>
                </button>
                <DownloadAllFlacButton tracks={tracks} />
              </>
            )}

            {!isDynamic && (
              <button
                onClick={() => setIsEditModalOpen(true)}
                className="px-4 py-2.5 rounded-full bg-white/10 hover:bg-white/20 text-white font-medium text-xs flex items-center gap-2 transition-all active:scale-95 cursor-pointer"
                title="Edit Playlist details & songs"
              >
                <Edit3 className="w-3.5 h-3.5 text-primary" />
                <span>Edit Playlist</span>
              </button>
            )}

            {!isDynamic && (
              <button
                onClick={() => setIsImportModalOpen(true)}
                className="px-4 py-2.5 rounded-full bg-white/10 hover:bg-white/20 text-white font-medium text-xs flex items-center gap-2 transition-all active:scale-95 cursor-pointer"
                title="Import songs from Spotify / YouTube / Apple Music into this playlist"
              >
                <Sparkles className="w-3.5 h-3.5 text-amber-400" />
                <span>Import Songs</span>
              </button>
            )}

            {!isDynamic && (
              collabDetails ? (
                <>
                  <button
                    onClick={() => setIsCollabManageOpen(true)}
                    className="px-4 py-2.5 rounded-full bg-cyan-500/15 hover:bg-cyan-500/25 border border-cyan-400/30 text-cyan-200 font-semibold text-xs flex items-center gap-2 transition-all active:scale-95 cursor-pointer"
                  >
                    <Users className="w-3.5 h-3.5" />
                    <span>Collab ({collabDetails.playlist.inviteCode})</span>
                  </button>
                  <button
                    onClick={() => setIsCollabQrOpen(true)}
                    className="px-3.5 py-2.5 rounded-full bg-amber-400/15 hover:bg-amber-400/25 border border-amber-400/30 text-amber-200 font-semibold text-xs flex items-center gap-1.5 transition-all active:scale-95 cursor-pointer"
                    title="Share collaborative QR & invite link"
                  >
                    <QrCode className="w-3.5 h-3.5" />
                    <span>Share QR</span>
                  </button>
                  <button
                    onClick={() => void refreshCollabState()}
                    className="p-2.5 rounded-full bg-white/10 hover:bg-white/20 text-white transition-all active:scale-95 cursor-pointer"
                    title="Refresh collaborative playlist"
                  >
                    <RefreshCw className="w-3.5 h-3.5" />
                  </button>
                </>
              ) : (
                <button
                  onClick={handleMakeCollaborative}
                  disabled={isCollabBusy}
                  className="px-4 py-2.5 rounded-full bg-white/10 hover:bg-white/20 text-white font-medium text-xs flex items-center gap-2 transition-all active:scale-95 cursor-pointer disabled:opacity-50"
                >
                  <Users className="w-3.5 h-3.5 text-cyan-300" />
                  <span>{isCollabBusy ? 'Enabling...' : 'Make Collaborative'}</span>
                </button>
              )
            )}

            {/* Export Playlist Dropdown */}
            <div className="relative">
              <button
                onClick={() => setIsExportMenuOpen(!isExportMenuOpen)}
                className="px-4 py-2.5 rounded-full bg-white/10 hover:bg-white/20 text-white font-medium text-xs flex items-center gap-2 transition-all active:scale-95 cursor-pointer"
                title="Export or backup playlist"
              >
                <Download className="w-3.5 h-3.5 text-cyan-400" />
                <span>Export</span>
                <ChevronDown className="w-3 h-3 text-zinc-400" />
              </button>

              <AnimatePresence>
                {isExportMenuOpen && (
                  <motion.div
                    initial={{ opacity: 0, y: 8, scale: 0.95 }}
                    animate={{ opacity: 1, y: 0, scale: 1 }}
                    exit={{ opacity: 0, y: 8, scale: 0.95 }}
                    transition={{ duration: 0.15 }}
                    className="absolute left-0 sm:left-auto sm:right-0 mt-2 w-56 p-2 rounded-2xl liquid-glass-card border border-white/15 shadow-2xl backdrop-blur-2xl z-30 space-y-1 select-none"
                    style={{
                      WebkitBackdropFilter: 'blur(30px) saturate(140%)',
                      backdropFilter: 'blur(30px) saturate(140%)',
                    }}
                  >
                    <div className="px-3 py-1.5 border-b border-white/10 mb-1">
                      <p className="text-[10px] font-bold uppercase tracking-wider text-zinc-400">Export Playlist</p>
                    </div>

                    <button
                      onClick={() => {
                        setIsExportMenuOpen(false);
                        exportPlaylistToM3U8(playlist.name, tracks);
                        toast.success(`Exported ${tracks.length} tracks to .M3U8`);
                      }}
                      className="w-full flex items-center gap-2.5 px-3 py-2 text-xs font-medium text-zinc-200 hover:text-white hover:bg-white/10 rounded-xl transition-colors cursor-pointer text-left"
                    >
                      <Download className="w-3.5 h-3.5 text-primary" />
                      <div>
                        <p className="font-semibold text-white">Standard M3U8 (.m3u8)</p>
                        <p className="text-[10px] text-zinc-400">For VLC, Apple Music & players</p>
                      </div>
                    </button>

                    <button
                      onClick={() => {
                        setIsExportMenuOpen(false);
                        exportPlaylistToJson(playlist);
                        toast.success('Exported playlist backup to .JSON');
                      }}
                      className="w-full flex items-center gap-2.5 px-3 py-2 text-xs font-medium text-zinc-200 hover:text-white hover:bg-white/10 rounded-xl transition-colors cursor-pointer text-left"
                    >
                      <FileCode className="w-3.5 h-3.5 text-cyan-400" />
                      <div>
                        <p className="font-semibold text-white">JSON Manifest (.json)</p>
                        <p className="text-[10px] text-zinc-400">Full backup & MELØ migration</p>
                      </div>
                    </button>

                    <button
                      onClick={() => {
                        setIsExportMenuOpen(false);
                        exportPlaylistToText(playlist.name, tracks);
                        toast.success('Exported clean tracklist as .TXT');
                      }}
                      className="w-full flex items-center gap-2.5 px-3 py-2 text-xs font-medium text-zinc-200 hover:text-white hover:bg-white/10 rounded-xl transition-colors cursor-pointer text-left"
                    >
                      <FileText className="w-3.5 h-3.5 text-amber-400" />
                      <div>
                        <p className="font-semibold text-white">Tracklist Text (.txt)</p>
                        <p className="text-[10px] text-zinc-400">Numbered sharing format</p>
                      </div>
                    </button>
                  </motion.div>
                )}
              </AnimatePresence>
            </div>
          </div>
        </div>
      </div>

      {/* Main Content: Normal Grid/Table vs In-Place Reorder List */}
      {!isReorderMode && tracks.length > 0 && (
        <CollectionToolbar
          filterQuery={filterQuery}
          onFilterChange={setFilterQuery}
          sortBy={sortBy}
          onSortChange={setSortBy}
          viewMode={viewMode}
          onViewModeChange={setViewMode}
          isPinned={isPinned}
          onTogglePin={handleTogglePin}
          totalCount={tracks.length}
        />
      )}

      {isReorderMode ? (
        <div className="space-y-4">
          <div className="flex items-center justify-between p-3 rounded-2xl bg-primary/10 border border-primary/20 text-primary text-xs">
            <span className="font-semibold">Reorder Mode Active</span>
            <div className="flex items-center gap-2">
              <button
                onClick={() => setIsReorderMode(false)}
                className="px-3 py-1 rounded-lg bg-white/10 hover:bg-white/20 text-white transition-colors cursor-pointer"
              >
                Cancel
              </button>
              <button
                onClick={handleSaveReorder}
                className="flex items-center gap-1.5 px-4 py-1 rounded-lg bg-primary text-black font-bold hover:bg-primary/90 transition-colors cursor-pointer"
              >
                <Save className="w-3.5 h-3.5" />
                <span>Save Order</span>
              </button>
            </div>
          </div>

          <div className="space-y-2">
            {orderedTracks.map((track, idx) => (
              <div
                key={`${track.providerTrackId || track.id}-${idx}`}
                className="flex items-center gap-3 p-3 rounded-xl bg-white/[0.04] border border-white/5 hover:border-white/15 transition-all"
              >
                <span className="w-7 text-center font-mono font-bold text-xs text-zinc-500">
                  {idx + 1}
                </span>

                <div className="w-12 h-12 rounded-lg overflow-hidden bg-zinc-900 shrink-0">
                  {track.albumArt ? (
                    <img src={track.albumArt} alt={track.title} className="w-full h-full object-cover" />
                  ) : (
                    <div className="w-full h-full flex items-center justify-center text-zinc-600">
                      <Music2 className="w-5 h-5" />
                    </div>
                  )}
                </div>

                <div className="flex-1 min-w-0">
                  <h4 className="text-sm font-bold text-white truncate">{track.title}</h4>
                  <p className="text-xs text-zinc-400 truncate">{track.artist}</p>
                </div>

                {/* Move Controls */}
                <div className="flex items-center gap-1 shrink-0">
                  <button
                    onClick={() => handleMoveTrack(idx, idx - 1)}
                    disabled={idx === 0}
                    className="p-1.5 rounded-lg text-zinc-400 hover:text-white hover:bg-white/10 disabled:opacity-20 cursor-pointer disabled:cursor-not-allowed transition-colors"
                    title="Move up"
                  >
                    <ChevronUp className="w-4 h-4" />
                  </button>
                  <button
                    onClick={() => handleMoveTrack(idx, idx + 1)}
                    disabled={idx === orderedTracks.length - 1}
                    className="p-1.5 rounded-lg text-zinc-400 hover:text-white hover:bg-white/10 disabled:opacity-20 cursor-pointer disabled:cursor-not-allowed transition-colors"
                    title="Move down"
                  >
                    <ChevronDown className="w-4 h-4" />
                  </button>
                  <button
                    onClick={() => handleRemoveTrack(track.providerTrackId || track.id)}
                    className="p-1.5 rounded-lg text-red-400 hover:text-red-300 hover:bg-red-500/10 cursor-pointer transition-colors ml-1"
                    title="Remove from playlist"
                  >
                    <Trash2 className="w-4 h-4" />
                  </button>
                </div>
              </div>
            ))}
          </div>
        </div>
      ) : displayedTracks.length > 0 ? (
        viewMode === 'grid' ? (
          <div className="grid grid-cols-2 sm:grid-cols-3 md:grid-cols-4 lg:grid-cols-5 xl:grid-cols-6 gap-4">
            {displayedTracks.map((track: any, idx: number) => (
              <div key={`${track.providerTrackId || track.id}-${idx}`} className="space-y-1">
                <TrackCard
                  track={track}
                  contextQueue={displayedTracks}
                  trackIndex={idx}
                  queueSource={{ type: 'custom', name: playlist.name }}
                  onRemoveFromPlaylist={() => handleRemoveTrack(track.providerTrackId || track.id, track.trackKey)}
                />
                {track.addedByName && (
                  <p className="text-[10px] text-cyan-300/80 px-1 truncate">
                    Added by {track.addedByName}
                  </p>
                )}
              </div>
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

            {displayedTracks.map((track: any, idx: number) => {
              const isCurrent = getTrackId(currentTrack) === getTrackId(track);
              return (
                <div
                  key={`${track.providerTrackId || track.id}-${idx}`}
                  onClick={() => setQueue(displayedTracks, idx, { type: 'custom', name: playlist.name })}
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
                        {track.addedByName ? (
                          <span className="text-cyan-300/85"> · Added by {track.addedByName}</span>
                        ) : null}
                      </p>
                    </div>
                  </div>

                  <PlaylistRowProgress track={track} />
                  <div className="flex items-center gap-6 shrink-0" onClick={(e) => e.stopPropagation()}>
                    <span className="text-xs text-zinc-400 hidden md:inline max-w-[180px] truncate">
                      {track.album || '—'}
                    </span>
                    <span className="text-xs font-mono text-zinc-400">
                      {formatSec(track.duration)}
                    </span>
                    <TrackMenu 
                      track={track} 
                      onRemoveFromPlaylist={() => handleRemoveTrack(track.providerTrackId || track.id, track.trackKey)} 
                    />
                  </div>
                </div>
              );
            })}
          </div>
        )
      ) : tracks.length > 0 && filterQuery ? (
        <div className="p-16 rounded-3xl border border-dashed border-white/10 flex flex-col items-center justify-center text-center space-y-3 bg-white/[0.02]">
          <Music2 className="w-10 h-10 text-zinc-600 mb-1 opacity-50" />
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
          <Music2 className="w-12 h-12 text-zinc-600 mb-2 opacity-50" />
          <h3 className="text-xl font-bold text-white">This playlist is empty</h3>
          <p className="text-xs text-zinc-400 max-w-sm">
            Add tracks to this playlist by clicking the three dots menu on any song card!
          </p>
        </div>
      )}

      {/* Edit Playlist Modal (Name, Description, Reorder, Remove) */}
      <EditPlaylistModal
        isOpen={isEditModalOpen}
        onClose={() => setIsEditModalOpen(false)}
        playlist={{
          _id: playlist._id || playlist.id,
          id: playlist.id || playlist._id,
          name: playlist.name,
          description: playlist.description,
          coverImage: playlist.coverImage,
          tracks,
        }}
        onSuccess={() => {
          queryClient.invalidateQueries({ queryKey: ['playlist', playlistId] });
          queryClient.invalidateQueries({ queryKey: ['playlists'] });
        }}
      />

      <ImportPlaylistModal
        isOpen={isImportModalOpen}
        onClose={() => setIsImportModalOpen(false)}
        targetPlaylistId={playlistId}
        targetPlaylistName={playlist.name}
      />

      <CollabManageModal
        isOpen={isCollabManageOpen}
        onClose={() => setIsCollabManageOpen(false)}
        details={collabDetails}
        currentUserId={currentAuthUser?.id}
        onUpdated={(next) => {
          setCollabDetails(next);
          if (next) {
            recordActiveCollabPlaylist(playlistId);
            saveLocalCollabMeta({
              playlistId,
              status: (next.playlist.status as any) ?? 'active',
              memberCount: Math.max(1, next.members?.length || 1),
              name: next.playlist.name,
              updatedAt: Date.now(),
            });
          }
        }}
        onEnded={() => {
          setCollabDetails(null);
          markLocalCollabEnded(playlistId);
          markLocalCollabEndedMeta(playlistId, playlist?.name);
          queryClient.invalidateQueries({ queryKey: ['playlist', playlistId] });
          queryClient.invalidateQueries({ queryKey: ['playlists'] });
        }}
      />

      {collabDetails && (
        <QrCodeModal
          isOpen={isCollabQrOpen}
          onClose={() => setIsCollabQrOpen(false)}
          title="Collaborative Playlist QR"
          subtitle={`Scan or enter code ${collabDetails.playlist.inviteCode}`}
          payload={`melo://collab/${collabDetails.playlist.inviteCode}`}
          badgeText={collabDetails.playlist.inviteCode}
        />
      )}
    </motion.div>
  );
}
