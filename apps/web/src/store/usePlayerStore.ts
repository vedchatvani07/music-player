import { create } from 'zustand';
import { persist } from 'zustand/middleware';

export interface Track {
  provider: string;
  providerTrackId: string;
  id?: string;
  title: string;
  artist: string;
  albumArt?: string;
  album?: string;
  albumId?: string;
  duration?: number;
  releaseDate?: Date;
  genre?: string;
  explicit?: boolean;
  streamUrl?: string;
  audioUrl?: string;
  previewUrl?: string;
  isStreamable?: boolean;
  isAutoplay?: boolean; // Track origin: true for background autoplay recommendations, false/undefined for user queue
}

export const getTrackId = (track?: Track | null): string => {
  if (!track) return '';
  return track.providerTrackId || track.id || '';
};

export const getTrackArt = (track?: Track | any | null): string => {
  if (!track) return '';
  if (track.albumArt && typeof track.albumArt === 'string' && track.albumArt.trim()) {
    return track.albumArt.trim();
  }
  if (track.thumbnail && typeof track.thumbnail === 'string' && track.thumbnail.trim()) {
    return track.thumbnail.trim();
  }
  if (track.coverImage && typeof track.coverImage === 'string' && track.coverImage.trim()) {
    return track.coverImage.trim();
  }
  if (track.coverUrl && typeof track.coverUrl === 'string' && track.coverUrl.trim()) {
    return track.coverUrl.trim();
  }
  if (track.artworkUrl100 && typeof track.artworkUrl100 === 'string' && track.artworkUrl100.trim()) {
    return track.artworkUrl100.trim();
  }
  const id = track.providerTrackId || track.id;
  if (id && typeof id === 'string') {
    if (/^[a-zA-Z0-9_-]{11}$/.test(id)) {
      return `https://i.ytimg.com/vi/${id}/hqdefault.jpg`;
    }
  }
  return '';
};

export interface QueueSource {
  type: 'album' | 'artist' | 'playlist' | 'favorites' | 'search' | 'radio' | 'custom';
  name: string;
  id?: string;
}

export type RepeatMode = 'off' | 'all' | 'one';

export interface PlayerState {
  currentTrack: Track | null;
  queue: Track[];
  originalQueue: Track[]; // Preserved for toggling shuffle off
  currentIndex: number;
  isPlaying: boolean;
  volume: number;
  isShuffle: boolean;
  repeatMode: RepeatMode;
  isAutoplayEnabled: boolean;
  isQueueOpen: boolean;
  isInstantLaunch: boolean;
  warmedTrackIds: string[];
  crossfadeDuration: number; // in seconds: 0 (off), 3, 5 (default), 7, 10
  queueSource: QueueSource | null;
  dominantColors: [string, string] | null; // Extracted from current track album art

  // Core Actions
  setCurrentTrack: (track: Track, source?: QueueSource | null) => void;
  setQueue: (tracks: Track[], startIndex?: number, source?: QueueSource | null) => void;
  setQueueSource: (source: QueueSource | null) => void;
  setDominantColors: (colors: [string, string] | null) => void;
  playNext: (track?: Track) => void; // Advances queue if no arg, inserts next if track passed
  addToQueue: (track: Track) => void;
  nextTrack: () => void;
  prevTrack: () => void;
  playPrevious: () => void; // Backward compatibility
  jumpToIndex: (index: number) => void;
  removeFromQueue: (index: number) => void;
  clearQueue: () => void;
  toggleShuffle: () => void;
  toggleRepeatMode: () => void;
  setRepeatMode: (mode: RepeatMode) => void;
  appendAutoplayTracks: (tracks: Track[]) => void;
  reorderQueue: (startIndex: number, endIndex: number) => void;
  setIsPlaying: (playing: boolean) => void;
  setVolume: (volume: number) => void;
  setCrossfadeDuration: (seconds: number) => void;
  toggleAutoplay: () => void;
  setIsQueueOpen: (open: boolean) => void;
  toggleQueue: () => void;
  setIsInstantLaunch: (isInstant: boolean) => void;
  addWarmedTrackId: (id: string) => void;
}

export const usePlayerStore = create<PlayerState>()(
  persist(
    (set, get) => ({
      currentTrack: null,
  queue: [],
  originalQueue: [],
  currentIndex: -1,
  isPlaying: false,
  volume: 1,
  isShuffle: false,
  repeatMode: 'off',
  isAutoplayEnabled: true,
  isQueueOpen: false,
  isInstantLaunch: false,
  warmedTrackIds: [],
  crossfadeDuration: 5, // 5s Apple Music sweet spot default
  queueSource: null,
  dominantColors: null,

  setDominantColors: (colors) => set({ dominantColors: colors }),
  setQueueSource: (source: QueueSource | null) => set({ queueSource: source }),

  setCurrentTrack: (track: Track, source?: QueueSource | null) => {
    const { queue, originalQueue } = get();
    const trackId = getTrackId(track);
    const existingIndex = queue.findIndex((t) => getTrackId(t) === trackId);

    const cleanTrack = { ...track, isAutoplay: false };

    const resolvedSource =
      source !== undefined
        ? source
        : track.album
        ? { type: 'album' as const, name: track.album, id: track.albumId }
        : track.artist
        ? { type: 'artist' as const, name: `${track.artist} Radio` }
        : { type: 'custom' as const, name: track.title };

    if (existingIndex !== -1) {
      set({
        currentTrack: cleanTrack,
        currentIndex: existingIndex,
        isPlaying: true,
        queueSource: resolvedSource,
      });
    } else {
      // If queue is empty or song is not in queue, set it as current track at index 0
      set({
        currentTrack: cleanTrack,
        queue: [cleanTrack, ...queue],
        originalQueue: [cleanTrack, ...originalQueue],
        currentIndex: 0,
        isPlaying: true,
        queueSource: resolvedSource,
      });
    }
  },

  setQueue: (tracks: Track[], startIndex = 0, source?: QueueSource | null) => {
    const validIndex = Math.max(0, Math.min(startIndex, tracks.length - 1));
    const cleanTracks = tracks.map((t) => ({ ...t, isAutoplay: false }));
    const targetTrack = cleanTracks[validIndex] || null;

    const resolvedSource =
      source !== undefined
        ? source
        : targetTrack?.album
        ? { type: 'album' as const, name: targetTrack.album, id: targetTrack.albumId }
        : targetTrack?.artist
        ? { type: 'artist' as const, name: targetTrack.artist }
        : null;

    set({
      queue: cleanTracks,
      originalQueue: cleanTracks,
      currentIndex: validIndex,
      currentTrack: targetTrack,
      isPlaying: true,
      isShuffle: false,
      queueSource: resolvedSource,
    });
  },

  playNext: (track?: Track) => {
    // 1. If called without args (e.g. from PlayerBar skip forward): Advance queue explicitly
    if (!track) {
      get().nextTrack();
      return;
    }

    // 2. If called with a track: Insert immediately after currentTrack as "Play Next"
    const { queue, originalQueue, currentIndex, currentTrack } = get();
    const cleanTrack = { ...track, isAutoplay: false };

    if (queue.length === 0 || !currentTrack) {
      set({
        queue: [cleanTrack],
        originalQueue: [cleanTrack],
        currentIndex: 0,
        currentTrack: cleanTrack,
        isPlaying: true,
      });
      return;
    }

    const newQueue = [...queue];
    const newOriginal = [...originalQueue];

    // Splice immediately after currentIndex
    const insertIndex = currentIndex + 1;
    newQueue.splice(insertIndex, 0, cleanTrack);
    newOriginal.splice(insertIndex, 0, cleanTrack);

    set({
      queue: newQueue,
      originalQueue: newOriginal,
    });
  },

  addToQueue: (track: Track) => {
    const { queue, originalQueue, currentIndex, currentTrack } = get();
    const cleanTrack = { ...track, isAutoplay: false };

    if (queue.length === 0 || !currentTrack) {
      set({
        queue: [cleanTrack],
        originalQueue: [cleanTrack],
        currentIndex: 0,
        currentTrack: cleanTrack,
        isPlaying: true,
      });
      return;
    }

    const newQueue = [...queue];
    const newOriginal = [...originalQueue];

    // Find the first autoplay track after currentIndex to insert right before autoplay begins
    const firstAutoplayIndex = newQueue.findIndex(
      (t, idx) => idx > currentIndex && t.isAutoplay === true
    );

    if (firstAutoplayIndex !== -1) {
      newQueue.splice(firstAutoplayIndex, 0, cleanTrack);
      newOriginal.splice(firstAutoplayIndex, 0, cleanTrack);
    } else {
      newQueue.push(cleanTrack);
      newOriginal.push(cleanTrack);
    }

    set({
      queue: newQueue,
      originalQueue: newOriginal,
    });
  },

  nextTrack: () => {
    const { queue, currentIndex, isAutoplayEnabled, currentTrack, appendAutoplayTracks, repeatMode } = get();
    if (currentIndex < queue.length - 1) {
      const nextIndex = currentIndex + 1;
      const nextTrack = queue[nextIndex];
      set({
        currentIndex: nextIndex,
        currentTrack: nextTrack,
        isPlaying: true,
      });
    } else if (repeatMode === 'all' && queue.length > 0) {
      // Loop back to beginning of queue when repeat 'all' is enabled
      set({
        currentIndex: 0,
        currentTrack: queue[0],
        isPlaying: true,
      });
    } else if (isAutoplayEnabled && currentTrack) {
      // Urgent fallback: queue reached end with autoplay active, fetch related songs immediately
      const trackId = getTrackId(currentTrack);
      if (trackId) {
        import('@/lib/api').then(({ default: api }) => {
          api.get(`/recommendations/related?trackId=${encodeURIComponent(trackId)}`)
            .then((res) => {
              if (res.data && Array.isArray(res.data) && res.data.length > 0) {
                appendAutoplayTracks(res.data);
                const updatedQueue = get().queue;
                const nextIdx = currentIndex + 1;
                if (updatedQueue[nextIdx]) {
                  set({
                    currentIndex: nextIdx,
                    currentTrack: updatedQueue[nextIdx],
                    isPlaying: true,
                  });
                }
              }
            })
            .catch(() => {});
        });
      }
    }
  },

  prevTrack: () => {
    const { queue, currentIndex } = get();
    if (currentIndex > 0) {
      const prevIndex = currentIndex - 1;
      const prevTrack = queue[prevIndex];
      set({
        currentIndex: prevIndex,
        currentTrack: prevTrack,
        isPlaying: true,
      });
    }
  },

  playPrevious: () => {
    get().prevTrack();
  },

  jumpToIndex: (index: number) => {
    const { queue } = get();
    if (index >= 0 && index < queue.length) {
      set({
        currentIndex: index,
        currentTrack: queue[index],
        isPlaying: true,
      });
    }
  },

  removeFromQueue: (index: number) => {
    const { queue, originalQueue, currentIndex, currentTrack } = get();
    if (index < 0 || index >= queue.length) return;

    const trackToRemove = queue[index];
    const newQueue = queue.filter((_, i) => i !== index);
    const newOriginal = originalQueue.filter(
      (t) => getTrackId(t) !== getTrackId(trackToRemove)
    );

    let newCurrentIndex = currentIndex;
    let newCurrentTrack = currentTrack;

    if (index < currentIndex) {
      newCurrentIndex = currentIndex - 1;
    } else if (index === currentIndex) {
      newCurrentTrack = newQueue[index] || newQueue[index - 1] || null;
      newCurrentIndex = newQueue[index] ? index : Math.max(0, index - 1);
    }

    set({
      queue: newQueue,
      originalQueue: newOriginal,
      currentIndex: newQueue.length === 0 ? -1 : newCurrentIndex,
      currentTrack: newCurrentTrack,
    });
  },

  clearQueue: () => {
    const { currentTrack } = get();
    set({
      queue: currentTrack ? [currentTrack] : [],
      originalQueue: currentTrack ? [currentTrack] : [],
      currentIndex: currentTrack ? 0 : -1,
    });
  },

  toggleShuffle: () => {
    const { isShuffle, queue, originalQueue, currentTrack } = get();
    if (!currentTrack) return;

    const currentTrackId = getTrackId(currentTrack);

    if (isShuffle) {
      // Turn OFF shuffle: restore original un-shuffled queue and match currentTrack
      const newIndex = originalQueue.findIndex(
        (t) => getTrackId(t) === currentTrackId
      );
      set({
        isShuffle: false,
        queue: [...originalQueue],
        currentIndex: newIndex !== -1 ? newIndex : 0,
      });
    } else {
      // Turn ON shuffle: keep current track at index 0, randomize upcoming tracks (Fisher-Yates)
      const remaining = queue.filter((t) => getTrackId(t) !== currentTrackId);
      for (let i = remaining.length - 1; i > 0; i--) {
        const j = Math.floor(Math.random() * (i + 1));
        [remaining[i], remaining[j]] = [remaining[j], remaining[i]];
      }

      set({
        isShuffle: true,
        queue: [currentTrack, ...remaining],
        currentIndex: 0,
      });
    }
  },

  toggleRepeatMode: () => {
    set((state) => {
      const cycle: Record<RepeatMode, RepeatMode> = {
        off: 'all',
        all: 'one',
        one: 'off',
      };
      return { repeatMode: cycle[state.repeatMode] || 'off' };
    });
  },

  setRepeatMode: (mode: RepeatMode) => set({ repeatMode: mode }),

  appendAutoplayTracks: (newTracks: Track[]) => {
    if (!newTracks || newTracks.length === 0) return;

    set((state) => {
      const existingIds = new Set(state.queue.map(getTrackId));
      const taggedAutoplay = newTracks
        .filter((t) => {
          const id = getTrackId(t);
          return id && !existingIds.has(id);
        })
        .map((t) => ({ ...t, isAutoplay: true }));

      if (taggedAutoplay.length === 0) return state;

      return {
        queue: [...state.queue, ...taggedAutoplay],
        originalQueue: [...state.originalQueue, ...taggedAutoplay],
      };
    });
  },

  reorderQueue: (startIndex: number, endIndex: number) => {
    set((state) => {
      const result = Array.from(state.queue);
      const [removed] = result.splice(startIndex, 1);
      result.splice(endIndex, 0, removed);

      const currentTrackId = getTrackId(state.currentTrack);
      const newIndex = result.findIndex(
        (t) => getTrackId(t) === currentTrackId
      );

      return {
        queue: result,
        currentIndex: newIndex !== -1 ? newIndex : state.currentIndex,
      };
    });
  },

  setIsPlaying: (playing: boolean) => set({ isPlaying: playing }),
  setVolume: (volume: number) => set({ volume }),
  setCrossfadeDuration: (seconds: number) => {
    const val = Math.max(0, seconds);
    set({ crossfadeDuration: val });
    if (typeof window !== 'undefined' && ('__TAURI_INTERNALS__' in window || '__TAURI__' in window)) {
      import('@tauri-apps/api/core').then(({ invoke }) => {
        invoke('engine_set_crossfade_duration', { durationSecs: val }).catch(() => {});
      }).catch(() => {});
    }
  },
  toggleAutoplay: () =>
    set((state) => {
      const isNowEnabled = !state.isAutoplayEnabled;
      if (!isNowEnabled) {
        // Purge upcoming autoplay tracks if toggled off
        const newQueue = state.queue.filter((t, idx) => idx <= state.currentIndex || !t.isAutoplay);
        const newOriginalQueue = state.originalQueue.filter((t) => {
          if (getTrackId(t) === getTrackId(state.currentTrack)) return true;
          return !t.isAutoplay;
        });

        return { 
          isAutoplayEnabled: isNowEnabled,
          queue: newQueue,
          originalQueue: newOriginalQueue
        };
      }
      return { isAutoplayEnabled: isNowEnabled };
    }),
  setIsQueueOpen: (open: boolean) => set({ isQueueOpen: open }),
  toggleQueue: () => set((state) => ({ isQueueOpen: !state.isQueueOpen })),
  setIsInstantLaunch: (isInstant: boolean) => set({ isInstantLaunch: isInstant }),
  addWarmedTrackId: (id: string) =>
    set((state) => ({
      warmedTrackIds: state.warmedTrackIds.includes(id)
        ? state.warmedTrackIds
        : [...state.warmedTrackIds, id],
    })),
    }),
    {
      name: 'melo-player-storage',
      partialize: (state) => ({
        queue: state.queue,
        originalQueue: state.originalQueue,
        currentIndex: state.currentIndex,
        currentTrack: state.currentTrack,
        volume: state.volume,
        isShuffle: state.isShuffle,
        repeatMode: state.repeatMode,
        isAutoplayEnabled: state.isAutoplayEnabled,
        crossfadeDuration: state.crossfadeDuration,
        queueSource: state.queueSource,
      }),
    }
  )
);

// Background Autoplay Pre-fetcher
// Ensures that if Autoplay is enabled, we automatically populate upcoming Autoplay tracks immediately,
// rather than waiting for the queue to completely finish.
let isFetchingAutoplay = false;
let lastFetchedTrackId: string | null = null;
let prevAutoplayEnabled = true;

usePlayerStore.subscribe((state) => {
  // If toggled on just now, reset the tracker so it can re-attempt!
  if (state.isAutoplayEnabled && !prevAutoplayEnabled) {
    lastFetchedTrackId = null;
  }
  prevAutoplayEnabled = state.isAutoplayEnabled;

  if (state.isAutoplayEnabled && state.queue.length > 0 && !isFetchingAutoplay) {
    const upcomingAutoplayCount = state.queue
      .slice(state.currentIndex + 1)
      .filter((t) => t.isAutoplay).length;

    const lastTrack = state.queue[state.queue.length - 1];
    const trackId = getTrackId(lastTrack);
    
    // Fetch if we have NO upcoming autoplay tracks, AND we haven't already fetched for this tail track
    if (upcomingAutoplayCount === 0 && trackId && trackId !== lastFetchedTrackId) {
      isFetchingAutoplay = true;
      lastFetchedTrackId = trackId; // Mark as attempted
      
      import('@/lib/api').then(({ default: api }) => {
        api.get(`/recommendations/related?trackId=${encodeURIComponent(trackId)}`)
          .then((res) => {
            if (res.data && Array.isArray(res.data) && res.data.length > 0) {
              usePlayerStore.getState().appendAutoplayTracks(res.data);
            } else {
              throw new Error('Empty related tracks');
            }
          })
          .catch(() => {
            // Fallback: search for artist radio to continue autoplay
            const query = lastTrack.artist ? `${lastTrack.artist} radio` : lastTrack.title;
            return api.get(`/music/search?q=${encodeURIComponent(query)}`)
              .then((fallbackRes) => {
                if (fallbackRes.data?.data && Array.isArray(fallbackRes.data.data)) {
                  usePlayerStore.getState().appendAutoplayTracks(fallbackRes.data.data);
                }
              });
          })
          .catch(() => {})
          .finally(() => {
            isFetchingAutoplay = false;
          });
      });
    }
  }
});
