import React, { useState, useEffect } from 'react';
import { 
  usePlaylist, 
  usePlayerStore, 
  TrackCard,
  PlaylistCover,
  EditPlaylistModal,
  useRemoveTrackFromPlaylist,
  useReorderPlaylistTracks,
  Track,
  exportPlaylistToM3U8,
  exportPlaylistToJson,
  exportPlaylistToText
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
  X,
  Download,
  FileText,
  FileCode,
  Share2
} from 'lucide-react';
import { motion, AnimatePresence } from 'framer-motion';
import { toast } from 'sonner';
import { useQueryClient } from '@tanstack/react-query';

export function PlaylistDetailPage() {
  const params = useParams();
  const router = useRouter();
  const playlistId = (params?.id as string) || '';

  const { data: playlist, isLoading } = usePlaylist(playlistId);
  const { setQueue } = usePlayerStore();
  const removeTrackMutation = useRemoveTrackFromPlaylist();
  const reorderMutation = useReorderPlaylistTracks();
  const queryClient = useQueryClient();

  const [isEditModalOpen, setIsEditModalOpen] = useState(false);
  const [isExportMenuOpen, setIsExportMenuOpen] = useState(false);
  const [isReorderMode, setIsReorderMode] = useState(false);
  const [orderedTracks, setOrderedTracks] = useState<Track[]>([]);

  const tracks: Track[] = playlist?.tracks || [];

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

  const handleRemoveTrack = (trackId: string) => {
    if (!playlistId || !trackId) return;

    // Optimistic local update for Reorder Mode
    setOrderedTracks((prev) => prev.filter((t) => (t.providerTrackId || t.id) !== trackId));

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
      <div className="p-8 max-w-7xl mx-auto space-y-8 animate-pulse">
        <div className="h-48 bg-white/5 rounded-3xl" />
        <div className="grid grid-cols-2 sm:grid-cols-4 gap-4">
          {[1, 2, 3, 4].map((i) => (
            <div key={i} className="h-64 bg-white/5 rounded-2xl" />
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
          <span className="text-xs font-bold uppercase tracking-widest text-primary">Custom Playlist</span>
          <h1 className="text-3xl sm:text-5xl font-black text-white tracking-tight">{playlist.name}</h1>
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

            <button
              onClick={() => setIsEditModalOpen(true)}
              className="px-4 py-2.5 rounded-full bg-white/10 hover:bg-white/20 text-white font-medium text-xs flex items-center gap-2 transition-all active:scale-95 cursor-pointer"
              title="Edit Playlist details & songs"
            >
              <Edit3 className="w-3.5 h-3.5 text-primary" />
              <span>Edit Playlist</span>
            </button>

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

      {/* Main Content: Normal Grid vs In-Place Reorder List */}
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
      ) : tracks.length > 0 ? (
        <div className="grid grid-cols-2 sm:grid-cols-3 md:grid-cols-4 lg:grid-cols-5 xl:grid-cols-6 gap-4">
          {tracks.map((track: any, idx: number) => (
            <TrackCard
              key={`${track.providerTrackId || track.id}-${idx}`}
              track={track}
              contextQueue={tracks}
              trackIndex={idx}
              queueSource={{ type: 'custom', name: playlist.name }}
              onRemoveFromPlaylist={() => handleRemoveTrack(track.providerTrackId || track.id)}
            />
          ))}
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
    </motion.div>
  );
}
