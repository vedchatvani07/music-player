import { useQuery, useMutation, useQueryClient } from "@tanstack/react-query";
import api from "../lib/api";
import { Track } from "../store/usePlayerStore";

// Search
export const useSearchMusic = (query: string) => {
  return useQuery({
    queryKey: ["search", query],
    queryFn: async () => {
      if (!query) return [];
      const { data } = await api.get(
        `/music/search?q=${encodeURIComponent(query)}`,
      );
      return data.data as Track[];
    },
    enabled: !!query,
    staleTime: 5 * 60 * 1000, // cache results for 5 min
  });
};

export type MusicSuggestion =
  | { type: "query"; text: string }
  | { type: "song"; id: string; title: string; artist: string };

// Live suggestions while typing (debounced via staleTime)
export const useSuggestMusic = (query: string) => {
  return useQuery({
    queryKey: ["suggest", query],
    queryFn: async () => {
      if (!query || query.length < 2) return [] as MusicSuggestion[];
      const { data } = await api.get(
        `/music/suggest?q=${encodeURIComponent(query)}`,
      );
      return data.data as MusicSuggestion[];
    },
    enabled: !!query && query.length >= 2,
    staleTime: 30 * 1000, // cache suggestions for 30s
    placeholderData: [] as MusicSuggestion[], // never show loading spinner for suggestions
  });
};

import {
  isTauriEnvironment,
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
            history.forEach((t) => {
              totalDuration += t.duration || 180;
              const a = (t.artist || 'Unknown Artist').split(/[,/&]/)[0].trim();
              if (!artistMap[a]) {
                artistMap[a] = { plays: 0, thumbnail: t.albumArt || (t as any).thumbnail, minutes: 0 };
              }
              artistMap[a].plays += 1;
              artistMap[a].minutes += Math.round((t.duration || 180) / 60);
            });

            const topArtists = Object.entries(artistMap)
              .sort((a, b) => b[1].plays - a[1].plays)
              .slice(0, 5)
              .map(([name, data]) => ({
                name,
                plays: data.plays,
                minutesStreamed: data.minutes,
                thumbnail: data.thumbnail,
              }));

            const totalMins = Math.round(totalDuration / 60);
            return {
              totalTracks: history.length,
              totalPlays: history.length,
              totalMinutes: totalMins,
              totalHours: (totalMins / 60).toFixed(1),
              topTracks: history.map((t, i) => ({
                ...t,
                playCount: Math.max(1, 12 - i),
                minutesStreamed: Math.round(((t.duration || 180) * Math.max(1, 12 - i)) / 60),
              })),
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
      if (isTauriEnvironment()) {
        try {
          await sqliteToggleFavorite(track);
        } catch {}
      }
      try {
        await api.post("/favorites", track);
      } catch {}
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

// Lyrics
export const useLyrics = (
  trackName?: string,
  artistName?: string,
  duration?: number,
) => {
  return useQuery({
    queryKey: ["lyrics", trackName, artistName, Math.floor(duration || 0)],
    queryFn: async () => {
      if (!trackName) return null;

      // 1. Direct decentralized query to LRCLIB (0 API keys, synchronized millisecond timestamps)
      try {
        const directLyrics = await LrclibLyricsProvider.getLyrics(
          trackName,
          artistName,
          duration,
        );
        if (directLyrics) return directLyrics;
      } catch {
        // Fall back to backend
      }

      // 2. Backend lyrics proxy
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
  return useQuery({
    queryKey: ["homeShelves"],
    queryFn: async () => {
      const { data } = await api.get("/recommendations/home");
      return data as RecommendationShelf[];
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
      const { data } = await api.get(
        `/recommendations/artists?q=${encodeURIComponent(query.trim())}`,
      );
      return data as ArtistResult[];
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

export const useArtist = (artistId: string) => {
  return useQuery({
    queryKey: ["artist", artistId],
    queryFn: async () => {
      if (!artistId) return null;
      const { data } = await api.get(
        `/music/artist/${encodeURIComponent(artistId)}`,
      );
      return data.data as ArtistData;
    },
    enabled: !!artistId,
    staleTime: 30 * 60 * 1000, // 30 minutes
  });
};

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
      const { data } = await api.get(
        `/music/album/${encodeURIComponent(albumId)}`,
      );
      return data.data as AlbumData;
    },
    enabled: !!albumId,
    staleTime: 30 * 60 * 1000, // 30 minutes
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
  }>;
  playlists: Array<{
    id: string;
    title: string;
    author: string;
    itemCount: string;
    thumbnail: string;
  }>;
}

export const useCategorizedSearch = (
  query: string,
  type: "all" | "song" | "album" | "artist" | "playlist" = "all",
) => {
  return useQuery({
    queryKey: ["categorizedSearch", query, type],
    queryFn: async () => {
      if (!query || !query.trim()) return null;
      const { data } = await api.get(
        `/music/search?q=${encodeURIComponent(query.trim())}&type=${type}`,
      );
      return data.data as CategorizedSearchResults;
    },
    enabled: !!query && query.trim().length > 0,
    staleTime: 5 * 60 * 1000,
  });
};
