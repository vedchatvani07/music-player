import { useState, useEffect } from 'react';
import { X, FolderPlus, ListPlus } from 'lucide-react';
import { toast } from 'sonner';
import { usePlaylists, useCreatePlaylist, useAddTracksToPlaylistBulk } from '@/hooks/queries';
import { isSameTrack } from '@/lib/trackDeduplication';
import { Track } from '@/store/usePlayerStore';
import api from '@/lib/api';

interface ImportPlaylistModalProps {
  isOpen: boolean;
  onClose: () => void;
  targetPlaylistId?: string;
  targetPlaylistName?: string;
}

export function ImportPlaylistModal({ isOpen, onClose, targetPlaylistId, targetPlaylistName }: ImportPlaylistModalProps) {
  const [url, setUrl] = useState('');
  const [isLoading, setIsLoading] = useState(false);
  const [progressMsg, setProgressMsg] = useState('');
  const { data: playlists } = usePlaylists();
  const [selectedDestination, setSelectedDestination] = useState<string>(targetPlaylistId || 'new');
  const createPlaylist = useCreatePlaylist();
  const addTracksBulk = useAddTracksToPlaylistBulk();

  useEffect(() => {
    if (targetPlaylistId) {
      setSelectedDestination(targetPlaylistId);
    }
  }, [targetPlaylistId]);

  if (!isOpen) return null;

  const handleImport = async (e: React.FormEvent) => {
    e.preventDefault();
    if (!url.trim()) return;

    setIsLoading(true);
    setProgressMsg('Extracting playlist tracks...');
    const toastId = toast.loading('Reading playlist metadata...');

    try {
      const res = await api.post('/music/playlist/import', { url: url.trim() });
      const data = res.data?.data;

      if (!data || !data.tracks || data.tracks.length === 0) {
        throw new Error('No tracks found in the playlist URL');
      }

      const playlistName = data.title || data.name || 'Imported Playlist';
      const notFoundTracks: string[] = [];
      const validTracks: any[] = [];
      const total = data.tracks.length;

      setProgressMsg(`Matching ${total} tracks with streaming engine...`);

      for (let i = 0; i < data.tracks.length; i++) {
        const t = data.tracks[i];
        try {
          let trackToAdd = t;
          if (!t.providerTrackId && !t.id) {
            const searchRes = await api.get(`/music/search?q=${encodeURIComponent(t.title + ' ' + (t.artist || ''))}&type=song`);
            if (searchRes.data?.data?.[0]) {
              trackToAdd = searchRes.data.data[0];
            } else {
              notFoundTracks.push(`${t.title} by ${t.artist || 'Unknown'}`);
              continue;
            }
          }
          validTracks.push(trackToAdd);
        } catch {
          notFoundTracks.push(`${t.title} by ${t.artist || 'Unknown'}`);
        }
      }

      // Path A: Importing into an existing playlist (Merge & Deduplicate)
      if (selectedDestination !== 'new') {
        const targetPl = playlists?.find((p: any) => (p._id || p.id) === selectedDestination);
        const existingTracks: Track[] = targetPl?.tracks || [];
        const destName = targetPl?.name || targetPlaylistName || 'Playlist';

        // Filter out duplicates using robust artist & title matcher
        const newTracks = validTracks.filter(
          (incoming) => !existingTracks.some((ex: Track) => isSameTrack(ex, incoming))
        );
        const skippedDuplicates = validTracks.length - newTracks.length;

        if (newTracks.length > 0) {
          await addTracksBulk.mutateAsync({
            playlistId: selectedDestination,
            tracks: newTracks,
          });
        }

        if (newTracks.length > 0) {
          if (skippedDuplicates > 0) {
            toast.success(`Imported ${newTracks.length} new tracks to "${destName}" (${skippedDuplicates} duplicates excluded)!`, { id: toastId });
          } else {
            toast.success(`Imported ${newTracks.length} tracks to "${destName}"!`, { id: toastId });
          }
        } else {
          toast.info(`All ${validTracks.length} tracks already exist in "${destName}". No duplicates added.`, { id: toastId });
        }

        if (notFoundTracks.length > 0) {
          setTimeout(() => {
            toast.warning(
              `${notFoundTracks.length} tracks couldn't be matched:\n${notFoundTracks.slice(0, 4).join(', ')}${notFoundTracks.length > 4 ? '...' : ''}`,
              { duration: 8000 }
            );
          }, 500);
        }

        setUrl('');
        onClose();
        return;
      }

      // Path B: Creating a brand new playlist
      setProgressMsg(`Creating "${playlistName}"...`);
      createPlaylist.mutate(
        { name: playlistName },
        {
          onSuccess: async (newPlaylist) => {
            if (validTracks.length > 0) {
              await addTracksBulk.mutateAsync({
                playlistId: (newPlaylist as any)._id || (newPlaylist as any).id,
                tracks: validTracks,
              });
            }

            if (notFoundTracks.length > 0) {
              toast.success(`Imported ${validTracks.length} tracks to "${playlistName}".`, { id: toastId });
              setTimeout(() => {
                toast.warning(`${notFoundTracks.length} tracks were not found:\n${notFoundTracks.slice(0, 5).join(', ')}${notFoundTracks.length > 5 ? '...' : ''}`, {
                  duration: 8000,
                });
              }, 500);
            } else {
              toast.success(`Imported ${validTracks.length} tracks to "${playlistName}"!`, { id: toastId });
            }

            setUrl('');
            onClose();
          },
          onError: (err: any) => {
            toast.error(err.response?.data?.message || 'Failed to create playlist', { id: toastId });
          },
        }
      );
    } catch (err: any) {
      toast.error(err.response?.data?.message || err.message || 'Import failed', { id: toastId });
    } finally {
      setIsLoading(false);
      setProgressMsg('');
    }
  };

  return (
    <div className="fixed inset-0 z-50 flex items-center justify-center p-4 bg-black/60 backdrop-blur-sm">
      <div className="bg-zinc-900 border border-white/10 rounded-3xl w-full max-w-md overflow-hidden shadow-2xl">
        <div className="flex items-center justify-between p-4 border-b border-white/10">
          <h2 className="text-lg font-bold text-white">Import Playlist</h2>
          <button onClick={onClose} className="p-2 rounded-full hover:bg-white/10 text-zinc-400 hover:text-white transition-colors cursor-pointer">
            <X className="w-5 h-5" />
          </button>
        </div>

        <div className="p-5 space-y-4">
          <form onSubmit={handleImport} className="space-y-4">
            <div>
              <label className="block text-xs font-semibold text-zinc-400 mb-1.5 uppercase tracking-wider">
                Destination Playlist
              </label>
              <div className="grid grid-cols-2 gap-2">
                <button
                  type="button"
                  onClick={() => setSelectedDestination('new')}
                  className={`flex items-center justify-center gap-2 p-3 rounded-2xl border text-xs font-semibold transition-all cursor-pointer ${
                    selectedDestination === 'new'
                      ? 'bg-primary/10 border-primary text-primary shadow-sm'
                      : 'bg-black/40 border-white/10 text-zinc-400 hover:text-white hover:border-white/20'
                  }`}
                >
                  <FolderPlus className="w-4 h-4 shrink-0" />
                  <span>Create as New</span>
                </button>

                <div className="relative">
                  <select
                    value={selectedDestination === 'new' ? '' : selectedDestination}
                    onChange={(e) => setSelectedDestination(e.target.value || 'new')}
                    className={`w-full h-full p-3 rounded-2xl border text-xs font-semibold transition-all appearance-none cursor-pointer pr-7 outline-none ${
                      selectedDestination !== 'new'
                        ? 'bg-primary/10 border-primary text-primary shadow-sm'
                        : 'bg-black/40 border-white/10 text-zinc-400 hover:text-white hover:border-white/20'
                    }`}
                  >
                    <option value="" disabled className="bg-zinc-900 text-zinc-500">
                      Add to Existing...
                    </option>
                    {playlists?.map((pl: any) => (
                      <option key={pl._id || pl.id} value={pl._id || pl.id} className="bg-zinc-900 text-white">
                        {pl.name} ({pl.tracks?.length || 0})
                      </option>
                    ))}
                  </select>
                  <ListPlus className="w-4 h-4 absolute right-2.5 top-1/2 -translate-y-1/2 text-zinc-400 pointer-events-none" />
                </div>
              </div>
            </div>

            <div>
              <label className="block text-xs font-semibold text-zinc-400 mb-1.5 uppercase tracking-wider">
                Playlist Link
              </label>
              <input
                type="text"
                placeholder="Spotify, Apple Music, or YouTube URL..."
                value={url}
                onChange={(e) => setUrl(e.target.value)}
                disabled={isLoading}
                className="w-full bg-black/50 border border-white/10 rounded-2xl px-4 py-3 text-sm text-white focus:outline-none focus:border-primary transition-colors placeholder:text-zinc-500"
              />
            </div>

            <button
              type="submit"
              disabled={isLoading || !url.trim()}
              className="w-full py-3.5 bg-primary text-black font-bold rounded-2xl hover:bg-accent disabled:opacity-50 disabled:hover:bg-primary transition-all shadow-lg shadow-primary/20 cursor-pointer flex items-center justify-center gap-2 active:scale-95"
            >
              {isLoading ? (
                <>
                  <div className="w-4 h-4 border-2 border-black border-t-transparent rounded-full animate-spin" />
                  <span>{progressMsg || 'Importing...'}</span>
                </>
              ) : (
                <span>{selectedDestination === 'new' ? 'Import as New Playlist' : 'Import & Merge Tracks'}</span>
              )}
            </button>
          </form>

          <p className="text-xs text-zinc-500 leading-relaxed text-center">
            {selectedDestination !== 'new' 
              ? 'Duplicate tracks already in the destination playlist will be skipped automatically.'
              : 'The playlist title and metadata will be preserved.'}
          </p>
        </div>
      </div>
    </div>
  );
}
