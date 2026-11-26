'use client';

import { useState } from 'react';
import { usePlaylists, useCreatePlaylist, useAddTrackToPlaylist, useAddTracksToPlaylistBulk } from '../../hooks/queries';
import { Track } from '../../store/usePlayerStore';
import { isSameTrack } from '../../lib/trackDeduplication';
import { toast } from 'sonner';
import { X, Plus, Loader2, AlertTriangle } from 'lucide-react';
import { PlaylistCover } from './PlaylistCover';

interface PlaylistModalProps {
  isOpen: boolean;
  onClose: () => void;
  track: Track | Track[] | null;
}

export function PlaylistModal({ isOpen, onClose, track }: PlaylistModalProps) {
  const { data: playlists, isLoading } = usePlaylists();
  const createPlaylist = useCreatePlaylist();
  const addTrack = useAddTrackToPlaylist();
  const addTracksBulk = useAddTracksToPlaylistBulk();

  const [isCreating, setIsCreating] = useState(false);
  const [newPlaylistName, setNewPlaylistName] = useState('');
  const [duplicateConfirm, setDuplicateConfirm] = useState<{
    playlistId: string;
    playlistName: string;
  } | null>(null);

  if (!isOpen) return null;

  const handleCreate = async (e: React.FormEvent) => {
    e.preventDefault();
    if (!newPlaylistName.trim()) return;

    createPlaylist.mutate(
      { name: newPlaylistName },
      {
        onSuccess: async (newPlaylist) => {
          setNewPlaylistName('');
          setIsCreating(false);
          const id = (newPlaylist as any)._id || (newPlaylist as any).id;
          
          if (track) {
            await handleAddToPlaylist(id, newPlaylistName, true);
          } else {
            toast.success('Playlist created!');
          }
        },
        onError: () => toast.error('Failed to create playlist')
      }
    );
  };

  const handleAddToPlaylist = async (playlistId: string, playlistName: string, force: boolean = false) => {
    if (!track) return;
    
    // Check if the track already exists in this playlist
    if (!force && !Array.isArray(track)) {
      const targetPl = playlists?.find((p: any) => ((p._id || p.id) === playlistId));
      const isAlreadyIn = targetPl?.tracks?.some((t: Track) => isSameTrack(t, track));
      if (isAlreadyIn) {
        setDuplicateConfirm({ playlistId, playlistName });
        return;
      }
    }

    try {
      if (Array.isArray(track)) {
        await addTracksBulk.mutateAsync({ playlistId, tracks: track });
        toast.success(`Added ${track.length} tracks to ${playlistName}`);
      } else {
        await addTrack.mutateAsync({ playlistId, track });
        toast.success(`Added to ${playlistName}`);
      }
      setDuplicateConfirm(null);
      onClose();
    } catch (e) {
      toast.error('Failed to add to playlist');
    }
  };

  return (
    <div
      className="fixed inset-0 z-[100] flex items-center justify-center bg-black/70 p-4 transition-all"
      style={{
        WebkitBackdropFilter: 'blur(28px) saturate(135%)',
        backdropFilter: 'blur(28px) saturate(135%)',
      }}
    >
      <div
        className="w-full max-w-md liquid-glass-card rounded-3xl border border-white/12 shadow-[0_20px_50px_rgba(0,0,0,0.85)] overflow-hidden flex flex-col max-h-[80vh] transform-gpu will-change-transform animate-in fade-in zoom-in-95 duration-200"
        style={{
          WebkitBackdropFilter: 'blur(28px) saturate(135%)',
          backdropFilter: 'blur(28px) saturate(135%)',
        }}
      >
        
        <div className="flex items-center justify-between p-4 border-b border-white/10">
          <h2 className="text-xl font-semibold text-white">Add to Playlist</h2>
          <button onClick={onClose} className="p-2 hover:bg-white/10 rounded-full transition-colors text-muted-foreground hover:text-white">
            <X className="w-5 h-5" />
          </button>
        </div>

        <div className="p-4 flex-1 overflow-y-auto">
          {isCreating ? (
            <form onSubmit={handleCreate} className="mb-6 space-y-3">
              <input
                type="text"
                autoFocus
                placeholder="Playlist name..."
                value={newPlaylistName}
                onChange={(e) => setNewPlaylistName(e.target.value)}
                className="w-full px-4 py-2 rounded-lg bg-black/40 border border-white/10 focus:border-primary outline-none text-white"
              />
              <div className="flex gap-2">
                <button 
                  type="button" 
                  onClick={() => setIsCreating(false)}
                  className="flex-1 py-2 rounded-lg bg-white/5 hover:bg-white/10 text-white text-sm font-medium transition-colors"
                >
                  Cancel
                </button>
                <button 
                  type="submit" 
                  disabled={createPlaylist.isPending || !newPlaylistName.trim()}
                  className="flex-1 py-2 rounded-lg bg-primary hover:bg-accent text-black text-sm font-semibold transition-colors disabled:opacity-50"
                >
                  {createPlaylist.isPending ? 'Creating...' : 'Create'}
                </button>
              </div>
            </form>
          ) : (
            <button 
              onClick={() => setIsCreating(true)}
              className="w-full mb-6 p-4 rounded-xl border border-dashed border-white/20 hover:border-primary/50 hover:bg-primary/5 flex items-center justify-center gap-2 text-muted-foreground hover:text-primary transition-colors"
            >
              <Plus className="w-5 h-5" />
              <span className="font-medium">New Playlist</span>
            </button>
          )}

          {duplicateConfirm && (
            <div className="mb-4 p-4 rounded-2xl bg-amber-500/10 border border-amber-500/25 text-white space-y-3 animate-in fade-in zoom-in-95 duration-150">
              <div className="flex items-center gap-2 text-amber-400 font-semibold text-xs tracking-wide uppercase">
                <AlertTriangle className="w-4 h-4 shrink-0" />
                <span>Track Already in Playlist</span>
              </div>
              <p className="text-xs text-zinc-300 leading-relaxed">
                <span className="font-bold text-white">"{!Array.isArray(track) ? track?.title : 'Track'}"</span> is already in <span className="font-bold text-white">"{duplicateConfirm.playlistName}"</span>. Do you want to add it anyway?
              </p>
              <div className="flex gap-2 pt-1">
                <button
                  type="button"
                  onClick={() => setDuplicateConfirm(null)}
                  className="flex-1 py-2 px-3 rounded-xl bg-white/10 hover:bg-white/15 text-xs font-semibold text-zinc-300 hover:text-white transition-colors cursor-pointer"
                >
                  Cancel
                </button>
                <button
                  type="button"
                  onClick={() => handleAddToPlaylist(duplicateConfirm.playlistId, duplicateConfirm.playlistName, true)}
                  className="flex-1 py-2 px-3 rounded-xl bg-amber-500 hover:bg-amber-400 text-black text-xs font-bold transition-all shadow-md active:scale-95 cursor-pointer"
                >
                  Add Anyway
                </button>
              </div>
            </div>
          )}

          <div className="space-y-2">
            <h3 className="text-xs font-semibold text-muted-foreground uppercase tracking-wider mb-3 px-1">Your Playlists</h3>
            {isLoading ? (
              <div className="flex justify-center p-8">
                <Loader2 className="w-6 h-6 animate-spin text-primary" />
              </div>
            ) : playlists?.length ? (
              playlists.map((pl: any) => (
                <button
                  key={pl._id}
                  onClick={() => handleAddToPlaylist(pl._id, pl.name)}
                  className="w-full text-left p-3 rounded-lg hover:bg-white/5 flex items-center gap-3 transition-colors group"
                >
                  <div className="w-10 h-10 rounded overflow-hidden shrink-0 bg-white/5">
                    {pl.coverImage ? (
                      <img src={pl.coverImage} alt={pl.name} className="w-full h-full object-cover" />
                    ) : (
                      <PlaylistCover tracks={pl.tracks || []} className="w-full h-full" />
                    )}
                  </div>
                  <div className="flex-1 overflow-hidden">
                    <p className="text-sm font-medium text-white truncate">{pl.name}</p>
                    <p className="text-xs text-muted-foreground">{pl.tracks?.length || 0} tracks</p>
                  </div>
                  <Plus className="w-4 h-4 text-white opacity-0 group-hover:opacity-100 transition-opacity" />
                </button>
              ))
            ) : (
              <p className="text-center text-sm text-muted-foreground py-8">No playlists found.</p>
            )}
          </div>
        </div>
      </div>
    </div>
  );
}
