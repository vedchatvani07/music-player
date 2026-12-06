import { useState, useEffect } from 'react';
import { X, Sparkles, Music2, CheckCircle2, AlertCircle, ListPlus, FolderPlus } from 'lucide-react';
import { toast } from 'sonner';
import { usePlaylists, useCreatePlaylist, useAddTracksToPlaylistBulk } from '../../hooks/queries';
import { isSameTrack } from '../../lib/trackDeduplication';
import { Track } from '../../store/usePlayerStore';
import api from '../../lib/api';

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

  // Helper for batch processing promises with concurrency limit
  const batchProcess = async <T, R>(
    items: T[],
    batchSize: number,
    fn: (item: T, idx: number) => Promise<R>
  ): Promise<R[]> => {
    const results: R[] = [];
    for (let i = 0; i < items.length; i += batchSize) {
      const chunk = items.slice(i, i + batchSize);
      const chunkResults = await Promise.all(chunk.map((item, idx) => fn(item, i + idx)));
      results.push(...chunkResults);
    }
    return results;
  };

  const handleImport = async (e: React.FormEvent) => {
    e.preventDefault();
    if (!url.trim()) return;

    setIsLoading(true);
    setProgressMsg('Extracting playlist tracks...');
    const toastId = toast.loading('Reading playlist metadata...');

    try {
      let data: any = null;

      // 1. Try backend import API
      try {
        const res = await api.post('/music/playlist/import', { url: url.trim() });
        data = res.data?.data;
      } catch (backendErr: any) {
        console.warn('Backend playlist import failed, attempting client-side extraction:', backendErr?.message);
      }

      // 2. Client-side fallback extraction if backend fails or is offline
      if (!data || !data.tracks || data.tracks.length === 0) {
        const cleanUrl = url.trim();
        let smartFetch: typeof fetch = fetch;
        if (typeof window !== 'undefined') {
          try {
            const { fetch: tauriFetch } = await import('@tauri-apps/plugin-http');
            if (typeof tauriFetch === 'function') smartFetch = tauriFetch as any;
          } catch {}
        }

        // Spotify Embed Client Scraper
        if (cleanUrl.includes('spotify.com') || cleanUrl.includes('spotify.link')) {
          const match = cleanUrl.match(/(?:playlist|album)[\/:]([a-zA-Z0-9]+)/);
          const isAlbum = cleanUrl.includes('/album/');
          const id = match ? match[1] : null;
          const embedUrl = id ? `https://open.spotify.com/embed/${isAlbum ? 'album' : 'playlist'}/${id}` : cleanUrl;

          const res = await smartFetch(embedUrl, {
            headers: {
              'User-Agent': 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36',
            },
          });
          if (res.ok) {
            const html = await res.text();
            const nextMatch = html.match(/<script id="__NEXT_DATA__" type="application\/json">([\s\S]*?)<\/script>/);
            if (nextMatch && nextMatch[1]) {
              const nextJson = JSON.parse(nextMatch[1]);
              const entity = nextJson?.props?.pageProps?.state?.data?.entity || nextJson?.props?.pageProps?.entity;
              if (entity) {
                const rawTracks = entity.trackList || entity.tracks?.items || entity.tracks || [];
                const parsedTracks = rawTracks.map((t: any) => ({
                  title: t.title || t.name || '',
                  artist: t.subtitle || t.artists?.[0]?.name || '',
                })).filter((t: any) => t.title);

                if (parsedTracks.length > 0) {
                  data = {
                    title: entity.name || entity.title || 'Imported Spotify Playlist',
                    tracks: parsedTracks,
                  };
                }
              }
            }
          }
        }

        // YouTube Playlist Client Scraper (Tauri yt-dlp fallback)
        if (!data && (cleanUrl.includes('youtube.com') || cleanUrl.includes('youtu.be'))) {
          const w = window as any;
          const invokeFn = w.__TAURI_INTERNALS__?.invoke || w.__TAURI__?.core?.invoke;
          if (invokeFn) {
            try {
              const ytResults = await invokeFn('import_ytdlp_playlist', { url: cleanUrl });
              const rawTrackList = Array.isArray(ytResults) ? ytResults : ytResults?.tracks || [];
              if (Array.isArray(rawTrackList) && rawTrackList.length > 0) {
                const parsedTracks = rawTrackList.map((t: any) => ({
                  title: t.title || '',
                  artist: t.uploader || '',
                  id: t.id,
                }));
                const extractedTitle = (!Array.isArray(ytResults) && ytResults?.playlist_title)
                  ? ytResults.playlist_title
                  : 'Imported YouTube Playlist';
                data = {
                  title: extractedTitle,
                  tracks: parsedTracks,
                };
              }
            } catch (err) {
              console.warn('yt-dlp playlist import failed:', err);
            }
          }
        }
      }

      if (!data || !data.tracks || data.tracks.length === 0) {
        throw new Error('Could not extract playlist. Please ensure the link is a valid public Spotify, YouTube, or Apple Music playlist.');
      }

      const playlistName = data.title || data.name || 'Imported Playlist';
      const notFoundTracks: string[] = [];
      const validTracks: any[] = [];
      const total = data.tracks.length;

      setProgressMsg(`Finding ${total} songs in MELØ...`);

      // Concurrently resolve tracks in batches of 5 using DirectMusicProvider
      const { DirectMusicProvider } = await import('../../lib/providers/DirectMusicProvider');

      await batchProcess(data.tracks, 5, async (t: any) => {
        try {
          let trackToAdd = t;
          if (!t.providerTrackId && !t.id) {
            const query = `${t.title} ${t.artist || ''}`.trim();
            const directSongs = await DirectMusicProvider.searchSongs(query, 1);
            if (directSongs && directSongs[0]) {
              trackToAdd = directSongs[0];
            } else {
              const searchRes = await api.get(`/music/search?q=${encodeURIComponent(query)}&type=song`);
              const song = searchRes.data?.data?.[0];
              if (song) {
                trackToAdd = song;
              } else {
                notFoundTracks.push(`${t.title} by ${t.artist || 'Unknown'}`);
                return;
              }
            }
          }
          validTracks.push(trackToAdd);
        } catch {
          notFoundTracks.push(`${t.title} by ${t.artist || 'Unknown'}`);
        }
      });

      // Path A: Importing into an existing playlist (Merge & Deduplicate)
      if (selectedDestination !== 'new') {
        const targetPl = playlists?.find((p: any) => (p._id || p.id) === selectedDestination);
        const existingTracks: Track[] = targetPl?.tracks || [];
        const destName = targetPl?.name || targetPlaylistName || 'Playlist';

        // Filter out tracks already in destination playlist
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
                toast.warning(
                  `${notFoundTracks.length} tracks couldn't be matched:\n${notFoundTracks.slice(0, 4).join(', ')}${notFoundTracks.length > 4 ? '...' : ''}`,
                  { duration: 8000 }
                );
              }, 500);
            } else {
              toast.success(`Successfully imported ${validTracks.length} tracks to "${playlistName}"!`, { id: toastId });
            }

            setUrl('');
            onClose();
          },
          onError: (err: any) => {
            toast.error(err.response?.data?.message || 'Failed to create playlist in library', { id: toastId });
          },
        }
      );
    } catch (err: any) {
      toast.error(err.response?.data?.message || err.message || 'Import failed. Check link permissions.', { id: toastId });
    } finally {
      setIsLoading(false);
      setProgressMsg('');
    }
  };

  return (
    <div className="fixed inset-0 z-50 flex items-center justify-center p-4 bg-black/70 backdrop-blur-md animate-in fade-in duration-200">
      <div className="bg-zinc-950/90 border border-white/10 rounded-2xl w-full max-w-md max-w-[92vw] max-h-[85vh] flex flex-col overflow-hidden shadow-2xl backdrop-blur-2xl">
        <div className="shrink-0 flex items-center justify-between p-5 border-b border-white/10">
          <div className="flex items-center gap-2.5">
            <div className="p-2 rounded-xl bg-amber-500/10 text-amber-400 border border-amber-500/20">
              <Sparkles className="w-4 h-4" />
            </div>
            <div>
              <h2 className="text-base font-bold text-white tracking-tight">Import Playlist</h2>
              <p className="text-[11px] text-zinc-400">Spotify, Apple Music, or YouTube</p>
            </div>
          </div>
          <button
            onClick={onClose}
            disabled={isLoading}
            className="p-1.5 rounded-full hover:bg-white/10 text-zinc-400 hover:text-white transition-colors cursor-pointer"
          >
            <X className="w-5 h-5" />
          </button>
        </div>

        <div className="flex-1 min-h-0 overflow-y-auto p-5 space-y-4">
          <form onSubmit={handleImport} className="space-y-3">
            {/* Destination Selection */}
            <div className="space-y-1.5">
              <label className="text-[11px] font-semibold text-zinc-400 uppercase tracking-wider flex items-center gap-1.5">
                <FolderPlus className="w-3.5 h-3.5 text-primary" />
                Destination Playlist
              </label>
              <select
                value={selectedDestination}
                onChange={(e) => setSelectedDestination(e.target.value)}
                disabled={isLoading}
                className="w-full bg-white/5 border border-white/10 rounded-xl px-3.5 py-2 text-xs text-white focus:outline-none focus:border-amber-400/60 focus:bg-white/10 transition-all font-medium cursor-pointer"
              >
                <option value="new" className="bg-zinc-900 text-white font-medium">Create as New Playlist</option>
                {playlists && playlists.length > 0 && (
                  <optgroup label="Merge into Existing Playlist" className="bg-zinc-900 text-zinc-400">
                    {playlists.map((pl: any) => (
                      <option key={pl._id || pl.id} value={pl._id || pl.id} className="bg-zinc-900 text-white font-medium">
                        Add to "{pl.name}" ({pl.tracks?.length || 0} songs)
                      </option>
                    ))}
                  </optgroup>
                )}
              </select>
            </div>

            {/* URL Input */}
            <div className="space-y-1.5">
              <label className="text-[11px] font-semibold text-zinc-400 uppercase tracking-wider flex items-center gap-1.5">
                <Music2 className="w-3.5 h-3.5 text-amber-400" />
                Playlist URL
              </label>
              <div className="relative">
                <input
                  type="text"
                  placeholder="Paste Spotify, Apple Music, or YouTube link..."
                  value={url}
                  onChange={(e) => setUrl(e.target.value)}
                  disabled={isLoading}
                  className="w-full bg-white/5 border border-white/10 rounded-xl px-4 py-2.5 text-xs text-white placeholder-zinc-500 focus:outline-none focus:border-amber-400/60 focus:bg-white/10 transition-all font-mono"
                />
              </div>
            </div>

            {progressMsg && (
              <p className="text-[11px] text-amber-400 animate-pulse flex items-center gap-1.5 font-medium">
                <Music2 className="w-3.5 h-3.5 animate-spin" />
                {progressMsg}
              </p>
            )}

            <div className="flex items-center justify-end gap-2 pt-2">
              <button
                type="button"
                onClick={onClose}
                disabled={isLoading}
                className="px-4 py-2 text-xs font-semibold text-zinc-400 hover:text-white transition-colors cursor-pointer"
              >
                Cancel
              </button>
              <button
                type="submit"
                disabled={isLoading || !url.trim()}
                className="px-5 py-2 bg-white text-zinc-950 font-bold rounded-xl text-xs hover:bg-zinc-200 active:scale-95 disabled:opacity-50 transition-all shadow-md cursor-pointer"
              >
                {isLoading ? 'Importing...' : selectedDestination === 'new' ? 'Import Playlist' : 'Merge into Playlist'}
              </button>
            </div>
          </form>

          <div className="p-3 rounded-xl bg-white/[0.03] border border-white/5 text-[11px] text-zinc-400 space-y-1">
            <p className="text-zinc-300 font-semibold flex items-center gap-1.5">
              <CheckCircle2 className="w-3.5 h-3.5 text-emerald-400" />
              100% Free & Keyless
            </p>
            <p>Paste public Spotify, Apple Music, or YouTube links directly. No logins, accounts, or developer keys needed.</p>
          </div>
        </div>
      </div>
    </div>
  );
}
