import { create } from 'zustand';
import { persist } from 'zustand/middleware';
import { getCachedArtwork, prefetchQueueArtwork } from '../lib/itunes';
import { filterRecommendedTracks } from '../lib/recommendationFilter';
import { recordFeedback, normalizeArtistKey } from '../lib/recEngine';
import { useListenTogetherStore } from './useListenTogetherStore';
import { listenTogetherRelay } from '../lib/listenTogetherRelay';
import type { TransitionMode } from '../lib/osmosisEngine';
import type { VerifiedAudioTelemetry } from '../lib/audioOutputPolicy';
import { useOfflineModeStore, isTrackLocallyPlayable } from './useOfflineModeStore';
import { useDownloadProgressStore } from './useDownloadProgressStore';
import { useLocalMusicStore } from './useLocalMusicStore';
import { getDownloadedTracksSnapshot } from '../hooks/useOfflineSync';
import { getNormalizedTitleKey, getPrimaryArtistKey } from '../lib/trackDeduplication';
import {
  computeWindowEnd,
  countMaterializedAhead,
  LOW_WATER,
  restoreOriginalQueueOrder,
  shuffleQueuePreservingUserQueue,
  shouldRefillWindow,
} from '../lib/queueWindow';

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
  language?: string;
  bpm?: number;
  genres?: string[];
  trackNumber?: number;
  releaseDate?: Date;
  genre?: string;
  explicit?: boolean;
  streamUrl?: string;
  audioUrl?: string;
  previewUrl?: string;
  isStreamable?: boolean;
  isAutoplay?: boolean; // Track origin: true for background autoplay recommendations, false/undefined for user queue
  isUserQueued?: boolean; // Manually queued via "Play Next" / "Add to Queue" (pinned during shuffle)
  queueOrigin?: 'context' | 'user' | 'autoplay';
  isLiveRadio?: boolean;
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
  if (track.title) {
    const cached = getCachedArtwork(track.title, track.artist);
    if (cached) return cached;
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
export type AudioProfile = 'studio_hd' | 'direct_320k';

export interface TrackAvailableSource {
  id: 'studio_hd' | 'direct_320k' | 'lossless_addon' | 'opensubsonic' | 'soundcloud' | 'bandcamp' | 'archive' | 'radio' | 'offline' | 'local' | 'local_flac';
  label: string;
  qualityTag: string;
  name?: string;
  quality?: string;
  url?: string;
  latencyMs?: number;
}

export interface ActiveStreamIdentity {
  trackId: string;
  sourceId: string;
  sourceLabel: string;
  qualityLabel?: string;
  switchGen: number;
}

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
  autoplaySessionId: number;
  isLoudnessNormalizationEnabled: boolean;
  isQueueOpen: boolean;
  isInstantLaunch: boolean;
  /** Inclusive last index of the bounded materialized queue window (WINDOW_AHEAD = 25). */
  queueWindowEnd: number;
  warmedTrackIds: string[];
  activeStreamSource: string | null;
  activeStreamIdentity: ActiveStreamIdentity | null;
  verifiedAudioTelemetry: VerifiedAudioTelemetry | null;
  availableSourcesForCurrentTrack: TrackAvailableSource[];
  preferredAudioProfile: AudioProfile;
  strictSourceMode: boolean;
  crossfadeDuration: number; // in seconds: 0 (off), 3, 5 (default), 7, 10
  transitionMode: TransitionMode;
  queueSource: QueueSource | null;
  vibeDirective: any | null;
  dominantColors: [string, string] | null; // Extracted from current track album art

  // Core Actions
  setActiveStreamSource: (source: string | null) => void;
  setActiveStreamIdentity: (identity: ActiveStreamIdentity | null) => void;
  setVerifiedAudioTelemetry: (telemetry: VerifiedAudioTelemetry | null) => void;
  lockActiveStreamSource: (trackId: string, sourceId: string, sourceLabel: string, qualityLabel?: string) => void;
  setAvailableSourcesForCurrentTrack: (sources: TrackAvailableSource[]) => void;
  setPreferredAudioProfile: (profile: AudioProfile) => void;
  setStrictSourceMode: (strict: boolean) => void;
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
  dismissTrackFromQueue: (track: Track) => void;
  clearQueue: () => void;
  toggleShuffle: () => void;
  advanceToPreloadedTrack: (nextTrack: Track) => void;
  toggleRepeatMode: () => void;
  setRepeatMode: (mode: RepeatMode) => void;
  appendAutoplayTracks: (tracks: Track[]) => void;
  replaceUpcomingAutoplayTracks: (tracks: Track[]) => void;
  setVibeDirective: (directive: any | null) => void;
  reorderQueue: (startIndex: number, endIndex: number) => void;
  setIsPlaying: (playing: boolean) => void;
  setVolume: (volume: number) => void;
  setCrossfadeDuration: (seconds: number) => void;
  setTransitionMode: (mode: TransitionMode) => void;
  cycleTransitionMode: () => TransitionMode;
  toggleAutoplay: () => void;
  toggleLoudnessNormalization: () => void;
  setLoudnessNormalization: (enabled: boolean) => void;
  setIsQueueOpen: (open: boolean) => void;
  toggleQueue: () => void;
  setIsInstantLaunch: (isInstant: boolean) => void;
  addWarmedTrackId: (id: string) => void;
  /** Refills the bounded 25-track window when materialized ahead items drop to <= LOW_WATER (12). */
  ensureQueueWindow: () => void;
  /** Re-shuffles context/autoplay tracks in place while user-queued tracks stay pinned. */
  reshuffleQueue: () => void;
}

export interface LastSessionSnapshot {
  currentTrack: Track | null;
  queue: Track[];
  currentIndex: number;
  currentTime: number;
  volume: number;
  shuffle: boolean;
  repeat: RepeatMode;
  crossfadeDuration: number;
}

export function saveLastSessionSnapshot(snapshot: Partial<LastSessionSnapshot>) {
  if (typeof window === 'undefined') return;
  try {
    const existingRaw = localStorage.getItem('melo_last_session');
    const existing = existingRaw ? JSON.parse(existingRaw) : {};
    const updated = { ...existing, ...snapshot };
    if (updated.queue && Array.isArray(updated.queue)) {
      updated.queue = updated.queue.slice(0, 100);
    }
    localStorage.setItem('melo_last_session', JSON.stringify(updated));
  } catch {}
}

export function loadLastSessionSnapshot(): LastSessionSnapshot | null {
  if (typeof window === 'undefined') return null;
  try {
    const raw = localStorage.getItem('melo_last_session');
    if (!raw) return null;
    return JSON.parse(raw);
  } catch {
    return null;
  }
}

const initialSavedSession = loadLastSessionSnapshot();
export const initialRestoredTime = initialSavedSession?.currentTime || 0;

export const usePlayerStore = create<PlayerState>()(
  persist(
    (set, get) => ({
      currentTrack: initialSavedSession?.currentTrack || null,
      queue: initialSavedSession?.queue || [],
      originalQueue: initialSavedSession?.queue || [],
      currentIndex: typeof initialSavedSession?.currentIndex === 'number' ? initialSavedSession.currentIndex : -1,
      isPlaying: false,
      volume: typeof initialSavedSession?.volume === 'number' ? initialSavedSession.volume : 1,
      isShuffle: Boolean(initialSavedSession?.shuffle),
      repeatMode: initialSavedSession?.repeat || 'off',
      isAutoplayEnabled: true,
      autoplaySessionId: 0,
      isLoudnessNormalizationEnabled: true,
      isQueueOpen: false,
      isInstantLaunch: false,
      queueWindowEnd: -1,
      warmedTrackIds: [],
      activeStreamSource: null,
      activeStreamIdentity: null,
      verifiedAudioTelemetry: null,
      availableSourcesForCurrentTrack: [],
      preferredAudioProfile: 'studio_hd',
      strictSourceMode: true,
      crossfadeDuration: typeof initialSavedSession?.crossfadeDuration === 'number' ? initialSavedSession.crossfadeDuration : 5,
      transitionMode:
        typeof initialSavedSession?.crossfadeDuration === 'number' &&
        initialSavedSession.crossfadeDuration === 0
          ? 'off'
          : 'osmosis',
  queueSource: null,
  vibeDirective: null,
  dominantColors: null,

  setActiveStreamSource: (source) => set({ activeStreamSource: source }),
  setActiveStreamIdentity: (identity) => set({
    activeStreamIdentity: identity,
    activeStreamSource: identity?.sourceLabel || null,
  }),
  setVerifiedAudioTelemetry: (verifiedAudioTelemetry) => set({ verifiedAudioTelemetry }),
  lockActiveStreamSource: (trackId, sourceId, sourceLabel, qualityLabel) => {
    const cur = get().activeStreamIdentity;
    const nextGen = (cur?.trackId === trackId ? cur.switchGen : 0) + 1;
    set({
      activeStreamIdentity: {
        trackId,
        sourceId,
        sourceLabel,
        qualityLabel,
        switchGen: nextGen,
      },
      activeStreamSource: sourceLabel,
    });
  },
  setAvailableSourcesForCurrentTrack: (sources) => set({ availableSourcesForCurrentTrack: sources }),
  setPreferredAudioProfile: (profile) => {
    set({ preferredAudioProfile: profile });
    if (typeof window !== 'undefined' && ('__TAURI_INTERNALS__' in window || '__TAURI__' in window)) {
      import('@tauri-apps/api/core').then(({ invoke }) => {
        invoke('db_set_setting', { key: 'preferred_audio_profile', value: profile }).catch(() => {});
      }).catch(() => {});
    }
  },
  setStrictSourceMode: (strict) => {
    set({ strictSourceMode: strict });
    if (typeof window !== 'undefined' && ('__TAURI_INTERNALS__' in window || '__TAURI__' in window)) {
      import('@tauri-apps/api/core').then(({ invoke }) => {
        invoke('db_set_setting', { key: 'strict_source_mode', value: strict ? 'true' : 'false' }).catch(() => {});
      }).catch(() => {});
    }
  },
  setDominantColors: (colors) => set({ dominantColors: colors }),
  setQueueSource: (source: QueueSource | null) => set({ queueSource: source }),

  setCurrentTrack: (track: Track, source?: QueueSource | null) => {
    const { queue, originalQueue } = get();
    const trackId = getTrackId(track);
    const existingIndex = queue.findIndex((t) => getTrackId(t) === trackId);

    const cleanTrack = { ...track, isAutoplay: false, isUserQueued: false, queueOrigin: 'context' as const };
    if (cleanTrack.audioUrl && cleanTrack.audioUrl.includes('googlevideo.com')) {
      delete cleanTrack.audioUrl;
    }
    if (cleanTrack.streamUrl && cleanTrack.streamUrl.includes('googlevideo.com')) {
      delete cleanTrack.streamUrl;
    }
    const resolvedArt = getTrackArt(cleanTrack);
    if (resolvedArt && !cleanTrack.albumArt) {
      cleanTrack.albumArt = resolvedArt;
    }
    const cachedArt = getCachedArtwork(cleanTrack.title, cleanTrack.artist);
    if (cachedArt && (!cleanTrack.albumArt || cleanTrack.albumArt.includes('ytimg.com'))) {
      cleanTrack.albumArt = cachedArt;
    }

    const resolvedSource =
      source !== undefined
        ? source
        : track.album
        ? { type: 'album' as const, name: track.album, id: track.albumId }
        : track.artist
        ? { type: 'artist' as const, name: `${track.artist} Radio` }
        : { type: 'custom' as const, name: track.title };

    const isNewTrack = getTrackId(get().currentTrack) !== trackId;
    const baseReset = isNewTrack
      ? {
          activeStreamIdentity: null,
          activeStreamSource: null,
          availableSourcesForCurrentTrack: [],
        }
      : {};

    const jamState = useListenTogetherStore.getState();
    if (jamState.isInRoom) {
      if (trackId) {
        jamState.recordJamPlayedTrack(trackId);
      }
      set({
        ...baseReset,
        currentTrack: cleanTrack,
        isPlaying: true,
        queueSource: resolvedSource,
      });
      saveLastSessionSnapshot({
        currentTrack: cleanTrack,
        currentTime: 0,
      });
      return;
    }

    if (existingIndex !== -1) {
      set({
        ...baseReset,
        currentTrack: cleanTrack,
        currentIndex: existingIndex,
        queueWindowEnd: computeWindowEnd(existingIndex, queue.length),
        isPlaying: true,
        queueSource: resolvedSource,
      });
    } else {
      // If queue is empty or song is not in queue, set it as current track at index 0
      const nextQueue = [cleanTrack, ...queue];
      set({
        ...baseReset,
        currentTrack: cleanTrack,
        queue: nextQueue,
        originalQueue: [cleanTrack, ...originalQueue],
        currentIndex: 0,
        queueWindowEnd: computeWindowEnd(0, nextQueue.length),
        isPlaying: true,
        queueSource: resolvedSource,
      });
    }

    saveLastSessionSnapshot({
      currentTrack: cleanTrack,
      currentTime: 0,
    });
  },

  setQueue: (tracks: Track[], startIndex = 0, source?: QueueSource | null) => {
    const validIndex = Math.max(0, Math.min(startIndex, tracks.length - 1));
    const cleanTracks = tracks.map((t) => {
      const art = getTrackArt(t);
      const sanitized = {
        ...t,
        isAutoplay: false,
        isUserQueued: false,
        queueOrigin: 'context' as const,
        ...(art && !t.albumArt ? { albumArt: art } : {}),
      };
      if (sanitized.audioUrl && sanitized.audioUrl.includes('googlevideo.com')) {
        delete sanitized.audioUrl;
      }
      if (sanitized.streamUrl && sanitized.streamUrl.includes('googlevideo.com')) {
        delete sanitized.streamUrl;
      }
      return sanitized;
    });
    const targetTrack = cleanTracks[validIndex] || null;
    if (targetTrack) {
      const art = getTrackArt(targetTrack);
      if (art && !targetTrack.albumArt) {
        targetTrack.albumArt = art;
      }
      const cachedArt = getCachedArtwork(targetTrack.title, targetTrack.artist);
      if (cachedArt && (!targetTrack.albumArt || targetTrack.albumArt.includes('ytimg.com'))) {
        targetTrack.albumArt = cachedArt;
      }
    }
    prefetchQueueArtwork(cleanTracks, validIndex, 5);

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
      queueWindowEnd: computeWindowEnd(validIndex, cleanTracks.length),
      currentTrack: targetTrack,
      isPlaying: true,
      isShuffle: false,
      queueSource: resolvedSource,
    });

    if (targetTrack) {
      saveLastSessionSnapshot({
        currentTrack: targetTrack,
        currentTime: 0,
      });
    }
  },

  playNext: (track?: Track) => {
    // 1. If called without args (e.g. from PlayerBar skip forward): Advance queue explicitly
    if (!track) {
      get().nextTrack();
      return;
    }

    // 2. If called with a track while in a Jam Room: route directly to shared Jam Queue (isolate personal queue)
    const jamState = useListenTogetherStore.getState();
    if (jamState.isInRoom) {
      listenTogetherRelay.playNextInJamQueue(track);
      return;
    }

    // 3. If called with a track: Insert immediately after currentTrack as "Play Next"
    const { queue, originalQueue, currentIndex, currentTrack } = get();
    const cleanTrack = { ...track, isAutoplay: false, isUserQueued: true, queueOrigin: 'user' as const };
    const queuedTrackId = getTrackId(cleanTrack);
    if (queuedTrackId) {
      recordFeedback({
        trackId: queuedTrackId,
        artistKey: normalizeArtistKey(cleanTrack.artist),
        title: cleanTrack.title || '',
        tags: cleanTrack.album ? [cleanTrack.album] : [],
        type: 'queue_add',
      });
    }

    if (queue.length === 0 || !currentTrack) {
      set({
        queue: [cleanTrack],
        originalQueue: [cleanTrack],
        currentIndex: 0,
        queueWindowEnd: 0,
        currentTrack: cleanTrack,
        isPlaying: true,
      });
      return;
    }

    const newQueue = [...queue];
    const newOriginal = [...originalQueue];

    // Splice immediately after currentIndex (pinned right after current track)
    const insertIndex = currentIndex + 1;
    newQueue.splice(insertIndex, 0, cleanTrack);
    newOriginal.splice(insertIndex, 0, cleanTrack);

    set({
      queue: newQueue,
      originalQueue: newOriginal,
      queueWindowEnd: Math.max(get().queueWindowEnd, computeWindowEnd(currentIndex, newQueue.length)),
    });
    // Play Next replaces the standby deck immediately so Osmosis crossfades into this track.
    if (typeof window !== 'undefined') {
      window.dispatchEvent(new CustomEvent('melo_standby_invalidate', { detail: { reason: 'play_next', trackId: queuedTrackId } }));
    }
  },

  addToQueue: (track: Track) => {
    const jamState = useListenTogetherStore.getState();
    if (jamState.isInRoom) {
      listenTogetherRelay.addToJamQueue(track);
      return;
    }

    const { queue, originalQueue, currentIndex, currentTrack } = get();
    const cleanTrack = { ...track, isAutoplay: false, isUserQueued: true, queueOrigin: 'user' as const };
    const queuedTrackId = getTrackId(cleanTrack);
    if (queuedTrackId) {
      recordFeedback({
        trackId: queuedTrackId,
        artistKey: normalizeArtistKey(cleanTrack.artist),
        title: cleanTrack.title || '',
        tags: cleanTrack.album ? [cleanTrack.album] : [],
        type: 'queue_add',
      });
    }

    if (queue.length === 0 || !currentTrack) {
      set({
        queue: [cleanTrack],
        originalQueue: [cleanTrack],
        currentIndex: 0,
        queueWindowEnd: 0,
        currentTrack: cleanTrack,
        isPlaying: true,
      });
      return;
    }

    const newQueue = [...queue];
    const newOriginal = [...originalQueue];

    // Insert after current and after any pinned user-queued tracks, before autoplay/context tail
    let insertAt = currentIndex + 1;
    while (insertAt < newQueue.length && newQueue[insertAt]?.isUserQueued) insertAt++;
    newQueue.splice(insertAt, 0, cleanTrack);
    let originalAt = Math.min(insertAt, newOriginal.length);
    while (originalAt < newOriginal.length && newOriginal[originalAt]?.isUserQueued) originalAt++;
    newOriginal.splice(originalAt, 0, cleanTrack);

    set({
      queue: newQueue,
      originalQueue: newOriginal,
      queueWindowEnd: Math.max(get().queueWindowEnd, computeWindowEnd(currentIndex, newQueue.length)),
    });
  },

  advanceToPreloadedTrack: (nextTrack: Track) => {
    if (useListenTogetherStore.getState().isInRoom) {
      return;
    }
    const { queue, currentIndex } = get();
    const trackId = getTrackId(nextTrack);
    let nextIndex = queue.findIndex((t, idx) => idx > currentIndex && getTrackId(t) === trackId);
    if (nextIndex === -1) {
      nextIndex = queue.findIndex((t) => getTrackId(t) === trackId);
    }
    if (nextIndex === -1) {
      nextIndex = currentIndex + 1 < queue.length ? currentIndex + 1 : 0;
    }
    const cleanTrack = { ...nextTrack };
    const art = getTrackArt(cleanTrack);
    if (art && !cleanTrack.albumArt) {
      cleanTrack.albumArt = art;
    }
    const cachedArt = getCachedArtwork(cleanTrack.title, cleanTrack.artist);
    if (cachedArt && (!cleanTrack.albumArt || cleanTrack.albumArt.includes('ytimg.com'))) {
      cleanTrack.albumArt = cachedArt;
    }
    prefetchQueueArtwork(queue, nextIndex, 4);
    set({
      currentIndex: nextIndex,
      currentTrack: cleanTrack,
      queueWindowEnd: Math.max(get().queueWindowEnd, computeWindowEnd(nextIndex, queue.length)),
      isPlaying: true,
    });
  },

  nextTrack: () => {
    const jamState = useListenTogetherStore.getState();
    if (jamState.isInRoom) {
      const canControlRoom =
        jamState.isHost || jamState.allowGuestControl || jamState.controlMode === 'shared';
      if (!canControlRoom) {
        return;
      }
      if (jamState.jamQueue.length > 0) {
        listenTogetherRelay.playFromJamQueue(0);
        return;
      }
      if (jamState.jamAutoplay) {
        void listenTogetherRelay.triggerSmartJamAutoplay(jamState.currentTrack || get().currentTrack);
        return;
      }
      set({ isPlaying: false });
      return;
    }

    const { queue, currentIndex, isAutoplayEnabled, currentTrack, appendAutoplayTracks, repeatMode } = get();
    const isOffline = useOfflineModeStore.getState().effectiveOfflineMode;

    if (isOffline && queue.length > 0) {
      const localOpts = {
        downloadedIds: getDownloadedTracksSnapshot(),
        downloadedFlacs: useDownloadProgressStore.getState().downloadedFlacs,
        localTrackIds: new Set(
          useLocalMusicStore.getState().tracks.map((t) => getTrackId(t)).filter(Boolean)
        ),
      };

      let chosenIdx = -1;
      for (let i = currentIndex + 1; i < queue.length; i++) {
        if (isTrackLocallyPlayable(queue[i], localOpts)) {
          chosenIdx = i;
          break;
        }
      }
      const canLoop = repeatMode === 'all' || get().queueSource?.type === 'favorites' || get().queueSource?.type === 'playlist';
      if (chosenIdx === -1 && canLoop) {
        for (let i = 0; i <= Math.min(currentIndex, queue.length - 1); i++) {
          if (isTrackLocallyPlayable(queue[i], localOpts)) {
            chosenIdx = i;
            break;
          }
        }
      }

      if (chosenIdx >= 0) {
        const chosenTrack = { ...queue[chosenIdx] };
        set({
          currentIndex: chosenIdx,
          currentTrack: chosenTrack,
          queueWindowEnd: computeWindowEnd(chosenIdx, queue.length),
          isPlaying: true,
          verifiedAudioTelemetry: null,
        });
      } else {
        // Offline anti-break: pause cleanly instead of hanging on remote retries
        set({ isPlaying: false });
      }
      return;
    }

    if (currentIndex < queue.length - 1) {
      const nextIndex = currentIndex + 1;
      const nextTrack = { ...queue[nextIndex] };
      const art = getTrackArt(nextTrack);
      if (art && !nextTrack.albumArt) {
        nextTrack.albumArt = art;
      }
      const cachedArt = getCachedArtwork(nextTrack.title, nextTrack.artist);
      if (cachedArt && (!nextTrack.albumArt || nextTrack.albumArt.includes('ytimg.com'))) {
        nextTrack.albumArt = cachedArt;
      }
      prefetchQueueArtwork(queue, nextIndex, 4);
      set({
        currentIndex: nextIndex,
        currentTrack: nextTrack,
        queueWindowEnd: Math.max(get().queueWindowEnd, computeWindowEnd(nextIndex, queue.length)),
        isPlaying: true,
      });
    } else if ((repeatMode === 'all' || get().queueSource?.type === 'favorites' || get().queueSource?.type === 'playlist') && queue.length > 0) {
      // Loop back to beginning of queue when repeat 'all' is enabled OR when listening to playlist/favorites
      const firstTrack = { ...queue[0] };
      const art = getTrackArt(firstTrack);
      if (art && !firstTrack.albumArt) {
        firstTrack.albumArt = art;
      }
      const cachedArt = getCachedArtwork(firstTrack.title, firstTrack.artist);
      if (cachedArt && (!firstTrack.albumArt || firstTrack.albumArt.includes('ytimg.com'))) {
        firstTrack.albumArt = cachedArt;
      }
      set({
        currentIndex: 0,
        currentTrack: firstTrack,
        queueWindowEnd: computeWindowEnd(0, queue.length),
        isPlaying: true,
      });
    } else if (isAutoplayEnabled && currentTrack) {
      // Urgent fallback: queue reached end with autoplay active, fetch related songs immediately
      const trackId = getTrackId(currentTrack);
      const seedArtist = currentTrack.artist || currentTrack.title || 'Trending Music';
      
      const applyTracks = (newTracks: Track[]) => {
        const clean = filterRecommendedTracks(newTracks, {
          maxPerArtist: 4,
          maxPerArtwork: 1,
          requireCleanRadio: true,
        });
        if (!clean || clean.length === 0) return;
        appendAutoplayTracks(clean);
        const updatedQueue = get().queue;
        const nextIdx = currentIndex + 1;
        if (updatedQueue[nextIdx]) {
          set({
            currentIndex: nextIdx,
            currentTrack: updatedQueue[nextIdx],
            queueWindowEnd: Math.max(get().queueWindowEnd, computeWindowEnd(nextIdx, updatedQueue.length)),
            isPlaying: true,
          });
        }
      };

      if (trackId) {
        import('../lib/providers/YtMusicProvider').then(async ({ YtMusicProvider }) => {
          try {
            const related = await YtMusicProvider.getUpNext(currentTrack, 25);
            if (related && related.length > 0) {
              applyTracks(related);
              return;
            }
          } catch {}

          import('../lib/api').then(({ default: api }) => {
            api.get(`/recommendations/related?trackId=${encodeURIComponent(trackId)}`)
              .then((res) => {
                if (res.data && Array.isArray(res.data) && res.data.length > 0) {
                  applyTracks(res.data);
                } else {
                  throw new Error('Empty related tracks');
                }
              })
              .catch(async () => {
                // Direct decentralized artist hits fallback
                try {
                  const { DirectMusicProvider } = await import('../lib/providers/DirectMusicProvider');
                  const directTracks = await DirectMusicProvider.searchSongs(`${seedArtist} Hits`, 15);
                  applyTracks(directTracks);
                } catch {}
              });
          });
        });
      }
    }
  },

  prevTrack: () => {
    const { queue, currentIndex } = get();
    const isOffline = useOfflineModeStore.getState().effectiveOfflineMode;
    if (currentIndex > 0) {
      let prevIndex = currentIndex - 1;
      if (isOffline) {
        const localOpts = {
          downloadedIds: getDownloadedTracksSnapshot(),
          downloadedFlacs: useDownloadProgressStore.getState().downloadedFlacs,
          localTrackIds: new Set(
            useLocalMusicStore.getState().tracks.map((t) => getTrackId(t)).filter(Boolean)
          ),
        };
        prevIndex = -1;
        for (let i = currentIndex - 1; i >= 0; i--) {
          if (isTrackLocallyPlayable(queue[i], localOpts)) {
            prevIndex = i;
            break;
          }
        }
        if (prevIndex < 0) {
          set({ isPlaying: false });
          return;
        }
      }
      const prevTrack = queue[prevIndex];
      set({
        currentIndex: prevIndex,
        currentTrack: prevTrack,
        queueWindowEnd: computeWindowEnd(prevIndex, queue.length),
        isPlaying: true,
        verifiedAudioTelemetry: null,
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
        queueWindowEnd: computeWindowEnd(index, queue.length),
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

    const resolvedIndex = newQueue.length === 0 ? -1 : newCurrentIndex;
    set({
      queue: newQueue,
      originalQueue: newOriginal,
      currentIndex: resolvedIndex,
      currentTrack: newCurrentTrack,
      queueWindowEnd: computeWindowEnd(Math.max(0, resolvedIndex), newQueue.length),
    });
  },

  dismissTrackFromQueue: (track: Track) => {
    const { queue, originalQueue, currentIndex, currentTrack, isAutoplayEnabled } = get();
    const targetId = getTrackId(track);
    if (!targetId) return;

    const isMatch = (t: Track | null | undefined) => {
      if (!t) return false;
      const tid = getTrackId(t);
      return tid === targetId || (t.providerTrackId && track.providerTrackId && t.providerTrackId === track.providerTrackId);
    };

    const wasCurrent = isMatch(currentTrack);
    const filteredQueue: Track[] = [];
    let adjustedCurrentIndex = -1;

    queue.forEach((item, idx) => {
      // Keep non-matching tracks; remove upcoming/past matches, and if current matches only remove after advancing or clearing
      if (!isMatch(item) || (idx === currentIndex && wasCurrent)) {
        if (idx === currentIndex) {
          adjustedCurrentIndex = filteredQueue.length;
        }
        filteredQueue.push(item);
      }
    });

    const filteredOriginal = originalQueue.filter((t) => !isMatch(t));

    if (!wasCurrent) {
      set({
        queue: filteredQueue,
        originalQueue: filteredOriginal,
        currentIndex: filteredQueue.length === 0 ? -1 : adjustedCurrentIndex,
      });
      return;
    }

    // Current track itself was marked Not Interested: remove it too and advance cleanly
    const remaining = filteredQueue.filter((_, idx) => idx !== adjustedCurrentIndex);
    if (remaining.length > adjustedCurrentIndex && adjustedCurrentIndex >= 0) {
      set({
        queue: remaining,
        originalQueue: filteredOriginal,
        currentIndex: adjustedCurrentIndex,
        currentTrack: remaining[adjustedCurrentIndex],
        isPlaying: true,
      });
    } else if (remaining.length > 0) {
      const nextIdx = Math.max(0, Math.min(adjustedCurrentIndex - 1, remaining.length - 1));
      set({
        queue: remaining,
        originalQueue: filteredOriginal,
        currentIndex: nextIdx,
        currentTrack: remaining[nextIdx],
        isPlaying: true,
      });
    } else if (!isAutoplayEnabled) {
      set({
        queue: [],
        originalQueue: [],
        currentIndex: -1,
        currentTrack: null,
        isPlaying: false,
      });
    } else {
      // Autoplay will fetch a non-dismissed next track via nextTrack()
      set({
        queue: filteredQueue,
        originalQueue: filteredOriginal,
        currentIndex: adjustedCurrentIndex,
      });
      get().nextTrack();
    }
  },

  clearQueue: () => {
    const { currentTrack } = get();
    set({
      queue: currentTrack ? [currentTrack] : [],
      originalQueue: currentTrack ? [currentTrack] : [],
      currentIndex: currentTrack ? 0 : -1,
      queueWindowEnd: currentTrack ? 0 : -1,
    });
  },

  toggleShuffle: () => {
    const { isShuffle, queue, originalQueue, currentTrack, currentIndex } = get();
    if (!currentTrack || queue.length === 0) return;

    if (isShuffle) {
      // Turn OFF shuffle: restore original context order without dropping remaining user-queued tracks
      const restored = restoreOriginalQueueOrder(originalQueue, currentTrack);
      set({
        isShuffle: false,
        queue: restored.queue,
        currentIndex: restored.currentIndex,
        currentTrack: restored.queue[restored.currentIndex] || currentTrack,
        queueWindowEnd: computeWindowEnd(restored.currentIndex, restored.queue.length),
      });
    } else {
      // Turn ON shuffle: context/autoplay tracks shuffle in place; user-queued tracks stay pinned after current
      const active = currentIndex >= 0 && currentIndex < queue.length ? queue[currentIndex] : currentTrack;
      const nextQueue = shuffleQueuePreservingUserQueue(queue, currentIndex, currentTrack);
      set({
        isShuffle: true,
        queue: nextQueue,
        currentIndex: 0,
        currentTrack: active,
        queueWindowEnd: computeWindowEnd(0, nextQueue.length),
      });
    }
  },

  reshuffleQueue: () => {
    const { isShuffle, queue, currentTrack, currentIndex } = get();
    if (!currentTrack || queue.length === 0) return;
    if (!isShuffle) {
      get().toggleShuffle();
      return;
    }
    const active = currentIndex >= 0 && currentIndex < queue.length ? queue[currentIndex] : currentTrack;
    const nextQueue = shuffleQueuePreservingUserQueue(queue, currentIndex, currentTrack);
    set({
      queue: nextQueue,
      currentIndex: 0,
      currentTrack: active,
      queueWindowEnd: computeWindowEnd(0, nextQueue.length),
    });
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
      const existingIds = new Set(state.queue.map(getTrackId).filter(Boolean));
      const existingKeys = new Set(
        state.queue
          .map((t) => `${getNormalizedTitleKey(t.title || '')}::${getPrimaryArtistKey(t.artist || '')}`)
          .filter((k) => !k.startsWith('::'))
      );
      const taggedAutoplay = newTracks
        .filter((t) => {
          const id = getTrackId(t);
          if (!id || existingIds.has(id)) return false;
          const key = `${getNormalizedTitleKey(t.title || '')}::${getPrimaryArtistKey(t.artist || '')}`;
          if (key !== '::' && existingKeys.has(key)) return false;
          existingIds.add(id);
          if (key !== '::') existingKeys.add(key);
          return true;
        })
        .map((t) => ({ ...t, isAutoplay: true, isUserQueued: false, queueOrigin: 'autoplay' as const }));

      if (taggedAutoplay.length === 0) return state;

      const nextQueue = [...state.queue, ...taggedAutoplay];
      const nextOriginal = [...state.originalQueue, ...taggedAutoplay];
      const shouldExtend =
        state.currentIndex >= 0 &&
        countMaterializedAhead(state.currentIndex, state.queue.length, state.queueWindowEnd) <= LOW_WATER;
      return {
        queue: nextQueue,
        originalQueue: nextOriginal,
        queueWindowEnd: shouldExtend
          ? computeWindowEnd(state.currentIndex, nextQueue.length)
          : state.queueWindowEnd,
      };
    });
  },

  replaceUpcomingAutoplayTracks: (newTracks: Track[]) => {
    set((state) => {
      const headEnd = state.currentIndex >= 0 ? state.currentIndex + 1 : 0;
      const head = state.queue.slice(0, headEnd);
      const manualUpcoming = state.queue.slice(headEnd).filter((t) => !t.isAutoplay);
      const keepIds = new Set([...head, ...manualUpcoming].map(getTrackId).filter(Boolean));
      const freshAuto = (newTracks || [])
        .filter((t) => {
          const id = getTrackId(t);
          if (!id || keepIds.has(id)) return false;
          keepIds.add(id);
          return true;
        })
        .map((t) => ({ ...t, isAutoplay: true }));
      const nextQueue = [...head, ...manualUpcoming, ...freshAuto];
      return {
        queue: nextQueue,
        originalQueue: nextQueue,
        autoplaySessionId: (state.autoplaySessionId || 0) + 1,
        queueWindowEnd: computeWindowEnd(Math.max(0, state.currentIndex), nextQueue.length),
      };
    });
  },

  setVibeDirective: (directive: any | null) => set({ vibeDirective: directive }),

  reorderQueue: (startIndex: number, endIndex: number) => {
    set((state) => {
      const result = Array.from(state.queue);
      const [removed] = result.splice(startIndex, 1);
      result.splice(endIndex, 0, removed);

      const currentTrackId = getTrackId(state.currentTrack);
      const newIndex = result.findIndex(
        (t) => getTrackId(t) === currentTrackId
      );

      let nextOriginal = state.originalQueue;
      if (!state.isShuffle) {
        const copy = [...state.originalQueue];
        const [removedOriginal] = copy.splice(startIndex, 1);
        if (removedOriginal) {
          copy.splice(endIndex, 0, removedOriginal);
          nextOriginal = copy;
        }
      }

      return {
        queue: result,
        originalQueue: nextOriginal,
        currentIndex: newIndex !== -1 ? newIndex : state.currentIndex,
        queueWindowEnd: Math.max(state.queueWindowEnd, computeWindowEnd(Math.max(0, newIndex !== -1 ? newIndex : state.currentIndex), result.length)),
      };
    });
  },

  setIsPlaying: (playing: boolean) => set({ isPlaying: playing }),
  setVolume: (volume: number) => set({ volume }),
  setCrossfadeDuration: (seconds: number) => {
    const val = Math.max(0, seconds);
    set((state) => ({
      crossfadeDuration: val,
      transitionMode: val === 0 ? 'off' : state.transitionMode === 'off' ? 'osmosis' : state.transitionMode,
    }));
    if (typeof window !== 'undefined' && ('__TAURI_INTERNALS__' in window || '__TAURI__' in window)) {
      import('@tauri-apps/api/core').then(({ invoke }) => {
        invoke('engine_set_crossfade_duration', { durationSecs: val }).catch(() => {});
      }).catch(() => {});
    }
  },
  setTransitionMode: (mode: TransitionMode) => {
    set((state) => {
      const nextDuration = mode === 'off' ? 0 : state.crossfadeDuration > 0 ? state.crossfadeDuration : 5;
      return { transitionMode: mode, crossfadeDuration: nextDuration };
    });
  },
  cycleTransitionMode: () => {
    const order: TransitionMode[] = ['solstice', 'osmosis', 'timed', 'off'];
    const cur = get().transitionMode;
    const next = order[(order.indexOf(cur) + 1) % order.length];
    get().setTransitionMode(next);
    return next;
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
      // Purge upcoming autoplay tracks to guarantee fresh shuffled selection on toggle
      const newQueue = state.queue.filter((t, idx) => idx <= state.currentIndex || !t.isAutoplay);
      const newOriginalQueue = state.originalQueue.filter((t) => {
        if (getTrackId(t) === getTrackId(state.currentTrack)) return true;
        return !t.isAutoplay;
      });

      return { 
        isAutoplayEnabled: isNowEnabled,
        autoplaySessionId: (state.autoplaySessionId || 0) + 1,
        queue: newQueue,
        originalQueue: newOriginalQueue,
      };
    }),
  toggleLoudnessNormalization: () =>
    set((state) => {
      const next = !state.isLoudnessNormalizationEnabled;
      try {
        if (typeof window !== 'undefined') {
          localStorage.setItem('melo_loudness_normalization', String(next));
        }
      } catch {}
      return { isLoudnessNormalizationEnabled: next };
    }),
  setLoudnessNormalization: (enabled: boolean) =>
    set(() => {
      try {
        if (typeof window !== 'undefined') {
          localStorage.setItem('melo_loudness_normalization', String(enabled));
        }
      } catch {}
      return { isLoudnessNormalizationEnabled: enabled };
    }),
  ensureQueueWindow: () =>
    set((state) => {
      const { queue, currentIndex, queueWindowEnd } = state;
      if (queue.length === 0 || currentIndex < 0) return state;
      if (shouldRefillWindow(currentIndex, queue.length, queueWindowEnd)) {
        return { queueWindowEnd: computeWindowEnd(currentIndex, queue.length) };
      }
      if (queueWindowEnd < currentIndex) {
        return { queueWindowEnd: computeWindowEnd(currentIndex, queue.length) };
      }
      return state;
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
        isLoudnessNormalizationEnabled: state.isLoudnessNormalizationEnabled,
        crossfadeDuration: state.crossfadeDuration,
        queueSource: state.queueSource,
        preferredAudioProfile: state.preferredAudioProfile,
        strictSourceMode: state.strictSourceMode,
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
      
      import('../lib/providers/YtMusicProvider').then(async ({ YtMusicProvider }) => {
        try {
          const related = filterRecommendedTracks(await YtMusicProvider.getUpNext(lastTrack, 25), {
            maxPerArtist: 4,
            maxPerArtwork: 1,
          });
          if (related && related.length > 0) {
            usePlayerStore.getState().appendAutoplayTracks(related);
            isFetchingAutoplay = false;
            return;
          }
        } catch {}

        import('../lib/api').then(({ default: api }) => {
          api.get(`/recommendations/related?trackId=${encodeURIComponent(trackId)}`)
            .then((res) => {
              const filtered =
                res.data && Array.isArray(res.data)
                  ? filterRecommendedTracks(res.data, { maxPerArtist: 4, maxPerArtwork: 1 })
                  : [];
              if (filtered.length > 0) {
                usePlayerStore.getState().appendAutoplayTracks(filtered);
              } else {
                throw new Error('Empty related tracks');
              }
            })
            .catch(async () => {
              // Direct standalone fallback: artist catalog (NO literal "radio" keyword)
              const query = lastTrack.artist || lastTrack.title || 'Trending Music';
              try {
                const { DirectMusicProvider } = await import('../lib/providers/DirectMusicProvider');
                const tracks = filterRecommendedTracks(
                  await DirectMusicProvider.searchSongs(query, 15),
                  { maxPerArtist: 4, maxPerArtwork: 1 }
                );
                if (tracks.length > 0) {
                  usePlayerStore.getState().appendAutoplayTracks(tracks);
                }
              } catch {}
            })
            .catch(() => {})
            .finally(() => {
              isFetchingAutoplay = false;
            });
        }).catch(() => {
          isFetchingAutoplay = false;
        });
      }).catch(() => {
        isFetchingAutoplay = false;
      });
    }
  }
});

// Restore Strict Source Mode and Audio Profile from SQLite database on app launch
if (typeof window !== 'undefined' && ('__TAURI_INTERNALS__' in window || '__TAURI__' in window)) {
  import('@tauri-apps/api/core').then(({ invoke }) => {
    invoke<string | null>('db_get_setting', { key: 'strict_source_mode' }).then((val) => {
      if (val !== null) {
        usePlayerStore.setState({ strictSourceMode: val !== 'false' });
      }
    }).catch(() => {});
    invoke<string | null>('db_get_setting', { key: 'preferred_audio_profile' }).then((val) => {
      if (val && ['studio_hd', 'direct_320k'].includes(val)) {
        usePlayerStore.setState({ preferredAudioProfile: val as any });
      } else if (val === 'lossless_flac') {
        usePlayerStore.setState({ preferredAudioProfile: 'studio_hd' });
        invoke('db_save_setting', { key: 'preferred_audio_profile', value: 'studio_hd' }).catch(() => {});
      }
    }).catch(() => {});
  }).catch(() => {});
}
