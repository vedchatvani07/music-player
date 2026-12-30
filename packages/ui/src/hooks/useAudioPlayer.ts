import { useState, useEffect, useRef, useCallback } from 'react';
import { usePlayerStore, Track, getTrackId, saveLastSessionSnapshot, initialRestoredTime } from '../store/usePlayerStore';
import { useEqualizerStore, EQ_FREQUENCIES } from '../store/useEqualizerStore';
import { useSleepTimerStore } from '../store/useSleepTimerStore';
import { getOfflineAudioBlobUrl } from './useOfflineSync';
import { isPreviewAudioUrl } from '../lib/trackDeduplication';
import { YoutubeStreamProvider } from '../lib/providers/YoutubeStreamProvider';
import { purgeCorruptedAudioCache, evictCachedAudio } from '../lib/audioCache';
import api from '../lib/api';
import { create } from 'zustand';
import { useListenTogetherStore } from '../store/useListenTogetherStore';
import { listenTogetherRelay } from '../lib/listenTogetherRelay';
import { isApplyingRemoteSync } from './useListenTogetherSync';
import { useUIStore } from '../store/useUIStore';
import { analyzeOsmosisTransition } from '../lib/osmosisEngine';
import {
  recordFeedback,
  recordSessionTrack,
  recordSessionTransition,
  normalizeArtistKey,
} from '../lib/recEngine';
import {
  recordLocalPlayTelemetry,
  inferPlayOriginSource,
} from '../lib/hardcoreStatsEngine';
import {
  normalizeExternalAddonBaseUrl,
  resolveExternalLosslessStream,
  prefetchExternalLosslessStream,
  isLosslessAllowedByOutputPolicy,
} from '../lib/externalLosslessAddon';
import {
  useDownloadProgressStore,
  matchLocalFlacEntry,
} from '../store/useDownloadProgressStore';
import {
  ConsecutiveFailureBreaker,
  PLAYBACK_INTERRUPTED_MESSAGE,
  networkTransportRegistry,
  isRecoverableMediaStatus,
} from '../lib/playbackResilience';
import { useOfflineModeStore } from '../store/useOfflineModeStore';
import { useOpenSubsonicStore } from '../store/useOpenSubsonicStore';
import { resolveOpenSubsonicStreamUrl } from '../lib/opensubsonic';
import {
  inspectVerifiedAudioTelemetry,
} from '../lib/audioOutputPolicy';
import { mintContentPoToken } from '../lib/poTokenClient';
import { useSolsticeStore, type SolsticePlanResponse } from '../store/useSolsticeStore';
import {
  evaluateSolsticeGuardrailSync,
  getCachedSystemPowerState,
  solsticeRequiresNetworkBytes,
} from '../lib/solsticeGuardrails';
import {
  registerSleepTimerAudioHooks,
  shouldSuppressTransitionForSleep,
} from '../store/useSleepTimerStore';

// ── Persistent Dual-Audio Nodes & Web Audio Engine ────────────────────────
let audioA: HTMLAudioElement | null = null;
let audioB: HTMLAudioElement | null = null;
let currentActive: 'A' | 'B' = 'A';
const activeDeckRef = { current: 'A' as 'A' | 'B' };
const lastSeekAtRef = { current: 0 };
const crossfadeTriggeredForTrackIdRef = { current: null as string | null };
const playbackGenRef = { current: 0 };

let audioCtx: AudioContext | null = null;
let gainA: GainNode | null = null;
let gainB: GainNode | null = null;
let sourceA: MediaElementAudioSourceNode | null = null;
let sourceB: MediaElementAudioSourceNode | null = null;

// ── 10-Band Graphic EQ, Bass Booster, and Analyser Node Architecture ─────
let eqInputGain: GainNode | null = null;
let eqFilters: BiquadFilterNode[] = [];
let bassBoostFilter: BiquadFilterNode | null = null;
let preampGain: GainNode | null = null;
let loudnessCompressor: DynamicsCompressorNode | null = null;
let loudnessMakeupGain: GainNode | null = null;
let masterAnalyser: AnalyserNode | null = null;
let masterOutputGain: GainNode | null = null;
let equalizerSubscribed = false;
let loudnessSubscribed = false;

let currentLoadedTrackId: string | null = null;
let activeLoadingTrackId: string | null = null;
let warmedUpTrackId: string | null = null;
let lastEnginePrimedTrackId: string | null = null;
let standbyPrimedTrackId: string | null = null;
let standbyPrimedTimestamp = 0;
let loggedTrackId: string | null = null;
let isCrossfading = false;
let isStartingCrossfade = false;
let isAdvancingViaCrossfade = false;
let crossfadeTimeout: any = null;
let crossfadeVolumeInterval: any = null;
let lastTransitionTimestamp = 0;
let isChangingTrack = false;
let currentFetchSequenceId = 0;
let activeStreamRequestId = 0;
let crossfadeRaf: number | null = null;
let preloadedNext: { trackId: string; url: string; track: Track } | null = null;
let isPreloadingNext = false;
let skipNextFetchForTrackId: string | null = null;
let playbackStallTimer: any = null;
let delayedPostPlayTimer: any = null;

export function cancelDelayedPostPlayTasks() {
  if (delayedPostPlayTimer) {
    clearTimeout(delayedPostPlayTimer);
    delayedPostPlayTimer = null;
  }
}

export function forceSyncRemotePlaybackPause(snapTimeSec?: number) {
  cancelDelayedPostPlayTasks();
  try {
    if (audioA) audioA.pause();
  } catch {}
  try {
    if (audioB) audioB.pause();
  } catch {}
  const active = currentActive === 'A' ? audioA : audioB;
  if (
    active &&
    typeof snapTimeSec === 'number' &&
    Number.isFinite(snapTimeSec) &&
    snapTimeSec >= 0
  ) {
    try {
      active.currentTime = snapTimeSec;
    } catch {}
    useAudioStateStore.setState({ currentTime: snapTimeSec });
  }
  usePlayerStore.getState().setIsPlaying(false);
}

export function meloLog(tag: string, detail: any) {
  try {
    const isDev = Boolean((import.meta as any)?.env?.DEV);
    const isTauri = typeof window !== 'undefined' && Boolean((window as any).__TAURI_INTERNALS__ || (window as any).__TAURI__);
    if (!isDev && !isTauri) return;
    const text = typeof detail === 'string' ? detail : JSON.stringify(detail);
    const line = `[${tag}] ${text}`;
    if (isTauri) {
      import('@tauri-apps/api/core').then(({ invoke }) => {
        invoke('append_debug_log', { msg: line }).catch(() => {});
      }).catch(() => {});
    }
  } catch {}
}

const recoveryAttemptMap = new Map<string, number>();
const melostreamRecoveryAttemptMap = new Map<string, number>();
let lastSessionSaveTime = 0;

let activePlayFeedback: {
  trackId: string;
  artistKey: string;
  title: string;
  tags: string[];
  maxTimeSec: number;
  durationSec: number;
  completed: boolean;
} | null = null;

function initActivePlayFeedback(track: Track | null) {
  if (!track) {
    activePlayFeedback = null;
    return;
  }
  const trackId = getTrackId(track);
  if (!trackId) {
    activePlayFeedback = null;
    return;
  }
  activePlayFeedback = {
    trackId,
    artistKey: normalizeArtistKey(track.artist),
    title: track.title || '',
    tags: track.album ? [track.album] : [],
    maxTimeSec: 0,
    durationSec: Number(track.duration) || 0,
    completed: false,
  };
}

function markActivePlayCompleted(track: Track | null) {
  if (!track) return;
  const trackId = getTrackId(track);
  if (!trackId) return;
  if (!activePlayFeedback || activePlayFeedback.trackId !== trackId) {
    initActivePlayFeedback(track);
  }
  if (activePlayFeedback && !activePlayFeedback.completed) {
    activePlayFeedback.completed = true;
    recordFeedback({
      trackId: activePlayFeedback.trackId,
      artistKey: activePlayFeedback.artistKey,
      title: activePlayFeedback.title,
      tags: activePlayFeedback.tags,
      type: 'complete',
    });
    recordSessionTrack({
      id: activePlayFeedback.trackId,
      title: track.title || activePlayFeedback.title,
      artist: track.artist || '',
      album: track.album,
      duration: Number(track.duration) || activePlayFeedback.durationSec || undefined,
      bpm: track.bpm,
      genres: track.genres,
      skipped: false,
    });
  }
}

function maybeSaveSessionSnapshot(force = false) {
  const now = Date.now();
  if (!force && now - lastSessionSaveTime < 5000) return;
  lastSessionSaveTime = now;

  try {
    const player = usePlayerStore.getState();
    const active = getActiveAudio();
    const curTime = active ? active.currentTime : (useAudioStateStore.getState().currentTime || 0);
    if (!player.currentTrack) return;

    saveLastSessionSnapshot({
      currentTrack: player.currentTrack,
      queue: player.queue.slice(0, 100),
      currentIndex: player.currentIndex,
      currentTime: curTime || 0,
      volume: player.volume,
      shuffle: player.isShuffle,
      repeat: player.repeatMode,
      crossfadeDuration: player.crossfadeDuration,
    });
  } catch {}
}

async function attemptMidTrackRecovery(track: Track, resumeTime: number, deck: HTMLAudioElement): Promise<boolean> {
  const trackId = getTrackId(track);
  if (!trackId) return false;
  const attempts = recoveryAttemptMap.get(trackId) || 0;
  if (attempts >= 1) {
    return false; // max 1 automatic recovery per track
  }
  recoveryAttemptMap.set(trackId, attempts + 1);

  console.warn(`[AudioPlayer] Seamless mid-track recovery triggered for "${track.title}" at ${resumeTime.toFixed(1)}s`);
  try {
    const { YoutubeStreamProvider } = await import('../lib/providers/YoutubeStreamProvider');
    YoutubeStreamProvider.invalidateCachedStream(track);
    const result = await YoutubeStreamProvider.getStreamForTrack(track, { forceRefresh: true });
    const freshUrl = result?.streamUrl;
    if (freshUrl && deck) {
      if (currentLoadedTrackId !== trackId || getTrackId(usePlayerStore.getState().currentTrack) !== trackId) {
        return false;
      }
      setAudioSrc(deck, freshUrl);
      deck.load();

      const onRecoveredMetadata = () => {
        deck.removeEventListener('loadedmetadata', onRecoveredMetadata);
        try {
          if (resumeTime > 0) {
            deck.currentTime = resumeTime;
          }
        } catch {}
        if (usePlayerStore.getState().isPlaying) {
          deck.play().catch(() => {});
        }
      };
      deck.addEventListener('loadedmetadata', onRecoveredMetadata, { once: true });
      return true;
    }
  } catch (err) {
    console.warn('[AudioPlayer] Mid-track auto-recovery failed:', err);
  }
  return false;
}

function clearPlaybackStallTimer() {
  if (playbackStallTimer) {
    clearTimeout(playbackStallTimer);
    playbackStallTimer = null;
  }
}

function startPlaybackStallWatchdog(track: Track | null) {
  clearPlaybackStallTimer();
  if (!track) return;
  const activeSnapshot = getActiveAudio();
  const initialPos = activeSnapshot?.currentTime || 0;
  const delayMs = initialPos > 0 ? 4000 : 6000;
  playbackStallTimer = setTimeout(() => {
    playbackStallTimer = null;
    const active = getActiveAudio();
    const isPlaying = usePlayerStore.getState().isPlaying;
    if (!active || !isPlaying) return;

    if (active.readyState < 3) {
      const curTime = active.currentTime || 0;
      if (curTime > 0.5) {
        attemptMidTrackRecovery(track, curTime, active);
        return;
      }

      if (curTime === 0) {
        console.warn('[AudioPlayer] Audio element stalled with readyState < 3.');
        if (!(active as any).__stallRetried) {
          (active as any).__stallRetried = true;
          console.warn('[AudioPlayer] Retrying track resolution with fresh stream URL...');
          import('../lib/providers/YoutubeStreamProvider').then(({ YoutubeStreamProvider }) => {
            YoutubeStreamProvider.invalidateCachedStream(track);
            fetchAndPlayStream({ ...track, streamUrl: undefined, audioUrl: undefined });
          }).catch(() => {});
        } else {
          console.warn('[AudioPlayer] Audio still stalled after retry. Stopping spinner and updating UI.');
          (active as any).__stallRetried = false;
          useAudioStateStore.setState({ isLoading: false });
          usePlayerStore.getState().setIsPlaying(false);
          import('sonner').then(({ toast }) => {
            toast.error(`Playback stalled for "${track.title || 'song'}". Tap play to retry.`);
          }).catch(() => {});
        }
      }
    }
  }, delayMs);
}

function isJamFollowerLocked(): boolean {
  const jam = useListenTogetherStore.getState();
  return jam.isInRoom && !jam.isHost && !jam.allowGuestControl && jam.controlMode !== 'shared';
}

async function checkAndPreloadNextTrack() {
  if (isPreloadingNext || isCrossfading) return;
  if (useListenTogetherStore.getState().isInRoom) return;
  const { queue, currentIndex, repeatMode, queueSource, isAutoplayEnabled, currentTrack, appendAutoplayTracks } = usePlayerStore.getState();
  if (!currentTrack) return;

  const isQueueLoopable = repeatMode === 'all' || queueSource?.type === 'favorites' || queueSource?.type === 'playlist';
  let nextTrack = queue[currentIndex + 1] || (isQueueLoopable && queue.length > 0 ? queue[0] : null);

  // Self-Track Guard: Never prime the currently playing track onto the standby deck
  if (!nextTrack || nextTrack.id === currentTrack.id || getTrackId(nextTrack) === getTrackId(currentTrack)) {
    return;
  }

  // If at the end of queue and Autoplay is enabled, fetch next autoplay recommendation proactively!
  if (!nextTrack && isAutoplayEnabled && currentIndex >= queue.length - 1) {
    isPreloadingNext = true;
    try {
      const { YtMusicProvider } = await import('../lib/providers/YtMusicProvider');
      const related = await YtMusicProvider.getUpNext(currentTrack, 10);
      if (related && related.length > 0) {
        appendAutoplayTracks(related);
        const updatedQueue = usePlayerStore.getState().queue;
        nextTrack = updatedQueue[currentIndex + 1] || null;
      }
    } catch {}
    isPreloadingNext = false;
  }

  if (!nextTrack || nextTrack.id === currentTrack.id || getTrackId(nextTrack) === getTrackId(currentTrack)) return;
  const nextTrackId = getTrackId(nextTrack);
  if (!nextTrackId || preloadedNext?.trackId === nextTrackId) return;

  const standby = getStandbyAudio();
  if (!standby) return;

  isPreloadingNext = true;
  try {
    const nextUrl = await resolveStreamUrl(nextTrack);
    if (nextUrl && !nextUrl.includes('localhost:3001')) {
      if (standby.src !== nextUrl && !standby.src.endsWith(nextUrl)) {
        setAudioSrc(standby, nextUrl);
        standby.volume = 0;
        standby.preload = 'auto';
        standby.load();
      }
      preloadedNext = {
        trackId: nextTrackId,
        url: nextUrl,
        track: nextTrack,
      };
      standbyPrimedTrackId = nextTrackId;
      standbyPrimedTimestamp = Date.now();
      console.log('[AudioPlayer] Pre-buffered next track on standby deck:', nextTrack.title);
    }
  } catch (e) {
    console.warn('[AudioPlayer] Failed to pre-buffer next track:', e);
  } finally {
    isPreloadingNext = false;
  }
}
let listenersAttached = false;
let consecutiveErrorSkips = 0;
let lastErrorSkipTime = 0;
const playbackFailureBreaker = new ConsecutiveFailureBreaker();
const resolveInFlight = new Map<string, Promise<string | null>>();

function showPlaybackInterruptedRetryBanner() {
  import('sonner').then(({ toast }) => {
    toast.error(PLAYBACK_INTERRUPTED_MESSAGE, {
      duration: 12000,
      action: {
        label: 'Retry',
          onClick: () => {
          playbackFailureBreaker.reset();
          networkTransportRegistry.resetNetworkTransport();
          const st = usePlayerStore.getState();
          st.setIsPlaying(true);
          if (st.currentTrack) fetchAndPlayStream(st.currentTrack);
        },
      },
    });
  }).catch(() => {});
}

// ── Shared Audio Progress Store (Singleton across all hook consumers) ─────
interface AudioState {
  currentTime: number;
  duration: number;
  isLoading: boolean;
  setAudioState: (partial: Partial<{ currentTime: number; duration: number; isLoading: boolean }>) => void;
}

export const useAudioStateStore = create<AudioState>((set) => ({
  currentTime: initialRestoredTime || 0,
  duration: 0,
  isLoading: false,
  setAudioState: (partial) => set((state) => ({ ...state, ...partial })),
}));

function getActiveAudio() {
  return currentActive === 'A' ? audioA : audioB;
}

function getStandbyAudio() {
  return currentActive === 'A' ? audioB : audioA;
}

export function getAudioDuration(): number {
  const active = getActiveAudio();
  if (active && isFinite(active.duration) && active.duration > 0) {
    return active.duration;
  }
  const storeDur = useAudioStateStore.getState().duration;
  if (storeDur && isFinite(storeDur) && storeDur > 0) {
    return storeDur;
  }
  const trackDur = usePlayerStore.getState().currentTrack?.duration;
  if (trackDur && isFinite(trackDur) && trackDur > 0) {
    return trackDur;
  }
  return 0;
}

export function getCurrentAudioTime(): number {
  const currentTrack = usePlayerStore.getState().currentTrack;
  const currentTrackId = currentTrack ? getTrackId(currentTrack) : null;

  // If player store switched tracks and audio engine hasn't caught up yet, return 0 to avoid showing old track's progress
  if (currentTrackId && currentLoadedTrackId !== currentTrackId && !isCrossfading) {
    return 0;
  }

  const active = getActiveAudio();
  if (!active || !isFinite(active.currentTime) || active.currentTime < 0) {
    return 0;
  }

  const cur = active.currentTime;
  const dur = getAudioDuration();
  // Prevent displaying old track's timestamp if it overshoots the current song's duration during transition
  if (dur > 0 && cur > dur + 1) {
    return 0;
  }
  return dur > 0 ? Math.min(cur, dur) : cur;
}

const melostreamUrlCache = new Map<string, string>();
const inFlightProxyPromises = new Map<string, Promise<string | null>>();

export async function ensurePlayableTauriUrl(url: string | null | undefined): Promise<string | null> {
  if (!url) return null;
  const isTauri = typeof window !== 'undefined' && Boolean((window as any).__TAURI_INTERNALS__ || (window as any).__TAURI__);
  if (!isTauri) return url;
  if (
    url.startsWith('http://127.0.0.1') ||
    url.startsWith('http://localhost') ||
    url.startsWith('http://melostream.localhost') ||
    url.startsWith('https://melostream.localhost') ||
    url.startsWith('asset:') ||
    url.startsWith('blob:')
  ) {
    return url;
  }
  if (melostreamUrlCache.has(url)) {
    return melostreamUrlCache.get(url)!;
  }
  if (inFlightProxyPromises.has(url)) {
    return inFlightProxyPromises.get(url)!;
  }
  if (url.startsWith('http://') || url.startsWith('https://')) {
    const promise = (async () => {
      try {
        const { invoke } = await import('@tauri-apps/api/core');
        const proxied = await invoke<string>('proxy_audio_url', { url });
        if (proxied) {
          melostreamUrlCache.set(url, proxied);
          return proxied;
        }
      } catch (e) {
        console.warn('[AudioPlayer] Failed to proxy external audio url through melostream:', e);
      } finally {
        inFlightProxyPromises.delete(url);
      }
      return url;
    })();
    inFlightProxyPromises.set(url, promise);
    return promise;
  }
  return url;
}

// ── Multi-Source Stream Resolution Helpers ─────────────────────────────────
export async function tryResolveYoutube(cleanTrack: Track, timeoutMs = 3500): Promise<string | null> {
  if (useOfflineModeStore.getState().effectiveOfflineMode) return null;
  const isTauri = typeof window !== 'undefined' && Boolean((window as any).__TAURI_INTERNALS__ || (window as any).__TAURI__);
  const policy = usePlayerStore.getState().preferredAudioProfile || 'studio_hd';
  if (isTauri) {
    try {
      const { invoke } = await import('@tauri-apps/api/core');
      const rawPid = String(cleanTrack.providerTrackId || '');
      const rawId = String(cleanTrack.id || '');
      const candidateYt = (rawPid.startsWith('yt-') ? rawPid.slice(3) : rawPid) || (rawId.startsWith('yt-') ? rawId.slice(3) : rawId);
      const isNonYoutubeProvider =
        cleanTrack.provider === 'itunes' ||
        cleanTrack.provider === 'jiosaavn' ||
        cleanTrack.provider === 'deezer' ||
        cleanTrack.provider === 'opensubsonic' ||
        rawId.startsWith('itunes-') ||
        rawPid.startsWith('itunes-') ||
        rawId.startsWith('jio-') ||
        rawId.startsWith('os:') ||
        rawId.startsWith('deezer-') ||
        rawId.startsWith('dz-');
      const hasValidYtVideoId =
        !isNonYoutubeProvider &&
        !/^\d+$/.test(candidateYt) &&
        /^[a-zA-Z0-9_-]{11}$/.test(candidateYt);
      const cleanTitle = (cleanTrack.title || '').replace(/\s*\(From\s+[^)]+\)/i, '').replace(/\s*\[[^\]]*\]/g, '').trim();
      const primaryArtist = (cleanTrack.artist || '').split(/[,&/]/)[0].trim();
      if (hasValidYtVideoId) {
        void mintContentPoToken(candidateYt).catch(() => {});
      }
      const q = hasValidYtVideoId
        ? candidateYt
        : cleanTitle
          ? `ytsearch1:${cleanTitle} ${primaryArtist} official audio`.trim()
          : null;
      if (q) {
        const ytdlpResPromise = invoke<any>('resolve_ytdlp_stream', {
          idOrUrl: q,
          qualityPolicy: policy,
        });
        const ytdlpRes = await Promise.race([
          ytdlpResPromise,
          new Promise<null>((r) => setTimeout(() => r(null), timeoutMs)),
        ]);
        const rawUrl = typeof ytdlpRes === 'string' ? ytdlpRes : ytdlpRes?.url;
        if (rawUrl && typeof rawUrl === 'string' && !isPreviewAudioUrl(rawUrl)) {
          return await ensurePlayableTauriUrl(rawUrl);
        }
      }
    } catch (e) {
      console.warn('[AudioPlayer] tryResolveYoutube desktop error:', e);
    }
  }

  // Web or fallback
  try {
    const { YoutubeStreamProvider } = await import('../lib/providers/YoutubeStreamProvider');
    const ytPromise = YoutubeStreamProvider.getStreamForTrack(cleanTrack);
    const resolved = await Promise.race([
      ytPromise,
      new Promise<null>((r) => setTimeout(() => r(null), timeoutMs)),
    ]);
    if (resolved?.streamUrl && !resolved.streamUrl.includes('localhost:3001')) {
      return await ensurePlayableTauriUrl(resolved.streamUrl);
    }
  } catch (e) {
    console.warn('[AudioPlayer] tryResolveYoutube provider error:', e);
  }
  return null;
}

export async function tryResolveJioSaavn(cleanTrack: Track, timeoutMs = 3000): Promise<string | null> {
  if (useOfflineModeStore.getState().effectiveOfflineMode) return null;
  try {
    const { DirectMusicProvider } = await import('../lib/providers/DirectMusicProvider');
    const directUrl = await Promise.race([
      DirectMusicProvider.resolveDirectAudioUrl(cleanTrack),
      new Promise<null>((r) => setTimeout(() => r(null), timeoutMs)),
    ]);
    if (directUrl && !isPreviewAudioUrl(directUrl) && !directUrl.includes('googlevideo.com')) {
      return await ensurePlayableTauriUrl(directUrl);
    }
  } catch (e) {
    console.warn('[AudioPlayer] tryResolveJioSaavn error:', e);
  }
  return null;
}

const sourceProbeCache = new Map<string, any[]>();

function syncLosslessOptionInSources(sources: any[]) {
  const { losslessAddons, externalLosslessUrl, externalLosslessQuality, losslessOutputPolicy } =
    useUIStore.getState();
  const hasAnyEnabledAddon =
    (Array.isArray(losslessAddons) &&
      losslessAddons.some((a) => a.enabled && normalizeExternalAddonBaseUrl(a.url))) ||
    Boolean(normalizeExternalAddonBaseUrl(externalLosslessUrl));
  const idx = sources.findIndex((s) => s.id === 'lossless_addon');
  if (
    hasAnyEnabledAddon &&
    losslessOutputPolicy !== 'off' &&
    !useOfflineModeStore.getState().effectiveOfflineMode
  ) {
    const entry = {
      id: 'lossless_addon',
      name: 'Lossless Server',
      quality: externalLosslessQuality === 'LOSSLESS' ? 'Lossless • FLAC' : 'High • 320 kbps',
      isAvailable: true,
      latencyMs: 180,
    };
    if (idx >= 0) sources[idx] = entry;
    else sources.push(entry);
  } else if (idx >= 0) {
    sources.splice(idx, 1);
  }
}

export async function probeAvailableSources(track: Track): Promise<any[]> {
  const trackId = getTrackId(track);
  if (!trackId) return [];
  const isOffline = useOfflineModeStore.getState().effectiveOfflineMode;
  if (!isOffline && sourceProbeCache.has(trackId)) {
    const cached = [...sourceProbeCache.get(trackId)!];
    syncLosslessOptionInSources(cached);
    sourceProbeCache.set(trackId, cached);
    usePlayerStore.getState().setAvailableSourcesForCurrentTrack(cached);
    return cached;
  }

  // If live radio station, only Radio source is available
  if ((track as any).isLiveRadio || track.provider === 'radio') {
    const radioSource: any[] = [{
      id: 'radio',
      label: 'Live Radio',
      qualityTag: 'Live Broadcast',
      name: 'Live Radio',
      quality: 'Live Broadcast',
      latencyMs: 10,
    }];
    sourceProbeCache.set(trackId, radioSource);
    usePlayerStore.getState().setAvailableSourcesForCurrentTrack(radioSource as any);
    return radioSource;
  }

  const sources: any[] = [];
  const isTauri = typeof window !== 'undefined' && Boolean((window as any).__TAURI_INTERNALS__ || (window as any).__TAURI__);

  if (isOffline) {
    // Offline Mode: probe ONLY local disk & offline vault sources, zero remote network requests
    if (isTauri) {
      try {
        const flacState = useDownloadProgressStore.getState();
        const entries = flacState.flacIndexLoaded
          ? flacState.downloadedFlacs
          : await flacState.refreshFlacIndex();
        const matchedFlac = matchLocalFlacEntry(track, entries);
        if (matchedFlac?.local_path) {
          sources.push({
            id: 'local_flac',
            name: 'Local FLAC',
            quality: 'Lossless • Disk',
            isAvailable: true,
            latencyMs: 2,
          });
        }
        const { invoke } = await import('@tauri-apps/api/core');
        const rawId = track.id || track.providerTrackId || '';
        const cleanId = track.providerTrackId || (rawId.startsWith('yt-') ? rawId.slice(3) : rawId);
        const diskPath = await invoke<string | null>('get_cached_audio_path', { trackId: cleanId });
        if (diskPath) {
          sources.push({
            id: 'offline',
            name: 'Saved Offline',
            quality: 'Device Storage',
            isAvailable: true,
            latencyMs: 5,
          });
        }
      } catch {}
    }
    usePlayerStore.getState().setAvailableSourcesForCurrentTrack(sources);
    return sources;
  }

  // 1. OpenSubsonic (when track originates from personal OpenSubsonic server)
  const osCreds = useOpenSubsonicStore.getState().getCredentials();
  if (osCreds && (track.provider === 'opensubsonic' || trackId.startsWith('os:'))) {
    sources.push({
      id: 'opensubsonic',
      name: 'OpenSubsonic',
      quality: 'Personal Server',
      isAvailable: true,
      latencyMs: 80,
    });
  }

  // 2. YouTube Studio HD
  sources.push({
    id: 'studio_hd',
    name: 'YouTube Music',
    quality: 'High Definition',
    isAvailable: true,
    latencyMs: 320,
  });

  // Non-blocking parallel probes with 2.5s cap
  try {
    const probePromise = (async () => {
      const tasks: Promise<void>[] = [];

      // Check JioSaavn 320k availability
      tasks.push((async () => {
        try {
          const { DirectMusicProvider } = await import('../lib/providers/DirectMusicProvider');
          const url = await DirectMusicProvider.resolveDirectAudioUrl(track);
          if (url) {
            sources.push({
              id: 'direct_320k',
              name: 'JioSaavn Direct',
              quality: 'Direct 320 kbps',
              isAvailable: true,
              latencyMs: 220,
            });
          }
        } catch {}
      })());

      // Check Offline / Local Disk Cache
      if (isTauri) {
        tasks.push((async () => {
          try {
            const flacState = useDownloadProgressStore.getState();
            const entries = flacState.flacIndexLoaded
              ? flacState.downloadedFlacs
              : await flacState.refreshFlacIndex();
            const matchedFlac = matchLocalFlacEntry(track, entries);
            if (matchedFlac?.local_path) {
              sources.unshift({
                id: 'local_flac',
                name: 'Local FLAC',
                quality: 'Lossless • Disk',
                isAvailable: true,
                latencyMs: 2,
              });
            }
          } catch {}
          try {
            const { invoke } = await import('@tauri-apps/api/core');
            const rawId = track.id || track.providerTrackId || '';
            const cleanId = track.providerTrackId || (rawId.startsWith('yt-') ? rawId.slice(3) : rawId);
            const diskPath = await invoke<string | null>('get_cached_audio_path', { trackId: cleanId });
            if (diskPath) {
              sources.unshift({
                id: 'offline',
                name: 'Saved Offline',
                quality: 'Device Storage',
                isAvailable: true,
                latencyMs: 5,
              });
            }
          } catch {}
        })());
      }

      // Check SoundCloud
      if (isTauri) {
        tasks.push((async () => {
          try {
            const { invoke } = await import('@tauri-apps/api/core');
            const res = await invoke<{ url: string; qualityTag: string } | null>('resolve_soundcloud_stream', {
              title: track.title,
              artist: track.artist || '',
            });
            if (res && res.url) {
              sources.push({
                id: 'soundcloud',
                name: 'SoundCloud',
                quality: res.qualityTag || 'HQ Stream',
                isAvailable: true,
                latencyMs: 400,
              });
            }
          } catch {}
        })());
      }

      // Check Bandcamp
      if (isTauri) {
        tasks.push((async () => {
          try {
            const { invoke } = await import('@tauri-apps/api/core');
            const res = await invoke<{ url: string; qualityTag: string } | null>('resolve_bandcamp_stream', {
              title: track.title,
              artist: track.artist || '',
            });
            if (res && res.url) {
              sources.push({
                id: 'bandcamp',
                name: 'Bandcamp',
                quality: res.qualityTag || '128 kbps MP3',
                isAvailable: true,
                latencyMs: 450,
              });
            }
          } catch {}
        })());
      }

      // Check Internet Archive
      if (isTauri) {
        tasks.push((async () => {
          try {
            const { invoke } = await import('@tauri-apps/api/core');
            const res = await invoke<{ url: string; qualityTag: string } | null>('resolve_archive_stream', {
              title: track.title,
              artist: track.artist || '',
            });
            if (res && res.url) {
              sources.push({
                id: 'archive',
                name: 'Internet Archive',
                quality: res.qualityTag || 'Archive Audio',
                isAvailable: true,
                latencyMs: 500,
              });
            }
          } catch {}
        })());
      }

      await Promise.allSettled(tasks);
    })();

    await Promise.race([
      probePromise,
      new Promise<void>((r) => setTimeout(r, 2500)),
    ]);
  } catch {}

  syncLosslessOptionInSources(sources);
  sourceProbeCache.set(trackId, sources);
  usePlayerStore.getState().setAvailableSourcesForCurrentTrack(sources);
  return sources;
}

export async function switchCurrentTrackSource(sourceId: string): Promise<boolean> {
  const currentTrack = usePlayerStore.getState().currentTrack;
  if (!currentTrack) return false;
  const active = getActiveAudio();
  if (!active) return false;

  const curTime = active.currentTime || 0;
  const wasPlaying = usePlayerStore.getState().isPlaying;
  const { toast } = await import('sonner');
  const toastId = toast.loading(`Switching audio stream...`);

  let newUrl: string | null = null;
  let label = 'YouTube Music';

  const currentTrackId = getTrackId(currentTrack) || currentTrack.id || '';

  try {
    if (sourceId === 'opensubsonic') {
      const creds = useOpenSubsonicStore.getState().getCredentials();
      if (creds && (currentTrack.provider === 'opensubsonic' || currentTrackId.startsWith('os:'))) {
        const preferRaw = await isLosslessAllowedByOutputPolicy();
        newUrl = await resolveOpenSubsonicStreamUrl(creds, currentTrackId, { preferRaw });
      }
      label = 'OpenSubsonic';
      losslessAddonSelected = false;
    } else if (sourceId === 'lossless_addon') {
      const hit = await resolveExternalLosslessStream(currentTrack, undefined, {
        ignoreOutputGate: true,
      });
      newUrl = hit?.streamUrl || null;
      if (newUrl && currentTrackId) {
        rawExternalLosslessUrls.set(currentTrackId, newUrl);
      }
      label = hit?.label || 'Lossless Server';
      losslessAddonSelected = Boolean(newUrl);
      if (losslessAddonSelected) {
        const ps = usePlayerStore.getState();
        const nextTr = ps.queue[ps.currentIndex + 1];
        if (nextTr) {
          prefetchExternalLosslessStream(nextTr);
        }
      }
    } else {
      losslessAddonSelected = false;
      if (sourceId === 'local_flac') {
        const isTauri = typeof window !== 'undefined' && Boolean((window as any).__TAURI_INTERNALS__ || (window as any).__TAURI__);
        if (isTauri) {
          const { convertFileSrc } = await import('@tauri-apps/api/core');
          const flacState = useDownloadProgressStore.getState();
          const entries = flacState.flacIndexLoaded
            ? flacState.downloadedFlacs
            : await flacState.refreshFlacIndex();
          const matchedFlac = matchLocalFlacEntry(currentTrack, entries);
          if (matchedFlac?.local_path) {
            newUrl = convertFileSrc(matchedFlac.local_path);
          }
        }
        label = 'Local FLAC';
      } else if (sourceId === 'offline') {
        const isTauri = typeof window !== 'undefined' && Boolean((window as any).__TAURI_INTERNALS__ || (window as any).__TAURI__);
        if (isTauri) {
          const { invoke, convertFileSrc } = await import('@tauri-apps/api/core');
          const rawId = currentTrack.id || currentTrack.providerTrackId || '';
          const cleanId = currentTrack.providerTrackId || (rawId.startsWith('yt-') ? rawId.slice(3) : rawId);
          const diskPath = await invoke<string | null>('get_cached_audio_path', { trackId: cleanId });
          if (diskPath) newUrl = convertFileSrc(diskPath);
        }
        label = 'Saved Offline';
      } else if (sourceId === 'direct_320k') {
        const { DirectMusicProvider } = await import('../lib/providers/DirectMusicProvider');
        newUrl = await DirectMusicProvider.resolveDirectAudioUrl(currentTrack);
        label = 'JioSaavn 320k';
      } else if (sourceId === 'soundcloud') {
        const { invoke } = await import('@tauri-apps/api/core');
        const res = await invoke<{ url: string } | null>('resolve_soundcloud_stream', {
          title: currentTrack.title,
          artist: currentTrack.artist || '',
        });
        newUrl = res?.url || null;
        label = 'SoundCloud';
      } else if (sourceId === 'bandcamp') {
        const { invoke } = await import('@tauri-apps/api/core');
        const res = await invoke<{ url: string } | null>('resolve_bandcamp_stream', {
          title: currentTrack.title,
          artist: currentTrack.artist || '',
        });
        newUrl = res?.url || null;
        label = 'Bandcamp';
      } else if (sourceId === 'archive') {
        const { invoke } = await import('@tauri-apps/api/core');
        const res = await invoke<{ url: string } | null>('resolve_archive_stream', {
          title: currentTrack.title,
          artist: currentTrack.artist || '',
        });
        newUrl = res?.url || null;
        label = 'Internet Archive';
      } else {
        // studio_hd (default YouTube InnerTube)
        newUrl = await tryResolveYoutube(currentTrack, 4000);
        label = 'YouTube Music';
      }
    }

    if (!newUrl) {
      toast.error(`Source unavailable for this song`, { id: toastId });
      return false;
    }

    const playable = await ensurePlayableTauriUrl(newUrl);
    if (!playable) {
      toast.error(`Failed to connect to audio source`, { id: toastId });
      return false;
    }

    // Seamless mid-track swap onto active deck at current timestamp
    setAudioSrc(active, playable);
    active.load();

    const onMetadata = () => {
      active.removeEventListener('loadedmetadata', onMetadata);
      try {
        if (curTime > 0) active.currentTime = curTime;
      } catch {}
      if (wasPlaying) {
        active.play().catch(() => {});
      }
    };
    active.addEventListener('loadedmetadata', onMetadata, { once: true });

    usePlayerStore.getState().lockActiveStreamSource(currentTrackId, sourceId, label);
    void verifyCurrentTrackTelemetry(currentTrack, playable, sourceId, newUrl);
    toast.success(`Switched audio to ${label} at ${curTime.toFixed(0)}s`, { id: toastId });
    return true;
  } catch (err: any) {
    toast.error(`Failed to switch source: ${err?.message || err}`, { id: toastId });
    return false;
  }
}

function syncActiveStreamSourceIfCurrent(
  track: Track,
  sourceId: string,
  sourceLabel: string,
  qualityLabel?: string
) {
  const currentTr = usePlayerStore.getState().currentTrack;
  const currentTrackId = currentTr ? getTrackId(currentTr) : null;
  const trackId = getTrackId(track);
  if (!trackId || !currentTrackId || trackId !== currentTrackId) {
    // Standby or background preload track: DO NOT mutate active source!
    return;
  }
  const identity = usePlayerStore.getState().activeStreamIdentity;
  // If user locked a manual selection on this track (switchGen > 0), preserve it!
  if (identity && identity.trackId === trackId && identity.switchGen > 0) {
    return;
  }
  usePlayerStore.getState().setActiveStreamIdentity({
    trackId,
    sourceId,
    sourceLabel,
    qualityLabel,
    switchGen: 0,
  });
}

async function verifyCurrentTrackTelemetry(
  track: Track,
  playableUrl: string,
  sourceId?: string,
  rawInspectUrl?: string
): Promise<void> {
  const trackId = getTrackId(track);
  if (!trackId) return;
  const activeIdentity = usePlayerStore.getState().activeStreamIdentity;
  const effSourceId =
    sourceId ||
    (activeIdentity?.trackId === trackId ? activeIdentity.sourceId : undefined) ||
    'studio_hd';

  const telemetry = await inspectVerifiedAudioTelemetry(playableUrl, {
    durationSec: track.duration,
    sourceId: effSourceId,
    contextSampleRate: audioCtx?.sampleRate,
    rawInspectUrl: rawInspectUrl || playableUrl,
  });

  const latest = usePlayerStore.getState().currentTrack;
  if (!latest || getTrackId(latest) !== trackId) return;
  usePlayerStore.getState().setVerifiedAudioTelemetry(telemetry);
}

function getStreamQualityPolicyKey(track: Track): string {
  const ui = useUIStore.getState();
  const ps = usePlayerStore.getState();
  const isOffline = useOfflineModeStore.getState().effectiveOfflineMode;
  return `${ps.preferredAudioProfile || 'studio_hd'}:${ui.losslessOutputPolicy || 'auto'}:${
    ui.externalLosslessQuality || 'HIGH'
  }:${losslessAddonSelected ? 'addon' : 'std'}:${isOffline ? 'off' : 'on'}`;
}

async function resolveStreamUrl(track: Track): Promise<string | null> {
  const trackId = getTrackId(track);
  if (!trackId) return null;
  const coalesceKey = `${trackId}::${getStreamQualityPolicyKey(track)}`;
  const existing = resolveInFlight.get(coalesceKey);
  if (existing) return existing;
  const task = resolveStreamUrlUncached(track).finally(() => {
    resolveInFlight.delete(coalesceKey);
  });
  resolveInFlight.set(coalesceKey, task);
  return task;
}

async function resolveStreamUrlUncached(track: Track): Promise<string | null> {
  const trackId = getTrackId(track);
  if (!trackId) return null;

  const t0 = performance.now();
  let offlineMs = 0;
  let jiosaavnMs = 0;
  let ytdlpMs = 0;

  // Sanitize any transient or expired googlevideo URLs so stale tokens never leak into resolvers
  const cleanTrack = { ...track };
  if (cleanTrack.audioUrl && cleanTrack.audioUrl.includes('googlevideo.com')) {
    cleanTrack.audioUrl = undefined;
  }
  if (cleanTrack.streamUrl && cleanTrack.streamUrl.includes('googlevideo.com')) {
    cleanTrack.streamUrl = undefined;
  }

  // 0. Only trust local blob URLs directly attached to the track (avoid expired CDN tokens)
  if (cleanTrack.streamUrl && cleanTrack.streamUrl.startsWith('blob:')) {
    syncActiveStreamSourceIfCurrent(cleanTrack, 'local', 'Local');
    return cleanTrack.streamUrl;
  }

  // 0.05. Downloaded Local FLAC Files (0ms disk playback via convertFileSrc - Priority #1)
  const currentManualIdentity = usePlayerStore.getState().activeStreamIdentity;
  const userPinnedAnotherSource = Boolean(
    currentManualIdentity &&
      currentManualIdentity.trackId === trackId &&
      currentManualIdentity.switchGen > 0 &&
      currentManualIdentity.sourceId !== 'local_flac'
  );

  if (
    !userPinnedAnotherSource &&
    typeof window !== 'undefined' &&
    Boolean((window as any).__TAURI_INTERNALS__ || (window as any).__TAURI__)
  ) {
    try {
      let flacPath =
        (cleanTrack.provider === 'local_flac' || (cleanTrack as any).isLocalFlac)
          ? ((cleanTrack as any).localPath || cleanTrack.audioUrl || cleanTrack.streamUrl)
          : undefined;

      if (!flacPath) {
        const flacState = useDownloadProgressStore.getState();
        const entries = flacState.flacIndexLoaded
          ? flacState.downloadedFlacs
          : await Promise.race([
              flacState.refreshFlacIndex(),
              new Promise<any[]>((r) => setTimeout(() => r([]), 350)),
            ]);
        const matchedFlac = matchLocalFlacEntry(cleanTrack, entries);
        flacPath = matchedFlac?.local_path;
      }

      if (flacPath) {
        const { convertFileSrc } = await import('@tauri-apps/api/core');
        const assetUrl = convertFileSrc(flacPath);
        syncActiveStreamSourceIfCurrent(cleanTrack, 'local_flac', 'Local FLAC', 'FLAC');
        return assetUrl;
      }
    } catch {}
  }
  
  // 0.1. Local Offline Music Files (.mp3, .flac, .wav, .m4a)
  if (cleanTrack.provider === 'local' || (cleanTrack as any).isLocal || trackId.startsWith('local_')) {
    try {
      const filePath = (cleanTrack as any).file_path || (cleanTrack as any).filePath || cleanTrack.audioUrl || cleanTrack.providerTrackId;
      if (filePath) {
        const { sqliteReadLocalFileBytes } = await import('../lib/sqliteBridge');
        const bytes = await sqliteReadLocalFileBytes(filePath);
        if (bytes && bytes.length > 0) {
          const ext = filePath.split('.').pop()?.toLowerCase() || 'mp3';
          const mime = ext === 'wav' ? 'audio/wav' : ext === 'flac' ? 'audio/flac' : ext === 'ogg' ? 'audio/ogg' : 'audio/mpeg';
          const blob = new Blob([new Uint8Array(bytes)], { type: mime });
          syncActiveStreamSourceIfCurrent(cleanTrack, 'local', 'Local');
          return URL.createObjectURL(blob);
        }
      }
    } catch (e) {
      console.warn('Failed to read local music file bytes', e);
    }
  }

  const isTauriDesktop = typeof window !== 'undefined' && Boolean((window as any).__TAURI_INTERNALS__ || (window as any).__TAURI__);

  // 0.2. Check Local LRU Audio Disk Cache (< 50ms instant load!)
  if (isTauriDesktop && trackId) {
    try {
      const diskPathPromise = (async () => {
        const { invoke } = await import('@tauri-apps/api/core');
        return await invoke<string | null>('get_cached_audio_path', { trackId });
      })();
      const diskPath = await Promise.race([
        diskPathPromise,
        new Promise<null>((r) => setTimeout(() => r(null), 400)),
      ]);
      if (diskPath) {
        const { convertFileSrc } = await import('@tauri-apps/api/core');
        syncActiveStreamSourceIfCurrent(cleanTrack, 'offline', 'Saved Offline');
        return convertFileSrc(diskPath);
      }
    } catch {}
  }

  // 1 & 2. Check Offline Caching (IndexedDB) & Automatic LRU Audio Cache (< 400ms timeout)
  const offlineStart = performance.now();
  try {
    const offlineUrlPromise = (async () => {
      const offUrl = await getOfflineAudioBlobUrl(trackId);
      if (offUrl) return offUrl;
      const { getCachedAudioBlobUrl } = await import('../lib/audioCache');
      return await getCachedAudioBlobUrl(trackId);
    })();
    const offlineUrl = await Promise.race([
      offlineUrlPromise,
      new Promise<null>((r) => setTimeout(() => r(null), 2500)),
    ]);
    offlineMs = Math.round(performance.now() - offlineStart);
    if (offlineUrl) {
      syncActiveStreamSourceIfCurrent(cleanTrack, 'offline', 'Saved Offline');
      meloLog('RESOLVE_TIMING', {
        title: cleanTrack.title,
        source: 'Offline',
        offlineMs,
        jiosaavnMs,
        ytdlpMs,
        totalMs: Math.round(performance.now() - t0),
      });
      return offlineUrl;
    }
  } catch {
    offlineMs = Math.round(performance.now() - offlineStart);
  }

  // STRICT OFFLINE MODE SUPPRESSION: never fire remote HTTP probes/streams while offline
  if (useOfflineModeStore.getState().effectiveOfflineMode) {
    return null;
  }

  // OpenSubsonic Personal Server tracks (`os:...`) resolve with primary -> alternate failover
  if (cleanTrack.provider === 'opensubsonic' || trackId.startsWith('os:')) {
    const osCreds = useOpenSubsonicStore.getState().getCredentials();
    if (osCreds) {
      try {
        const preferRaw = await isLosslessAllowedByOutputPolicy();
        const osUrl = await resolveOpenSubsonicStreamUrl(osCreds, trackId, {
          preferRaw,
          rawDownload: false,
        });
        if (osUrl) {
          const playableUrl = await ensurePlayableTauriUrl(osUrl);
          syncActiveStreamSourceIfCurrent(
            cleanTrack,
            'opensubsonic',
            'OpenSubsonic',
            preferRaw ? 'Raw' : 'Stream'
          );
          return playableUrl || osUrl;
        }
      } catch {}
    }
  }

  // Optional Lossless Addon Server (Multi-URL waterfall + Output-Aware Lossless Gating)
  const { losslessAddons, externalLosslessUrl, losslessOutputPolicy } = useUIStore.getState();
  const hasAnyEnabledAddon =
    (Array.isArray(losslessAddons) &&
      losslessAddons.some((a) => a.enabled && normalizeExternalAddonBaseUrl(a.url))) ||
    Boolean(normalizeExternalAddonBaseUrl(externalLosslessUrl));
  if (
    hasAnyEnabledAddon &&
    losslessOutputPolicy !== 'off' &&
    (losslessAddonSelected || losslessOutputPolicy === 'always')
  ) {
    try {
      const externalHit = await resolveExternalLosslessStream(cleanTrack);
      if (externalHit?.streamUrl) {
        rawExternalLosslessUrls.set(trackId, externalHit.streamUrl);
        const playableUrl = await ensurePlayableTauriUrl(externalHit.streamUrl);
        syncActiveStreamSourceIfCurrent(
          cleanTrack,
          'lossless_addon',
          externalHit.label,
          externalHit.quality === 'LOSSLESS' ? 'Lossless' : 'High Quality'
        );
        return playableUrl || externalHit.streamUrl;
      }
    } catch {}
  }

  // Determine resolution ladder based on user preferredAudioProfile and strictSourceMode
  const profile = usePlayerStore.getState().preferredAudioProfile || 'studio_hd';
  const isStrict = usePlayerStore.getState().strictSourceMode ?? true;

  // ── Profile: Direct 320k First ───────────────────────────────────────────
  if (profile === 'direct_320k') {
    const jioStart = performance.now();
    const jioUrl = await tryResolveJioSaavn(cleanTrack, 3500);
    jiosaavnMs = Math.round(performance.now() - jioStart);
    if (jioUrl) {
      syncActiveStreamSourceIfCurrent(cleanTrack, 'direct_320k', 'JioSaavn 320k', '320 kbps');
      meloLog('RESOLVE_TIMING', {
        title: cleanTrack.title,
        source: 'JioSaavn 320k',
        offlineMs,
        jiosaavnMs,
        ytdlpMs,
        totalMs: Math.round(performance.now() - t0),
      });
      return jioUrl;
    }
    if (isStrict) {
      console.warn(`[AudioPlayer] Strict Source Mode active: JioSaavn track unavailable, skipping cross-source failover.`);
      return null;
    }
    // Failover to YouTube
    const ytUrl = await tryResolveYoutube(cleanTrack, 3500);
    if (ytUrl) {
      syncActiveStreamSourceIfCurrent(cleanTrack, 'studio_hd', 'YouTube Music', 'Studio HD');
      return ytUrl;
    }
  }

  // ── Default Profile: Studio HD (YouTube InnerTube ~0.3s -> Desktop yt-dlp) ─
  const ytFastStart = performance.now();
  const ytUrl = await tryResolveYoutube(cleanTrack, 3500);
  ytdlpMs = Math.round(performance.now() - ytFastStart);
  if (ytUrl) {
    syncActiveStreamSourceIfCurrent(cleanTrack, 'studio_hd', 'YouTube Music', 'Studio HD');
    meloLog('RESOLVE_TIMING', {
      title: cleanTrack.title,
      source: 'YouTube',
      offlineMs,
      jiosaavnMs,
      ytdlpMs,
      totalMs: Math.round(performance.now() - t0),
    });
    return ytUrl;
  }

  // Instant Failover to JioSaavn 320k (only if Strict Source Mode is disabled)
  if (!isStrict) {
    const jioStart = performance.now();
    const jioUrl = await tryResolveJioSaavn(cleanTrack, 3000);
    jiosaavnMs = Math.round(performance.now() - jioStart);
    if (jioUrl) {
      syncActiveStreamSourceIfCurrent(cleanTrack, 'direct_320k', 'JioSaavn 320k (Failover)', '320 kbps');
      meloLog('RESOLVE_TIMING', {
        title: cleanTrack.title,
        source: 'JioSaavn 320k (Failover)',
        offlineMs,
        jiosaavnMs,
        ytdlpMs,
        totalMs: Math.round(performance.now() - t0),
      });
      return jioUrl;
    }
  }

  // Desktop Emergency ytsearch1 query fallback
  if (isTauriDesktop) {
    try {
      const { invoke } = await import('@tauri-apps/api/core');
      const cleanTitle = (cleanTrack.title || '').replace(/\s*\(From\s+[^)]+\)/i, '').replace(/\s*\[[^\]]*\]/g, '').trim();
      const primaryArtist = (cleanTrack.artist || '').split(/[,&/]/)[0].trim();
      const q = `ytsearch1:${cleanTitle} ${primaryArtist}`.trim();
      if (q) {
        const ytdlpResPromise = invoke<any>('resolve_ytdlp_stream', { idOrUrl: q });
        const ytdlpRes = await Promise.race([
          ytdlpResPromise,
          new Promise<null>((r) => setTimeout(() => r(null), 5000)),
        ]);
        const rawYtdlpUrl = typeof ytdlpRes === 'string' ? ytdlpRes : ytdlpRes?.url;
        if (rawYtdlpUrl && typeof rawYtdlpUrl === 'string' && !isPreviewAudioUrl(rawYtdlpUrl)) {
          const playable = await ensurePlayableTauriUrl(rawYtdlpUrl);
          syncActiveStreamSourceIfCurrent(cleanTrack, 'studio_hd', 'YouTube Music', 'Studio HD');
          return playable;
        }
      }
    } catch (err: any) {
      console.warn('[AudioPlayer] Desktop invoke emergency yt-dlp error:', err);
    }
    return null;
  }

  // Web Only Fallback to Streaming Proxy
  return getTrackStreamUrl(cleanTrack);
}

function getBaseApiUrl(): string {
  if (typeof window !== 'undefined') {
    const win = window as any;
    if (win.__API_URL__) return win.__API_URL__;
    try {
      if ((import.meta as any)?.env?.VITE_API_URL) return (import.meta as any).env.VITE_API_URL;
    } catch {}
  }
  return (typeof process !== 'undefined' && process.env?.NEXT_PUBLIC_API_URL) || 'http://localhost:3001';
}

function normalizeAudioUrl(url: string, trackId?: string, track?: Track): string {
  if (!url || isPreviewAudioUrl(url)) return '';
  const isTauri = typeof window !== 'undefined' && Boolean((window as any).__TAURI_INTERNALS__ || (window as any).__TAURI__);
  if (isTauri && url.includes('googlevideo.com')) {
    return '';
  }
  if (isTauri && url.startsWith('http')) {
    return url;
  }
  const apiUrl = getBaseApiUrl();

  let resUrl = url;
  if (url.includes('googlevideo.com') && trackId && !isTauri) {
    resUrl = `${apiUrl}/music/proxy/youtube/${encodeURIComponent(trackId)}`;
  } else if (url.startsWith('/api/')) {
    resUrl = `${apiUrl}${url.substring(4)}`;
  } else if (url.startsWith('/music/')) {
    resUrl = `${apiUrl}${url}`;
  }

  // Ensure /music/proxy/youtube/ has title & artist query parameters for guaranteed fallback
  if (resUrl.includes('/music/proxy/youtube/') && track && !resUrl.includes('title=')) {
    const qParams = new URLSearchParams();
    if (track.title) qParams.set('title', track.title);
    if (track.artist) qParams.set('artist', track.artist);
    const sep = resUrl.includes('?') ? '&' : '?';
    const qs = qParams.toString();
    if (qs) resUrl = `${resUrl}${sep}${qs}`;
  }

  return resUrl;
}

function getTrackStreamUrl(track: Track): string {
  const isTauri = typeof window !== 'undefined' && Boolean((window as any).__TAURI_INTERNALS__ || (window as any).__TAURI__);
  const isPreview = isPreviewAudioUrl(track.audioUrl);
  if (isTauri && track.audioUrl && track.audioUrl.startsWith('http') && !track.audioUrl.includes('localhost:3001') && !isPreview && !track.audioUrl.includes('googlevideo.com')) {
    return track.audioUrl;
  }
  const apiUrl = getBaseApiUrl();
  const id = getTrackId(track);
  const qParams = new URLSearchParams();
  if (track.title) qParams.set('title', track.title);
  if (track.artist) qParams.set('artist', track.artist);
  const qStr = qParams.toString() ? `?${qParams.toString()}` : '';

  if (track.provider === 'youtube' || !track.provider) {
    return `${apiUrl}/music/proxy/youtube/${encodeURIComponent(id)}${qStr}`;
  }
  return normalizeAudioUrl(track.audioUrl || '', id, track);
}

function connectNodesToAudioContext() {
  if (!audioCtx || !eqInputGain) return;
  const currentVol = usePlayerStore.getState().volume ?? 1;

  if (audioA && !sourceA) {
    try {
      sourceA = audioCtx.createMediaElementSource(audioA);
      gainA = audioCtx.createGain();
      gainA.gain.value = currentVol;
      sourceA.connect(gainA);
      gainA.connect(eqInputGain);
    } catch (e: any) {
      console.warn('[WebAudio] sourceA connection error:', e.message);
    }
  }

  if (audioB && !sourceB) {
    try {
      sourceB = audioCtx.createMediaElementSource(audioB);
      gainB = audioCtx.createGain();
      gainB.gain.value = currentVol;
      sourceB.connect(gainB);
      gainB.connect(eqInputGain);
    } catch (e: any) {
      console.warn('[WebAudio] sourceB connection error:', e.message);
    }
  }
}

function initAudioContext() {
  if (typeof window === 'undefined' || audioCtx) return;
  try {
    const AudioContextClass = window.AudioContext || (window as any).webkitAudioContext;
    if (!AudioContextClass) return;
    audioCtx = new AudioContextClass();

    // EQ Input summing bus
    eqInputGain = audioCtx.createGain();

    // 10-Band Graphic Equalizer Filter Chain
    eqFilters = EQ_FREQUENCIES.map((freq, idx) => {
      const filter = audioCtx!.createBiquadFilter();
      if (idx === 0) {
        filter.type = 'lowshelf';
        filter.frequency.value = freq;
      } else if (idx === EQ_FREQUENCIES.length - 1) {
        filter.type = 'highshelf';
        filter.frequency.value = freq;
      } else {
        filter.type = 'peaking';
        filter.frequency.value = freq;
        filter.Q.value = 1.4;
      }
      filter.gain.value = 0;
      return filter;
    });

    // Chain EQ filters in serial
    let lastNode: AudioNode = eqInputGain;
    for (const filter of eqFilters) {
      lastNode.connect(filter);
      lastNode = filter;
    }

    // Punchy Sub-bass Booster (90Hz low-shelf)
    bassBoostFilter = audioCtx.createBiquadFilter();
    bassBoostFilter.type = 'lowshelf';
    bassBoostFilter.frequency.value = 90;
    bassBoostFilter.gain.value = 0;
    lastNode.connect(bassBoostFilter);
    lastNode = bassBoostFilter;

    // Preamp Gain Node
    preampGain = audioCtx.createGain();
    preampGain.gain.value = 1.0;
    lastNode.connect(preampGain);
    lastNode = preampGain;

    // EBU R128 Broadcast Loudness Normalizer & Limiter
    loudnessCompressor = audioCtx.createDynamicsCompressor();
    loudnessMakeupGain = audioCtx.createGain();
    lastNode.connect(loudnessCompressor);
    loudnessCompressor.connect(loudnessMakeupGain);
    lastNode = loudnessMakeupGain;

    // Master 60fps Real-Time Visualizer Analyser Node
    masterAnalyser = audioCtx.createAnalyser();
    masterAnalyser.fftSize = 256;
    masterAnalyser.smoothingTimeConstant = 0.82;
    lastNode.connect(masterAnalyser);
    lastNode = masterAnalyser;

    // Master Output Gain Node
    masterOutputGain = audioCtx.createGain();
    masterOutputGain.gain.value = 1.0;
    lastNode.connect(masterOutputGain);
    masterOutputGain.connect(audioCtx.destination);

    ensureAudioNodes();
    connectNodesToAudioContext();

    // Apply stored EQ & Loudness settings immediately
    syncEqualizerState();
    syncLoudnessNormalizationState();

    // Subscribe to EQ store updates
    if (!equalizerSubscribed) {
      equalizerSubscribed = true;
      useEqualizerStore.subscribe(() => {
        syncEqualizerState();
      });
    }

    // Subscribe to Player store loudness normalization updates
    if (!loudnessSubscribed) {
      loudnessSubscribed = true;
      usePlayerStore.subscribe((state, prev) => {
        if (state.isLoudnessNormalizationEnabled !== prev.isLoudnessNormalizationEnabled) {
          syncLoudnessNormalizationState();
        }
      });
    }
  } catch (e: any) {
    console.debug('Web Audio API init fallback:', e.message);
  }
}

/** Synchronizes Web Audio EBU R128 Loudness Normalizer with player store */
export function syncLoudnessNormalizationState() {
  if (!audioCtx || !loudnessCompressor || !loudnessMakeupGain) return;
  const isEnabled = usePlayerStore.getState().isLoudnessNormalizationEnabled;
  const now = audioCtx.currentTime;

  if (isEnabled) {
    // EBU R128 Reference Broadcast Calibration (-24 LUFS Target)
    loudnessCompressor.threshold.setValueAtTime(-24, now);
    loudnessCompressor.knee.setValueAtTime(12, now);
    loudnessCompressor.ratio.setValueAtTime(4.0, now);
    loudnessCompressor.attack.setValueAtTime(0.003, now); // 3ms fast peak limiter
    loudnessCompressor.release.setValueAtTime(0.250, now); // 250ms smooth envelope
    loudnessMakeupGain.gain.setValueAtTime(1.35, now); // +2.6dB makeup gain to lift quiet acoustic passages
  } else {
    // Transparent Bypass
    loudnessCompressor.threshold.setValueAtTime(0, now);
    loudnessCompressor.ratio.setValueAtTime(1.0, now);
    loudnessMakeupGain.gain.setValueAtTime(1.0, now);
  }
}

/** Synchronizes Web Audio filter nodes with the Zustand Equalizer Store */
export function syncEqualizerState() {
  if (!audioCtx || !eqFilters.length) return;
  const { isEnabled, bands, bassBoost, preamp } = useEqualizerStore.getState();
  const now = audioCtx.currentTime;

  if (!isEnabled) {
    eqFilters.forEach((f) => f.gain.setValueAtTime(0, now));
    if (bassBoostFilter) bassBoostFilter.gain.setValueAtTime(0, now);
    if (preampGain) preampGain.gain.setValueAtTime(1.0, now);
    return;
  }

  bands.forEach((val, idx) => {
    if (eqFilters[idx]) {
      eqFilters[idx].gain.setValueAtTime(val || 0, now);
    }
  });

  if (bassBoostFilter) {
    const boostDb = (bassBoost / 100) * 10;
    bassBoostFilter.gain.setValueAtTime(boostDb, now);
  }

  if (preampGain) {
    const linear = Math.pow(10, preamp / 20);
    preampGain.gain.setValueAtTime(linear, now);
  }

  // Sync to Native Desktop Audio Engine if running under Tauri
  if (typeof window !== 'undefined' && ('__TAURI_INTERNALS__' in window || '__TAURI__' in window)) {
    import('@tauri-apps/api/core').then(({ invoke }) => {
      invoke('engine_set_equalizer', { gains: bands }).catch(() => {});
      invoke('engine_set_equalizer_enabled', { enabled: isEnabled }).catch(() => {});
    }).catch(() => {});
  }
}

/** Returns the real-time master AnalyserNode for audio visualization */
export function getAudioAnalyser(): AnalyserNode | null {
  if (!audioCtx) {
    initAudioContext();
  }
  return masterAnalyser;
}

/** Resumes suspended AudioContext if needed */
export function resumeAudioContext() {
  if (audioCtx && audioCtx.state === 'suspended') {
    audioCtx.resume().catch(() => {});
  }
}

const rawExternalLosslessUrls = new Map<string, string>();
let losslessAddonSelected = false;

function prepareAudioElementForStream(el: HTMLAudioElement, url?: string, skipCors = false) {
  // Set crossOrigin = 'anonymous' for CORS-enabled proxies/CDNs unless explicitly bypassed
  // for raw external FLAC streams whose origins omit CORS headers.
  if (skipCors) {
    el.removeAttribute('crossOrigin');
    el.crossOrigin = null;
  } else {
    el.crossOrigin = 'anonymous';
  }
  (el as any).referrerPolicy = 'no-referrer';
  el.setAttribute('referrerpolicy', 'no-referrer');
}

/** Sets crossOrigin correctly for the given URL then assigns el.src */
function setAudioSrc(el: HTMLAudioElement, url: string) {
  prepareAudioElementForStream(el, url);
  el.src = url;
  meloLog('AUDIO_SRC_SET_LOWLEVEL', {
    deck: el === audioA ? 'A' : (el === audioB ? 'B' : 'unknown'),
    url: url ? url.slice(0, 100) : '',
  });
}

async function ensureWebAudioActiveForPlay(el: HTMLAudioElement, contextStr = 'play') {
  if (!audioCtx) initAudioContext();
  if (audioCtx && audioCtx.state === 'suspended') {
    await audioCtx.resume().catch(() => {});
  }
  el.muted = false;
  el.volume = 1;
  const currentVol = usePlayerStore.getState().volume ?? 1;
  const activeGain = currentActive === 'A' ? gainA : gainB;
  if (activeGain && audioCtx) {
    const now = audioCtx.currentTime;
    activeGain.gain.cancelScheduledValues(0);
    activeGain.gain.value = currentVol;
    activeGain.gain.setValueAtTime(currentVol, now);
  }
  if (masterOutputGain && audioCtx) {
    masterOutputGain.gain.value = 1.0;
  }
  console.log(
    `[AUDIO_GRAPH] ctx=${audioCtx?.state} crossOrigin=${el.crossOrigin} muted=${el.muted} elVol=${el.volume} deckGain=${activeGain?.gain.value}`
  );
}

function ensureAudioNodes() {
  if (typeof window === 'undefined') return;
  const currentVol = usePlayerStore.getState().volume ?? 1;
  if (!audioA) {
    audioA = new Audio();
    prepareAudioElementForStream(audioA);
    audioA.volume = currentVol;
    audioA.muted = currentVol === 0;
  }
  if (!audioB) {
    audioB = new Audio();
    prepareAudioElementForStream(audioB);
    audioB.volume = currentVol;
    audioB.muted = currentVol === 0;
  }
  connectNodesToAudioContext();
}

export interface WarmupOptions {
  /**
   * If true, loads the resolved URL into the standby HTML5 <audio> element.
   * Should ONLY be set to true within 25-30s of track end (or on direct pointer hover)
   * so YouTube CDN sockets never sit idle for 3-4 minutes and time out!
   */
  isSoleStandby?: boolean;
}

/** Preloads backend/SQLite stream URL cache and optionally primes the browser standby HTML5 Audio node */
export function warmupStandbyTrack(track: Track, options?: WarmupOptions) {
  if (typeof window === 'undefined' || !track) return;
  const id = getTrackId(track);
  if (!id) return;
  const currentTrack = usePlayerStore.getState().currentTrack;
  if (currentTrack && (id === getTrackId(currentTrack) || id === currentTrack.id)) return;

  const isTauri = typeof window !== 'undefined' && Boolean((window as any).__TAURI_INTERNALS__ || (window as any).__TAURI__);

  // 1. Always resolve the stream URL into memory/SQLite cache (< 1ms lookup later)
  resolveStreamUrl(track).then((targetUrl) => {
    if (targetUrl) {
      usePlayerStore.getState().addWarmedTrackId(id);
    }

    if (!targetUrl) return;
    const isLocalOrBlob =
      targetUrl.startsWith('blob:') ||
      targetUrl.startsWith('asset:') ||
      targetUrl.includes('asset.localhost');
    const playerState = usePlayerStore.getState();
    const hasCrossfadeEnabled =
      (playerState.crossfadeDuration ?? 0) > 0 && playerState.transitionMode !== 'off';
    const shouldPrimeStandby =
      options?.isSoleStandby === true || (isLocalOrBlob && hasCrossfadeEnabled);
    if (!shouldPrimeStandby) return;

    // Do not disturb standby element while a crossfade is actively running or starting
    if (isCrossfading || isStartingCrossfade) return;

    ensureAudioNodes();
    const standby = getStandbyAudio();
    if (!standby) return;

    const now = Date.now();
    // Offline/blob & asset URLs never suffer CDN socket expiry — never reload needlessly
    const isSocketStale = !isLocalOrBlob && now - standbyPrimedTimestamp > 45000;

    // If standby already primed for this exact track ID and still fresh, DO NOT reload it!
    if (standbyPrimedTrackId === id && standby.src && !isSocketStale && !standby.error) {
      return;
    }

    if ((standby.src !== targetUrl && !standby.src.endsWith(targetUrl)) || isSocketStale || standby.error) {
      standbyPrimedTrackId = id;
      standbyPrimedTimestamp = now;
      preloadedNext = {
        trackId: id,
        url: targetUrl,
        track,
      };
      setAudioSrc(standby, targetUrl);
      standby.preload = 'auto';
      standby.load();
    }

    // Native Audio Engine Gapless Lookahead Preload (strictly deduplicated per track ID)
    if (isTauri) {
      if (lastEnginePrimedTrackId !== id) {
        lastEnginePrimedTrackId = id;
        import('@tauri-apps/api/core').then(({ invoke }) => {
          invoke('engine_preload_next', { url: targetUrl, trackId: id }).catch(() => {});
        }).catch(() => {});
      }
    }
  }).catch(() => {});

  // Web background proxy warmup
  if (!isTauri && (track.provider === 'youtube' || !track.provider)) {
    const qParams = new URLSearchParams();
    if (track.title) qParams.set('title', track.title);
    if (track.artist) qParams.set('artist', track.artist);
    const qs = qParams.toString() ? `?${qParams.toString()}` : '';
    api.get(`/music/proxy/youtube/${encodeURIComponent(id)}/prefetch${qs}`)
      .then(() => {
        usePlayerStore.getState().addWarmedTrackId(id);
      })
      .catch(() => {});
  }
}

/**
 * Computes Perceptual Outgoing Fade-Out Gain:
 * Steeply attenuates the outgoing song ((1 - t)^2.2) so its loud outro
 * immediately clears headroom for the incoming track's intro.
 */
function getPerceptualFadeOutGain(currentVol: number, progress: number): number {
  const clamped = Math.max(0, Math.min(1, progress));
  return Math.max(0, currentVol * Math.pow(1 - clamped, 2.2));
}

/**
 * Computes Perceptual Incoming Fade-In Gain:
 * Rises quickly (t^0.65) so the incoming track's intro is clearly audible
 * right from the first second of the transition without clipping the master bus.
 */
function getPerceptualFadeInGain(targetVol: number, progress: number): number {
  const clamped = Math.max(0, Math.min(1, progress));
  return Math.max(0, Math.min(1, targetVol * Math.pow(clamped, 0.65)));
}

/**
 * Waits until an HTMLAudioElement has buffered enough data to play (readyState >= 2)
 * or times out gracefully after maxWaitMs.
 */
function waitForAudioCanPlay(el: HTMLAudioElement, maxWaitMs = 3500): Promise<boolean> {
  if (el.readyState >= 2 && !el.error) return Promise.resolve(true);

  return new Promise((resolve) => {
    let settled = false;
    const finish = (ok: boolean) => {
      if (settled) return;
      settled = true;
      clearTimeout(timer);
      el.removeEventListener('canplay', onReady);
      el.removeEventListener('loadeddata', onReady);
      el.removeEventListener('error', onErr);
      resolve(ok);
    };
    const onReady = () => finish(true);
    const onErr = () => finish(false);
    const timer = setTimeout(() => finish(el.readyState >= 1 && !el.error), maxWaitMs);

    el.addEventListener('canplay', onReady, { once: true });
    el.addEventListener('loadeddata', onReady, { once: true });
    el.addEventListener('error', onErr, { once: true });
  });
}

function logCrossfadeDiagnostic(
  stage: 'start' | '1s' | 'complete',
  outgoingTag: 'A' | 'B',
  incomingTag: 'A' | 'B',
  outGainNode: GainNode | null,
  inGainNode: GainNode | null,
  inElement: HTMLAudioElement,
  fadeDuration: number,
  currentVol: number
) {
  const payload = {
    stage,
    fromDeck: outgoingTag,
    toDeck: incomingTag,
    fadeDuration,
    currentVol,
    activeDeck: currentActive,
    outGain: outGainNode?.gain.value,
    inGain: inGainNode?.gain.value,
    inVol: inElement.volume,
    inMuted: inElement.muted,
    inPaused: inElement.paused,
    ctxState: audioCtx?.state,
  };
  meloLog('CROSSFADE', payload);
}

/** Studio-Grade Web Audio Crossfade with Uniform Linear Ramps */
const startEqualPowerCrossfade = async (
  outgoingDeck: HTMLAudioElement,
  incomingDeck: HTMLAudioElement,
  nextTrack: Track,
  durationSec: number,
  masterVolume: number,
  gen?: number
) => {
  if (isCrossfading) return;
  if (gen !== undefined && gen !== playbackGenRef.current) return;

  const currentTrack = usePlayerStore.getState().currentTrack;
  const currentTrackId = currentTrack ? getTrackId(currentTrack) : null;
  const nextTrackId = getTrackId(nextTrack);

  // Consult Intelligent Osmosis ("Do No Harm" same-album gapless preservation + harmonic BPM matching)
  const playerState = usePlayerStore.getState();
  const osmosisPlan = analyzeOsmosisTransition({
    currentTrack,
    nextTrack,
    mode: playerState.transitionMode ?? (playerState.crossfadeDuration > 0 ? 'osmosis' : 'off'),
    timedCrossfadeSeconds: playerState.crossfadeDuration ?? durationSec ?? 5,
  });
  if (!osmosisPlan.useCrossfade) {
    console.log('[Osmosis] Falling back to clean gapless transition:', osmosisPlan.reason);
    return;
  }

  if (nextTrackId && currentTrackId && nextTrackId === currentTrackId) {
    console.warn('[Crossfade] Aborted: nextTrack is identical to currentTrack:', nextTrackId);
    return;
  }
  if (incomingDeck.src && outgoingDeck.src && incomingDeck.src === outgoingDeck.src) {
    console.warn('[Crossfade] Aborted: incomingDeck.src is identical to outgoingDeck.src:', incomingDeck.src);
    return;
  }

  const outEl = outgoingDeck;
  const inEl = incomingDeck;
  const outgoingTag = currentActive;
  const incomingTag = currentActive === 'A' ? 'B' : 'A';
  const getDeckGain = (tag: 'A' | 'B') => (tag === 'A' ? gainA : gainB);
  const outGain = getDeckGain(outgoingTag);
  const inGain = getDeckGain(incomingTag);
  const currentVol = Math.max(0.001, masterVolume ?? 1.0);
  const fadeDuration = Math.max(1, osmosisPlan.overlapSec || (usePlayerStore.getState().crossfadeDuration ?? durationSec ?? 5));

  // Resume AudioContext if needed
  ensureAudioNodes();
  if (!audioCtx) initAudioContext();
  connectNodesToAudioContext();
  if (audioCtx && audioCtx.state === 'suspended') {
    try {
      await audioCtx.resume();
    } catch {}
  }

  if (gen !== undefined && gen !== playbackGenRef.current) return;

  // 1. Wait until incoming deck has sufficient buffered data
  if (inEl.readyState < 2) {
    await waitForAudioCanPlay(inEl, 3000);
  }

  if (gen !== undefined && gen !== playbackGenRef.current) return;

  // If inEl is still not ready, DO NOT silence outEl! Keep outEl playing normally.
  if (inEl.readyState < 2 || inEl.error) {
    console.warn('[Crossfade] inEl not ready (readyState:', inEl.readyState, '). Aborting crossfade, letting outgoing deck finish naturally.');
    isCrossfading = false;
    return;
  }

  // 2. Prepare incoming deck
  inEl.muted = false;
  inEl.volume = 1.0;
  inEl.currentTime = 0;

  // Set incoming gain to 0.0001 before play so there is no audio pop
  if (audioCtx && inGain) {
    const now = audioCtx.currentTime;
    inGain.gain.cancelScheduledValues(now);
    inGain.gain.setValueAtTime(0.0001, now);
  }

  // 3. Start playback of incoming deck and verify it actually plays!
  try {
    await inEl.play();
  } catch (err) {
    console.warn('[Crossfade] inEl.play() failed:', err);
  }

  if (gen !== undefined && gen !== playbackGenRef.current) return;

  if (inEl.paused) {
    console.warn('[Crossfade] inEl is paused after play(). Aborting crossfade, letting outgoing deck finish naturally.');
    isCrossfading = false;
    return;
  }

  // 4. NOW that incoming deck is verified playing (!inEl.paused), officially engage crossfade!
  isCrossfading = true;

  if (crossfadeTimeout) {
    clearTimeout(crossfadeTimeout);
    crossfadeTimeout = null;
  }
  if (crossfadeRaf) {
    cancelAnimationFrame(crossfadeRaf);
    crossfadeRaf = null;
  }

  currentActive = incomingTag;
  activeDeckRef.current = incomingTag;
  lastTransitionTimestamp = Date.now();

  outEl.muted = false;
  outEl.volume = 1.0;

  // 5. Schedule uniform linear ramps in Web Audio
  if (audioCtx && outGain && inGain) {
    const now = audioCtx.currentTime;

    // Outgoing deck: starts slightly quieter (currentVol * 0.8) so new song stands out, then decreases uniformly to 0
    outGain.gain.cancelScheduledValues(now);
    outGain.gain.setValueAtTime(currentVol * 0.8, now);
    outGain.gain.linearRampToValueAtTime(0.0001, now + fadeDuration);

    // Incoming deck: increases uniformly from 0 to full currentVol
    inGain.gain.cancelScheduledValues(now);
    inGain.gain.setValueAtTime(0.0001, now);
    inGain.gain.linearRampToValueAtTime(currentVol, now + fadeDuration);
  }

  // Log start
  logCrossfadeDiagnostic('start', outgoingTag, incomingTag, outGain, inGain, inEl, fadeDuration, currentVol);

  // Log at 1s into the fade
  setTimeout(() => {
    if (isCrossfading) {
      logCrossfadeDiagnostic('1s', outgoingTag, incomingTag, outGain, inGain, inEl, fadeDuration, currentVol);
    }
  }, 1000);

  // 6. Update UI track in Zustand store to the incoming track (without stopping or wiping the crossfade!)
  currentLoadedTrackId = getTrackId(nextTrack);
  isAdvancingViaCrossfade = true;
  usePlayerStore.getState().advanceToPreloadedTrack(nextTrack);
  isAdvancingViaCrossfade = false;

  // 7. Finish callback
  crossfadeTimeout = setTimeout(() => {
    crossfadeTimeout = null;
    if (!isCrossfading) return;

    if (audioCtx && inGain && outGain) {
      const t = audioCtx.currentTime;
      inGain.gain.cancelScheduledValues(t);
      inGain.gain.setValueAtTime(currentVol, t);
      outGain.gain.cancelScheduledValues(t);
      outGain.gain.setValueAtTime(0.0001, t);
    }
    inEl.volume = 1.0;
    inEl.muted = false;

    if (inEl.paused) {
      inEl.play().catch(() => {});
    }

    // Clean up ONLY outEl
    outEl.pause();
    outEl.currentTime = 0;
    outEl.removeAttribute('src');
    outEl.load();

    isCrossfading = false;
    preloadedNext = null;
    warmedUpTrackId = null;
    standbyPrimedTrackId = null;
    standbyPrimedTimestamp = 0;
    skipNextFetchForTrackId = getTrackId(nextTrack);

    logCrossfadeDiagnostic('complete', outgoingTag, incomingTag, outGain, inGain, inEl, fadeDuration, currentVol);

    const latestAfterFade = usePlayerStore.getState();
    const upcomingAfterFade = latestAfterFade.queue[latestAfterFade.currentIndex + 1];
    if (upcomingAfterFade && !useListenTogetherStore.getState().isInRoom) {
      warmupStandbyTrack(upcomingAfterFade, { isSoleStandby: true });
      checkAndPreloadNextTrack();
    }

    if (typeof window !== 'undefined' && ('__TAURI_INTERNALS__' in window || '__TAURI__' in window)) {
      import('@tauri-apps/api/core').then(({ invoke }) => {
        invoke('engine_trigger_crossfade', {
          nextUrl: inEl.src || '',
          nextTrackId: getTrackId(nextTrack),
          durationSecs: nextTrack.duration || 0,
          targetDeck: incomingTag === 'A' ? 0 : 1,
        }).catch(() => {});
      }).catch(() => {});
    }
  }, fadeDuration * 1000 + 50);
};

// ── Solstice Engine (Pass 3: ONNX Beat-Lock / Phase-Mix Early Handoff) ─────
export interface SolsticeGuardrailContext {
  trackAId: string;
  trackBId: string;
  remainingSecs: number;
  elapsedSec: number;
  transitionMode: string;
  requiresNetworkBytes?: boolean;
}
export type SolsticeGuardrailEvaluator = (
  ctx: SolsticeGuardrailContext
) => boolean | { allow: boolean; reason?: string };

let solsticePrepGeneration = 0;
let solsticePlanCache: { key: string; plan: SolsticePlanResponse } | null = null;
let solsticePlanInflightKey: string | null = null;
let solsticePlanWatchdog: any = null;
let solsticeActiveTransitionGen: number | null = null;
let solsticeGuardrailEvaluator: SolsticeGuardrailEvaluator | null = null;
let solsticeMasterSleepAttenuationProvider: (() => number) | null = null;
const solsticeFailedPairs = new Set<string>();
const solsticeTimedOutKeys = new Set<string>();

async function invokeSolstice<T = any>(cmd: string, args?: Record<string, any>): Promise<T | null> {
  if (typeof window === 'undefined' || !('__TAURI_INTERNALS__' in window || '__TAURI__' in window)) return null;
  try {
    const { invoke } = await import('@tauri-apps/api/core');
    return await invoke<T>(cmd, args);
  } catch {
    return null;
  }
}

function applyPreservedPlaybackRate(el: HTMLAudioElement | null, rate: number) {
  if (!el) return;
  try {
    (el as any).preservesPitch = true;
    (el as any).mozPreservesPitch = true;
    (el as any).webkitPreservesPitch = true;
  } catch {}
  try {
    el.playbackRate = Math.max(0.92, Math.min(1.10, Number.isFinite(rate) ? rate : 1));
  } catch {}
}

function resetAllDeckRates() {
  for (const el of [audioA, audioB]) {
    if (!el) continue;
    applyPreservedPlaybackRate(el, 1.0);
  }
}

function rampDeckRateToUnity(el: HTMLAudioElement | null, durationMs = 800) {
  if (!el) return;
  try {
    (el as any).preservesPitch = true;
  } catch {}
  const startRate = el.playbackRate || 1;
  if (Math.abs(startRate - 1) < 0.002 || typeof requestAnimationFrame !== 'function') {
    try { el.playbackRate = 1.0; } catch {}
    return;
  }
  const startedAt = performance.now();
  const tick = () => {
    const t = Math.min(1, (performance.now() - startedAt) / Math.max(1, durationMs));
    try { el.playbackRate = startRate + (1 - startRate) * t; } catch {}
    if (t < 1) requestAnimationFrame(tick);
  };
  requestAnimationFrame(tick);
}

function buildSolsticeTrackInput(track: Track, resolvedUrl?: string | null) {
  const anyT = track as any;
  const rawLocal = [anyT.localPath, anyT.filePath, anyT.localFilePath, anyT.offlinePath, anyT.cachePath].find(
    (v: any) => typeof v === 'string' && v.trim().length > 0
  ) as string | undefined;
  let url: string | null = resolvedUrl || anyT.streamUrl || anyT.audioUrl || anyT.url || null;
  if (
    typeof url === 'string' &&
    (url.startsWith('blob:') ||
      url.startsWith('asset:') ||
      url.includes('localhost') ||
      url.includes('127.0.0.1') ||
      url.includes('melostream'))
  ) {
    url = null;
  }
  return {
    trackId: getTrackId(track),
    title: track.title || '',
    artist: track.artist || '',
    album: track.album || '',
    durationMs: Math.round((Number(track.duration) || 0) * 1000),
    localPath: rawLocal || null,
    url: url || null,
  };
}

function buildLocalSmoothPlan(
  generation: number,
  trackA: Track,
  trackB: Track,
  fallbackSecs: number,
  code: string
): SolsticePlanResponse {
  const secs = Math.max(1, Math.min(15, Math.round(fallbackSecs || 5)));
  const durA = Math.round((Number(trackA.duration) || 0) * 1000);
  const overlapMs = secs * 1000;
  return {
    mode: 'smoothFade',
    usedSolsticeAi: false,
    fallbackCode: code,
    overlapDurationMs: overlapMs,
    triggerPositionMs: Math.max(0, durA - overlapMs),
    entryPositionMs: 0,
    startOffsetBeforeEndMs: overlapMs,
    targetSpeedRatio: 1.0,
    bpmA: null,
    bpmB: null,
    harmonicRatio: null,
    compactBadgeLabel: `Smooth Fade \u00b7 ${secs}s`,
    statusLabel: 'SOLSTICE \u00b7 SMOOTH FADE',
    reason: code,
    generation,
    trackAId: getTrackId(trackA),
    trackBId: getTrackId(trackB),
    cancelled: false,
  };
}

function lockSolsticePlan(key: string, plan: SolsticePlanResponse, trace?: string) {
  solsticePlanCache = { key, plan };
  const store = useSolsticeStore.getState();
  if (trace) store.setLastSolsticeDiagnosticTrace(trace);
  if (plan.mode === 'beatLock' || plan.mode === 'phaseMix') {
    store.setSolsticeConsumerStatus(plan.mode === 'beatLock' ? 'SOLSTICE \u00b7 BEAT LOCK' : 'SOLSTICE \u00b7 PHASE MIX');
  } else {
    store.setSolsticeConsumerStatus('SOLSTICE \u00b7 SMOOTH FADE');
    store.setActiveSolsticeMixTelemetry(null);
  }
}

function armSolsticePlanForCurrentState(
  trackA: Track | null,
  trackB: Track | null,
  remainingSecs?: number
) {
  if (!trackA || !trackB) return;
  const pState = usePlayerStore.getState();
  if (pState.transitionMode !== 'solstice') return;
  if (pState.repeatMode === 'one') return;
  const idA = getTrackId(trackA);
  const idB = getTrackId(trackB);
  if (!idA || !idB || idA === idB) return;
  const pairKey = `${idA}::${idB}`;
  if (solsticeFailedPairs.has(pairKey)) return;
  const gen = solsticePrepGeneration;
  const key = `${pairKey}::${gen}`;
  if (solsticePlanCache?.key === key || solsticePlanInflightKey === key) return;

  const currentIdx = pState.currentIndex;
  const elapsedSec = getCurrentAudioTime();
  const durSec = getAudioDuration() || Number(trackA.duration) || 0;
  const remSec = Math.max(0, Math.round(remainingSecs ?? Math.max(0, durSec - elapsedSec)));
  const fallbackSecs = Math.max(1, Math.min(15, pState.crossfadeDuration || 5));

  const store = useSolsticeStore.getState();
  store.setSolsticeConsumerStatus('SOLSTICE \u00b7 ANALYZING');
  store.setLastSolsticeDiagnosticTrace(
    `gen=${gen} | stage=REQUEST | rem=${remSec}s | t=0ms | A=${idA} | B=${idB} | result=PENDING`
  );

  void getCachedSystemPowerState();
  if (solsticeGuardrailEvaluator) {
    let allowed = true;
    let reason = 'guardrail';
    try {
      const verdict = solsticeGuardrailEvaluator({
        trackAId: idA,
        trackBId: idB,
        remainingSecs: remSec,
        elapsedSec,
        transitionMode: 'solstice',
        requiresNetworkBytes: solsticeRequiresNetworkBytes(trackA, trackB),
      });
      if (typeof verdict === 'boolean') allowed = verdict;
      else if (verdict && typeof verdict === 'object') {
        allowed = verdict.allow !== false;
        reason = verdict.reason || reason;
      }
    } catch {
      allowed = true;
    }
    if (!allowed) {
      const fb = buildLocalSmoothPlan(gen, trackA, trackB, fallbackSecs, `GUARDRAIL(${reason})`);
      lockSolsticePlan(
        key,
        fb,
        `gen=${gen} | stage=GUARDRAIL | rem=${remSec}s | t=0ms | A=${idA} | B=${idB} | result=SMOOTH_FADE(${reason})`
      );
      return;
    }
  }

  const isJamActive = useListenTogetherStore.getState().isInRoom;
  if (isJamActive) {
    const fb = buildLocalSmoothPlan(gen, trackA, trackB, fallbackSecs, 'JAM_ACTIVE');
    lockSolsticePlan(key, fb);
    return;
  }

  const offline = useOfflineModeStore.getState().effectiveOfflineMode;
  const activeEl = getActiveAudio();
  const standbyEl = getStandbyAudio();
  const urlA = preloadedNext?.trackId === idA ? preloadedNext.url : activeEl?.src || null;
  const urlB = preloadedNext?.trackId === idB ? preloadedNext.url : standbyEl?.src || null;
  const request = {
    generation: gen,
    trackA: buildSolsticeTrackInput(trackA, urlA),
    trackB: buildSolsticeTrackInput(trackB, urlB),
    fallbackCrossfadeSecs: fallbackSecs,
    offline,
    remainingSecs: remSec,
  };

  solsticePlanInflightKey = key;
  if (solsticePlanWatchdog) {
    clearTimeout(solsticePlanWatchdog);
    solsticePlanWatchdog = null;
  }
  const startedAt = Date.now();
  const timeoutMs = Math.max(4000, remSec * 1000 - 2500);
  solsticePlanWatchdog = setTimeout(() => {
    solsticePlanWatchdog = null;
    if (solsticePlanInflightKey !== key || gen !== solsticePrepGeneration) return;
    solsticePlanInflightKey = null;
    solsticeFailedPairs.add(pairKey);
    solsticeTimedOutKeys.add(key);
    const fb = buildLocalSmoothPlan(gen, trackA, trackB, fallbackSecs, 'TIMEOUT');
    lockSolsticePlan(
      key,
      fb,
      `gen=${gen} | stage=TIMEOUT | rem=${remSec}s | t=${Date.now() - startedAt}ms | A=${idA} | B=${idB} | result=SMOOTH_FADE(TIMEOUT)`
    );
  }, timeoutMs);

  void invokeSolstice<SolsticePlanResponse>('solstice_plan_transition', { request }).then((resp) => {
    if (solsticePlanInflightKey === key) solsticePlanInflightKey = null;
    if (solsticePlanWatchdog) {
      clearTimeout(solsticePlanWatchdog);
      solsticePlanWatchdog = null;
    }
    if (!resp || gen !== solsticePrepGeneration) return;
    if (solsticeTimedOutKeys.has(key)) return;
    if (usePlayerStore.getState().transitionMode !== 'solstice') return;
    if (getTrackId(usePlayerStore.getState().currentTrack) !== idA) return;
    if (getTrackId(usePlayerStore.getState().queue[currentIdx + 1] || null) !== idB) return;
    if (resp.cancelled) return;
    const plan: SolsticePlanResponse = {
      ...resp,
      generation: resp.generation ?? gen,
      trackAId: resp.trackAId ?? idA,
      trackBId: resp.trackBId ?? idB,
    };
    if (plan.mode !== 'beatLock' && plan.mode !== 'phaseMix') {
      solsticeFailedPairs.add(pairKey);
    }
    lockSolsticePlan(key, plan, resp.diagnostic || undefined);
  }).catch(() => {
    if (solsticePlanInflightKey === key) solsticePlanInflightKey = null;
    if (solsticePlanWatchdog) {
      clearTimeout(solsticePlanWatchdog);
      solsticePlanWatchdog = null;
    }
    if (gen !== solsticePrepGeneration) return;
    solsticeFailedPairs.add(pairKey);
    const fb = buildLocalSmoothPlan(gen, trackA, trackB, fallbackSecs, 'REQUEST_FAILED');
    lockSolsticePlan(
      key,
      fb,
      `gen=${gen} | stage=ERROR | rem=${remSec}s | t=${Date.now() - startedAt}ms | A=${idA} | B=${idB} | result=SMOOTH_FADE(REQUEST_FAILED)`
    );
  });
}

export function cancelSolsticeAndStandbyDeck(reason = 'manual') {
  solsticePrepGeneration += 1;
  solsticePlanCache = null;
  solsticePlanInflightKey = null;
  solsticeActiveTransitionGen = null;
  solsticeFailedPairs.clear();
  solsticeTimedOutKeys.clear();
  if (solsticePlanWatchdog) {
    clearTimeout(solsticePlanWatchdog);
    solsticePlanWatchdog = null;
  }
  resetAllDeckRates();
  void invokeSolstice('engine_reset_playback_rate');
  void invokeSolstice('solstice_cancel_generation', { generation: solsticePrepGeneration });
  const mode = usePlayerStore.getState().transitionMode;
  if (mode !== 'solstice') {
    void invokeSolstice('solstice_sweep_scratchpad');
    void invokeSolstice('solstice_set_playback_active', { active: false });
  }
  const store = useSolsticeStore.getState();
  store.clearSolsticeState();
  store.setLastSolsticeDiagnosticTrace(
    `gen=${solsticePrepGeneration} | stage=CANCEL | rem=?s | t=0ms | A=- | B=- | result=CANCELLED(${reason})`
  );
  if (!isCrossfading && !isStartingCrossfade) {
    const standby = getStandbyAudio();
    if (standby && standby !== getActiveAudio()) {
      try {
        standby.pause();
        standby.removeAttribute('src');
        standby.volume = 0;
        standby.load();
      } catch {}
    }
    preloadedNext = null;
    warmedUpTrackId = null;
    standbyPrimedTrackId = null;
    standbyPrimedTimestamp = 0;
  }
}

export function setSolsticeGuardrailEvaluator(evaluator: SolsticeGuardrailEvaluator | null) {
  solsticeGuardrailEvaluator = evaluator;
}

export function getMasterSleepAttenuation(): number {
  if (!solsticeMasterSleepAttenuationProvider) return 1;
  try {
    const value = Number(solsticeMasterSleepAttenuationProvider());
    return Number.isFinite(value) ? Math.max(0, Math.min(1, value)) : 1;
  } catch {
    return 1;
  }
}

export function applyMasterAttenuation() {
  const att = getMasterSleepAttenuation();
  if (masterOutputGain && audioCtx) {
    const now = audioCtx.currentTime;
    masterOutputGain.gain.cancelScheduledValues(now);
    masterOutputGain.gain.setValueAtTime(att, now);
  }
  void invokeSolstice('engine_set_master_attenuation', { attenuation: att });
}

export function setMasterSleepAttenuationProvider(provider: (() => number) | null) {
  solsticeMasterSleepAttenuationProvider = provider;
  applyMasterAttenuation();
}

async function performSolsticeTransition(nextTrack: Track, plan: SolsticePlanResponse) {
  const currentTrack = usePlayerStore.getState().currentTrack;
  const currentTrackId = currentTrack ? getTrackId(currentTrack) : null;
  const nextTrackId = getTrackId(nextTrack);
  if (!nextTrackId || nextTrackId === currentTrackId) return;
  if (isCrossfading || isStartingCrossfade || isChangingTrack) return;
  if (isJamFollowerLocked()) return;
  if (currentTrackId && crossfadeTriggeredForTrackIdRef.current === currentTrackId) return;

  const playerState = usePlayerStore.getState();
  const overlapSec = Math.max(
    1,
    (Number(plan.overlapDurationMs) || 0) / 1000 || playerState.crossfadeDuration || 5
  );

  if (plan.mode === 'smoothFade') {
    const fbXfade = Math.max(1, playerState.crossfadeDuration || overlapSec);
    await performCrossfade(nextTrack, fbXfade);
    return;
  }

  const prevActive = getActiveAudio();
  const standby = getStandbyAudio();
  if (!prevActive || !standby) {
    usePlayerStore.getState().nextTrack();
    return;
  }
  if (standby.src && prevActive.src && standby.src === prevActive.src) return;

  const isStandbyPrimed =
    (preloadedNext?.trackId === nextTrackId || standbyPrimedTrackId === nextTrackId) &&
    Boolean(standby.src) &&
    !standby.error &&
    standby.readyState >= 2;
  if (!isStandbyPrimed) {
    warmupStandbyTrack(nextTrack, { isSoleStandby: true });
    return;
  }

  if (currentTrackId) {
    crossfadeTriggeredForTrackIdRef.current = currentTrackId;
  }
  isStartingCrossfade = true;
  const myGen = ++playbackGenRef.current;
  const outgoingTag = currentActive;
  const incomingTag: 'A' | 'B' = currentActive === 'A' ? 'B' : 'A';
  const entrySec = Math.max(0, (Number(plan.entryPositionMs) || 0) / 1000);
  const rate = Math.max(0.92, Math.min(1.10, Number(plan.targetSpeedRatio) || 1));
  const masterVol = Math.max(0.001, usePlayerStore.getState().volume ?? 1);
  const outGain = outgoingTag === 'A' ? gainA : gainB;
  const inGain = incomingTag === 'A' ? gainA : gainB;

  try {
    ensureAudioNodes();
    if (!audioCtx) initAudioContext();
    connectNodesToAudioContext();
    if (audioCtx && audioCtx.state === 'suspended') {
      try { await audioCtx.resume(); } catch {}
    }
    if (myGen !== playbackGenRef.current) {
      isStartingCrossfade = false;
      return;
    }
    if (standby.readyState < 2) {
      await waitForAudioCanPlay(standby, 4000);
    }
    if (myGen !== playbackGenRef.current) {
      isStartingCrossfade = false;
      return;
    }
    if (standby.readyState < 2 || standby.error) {
      isStartingCrossfade = false;
      return;
    }

    const applyEntry = () => {
      applyPreservedPlaybackRate(standby, rate);
      try {
        if (Math.abs((standby.currentTime || 0) - entrySec) > 0.15) {
          standby.currentTime = entrySec;
        }
      } catch {}
    };
    standby.muted = false;
    standby.volume = 1.0;
    applyEntry();

    if (audioCtx && inGain) {
      const now = audioCtx.currentTime;
      inGain.gain.cancelScheduledValues(now);
      inGain.gain.setValueAtTime(0.0001, now);
    }

    void invokeSolstice('engine_solstice_handoff', {
      nextUrl: standby.src || preloadedNext?.url || '',
      nextTrackId,
      entryPositionSecs: entrySec,
      overlapSecs: overlapSec,
      playbackRate: rate,
      targetDeck: incomingTag === 'A' ? 0 : 1,
    });

    try {
      await standby.play();
    } catch {}
    if (myGen !== playbackGenRef.current) {
      isStartingCrossfade = false;
      return;
    }
    if (standby.paused) {
      isStartingCrossfade = false;
      return;
    }

    isCrossfading = true;
    isStartingCrossfade = false;
    if (crossfadeTimeout) {
      clearTimeout(crossfadeTimeout);
      crossfadeTimeout = null;
    }
    if (crossfadeRaf) {
      cancelAnimationFrame(crossfadeRaf);
      crossfadeRaf = null;
    }
    currentActive = incomingTag;
    activeDeckRef.current = incomingTag;
    lastTransitionTimestamp = Date.now();
    applyEntry();

    if (audioCtx && outGain && inGain) {
      const now = audioCtx.currentTime;
      outGain.gain.cancelScheduledValues(now);
      outGain.gain.setValueAtTime(masterVol, now);
      outGain.gain.linearRampToValueAtTime(0.0001, now + overlapSec);
      inGain.gain.cancelScheduledValues(now);
      inGain.gain.setValueAtTime(0.0001, now);
      inGain.gain.linearRampToValueAtTime(masterVol, now + overlapSec);
    }

    // Promote Track B in UI/Queue without reloading or resetting its intro position.
    currentLoadedTrackId = nextTrackId;
    isAdvancingViaCrossfade = true;
    usePlayerStore.getState().advanceToPreloadedTrack(nextTrack);
    isAdvancingViaCrossfade = false;
    solsticeActiveTransitionGen = plan.generation ?? solsticePrepGeneration;
    useSolsticeStore.getState().setActiveSolsticeMixTelemetry({
      trackAId: currentTrackId || plan.trackAId || '',
      trackBId: nextTrackId,
      generation: plan.generation ?? solsticePrepGeneration,
      mode: plan.mode === 'phaseMix' ? 'phaseMix' : 'beatLock',
      triggerPositionMs: Number(plan.triggerPositionMs) || 0,
      overlapDurationSec: overlapSec,
      compactBadgeLabel: plan.compactBadgeLabel || 'Solstice Mix',
    });
    void invokeSolstice('solstice_touch_activity');

    crossfadeTimeout = setTimeout(() => {
      crossfadeTimeout = null;
      if (audioCtx && inGain && outGain) {
        const t = audioCtx.currentTime;
        inGain.gain.cancelScheduledValues(t);
        inGain.gain.setValueAtTime(masterVol, t);
        outGain.gain.cancelScheduledValues(t);
        outGain.gain.setValueAtTime(0.0001, t);
      }
      standby.volume = 1.0;
      standby.muted = false;
      rampDeckRateToUnity(standby, 900);
      void invokeSolstice('engine_reset_playback_rate');
      try {
        prevActive.pause();
        prevActive.currentTime = 0;
        applyPreservedPlaybackRate(prevActive, 1.0);
        prevActive.removeAttribute('src');
        prevActive.load();
      } catch {}
      isCrossfading = false;
      solsticeActiveTransitionGen = null;
      preloadedNext = null;
      warmedUpTrackId = null;
      standbyPrimedTrackId = null;
      standbyPrimedTimestamp = 0;
      skipNextFetchForTrackId = nextTrackId;
      const store = useSolsticeStore.getState();
      store.setActiveSolsticeMixTelemetry(null);

      if (usePlayerStore.getState().transitionMode === 'solstice') {
        solsticePrepGeneration += 1;
        solsticePlanCache = null;
        solsticePlanInflightKey = null;
        solsticeFailedPairs.clear();
        solsticeTimedOutKeys.clear();
        const latest = usePlayerStore.getState();
        const upcoming = latest.queue[latest.currentIndex + 1];
        if (upcoming && !useListenTogetherStore.getState().isInRoom && getTrackId(upcoming) !== nextTrackId) {
          store.setSolsticeConsumerStatus('SOLSTICE \u00b7 ANALYZING');
          warmupStandbyTrack(upcoming, { isSoleStandby: true });
          checkAndPreloadNextTrack();
          armSolsticePlanForCurrentState(latest.currentTrack, upcoming);
        } else {
          store.setSolsticeConsumerStatus(null);
        }
      } else {
        store.clearSolsticeState();
      }
      void invokeSolstice('solstice_touch_activity');
    }, overlapSec * 1000 + 60);
  } catch {
    isStartingCrossfade = false;
    isCrossfading = false;
    resetAllDeckRates();
  }
}

/** Perform Seamless Crossfade to Next Track */
async function performCrossfade(nextTrack: Track, xfadeSec: number) {
  const currentTrack = usePlayerStore.getState().currentTrack;
  const currentTrackId = currentTrack ? getTrackId(currentTrack) : null;
  const nextTrackId = getTrackId(nextTrack);

  if (!nextTrackId || nextTrackId === currentTrackId) {
    return;
  }

  if (
    isCrossfading ||
    isStartingCrossfade ||
    isChangingTrack ||
    (currentTrackId && crossfadeTriggeredForTrackIdRef.current === currentTrackId)
  ) {
    return;
  }

  const prevActive = getActiveAudio();
  const standby = getStandbyAudio();
  if (!prevActive || !standby) {
    if (!isJamFollowerLocked()) {
      usePlayerStore.getState().nextTrack();
    }
    return;
  }

  // Prevent crossfading if standby and active point to the exact same audio stream
  if (standby.src && prevActive.src && standby.src === prevActive.src) {
    return;
  }

  // If standby deck is already preloaded with nextTrack AND buffered (readyState >= 2), launch crossfade!
  const isStandbyPrimed =
    (preloadedNext?.trackId === nextTrackId || standbyPrimedTrackId === nextTrackId) &&
    Boolean(standby.src) &&
    !standby.error &&
    standby.readyState >= 2;

  if (!isStandbyPrimed) {
    // Standby deck is not buffered. DO NOT block waiting on slow network resolution while track ends!
    // Let onEnded handle the transition cleanly.
    console.log('[Crossfade] Standby deck not buffered/primed for', nextTrack.title, '(readyState:', standby.readyState, '). Aborting crossfade to allow onEnded clean transition.');
    return;
  }

  // Synchronously latch per track BEFORE any await
  if (currentTrackId) {
    crossfadeTriggeredForTrackIdRef.current = currentTrackId;
  }
  isStartingCrossfade = true;
  const myGen = ++playbackGenRef.current;
  try {
    const liveCrossfadeSec = usePlayerStore.getState().crossfadeDuration ?? xfadeSec ?? 5;
    const masterVol = usePlayerStore.getState().volume ?? 1;

    await startEqualPowerCrossfade(prevActive, standby, nextTrack, liveCrossfadeSec, masterVol, myGen);
  } catch (err) {
    console.warn('[Crossfade] Error starting crossfade:', err);
  } finally {
    isStartingCrossfade = false;
    const outgoing = getActiveAudio();
    if (!isCrossfading && outgoing?.ended && usePlayerStore.getState().isPlaying && !isJamFollowerLocked()) {
      usePlayerStore.getState().nextTrack();
    }
  }
}

/** Attach listeners ONCE globally to persistent audio nodes */
function ensureGlobalListeners() {
  if (typeof window === 'undefined' || listenersAttached) return;
  ensureAudioNodes();
  initAudioContext();
  if (!audioA || !audioB) return;
  listenersAttached = true;
  ensureStoreSubscriptions();

  // Pass 4: Solstice power/network guardrail evaluator + Sleep Timer audio hooks
  void getCachedSystemPowerState();
  setSolsticeGuardrailEvaluator((ctx) => {
    const policy = useUIStore.getState().solsticeMeteredDataPolicy || 'always';
    const requiresNetworkBytes = ctx.requiresNetworkBytes !== false;
    const verdict = evaluateSolsticeGuardrailSync({ policy, requiresNetworkBytes });
    return verdict.allow ? true : { allow: false, reason: verdict.reason || 'GUARDRAIL' };
  });
  setMasterSleepAttenuationProvider(() => useSleepTimerStore.getState().fadeMultiplier);
  registerSleepTimerAudioHooks({
    cancelSolsticeAndStandbyDeck: (reason) => cancelSolsticeAndStandbyDeck(reason || 'sleep_timer'),
    applyMasterAttenuation: () => applyMasterAttenuation(),
  });
  if (typeof window !== 'undefined' && !(window as any).__meloSolsticePowerPoll) {
    (window as any).__meloSolsticePowerPoll = true;
    setInterval(() => {
      if (usePlayerStore.getState().transitionMode === 'solstice') {
        void getCachedSystemPowerState({ forceRefresh: true });
      }
    }, 20000);
  }

  // Continuous Playback Watchdog (Guarantees song progression and crossfade on chunked/yt-dlp streams)
  if (!(window as any).__meloWatchdogActive) {
    (window as any).__meloWatchdogActive = true;
    setInterval(() => {
      const { currentTrack, isPlaying, queue, currentIndex, repeatMode, crossfadeDuration, queueSource, transitionMode } = usePlayerStore.getState();
      if (!isPlaying || !currentTrack) return;
      if (isChangingTrack) return;
      const xfadeSec = Math.max(0, crossfadeDuration || 0);
      const sleepWatchTimer = useSleepTimerStore.getState();
      const sleepWatchBlock = shouldSuppressTransitionForSleep(
        sleepWatchTimer,
        Math.max(0, ((usePlayerStore.getState().currentTrack?.duration || 0) - (getActiveAudio()?.currentTime || 0)) * 1000),
        Math.max(xfadeSec * 1000, 8000)
      );

      // Auto-recover stuck crossfade if it exceeds the crossfade duration plus safety margin
      if (isCrossfading || isStartingCrossfade) {
        const maxCrossfadeMs = Math.max(16000, (xfadeSec + 6) * 1000);
        if (Date.now() - lastTransitionTimestamp > maxCrossfadeMs) {
          console.warn(`[Watchdog] Stuck crossfade detected (>${maxCrossfadeMs}ms). Forcing reset.`);
          isCrossfading = false;
          isStartingCrossfade = false;
          if (crossfadeTimeout) {
            clearTimeout(crossfadeTimeout);
            crossfadeTimeout = null;
          }
          if (crossfadeVolumeInterval) {
            clearInterval(crossfadeVolumeInterval);
            crossfadeVolumeInterval = null;
          }
          if (audioCtx) {
            const now = audioCtx.currentTime;
            const activeGain = currentActive === 'A' ? gainA : gainB;
            const idleGain = currentActive === 'A' ? gainB : gainA;
            const vol = usePlayerStore.getState().volume;
            activeGain?.gain.cancelScheduledValues(now);
            activeGain?.gain.setValueAtTime(vol, now);
            idleGain?.gain.cancelScheduledValues(now);
            idleGain?.gain.setValueAtTime(0.0001, now);
          }
        }
        // Strict guard: Do NOT mutate deck pointers or trigger track skips during crossfade!
        return;
      }

      const active = getActiveAudio();
      if (!active) return;

      const cur = active.currentTime || 0;
      const elDur = (active.duration && !isNaN(active.duration) && isFinite(active.duration) && active.duration > 0)
        ? active.duration
        : (currentTrack.duration || 0);

      const now = Date.now();
      if (now - lastTransitionTimestamp < 2500) return;

      const isQueueLoopable = repeatMode === 'all' || queueSource?.type === 'favorites' || queueSource?.type === 'playlist';
      const nextTrack = queue[currentIndex + 1] || (isQueueLoopable && queue.length > 0 ? queue[0] : null);

      // 1. Crossfade trigger check in watchdog (disabled while in Jam Room)
      const isInJamRoom = useListenTogetherStore.getState().isInRoom;
      const isSeeking = active.seeking || (Date.now() - lastSeekAtRef.current < 800);
      const canTriggerWatchdogXfade =
        transitionMode !== 'solstice' &&
        !sleepWatchBlock &&
        !isInJamRoom &&
        !isSeeking &&
        repeatMode !== 'one' &&
        xfadeSec > 0 &&
        nextTrack &&
        !isCrossfading &&
        !isStartingCrossfade &&
        (
          (elDur >= (xfadeSec + 2) && cur >= 5 && cur >= elDur - xfadeSec) ||
          (elDur === 0 && cur >= 30 && active.ended)
        );

      if (canTriggerWatchdogXfade) {
        performCrossfade(nextTrack, xfadeSec);
        return;
      }

      // 2. Track completion watchdog (guarantees progression even if onEnded is swallowed by the browser)
      if (!isCrossfading && cur >= 20) {
        const isAudioEnded = active.ended;
        const isNearDurationEnd = elDur >= 10 && (
          cur >= elDur - 0.5 ||
          (cur >= elDur * 0.98 && active.paused && isPlaying)
        );
        if (isAudioEnded || isNearDurationEnd) {
          console.log(`[Watchdog] Track completed naturally (cur: ${cur.toFixed(1)}s / dur: ${elDur.toFixed(1)}s). Advancing track.`);
          markActivePlayCompleted(usePlayerStore.getState().currentTrack);
          lastTransitionTimestamp = Date.now();
          if (isInJamRoom) {
            void listenTogetherRelay.handleJamTrackEnded();
            return;
          }
          if (repeatMode === 'one') {
            if (activePlayFeedback) {
              activePlayFeedback.completed = false;
              activePlayFeedback.maxTimeSec = 0;
            }
            active.currentTime = 0;
            active.play().catch(() => {});
            useAudioStateStore.setState({ currentTime: 0 });
          } else {
            usePlayerStore.getState().nextTrack();
          }
        }
      }
    }, 400);
  }

  // Lightweight Background Playback Watchdog (2.5s poll: re-resolves stream if currentTime freezes >= 7s while playing)
  if (!(window as any).__meloPlaybackStallWatchdogActive) {
    (window as any).__meloPlaybackStallWatchdogActive = true;
    let stallState: {
      trackId: string;
      lastTime: number;
      lastMovedAt: number;
      recoveries: number;
      isRecovering: boolean;
    } | null = null;

    setInterval(() => {
      const { currentTrack, isPlaying } = usePlayerStore.getState();
      if (!isPlaying || !currentTrack || isChangingTrack || isCrossfading || isStartingCrossfade) {
        if (stallState) {
          stallState.lastMovedAt = Date.now();
        }
        return;
      }

      const isLive = Boolean(
        (currentTrack as any)?.isLiveRadio || currentTrack.provider === 'radio'
      );
      if (isLive) return;

      const active = getActiveAudio();
      if (!active || active.ended || !active.src) return;

      const now = Date.now();
      if (active.seeking || now - lastSeekAtRef.current < 2000 || now - lastTransitionTimestamp < 3000) {
        if (stallState) {
          stallState.lastTime = active.currentTime || 0;
          stallState.lastMovedAt = now;
        }
        return;
      }

      const trackId = getTrackId(currentTrack);
      const cur = active.currentTime || 0;
      if (!trackId) return;

      if (!stallState || stallState.trackId !== trackId) {
        stallState = {
          trackId,
          lastTime: cur,
          lastMovedAt: now,
          recoveries: 0,
          isRecovering: false,
        };
        return;
      }

      if (stallState.isRecovering) return;

      if (Math.abs(cur - stallState.lastTime) >= 0.25) {
        stallState.lastTime = cur;
        stallState.lastMovedAt = now;
        return;
      }

      const isMidTrackStall = cur > 2;
      const stallThresholdMs = isMidTrackStall ? 8000 : 6000;
      if (now - stallState.lastMovedAt < stallThresholdMs) {
        return;
      }

      if (stallState.recoveries >= 2) {
        stallState = null;
        const failState = playbackFailureBreaker.recordFailure();
        if (failState.tripped) {
          usePlayerStore.getState().setIsPlaying(false);
          useAudioStateStore.setState({ isLoading: false });
          showPlaybackInterruptedRetryBanner();
        } else if (!isJamFollowerLocked()) {
          console.warn('[PlaybackWatchdog] Frozen after 2 recovery attempts. Advancing to next track.');
          usePlayerStore.getState().nextTrack();
        }
        return;
      }

      stallState.recoveries += 1;
      stallState.isRecovering = true;
      stallState.lastMovedAt = now;

      if (stallState.recoveries >= 2) {
        networkTransportRegistry.resetNetworkTransport();
      }

      const frozenTime = cur;
      const myGen = playbackGenRef.current;
      const targetTrack = currentTrack;
      const currentTracker = stallState;

      console.warn(
        `[PlaybackWatchdog] Playback frozen at ${frozenTime.toFixed(1)}s for >=${stallThresholdMs}ms (attempt ${currentTracker.recoveries}/2). Re-resolving stream...`
      );

      YoutubeStreamProvider.invalidateCachedStream(targetTrack);
      resolveStreamUrl({ ...targetTrack, streamUrl: undefined, audioUrl: undefined })
        .then((freshUrl) => {
          const el = getActiveAudio();
          if (
            freshUrl &&
            el &&
            playbackGenRef.current === myGen &&
            getTrackId(usePlayerStore.getState().currentTrack) === trackId
          ) {
            setAudioSrc(el, freshUrl);
            el.load();
            const onRecoveredCanPlay = () => {
              el.removeEventListener('canplay', onRecoveredCanPlay);
              try {
                if (frozenTime > 0 && isFinite(frozenTime)) {
                  el.currentTime = frozenTime;
                }
              } catch {}
              if (usePlayerStore.getState().isPlaying) {
                el.play().catch(() => {});
              }
            };
            el.addEventListener('canplay', onRecoveredCanPlay, { once: true });
          }
        })
        .catch(() => {})
        .finally(() => {
          currentTracker.isRecovering = false;
          currentTracker.lastMovedAt = Date.now();
        });
    }, 2500);
  }

  // Global Spacebar Play/Pause shortcut handler
  window.addEventListener('keydown', (e: KeyboardEvent) => {
    if (e.code === 'Space') {
      const activeEl = document.activeElement;
      const tagName = activeEl?.tagName?.toLowerCase();
      const isEditable =
        tagName === 'input' ||
        tagName === 'textarea' ||
        (activeEl as HTMLElement)?.isContentEditable;

      // Do not intercept if user is typing into an input field or textarea
      if (isEditable) return;

      // Prevent browser page scroll
      e.preventDefault();

      const { currentTrack, isPlaying, setIsPlaying } = usePlayerStore.getState();
      if (currentTrack) {
        setIsPlaying(!isPlaying);
      }
    }
  });

  // Global user interaction un-suspend listeners to guarantee AudioContext is immediately unlocked
  const unlockAudioContext = () => {
    if (!audioCtx) initAudioContext();
    if (audioCtx && audioCtx.state === 'suspended') {
      audioCtx.resume().catch(() => {});
    }
  };
  window.addEventListener('pointerdown', unlockAudioContext, { passive: true, capture: true });
  window.addEventListener('click', unlockAudioContext, { passive: true, capture: true });
  window.addEventListener('keydown', unlockAudioContext, { passive: true, capture: true });
  window.addEventListener('touchstart', unlockAudioContext, { passive: true, capture: true });
  window.addEventListener('beforeunload', () => maybeSaveSessionSnapshot(true));

  const setupNodeListeners = (el: HTMLAudioElement, tag: 'A' | 'B') => {
    const deck = tag;
    const isThisActive = () => deck === activeDeckRef.current && currentActive === deck;

    const updateDurationIfValid = (targetDuration?: number) => {
      const val = targetDuration !== undefined ? targetDuration : el.duration;
      if (val && !isNaN(val) && isFinite(val) && val > 0) {
        useAudioStateStore.setState((prev) => (Math.abs(prev.duration - val) > 0.5 ? { duration: val } : {}));
      }
    };

    const onLoadedMetadata = () => {
      meloLog('AUDIO_EVENT', {
        event: 'loadedmetadata',
        deck: tag,
        duration: el.duration,
        src: el.src ? el.src.slice(0, 100) : '',
      });
      if (isThisActive()) {
        const curDur = el.duration;
        const currentTr = usePlayerStore.getState().currentTrack;
        const expectedDur = currentTr?.duration || 0;
        // Safety guard: if audio duration is <= 35s while expected is >= 60s,
        // it means a preview was loaded. Intercept and resolve full 320k stream immediately!
        if (curDur > 0 && curDur <= 35 && expectedDur >= 60 && !(el as any).__previewBypassAttempted) {
          (el as any).__previewBypassAttempted = true;
          console.warn(`[AudioPlayer] 30s preview stream detected (${curDur.toFixed(1)}s vs expected ${expectedDur}s). Re-resolving full audio stream...`);
          if (currentTr) {
            import('../lib/providers/DirectMusicProvider').then(async ({ DirectMusicProvider }) => {
              const fullUrl = await DirectMusicProvider.resolveDirectAudioUrl({ ...currentTr, audioUrl: '' });
              if (fullUrl && isThisActive() && el.src !== fullUrl) {
                setAudioSrc(el, fullUrl);
                el.load();
                if (usePlayerStore.getState().isPlaying) {
                  el.play().catch(() => {});
                }
              }
            }).catch(() => {});
          }
        }
        updateDurationIfValid();
      }
    };

    const onDurationChange = () => {
      if (isThisActive()) updateDurationIfValid();
    };

    const onLoadedData = () => {
      if (isThisActive()) {
        updateDurationIfValid();
        useAudioStateStore.setState({ currentTime: el.currentTime || 0 });
      }
    };

    const onTimeUpdate = () => {
      if (deck !== activeDeckRef.current) return;
      if (!isThisActive()) return;
      maybeSaveSessionSnapshot(false);
      if (el.currentTime > 0) {
        clearPlaybackStallTimer();
      }

      const currentTr = usePlayerStore.getState().currentTrack;
      const isLive = Boolean((currentTr as any)?.isLiveRadio || currentTr?.provider === 'radio' || !isFinite(el.duration));
      if (isLive) {
        return;
      }

      const currentSec = el.currentTime || 0;
      const totalSec = (el.duration && !isNaN(el.duration) && isFinite(el.duration) && el.duration > 0)
        ? el.duration
        : (usePlayerStore.getState().currentTrack?.duration || 0);

      const remainSec = totalSec > 0 ? totalSec - currentSec : 999;
      const progressRatio = totalSec > 0 ? currentSec / totalSec : 0;

      // Proactive Lookahead & Standby Pre-Buffering (at >= 60% progress OR <= 35s remaining)
      if (progressRatio >= 0.60 || remainSec <= 35) {
        const queueState = usePlayerStore.getState();
        const upcomingNext = queueState.queue[queueState.currentIndex + 1];
        const upcomingId = upcomingNext ? getTrackId(upcomingNext) : null;
        if (!preloadedNext || (upcomingId && preloadedNext.trackId !== upcomingId)) {
          checkAndPreloadNextTrack();
        }
      }

      const cur = el.currentTime || 0;
      const elDur = (el.duration && !isNaN(el.duration) && isFinite(el.duration) && el.duration > 0)
        ? el.duration
        : (usePlayerStore.getState().currentTrack?.duration || 0);

      // State update removed to decouple clock from React re-renders.
      // Components will use requestAnimationFrame and getCurrentAudioTime() instead.

      const now = Date.now();
      // Guard: strictly ignore crossfade triggers during post-transition cooldown or early playback
      if (now - lastTransitionTimestamp < 3000 || cur < 15) {
        return;
      }

      const { queue, currentIndex, crossfadeDuration, volume, repeatMode, queueSource, transitionMode } = usePlayerStore.getState();
      const xfadeSec = Math.max(0, crossfadeDuration || 0);

      // ── 0. Log Play History (after 30s or 50% of song) & Taste Completion (>80%) ──
      const currentTrack = usePlayerStore.getState().currentTrack;
      const currentTrackId = currentTrack ? getTrackId(currentTrack) : null;
      if (currentTrack && currentTrackId) {
        if (!activePlayFeedback || activePlayFeedback.trackId !== currentTrackId) {
          initActivePlayFeedback(currentTrack);
        }
        if (activePlayFeedback) {
          activePlayFeedback.maxTimeSec = Math.max(activePlayFeedback.maxTimeSec, cur);
          if (elDur > 0) {
            activePlayFeedback.durationSec = Math.max(activePlayFeedback.durationSec, elDur);
          }
          if (elDur > 0 && cur >= elDur * 0.8 && !activePlayFeedback.completed) {
            markActivePlayCompleted(currentTrack);
          }
        }
      }
      if (currentTrackId && currentTrackId !== loggedTrackId) {
        if (elDur > 0 && cur >= Math.min(30, elDur * 0.5)) {
          loggedTrackId = currentTrackId;
          const isTauriDesktop = typeof window !== 'undefined' && Boolean((window as any).__TAURI_INTERNALS__ || (window as any).__TAURI__);
          if (isTauriDesktop) {
            import('../lib/sqliteBridge').then(({ sqliteAddHistory }) => {
              if (currentTrack) sqliteAddHistory(currentTrack).catch(() => {});
            }).catch(() => {});
          } else {
            api.post('/history', currentTrack).catch(() => {});
          }
        }
      }

      // ── 1. Just-In-Time Next-Track Standby Socket Priming (at d - Math.max(25, xfadeSec + 15) OR >= 75% progress) ──
      const isJamActive = useListenTogetherStore.getState().isInRoom;
      const warmupLeadSec = Math.max(25, xfadeSec + 15);
      const passedThreshold =
        (elDur > warmupLeadSec + 5 && cur >= elDur - warmupLeadSec) ||
        (elDur > 10 && cur / elDur >= 0.75) ||
        (elDur === 0 && cur >= 30);
      if (passedThreshold) {
        const nextJamItem = isJamActive ? useListenTogetherStore.getState().jamQueue[0] : null;
        const nextTrack = nextJamItem
          ? ({
              id: String(nextJamItem.track.providerTrackId || nextJamItem.track.id || ''),
              providerTrackId: String(nextJamItem.track.providerTrackId || nextJamItem.track.id || ''),
              title: nextJamItem.track.title,
              artist: nextJamItem.track.artist,
              album: nextJamItem.track.album || '',
              albumArt: nextJamItem.track.albumArt || nextJamItem.track.coverUrl || nextJamItem.track.thumbnail || '',
              duration: Number(nextJamItem.track.duration) || 0,
              provider: (nextJamItem.track.source || nextJamItem.track.provider || 'youtube') as any,
              isStreamable: true,
              explicit: false,
            } as Track)
          : queue[currentIndex + 1];
        const nextId = nextTrack ? getTrackId(nextTrack) : '';
        const standby = getStandbyAudio();
        const isStale = Date.now() - standbyPrimedTimestamp > 45000;
        if (nextTrack && nextId && (!standby?.src || nextId !== warmedUpTrackId || isStale)) {
          warmedUpTrackId = nextId;
          warmupStandbyTrack(nextTrack, { isSoleStandby: !isJamActive });
        }
      }

      // ── 2. Osmosis Seamless Overlapping Crossfade (at duration - crossfadeDuration) ──
      // Transition-aware Sleep Timer: suppress Solstice/Crossfade/Osmosis and disarm Deck B.
      const sleepTimerState = useSleepTimerStore.getState();
      const remainingTrackMsForSleep = elDur > 0 ? Math.max(0, (elDur - cur) * 1000) : 999000;
      const blockCrossfadeForSleep = shouldSuppressTransitionForSleep(
        sleepTimerState,
        remainingTrackMsForSleep,
        Math.max(xfadeSec * 1000, 8000)
      );
      if (blockCrossfadeForSleep) {
        const solState = useSolsticeStore.getState();
        if (solState.activeSolsticeMixTelemetry || solState.solsticeConsumerStatus || solsticePlanCache) {
          cancelSolsticeAndStandbyDeck('sleep_timer');
        }
      }

      const isQueueLoopable = repeatMode === 'all' || queueSource?.type === 'favorites' || queueSource?.type === 'playlist';
      const nextTrack = queue[currentIndex + 1] || (isQueueLoopable && queue.length > 0 ? queue[0] : null);

      // ── 2b. Solstice Early Planning & Early Handoff (at plan.triggerPositionMs) ──
      if (
        transitionMode === 'solstice' &&
        nextTrack &&
        repeatMode !== 'one' &&
        !blockCrossfadeForSleep &&
        !isCrossfading &&
        !isStartingCrossfade
      ) {
        const remainingMs = Math.max(0, (elDur - cur) * 1000);
        const curTrack = usePlayerStore.getState().currentTrack;
        const curId = curTrack ? getTrackId(curTrack) : '';
        const nextId = getTrackId(nextTrack);
        if (curTrack && curId && nextId && curId !== nextId) {
          if (cur >= 4 && remainingMs > 4000) {
            armSolsticePlanForCurrentState(curTrack, nextTrack, Math.round(remainingMs / 1000));
          }
          const gen = solsticePrepGeneration;
          const planKey = `${curId}::${nextId}::${gen}`;
          const locked = solsticePlanCache && solsticePlanCache.key === planKey ? solsticePlanCache.plan : null;
          if (locked) {
            const triggerMs = Math.max(0, Number(locked.triggerPositionMs) || 0);
            const overlapMs = Math.max(1000, Number(locked.overlapDurationMs) || xfadeSec * 1000);
            const fallbackTriggerMs = elDur > 0 ? Math.max(0, elDur * 1000 - overlapMs) : triggerMs;
            const effectiveTriggerMs = triggerMs > 0 ? triggerMs : fallbackTriggerMs;
            if (cur * 1000 >= effectiveTriggerMs && solsticeActiveTransitionGen === null) {
              void performSolsticeTransition(nextTrack, locked);
            }
          } else if (
            elDur > 0 &&
            xfadeSec > 0 &&
            solsticeFailedPairs.has(`${curId}::${nextId}`) &&
            cur >= Math.max(5, elDur - xfadeSec)
          ) {
            performCrossfade(nextTrack, xfadeSec);
          }
        }
      }

      const isSeeking = el.seeking || (Date.now() - lastSeekAtRef.current < 800);
      const canTriggerOsmosis =
        transitionMode !== 'solstice' &&
        !isSeeking &&
        repeatMode !== 'one' &&
        xfadeSec > 0 &&
        nextTrack &&
        !isCrossfading &&
        !isStartingCrossfade &&
        !blockCrossfadeForSleep &&
        (
          (elDur >= (xfadeSec + 2) && cur >= 5 && cur >= elDur - xfadeSec) ||
          (elDur === 0 && cur >= 35 && el.ended)
        );

      if (canTriggerOsmosis) {
        performCrossfade(nextTrack, xfadeSec);
      }
    };

    const onEnded = () => {
      // STRICT: Inactive audio decks must NEVER advance the track or hijack currentActive!
      if (deck !== activeDeckRef.current) return;
      if (!isThisActive()) return;

      // Ignore ended while user is scrubbing
      if (el.seeking || (Date.now() - lastSeekAtRef.current < 800)) return;

      // During active crossfade, never advance the track — crossfade owns the transition lifecycle
      if (isCrossfading || isStartingCrossfade) return;

      const now = Date.now();
      // Guard: ignore duplicate ended events within 2000ms of transition (covers crossfade handoff)
      if (now - lastTransitionTimestamp < 2000) return;

      const elDur = (el.duration && !isNaN(el.duration) && isFinite(el.duration) && el.duration > 0)
        ? el.duration
        : (usePlayerStore.getState().currentTrack?.duration || 0);

      const cur = el.currentTime || 0;

      // ── Natural End vs Premature Stream Drop Protection ──
      // An audio element reaching the HTML5 'ended' event has naturally concluded if:
      // - It reached within 8s of duration, OR reached 85% of duration
      // - OR if it played for at least 25 seconds (covers metadata duration mismatches and chunked audio)
      const isNaturallyFinished = elDur > 0
        ? (cur >= Math.max(20, elDur - 8) || cur >= elDur * 0.85 || cur >= 25)
        : cur >= 25;

      if (isNaturallyFinished) {
        markActivePlayCompleted(usePlayerStore.getState().currentTrack);
      }

      const isPremature = !isNaturallyFinished && cur < 25;
      if (isPremature) {
        console.warn(`[AudioPlayer] Premature stream cut at ${cur.toFixed(1)}s (dur ~${elDur.toFixed(1)}s). Attempting in-place recovery...`);
        const currentTr = usePlayerStore.getState().currentTrack;
        const attempts = (el as any).__prematureRecoverAttempts || 0;

        // Throttle: don't attempt recovery more than once per 3 seconds to avoid rapid-fire loop
        const lastAttemptTime = (el as any).__prematureLastAttemptTime || 0;
        if (now - lastAttemptTime < 3000 && attempts > 0) {
          console.warn('[AudioPlayer] Recovery throttled — too soon since last attempt.');
          return;
        }

        if (attempts < 3) {
          (el as any).__prematureRecoverAttempts = attempts + 1;
          (el as any).__prematureLastAttemptTime = now;

          const curGen = playbackGenRef.current;
          const retryResume = () => {
            if (currentTr && isThisActive()) {
              resolveStreamUrl(currentTr).then((freshUrl) => {
                if (freshUrl && isThisActive() && curGen === playbackGenRef.current && currentLoadedTrackId === getTrackId(currentTr)) {
                  console.log(`[AudioPlayer] In-place stream recovery with fresh URL at ${cur.toFixed(1)}s:`, freshUrl);
                  setAudioSrc(el, freshUrl);
                  el.load();
                  const onCanPlayOnce = () => {
                    el.removeEventListener('canplay', onCanPlayOnce);
                    try { el.currentTime = cur; } catch {}
                    if (usePlayerStore.getState().isPlaying) {
                      el.play().catch(() => {});
                    }
                  };
                  el.addEventListener('canplay', onCanPlayOnce, { once: true });
                }
              }).catch(() => {});
            }
          };

          try {
            if (el.src && !el.error) {
              el.currentTime = cur;
              if (usePlayerStore.getState().isPlaying) {
                el.play().then(() => {
                  (el as any).__prematureRecoverAttempts = 0;
                  (el as any).__prematureLastAttemptTime = 0;
                }).catch(() => {
                  retryResume();
                });
                return;
              }
            }
          } catch {}
          retryResume();
          return;
        }
        // All 3 recovery attempts exhausted — fall through to advance track
        console.warn('[AudioPlayer] Recovery attempts exhausted. Advancing to next track.');
      }
      (el as any).__prematureRecoverAttempts = 0;
      (el as any).__prematureLastAttemptTime = 0;

      // ── Sleep Timer: transition-aware End of Track / imminent expiry intercept ──
      const sleepState = useSleepTimerStore.getState();
      if (
        sleepState.isActive &&
        shouldSuppressTransitionForSleep(sleepState, 0, 12000)
      ) {
        cancelSolsticeAndStandbyDeck('sleep_track_end');
        useSolsticeStore.getState().setActiveSolsticeMixTelemetry(null);
        usePlayerStore.getState().setIsPlaying(false);
        sleepState.cancelTimer();
        return;
      }

      // ── Jam Room Intercept: isolate personal queue & defer to Host Jam queue / Smart Autoplay ──
      if (useListenTogetherStore.getState().isInRoom) {
        lastTransitionTimestamp = Date.now();
        void listenTogetherRelay.handleJamTrackEnded();
        return;
      }

      // ── Repeat Mode: "one" intercept ──
      const currentRepeatMode = usePlayerStore.getState().repeatMode;
      if (currentRepeatMode === 'one') {
        if (activePlayFeedback) {
          activePlayFeedback.completed = false;
          activePlayFeedback.maxTimeSec = 0;
        }
        el.currentTime = 0;
        el.play().catch(() => {});
        useAudioStateStore.setState({ currentTime: 0 });
        usePlayerStore.getState().setIsPlaying(true);
        lastTransitionTimestamp = Date.now();
        return;
      }

      // ── Gapless 0ms Fallback When crossfadeDuration === 0 (or Standby Pre-buffered) ──
      const { queue, currentIndex, queueSource, volume: masterVol } = usePlayerStore.getState();
      const isLoopable = currentRepeatMode === 'all' || queueSource?.type === 'favorites' || queueSource?.type === 'playlist';
      const nextSong = queue[currentIndex + 1] || (isLoopable && queue.length > 0 ? queue[0] : null);
      const incomingStandby = getStandbyAudio();

      if (incomingStandby && preloadedNext && nextSong && preloadedNext.trackId === getTrackId(nextSong) && incomingStandby.src) {
        console.log('[AudioPlayer] 0ms Gapless Standby deck handoff for:', nextSong.title);
        currentActive = currentActive === 'A' ? 'B' : 'A';
        activeDeckRef.current = currentActive;
        currentLoadedTrackId = getTrackId(nextSong);
        const songToPlay = nextSong;
        preloadedNext = null;
        skipNextFetchForTrackId = getTrackId(songToPlay);

        el.pause();
        el.currentTime = 0;
        el.removeAttribute('src');
        el.load();

        incomingStandby.volume = masterVol ?? 1;
        incomingStandby.play().catch(() => {});

        isAdvancingViaCrossfade = true;
        usePlayerStore.getState().advanceToPreloadedTrack(songToPlay);
        isAdvancingViaCrossfade = false;
        return;
      }

      lastTransitionTimestamp = Date.now();
      console.log('[AudioPlayer] Track ended naturally. Advancing to next track in queue...');
      usePlayerStore.getState().nextTrack();
    };

    const onWaiting = () => {
      meloLog('AUDIO_EVENT', {
        event: 'stalled',
        deck: tag,
        currentTime: el.currentTime,
        src: el.src ? el.src.slice(0, 100) : '',
      });
      if (!isThisActive()) return;
      useAudioStateStore.setState({ isLoading: true });
      if (!playbackStallTimer && usePlayerStore.getState().isPlaying) {
        startPlaybackStallWatchdog(usePlayerStore.getState().currentTrack);
      }
      
      const elDur = (el.duration && !isNaN(el.duration) && isFinite(el.duration) && el.duration > 0)
        ? el.duration
        : (usePlayerStore.getState().currentTrack?.duration || 0);
        
      const cur = el.currentTime || 0;
      const { crossfadeDuration, queue, currentIndex, repeatMode, queueSource } = usePlayerStore.getState();
      const xfadeSec = Math.max(0, crossfadeDuration || 0);
      const isQueueLoopable = repeatMode === 'all' || queueSource?.type === 'favorites' || queueSource?.type === 'playlist';
      const nextTrack = queue[currentIndex + 1] || (isQueueLoopable && queue.length > 0 ? queue[0] : null);

      // If stream stalled within crossfade window and crossfade is enabled, let Osmosis crossfade smoothly! (Disabled in Jam Room)
      if (!useListenTogetherStore.getState().isInRoom && xfadeSec > 0 && !isCrossfading && !isStartingCrossfade && nextTrack && elDur >= (xfadeSec + 2) && cur >= elDur - xfadeSec) {
        console.log(`[AudioPlayer] Stream waiting near end with crossfade enabled. Triggering Osmosis (${xfadeSec}s)...`);
        performCrossfade(nextTrack, xfadeSec);
        return;
      }

      // Stalled-near-end check: ONLY apply when crossfade is disabled (0s) and song reached final 1.2s!
      if (xfadeSec === 0 && cur >= 30 && elDur >= 35 && cur >= elDur * 0.95 && (elDur - cur) <= 1.2 && !isCrossfading && !isStartingCrossfade) {
        if (useListenTogetherStore.getState().isInRoom) {
          void listenTogetherRelay.handleJamTrackEnded();
          return;
        }
        console.warn(`[AudioPlayer] Stream stalled near the end (${cur.toFixed(1)}s / ${elDur}s). Advancing track.`);
        usePlayerStore.getState().nextTrack();
      }
    };

    const syncAudioNodeVolume = () => {
      if (!isThisActive() || isCrossfading || isStartingCrossfade) return;
      const vol = usePlayerStore.getState().volume ?? 1;

      if (audioCtx) {
        el.volume = 1.0;
        if (audioCtx.state === 'suspended') {
          audioCtx.resume().catch(() => {});
        }
        const activeGain = currentActive === 'A' ? gainA : gainB;
        if (activeGain) {
          activeGain.gain.cancelScheduledValues(0);
          activeGain.gain.value = vol;
          activeGain.gain.setValueAtTime(vol, audioCtx.currentTime);
        }
      } else {
        el.volume = vol;
        el.muted = vol === 0;
      }
    };

    const onCanPlay = () => {
      meloLog('AUDIO_EVENT', {
        event: 'canplay',
        deck: tag,
        readyState: el.readyState,
        src: el.src ? el.src.slice(0, 100) : '',
      });
      if (isThisActive()) {
        useAudioStateStore.setState({ isLoading: false });
        updateDurationIfValid();
        syncAudioNodeVolume();
      }
    };

    const onPlaying = () => {
      const successTrackId = usePlayerStore.getState().currentTrack ? getTrackId(usePlayerStore.getState().currentTrack!) : '';
      setTimeout(() => {
        const latest = usePlayerStore.getState().currentTrack;
        if (latest && getTrackId(latest) === successTrackId && !el.paused && (el.currentTime || 0) >= 1.5) {
          playbackFailureBreaker.recordAudioProgress(2000);
        }
      }, 2000);
      meloLog('AUDIO_EVENT', {
        event: 'playing',
        deck: tag,
        currentTime: el.currentTime,
        src: el.src ? el.src.slice(0, 100) : '',
      });
      if (isThisActive()) {
        clearPlaybackStallTimer();
        useAudioStateStore.setState({ isLoading: false });
        updateDurationIfValid();
        syncAudioNodeVolume();

        // Reset single-shot crossfade latch on normal playback
        if (!isCrossfading && !isStartingCrossfade) {
          crossfadeTriggeredForTrackIdRef.current = null;
        }

        // Give clicked songs 100% network & CPU priority:
        // Delay standby Deck B lookahead priming (warmupStandbyTrack / engine_preload_next)
        // by 1.5 SECONDS AFTER active deck reaches playing.
        cancelDelayedPostPlayTasks();
        const playingTrack = usePlayerStore.getState().currentTrack;
        const playingTrackId = playingTrack ? getTrackId(playingTrack) : '';

        delayedPostPlayTimer = setTimeout(() => {
          delayedPostPlayTimer = null;
          const currentState = usePlayerStore.getState();
          const currentTr = currentState.currentTrack;
          const currentTrId = currentTr ? getTrackId(currentTr) : '';
          const active = getActiveAudio();

          // Ensure active deck is still playing and user has not changed/skipped track
          if (
            active &&
            !active.paused &&
            currentTrId === playingTrackId &&
            !isCrossfading &&
            !isStartingCrossfade
          ) {
            // 1. Asynchronously probe available audio sources for the current track
            if (currentTr) {
              probeAvailableSources(currentTr).catch(() => {});
            }

            // 2. Pre-buffer next track on standby deck
            checkAndPreloadNextTrack();
            const nextTrack = currentState.queue[currentState.currentIndex + 1];
            if (nextTrack) {
              warmupStandbyTrack(nextTrack, { isSoleStandby: false });
              import('../lib/providers/YoutubeStreamProvider').then(({ YoutubeStreamProvider }) => {
                YoutubeStreamProvider.warmupQueueStreams(currentState.queue, currentState.currentIndex);
              }).catch(() => {});
            }

            // 3. Background queue pre-warming: pre-resolve stream for track index + 2
            const nextTrack2 = currentState.queue[currentState.currentIndex + 2];
            if (nextTrack2) {
              tryResolveYoutube(nextTrack2, 2000).catch(() => {});
            }
          }
        }, 1000);
      }
    };

    const onError = async () => {
      // Fix "Audio error undefined": immediately return if !el.error || el.error.code == null
      if (!el.error || el.error.code == null) return;
      // Ignore error if element src was cleared or if from inactive/outgoing deck
      if (!el.getAttribute('src')) return;
      if (deck !== activeDeckRef.current) return;
      if (!isThisActive()) return;

      meloLog('AUDIO_EVENT', {
        event: 'error',
        deck: tag,
        code: el.error?.code,
        message: el.error?.message,
        src: el.src ? el.src.slice(0, 100) : '',
      });
      if (!isThisActive()) return;
      useAudioStateStore.setState({ isLoading: false });

      const currentTr = usePlayerStore.getState().currentTrack;
      const trackId = currentTr ? getTrackId(currentTr) : '';
      const lastKnownTime = el.currentTime || useAudioStateStore.getState().currentTime || 0;
      const isPlaying = usePlayerStore.getState().isPlaying;
      const isMelostream = Boolean(el.src && el.src.includes('melostream.localhost'));

      // Corrupted Cached Blob / Localhost Asset Auto-Heal (PIPELINE_ERROR_DECODE code 3 or format error code 4):
      const isCachedBlobOrAsset = Boolean(
        el.src &&
        (el.src.startsWith('blob:') || el.src.includes('asset.localhost') || el.src.startsWith('asset:'))
      );
      if (isCachedBlobOrAsset && (el.error.code === 3 || el.error.code === 4) && currentTr && trackId) {
        console.warn(`[AudioPlayer] Corrupted cache detected for "${currentTr.title}" (code: ${el.error.code}, src: ${el.src.slice(0, 60)}). Evicting corrupted cache and resuming live stream at ${lastKnownTime.toFixed(1)}s`);

        // Evict from IndexedDB blob cache
        evictCachedAudio(trackId).catch(() => {});

        // Evict from Tauri disk cache
        if (typeof window !== 'undefined' && Boolean((window as any).__TAURI_INTERNALS__ || (window as any).__TAURI__)) {
          import('@tauri-apps/api/core').then(({ invoke }) => {
            invoke('delete_cached_audio', { trackId }).catch(() => {});
          }).catch(() => {});
        }

        // Re-resolve live stream from YoutubeStreamProvider (forceRefresh bypasses cache)
        try {
          YoutubeStreamProvider.evictStream(currentTr);
          const freshRes = await YoutubeStreamProvider.getStreamForTrack(currentTr, { forceRefresh: true });
          const freshUrl = freshRes?.streamUrl;
          if (freshUrl && isThisActive()) {
            const playableUrl = await ensurePlayableTauriUrl(freshUrl);
            if (playableUrl) {
              console.log('[AudioPlayer] Live stream auto-heal fallback SUCCEEDED:', playableUrl);
              setAudioSrc(el, playableUrl);
              el.load();
              if (lastKnownTime > 0) {
                try { el.currentTime = lastKnownTime; } catch {}
              }
              if (usePlayerStore.getState().isPlaying) {
                await ensureWebAudioActiveForPlay(el, 'corrupted_cache_heal');
                el.play().catch((e) => console.warn('[AudioPlayer] Auto-heal play failed:', e));
              }
              return; // Suppress error toast!
            }
          }
        } catch (healErr) {
          console.warn('[AudioPlayer] Auto-heal failed:', healErr);
        }
      }

      // Universal Silent Recovery & JioSaavn Fallback for melostream 403 / body read failures:
      const meloRecoveryAttempts = trackId ? (melostreamRecoveryAttemptMap.get(trackId) || 0) : 0;
      if (isMelostream && currentTr && trackId && meloRecoveryAttempts === 0) {
        melostreamRecoveryAttemptMap.set(trackId, 1);
        meloLog('SILENT_RECOVERY_START', { trackId, title: currentTr.title, src: el.src });
        console.warn(`[AudioPlayer] Melostream error on "${currentTr.title}". Initiating silent recovery...`);

        // Step A (Instant Fallback): Try resolving same track via JioSaavn / DirectMusicProvider first
        try {
          const { DirectMusicProvider } = await import('../lib/providers/DirectMusicProvider');
          const directUrl = await DirectMusicProvider.resolveDirectAudioUrl(currentTr);
          if (directUrl) {
            const playableUrl = await ensurePlayableTauriUrl(directUrl);
            if (playableUrl && isThisActive()) {
              console.log('[AudioPlayer] Silent recovery Step A (JioSaavn) SUCCEEDED:', playableUrl);
              meloLog('SILENT_RECOVERY_SUCCESS', { step: 'A_JioSaavn', playableUrl });
              setAudioSrc(el, playableUrl);
              el.load();
              if (lastKnownTime > 0) {
                try { el.currentTime = lastKnownTime; } catch {}
              }
              if (usePlayerStore.getState().isPlaying) {
                await ensureWebAudioActiveForPlay(el, 'silent_recovery_saavn');
                el.play().catch((e) => console.warn('[AudioPlayer] Step A play failed:', e));
              }
              return;
            }
          }
        } catch (err) {
          console.warn('[AudioPlayer] Silent recovery Step A failed:', err);
        }

        // Step B (Fresh Re-Resolve): Evict from YoutubeStreamProvider and Rust cache, re-resolve fresh from yt-dlp
        try {
          const { YoutubeStreamProvider } = await import('../lib/providers/YoutubeStreamProvider');
          YoutubeStreamProvider.evictStream(currentTr);
          const freshRes = await YoutubeStreamProvider.getStreamForTrack(currentTr, { forceRefresh: true });
          const freshUrl = freshRes?.streamUrl;
          if (freshUrl && isThisActive() && freshUrl !== el.src) {
            console.log('[AudioPlayer] Silent recovery Step B (fresh yt-dlp) SUCCEEDED:', freshUrl);
            meloLog('SILENT_RECOVERY_SUCCESS', { step: 'B_ytdlp_fresh', freshUrl });
            setAudioSrc(el, freshUrl);
            el.load();
            if (lastKnownTime > 0) {
              try { el.currentTime = lastKnownTime; } catch {}
            }
            if (usePlayerStore.getState().isPlaying) {
              await ensureWebAudioActiveForPlay(el, 'silent_recovery_ytdlp');
              el.play().catch((e) => console.warn('[AudioPlayer] Step B play failed:', e));
            }
            return;
          }
        } catch (err) {
          console.warn('[AudioPlayer] Silent recovery Step B failed:', err);
        }

        console.warn(`[AudioPlayer] Both Step A and Step B recovery failed for "${currentTr.title}". Showing error toast.`);
      }

      // Mid-Track Stall & Expired-URL Auto-Recovery:
      // If error happened while isPlaying === true and currentTime > 3, seamlessly re-resolve without error toast
      if (currentTr && isPlaying && lastKnownTime > 3) {
        const recovered = await attemptMidTrackRecovery(currentTr, lastKnownTime, el);
        if (recovered) {
          return;
        }
      }

      const mediaErr = el.error;
      const mediaErrCodeMap: Record<number, string> = {
        1: 'MEDIA_ERR_ABORTED',
        2: 'MEDIA_ERR_NETWORK',
        3: 'MEDIA_ERR_DECODE',
        4: 'MEDIA_ERR_SRC_NOT_SUPPORTED',
      };
      const codeName = mediaErr?.code ? (mediaErrCodeMap[mediaErr.code] || `CODE_${mediaErr.code}`) : 'UNKNOWN';

      console.error('[MELO Audio Error]', {
        code: mediaErr?.code,
        codeName,
        message: mediaErr?.message,
        networkState: el.networkState,
        readyState: el.readyState,
        src: el.src,
      });

      import('sonner').then(({ toast }) => {
        toast.error("Connection interrupted. Tap Play to retry or switch sources.", { duration: 5000 });
      }).catch(() => {});

      const runFallbackChain = () => {
        const curPos = el.currentTime || 0;

        // If stream error occurs near the very end of the track, treat it as a natural end.
        const elDur = (el.duration && !isNaN(el.duration) && isFinite(el.duration) && el.duration > 0)
          ? el.duration
          : (usePlayerStore.getState().currentTrack?.duration || 0);
        if (curPos > 0 && elDur > 0 && (elDur - curPos) <= 5) {
          console.log('[AudioPlayer] Stream error near track end. Advancing to next track.');
          if (useListenTogetherStore.getState().isInRoom) {
            void listenTogetherRelay.handleJamTrackEnded();
          } else {
            usePlayerStore.getState().nextTrack();
          }
          return;
        }

        // Mid-song error recovery: if error happened while already deep into playback, attempt in-place resume first!
        if (curPos > 6 && !(el as any).__errorRetried) {
          (el as any).__errorRetried = true;
          console.warn(`[AudioPlayer] Mid-song stream error at ${curPos.toFixed(1)}s. Attempting in-place reconnect...`);
          try {
            el.load();
            el.currentTime = curPos;
            if (usePlayerStore.getState().isPlaying) {
              el.play().catch(() => {});
            }
            return;
          } catch {}
        }

        const isTauriEnv = typeof window !== 'undefined' && Boolean((window as any).__TAURI_INTERNALS__ || (window as any).__TAURI__);
        const { currentTrack, queue, currentIndex, isAutoplayEnabled, nextTrack, setIsPlaying } = usePlayerStore.getState();
        const trackId = currentTrack ? getTrackId(currentTrack) : '';
        const apiUrl = getBaseApiUrl();
        const qParams = new URLSearchParams();
        if (currentTrack?.title) qParams.set('title', currentTrack.title);
        if (currentTrack?.artist) qParams.set('artist', currentTrack.artist);
        const qStr = qParams.toString() ? `?${qParams.toString()}` : '';
        const directProxyUrl = trackId ? `${apiUrl}/music/proxy/youtube/${encodeURIComponent(trackId)}${qStr}` : '';

        const proceedToNextTrackOrPause = () => {
          (el as any).__directResolutionAttempted = false;
          (el as any).__proxyRetryAttempted = false;
          (el as any).__ytdlpRetryAttempted = false;
          (el as any).__errorRetried = false;
          (el as any).__losslessNoCorsRetried = false;
          (el as any).__staleStreamRecovered = false;

          // Circuit breaker: stop auto-skip cascades after 2 consecutive playback failures.
          const failState = playbackFailureBreaker.recordFailure();
          if (failState.tripped) {
            console.warn('[PlaybackBreaker] 2 consecutive failures. Pausing and showing Retry banner.');
            setIsPlaying(false);
            useAudioStateStore.setState({ isLoading: false });
            showPlaybackInterruptedRetryBanner();
            return;
          }

          // If playing in a queue/playlist with multiple tracks, advance to keep listening uninterrupted
          if (queue.length > 1) {
            console.warn('[AudioPlayer] Track failed to stream. Advancing to next track:', currentTrack?.title);
            try {
              import('sonner').then(({ toast }) => {
                toast.error(`Unable to stream "${currentTrack?.title || 'track'}". Playing next song...`, {
                  duration: 3500,
                });
              }).catch(() => {});
            } catch {}
            nextTrack();
          } else {
            console.warn('[AudioPlayer] Playback failed for single track:', currentTrack?.title);
            setIsPlaying(false);
            useAudioStateStore.setState({ isLoading: false });
            try {
              import('sonner').then(({ toast }) => {
                toast.error(`Unable to stream "${currentTrack?.title || 'this track'}". Tap play to retry.`, {
                  duration: 4000,
                });
              }).catch(() => {});
            } catch {}
          }
        };

        // Retry raw external lossless FLAC stream without crossOrigin before failing over
        if (
          usePlayerStore.getState().activeStreamSource === 'lossless_addon' &&
          !(el as any).__losslessNoCorsRetried
        ) {
          (el as any).__losslessNoCorsRetried = true;
          const retryUrl = (trackId && rawExternalLosslessUrls.get(trackId)) || el.src;
          if (retryUrl) {
            console.warn('[AudioPlayer] Retrying external lossless stream without crossOrigin:', retryUrl.slice(0, 80));
            try {
              prepareAudioElementForStream(el, retryUrl, true);
              el.src = retryUrl;
              el.load();
              if (usePlayerStore.getState().isPlaying) {
                el.play().catch(() => {});
              }
              return;
            } catch {}
          }
        }

        // Fallback 0: Direct Standalone CDN resolution (ensures playback on clean machines without localhost:3001)
        if (!(el as any).__directResolutionAttempted && currentTrack) {
          (el as any).__directResolutionAttempted = true;
          const recoveryGen = playbackGenRef.current;
          const recoveryTrackId = trackId;
          import('../lib/providers/DirectMusicProvider').then(async ({ DirectMusicProvider }) => {
            try {
              const directUrl = await DirectMusicProvider.resolveDirectAudioUrl(currentTrack);
              const playableUrl = await ensurePlayableTauriUrl(directUrl);
              if (
                recoveryGen === playbackGenRef.current &&
                currentLoadedTrackId === recoveryTrackId &&
                playableUrl &&
                isThisActive() &&
                el.src !== playableUrl &&
                (!isTauriEnv || !playableUrl.includes('googlevideo.com'))
              ) {
                console.log('[AudioPlayer] Recovered playback using DirectMusicProvider 320k CDN:', playableUrl);
                setAudioSrc(el, playableUrl);
                el.load();
                if (usePlayerStore.getState().isPlaying) {
                  await ensureWebAudioActiveForPlay(el, 'direct_cdn');
                  el.play().catch((e) => console.warn('[AudioPlayer] Direct CDN play failed:', e));
                }
                return;
              }
            } catch {}

            // In Tauri, fall back directly to yt-dlp resolver (NEVER dead localhost:3001)
            if (isTauriEnv) {
              const q = `ytsearch1:${currentTrack.title} ${currentTrack.artist || ''}`.trim();
              import('@tauri-apps/api/core').then(async ({ invoke }) => {
                try {
                  const res = await invoke<any>('resolve_ytdlp_stream', { idOrUrl: q });
                  const url = typeof res === 'string' ? res : res?.url;
                  if (
                    recoveryGen === playbackGenRef.current &&
                    currentLoadedTrackId === recoveryTrackId &&
                    url &&
                    typeof url === 'string' &&
                    url.startsWith('http') &&
                    !url.includes('googlevideo.com') &&
                    isThisActive() &&
                    el.src !== url
                  ) {
                    console.log('[AudioPlayer] Recovered playback using yt-dlp search stream:', url);
                    setAudioSrc(el, url);
                    el.load();
                    if (usePlayerStore.getState().isPlaying) {
                      el.play().catch((e) => console.warn('[AudioPlayer] yt-dlp play failed:', e));
                    }
                    return;
                  }
                } catch {}
                if (recoveryGen === playbackGenRef.current && currentLoadedTrackId === recoveryTrackId) {
                  proceedToNextTrackOrPause();
                }
              }).catch(() => {
                if (recoveryGen === playbackGenRef.current && currentLoadedTrackId === recoveryTrackId) {
                  proceedToNextTrackOrPause();
                }
              });
              return;
            }

            // If on web and direct CDN wasn't found, try backend streaming proxy
            if (!isTauriEnv && directProxyUrl && isThisActive() && el.src !== directProxyUrl) {
              if (recoveryGen === playbackGenRef.current && currentLoadedTrackId === recoveryTrackId) {
                console.log('[AudioPlayer] Falling back to backend proxy with metadata:', directProxyUrl);
                setAudioSrc(el, directProxyUrl);
                el.load();
                if (usePlayerStore.getState().isPlaying) {
                  el.play().catch((e) => console.warn('[AudioPlayer] Proxy retry play failed:', e));
                }
              }
            }
          }).catch(() => {});
          return;
        }

        // Fallback 1: Desktop yt-dlp search query fallback
        if (!(el as any).__ytdlpRetryAttempted && currentTrack && isTauriEnv) {
          (el as any).__ytdlpRetryAttempted = true;
          const recoveryGen = playbackGenRef.current;
          const recoveryTrackId = trackId;
          const q = `ytsearch1:${currentTrack.title} ${currentTrack.artist || ''}`.trim();
          import('@tauri-apps/api/core').then(async ({ invoke }) => {
            try {
              const res = await invoke<any>('resolve_ytdlp_stream', { idOrUrl: q });
              const url = typeof res === 'string' ? res : res?.url;
              if (
                recoveryGen === playbackGenRef.current &&
                currentLoadedTrackId === recoveryTrackId &&
                url &&
                typeof url === 'string' &&
                url.startsWith('http') &&
                !url.includes('googlevideo.com') &&
                isThisActive() &&
                el.src !== url
              ) {
                console.log('[AudioPlayer] Recovered playback using yt-dlp search stream:', url);
                setAudioSrc(el, url);
                el.load();
                if (usePlayerStore.getState().isPlaying) {
                  el.play().catch((e) => console.warn('[AudioPlayer] yt-dlp play failed:', e));
                }
                return;
              }
            } catch {}
            if (recoveryGen === playbackGenRef.current && currentLoadedTrackId === recoveryTrackId) {
              proceedToNextTrackOrPause();
            }
          }).catch(() => {
            if (recoveryGen === playbackGenRef.current && currentLoadedTrackId === recoveryTrackId) {
              proceedToNextTrackOrPause();
            }
          });
          return;
        }

        // Fallback 2: If on Web, try streaming proxy once
        if (!isTauriEnv && !(el as any).__proxyRetryAttempted && directProxyUrl && el.src !== directProxyUrl) {
          (el as any).__proxyRetryAttempted = true;
          console.log('[AudioPlayer] Attempting fallback to backend streaming proxy:', directProxyUrl);
          setAudioSrc(el, directProxyUrl);
          el.load();
          if (usePlayerStore.getState().isPlaying) {
            el.play().catch((playErr) => {
              console.warn('[AudioPlayer] Proxy retry play blocked or failed:', playErr.message);
            });
          }
          return;
        }

        proceedToNextTrackOrPause();
      };

      // ── Automatic Expired Stream Recovery (Sleep / Stale Token Handoff) ──
      // When a user pauses a song on Windows for 30+ minutes or laptop sleeps,
      // CDN stream URLs expire triggering HTML5 error (code 2=NETWORK, 3=DECODE, 4=SRC_NOT_SUPPORTED).
      // Automatically evict from memoryStreamCache, re-resolve a fresh stream once, and resume from lastKnownTime!
      if (currentTr && !(el as any).__staleStreamRecovered) {
        (el as any).__staleStreamRecovered = true;
        console.warn(`[AudioPlayer] Expired/stale stream detected (code ${mediaErr?.code}). Invalidating cached stream and retrying from ${lastKnownTime.toFixed(1)}s...`);
        import('../lib/providers/YoutubeStreamProvider').then(async ({ YoutubeStreamProvider }) => {
          try {
            YoutubeStreamProvider.invalidateCachedStream(currentTr);
            const freshUrl = await resolveStreamUrl({ ...currentTr, streamUrl: undefined, audioUrl: undefined });
            if (freshUrl && isThisActive()) {
              console.log('[AudioPlayer] Re-resolved fresh stream URL after expiry:', freshUrl);
              setAudioSrc(el, freshUrl);
              el.load();
              const onCanPlayResume = () => {
                el.removeEventListener('canplay', onCanPlayResume);
                try {
                  if (lastKnownTime > 0) el.currentTime = lastKnownTime;
                } catch {}
                if (usePlayerStore.getState().isPlaying) {
                  el.play().then(() => {
                    (el as any).__staleStreamRecovered = false;
                  }).catch(() => {});
                }
              };
              el.addEventListener('canplay', onCanPlayResume, { once: true });
              return;
            }
          } catch (e) {
            console.warn('[AudioPlayer] Fresh re-resolution failed:', e);
          }
          runFallbackChain();
        }).catch(() => runFallbackChain());
        return;
      }

      runFallbackChain();
    };

    const onPlaySingleDeckGuard = () => {
      if (!isCrossfading && !isStartingCrossfade && deck !== activeDeckRef.current) {
        try {
          el.pause();
          el.currentTime = 0;
          el.removeAttribute('src');
          el.load();
        } catch {}
      }
    };

    el.addEventListener('play', onPlaySingleDeckGuard);
    el.addEventListener('loadedmetadata', onLoadedMetadata);
    el.addEventListener('durationchange', onDurationChange);
    el.addEventListener('loadeddata', onLoadedData);
    el.addEventListener('timeupdate', onTimeUpdate);
    el.addEventListener('ended', onEnded);
    el.addEventListener('waiting', onWaiting);
    el.addEventListener('stalled', onWaiting);
    el.addEventListener('canplay', onCanPlay);
    el.addEventListener('playing', onPlaying);
    el.addEventListener('error', onError);
  };

  setupNodeListeners(audioA, 'A');
  setupNodeListeners(audioB, 'B');
}

function updateSingletonVolume(volume: number) {
  if (isCrossfading || isStartingCrossfade) return;

  if (audioCtx && gainA && gainB) {
    if (audioA) audioA.volume = 1.0;
    if (audioB) audioB.volume = 1.0;
    const activeGain = currentActive === 'A' ? gainA : gainB;
    const idleGain = currentActive === 'A' ? gainB : gainA;
    const now = audioCtx.currentTime;
    activeGain.gain.cancelScheduledValues(now);
    activeGain.gain.setTargetAtTime(volume, now, 0.05);
    idleGain.gain.cancelScheduledValues(now);
    idleGain.gain.setValueAtTime(0.0001, now);
  } else {
    if (audioA) audioA.volume = volume;
    if (audioB) audioB.volume = volume;
  }
}

function syncSystemMediaSession(track: Track | null, isPlaying: boolean) {
  if (typeof window === 'undefined' || !('mediaSession' in navigator)) return;

  if (!track) {
    navigator.mediaSession.metadata = null;
    navigator.mediaSession.playbackState = 'none';
    return;
  }

  const art = track.albumArt || (track as any).thumbnail || '';
  const artwork = art
    ? [
        { src: art, sizes: '96x96', type: 'image/png' },
        { src: art, sizes: '128x128', type: 'image/png' },
        { src: art, sizes: '192x192', type: 'image/png' },
        { src: art, sizes: '256x256', type: 'image/png' },
        { src: art, sizes: '512x512', type: 'image/png' },
      ]
    : [];

  try {
    navigator.mediaSession.metadata = new MediaMetadata({
      title: track.title || 'Unknown Title',
      artist: track.artist || 'Unknown Artist',
      album: track.album || 'MELØ',
      artwork,
    });
    navigator.mediaSession.playbackState = isPlaying ? 'playing' : 'paused';

    navigator.mediaSession.setActionHandler('play', () => {
      usePlayerStore.getState().setIsPlaying(true);
    });
    navigator.mediaSession.setActionHandler('pause', () => {
      usePlayerStore.getState().setIsPlaying(false);
    });
    navigator.mediaSession.setActionHandler('previoustrack', () => {
      usePlayerStore.getState().playPrevious();
    });
    navigator.mediaSession.setActionHandler('nexttrack', () => {
      usePlayerStore.getState().nextTrack();
    });
    navigator.mediaSession.setActionHandler('seekto', (details) => {
      if (details.seekTime !== undefined && details.seekTime !== null) {
        const active = getActiveAudio();
        if (active) {
          try {
            active.currentTime = details.seekTime;
            useAudioStateStore.setState({ currentTime: details.seekTime });
          } catch {}
        }
      }
    });
  } catch (err) {
    console.debug('[MediaSession] Hardware keys sync error:', err);
  }
}

function handlePlayPauseChange(isPlaying: boolean) {
  const active = getActiveAudio();
  const standby = getStandbyAudio();
  const currentTrack = usePlayerStore.getState().currentTrack;
  syncSystemMediaSession(currentTrack, isPlaying);

  if (isPlaying) {
    if (!audioCtx) initAudioContext();
    if (audioCtx && audioCtx.state === 'suspended') {
      audioCtx.resume().catch(() => {});
    }
    const currentVol = usePlayerStore.getState().volume ?? 1;
    if (audioCtx && gainA && gainB && !isCrossfading) {
      const now = audioCtx.currentTime;
      const activeGain = currentActive === 'A' ? gainA : gainB;
      const idleGain = currentActive === 'A' ? gainB : gainA;
      activeGain.gain.cancelScheduledValues(now);
      activeGain.gain.setValueAtTime(currentVol, now);
      idleGain.gain.cancelScheduledValues(now);
      idleGain.gain.setValueAtTime(0.0001, now);
    }
    const currentTrackId = currentTrack ? getTrackId(currentTrack) : null;
    const needsStreamResolution =
      !active ||
      !active.src ||
      active.readyState === 0 ||
      Boolean(active.error) ||
      (currentTrackId && currentLoadedTrackId !== currentTrackId);

    if (!isChangingTrack && currentTrack && needsStreamResolution) {
      if (!activeLoadingTrackId) {
        fetchAndPlayStream(currentTrack);
      }
    } else if (!isChangingTrack && active && active.src && active.paused) {
      active.play().catch((err) => {
        console.warn('Playback interrupted:', err.message);
        if (err?.name !== 'AbortError' && currentTrack && !activeLoadingTrackId) {
          fetchAndPlayStream(currentTrack);
        }
      });
    }
  } else {
    cancelDelayedPostPlayTasks();
    if (active && !active.paused) {
      active.pause();
    }
    if (standby && !standby.paused) {
      standby.pause();
    }
  }
}

// ── Track Change & Playback Stream Handler ──────────────────────────────
async function fetchAndPlayStream(currentTrack: Track | null) {
      if (!currentTrack) return;
      crossfadeTriggeredForTrackIdRef.current = null;
      cancelDelayedPostPlayTasks();
      const trackId = getTrackId(currentTrack);
      meloLog('PLAY_CLICK', {
        title: currentTrack.title,
        artist: currentTrack.artist,
        id: trackId,
        provider: currentTrack.provider,
      });
      meloLog('RESOLVE_START', {
        title: currentTrack.title,
        artist: currentTrack.artist,
        id: trackId,
      });
      syncSystemMediaSession(currentTrack, usePlayerStore.getState().isPlaying);
      const myRequestId = ++activeStreamRequestId;
      const myGen = ++playbackGenRef.current;
      // ── CRITICAL: Reset per-element recovery attempt counters on every new track load.
      // Without this, attempt counts from a previous song's stream hiccup carry over
      // and cause the new track to hit the 3-attempt limit and skip at ~7-8s.
      if (audioA) {
        (audioA as any).__prematureRecoverAttempts = 0;
        (audioA as any).__prematureLastAttemptTime = 0;
        (audioA as any).__errorRetried = false;
        (audioA as any).__directResolutionAttempted = false;
        (audioA as any).__proxyRetryAttempted = false;
        (audioA as any).__ytdlpRetryAttempted = false;
        (audioA as any).__previewBypassAttempted = false;
        (audioA as any).__losslessNoCorsRetried = false;
      }
      if (audioB) {
        (audioB as any).__prematureRecoverAttempts = 0;
        (audioB as any).__prematureLastAttemptTime = 0;
        (audioB as any).__errorRetried = false;
        (audioB as any).__directResolutionAttempted = false;
        (audioB as any).__proxyRetryAttempted = false;
        (audioB as any).__ytdlpRetryAttempted = false;
        (audioB as any).__previewBypassAttempted = false;
        (audioB as any).__losslessNoCorsRetried = false;
      }

      // If track was already loaded and transitioned into, synchronize duration and ensure active is playing
      const activeAudioCheck = getActiveAudio();
      if (
        currentLoadedTrackId === trackId &&
        activeAudioCheck &&
        Boolean(activeAudioCheck.src) &&
        !activeAudioCheck.error &&
        activeAudioCheck.readyState >= 2
      ) {
        const active = activeAudioCheck;
        const activeDur = (active && !isNaN(active.duration) && isFinite(active.duration) && active.duration > 0)
          ? active.duration
          : (currentTrack.duration || 0);

        useAudioStateStore.setState({
          duration: activeDur,
          currentTime: active ? active.currentTime : 0,
          isLoading: false,
        });

        // Ensure active node is playing and active gain is restored!
        if (active && active.paused && usePlayerStore.getState().isPlaying) {
          ensureWebAudioActiveForPlay(active, 'resume');
          active.play().catch(() => {});
        }
        if (audioCtx && gainA && gainB && !isCrossfading) {
          const now = audioCtx.currentTime;
          const activeGain = currentActive === 'A' ? gainA : gainB;
          const currentVol = usePlayerStore.getState().volume;
          activeGain.gain.cancelScheduledValues(now);
          activeGain.gain.setValueAtTime(currentVol, now);
        }
        return;
      }

      // If another hook instance is ALREADY resolving/loading this track, avoid duplicate race execution
      if (activeLoadingTrackId === trackId) {
        return;
      }

      const fetchSeq = ++currentFetchSequenceId;
      isChangingTrack = true;
      activeLoadingTrackId = trackId;
      YoutubeStreamProvider.isWarmupPaused = true;

      // Abort any lingering crossfade timeout/interval on manual song change
      if (crossfadeTimeout) {
        clearTimeout(crossfadeTimeout);
        crossfadeTimeout = null;
      }
      if (crossfadeVolumeInterval) {
        clearInterval(crossfadeVolumeInterval);
        crossfadeVolumeInterval = null;
      }
      isCrossfading = false;
      isStartingCrossfade = false;

      // CRITICAL: Immediately pause audio nodes to prevent any audio leakage
      // from the previous track while resolving the new track stream URL!
      if (audioA) {
        try { audioA.pause(); } catch {}
      }
      if (audioB) {
        try { audioB.pause(); } catch {}
      }
      const currentVol = usePlayerStore.getState().volume ?? 1;
      if (audioCtx && gainA && gainB) {
        const activeGain = currentActive === 'A' ? gainA : gainB;
        const idleGain = currentActive === 'A' ? gainB : gainA;
        activeGain.gain.cancelScheduledValues(0);
        activeGain.gain.value = currentVol;
        idleGain.gain.cancelScheduledValues(0);
        idleGain.gain.value = 0.0001;
      }

      useAudioStateStore.setState({
        isLoading: true,
        currentTime: 0,
        duration: currentTrack.duration || 0,
      });

      initAudioContext();
      if (audioCtx && audioCtx.state === 'suspended') {
        audioCtx.resume().catch(() => {});
      }

      // 4. Clean Cancellation on Manual Skip / Seek / Song Selection:
      if (crossfadeRaf) {
        cancelAnimationFrame(crossfadeRaf);
        crossfadeRaf = null;
      }
      isCrossfading = false;

      const standbyCandidate = getStandbyAudio();
      const standbyAgeMs = Date.now() - standbyPrimedTimestamp;
      const isCandidateStandbyReady =
        standbyCandidate &&
        Boolean(standbyCandidate.src) &&
        !standbyCandidate.error &&
        (standbyPrimedTrackId === trackId || preloadedNext?.trackId === trackId) &&
        standbyAgeMs < 45000 &&
        standbyCandidate.readyState >= 2;

      let targetUrl: string | null = null;

      if (isCandidateStandbyReady && standbyCandidate) {
        targetUrl = standbyCandidate.src;
        meloLog('STANDBY_INSTANT_HANDOFF_REUSED', {
          trackId,
          title: currentTrack.title,
          url: targetUrl.slice(0, 80),
        });
      } else {
        // If standby is not primed for this track, immediately pause and completely reset it to eliminate dual-deck playback!
        if (standbyCandidate) {
          try {
            standbyCandidate.pause();
            standbyCandidate.removeAttribute('src');
            standbyCandidate.load();
          } catch {}
        }
        standbyPrimedTrackId = null;
        standbyPrimedTimestamp = 0;
        preloadedNext = null;

        // When loading a new track, pause and clear outgoing audio immediately so old track cannot leak
        const activeToReset = getActiveAudio();
        if (activeToReset) {
          try {
            activeToReset.pause();
            activeToReset.currentTime = 0;
            activeToReset.removeAttribute('src');
            activeToReset.load();
          } catch {}
        }

        // 8-Second Stream Resolution Watchdog
        try {
          targetUrl = await Promise.race([
            resolveStreamUrl(currentTrack),
            new Promise<null>((resolve) =>
              setTimeout(() => {
                resolve(null);
              }, 8000)
            ),
          ]);
        } catch (err) {
          console.warn('[AudioPlayer] Error resolving stream URL:', err);
          targetUrl = null;
        }
      }

      // Check if a newer track selection was triggered while resolving
      if (
        myRequestId !== activeStreamRequestId ||
        myGen !== playbackGenRef.current ||
        fetchSeq !== currentFetchSequenceId ||
        getTrackId(usePlayerStore.getState().currentTrack) !== trackId
      ) {
        if (activeLoadingTrackId === trackId) activeLoadingTrackId = null;
        isChangingTrack = false;
        YoutubeStreamProvider.isWarmupPaused = false;
        if (myRequestId === activeStreamRequestId) {
          useAudioStateStore.setState({ isLoading: false });
        }
        return;
      }

      const active = getActiveAudio();
      const standby = getStandbyAudio();

      const isTauriEnv = typeof window !== 'undefined' && Boolean((window as any).__TAURI_INTERNALS__ || (window as any).__TAURI__);
      // In Tauri WebView2, raw googlevideo.com URLs throw Audio error 4 (403 Forbidden). Refuse them and force local proxy resolution!
      if (isTauriEnv && targetUrl && targetUrl.includes('googlevideo.com')) {
        console.warn('[AudioPlayer] Refusing raw googlevideo.com stream in Tauri, triggering yt-dlp proxy resolution:', targetUrl.slice(0, 80));
        targetUrl = null;
      }
      if (!targetUrl && isTauriEnv && currentTrack?.title && !useOfflineModeStore.getState().effectiveOfflineMode) {
        // Emergency Fallback 1: Try fast direct JioSaavn 320k before yt-dlp search
        try {
          const { DirectMusicProvider } = await import('../lib/providers/DirectMusicProvider');
          const directUrl = await Promise.race([
            DirectMusicProvider.resolveDirectAudioUrl(currentTrack),
            new Promise<null>((resolve) => setTimeout(() => resolve(null), 3000)),
          ]);
          if (directUrl && !isPreviewAudioUrl(directUrl) && !directUrl.includes('googlevideo.com')) {
            targetUrl = (await ensurePlayableTauriUrl(directUrl)) || null;
            syncActiveStreamSourceIfCurrent(currentTrack, 'direct_320k', 'JioSaavn 320k', '320 kbps');
          }
        } catch (e) {
          console.warn('[AudioPlayer] Emergency JioSaavn resolution failed:', e);
        }

        // Emergency Fallback 2: Last-chance emergency yt-dlp search
        if (!targetUrl) {
          try {
            const { invoke } = await import('@tauri-apps/api/core');
            const cleanTitle = (currentTrack.title || '').replace(/\s*\(From\s+[^)]+\)/i, '').replace(/\s*\[[^\]]*\]/g, '').trim();
            const primaryArtist = (currentTrack.artist || '').split(/[,&/]/)[0].trim();
            const emergencyQuery = `ytsearch1:${cleanTitle} ${primaryArtist} official audio`;
            console.log('[AudioPlayer] Attempting last-chance emergency yt-dlp search:', emergencyQuery);
            const res = await invoke<any>('resolve_ytdlp_stream', { idOrUrl: emergencyQuery });
            const url = typeof res === 'string' ? res : res?.url;
            if (url && typeof url === 'string' && url.startsWith('http')) {
              targetUrl = url;
              syncActiveStreamSourceIfCurrent(currentTrack, 'studio_hd', 'YouTube Music', 'Studio HD');
            }
          } catch (e) {
            console.warn('[AudioPlayer] Emergency yt-dlp resolution failed:', e);
          }
        }
      }

      if (
        myGen !== playbackGenRef.current ||
        myRequestId !== activeStreamRequestId ||
        fetchSeq !== currentFetchSequenceId ||
        getTrackId(usePlayerStore.getState().currentTrack) !== trackId
      ) {
        if (activeLoadingTrackId === trackId) activeLoadingTrackId = null;
        isChangingTrack = false;
        YoutubeStreamProvider.isWarmupPaused = false;
        return;
      }

      meloLog('RESOLVE_RESULT', {
        title: currentTrack?.title,
        targetUrl: targetUrl ? targetUrl.slice(0, 100) : null,
        error: targetUrl ? null : 'No URL / timed out',
      });

      if (!targetUrl) {
        console.warn('[AudioPlayer] Stream resolution timed out or failed for track:', currentTrack?.title);
        useAudioStateStore.setState({ isLoading: false });
        isChangingTrack = false;
        YoutubeStreamProvider.isWarmupPaused = false;
        activeLoadingTrackId = null;
        usePlayerStore.getState().setIsPlaying(false);

        if (useOfflineModeStore.getState().effectiveOfflineMode) {
          import('sonner').then(({ toast }) => {
            toast.info('Track not downloaded for Offline Mode', { duration: 4000 });
          }).catch(() => {});
          return;
        }

        import('../lib/providers/YoutubeStreamProvider').then(({ YoutubeStreamProvider }) => {
          const reason = YoutubeStreamProvider.lastError || 'Resolution timed out or stream unavailable';
          import('sonner').then(({ toast }) => {
            toast.error(`Stream failed: ${reason}`, { duration: 6000 });
          }).catch(() => {});
        }).catch(() => {
          import('sonner').then(({ toast }) => {
            toast.error('Stream failed: Resolution timed out', { duration: 6000 });
          }).catch(() => {});
        });
        return;
      }

      if (!active || !standby) {
        useAudioStateStore.setState({ isLoading: false });
        isChangingTrack = false;
        YoutubeStreamProvider.isWarmupPaused = false;
        activeLoadingTrackId = null;
        return;
      }

      // Retain resolved stream URL in memory cache so clicking Previous resolves in 0ms
      YoutubeStreamProvider.setMemoryCache(currentTrack, targetUrl);

      try {
        // Check if Standby Audio was recently pre-buffered (< 45s old) and is genuinely ready (readyState >= 2)
        const standbyAgeMs = Date.now() - standbyPrimedTimestamp;
        const isStandbyReady =
          standby.src === targetUrl &&
          (standbyPrimedTrackId === trackId || preloadedNext?.trackId === trackId || targetUrl === standby.src) &&
          standbyAgeMs < 45000 &&
          standby.readyState >= 2 &&
          !standby.error;

        if (isStandbyReady) {
          const prevActive = active;
          const nextActive = standby;

          // Swap active pointer
          currentActive = currentActive === 'A' ? 'B' : 'A';
          activeDeckRef.current = currentActive;
          lastTransitionTimestamp = Date.now();
          meloLog('AUDIO_SRC_SET', {
            deck: currentActive,
            title: currentTrack.title,
            url: targetUrl ? targetUrl.slice(0, 100) : '',
            type: 'swap',
          });

          // Immediately pause and detach the outgoing deck
          try {
            prevActive.pause();
            prevActive.currentTime = 0;
            prevActive.removeAttribute('src');
            prevActive.load();
          } catch {}

          const currentVol = usePlayerStore.getState().volume ?? 1;

          if (!audioCtx) initAudioContext();
          if (audioCtx && audioCtx.state === 'suspended') {
            await audioCtx.resume().catch(() => {});
          }

          if (audioCtx && gainA && gainB) {
            const now = audioCtx.currentTime;
            const activeGain = currentActive === 'A' ? gainA : gainB;
            const outgoingGain = currentActive === 'A' ? gainB : gainA;

            outgoingGain.gain.cancelScheduledValues(0);
            outgoingGain.gain.setValueAtTime(0, now);

            activeGain.gain.cancelScheduledValues(0);
            activeGain.gain.setValueAtTime(currentVol, now);
          }

          nextActive.currentTime = 0;
          nextActive.muted = false;
          nextActive.volume = 1.0;

          const nextDur = (nextActive && !isNaN(nextActive.duration) && isFinite(nextActive.duration) && nextActive.duration > 0)
            ? nextActive.duration
            : (currentTrack.duration || 0);

          useAudioStateStore.setState({
            duration: nextDur,
            currentTime: 0,
            isLoading: false,
          });

          usePlayerStore.getState().setIsInstantLaunch(true);
          setTimeout(() => {
            usePlayerStore.getState().setIsInstantLaunch(false);
          }, 3500);

          const shouldPlayOnSwap = usePlayerStore.getState().isPlaying;
          if (shouldPlayOnSwap) {
            startPlaybackStallWatchdog(currentTrack);
            await ensureWebAudioActiveForPlay(nextActive, 'swap');
            if (
              myRequestId !== activeStreamRequestId ||
              myGen !== playbackGenRef.current ||
              fetchSeq !== currentFetchSequenceId ||
              getTrackId(usePlayerStore.getState().currentTrack) !== trackId
            ) {
              try {
                nextActive.pause();
              } catch {}
              return;
            }
            try {
              await nextActive.play();
            } catch (err: any) {
              console.warn('[MELO AudioPlayer] Playback blocked or interrupted on swap:', err?.name, err?.message, {
                networkState: nextActive.networkState,
                readyState: nextActive.readyState,
                src: nextActive.src,
              });
            }
          } else {
            nextActive.pause();
          }

          // Sync to Native Desktop Audio Engine
          if (typeof window !== 'undefined' && ('__TAURI_INTERNALS__' in window || '__TAURI__' in window)) {
            import('@tauri-apps/api/core').then(({ invoke }) => {
              invoke('engine_play_stream', {
                url: targetUrl || '',
                trackId,
                title: currentTrack.title,
                artist: currentTrack.artist,
                durationSecs: currentTrack.duration || 0,
                deck: currentActive === 'A' ? 0 : 1,
              }).catch(() => {});
              invoke('update_system_media', {
                title: currentTrack.title,
                artist: currentTrack.artist,
                album: currentTrack.album || 'MELØ',
                coverUrl: currentTrack.albumArt || null,
                durationSecs: Math.round(currentTrack.duration || 0),
              }).catch(() => {});
            }).catch(() => {});
          }

          // Decoder-Verified Audio Telemetry (FLAC header / proxy / AudioContext)
          void verifyCurrentTrackTelemetry(currentTrack, targetUrl);

          currentLoadedTrackId = trackId;
          activeLoadingTrackId = null;
          isChangingTrack = false;
          YoutubeStreamProvider.isWarmupPaused = false;
          return;
        }

        // Standard Load onto Active Node
        if (myRequestId !== activeStreamRequestId || myGen !== playbackGenRef.current) {
          if (activeLoadingTrackId === trackId) activeLoadingTrackId = null;
          isChangingTrack = false;
          useAudioStateStore.setState({ isLoading: false });
          return;
        }

        // Ensure standby deck is completely silent and purged during standard load
        try {
          standby.pause();
          standby.removeAttribute('src');
          standby.load();
        } catch {}
        standbyPrimedTrackId = null;
        preloadedNext = null;
        lastTransitionTimestamp = Date.now();
        meloLog('AUDIO_SRC_SET', {
          deck: currentActive,
          title: currentTrack.title,
          url: targetUrl ? targetUrl.slice(0, 100) : '',
          type: 'standard',
        });
        // Always reset currentTime to 0 on newly clicked songs!
        try {
          active.currentTime = 0;
        } catch {}
        useAudioStateStore.setState({ currentTime: 0 });

        if (active.src !== targetUrl) {
          setAudioSrc(active, targetUrl);
          active.load();
        } else {
          try {
            active.currentTime = 0;
          } catch {}
        }

        const onMetadataResetTime = () => {
          try {
            active.currentTime = 0;
          } catch {}
        };
        active.addEventListener('loadedmetadata', onMetadataResetTime, { once: true });
        active.addEventListener('canplay', onMetadataResetTime, { once: true });

        const currentVol = usePlayerStore.getState().volume ?? 1;
        active.volume = 1.0;
        active.muted = false;

        if (!audioCtx) initAudioContext();
        if (audioCtx && audioCtx.state === 'suspended') {
          await audioCtx.resume().catch(() => {});
        }

        if (audioCtx && gainA && gainB) {
          const now = audioCtx.currentTime;
          const activeGain = currentActive === 'A' ? gainA : gainB;
          const idleGain = currentActive === 'A' ? gainB : gainA;
          activeGain.gain.cancelScheduledValues(0);
          activeGain.gain.setValueAtTime(currentVol, now);
          idleGain.gain.cancelScheduledValues(0);
          idleGain.gain.setValueAtTime(0, now);
        }

        const shouldPlayStandard = usePlayerStore.getState().isPlaying;
        if (shouldPlayStandard) {
          startPlaybackStallWatchdog(currentTrack);
          await ensureWebAudioActiveForPlay(active, 'standard');
          if (
            myRequestId !== activeStreamRequestId ||
            myGen !== playbackGenRef.current ||
            fetchSeq !== currentFetchSequenceId ||
            getTrackId(usePlayerStore.getState().currentTrack) !== trackId
          ) {
            try {
              active.pause();
            } catch {}
            return;
          }
          active.play().then(() => {
            if (
              myRequestId !== activeStreamRequestId ||
              myGen !== playbackGenRef.current ||
              getTrackId(usePlayerStore.getState().currentTrack) !== trackId
            ) {
              try {
                active.pause();
              } catch {}
              return;
            }
            active.volume = 1.0;
            active.muted = false;
            if (audioCtx && gainA && gainB) {
              const now = audioCtx.currentTime;
              const activeGain = currentActive === 'A' ? gainA : gainB;
              activeGain.gain.cancelScheduledValues(0);
              activeGain.gain.value = currentVol;
              activeGain.gain.setValueAtTime(currentVol, now);
            }
          }).catch((err) => {
            console.warn('[MELO AudioPlayer] Playback blocked or interrupted:', err.name, err.message, {
              networkState: active.networkState,
              readyState: active.readyState,
              src: active.src,
            });
            useAudioStateStore.setState({ isLoading: false });
            usePlayerStore.getState().setIsPlaying(false);
          });
        } else {
          active.pause();
          useAudioStateStore.setState({ isLoading: false });
        }

        // Sync to Native Desktop Audio Engine for standard load
        if (typeof window !== 'undefined' && ('__TAURI_INTERNALS__' in window || '__TAURI__' in window)) {
          import('@tauri-apps/api/core').then(({ invoke }) => {
            invoke('engine_play_stream', {
              url: targetUrl || '',
              trackId,
              title: currentTrack.title,
              artist: currentTrack.artist,
              durationSecs: currentTrack.duration || 0,
              deck: currentActive === 'A' ? 0 : 1,
            }).catch(() => {});
            invoke('update_system_media', {
              title: currentTrack.title,
              artist: currentTrack.artist,
              album: currentTrack.album || 'MELØ',
              coverUrl: currentTrack.albumArt || null,
              durationSecs: Math.round(currentTrack.duration || 0),
            }).catch(() => {});
          }).catch(() => {});
        }

        // Decoder-Verified Audio Telemetry (FLAC header / proxy / AudioContext)
        void verifyCurrentTrackTelemetry(currentTrack, targetUrl);

        currentLoadedTrackId = trackId;
        activeLoadingTrackId = null;
      } catch (error) {
        console.error('Failed to play track:', error);
        usePlayerStore.getState().setIsPlaying(false);
        useAudioStateStore.setState({ isLoading: false });
        currentLoadedTrackId = null;
        activeLoadingTrackId = null;
      } finally {
        isChangingTrack = false;
        YoutubeStreamProvider.isWarmupPaused = false;
        if (activeLoadingTrackId === trackId) {
          activeLoadingTrackId = null;
        }
        if (myRequestId === activeStreamRequestId && !usePlayerStore.getState().isPlaying) {
          useAudioStateStore.setState({ isLoading: false });
        }
      }
    }

let isStoreSubscribed = false;

function ensureStoreSubscriptions() {
  if (isStoreSubscribed || typeof window === 'undefined') return;
  isStoreSubscribed = true;

  // Handle native Web Audio Sleep Timer fade-out and volume recovery
  useSleepTimerStore.subscribe((state, prevState) => {
    if (!state.isFadingOut && prevState.isFadingOut) {
      if (!audioCtx || !gainA || !gainB) return;
      const activeGain = currentActive === 'A' ? gainA : gainB;
      const now = audioCtx.currentTime;
      const vol = usePlayerStore.getState().volume ?? 1;
      activeGain.gain.cancelScheduledValues(now);
      activeGain.gain.setValueAtTime(vol, now);
    }
  });

  usePlayerStore.subscribe((state, prevState) => {
    // 1. Volume update
    if (state.volume !== prevState.volume) {
      updateSingletonVolume(state.volume);
    }

    // 1b. Transition mode switch (Solstice lifecycle: cancel, sweep, re-plan)
    if (state.transitionMode !== prevState.transitionMode) {
      if (prevState.transitionMode === 'solstice' || state.transitionMode === 'solstice') {
        cancelSolsticeAndStandbyDeck(state.transitionMode === 'solstice' ? 'mode_enter' : 'mode_switch');
        if (state.transitionMode === 'solstice') {
          const upcoming = state.queue[state.currentIndex + 1];
          if (state.currentTrack && upcoming && state.isPlaying) {
            armSolsticePlanForCurrentState(state.currentTrack, upcoming);
          } else {
            useSolsticeStore.getState().setSolsticeConsumerStatus('SOLSTICE \u00b7 ANALYZING');
          }
          void invokeSolstice('solstice_touch_activity');
        }
      }
    }

    // 2. Queue warmup: Lookahead priming is delayed 1.5s AFTER active deck reaches playing in onPlaying.
    // If user clicked or skipped to a different track, cancel any pending tasks.
    if (state.currentIndex !== prevState.currentIndex || state.queue !== prevState.queue) {
      if (state.currentIndex !== prevState.currentIndex) {
        cancelDelayedPostPlayTasks();
      }
      // Whenever queue[currentIndex + 1] changes (e.g. Play Next, Add to Queue, Reorder, Remove),
      // immediately invalidate stale standby deck and re-warm the new next track regardless of playhead/pause state.
      const prevNextTrack =
        prevState.currentIndex >= 0 ? prevState.queue[prevState.currentIndex + 1] : undefined;
      const nextTrack =
        state.currentIndex >= 0 ? state.queue[state.currentIndex + 1] : undefined;
      const prevNextId = prevNextTrack ? getTrackId(prevNextTrack) : '';
      const nextId = nextTrack ? getTrackId(nextTrack) : '';
      const nextChanged = nextId !== prevNextId;

      // Solstice queue anti-break: next-track reorder/add/remove or queue clear cancels in-flight work.
      const solsticeModeActive =
        state.transitionMode === 'solstice' || prevState.transitionMode === 'solstice';
      if (
        solsticeModeActive &&
        (nextChanged || state.queue !== prevState.queue || state.queue.length === 0) &&
        state.currentIndex === prevState.currentIndex &&
        !isAdvancingViaCrossfade &&
        !isCrossfading &&
        !isStartingCrossfade
      ) {
        cancelSolsticeAndStandbyDeck(nextChanged ? 'next_track_changed' : 'queue_changed');
        if (state.transitionMode === 'solstice' && state.queue.length === 0) {
          useSolsticeStore.getState().clearSolsticeState();
        } else if (state.transitionMode === 'solstice' && state.currentTrack && state.queue[state.currentIndex + 1]) {
          armSolsticePlanForCurrentState(state.currentTrack, state.queue[state.currentIndex + 1]);
        }
      }

      if (
        (nextChanged || (state.currentIndex === prevState.currentIndex && state.queue !== prevState.queue)) &&
        state.currentIndex !== -1 &&
        state.queue.length > 0 &&
        !isChangingTrack &&
        !isCrossfading &&
        !isStartingCrossfade
      ) {
        if (nextTrack) {
          if (preloadedNext && preloadedNext.trackId !== nextId) {
            preloadedNext = null;
          }
          if (standbyPrimedTrackId && standbyPrimedTrackId !== nextId) {
            standbyPrimedTrackId = null;
            standbyPrimedTimestamp = 0;
            warmedUpTrackId = null;
          }
          const isJamActive = useListenTogetherStore.getState().isInRoom;
          warmupStandbyTrack(nextTrack, { isSoleStandby: !isJamActive });
          checkAndPreloadNextTrack();
          import('../lib/providers/YoutubeStreamProvider').then(({ YoutubeStreamProvider }) => {
            YoutubeStreamProvider.warmupQueueStreams(state.queue, state.currentIndex);
          }).catch(() => {});
        } else if (nextChanged) {
          preloadedNext = null;
          standbyPrimedTrackId = null;
          standbyPrimedTimestamp = 0;
          warmedUpTrackId = null;
        }
      }
    }

    // 3. Track change
    if (state.currentTrack !== prevState.currentTrack) {
      const prevId = prevState.currentTrack ? getTrackId(prevState.currentTrack) : '';
      const nextId = state.currentTrack ? getTrackId(state.currentTrack) : '';

      if (prevId && nextId && prevId !== nextId) {
        const prevDur = activePlayFeedback?.durationSec || Number(prevState.currentTrack?.duration) || 0;
        const prevElapsed = activePlayFeedback?.maxTimeSec || 0;
        const wasCompleted = Boolean(activePlayFeedback?.completed);

        if (prevState.currentTrack && (prevElapsed >= 3 || wasCompleted)) {
          recordLocalPlayTelemetry({
            trackId: prevId,
            title: prevState.currentTrack.title,
            artist: prevState.currentTrack.artist,
            album: prevState.currentTrack.album,
            albumArt: prevState.currentTrack.albumArt,
            provider: prevState.currentTrack.provider,
            durationSec: prevDur,
            playedMs: Math.round(prevElapsed * 1000),
            trackDurationMs: Math.round(prevDur * 1000),
            wasSkipped: !wasCompleted && prevElapsed < 25,
            playSource: inferPlayOriginSource(prevState.queueSource),
            isOffline: Boolean(
              (prevState.currentTrack as any).isLocalFlac ||
                (prevState.currentTrack as any).isOffline ||
                (prevState.currentTrack as any).localPath
            ),
          });
        }

        if (!wasCompleted && prevDur > 60 && prevElapsed > 0.5 && prevElapsed < 20) {
          recordFeedback({
            trackId: prevId,
            artistKey: normalizeArtistKey(prevState.currentTrack?.artist),
            title: prevState.currentTrack?.title || '',
            tags: prevState.currentTrack?.album ? [prevState.currentTrack.album] : [],
            type: 'skip_early',
          });
          recordSessionTrack({
            id: prevId,
            title: prevState.currentTrack?.title || '',
            artist: prevState.currentTrack?.artist || '',
            album: prevState.currentTrack?.album,
            duration: prevDur || undefined,
            bpm: prevState.currentTrack?.bpm,
            genres: prevState.currentTrack?.genres,
            skipped: true,
          });
        } else if (wasCompleted || prevElapsed >= 20) {
          recordSessionTransition(prevId, nextId);
        }
      }
      if (nextId !== prevId) {
        initActivePlayFeedback(state.currentTrack);
      }

      if (nextId !== prevId) {
        useSleepTimerStore.getState().restoreAttenuationNow();
      }
      if (isAdvancingViaCrossfade) {
        // Natural crossfade/lookahead handoff is actively blending decks — updating the UI track state must NOT abort the crossfade
        syncSystemMediaSession(state.currentTrack, state.isPlaying);
        return;
      }

      // Manual Track Change (Next, Previous, Track Card Click) ALWAYS WINS:
      // Cancel any running or stuck crossfade immediately so a stuck crossfade flag can NEVER block fetchAndPlayStream!
      if (crossfadeRaf) {
        cancelAnimationFrame(crossfadeRaf);
        crossfadeRaf = null;
      }
      if (crossfadeTimeout) {
        clearTimeout(crossfadeTimeout);
        crossfadeTimeout = null;
      }
      if (crossfadeVolumeInterval) {
        clearInterval(crossfadeVolumeInterval);
        crossfadeVolumeInterval = null;
      }
      isCrossfading = false;
      isStartingCrossfade = false;
      crossfadeTriggeredForTrackIdRef.current = null;

      // Solstice anti-break on manual track change (skip, previous, direct track click).
      if (state.transitionMode === 'solstice') {
        cancelSolsticeAndStandbyDeck('track_change');
      } else {
        resetAllDeckRates();
        void invokeSolstice('engine_reset_playback_rate');
      }

      // Manual Track Change (Next, Previous, Track Card Click) ALWAYS WINS:
      // Clear skipNextFetchForTrackId and reset load locks so manual Next/Previous NEVER gets skipped or swallowed!
      skipNextFetchForTrackId = null;
      currentLoadedTrackId = null;
      activeLoadingTrackId = null;
      isChangingTrack = false;

      // Synchronously stop old audio immediately on manual track change (unless standby is already loaded with this exact track)
      const targetTrackId = state.currentTrack ? getTrackId(state.currentTrack) : null;
      const standbyCandidate = getStandbyAudio();
      const isStandbyReadyForNew =
        standbyCandidate &&
        Boolean(standbyCandidate.src) &&
        !standbyCandidate.error &&
        (standbyPrimedTrackId === targetTrackId || preloadedNext?.trackId === targetTrackId) &&
        Date.now() - standbyPrimedTimestamp < 45000 &&
        standbyCandidate.readyState >= 2;

      if (!isStandbyReadyForNew) {
        if (audioA) {
          try { audioA.pause(); } catch {}
        }
        if (audioB) {
          try { audioB.pause(); } catch {}
        }
      }

      fetchAndPlayStream(state.currentTrack);
      syncSystemMediaSession(state.currentTrack, state.isPlaying);
    }

    // 4. Play/Pause toggle
    if (state.isPlaying !== prevState.isPlaying) {
      handlePlayPauseChange(state.isPlaying);
      syncSystemMediaSession(state.currentTrack, state.isPlaying);
    }
  });
}

networkTransportRegistry.register(() => {
  YoutubeStreamProvider.resetNetworkTransport();
  resolveInFlight.clear();
  import('../lib/externalLosslessAddon').then(({ resetExternalLosslessTransport }) => resetExternalLosslessTransport()).catch(() => {});
});

if (typeof window !== 'undefined' && !(window as any).__meloResilienceListenersAttached) {
  (window as any).__meloResilienceListenersAttached = true;
  window.addEventListener('online', () => {
    networkTransportRegistry.resetNetworkTransport();
    playbackFailureBreaker.reset();
  });
  window.addEventListener('melo_standby_invalidate', () => {
    const standby = getStandbyAudio();
    if (standby && !isCrossfading) {
      try {
        standby.pause();
        standby.removeAttribute('src');
        standby.volume = 0;
        standby.load();
      } catch {}
    }
    preloadedNext = null;
    standbyPrimedTrackId = null;
    standbyPrimedTimestamp = 0;
    checkAndPreloadNextTrack().catch(() => {});
  });
}

export function useAudioPlayer() {
  const isLoading = useAudioStateStore((s) => s.isLoading);

  useEffect(() => {
    ensureGlobalListeners();
  }, []);

  const togglePlay = useCallback(() => {
    const { currentTrack, isPlaying, setIsPlaying } = usePlayerStore.getState();
    if (!currentTrack) return;

    const jamState = useListenTogetherStore.getState();
    if (jamState.isInRoom && !jamState.isHost && !jamState.allowGuestControl && jamState.controlMode !== 'shared' && !isApplyingRemoteSync()) {
      import('sonner').then(({ toast }) => toast.info('Host-only control is active in this Wavelength room')).catch(() => {});
      return;
    }

    const nextPlaying = !isPlaying;
    if (nextPlaying) {
      useSleepTimerStore.getState().restoreAttenuationNow();
    }
    setIsPlaying(nextPlaying);

    // Instant Listen Together (Jam) PLAY/PAUSE broadcast (guarded by anti-echo lock)
    if (jamState.isInRoom && (jamState.isHost || jamState.allowGuestControl || jamState.controlMode === 'shared') && !isApplyingRemoteSync()) {
      const liveTime = getCurrentAudioTime();
      listenTogetherRelay.sendAction(nextPlaying ? 'PLAY' : 'PAUSE', {
        currentTime: liveTime,
        position: liveTime,
        trackId: getTrackId(currentTrack),
      });
    }
    if (nextPlaying) {
      resumeAudioContext();
      if (audioCtx && gainA && gainB && !isCrossfading) {
        const now = audioCtx.currentTime;
        const activeGain = currentActive === 'A' ? gainA : gainB;
        const currentVol = usePlayerStore.getState().volume ?? 1;
        activeGain.gain.cancelScheduledValues(now);
        activeGain.gain.setValueAtTime(currentVol, now);
      }
    }
    const active = getActiveAudio();
    const standby = getStandbyAudio();
    if (!nextPlaying) {
      cancelDelayedPostPlayTasks();
      if (active && !active.paused) active.pause();
      if (standby && !standby.paused) standby.pause();
    }
  }, []);

  const seek = useCallback((time: number) => {
    const jamState = useListenTogetherStore.getState();
    if (jamState.isInRoom && !jamState.isHost && !jamState.allowGuestControl && jamState.controlMode !== 'shared' && !isApplyingRemoteSync()) {
      import('sonner').then(({ toast }) => toast.info('Host-only control is active in this Wavelength room')).catch(() => {});
      return;
    }

    lastSeekAtRef.current = Date.now();
    cancelDelayedPostPlayTasks();
    useSleepTimerStore.getState().restoreAttenuationNow();
    const modeNow = usePlayerStore.getState().transitionMode;
    if (modeNow === 'solstice') {
      cancelSolsticeAndStandbyDeck('seek');
    } else {
      resetAllDeckRates();
      void invokeSolstice('engine_reset_playback_rate');
    }
    if (crossfadeRaf) {
      cancelAnimationFrame(crossfadeRaf);
      crossfadeRaf = null;
    }
    isCrossfading = false;
    const standbyToCancel = getStandbyAudio();
    if (standbyToCancel) {
      try {
        standbyToCancel.pause();
        standbyToCancel.volume = 0;
        standbyToCancel.currentTime = 0;
      } catch {}
    }
    const active = getActiveAudio();
    const masterVol = usePlayerStore.getState().volume ?? 1;
    if (active) {
      active.volume = masterVol;
    }
    preloadedNext = null;
    if (active) {
      const dur = getAudioDuration();
      const validTime = dur > 0 ? Math.max(0, Math.min(time, dur)) : Math.max(0, time);
      try {
        active.currentTime = validTime;
      } catch (e) {
        console.warn('Seek error:', e);
      }
      useAudioStateStore.setState({ currentTime: validTime });

      // Instant Listen Together (Jam) SEEK broadcast (guarded by anti-echo lock)
      const jamState = useListenTogetherStore.getState();
      if (jamState.isInRoom && (jamState.isHost || jamState.allowGuestControl || jamState.controlMode === 'shared') && !isApplyingRemoteSync()) {
        const curTrack = usePlayerStore.getState().currentTrack;
        listenTogetherRelay.sendAction('SEEK', {
          currentTime: validTime,
          position: validTime,
          trackId: curTrack ? getTrackId(curTrack) : undefined,
        });
      }

      if (typeof window !== 'undefined' && ('__TAURI_INTERNALS__' in window || '__TAURI__' in window)) {
        import('@tauri-apps/api/core').then(({ invoke }) => {
          invoke('engine_seek', { positionSecs: validTime }).catch(() => {});
        }).catch(() => {});
      }

      // If user seeks near the end of the track (within crossfadeDuration + 25s), prime next track onto standby immediately!
      const playerState = usePlayerStore.getState();
      const xfadeSec = Math.max(0, playerState.crossfadeDuration ?? 5);
      if (!useListenTogetherStore.getState().isInRoom && dur > 0 && validTime >= Math.max(0, dur - (xfadeSec + 25))) {
        checkAndPreloadNextTrack();
        const nextTrack = playerState.queue[playerState.currentIndex + 1];
        if (nextTrack) {
          warmupStandbyTrack(nextTrack, { isSoleStandby: true });
        }
      }

      // Solstice anti-break: re-arm early planning from the new position when not near the tail.
      if (modeNow === 'solstice' && playerState.currentTrack && dur > 0 && validTime >= 4 && validTime < dur - 1) {
        const nextForSolstice = playerState.queue[playerState.currentIndex + 1];
        if (nextForSolstice && getTrackId(nextForSolstice) !== getTrackId(playerState.currentTrack)) {
          armSolsticePlanForCurrentState(
            playerState.currentTrack,
            nextForSolstice,
            Math.round(dur - validTime)
          );
        }
      }
    }
  }, []);

  return {
    isLoading,
    togglePlay,
    seek,
    switchSource: switchCurrentTrackSource,
    probeSources: probeAvailableSources,
    cancelSolsticeAndStandbyDeck,
    setSolsticeGuardrailEvaluator,
    setMasterSleepAttenuationProvider,
  };
}
