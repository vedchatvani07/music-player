import { useState, useEffect, useRef, useCallback } from 'react';
import { usePlayerStore, Track, getTrackId } from '@/store/usePlayerStore';
import { useEqualizerStore, EQ_FREQUENCIES } from '@/store/useEqualizerStore';
import { useSleepTimerStore } from '@/store/useSleepTimerStore';
import { getOfflineAudioBlobUrl } from './useOfflineSync';
import api from '@/lib/api';
import { create } from 'zustand';

// ── Persistent Dual-Audio Nodes & Web Audio Engine ────────────────────────
let audioA: HTMLAudioElement | null = null;
let audioB: HTMLAudioElement | null = null;
let currentActive: 'A' | 'B' = 'A';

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
let masterAnalyser: AnalyserNode | null = null;
let masterOutputGain: GainNode | null = null;
let equalizerSubscribed = false;

let currentLoadedTrackId: string | null = null;
let activeLoadingTrackId: string | null = null;
let warmedUpTrackId: string | null = null;
let standbyPrimedTrackId: string | null = null;
let standbyPrimedTimestamp = 0;
let loggedTrackId: string | null = null;
let isCrossfading = false;
let isStartingCrossfade = false;
let crossfadeTimeout: any = null;
let crossfadeVolumeInterval: any = null;
let lastTransitionTimestamp = 0;
let isFetchingStream = false;
let listenersAttached = false;
let consecutiveErrorSkips = 0;
let lastErrorSkipTime = 0;

// ── Shared Audio Progress Store (Singleton across all hook consumers) ─────
interface AudioState {
  currentTime: number;
  duration: number;
  isLoading: boolean;
  setAudioState: (partial: Partial<{ currentTime: number; duration: number; isLoading: boolean }>) => void;
}

export const useAudioStateStore = create<AudioState>((set) => ({
  currentTime: 0,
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

  if (currentTrackId && currentLoadedTrackId !== currentTrackId && !isCrossfading) {
    return 0;
  }

  const active = getActiveAudio();
  if (!active || !isFinite(active.currentTime) || active.currentTime < 0) {
    return 0;
  }

  const cur = active.currentTime;
  const dur = getAudioDuration();
  if (dur > 0 && cur > dur + 1) {
    return 0;
  }
  return dur > 0 ? Math.min(cur, dur) : cur;
}

async function resolveStreamUrl(track: Track): Promise<string | null> {
  const trackId = getTrackId(track);
  if (!trackId) return null;
  
  // 1. Check Offline Caching (IndexedDB)
  const offlineUrl = await getOfflineAudioBlobUrl(trackId);
  if (offlineUrl) return offlineUrl;

  // 2. Check Automatic LRU Audio Cache (< 1ms instant play!)
  try {
    const { getCachedAudioBlobUrl } = await import('@/lib/audioCache');
    const cachedBlobUrl = await getCachedAudioBlobUrl(trackId);
    if (cachedBlobUrl) return cachedBlobUrl;
  } catch {}

  // 3. Fallback to Network Stream
  let targetUrl = getTrackStreamUrl(track);
  if (!targetUrl) {
    try {
      const { default: api } = await import('@/lib/api');
      const response = await api.get(`/music/stream/${track.provider}/${trackId}`);
      targetUrl = response.data.data;
    } catch (e) {
      console.error('Failed to resolve stream URL:', e);
    }
  }
  return targetUrl || null;
}

function getBaseApiUrl(): string {
  if (typeof window !== 'undefined') {
    const win = window as any;
    if (win.__API_URL__) return win.__API_URL__;
  }
  return process.env.NEXT_PUBLIC_API_URL || 'http://localhost:3001';
}

function normalizeAudioUrl(url: string, trackId?: string): string {
  if (!url) return '';
  const apiUrl = getBaseApiUrl();

  // Direct googlevideo.com URLs fail CORS when attached to Web Audio API crossOrigin='anonymous'.
  // Rewrite directly to our high-performance backend CORS-enabled streaming proxy.
  if (url.includes('googlevideo.com') && trackId) {
    return `${apiUrl}/music/proxy/youtube/${encodeURIComponent(trackId)}`;
  }

  // Prepend API URL if relative
  if (url.startsWith('/api/')) {
    return `${apiUrl}${url.substring(4)}`;
  }
  if (url.startsWith('/music/')) {
    return `${apiUrl}${url}`;
  }

  return url;
}

function getTrackStreamUrl(track: Track): string {
  const apiUrl = getBaseApiUrl();
  const id = getTrackId(track);
  if (track.provider === 'youtube' || !track.provider) {
    return `${apiUrl}/music/proxy/youtube/${encodeURIComponent(id)}`;
  }
  return normalizeAudioUrl(track.audioUrl || '', id);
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

    // Connect dual-audio HTML5 sources into the EQ bus
    if (audioA && !sourceA) {
      sourceA = audioCtx.createMediaElementSource(audioA);
      gainA = audioCtx.createGain();
      sourceA.connect(gainA);
      gainA.connect(eqInputGain);
    }

    if (audioB && !sourceB) {
      sourceB = audioCtx.createMediaElementSource(audioB);
      gainB = audioCtx.createGain();
      sourceB.connect(gainB);
      gainB.connect(eqInputGain);
    }

    // Apply stored EQ settings immediately
    syncEqualizerState();

    // Subscribe to EQ store updates
    if (!equalizerSubscribed) {
      equalizerSubscribed = true;
      useEqualizerStore.subscribe(() => {
        syncEqualizerState();
      });
    }
  } catch (e: any) {
    console.debug('Web Audio API init fallback:', e.message);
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

function ensureAudioNodes() {
  if (typeof window === 'undefined') return;
  if (!audioA) {
    audioA = new Audio();
    audioA.crossOrigin = 'anonymous';
  }
  if (!audioB) {
    audioB = new Audio();
    audioB.crossOrigin = 'anonymous';
  }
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

  const isTauri = typeof window !== 'undefined' && Boolean((window as any).__TAURI_INTERNALS__ || (window as any).__TAURI__);

  // 1. Always resolve the stream URL into memory/SQLite cache (< 1ms lookup later)
  resolveStreamUrl(track).then((targetUrl) => {
    if (targetUrl) {
      usePlayerStore.getState().addWarmedTrackId(id);
    }

    const shouldPrimeStandby = options?.isSoleStandby === true;
    if (!shouldPrimeStandby || !targetUrl) return;

    // Do not disturb standby element while a crossfade is actively running or starting
    if (isCrossfading || isStartingCrossfade) return;

    ensureAudioNodes();
    const standby = getStandbyAudio();
    if (!standby) return;

    const now = Date.now();
    const isSocketStale = now - standbyPrimedTimestamp > 45000; // Refresh socket if older than 45s

    if (standby.src !== targetUrl || standbyPrimedTrackId !== id || isSocketStale || standby.error) {
      standbyPrimedTrackId = id;
      standbyPrimedTimestamp = now;
      standby.src = targetUrl;
      standby.preload = 'auto';
      standby.load();
    }

    // Native Audio Engine Gapless Lookahead Preload
    if (isTauri) {
      import('@tauri-apps/api/core').then(({ invoke }) => {
        invoke('engine_preload_next', { url: targetUrl, trackId: id }).catch(() => {});
      }).catch(() => {});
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

/** Robust Dual-Deck Seamless Overlapping Crossfade */
async function performCrossfade(nextTrack: Track, xfadeSec: number) {
  // STRICT MUTEX: Prevent onTimeUpdate and Watchdog from firing concurrent crossfades!
  if (isCrossfading || isStartingCrossfade || isFetchingStream) return;
  const nextTrackId = getTrackId(nextTrack);
  if (!nextTrackId) return;

  isStartingCrossfade = true;

  const prevActive = getActiveAudio();
  const standby = getStandbyAudio();
  if (!prevActive || !standby) {
    isStartingCrossfade = false;
    isCrossfading = false;
    usePlayerStore.getState().nextTrack();
    return;
  }

  try {
    // Check if standby has a FRESH (< 50s old), error-free buffered stream for nextTrackId
    const socketAgeMs = Date.now() - standbyPrimedTimestamp;
    let nextUrl = standby.src;
    const isStandbyFreshAndReady =
      standbyPrimedTrackId === nextTrackId &&
      socketAgeMs < 50000 &&
      Boolean(nextUrl) &&
      !nextUrl.includes('localhost:3001') &&
      standby.readyState >= 2 &&
      !standby.error;

    if (!isStandbyFreshAndReady) {
      const resolved = await resolveStreamUrl(nextTrack);
      if (resolved) {
        nextUrl = resolved;
        standbyPrimedTrackId = nextTrackId;
        standbyPrimedTimestamp = Date.now();
        standby.src = resolved;
        standby.preload = 'auto';
        standby.load();
      }
    }

    if (!usePlayerStore.getState().isPlaying || !nextUrl || nextUrl.includes('localhost:3001')) {
      isStartingCrossfade = false;
      if (prevActive.ended) {
        usePlayerStore.getState().nextTrack();
      }
      return;
    }

    // Wait for standby buffer to reach readyState >= 2 before starting crossfade
    let canPlayOk = await waitForAudioCanPlay(standby, 3500);
    if (!canPlayOk) {
      // Stale/expired CDN URL or socket drop: force fresh re-resolution once!
      const freshUrl = await resolveStreamUrl({ ...nextTrack, audioUrl: '' });
      if (freshUrl) {
        nextUrl = freshUrl;
        standbyPrimedTrackId = nextTrackId;
        standbyPrimedTimestamp = Date.now();
        standby.src = freshUrl;
        standby.preload = 'auto';
        standby.load();
        canPlayOk = await waitForAudioCanPlay(standby, 3500);
      }
    }

    if (!canPlayOk || !usePlayerStore.getState().isPlaying) {
      isStartingCrossfade = false;
      if (prevActive.ended) {
        usePlayerStore.getState().nextTrack();
      }
      return;
    }

    initAudioContext();
    if (audioCtx && audioCtx.state === 'suspended') {
      audioCtx.resume().catch(() => {});
    }

    const outgoingGain = currentActive === 'A' ? gainA : gainB;
    const incomingGain = currentActive === 'A' ? gainB : gainA;
    const initialVol = usePlayerStore.getState().volume ?? 1;

    // Lock isCrossfading = true BEFORE standby.play() so onPlaying/onCanPlay listeners
    // never call syncAudioNodeVolume() and snap gains!
    isCrossfading = true;
    isStartingCrossfade = false;
    lastTransitionTimestamp = Date.now();

    standby.currentTime = 0;
    standby.volume = 0.01;
    standby.muted = false;

    if (audioCtx && incomingGain) {
      const audioNow = audioCtx.currentTime;
      incomingGain.gain.cancelScheduledValues(audioNow);
      incomingGain.gain.value = 0.0001;
      incomingGain.gain.setValueAtTime(0.0001, audioNow);
    }

    try {
      await standby.play();
    } catch (playErr) {
      console.warn('[Crossfade] Standby play() rejected, advancing normally:', playErr);
      isCrossfading = false;
      if (audioCtx && outgoingGain) {
        const audioNow = audioCtx.currentTime;
        outgoingGain.gain.cancelScheduledValues(audioNow);
        outgoingGain.gain.value = initialVol;
        outgoingGain.gain.setValueAtTime(initialVol, audioNow);
      }
      if (prevActive) prevActive.volume = initialVol;
      if (prevActive.ended) {
        usePlayerStore.getState().nextTrack();
      }
      return;
    }

    const outgoingAudio = prevActive;
    const incomingAudio = standby;

    // ── SWAP ACTIVE DECK POINTER IMMEDIATELY TO INCOMING DECK ──
    currentLoadedTrackId = nextTrackId;
    currentActive = currentActive === 'A' ? 'B' : 'A';
    standbyPrimedTrackId = null;

    // Native Audio Engine Dual-Deck Crossfade Execution (Tauri)
    if (typeof window !== 'undefined' && ('__TAURI_INTERNALS__' in window || '__TAURI__' in window)) {
      import('@tauri-apps/api/core').then(({ invoke }) => {
        invoke('engine_trigger_crossfade', {
          nextUrl: nextUrl || '',
          nextTrackId: nextTrackId,
          durationSecs: nextTrack.duration || 0,
        }).catch(() => {});
      }).catch(() => {});
    }

    // ── ADVANCE STORE & SYNCHRONIZE UI IMMEDIATELY ──
    lastTransitionTimestamp = Date.now();
    usePlayerStore.getState().nextTrack();
    const newTrack = usePlayerStore.getState().currentTrack;

    const newDur = (incomingAudio && !isNaN(incomingAudio.duration) && isFinite(incomingAudio.duration) && incomingAudio.duration > 0)
      ? incomingAudio.duration
      : (newTrack?.duration || 0);

    useAudioStateStore.setState({
      duration: newDur,
      currentTime: 0,
      isLoading: false,
    });

    // ── 60FPS DUAL-LAYER PERCEPTUAL CROSSFADE LOOP (WebAudio Gain + HTML5 Element Volume) ──
    const fadeStartTime = performance.now();
    const fadeDurationMs = Math.max(500, xfadeSec * 1000);

    if (crossfadeVolumeInterval) clearInterval(crossfadeVolumeInterval);
    if (audioCtx && outgoingGain && incomingGain) {
      const now = audioCtx.currentTime;
      outgoingGain.gain.cancelScheduledValues(now);
      incomingGain.gain.cancelScheduledValues(now);
    }

    crossfadeVolumeInterval = setInterval(() => {
      const elapsed = performance.now() - fadeStartTime;
      const progress = Math.min(1, Math.max(0, elapsed / fadeDurationMs));
      const liveUserVol = usePlayerStore.getState().volume ?? 1;

      const targetOutVol = getPerceptualFadeOutGain(liveUserVol, progress);
      const targetInVol = getPerceptualFadeInGain(liveUserVol, progress);

      if (audioCtx && outgoingGain && incomingGain && audioCtx.state === 'running') {
        const now = audioCtx.currentTime;
        outgoingGain.gain.setValueAtTime(Math.max(0.0001, targetOutVol), now);
        incomingGain.gain.setValueAtTime(Math.max(0.0001, targetInVol), now);
        if (outgoingAudio) outgoingAudio.volume = Math.max(0, Math.min(1, 1 - progress * 0.85));
        if (incomingAudio) incomingAudio.volume = 1.0;
      } else {
        if (outgoingAudio) outgoingAudio.volume = targetOutVol;
        if (incomingAudio) incomingAudio.volume = targetInVol;
      }

      if (progress >= 1) {
        clearInterval(crossfadeVolumeInterval);
        crossfadeVolumeInterval = null;
      }
    }, 16);

    // ── TIMED CLEANUP OF OUTGOING DECK ONLY ──
    if (crossfadeTimeout) clearTimeout(crossfadeTimeout);
    crossfadeTimeout = setTimeout(() => {
      if (crossfadeVolumeInterval) {
        clearInterval(crossfadeVolumeInterval);
        crossfadeVolumeInterval = null;
      }

      try {
        outgoingAudio.pause();
        outgoingAudio.currentTime = 0;
        outgoingAudio.removeAttribute('src');
        outgoingAudio.load();
      } catch {}

      const finalVol = usePlayerStore.getState().volume ?? 1;

      if (audioCtx && gainA && gainB) {
        const now = audioCtx.currentTime;
        const activeGain = currentActive === 'A' ? gainA : gainB;
        const idleGain = currentActive === 'A' ? gainB : gainA;
        activeGain.gain.cancelScheduledValues(now);
        activeGain.gain.value = finalVol;
        activeGain.gain.setValueAtTime(finalVol, now);
        idleGain.gain.cancelScheduledValues(now);
        idleGain.gain.value = 0.0001;
        idleGain.gain.setValueAtTime(0.0001, now);
        if (incomingAudio) incomingAudio.volume = 1.0;
      } else {
        if (incomingAudio) incomingAudio.volume = finalVol;
        if (outgoingAudio) outgoingAudio.volume = 0;
      }

      if (incomingAudio && incomingAudio.paused && usePlayerStore.getState().isPlaying) {
        incomingAudio.play().catch(() => {});
      }

      isCrossfading = false;
      crossfadeTimeout = null;
    }, fadeDurationMs + 120);
  } catch (crossErr) {
    console.error('[Crossfade] Unexpected crossfade error:', crossErr);
    isStartingCrossfade = false;
    isCrossfading = false;
    if (crossfadeVolumeInterval) {
      clearInterval(crossfadeVolumeInterval);
      crossfadeVolumeInterval = null;
    }
    if (audioCtx) {
      const now = audioCtx.currentTime;
      const activeGain = currentActive === 'A' ? gainA : gainB;
      const finalVol = usePlayerStore.getState().volume ?? 1;
      activeGain?.gain.cancelScheduledValues(now);
      activeGain?.gain.setValueAtTime(finalVol, now);
    }
    if (prevActive.ended) {
      usePlayerStore.getState().nextTrack();
    }
  }
}

/** Attach listeners ONCE globally to persistent audio nodes */
function ensureGlobalListeners() {
  if (typeof window === 'undefined' || listenersAttached) return;
  ensureAudioNodes();
  if (!audioA || !audioB) return;
  listenersAttached = true;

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

  const setupNodeListeners = (el: HTMLAudioElement, tag: 'A' | 'B') => {
    const isThisActive = () => currentActive === tag;

    const updateDurationIfValid = (targetDuration?: number) => {
      const val = targetDuration !== undefined ? targetDuration : el.duration;
      if (val && !isNaN(val) && isFinite(val) && val > 0) {
        useAudioStateStore.setState((prev) => (Math.abs(prev.duration - val) > 0.5 ? { duration: val } : {}));
      }
    };

    const onLoadedMetadata = () => {
      if (isThisActive()) updateDurationIfValid();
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
      if (!isThisActive()) return;

      const cur = el.currentTime || 0;
      const elDur = (el.duration && !isNaN(el.duration) && isFinite(el.duration) && el.duration > 0)
        ? el.duration
        : (usePlayerStore.getState().currentTrack?.duration || 0);

      useAudioStateStore.setState({
        currentTime: cur,
        duration: elDur > 0 ? elDur : 0,
      });

      const now = Date.now();
      // Guard: strictly ignore crossfade triggers during post-transition cooldown or early playback
      if (now - lastTransitionTimestamp < 3000 || cur < 15) {
        return;
      }

      const { queue, currentIndex, crossfadeDuration, repeatMode } = usePlayerStore.getState();
      const xfadeSec = Math.max(0, crossfadeDuration || 0);

      // ── 0. Log Play History (after 30s or 50% of song) ──
      const currentTrack = usePlayerStore.getState().currentTrack;
      const currentTrackId = currentTrack ? getTrackId(currentTrack) : null;
      if (currentTrackId && currentTrackId !== loggedTrackId) {
        if (elDur > 0 && cur >= Math.min(30, elDur * 0.5)) {
          loggedTrackId = currentTrackId;
          api.post('/history', currentTrack).catch(() => {});
        }
      }

      // ── 1. Just-In-Time Next-Track Standby Socket Priming (at d - Math.max(25, xfadeSec + 15)) ──
      const warmupLeadSec = Math.max(25, xfadeSec + 15);
      if ((elDur > (warmupLeadSec + 5) && cur >= elDur - warmupLeadSec) || (elDur === 0 && cur >= 30)) {
        const nextTrack = queue[currentIndex + 1];
        const nextId = getTrackId(nextTrack);
        const standby = getStandbyAudio();
        const isStale = Date.now() - standbyPrimedTimestamp > 45000;
        if (nextTrack && nextId && (!standby?.src || nextId !== warmedUpTrackId || isStale)) {
          warmedUpTrackId = nextId;
          warmupStandbyTrack(nextTrack, { isSoleStandby: true });
        }
      }

      // ── 2. Osmosis Seamless Overlapping Crossfade (at duration - crossfadeDuration) ──
      // Skip crossfade if sleep timer "end-of-song" is active — let the song end naturally
      const sleepTimerState = useSleepTimerStore.getState();
      const blockCrossfadeForSleep = sleepTimerState.isActive && sleepTimerState.mode === 'end-of-song';

      const nextTrack = queue[currentIndex + 1];

      const canTriggerOsmosis =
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
      if (!isThisActive() || isCrossfading || isStartingCrossfade) return;
      const now = Date.now();
      // Guard: strictly ignore ended event if transition occurred within 3 seconds
      if (now - lastTransitionTimestamp < 3000) return;

      const elDur = (el.duration && !isNaN(el.duration) && isFinite(el.duration) && el.duration > 0)
        ? el.duration
        : (usePlayerStore.getState().currentTrack?.duration || 0);

      // ── Premature Ended Protection ──
      // If the song supposedly "ended" but currentTime is not near duration (e.g. at 20-30s of a 3-4 min song),
      const cur = el.currentTime || 0;
      const isNaturallyFinished = elDur > 0 ? (cur >= Math.max(20, elDur - 8) || cur >= elDur * 0.85 || cur >= 25) : cur >= 25;
      if (!isNaturallyFinished && cur < 25) {
        console.warn(`[AudioPlayer] Premature stream end detected at ${cur.toFixed(1)}s (duration: ${elDur.toFixed(1)}s). Attempting stream resume...`);
        try {
          if (el.src) {
            el.currentTime = cur;
            if (usePlayerStore.getState().isPlaying) {
              el.play().catch(() => {});
            }
          }
        } catch {}
        return;
      }

      // ── Sleep Timer: "End of Song" mode intercept ──
      const sleepState = useSleepTimerStore.getState();
      if (sleepState.isActive && sleepState.mode === 'end-of-song') {
        // Song ended — stop playback, cancel the timer, restore volume
        usePlayerStore.getState().setIsPlaying(false);
        sleepState.cancelTimer();
        return; // Do NOT advance to next track
      }

      // ── Repeat Mode: "one" intercept ──
      const currentRepeatMode = usePlayerStore.getState().repeatMode;
      if (currentRepeatMode === 'one') {
        el.currentTime = 0;
        el.play().catch(() => {});
        useAudioStateStore.setState({ currentTime: 0 });
        usePlayerStore.getState().setIsPlaying(true);
        lastTransitionTimestamp = Date.now();
        return;
      }

      lastTransitionTimestamp = Date.now();
      usePlayerStore.getState().nextTrack();
    };

    const onWaiting = () => {
      if (!isThisActive()) return;
      useAudioStateStore.setState({ isLoading: true });

      const elDur = (el.duration && !isNaN(el.duration) && isFinite(el.duration) && el.duration > 0)
        ? el.duration
        : (usePlayerStore.getState().currentTrack?.duration || 0);

      const cur = el.currentTime || 0;
      const { crossfadeDuration, queue, currentIndex, repeatMode } = usePlayerStore.getState();
      const xfadeSec = Math.max(0, crossfadeDuration || 0);
      const nextTrack = queue[currentIndex + 1];

      // If stream stalled within crossfade window and crossfade is enabled, let Osmosis crossfade smoothly!
      if (xfadeSec > 0 && !isCrossfading && !isStartingCrossfade && nextTrack && elDur >= (xfadeSec + 2) && cur >= elDur - xfadeSec) {
        console.log(`[AudioPlayer] Stream waiting near end with crossfade enabled. Triggering Osmosis (${xfadeSec}s)...`);
        performCrossfade(nextTrack, xfadeSec);
        return;
      }

      // Stalled-near-end check: ONLY apply when crossfade is disabled (0s) and song reached final 1.2s!
      if (xfadeSec === 0 && cur >= 30 && elDur >= 35 && cur >= elDur * 0.95 && (elDur - cur) <= 1.2 && !isCrossfading && !isStartingCrossfade) {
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
      if (isThisActive()) {
        useAudioStateStore.setState({ isLoading: false });
        updateDurationIfValid();
        syncAudioNodeVolume();
      }
    };

    const onPlaying = () => {
      if (isThisActive()) {
        useAudioStateStore.setState({ isLoading: false });
        updateDurationIfValid();
        syncAudioNodeVolume();
      }
    };

    const onError = () => {
      if (!isThisActive()) return;
      useAudioStateStore.setState({ isLoading: false });

      const mediaErr = el.error;
      console.warn('[AudioPlayer] Audio playback error on node', tag, {
        code: mediaErr?.code,
        message: mediaErr?.message,
        src: el.src,
      });

      const { currentTrack, queue, currentIndex, isAutoplayEnabled, nextTrack, setIsPlaying } = usePlayerStore.getState();
      const trackId = currentTrack ? getTrackId(currentTrack) : '';
      const apiUrl = getBaseApiUrl();
      const directProxyUrl = trackId ? `${apiUrl}/music/proxy/youtube/${encodeURIComponent(trackId)}` : '';

      // Fallback 1: If current src failed and was not yet the primary backend proxy, retry immediately with proxy
      if (directProxyUrl && el.src !== directProxyUrl && (!currentTrack?.provider || currentTrack.provider === 'youtube')) {
        console.log('[AudioPlayer] Attempting fallback to backend streaming proxy:', directProxyUrl);
        el.src = directProxyUrl;
        el.load();
        if (usePlayerStore.getState().isPlaying) {
          el.play().catch((playErr) => {
            console.warn('[AudioPlayer] Proxy retry play blocked or failed:', playErr.message);
          });
        }
        return;
      }

      // Mid-song error recovery: if error happened while already deep into playback, attempt in-place resume once
      const curPos = el.currentTime || 0;
      if (curPos > 8 && !(el as any).__errorRetried) {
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
      (el as any).__errorRetried = false;

      // Fallback 2: Cascade skip protection (halt if 3 or more errors occur within 3 seconds)
      const now = Date.now();
      if (now - lastErrorSkipTime < 3000) {
        consecutiveErrorSkips++;
      } else {
        consecutiveErrorSkips = 1;
      }
      lastErrorSkipTime = now;

      if (consecutiveErrorSkips >= 3) {
        console.error('[AudioPlayer] Cascade skip protection triggered. Stopping playback.');
        setIsPlaying(false);
        consecutiveErrorSkips = 0;
        return;
      }

      // Auto-advance to next track if queue has items or autoplay is enabled
      if (isAutoplayEnabled || currentIndex < queue.length - 1) {
        setTimeout(() => {
          nextTrack();
        }, 1200);
      } else {
        setIsPlaying(false);
      }
    };

    el.addEventListener('loadedmetadata', onLoadedMetadata);
    el.addEventListener('durationchange', onDurationChange);
    el.addEventListener('loadeddata', onLoadedData);
    el.addEventListener('timeupdate', onTimeUpdate);
    el.addEventListener('ended', onEnded);
    el.addEventListener('waiting', onWaiting);
    el.addEventListener('canplay', onCanPlay);
    el.addEventListener('playing', onPlaying);
    el.addEventListener('error', onError);
  };

  setupNodeListeners(audioA, 'A');
  setupNodeListeners(audioB, 'B');
}

export function useAudioPlayer() {
  const { currentTrack, isPlaying, setIsPlaying, volume, playNext, queue, currentIndex } = usePlayerStore();
  const { currentTime, duration, isLoading } = useAudioStateStore();

  const playNextRef = useRef(playNext);
  useEffect(() => {
    playNextRef.current = playNext;
  }, [playNext]);

  // Ensure singleton audio nodes & listeners are initialized
  useEffect(() => {
    ensureGlobalListeners();
  }, []);

  // Update volume on singleton nodes & gains
  useEffect(() => {
    // CRITICAL: Never mutate gains or deck volumes while active crossfade is in progress!
    if (isCrossfading || isStartingCrossfade) return;

    if (audioA) audioA.volume = volume;
    if (audioB) audioB.volume = volume;

    if (audioCtx && gainA && gainB) {
      const activeGain = currentActive === 'A' ? gainA : gainB;
      const isFading = useSleepTimerStore.getState().isFadingOut;
      if (!isFading) {
        activeGain.gain.setValueAtTime(volume, audioCtx.currentTime);
      }
    }
  }, [volume]);

  // Handle native Web Audio Sleep Timer fade-out
  useEffect(() => {
    const unsub = useSleepTimerStore.subscribe((state, prevState) => {
      if (state.isFadingOut && !prevState.isFadingOut) {
        if (!audioCtx || !gainA || !gainB) return;
        const activeGain = currentActive === 'A' ? gainA : gainB;
        const now = audioCtx.currentTime;
        activeGain.gain.setValueAtTime(activeGain.gain.value, now);
        activeGain.gain.linearRampToValueAtTime(0.001, now + 15);
      } else if (!state.isFadingOut && prevState.isFadingOut) {
        if (!audioCtx || !gainA || !gainB) return;
        const activeGain = currentActive === 'A' ? gainA : gainB;
        const now = audioCtx.currentTime;
        activeGain.gain.cancelScheduledValues(now);
        activeGain.gain.setValueAtTime(volume, now);
      }
    });
    return () => unsub();
  }, [volume]);

  // ── Speculative Queue URL Pipeline (Resolves URLs into cache at 0:00 without opening idle <audio> sockets 3 mins early) ──
  useEffect(() => {
    if (currentIndex === -1 || queue.length === 0) return;

    const nextTrack = queue[currentIndex + 1];
    const afterNextTrack = queue[currentIndex + 2];

    if (nextTrack) {
      warmupStandbyTrack(nextTrack, { isSoleStandby: false });
    }
    if (afterNextTrack) {
      warmupStandbyTrack(afterNextTrack, { isSoleStandby: false });
    }
  }, [currentIndex, queue]);

  // ── Track Change & Playback Stream Handler ──────────────────────────────
  useEffect(() => {
    const fetchAndPlayStream = async () => {
      if (!currentTrack) return;
      const trackId = getTrackId(currentTrack);
      if (!trackId) return;

      // If track was already loaded and transitioned into, synchronize duration and return
      if (currentLoadedTrackId === trackId) {
        const active = getActiveAudio();
        const activeDur = (active && !isNaN(active.duration) && isFinite(active.duration) && active.duration > 0)
          ? active.duration
          : (currentTrack.duration || 0);

        useAudioStateStore.setState({
          duration: activeDur,
          currentTime: active ? active.currentTime : 0,
          isLoading: false,
        });
        return;
      }

      if (isFetchingStream || activeLoadingTrackId === trackId) return;
      isFetchingStream = true;
      activeLoadingTrackId = trackId;

      // Abort any lingering crossfade timeout on manual song change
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

      // CRITICAL: Immediately pause and mute both audio nodes to prevent any audio leakage
      // from the previous track while resolving the new track stream URL!
      if (audioA) {
        try { audioA.pause(); } catch {}
      }
      if (audioB) {
        try { audioB.pause(); } catch {}
      }
      if (audioCtx && gainA && gainB) {
        const now = audioCtx.currentTime;
        gainA.gain.cancelScheduledValues(now);
        gainA.gain.setValueAtTime(0.0001, now);
        gainB.gain.cancelScheduledValues(now);
        gainB.gain.setValueAtTime(0.0001, now);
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

      const targetUrl = await resolveStreamUrl(currentTrack);

      const active = getActiveAudio();
      const standby = getStandbyAudio();

      if (!active || !standby || !targetUrl) {
        useAudioStateStore.setState({ isLoading: false });
        isFetchingStream = false;
        activeLoadingTrackId = null;
        return;
      }

      try {
        // Check if Standby Audio was recently pre-buffered (< 45s old) and is genuinely ready (readyState >= 2)
        const standbyAgeMs = Date.now() - standbyPrimedTimestamp;
        const isStandbyReady =
          standby.src === targetUrl &&
          standbyPrimedTrackId === trackId &&
          standbyAgeMs < 45000 &&
          standby.readyState >= 2 &&
          !standby.error;

        if (isStandbyReady) {
          const prevActive = active;
          const nextActive = standby;

          // Swap active pointer
          currentActive = currentActive === 'A' ? 'B' : 'A';
          lastTransitionTimestamp = Date.now();

          // Immediately pause and detach outgoing audio
          try {
            prevActive.pause();
            prevActive.currentTime = 0;
            prevActive.removeAttribute('src');
            prevActive.load();
          } catch {}

          if (audioCtx && gainA && gainB) {
            const now = audioCtx.currentTime;
            const activeGain = currentActive === 'A' ? gainA : gainB;
            const outgoingGain = currentActive === 'A' ? gainB : gainA;

            outgoingGain.gain.cancelScheduledValues(now);
            outgoingGain.gain.setValueAtTime(0.0001, now);

            activeGain.gain.cancelScheduledValues(now);
            activeGain.gain.setValueAtTime(volume, now);
          }

          const nextDur = (nextActive && !isNaN(nextActive.duration) && isFinite(nextActive.duration) && nextActive.duration > 0)
            ? nextActive.duration
            : (currentTrack.duration || 0);

          useAudioStateStore.setState({
            duration: nextDur,
            currentTime: nextActive ? nextActive.currentTime : 0,
            isLoading: false,
          });

          usePlayerStore.getState().setIsInstantLaunch(true);
          setTimeout(() => {
            usePlayerStore.getState().setIsInstantLaunch(false);
          }, 3500);

          const shouldPlaySwap = usePlayerStore.getState().isPlaying;
          if (shouldPlaySwap) {
            nextActive.play().catch((err) => {
              console.warn('Playback blocked by autoplay policy:', err.message);
            });
          } else {
            nextActive.pause();
          }

          if (targetUrl && !targetUrl.startsWith('blob:')) {
            import('@/lib/audioCache')
              .then(({ autoCacheTrackAudio }) => autoCacheTrackAudio(trackId, targetUrl))
              .catch(() => {});
          }
          currentLoadedTrackId = trackId;
          activeLoadingTrackId = null;
          isFetchingStream = false;
          return;
        }

        // Standard Load onto Active Node
        lastTransitionTimestamp = Date.now();
        if (active.src !== targetUrl) {
          active.src = targetUrl;
          active.load();
        }

        const shouldPlayStd = usePlayerStore.getState().isPlaying;
        if (shouldPlayStd) {
          active.play().then(() => {
            if (audioCtx && gainA && gainB) {
              const activeGain = currentActive === 'A' ? gainA : gainB;
              activeGain.gain.cancelScheduledValues(audioCtx.currentTime);
              activeGain.gain.setValueAtTime(volume, audioCtx.currentTime);
            }
          }).catch((err) => {
            console.warn('Playback blocked by autoplay policy:', err.message);
          });
        } else {
          active.pause();
        }

        if (targetUrl && !targetUrl.startsWith('blob:')) {
          import('@/lib/audioCache')
            .then(({ autoCacheTrackAudio }) => autoCacheTrackAudio(trackId, targetUrl))
            .catch(() => {});
        }

        currentLoadedTrackId = trackId;
        activeLoadingTrackId = null;
      } catch (error) {
        console.error('Failed to play track:', error);
        setIsPlaying(false);
        useAudioStateStore.setState({ isLoading: false });
        currentLoadedTrackId = null;
        activeLoadingTrackId = null;
      } finally {
        isFetchingStream = false;
        activeLoadingTrackId = null;
      }
    };

    fetchAndPlayStream();
  }, [currentTrack]);

  // Handle Play/Pause
  useEffect(() => {
    const active = getActiveAudio();
    if (!active || !active.src) return;

    if (isPlaying) {
      if (!isFetchingStream && active.paused) {
        if (audioCtx && audioCtx.state === 'suspended') {
          audioCtx.resume().catch(() => {});
        }
        active.play().catch((err) => {
          console.warn('Playback interrupted:', err.message);
        });
      }
    } else if (!isPlaying && !active.paused) {
      active.pause();
    }
  }, [isPlaying]);

  const togglePlay = useCallback(() => {
    const { currentTrack, isPlaying, setIsPlaying } = usePlayerStore.getState();
    if (!currentTrack) return;
    setIsPlaying(!isPlaying);
  }, []);

  const seek = useCallback((time: number) => {
    const active = getActiveAudio();
    if (active) {
      active.currentTime = time;
      useAudioStateStore.setState({ currentTime: time });
    }
  }, []);

  const active = getActiveAudio();
  const effectiveDuration =
    (duration > 0 ? duration : 0) ||
    (active && !isNaN(active.duration) && isFinite(active.duration) && active.duration > 0 ? active.duration : 0) ||
    (currentTrack?.duration && currentTrack.duration > 0 ? currentTrack.duration : 0);

  return {
    isLoading,
    togglePlay,
    seek,
  };
}
