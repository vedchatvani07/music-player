import { useQuery, useMutation, useQueryClient } from "@tanstack/react-query";
import api from "../lib/api";
import { Track, getTrackId } from "../store/usePlayerStore";
import { useUIStore } from "../store/useUIStore";
import {
  getSeedArtistsForColdStart,
  loadTasteProfile,
  normalizeArtistKey,
  rankRecommendations,
  recordFeedback,
} from "../lib/recEngine";
import { DirectMusicProvider, artistMetadataCache } from "../lib/providers/DirectMusicProvider";
import { YtMusicProvider } from "../lib/providers/YtMusicProvider";
import {
  isTauriEnvironment,
  sqliteGetSearchSuggestions,
  sqliteRenamePlaylist,
} from "../lib/sqliteBridge";
import { deduplicateTracks } from "../lib/trackDeduplication";
import {
  buildLibraryFirstSeeds,
  filterRecommendedTracks,
} from "../lib/recommendationFilter";
import {
  parseFollowerCount as parseSearchFollowerCount,
  sortArtistsByRank,
  selectTopResult,
} from "../lib/searchRanking";
import {
  useOfflineModeStore,
  isTrackLocallyPlayable,
} from "../store/useOfflineModeStore";
import { getDownloadedTracksSnapshot } from "./useOfflineSync";
import { useDownloadProgressStore } from "../store/useDownloadProgressStore";
import { useLocalMusicStore } from "../store/useLocalMusicStore";
import { useOpenSubsonicStore } from "../store/useOpenSubsonicStore";
import {
  searchOpenSubsonic,
  fetchOpenSubsonicAlbumTracks,
} from "../lib/opensubsonic";

function collectLocalPlayableTracksPool(
  extraTracks: Track[] = []
): Track[] {
  const downloadedMap = getDownloadedTracksSnapshot();
  const downloadedFlacs = useDownloadProgressStore.getState().downloadedFlacs;
  const localTracks = useLocalMusicStore.getState().tracks;
  const localIds = new Set(localTracks.map((t) => getTrackId(t)).filter(Boolean));

  const flacTracks: Track[] = downloadedFlacs.map((entry) => ({
    id: entry.track_id || `local_flac_${entry.file_name}`,
    providerTrackId: entry.track_id || `local_flac_${entry.file_name}`,
    title: entry.title,
    artist: entry.artist,
    album: entry.album || undefined,
    albumArt: entry.thumbnail || undefined,
    provider: 'local_flac',
    audioUrl: entry.local_path,
    streamUrl: entry.local_path,
    isStreamable: true,
  }));

  const downloadedMetaTracks: Track[] = Object.values(downloadedMap).map((m) => ({
    id: m.id,
    providerTrackId: m.id,
    title: m.title,
    artist: m.artist,
    albumArt: m.albumArt,
    duration: m.duration,
    provider: 'offline',
    isStreamable: true,
  }));

  const opts = {
    downloadedIds: downloadedMap,
    downloadedFlacs,
    localTrackIds: localIds,
  };

  const merged = [
    ...flacTracks,
    ...downloadedMetaTracks,
    ...localTracks,
    ...extraTracks.filter((t) => isTrackLocallyPlayable(t, opts)),
  ];
  return deduplicateTracks(merged, 200);
}

// Search
export const useSearchMusic = (query: string) => {
  return useQuery({
    queryKey: ["search", query],
    queryFn: async () => {
      if (!query || !query.trim()) return [];
      const q = query.trim();
      if (useOfflineModeStore.getState().effectiveOfflineMode) {
        const ql = q.toLowerCase();
        const [hist, favs] = await Promise.all([
          isTauriEnvironment() ? sqliteGetHistory(100).catch(() => []) : Promise.resolve([]),
          isTauriEnvironment() ? sqliteGetFavorites().catch(() => []) : Promise.resolve([]),
        ]);
        return collectLocalPlayableTracksPool([...favs, ...hist]).filter(
          (t) =>
            (t.title || '').toLowerCase().includes(ql) ||
            (t.artist || '').toLowerCase().includes(ql) ||
            (t.album || '').toLowerCase().includes(ql)
        );
      }
      if (isTauriEnvironment()) {
        try {
          const [directRes, ytRes] = await Promise.all([
            DirectMusicProvider.searchSongs(q).catch(() => []),
            YtMusicProvider.searchSongs(q).catch(() => []),
          ]);
          const combined = deduplicateTracks([...directRes, ...ytRes], 40);
          if (combined.length > 0) return combined;
        } catch (err) {
          console.warn('[Search] Parallel search error, falling back:', err);
        }
        return await DirectMusicProvider.searchSongs(q);
      }
      try {
        const { data } = await api.get(
          `/music/search?q=${encodeURIComponent(q)}`,
          { timeout: 2000 }
        );
        if (data?.data && Array.isArray(data.data) && data.data.length > 0) {
          return data.data as Track[];
        }
      } catch (err) {
        console.warn('[Search] Backend unavailable or failed, utilizing YTM/DirectMusicProvider:', err);
      }
      
      try {
        const [directRes, ytRes] = await Promise.all([
          DirectMusicProvider.searchSongs(q).catch(() => []),
          YtMusicProvider.searchSongs(q).catch(() => []),
        ]);
        const combined = deduplicateTracks([...directRes, ...ytRes], 40);
        if (combined.length > 0) return combined;
      } catch {}
      
      return await DirectMusicProvider.searchSongs(q);
    },
    enabled: !!query && query.trim().length > 0,
    staleTime: 24 * 60 * 60 * 1000, // cache results for 24 hours
    gcTime: 24 * 60 * 60 * 1000,
  });
};

import {
  fetchGoogleYtAutocomplete,
  fetchRemoteSearchSuggestions,
} from "../lib/searchSuggestions";

export type MusicSuggestion =
  | { type: "query"; text: string }
  | { type: "song"; id: string; title: string; artist: string };

export async function fetchYouTubeAutocompleteTerms(query: string): Promise<string[]> {
  const q = query.trim();
  if (q.length < 2) return [];

  if (isTauriEnvironment()) {
    const nativeTerms = await sqliteGetSearchSuggestions(q);
    if (nativeTerms.length > 0) return nativeTerms.slice(0, 7);
  }

  return fetchGoogleYtAutocomplete(q, 2500);
}

// 3-Tier Live Autocomplete Suggestions (Native YTM -> InnerTube YTM -> Google Suggest / Direct)
export const useSuggestMusic = (query: string) => {
  return useQuery({
    queryKey: ["suggest", query.trim().toLowerCase()],
    queryFn: async () => {
      if (!query || query.trim().length < 2) return [] as MusicSuggestion[];
      if (useOfflineModeStore.getState().effectiveOfflineMode) {
        return [] as MusicSuggestion[];
      }
      const q = query.trim();
      const items = await fetchRemoteSearchSuggestions(q);
      if (items.length > 0) return items;
      try {
        const { data } = await api.get(
          `/music/suggest?q=${encodeURIComponent(q)}`,
          { timeout: 2500 }
        );
        if (data?.data && Array.isArray(data.data) && data.data.length > 0) {
          return (data.data as MusicSuggestion[]).slice(0, 7);
        }
      } catch {}
      return [] as MusicSuggestion[];
    },
    enabled: !!query && query.trim().length >= 2,
    staleTime: 5 * 60 * 1000,
    placeholderData: [] as MusicSuggestion[],
  });
};

import {
  sqliteGetPlaylists,
  sqliteGetPlaylist,
  sqliteSavePlaylist,
  sqliteDeletePlaylist,
  sqliteAddTrackToPlaylist,
  sqliteRemoveTrackFromPlaylist,
  sqliteSetPlaylistTracks,
  sqliteGetFavorites,
  sqliteToggleFavorite,
  sqliteGetHistory,
  sqliteGetMostPlayedMonth,
  sqliteGetForgottenFavorites,
  sqliteFetchCleanRecCandidates,
} from "../lib/sqliteBridge";
import { LrclibLyricsProvider } from "../lib/providers/LrclibLyricsProvider";

// History
export const useHistory = () => {
  return useQuery({
    queryKey: ["history"],
    queryFn: async () => {
      if (isTauriEnvironment()) {
        try {
          const localHistory = await sqliteGetHistory(50);
          if (localHistory && localHistory.length > 0) return localHistory;
        } catch {
          // fall through to API
        }
      }
      try {
        const { data } = await api.get("/history");
        return data.data as Track[];
      } catch {
        if (isTauriEnvironment()) return (await sqliteGetHistory(50)) || [];
        return [];
      }
    },
  });
};

// Smart Dynamic Playlist: Top 25 most played tracks from the past 30 days
export const useMostPlayedMonth = (limit: number = 25) => {
  return useQuery({
    queryKey: ["most-played-month", limit],
    queryFn: async () => {
      return await sqliteGetMostPlayedMonth(limit);
    },
    staleTime: 60 * 1000,
  });
};

// Smart Dynamic Playlist: Liked songs not heard in > 3 weeks (21 days)
export const useForgottenFavorites = (limit: number = 50) => {
  return useQuery({
    queryKey: ["forgotten-favorites", limit],
    queryFn: async () => {
      return await sqliteGetForgottenFavorites(limit);
    },
    staleTime: 60 * 1000,
  });
};

export interface ListeningStats {
  totalTracks: number;
  totalPlays: number;
  totalMinutes: number;
  totalHours: string;
  topTracks: (Track & { playCount?: number; minutesStreamed?: number })[];
  topArtists: Array<{
    name: string;
    plays: number;
    minutesStreamed?: number;
    thumbnail?: string;
  }>;
  persona: {
    title: string;
    description: string;
  };
}

export const useListeningStats = () => {
  return useQuery({
    queryKey: ["listeningStats"],
    queryFn: async () => {
      try {
        const { data } = await api.get("/history/stats");
        if (data?.data) return data.data as ListeningStats;
      } catch {
        // Fallback for local desktop / offline
      }
      if (isTauriEnvironment()) {
        try {
          const history = await sqliteGetHistory(150);
          if (history && history.length > 0) {
            let totalDuration = 0;
            const artistMap: Record<string, { plays: number; thumbnail?: string; minutes: number }> = {};
            const trackMap: Record<string, { track: Track; plays: number; totalSec: number }> = {};

            history.forEach((t) => {
              const dur = t.duration && t.duration > 10 ? t.duration : 180;
              totalDuration += dur;
              const a = (t.artist || 'Unknown Artist').split(/[,/&]/)[0].trim();
              if (!artistMap[a]) {
                artistMap[a] = { plays: 0, thumbnail: t.albumArt || (t as any).thumbnail, minutes: 0 };
              }
              artistMap[a].plays += 1;
              artistMap[a].minutes += Math.round(dur / 60);

              const trackKey = (t.providerTrackId || t.id || `${t.title}::${t.artist}`).trim().toLowerCase();
              if (!trackMap[trackKey]) {
                trackMap[trackKey] = { track: t, plays: 0, totalSec: 0 };
              }
              trackMap[trackKey].plays += 1;
              trackMap[trackKey].totalSec += dur;
              if (!trackMap[trackKey].track.albumArt && t.albumArt) {
                trackMap[trackKey].track.albumArt = t.albumArt;
              }
            });

            const topArtists = Object.entries(artistMap)
              .sort((a, b) => b[1].minutes - a[1].minutes || b[1].plays - a[1].plays)
              .slice(0, 5)
              .map(([name, data]) => ({
                name,
                plays: data.plays,
                minutesStreamed: data.minutes,
                thumbnail: data.thumbnail,
              }));

            const topTracks = Object.values(trackMap)
              .sort((a, b) => b.totalSec - a.totalSec || b.plays - a.plays)
              .slice(0, 10)
              .map(({ track, plays, totalSec }) => ({
                ...track,
                playCount: plays,
                minutesStreamed: Math.max(1, Math.round(totalSec / 60)),
                totalSecondsStreamed: totalSec,
              }));

            const totalMins = Math.round(totalDuration / 60);
            return {
              totalTracks: history.length,
              totalPlays: history.length,
              totalMinutes: totalMins,
              totalHours: (totalMins / 60).toFixed(1),
              topTracks,
              topArtists,
              persona: {
                title: 'The Sonic Sommelier',
                description: 'Your taste is vast and varied. You sample everything and refuse to be boxed in.',
              },
            } as ListeningStats;
          }
        } catch {
          // ignore
        }
      }
      return null;
    },
    staleTime: 60 * 1000,
  });
};

// Favorites
export const useFavorites = () => {
  return useQuery({
    queryKey: ["favorites"],
    queryFn: async () => {
      if (isTauriEnvironment()) {
        try {
          const localFavs = await sqliteGetFavorites();
          if (localFavs && localFavs.length > 0) return localFavs;
        } catch {
          // fall through to API
        }
      }
      try {
        const { data } = await api.get("/favorites");
        return data.data as Track[];
      } catch {
        if (isTauriEnvironment()) return (await sqliteGetFavorites()) || [];
        return [];
      }
    },
  });
};

export const useAddFavorite = () => {
  const queryClient = useQueryClient();
  return useMutation({
    mutationFn: async (track: Track) => {
      let added = false;
      if (isTauriEnvironment()) {
        try {
          added = Boolean(await sqliteToggleFavorite(track));
        } catch {}
      }
      try {
        await api.post("/favorites", track);
        if (!isTauriEnvironment()) {
          added = true;
        }
      } catch {}

      if (added) {
        const trackId = getTrackId(track);
        if (trackId) {
          recordFeedback({
            trackId,
            artistKey: normalizeArtistKey(track.artist),
            title: track.title || '',
            tags: track.album ? [track.album] : [],
            type: 'favorite',
          });
        }
      }
    },
    onSuccess: () => queryClient.invalidateQueries({ queryKey: ["favorites"] }),
  });
};

export const useRemoveFavorite = () => {
  const queryClient = useQueryClient();
  return useMutation({
    mutationFn: async (providerTrackId: string) => {
      if (isTauriEnvironment()) {
        try {
          await sqliteToggleFavorite({
            providerTrackId,
            title: "",
            artist: "",
            provider: "youtube",
          });
        } catch {}
      }
      try {
        await api.delete(`/favorites/${providerTrackId}`);
      } catch {}
    },
    onSuccess: () => queryClient.invalidateQueries({ queryKey: ["favorites"] }),
  });
};

// Playlists
export const usePlaylists = () => {
  return useQuery({
    queryKey: ["playlists"],
    queryFn: async () => {
      if (isTauriEnvironment()) {
        try {
          const localPls = await sqliteGetPlaylists();
          if (localPls && localPls.length > 0) return localPls;
        } catch {}
      }
      try {
        const { data } = await api.get("/playlists");
        return data.data;
      } catch {
        if (isTauriEnvironment()) return (await sqliteGetPlaylists()) || [];
        return [];
      }
    },
  });
};

export const usePlaylist = (id: string) => {
  return useQuery({
    queryKey: ["playlist", id],
    queryFn: async () => {
      if (!id) return null;
      if (isTauriEnvironment()) {
        try {
          const localPl = await sqliteGetPlaylist(id);
          if (localPl) return localPl;
        } catch {}
      }
      const { data } = await api.get(`/playlists/${id}`);
      return data.data;
    },
    enabled: !!id,
  });
};

export const useCreatePlaylist = () => {
  const queryClient = useQueryClient();
  return useMutation({
    mutationFn: async ({
      name,
      description,
    }: {
      name: string;
      description?: string;
    }) => {
      let localRes: any = null;
      if (isTauriEnvironment()) {
        try {
          localRes = await sqliteSavePlaylist({ name, description });
        } catch {}
      }
      try {
        const { data } = await api.post("/playlists", { name, description });
        return data.data;
      } catch {
        if (localRes) return localRes;
        throw new Error("Failed to create playlist");
      }
    },
    onSuccess: () => queryClient.invalidateQueries({ queryKey: ["playlists"] }),
  });
};

export const useDeletePlaylist = () => {
  const queryClient = useQueryClient();
  return useMutation({
    mutationFn: async (id: string) => {
      if (isTauriEnvironment()) {
        try {
          await sqliteDeletePlaylist(id);
        } catch {}
      }
      try {
        await api.delete(`/playlists/${id}`);
      } catch {}
    },
    onSuccess: () => queryClient.invalidateQueries({ queryKey: ["playlists"] }),
  });
};

export const useAddTrackToPlaylist = () => {
  const queryClient = useQueryClient();
  return useMutation({
    mutationFn: async ({
      playlistId,
      track,
    }: {
      playlistId: string;
      track: Track;
    }) => {
      if (isTauriEnvironment()) {
        try {
          await sqliteAddTrackToPlaylist(playlistId, track);
        } catch {}
      }
      try {
        await api.post(`/playlists/${playlistId}/tracks`, track);
      } catch {}
      try {
        const [{ loadSecureAuthSession }, { syncCollabPlaylist }] = await Promise.all([
          import('../lib/cloudSync'),
          import('../lib/collabBlendClient'),
        ]);
        const session = await loadSecureAuthSession();
        if (session?.accessToken) {
          const now = Date.now();
          await syncCollabPlaylist(playlistId, {
            changes: [{
              track: track as unknown as Partial<Track> & Record<string, unknown>,
              addedAt: now,
              updatedAt: now,
            }],
          }).catch(() => {});
        }
      } catch {}
    },
    onSuccess: (_, { playlistId }) => {
      queryClient.invalidateQueries({ queryKey: ["playlists"] });
      queryClient.invalidateQueries({ queryKey: ["playlist", playlistId] });
    },
  });
};

export const useAddTracksToPlaylistBulk = () => {
  const queryClient = useQueryClient();
  return useMutation({
    mutationFn: async ({
      playlistId,
      tracks,
    }: {
      playlistId: string;
      tracks: Track[];
    }) => {
      if (isTauriEnvironment()) {
        for (const t of tracks) {
          try {
            await sqliteAddTrackToPlaylist(playlistId, t);
          } catch {}
        }
      }
      try {
        await api.post(`/playlists/${playlistId}/tracks/bulk`, { tracks });
      } catch {}
    },
    onSuccess: (_, { playlistId }) => {
      queryClient.invalidateQueries({ queryKey: ["playlists"] });
      queryClient.invalidateQueries({ queryKey: ["playlist", playlistId] });
    },
  });
};

export const useRemoveTrackFromPlaylist = () => {
  const queryClient = useQueryClient();
  return useMutation({
    onMutate: async ({ playlistId, trackId }) => {
      await queryClient.cancelQueries({ queryKey: ["playlist", playlistId] });
      const previousPlaylist = queryClient.getQueryData([
        "playlist",
        playlistId,
      ]);

      if (previousPlaylist) {
        queryClient.setQueryData(["playlist", playlistId], (old: any) => {
          if (!old || !old.tracks) return old;
          return {
            ...old,
            tracks: old.tracks.filter(
              (t: any) => (t.providerTrackId || t.id) !== trackId,
            ),
          };
        });
      }
      return { previousPlaylist };
    },
    onError: (err, newTodo, context) => {
      if (context?.previousPlaylist) {
        queryClient.setQueryData(
          ["playlist", newTodo.playlistId],
          context.previousPlaylist,
        );
      }
    },
    mutationFn: async ({
      playlistId,
      trackId,
    }: {
      playlistId: string;
      trackId: string;
    }) => {
      if (isTauriEnvironment()) {
        try {
          await sqliteRemoveTrackFromPlaylist(playlistId, trackId);
        } catch (err) {
          console.warn("[SQLITE] Failed to remove track from playlist", err);
        }
      }
      try {
        await api.delete(`/playlists/${playlistId}/tracks/${trackId}`);
      } catch (err) {}
    },
    onSuccess: (_, { playlistId }) => {
      queryClient.invalidateQueries({ queryKey: ["playlists"] });
      queryClient.invalidateQueries({ queryKey: ["playlist", playlistId] });
    },
  });
};

export const useUpdatePlaylist = () => {
  const queryClient = useQueryClient();
  return useMutation({
    mutationFn: async ({
      id,
      name,
      description,
      tracks,
    }: {
      id: string;
      name: string;
      description?: string;
      tracks?: Track[];
    }) => {
      if (isTauriEnvironment()) {
        try {
          await sqliteSavePlaylist({ id, name, description });
          if (tracks) {
            await sqliteSetPlaylistTracks(id, tracks);
          }
        } catch (err) {
          console.warn("[SQLITE] Failed to update playlist locally", err);
        }
      }
      try {
        const { data } = await api.put(`/playlists/${id}`, {
          name,
          description,
          tracks,
        });
        return data.data;
      } catch (err) {
        if (isTauriEnvironment()) {
          return { id, name, description, tracks };
        }
        throw err;
      }
    },
    onSuccess: (_, { id }) => {
      queryClient.invalidateQueries({ queryKey: ["playlists"] });
      queryClient.invalidateQueries({ queryKey: ["playlist", id] });
    },
  });
};

export const useReorderPlaylistTracks = () => {
  const queryClient = useQueryClient();
  return useMutation({
    mutationFn: async ({
      playlistId,
      tracks,
    }: {
      playlistId: string;
      tracks: Track[];
    }) => {
      if (isTauriEnvironment()) {
        try {
          await sqliteSetPlaylistTracks(playlistId, tracks);
        } catch (err) {
          console.warn("[SQLITE] Failed to reorder playlist tracks", err);
        }
      }
      try {
        await api.put(`/playlists/${playlistId}`, { tracks });
      } catch (err) {}
    },
    onSuccess: (_, { playlistId }) => {
      queryClient.invalidateQueries({ queryKey: ["playlist", playlistId] });
      queryClient.invalidateQueries({ queryKey: ["playlists"] });
    },
  });
};

import { LyricsPayload } from "../types/lyrics";
import { usePlayerStore } from "../store/usePlayerStore";

function resolveLocalLyricsPath(track: any): string | undefined {
  if (!track) return undefined;
  const provider = String(track.provider || '');
  const isLocal =
    provider === 'local' ||
    provider === 'local_flac' ||
    Boolean(track.isLocal) ||
    Boolean(track.isLocalFlac) ||
    Boolean(track.localPath) ||
    Boolean(track.file_path) ||
    Boolean(track.filePath);
  if (!isLocal) return undefined;
  const candidate = track.localPath || track.file_path || track.filePath || track.audioUrl || track.streamUrl || track.providerTrackId;
  if (typeof candidate !== 'string') return undefined;
  const clean = candidate.trim();
  if (!clean) return undefined;
  if (/^(https?:|blob:|asset:|data:)/i.test(clean)) return undefined;
  return clean;
}

function resolveVideoId(track: any): string | undefined {
  if (!track) return undefined;
  const rawId = String(track.providerTrackId || track.id || '').trim();
  if (/^[a-zA-Z0-9_-]{11}$/.test(rawId)) return rawId;
  const stripped = rawId.replace(/^yt-/, '');
  if (/^[a-zA-Z0-9_-]{11}$/.test(stripped)) return stripped;
  const url = String(track.streamUrl || track.audioUrl || '');
  const m = /[?&]v=([a-zA-Z0-9_-]{11})/.exec(url);
  if (m) return m[1];
  return undefined;
}

// Lyrics
export const useLyrics = (
  trackName?: string,
  artistName?: string,
  duration?: number,
) => {
  const currentTrack = usePlayerStore((s) => s.currentTrack);
  const trackMatches =
    Boolean(currentTrack) &&
    currentTrack?.title === trackName &&
    (currentTrack?.artist || '') === (artistName || '');
  const localPath = trackMatches ? resolveLocalLyricsPath(currentTrack) : undefined;
  const videoId = trackMatches ? resolveVideoId(currentTrack) : undefined;
  const isrc = trackMatches ? (currentTrack as any)?.isrc : undefined;
  const album = trackMatches ? currentTrack?.album : undefined;
  const offline = useOfflineModeStore((s) => s.effectiveOfflineMode);

  return useQuery({
    queryKey: [
      "lyrics",
      trackName,
      artistName,
      Math.floor(duration || 0),
      localPath || videoId || "",
      offline ? "offline" : "online",
    ],
    queryFn: async ({ signal }) => {
      if (!trackName) return null;
      // Tier 1 (sidecar / embedded tags / local SQLite cache) still runs while offline.
      try {
        const directLyrics = await LrclibLyricsProvider.getLyrics(
          trackName,
          artistName,
          duration,
          videoId,
          { album, isrc, localPath, offline, signal },
        );
        if (directLyrics) {
          return directLyrics;
        }
      } catch {
        // Fall back to backend
      }

      if (offline) return null;

      // Backend lyrics proxy
      try {
        let url = `/lyrics?title=${encodeURIComponent(trackName)}`;
        if (artistName) url += `&artist=${encodeURIComponent(artistName)}`;
        if (duration) url += `&duration=${Math.floor(duration)}`;

        const { data } = await api.get(url);
        return data as LyricsPayload;
      } catch {
        return null;
      }
    },
    enabled: !!trackName,
    staleTime: 1000 * 60 * 30, // 30 minutes
    retry: false, // Don't retry if lyrics not found
  });
};

export interface RecommendationShelf {
  id: string;
  title: string;
  description?: string;
  type: "track-list";
  items: Track[];
}

export interface ArtistResult {
  id: string;
  name: string;
  thumbnail: string;
  subscribers?: string;
}

// Algorithmic Home Shelves
export const useHomeShelves = (enabled = true) => {
  const moodDial = useUIStore((s) => s.moodDial);

  return useQuery({
    queryKey: ["homeShelves", moodDial],
    queryFn: async () => {
      const profile = loadTasteProfile();
      const isOffline = useOfflineModeStore.getState().effectiveOfflineMode;

      if (isOffline) {
        const [loadedHist, loadedFavs] = await Promise.all([
          isTauriEnvironment() ? sqliteGetHistory(60).catch(() => []) : Promise.resolve([]),
          isTauriEnvironment() ? sqliteGetFavorites().catch(() => []) : Promise.resolve([]),
        ]);
        const offlineItems = collectLocalPlayableTracksPool([...loadedFavs, ...loadedHist]).slice(0, 15);
        if (offlineItems.length === 0) return [];
        return [
          {
            id: 'shelf-offline-downloads',
            title: 'Available Offline',
            description: 'Downloaded and local tracks ready to play without internet',
            type: 'track-list' as const,
            items: offlineItems,
          },
        ];
      }

      try {
        const { data } = await api.get("/recommendations/home");
        if (data && Array.isArray(data) && data.length > 0) {
          return (data as RecommendationShelf[]).map((shelf) => ({
            ...shelf,
            items: rankRecommendations(shelf.items, {
              profile,
              mood: moodDial,
              limit: 15,
            }),
          }));
        }
      } catch {}

      let primaryArtist = '';
      let secondaryArtist = '';
      let seedArtists: string[] = [];
      let hist: Track[] = [];
      let favs: Track[] = [];
      if (isTauriEnvironment()) {
        try {
          const [loadedHist, loadedFavs, pls] = await Promise.all([
            sqliteGetHistory(60).catch(() => []),
            sqliteGetFavorites().catch(() => []),
            sqliteGetPlaylists().catch(() => []),
          ]);
          hist = loadedHist;
          favs = loadedFavs;
          const seeds = buildLibraryFirstSeeds({
            history: hist,
            favorites: favs,
            playlists: pls,
            fallbackArtists: [],
          });
          seedArtists = getSeedArtistsForColdStart(profile, seeds.topArtists, 3);
          primaryArtist = seeds.topArtists[0] || seedArtists[0] || '';
          secondaryArtist = seeds.topArtists[1] || seedArtists[1] || '';
        } catch {}
      }

      if (seedArtists.length === 0) {
        seedArtists = getSeedArtistsForColdStart(profile, [], 3);
        if (!primaryArtist) primaryArtist = seedArtists[0] || '';
        if (!secondaryArtist) secondaryArtist = seedArtists[1] || '';
      }

      const anchorTrack = hist[0] || favs[0] || null;
      const shelf1Query = primaryArtist ? `${primaryArtist} top songs` : 'Top Trending Hits';
      const shelf2Query = secondaryArtist ? `${secondaryArtist} hits` : 'Arijit Singh Pritam Hits';

      const [cleanDeezerCandidates, trendingSongs, hindiHits, punjabiBangers] = await Promise.all([
        isTauriEnvironment() && seedArtists.length > 0
          ? sqliteFetchCleanRecCandidates(seedArtists, 36).catch((): Track[] => [])
          : Promise.resolve([] as Track[]),
        DirectMusicProvider.searchSongs(shelf1Query, 15).catch((): Track[] => []),
        DirectMusicProvider.searchSongs(shelf2Query, 15).catch((): Track[] => []),
        DirectMusicProvider.searchSongs('Sidhu Moose Wala Diljit Dosanjh', 15).catch((): Track[] => []),
      ]);

      const mergedShelf1 = deduplicateTracks([...cleanDeezerCandidates, ...trendingSongs], 36);
      const mergedShelf2 = deduplicateTracks([...hindiHits, ...cleanDeezerCandidates], 36);

      return [
        {
          id: 'shelf-trending',
          title: primaryArtist ? `More from ${primaryArtist}` : 'Global Trending Hits',
          description: primaryArtist
            ? 'Picked from your listening history and favorites'
            : 'Top chartbusters streamed worldwide',
          type: 'track-list',
          items: rankRecommendations(mergedShelf1, {
            profile,
            anchorTrack,
            sessionHistory: profile.sessionHistory,
            mood: moodDial,
            limit: 15,
          }),
        },
        {
          id: 'shelf-hindi',
          title: secondaryArtist ? `${secondaryArtist} Mix` : 'Bollywood & Hindi Hits',
          description: secondaryArtist
            ? 'Tracks matching your library taste'
            : 'Melodic chart-toppers & trending anthems',
          type: 'track-list',
          items: rankRecommendations(mergedShelf2, {
            profile,
            anchorTrack,
            sessionHistory: profile.sessionHistory,
            mood: moodDial,
            limit: 15,
          }),
        },
        {
          id: 'shelf-punjabi',
          title: 'Punjabi Hits & Bangers',
          description: 'High octane beats & pure energy',
          type: 'track-list',
          items: rankRecommendations(punjabiBangers, {
            profile,
            anchorTrack,
            sessionHistory: profile.sessionHistory,
            mood: moodDial,
            limit: 15,
          }),
        },
      ] as RecommendationShelf[];
    },
    enabled,
    staleTime: 3 * 60 * 1000, // 3 minutes
    gcTime: 10 * 60 * 1000,
    refetchOnWindowFocus: false,
    retry: 1,
  });
};

// Artist search for onboarding
export const useArtistSearch = (query: string) => {
  return useQuery({
    queryKey: ["artistSearch", query],
    queryFn: async () => {
      if (!query || query.trim().length < 2) return [] as ArtistResult[];
      try {
        const { data } = await api.get(
          `/recommendations/artists?q=${encodeURIComponent(query.trim())}`,
        );
        if (data && Array.isArray(data) && data.length > 0) return data as ArtistResult[];
      } catch {}

      const cat = await DirectMusicProvider.searchCategorized(query, 'artist');
      return cat.artists.map((a) => ({
        id: a.id,
        name: a.name,
        thumbnail: a.thumbnail,
        subscribers: a.subscribers,
      }));
    },
    enabled: !!query && query.trim().length >= 2,
    staleTime: 5 * 60 * 1000,
  });
};

export interface ArtistData {
  id: string;
  name: string;
  subscribers: string;
  description: string;
  thumbnail: string;
  topSongs: Track[];
  topTracks?: Track[];
  singles: Array<{
    id: string;
    title: string;
    year: string;
    thumbnail: string;
    type: string;
  }>;
  albums: Array<{
    id: string;
    title: string;
    year: string;
    thumbnail: string;
    type: string;
  }>;
}

export function useArtist(artistId: string) {
  return useQuery({
    queryKey: ['artist', artistId],
    queryFn: async () => {
      const decoded = decodeURIComponent(artistId || '').trim();
      if (!decoded) throw new Error('Artist ID is required');
      if (useOfflineModeStore.getState().effectiveOfflineMode) {
        const lower = decoded.toLowerCase();
        const localTracks = collectLocalPlayableTracksPool().filter((t) =>
          (t.artist || '').toLowerCase().includes(lower)
        );
        return {
          id: decoded,
          name: decoded,
          subscribers: 'Offline Library',
          description: '',
          thumbnail: localTracks[0]?.albumArt || '',
          topSongs: localTracks,
          topTracks: localTracks,
          singles: [],
          albums: [],
        } as ArtistData;
      }

      try {
        const directArtist = await DirectMusicProvider.getArtist(decoded);
        if (directArtist && ((directArtist.topTracks?.length ?? 0) > 0 || (directArtist.albums?.length ?? 0) > 0)) {
          return directArtist;
        }
      } catch {}

      try {
        const ytArtist = await YtMusicProvider.getArtist(decoded);
        if (ytArtist && ((ytArtist.topTracks?.length ?? 0) > 0 || (ytArtist.albums?.length ?? 0) > 0)) {
          return ytArtist;
        }
      } catch {}

      throw new Error('Artist not found');
    },
    enabled: Boolean(artistId),
    staleTime: 1000 * 60 * 15,
  });
}

export interface AlbumData {
  id: string;
  title: string;
  artist: string;
  artistId?: string;
  year?: string;
  trackCount: number;
  duration?: string;
  thumbnail: string;
  description?: string;
  tracks: Track[];
}

export const useAlbum = (albumId: string) => {
  return useQuery({
    queryKey: ["album", albumId],
    queryFn: async () => {
      if (!albumId) return null;
      if (albumId.startsWith('os-alb:')) {
        if (useOfflineModeStore.getState().effectiveOfflineMode) {
          return null;
        }
        const osCreds = useOpenSubsonicStore.getState().getCredentials();
        if (osCreds) {
          const osAlb = await fetchOpenSubsonicAlbumTracks(osCreds, albumId).catch(() => null);
          if (osAlb) {
            return {
              id: albumId,
              title: osAlb.title,
              artist: osAlb.artist,
              year: osAlb.year,
              trackCount: osAlb.tracks.length,
              thumbnail: osAlb.thumbnail || '',
              tracks: osAlb.tracks,
            } as AlbumData;
          }
        }
      }
      if (useOfflineModeStore.getState().effectiveOfflineMode) {
        return null;
      }
      try {
        const { data } = await api.get(
          `/music/album/${encodeURIComponent(albumId)}`,
        );
        if (data?.data?.tracks?.length) return data.data as AlbumData;
      } catch {}

      const { getRememberedAlbumMetadata } = await import('../lib/albumNavigationCache');
      const remembered = getRememberedAlbumMetadata(albumId);
      return await DirectMusicProvider.getAlbum(albumId, remembered);
    },
    enabled: !!albumId,
    staleTime: 24 * 60 * 60 * 1000, // 24 hours
    gcTime: 24 * 60 * 60 * 1000,
  });
};

export interface CategorizedSearchResults {
  topResult?: {
    type?: "artist" | "song" | "album" | "playlist" | string;
    id: string;
    name?: string;
    title?: string;
    artist?: string;
    subscribers?: string;
    thumbnail?: string;
    albumArt?: string;
    providerTrackId?: string;
    duration?: number;
  };
  songs: Track[];
  albums: Array<{
    id: string;
    title: string;
    artist: string;
    year: string;
    thumbnail: string;
    type: string;
  }>;
  artists: Array<{
    id: string;
    name: string;
    subscribers: string;
    thumbnail: string;
    followerCount?: number;
  }>;
  playlists: Array<{
    id: string;
    title: string;
    author: string;
    itemCount: string;
    thumbnail: string;
  }>;
}

export function useCategorizedSearch(query: string, filter: string = 'all') {
  const effectiveOffline = useOfflineModeStore((s) => s.effectiveOfflineMode);
  return useQuery<CategorizedSearchResults>({
    queryKey: ['search', 'categorized', query, filter, effectiveOffline ? 'offline' : 'online'],
    queryFn: async () => {
      if (!query || query.trim().length < 2) {
        return { songs: [], artists: [], albums: [], playlists: [] };
      }

      const q = query.trim();

      if (effectiveOffline || useOfflineModeStore.getState().effectiveOfflineMode) {
        const ql = q.toLowerCase();
        const [hist, favs] = await Promise.all([
          isTauriEnvironment() ? sqliteGetHistory(100).catch(() => []) : Promise.resolve([]),
          isTauriEnvironment() ? sqliteGetFavorites().catch(() => []) : Promise.resolve([]),
        ]);
        const offlineSongs = collectLocalPlayableTracksPool([...favs, ...hist]).filter(
          (t) =>
            (t.title || '').toLowerCase().includes(ql) ||
            (t.artist || '').toLowerCase().includes(ql) ||
            (t.album || '').toLowerCase().includes(ql)
        );
        return {
          songs: offlineSongs,
          artists: [],
          albums: [],
          playlists: [],
        };
      }

      let nativeCat: any = null;
      let directCat: any = null;
      let ytCat: any = null;
      let osCat: { songs: Track[]; albums: any[]; artists: any[] } | null = null;

      const osCreds = useOpenSubsonicStore.getState().getCredentials();
      const osPromise = osCreds
        ? searchOpenSubsonic(osCreds, q).catch(() => null)
        : Promise.resolve(null);

      if (isTauriEnvironment()) {
        try {
          const { invoke } = await import('@tauri-apps/api/core');
          const [nRes, dRes, oRes] = await Promise.all([
            invoke<any>('search_all_catalog_native', { query: q, filter }).catch(() => null),
            DirectMusicProvider.searchCategorized(q, filter).catch(() => null),
            osPromise,
          ]);
          nativeCat = nRes;
          directCat = dRes;
          osCat = oRes;
        } catch (e) {
          console.warn('[search_all_catalog_native] invoke failed:', e);
        }
      }

      if (!nativeCat) {
        const [yRes, dRes, oRes] = await Promise.all([
          YtMusicProvider.searchCategorized(q, filter).catch(() => null),
          directCat ? Promise.resolve(directCat) : DirectMusicProvider.searchCategorized(q, filter).catch(() => null),
          osCat ? Promise.resolve(osCat) : osPromise,
        ]);
        ytCat = yRes;
        directCat = dRes;
        osCat = oRes;
      }

      const isSongs = filter === 'all' || filter === 'songs' || filter === 'song';
      const isArtists = filter === 'all' || filter === 'artists' || filter === 'artist';
      const isAlbums = filter === 'all' || filter === 'albums' || filter === 'album';
      const isPlaylists = filter === 'all' || filter === 'playlists' || filter === 'playlist';

      // 1. Songs (ONLY when filter is 'all' or 'songs'/'song')
      const qLower = q.toLowerCase().trim();
      const rawSongs = [
        ...(osCat?.songs || []),
        ...(nativeCat?.songs || []),
        ...(directCat?.songs || []),
        ...(ytCat?.songs || []),
      ];

      const mergedSongs = isSongs
        ? deduplicateTracks(rawSongs).sort((a, b) => {
            const aTitle = (a.title || '').toLowerCase().trim();
            const bTitle = (b.title || '').toLowerCase().trim();

            // 1. Exact title match
            const aExact = aTitle === qLower ? 1 : 0;
            const bExact = bTitle === qLower ? 1 : 0;
            if (aExact !== bExact) return bExact - aExact;

            // 2. Starts with query
            const aStarts = aTitle.startsWith(qLower) ? 1 : 0;
            const bStarts = bTitle.startsWith(qLower) ? 1 : 0;
            if (aStarts !== bStarts) return bStarts - aStarts;

            // 3. Prefer track with pre-attached 320kbps streamUrl (0ms start!)
            const aHasStream = a.streamUrl ? 1 : 0;
            const bHasStream = b.streamUrl ? 1 : 0;
            if (aHasStream !== bHasStream) return bHasStream - aHasStream;

            return 0;
          })
        : [];

      // Helper to extract numeric follower count from any artist object (strips commas including Indian grouping)
      const parseFollowerCount = (art: any): number => parseSearchFollowerCount(art);

      const isPlaceholderThumb = (url: string = ''): boolean => {
        if (!url) return true;
        const l = url.toLowerCase();
        return (
          l.includes('artist-default') ||
          l.includes('default-artist') ||
          l.includes('default_user') ||
          l.includes('nopicture')
        );
      };

      const stripLeadingThe = (s: string = ''): string =>
        s.toLowerCase().trim().replace(/^the\s+/i, '').trim();

      // 2. Artists (ONLY when filter is 'all' or 'artists'/'artist')
      let mergedArtists: any[] = [];
      if (isArtists) {
        const artistMap = new Map<string, any>();
        const rawArtists = [
          ...(osCat?.artists || []),
          ...(nativeCat?.artists || []),
          ...(directCat?.artists || []),
          ...(ytCat?.artists || []),
        ];

        for (const art of rawArtists) {
          if (!art?.name) continue;
          const rawName = String(art.name).trim();
          // Skip multi-artist credit strings or nickname quotes unless searched
          if (!q.includes('&') && rawName.includes('&')) continue;
          if (!q.includes(',') && rawName.includes(',')) continue;
          if (!q.includes('"') && rawName.includes('"')) continue;

          const normKey = rawName.toLowerCase();
          const cleanThumb = isPlaceholderThumb(art.thumbnail) ? '' : (art.thumbnail || '');

          const cachedMeta = artistMetadataCache.get(normKey);
          let followers = parseFollowerCount(art);
          let subStr = art.subscribers;
          let thumbUrl = cleanThumb;

          if (cachedMeta) {
            if (cachedMeta.followerCount > followers) {
              followers = cachedMeta.followerCount;
              subStr = cachedMeta.subscribers;
            }
            if (cachedMeta.thumbnail && (!thumbUrl || isPlaceholderThumb(thumbUrl))) {
              thumbUrl = cachedMeta.thumbnail;
            }
          }

          const candidate = {
            ...art,
            id: rawName,
            name: rawName,
            channelId: art.id,
            thumbnail: thumbUrl,
            followerCount: followers,
            subscribers:
              followers > 0
                ? `${followers.toLocaleString('en-IN')} Followers`
                : subStr && !/^[01]\s+followers$/i.test(String(subStr).trim())
                ? subStr
                : 'Verified Artist',
          };

          const existing = artistMap.get(normKey);
          if (!existing) {
            artistMap.set(normKey, candidate);
          } else {
            // Keep whichever version has higher followers, and preserve valid high-res thumbnail
            const bestFollowers = Math.max(existing.followerCount || 0, candidate.followerCount || 0);
            const bestThumb =
              (candidate.followerCount >= existing.followerCount && candidate.thumbnail) ||
              existing.thumbnail ||
              candidate.thumbnail;
            artistMap.set(normKey, {
              ...existing,
              ...candidate,
              thumbnail: bestThumb,
              followerCount: bestFollowers,
              subscribers:
                bestFollowers > 0
                  ? `${bestFollowers.toLocaleString('en-IN')} Followers`
                  : existing.subscribers || candidate.subscribers,
            });
          }
        }

        const qCore = stripLeadingThe(q);
        const filteredArtists = Array.from(artistMap.values()).filter((a) => {
          // Filter out broken placeholder-only entries if we already have real artists with photos
          return Boolean(a.thumbnail) || stripLeadingThe(a.name) === qCore;
        });
        mergedArtists = sortArtistsByRank(filteredArtists, q);

        for (const a of mergedArtists) {
          if (a.name) {
            const k = a.name.toLowerCase().trim();
            const existing = artistMetadataCache.get(k);
            const count = Math.max(a.followerCount || 0, existing?.followerCount || 0);
            const sub = count > 0 ? `${count.toLocaleString('en-IN')} Followers` : (a.subscribers || 'Verified Artist');
            const thumb = (a.thumbnail && !isPlaceholderThumb(a.thumbnail)) ? a.thumbnail : (existing?.thumbnail || '');
            artistMetadataCache.set(k, {
              followerCount: count,
              subscribers: sub,
              thumbnail: thumb,
            });
          }
        }

        if (mergedArtists.length === 0 && mergedSongs.length > 0) {
          const primaryArtist = (mergedSongs[0].artist || '').split(/[,&]/)[0].trim();
          if (primaryArtist && primaryArtist.toLowerCase() !== 'unknown artist') {
            mergedArtists.push({
              id: primaryArtist,
              name: primaryArtist,
              subscribers: 'Verified Studio Artist',
              thumbnail: mergedSongs[0].albumArt || '',
              followerCount: 0,
            });
          }
        }
      }

      // 3. Albums (ONLY when filter is 'all' or 'albums'/'album')
      const mergedAlbums: any[] = [];
      if (isAlbums) {
        const seenAlbums = new Set<string>();
        const rawAlbums = [
          ...(osCat?.albums || []),
          ...(nativeCat?.albums || []),
          ...(directCat?.albums || []),
          ...(ytCat?.albums || []),
        ];
        for (const alb of rawAlbums) {
          if (!alb?.title) continue;
          const key = `${alb.title.toLowerCase().trim()}::${(alb.artist || '').toLowerCase().trim()}`;
          if (seenAlbums.has(key)) continue;
          seenAlbums.add(key);
          mergedAlbums.push(alb);
        }
      }

      // 4. Playlists (ONLY when filter is 'all' or 'playlists'/'playlist')
      const mergedPlaylists = isPlaylists
        ? [...(directCat?.playlists || []), ...(ytCat?.playlists || [])]
        : [];

      // Strict Category Isolation:
      // When filter === 'artists', return ONLY artists
      // When filter === 'albums', return ONLY albums
      // When filter === 'songs', return ONLY songs
      // When filter === 'playlists', return ONLY playlists
      if (filter === 'artists' || filter === 'artist') {
        return {
          songs: [],
          albums: [],
          playlists: [],
          artists: mergedArtists,
        };
      }
      if (filter === 'albums' || filter === 'album') {
        return {
          songs: [],
          artists: [],
          playlists: [],
          albums: mergedAlbums,
        };
      }
      if (filter === 'songs' || filter === 'song') {
        return {
          songs: mergedSongs,
          artists: [],
          albums: [],
          playlists: [],
        };
      }
      if (filter === 'playlists' || filter === 'playlist') {
        return {
          songs: [],
          artists: [],
          albums: [],
          playlists: mergedPlaylists,
        };
      }

      const rankedTopResult = selectTopResult({
        query: q,
        songs: mergedSongs,
        artists: mergedArtists,
        albums: mergedAlbums,
        playlists: mergedPlaylists,
      });

      return {
        songs: mergedSongs,
        artists: mergedArtists,
        albums: mergedAlbums,
        playlists: mergedPlaylists,
        topResult: rankedTopResult
          ? {
              ...rankedTopResult.data,
              type: rankedTopResult.type,
              id: rankedTopResult.data?.id || rankedTopResult.data?.name || rankedTopResult.data?.title || '',
            }
          : undefined,
      };
    },
    enabled: Boolean(query && query.trim().length >= 2),
    staleTime: 1000 * 60 * 5,
  });
}

export function useRenamePlaylist() {
  const queryClient = useQueryClient();
  return useMutation({
    mutationFn: async ({ playlistId, name }: { playlistId: string; name: string }) => {
      const trimmed = name.trim();
      if (!trimmed) throw new Error('Playlist name cannot be empty');

      if (isTauriEnvironment()) {
        await sqliteRenamePlaylist(playlistId, trimmed);
      }

      try {
        await api.put(`/playlists/${playlistId}`, { name: trimmed });
      } catch {}

      if (typeof window !== 'undefined') {
        for (const key of ['melo_guest_playlists', 'melo_custom_playlists']) {
          const raw = localStorage.getItem(key);
          if (raw) {
            try {
              const list = JSON.parse(raw);
              if (Array.isArray(list)) {
                const updated = list.map((p: any) =>
                  String(p.id) === String(playlistId) ? { ...p, name: trimmed } : p
                );
                localStorage.setItem(key, JSON.stringify(updated));
              }
            } catch {}
          }
        }
      }
      return { playlistId, name: trimmed };
    },
    onSuccess: ({ playlistId, name }) => {
      queryClient.invalidateQueries({ queryKey: ['playlists'] });
      queryClient.invalidateQueries({ queryKey: ['playlist', playlistId] });
      const uiState = useUIStore.getState();
      if (
        uiState.pinnedItems?.some(
          (p) => p.id === `playlist-${playlistId}` || p.href === `/playlist/${playlistId}`
        )
      ) {
        const updatedPins = uiState.pinnedItems.map((p) =>
          p.id === `playlist-${playlistId}` || p.href === `/playlist/${playlistId}`
            ? { ...p, title: name }
            : p
        );
        localStorage.setItem('melo_pinned_items', JSON.stringify(updatedPins));
        useUIStore.setState({ pinnedItems: updatedPins });
      }
    },
  });
}

