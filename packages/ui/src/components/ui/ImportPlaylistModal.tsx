import { useState, useEffect } from 'react';
import { X, Music2, CheckCircle2 } from 'lucide-react';
import { toast } from 'sonner';
import { usePlaylists, useCreatePlaylist, useAddTracksToPlaylistBulk } from '../../hooks/queries';
import { isSameTrack } from '../../lib/trackDeduplication';
import { Track } from '../../store/usePlayerStore';
import api from '../../lib/api';
import {
  fetchApplePlaylist,
  fetchSpotifyPlaylist,
  resolveImportedPlaylistTracks,
  normalizeAppleMusicUrl,
  normalizeSpotifyUrl,
  type FetchLike,
  type ImportedPlaylistData,
  type ResolvedImportCandidate,
} from '../../lib/playlistImporter';

interface ImportPlaylistModalProps {
  isOpen: boolean;
  onClose: () => void;
  targetPlaylistId?: string;
  targetPlaylistName?: string;
}

async function getDesktopFetch(): Promise<FetchLike> {
  if (typeof window !== 'undefined') {
    try {
      const { fetch: tauriFetch } = await import('@tauri-apps/plugin-http');
      if (typeof tauriFetch === 'function') return tauriFetch as any;
    } catch {}
  }
  return ((input: any, init?: any) => fetch(input, init)) as FetchLike;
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
    if (targetPlaylistId) setSelectedDestination(targetPlaylistId);
  }, [targetPlaylistId]);

  if (!isOpen) return null;

  const extractLegacyYouTube = async (cleanUrl: string): Promise<ImportedPlaylistData | null> => {
    const w = window as any;
    const invokeFn = w.__TAURI_INTERNALS__?.invoke || w.__TAURI__?.core?.invoke;
    if (invokeFn) {
      try {
        const ytResults = await invokeFn('import_ytdlp_playlist', { url: cleanUrl });
        const rawTrackList = Array.isArray(ytResults) ? ytResults : ytResults?.tracks || [];
        if (Array.isArray(rawTrackList) && rawTrackList.length > 0) {
          return {
            provider: 'apple' as any,
            title: (!Array.isArray(ytResults) && ytResults?.playlist_title) ? ytResults.playlist_title : 'Imported YouTube Playlist',
            tracks: rawTrackList.map((t: any) => ({ title: t.title || '', artist: t.uploader || '' })),
          };
        }
      } catch {}
    }
    try {
      const res = await api.post('/music/playlist/import', { url: cleanUrl });
      const d = res.data?.data;
      if (d?.tracks?.length) return { provider: 'spotify' as any, title: d.title || d.name || 'Imported Playlist', tracks: d.tracks };
    } catch {}
    return null;
  };

  const handleImport = async (e: React.FormEvent) => {
    e.preventDefault();
    const cleanUrl = url.trim();
    if (!cleanUrl) return;

    setIsLoading(true);
    setProgressMsg('Reading playlist metadata...');
    const toastId = toast.loading('Reading playlist metadata...');

    try {
      const fetchImpl = await getDesktopFetch();
      let data: ImportedPlaylistData | null = null;
      const isApple = /music\.apple\.com|apple\.co/i.test(cleanUrl);
      const isSpotify = /spotify\.com|spotify\.link|spoti\.fi|^spotify:/i.test(cleanUrl);

      if (isApple) {
        data = await fetchApplePlaylist({ url: cleanUrl, fetchImpl, onProgress: (m) => { setProgressMsg(m); toast.loading(m, { id: toastId }); } });
      } else if (isSpotify) {
        data = await fetchSpotifyPlaylist({ url: cleanUrl, fetchImpl, onProgress: (m) => { setProgressMsg(m); toast.loading(m, { id: toastId }); } });
      } else {
        data = await extractLegacyYouTube(cleanUrl);
      }

      if (!data || data.tracks.length === 0) {
        throw new Error('Could not extract playlist. Please ensure the link is a valid public Apple Music or Spotify playlist.');
      }

      const playlistName = data.title || 'Imported Playlist';
      const targetPl = selectedDestination !== 'new'
        ? playlists?.find((p: any) => (p._id || p.id) === selectedDestination)
        : null;
      const existingTracks: Track[] = targetPl?.tracks || [];

      // Create the destination playlist BEFORE resolution so matched chunks persist every 10 tracks.
      let destinationId: string | null = null;
      let destName = targetPl?.name || targetPlaylistName || playlistName;
      if (selectedDestination !== 'new') {
        destinationId = selectedDestination;
      } else {
        setProgressMsg(`Creating "${playlistName}"...`);
        const created = await createPlaylist.mutateAsync({ name: playlistName });
        destinationId = (created as any)?._id || (created as any)?.id || null;
      }

      let persistedCount = 0;
      const persistChunk = async (matchedSoFar: ResolvedImportCandidate[]) => {
        if (!destinationId) return;
        const fresh = matchedSoFar.slice(persistedCount);
        const toAdd: Track[] = fresh
          .map((m, i) => ({
            id: String(m.sourceId || m.id || `import-${persistedCount + i}`),
            providerTrackId: String(m.sourceId || m.id || ''),
            provider: 'youtube' as any,
            title: m.title,
            artist: m.artist,
            duration: Number(m.duration) || 0,
          }))
          .filter((incoming) => !existingTracks.some((ex: Track) => isSameTrack(ex, incoming)));
        if (toAdd.length > 0) {
          await addTracksBulk.mutateAsync({ playlistId: destinationId, tracks: toAdd });
          existingTracks.push(...toAdd);
        }
        persistedCount = matchedSoFar.length;
      };

      const { DirectMusicProvider } = await import('../../lib/providers/DirectMusicProvider');
      const toCandidates = (songs: any[]): ResolvedImportCandidate[] =>
        (songs || []).map((s: any) => ({
          id: s.id,
          sourceId: s.providerTrackId || s.id,
          title: s.title || s.name || '',
          artist: s.artist || '',
          duration: Number(s.duration) || 0,
        }));

      const result = await resolveImportedPlaylistTracks(data.tracks, {
        fetchImpl,
        searchInnerTube: async (query) => {
          const songs = await DirectMusicProvider.searchSongs(query, 6);
          return toCandidates(songs);
        },
        searchJioSaavn: async (query) => {
          try {
            const songs = await DirectMusicProvider.searchSongs(query, 6);
            return toCandidates(songs);
          } catch {
            return [];
          }
        },
        onProgress: (msg) => {
          setProgressMsg(msg);
          toast.loading(msg, { id: toastId });
        },
        onChunk: persistChunk,
      });

      // Final flush for any tracks after the last chunk boundary.
      const remaining = result.matched.slice(persistedCount);
      if (remaining.length > 0) {
        await persistChunk(result.matched);
      }

      toast.success(result.summary, { id: toastId, duration: 6000 });
      if (result.skippedTracks.length > 0) {
        setTimeout(() => {
          toast.warning(
            `${result.skippedTracks.length} tracks couldn't be matched: ${result.skippedTracks.slice(0, 4).map((t) => t.title).join(', ')}${result.skippedTracks.length > 4 ? '...' : ''}`,
            { duration: 8000 }
          );
        }, 400);
      }
      setProgressMsg(result.summary);
      setUrl('');
      onClose();
    } catch (err: any) {
      toast.error(err?.message || 'Import failed. Check link permissions.', { id: toastId });
    } finally {
      setIsLoading(false);
    }
  };

  return (
    <div className="fixed inset-0 z-50 flex items-center justify-center bg-black/70 backdrop-blur-sm p-4">
      <div className="w-full max-w-md rounded-2xl bg-[#0B0C10] border border-white/10 shadow-2xl overflow-hidden">
        <div className="flex items-center justify-between px-5 py-3.5 border-b border-white/10">
          <div className="flex items-center gap-2">
            <Music2 className="w-4 h-4 text-white/70" />
            <h2 className="text-base font-bold text-white tracking-tight">Import Playlist</h2>
          </div>
          <button onClick={onClose} disabled={isLoading} className="p-1.5 rounded-lg hover:bg-white/10 text-white/50 hover:text-white cursor-pointer">
            <X className="w-4 h-4" />
          </button>
        </div>

        <div className="p-5 space-y-4">
          <form onSubmit={handleImport} className="space-y-3">
            <div className="space-y-1.5">
              <label className="text-[11px] font-semibold text-white/50 uppercase tracking-wider">Destination</label>
              <select
                value={selectedDestination}
                onChange={(e) => setSelectedDestination(e.target.value)}
                disabled={isLoading}
                className="w-full bg-white/5 border border-white/10 rounded-xl px-3 py-2 text-xs text-white focus:outline-none focus:border-white/25"
              >
                <option value="new" className="bg-zinc-900">Create as New Playlist</option>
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

            <div className="space-y-1.5">
              <label className="text-[11px] font-semibold text-white/50 uppercase tracking-wider flex items-center gap-1.5">
                <Music2 className="w-3.5 h-3.5 text-white/60" />
                Playlist URL
              </label>
              <input
                type="text"
                placeholder="Paste Spotify, Apple Music, or YouTube link..."
                value={url}
                onChange={(e) => setUrl(e.target.value)}
                disabled={isLoading}
                className="w-full bg-white/5 border border-white/10 rounded-xl px-4 py-2.5 text-xs text-white placeholder-zinc-500 focus:outline-none focus:border-white/25 focus:bg-white/10 transition-all font-mono"
              />
              {url.trim() && (
                <p className="text-[10px] text-white/40">
                  {normalizeAppleMusicUrl(url) ? 'Apple Music playlist detected' : normalizeSpotifyUrl(url) ? 'Spotify playlist detected' : 'Link will be resolved'}
                </p>
              )}
            </div>

            {progressMsg && (
              <p className="text-[11px] text-white/55 flex items-center gap-1.5 font-medium">
                <Music2 className="w-3.5 h-3.5 animate-spin" />
                {progressMsg}
              </p>
            )}

            <div className="flex items-center justify-end gap-2 pt-2">
              <button type="button" onClick={onClose} disabled={isLoading} className="px-4 py-2 text-xs font-semibold text-white/50 hover:text-white transition-colors cursor-pointer">
                Cancel
              </button>
              <button
                type="submit"
                disabled={isLoading || !url.trim()}
                className="px-5 py-2 bg-[#F5F5F4] text-[#090A0E] font-bold rounded-xl text-xs hover:bg-white active:scale-95 disabled:opacity-50 transition-all shadow-md cursor-pointer"
              >
                {isLoading ? 'Importing...' : selectedDestination === 'new' ? 'Import Playlist' : 'Merge into Playlist'}
              </button>
            </div>
          </form>

          <div className="p-3 rounded-xl bg-white/[0.03] border border-white/5 text-[11px] text-white/45 space-y-1">
            <p className="text-white/70 font-semibold flex items-center gap-1.5">
              <CheckCircle2 className="w-3.5 h-3.5 text-white/50" />
              Full tracklist import
            </p>
            <p>Paste public Apple Music or Spotify links. Large playlists are matched two at a time with safe pacing.</p>
          </div>
        </div>
      </div>
    </div>
  );
}
