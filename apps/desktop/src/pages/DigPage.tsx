/* Hallmark · genre: atmospheric · macrostructure: Workbench · design-system: design.md · designed-as-app */
import React, { useCallback, useEffect, useMemo, useRef, useState } from 'react';
import {
  AlignLeft,
  ChevronDown,
  ChevronUp,
  Heart,
  ListPlus,
  Loader2,
  Pause,
  Play,
  Plus,
  Radio,
  SlidersHorizontal,
  Volume2,
} from 'lucide-react';
import { AnimatePresence, motion } from 'framer-motion';
import { toast } from 'sonner';
import {
  LivingCoverCanvas,
  TrackMenu,
  YoutubeStreamProvider,
  useAddFavorite,
  useDiscoveryStore,
  useFavorites,
  useNavigationStore,
  usePlayerStore,
  usePlaylists,
  useRemoveFavorite,
  useUIStore,
  buildDiscoveryExclusions,
  buildUnheardQueryCacheKey,
  detectChorusStartSeconds,
  extractPlainChorusExcerpt,
  fetchDeezerPreviewUrl,
  fetchPreviewAsBlobUrl,
  isSameTrack,
  readDigWarmCache,
  runUnheardDiscovery,
  sharedLyricsWaterfall,
  sqliteGetHistory,
  type Track,
  type UnheardDiscoveryCandidate,
  type UnheardEra,
  type UnheardLanguage,
} from '@melo/ui';

type WaterfallLyricLine = NonNullable<
  Awaited<ReturnType<typeof sharedLyricsWaterfall.fetchLyrics>>
>['lyrics'][number];

interface VibeChip {
  id: string;
  label: string;
  language: UnheardLanguage;
  era: UnheardEra;
  moods: string[];
}

interface PlayableDigSource {
  url: string;
  isBlob: boolean;
  isFullStream: boolean;
}

const DIG_VIBE_CHIPS: ReadonlyArray<VibeChip> = [
  { id: 'for-you', label: 'For You', language: 'any', era: 'any', moods: [] },
  { id: 'hindi-indie', label: 'Hindi + Indie', language: 'hindi', era: 'any', moods: ['Indie'] },
  { id: 'english', label: 'English', language: 'english', era: 'any', moods: [] },
  { id: 'punjabi', label: 'Punjabi', language: 'punjabi', era: 'any', moods: [] },
  { id: 'deep-cuts', label: 'Deep Cuts', language: 'any', era: 'deepCuts', moods: [] },
];

const AUTO_SCROLL_SLEEP_LIMIT = 15;
const SETTLE_DEBOUNCE_MS = 380;
const FAST_BROWSE_WINDOW_MS = 5000;
const FAST_BROWSE_SKIP_THRESHOLD = 3;
const FAST_BROWSE_EXIT_DWELL_MS = 1500;
const STANDBY_PREBUFFER_DWELL_MS = 2500;
const IDLE_LOOP_GUARD_MS = 60_000;
const CHORUS_CLIP_SEC = 30;
const MAX_BLOB_CACHE = 20;

export function DigPage() {
  const {
    query,
    candidates,
    loadedQueryKey,
    loading,
    autoScroll,
    boostedArtists,
    penalizedArtists,
    setQuery,
    setCandidates,
    appendCandidates,
    setLoading,
    setTunerOpen,
    setAutoScroll,
    boostArtist,
    penalizeArtist,
    dismissCandidate,
  } = useDiscoveryStore();

  const { data: favorites } = useFavorites();
  const { data: playlists } = usePlaylists();
  const addFavorite = useAddFavorite();
  const removeFavorite = useRemoveFavorite();
  const openPlaylistModal = useUIStore((s) => s.openPlaylistModal);
  const addToQueue = usePlayerStore((s) => s.addToQueue);
  const setQueue = usePlayerStore((s) => s.setQueue);
  const playerVolume = usePlayerStore((s) => s.volume);
  const navigate = useNavigationStore((s) => s.navigate);

  const [historyTracks, setHistoryTracks] = useState<Track[]>([]);
  const [activeIndex, setActiveIndex] = useState(0);
  const [isPlaying, setIsPlaying] = useState(false);
  const [isFullStreamMode, setIsFullStreamMode] = useState(false);
  const [previewBuffering, setPreviewBuffering] = useState(false);
  const [autoplayBlocked, setAutoplayBlocked] = useState(false);
  const [audioStatusNote, setAudioStatusNote] = useState<string | null>(null);
  const [lyricsVisible, setLyricsVisible] = useState(true);
  const [lyricExcerpt, setLyricExcerpt] = useState<string[]>([]);
  const [syncedLines, setSyncedLines] = useState<WaterfallLyricLine[]>([]);
  const [hasLyrics, setHasLyrics] = useState(false);
  const [centerPulse, setCenterPulse] = useState<'play' | 'pause' | null>(null);
  const [heartBurstKey, setHeartBurstKey] = useState(0);
  const [autoAdvanceCount, setAutoAdvanceCount] = useState(0);
  const [fastBrowseMode, setFastBrowseMode] = useState(false);
  const [previewProgress, setPreviewProgress] = useState(0);
  const [currentTimeSec, setCurrentTimeSec] = useState(0);

  // Root container ref for non-passive wheel listener (prevents MainLayout scroll!)
  const rootRef = useRef<HTMLDivElement | null>(null);

  // Dual-deck ping-pong `<audio>` refs (no hardcoded `muted` attribute!)
  const deckARef = useRef<HTMLAudioElement | null>(null);
  const deckBRef = useRef<HTMLAudioElement | null>(null);
  const activeDeckSlotRef = useRef<'A' | 'B'>('A');
  const standbyTrackIdRef = useRef<string | null>(null);
  const standbySourceRef = useRef<PlayableDigSource | null>(null);

  // Bounded session blob cache (revokes evicted/unmounted object URLs cleanly)
  const sessionBlobCacheRef = useRef<Map<string, PlayableDigSource>>(new Map());
  const chorusStartRef = useRef<number>(0);
  const fallbackAttemptedRef = useRef<Set<string>>(new Set());

  const getActiveDeck = useCallback(
    () => (activeDeckSlotRef.current === 'A' ? deckARef.current : deckBRef.current),
    []
  );
  const getStandbyDeck = useCallback(
    () => (activeDeckSlotRef.current === 'A' ? deckBRef.current : deckARef.current),
    []
  );
  const swapDecks = useCallback(() => {
    activeDeckSlotRef.current = activeDeckSlotRef.current === 'A' ? 'B' : 'A';
  }, []);

  const rememberSessionSource = useCallback((trackId: string, source: PlayableDigSource) => {
    const map = sessionBlobCacheRef.current;
    if (map.has(trackId)) map.delete(trackId);
    map.set(trackId, source);
    while (map.size > MAX_BLOB_CACHE) {
      const oldestKey = map.keys().next().value;
      if (!oldestKey) break;
      const evicted = map.get(oldestKey);
      map.delete(oldestKey);
      if (evicted?.isBlob && evicted.url.startsWith('blob:')) {
        try {
          URL.revokeObjectURL(evicted.url);
        } catch {}
      }
    }
  }, []);

  // Stable refs so toggling Auto, exiting Fast-Browse, or appending never restarts audio
  const candidatesRef = useRef<UnheardDiscoveryCandidate[]>(candidates);
  const autoScrollRef = useRef<boolean>(autoScroll);
  const fastBrowseRef = useRef<boolean>(fastBrowseMode);
  const activeIndexRef = useRef<number>(activeIndex);
  const volumeRef = useRef<number>(playerVolume);
  const syncedLinesRef = useRef<WaterfallLyricLine[]>(syncedLines);
  const isFullStreamRef = useRef<boolean>(isFullStreamMode);
  const settledReelKeyRef = useRef<string>('');
  useEffect(() => { candidatesRef.current = candidates; }, [candidates]);
  useEffect(() => { autoScrollRef.current = autoScroll; }, [autoScroll]);
  useEffect(() => { fastBrowseRef.current = fastBrowseMode; }, [fastBrowseMode]);
  useEffect(() => { activeIndexRef.current = activeIndex; }, [activeIndex]);
  useEffect(() => { volumeRef.current = playerVolume; }, [playerVolume]);
  useEffect(() => { syncedLinesRef.current = syncedLines; }, [syncedLines]);
  useEffect(() => { isFullStreamRef.current = isFullStreamMode; }, [isFullStreamMode]);

  const skipTimestampsRef = useRef<number[]>([]);
  const dwellStartRef = useRef<number>(Date.now());
  const settleTimerRef = useRef<ReturnType<typeof setTimeout> | null>(null);
  const standbyTimerRef = useRef<ReturnType<typeof setTimeout> | null>(null);
  const fastExitTimerRef = useRef<ReturnType<typeof setTimeout> | null>(null);
  const idleGuardTimerRef = useRef<ReturnType<typeof setTimeout> | null>(null);
  const clickRevertTimerRef = useRef<ReturnType<typeof setTimeout> | null>(null);
  const lastClickAtRef = useRef<number>(0);
  const pulseTimerRef = useRef<ReturnType<typeof setTimeout> | null>(null);
  const wheelLockRef = useRef<number>(0);
  const appendingRef = useRef(false);
  const queryKey = buildUnheardQueryCacheKey(query);

  const activeCandidate: UnheardDiscoveryCandidate | undefined = candidates[activeIndex];
  const activeTrack = activeCandidate?.track;
  const activeTrackId = activeTrack ? String(activeTrack.providerTrackId || activeTrack.id || '') : '';
  const activeReelKey = activeTrack ? `${activeIndex}:${activeTrackId}` : '';

  const activeIsFavorite = useMemo(
    () => Boolean(activeTrack && favorites?.some((f) => isSameTrack(f, activeTrack))),
    [activeTrack, favorites]
  );

  // Sync volume/mute live to active deck whenever PlayerBar volume changes
  const applyDeckVolume = useCallback((deck: HTMLAudioElement | null, active: boolean) => {
    if (!deck) return;
    if (!active) {
      deck.muted = true;
      return;
    }
    const vol = Math.max(0, Math.min(1, Number.isFinite(volumeRef.current) ? volumeRef.current : 1));
    deck.volume = vol;
    deck.muted = vol <= 0;
  }, []);

  useEffect(() => {
    applyDeckVolume(getActiveDeck(), true);
    applyDeckVolume(getStandbyDeck(), false);
  }, [playerVolume, applyDeckVolume, getActiveDeck, getStandbyDeck]);

  // Helper: fetch fresh Deezer MP3 -> blob: URL, falling back cleanly to stream_proxy chorus clip
  const loadPlayableDigAudio = useCallback(
    async (
      cand: UnheardDiscoveryCandidate,
      signal: AbortSignal,
      opts?: { forceFullStream?: boolean }
    ): Promise<PlayableDigSource | null> => {
      const tid = String(cand.track.providerTrackId || cand.track.id || '');
      if (!tid) return null;

      if (!opts?.forceFullStream) {
        const cached = sessionBlobCacheRef.current.get(tid);
        if (cached && (!cached.isFullStream)) return cached;

        // Always fetch a fresh Deezer preview URL in this session (never trust expired localStorage tokens!)
        const freshPreviewUrl = await fetchDeezerPreviewUrl(cand.track.title, cand.track.artist, signal);
        if (signal.aborted) return null;
        if (freshPreviewUrl) {
          const blobRes = await fetchPreviewAsBlobUrl(freshPreviewUrl, signal);
          if (signal.aborted) {
            if (blobRes?.isBlob) URL.revokeObjectURL(blobRes.url);
            return null;
          }
          if (blobRes) {
            const source: PlayableDigSource = {
              url: blobRes.url,
              isBlob: blobRes.isBlob,
              isFullStream: false,
            };
            rememberSessionSource(tid, source);
            return source;
          }
        }
      }

      // Full-stream fallback via MELØ's existing desktop resolver / Rust stream_proxy
      try {
        const resolved = await YoutubeStreamProvider.getStreamForTrack(cand.track);
        if (signal.aborted) return null;
        if (resolved?.streamUrl) {
          const source: PlayableDigSource = {
            url: resolved.streamUrl,
            isBlob: false,
            isFullStream: true,
          };
          rememberSessionSource(tid, source);
          return source;
        }
      } catch {}
      return null;
    },
    [rememberSessionSource]
  );

  // Attempt playback with explicit autoplay-blocked UX (never silently swallow rejections!)
  const playDeckSafely = useCallback(
    async (deck: HTMLAudioElement, reelKey: string, startAtSec = 0) => {
      applyDeckVolume(deck, true);
      applyDeckVolume(getStandbyDeck(), false);
      try {
        if (startAtSec > 0 && Number.isFinite(startAtSec)) {
          deck.currentTime = startAtSec;
        }
      } catch {}
      try {
        await deck.play();
        if (settledReelKeyRef.current === reelKey) {
          setIsPlaying(true);
          setAutoplayBlocked(false);
          setAudioStatusNote(null);
        }
      } catch (err: any) {
        if (settledReelKeyRef.current !== reelKey) return;
        setIsPlaying(false);
        const name = String(err?.name || '');
        if (name === 'NotAllowedError') {
          setAutoplayBlocked(true);
          setAudioStatusNote(null);
        } else if (name !== 'AbortError') {
          setAudioStatusNote('Preview unavailable');
        }
      }
    },
    [applyDeckVolume, getStandbyDeck]
  );

  // Clamp activeIndex cleanly whenever candidates shrink
  useEffect(() => {
    if (candidates.length > 0 && activeIndex >= candidates.length) {
      setActiveIndex(candidates.length - 1);
    }
  }, [candidates.length, activeIndex]);

  // Pause main desktop player upon entering Dig; clean up preview decks + blob URLs on unmount
  useEffect(() => {
    const mainAudio = document.querySelector('audio[data-melo-main="true"]') as HTMLAudioElement | null;
    if (mainAudio && !mainAudio.paused) {
      mainAudio.pause();
    }
    usePlayerStore.getState().setIsPlaying(false);

    sqliteGetHistory(60)
      .then((rows) => setHistoryTracks(rows || []))
      .catch(() => {});

    return () => {
      if (settleTimerRef.current) clearTimeout(settleTimerRef.current);
      if (standbyTimerRef.current) clearTimeout(standbyTimerRef.current);
      if (fastExitTimerRef.current) clearTimeout(fastExitTimerRef.current);
      if (idleGuardTimerRef.current) clearTimeout(idleGuardTimerRef.current);
      if (clickRevertTimerRef.current) clearTimeout(clickRevertTimerRef.current);
      if (pulseTimerRef.current) clearTimeout(pulseTimerRef.current);
      deckARef.current?.pause();
      deckBRef.current?.pause();
      if (deckARef.current) deckARef.current.src = '';
      if (deckBRef.current) deckBRef.current.src = '';
      sessionBlobCacheRef.current.forEach((entry) => {
        if (entry.isBlob && entry.url.startsWith('blob:')) {
          try {
            URL.revokeObjectURL(entry.url);
          } catch {}
        }
      });
      sessionBlobCacheRef.current.clear();
    };
  }, []);

  // Load initial / query-scoped warm cache + live fetch (reusing fresh store candidates!)
  useEffect(() => {
    if (candidates.length > 0 && loadedQueryKey === queryKey) {
      return;
    }

    const playlistTracks = (playlists || []).flatMap((p: any) =>
      Array.isArray(p?.tracks) ? p.tracks : []
    );
    const exclusions = buildDiscoveryExclusions({
      favorites: (favorites || []) as Track[],
      playlists: playlistTracks as Track[],
      history: historyTracks,
    });

    const warm = readDigWarmCache(query, exclusions);
    if (warm.length > 0 && candidates.length === 0) {
      setCandidates(warm);
      setActiveIndex(0);
    }

    const controller = new AbortController();
    let mounted = true;
    setLoading(true);
    runUnheardDiscovery({
      query: { ...query, limit: 24 },
      fallbackSeeds: boostedArtists.slice(0, 3),
      penalizedArtists,
      exclusions,
      signal: controller.signal,
    })
      .then((items) => {
        if (!mounted || controller.signal.aborted) return;
        if (items.length > 0) {
          setCandidates(items);
          setActiveIndex(0);
        }
      })
      .finally(() => {
        if (mounted && !controller.signal.aborted) setLoading(false);
      });

    return () => {
      mounted = false;
      controller.abort();
    };
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [queryKey]);

  // Endless auto-append when within 5 cards of end
  useEffect(() => {
    if (candidates.length === 0 || activeIndex < candidates.length - 5 || appendingRef.current) {
      return;
    }
    appendingRef.current = true;
    const playlistTracks = (playlists || []).flatMap((p: any) =>
      Array.isArray(p?.tracks) ? p.tracks : []
    );
    const exclusions = buildDiscoveryExclusions({
      favorites: (favorites || []) as Track[],
      playlists: playlistTracks as Track[],
      history: [...historyTracks, ...candidates.map((c) => c.track)],
    });
    runUnheardDiscovery({
      query: { ...query, limit: 16 },
      fallbackSeeds: boostedArtists.slice(0, 3),
      penalizedArtists,
      exclusions,
      rotation: Math.floor(Date.now() / 1000),
    })
      .then((more) => {
        if (more.length > 0) appendCandidates(more);
      })
      .finally(() => {
        appendingRef.current = false;
      });
  }, [activeIndex, candidates, query, playlists, favorites, historyTracks, boostedArtists, penalizedArtists, appendCandidates]);

  // Helper: fetch lyrics excerpt/synced lines + arm N+1 standby blob pre-buffer
  const hydrateLyricsAndStandby = useCallback(
    (reelKey: string, track: Track, idx: number, controller: AbortController) => {
      const tid = String(track.providerTrackId || track.id || '');
      sharedLyricsWaterfall
        .fetchLyrics({
          trackId: tid,
          title: track.title,
          artist: track.artist,
          duration: track.duration || 0,
          album: track.album,
          videoId: track.provider === 'youtube' ? track.providerTrackId : undefined,
        })
        .then((payload) => {
          if (settledReelKeyRef.current !== reelKey || !payload) return;
          const excerpt = extractPlainChorusExcerpt(undefined, payload.lyrics);
          const hasSynced = Boolean(payload.isLineSynced && payload.lyrics.length >= 6);
          if (hasSynced) {
            setSyncedLines(payload.lyrics);
            const detected = detectChorusStartSeconds(payload.lyrics, track.duration || 0);
            if (isFullStreamRef.current && detected !== null) {
              chorusStartRef.current = detected;
              const deck = getActiveDeck();
              if (deck && deck.currentTime < 5) {
                try {
                  deck.currentTime = detected;
                } catch {}
              }
            }
          }
          if (excerpt.length >= 2 || hasSynced) {
            setLyricExcerpt(excerpt);
            setHasLyrics(true);
          }
        })
        .catch(() => {});

      if (standbyTimerRef.current) clearTimeout(standbyTimerRef.current);
      // Layer 3: 2.5s dwell gate before pre-buffering N+1 audio blob (NO N+1 lyrics fetch!)
      standbyTimerRef.current = setTimeout(async () => {
        if (settledReelKeyRef.current !== reelKey || controller.signal.aborted) return;
        const nextCand = candidatesRef.current[idx + 1];
        if (!nextCand) return;
        const nextId = String(nextCand.track.providerTrackId || nextCand.track.id || '');
        if (!nextId) return;
        const nextSrc = await loadPlayableDigAudio(nextCand, controller.signal);
        const standby = getStandbyDeck();
        if (settledReelKeyRef.current === reelKey && nextSrc && standby) {
          standby.muted = true;
          standby.src = nextSrc.url;
          standby.load();
          standbyTrackIdRef.current = nextId;
          standbySourceRef.current = nextSrc;
        }
      }, STANDBY_PREBUFFER_DWELL_MS);
    },
    [getActiveDeck, getStandbyDeck, loadPlayableDigAudio]
  );

  // Separate effect: autoScroll only updates .loop & idle guard (never restarts audio)
  useEffect(() => {
    const active = getActiveDeck();
    if (active) active.loop = !autoScroll && !isFullStreamMode;
    if (idleGuardTimerRef.current) {
      clearTimeout(idleGuardTimerRef.current);
      idleGuardTimerRef.current = null;
    }
    if (!autoScroll && isPlaying) {
      idleGuardTimerRef.current = setTimeout(() => {
        getActiveDeck()?.pause();
        setIsPlaying(false);
      }, IDLE_LOOP_GUARD_MS);
    }
  }, [autoScroll, isPlaying, isFullStreamMode, getActiveDeck]);

  // Settle / playback effect keyed strictly on activeReelKey (`index:trackId`)
  useEffect(() => {
    const cand = candidatesRef.current[activeIndexRef.current];
    const track = cand?.track;
    if (!activeReelKey || !cand || !track) return;

    settledReelKeyRef.current = activeReelKey;
    const controller = new AbortController();

    if (settleTimerRef.current) clearTimeout(settleTimerRef.current);
    if (standbyTimerRef.current) clearTimeout(standbyTimerRef.current);
    if (fastExitTimerRef.current) clearTimeout(fastExitTimerRef.current);

    dwellStartRef.current = Date.now();
    chorusStartRef.current = 0;
    setLyricExcerpt([]);
    setSyncedLines([]);
    setHasLyrics(false);
    setPreviewProgress(0);
    setCurrentTimeSec(0);
    setAudioStatusNote(null);

    const trackId = String(track.providerTrackId || track.id || '');
    const oldActive = getActiveDeck();
    const oldStandby = getStandbyDeck();

    // Real dual-deck ping-pong swap when N+1 was pre-buffered cleanly!
    if (standbyTrackIdRef.current === trackId && standbySourceRef.current) {
      const prebufferedSrc = standbySourceRef.current;
      oldActive?.pause();
      if (oldActive) oldActive.muted = true;
      swapDecks();
      standbyTrackIdRef.current = null;
      standbySourceRef.current = null;
      setIsFullStreamMode(prebufferedSrc.isFullStream);
      isFullStreamRef.current = prebufferedSrc.isFullStream;
      const swapped = getActiveDeck();
      if (swapped) {
        swapped.loop = !autoScrollRef.current && !prebufferedSrc.isFullStream;
        const startAt = prebufferedSrc.isFullStream ? Math.min(35, (track.duration || 140) * 0.25) : 0;
        chorusStartRef.current = startAt;
        void playDeckSafely(swapped, activeReelKey, startAt);
      }
      if (!fastBrowseRef.current) {
        hydrateLyricsAndStandby(activeReelKey, track, activeIndexRef.current, controller);
      } else {
        fastExitTimerRef.current = setTimeout(() => {
          setFastBrowseMode(false);
          fastBrowseRef.current = false;
          if (settledReelKeyRef.current === activeReelKey) {
            hydrateLyricsAndStandby(activeReelKey, track, activeIndexRef.current, controller);
          }
        }, FAST_BROWSE_EXIT_DWELL_MS);
      }
      return () => controller.abort();
    }

    oldActive?.pause();
    if (oldStandby) oldStandby.muted = true;
    setIsPlaying(false);
    setIsFullStreamMode(false);
    isFullStreamRef.current = false;

    if (fastBrowseRef.current) {
      fastExitTimerRef.current = setTimeout(() => {
        setFastBrowseMode(false);
        fastBrowseRef.current = false;
        if (settledReelKeyRef.current === activeReelKey) {
          hydrateLyricsAndStandby(activeReelKey, track, activeIndexRef.current, controller);
        }
      }, FAST_BROWSE_EXIT_DWELL_MS);
    }

    // Layer 1: settle debounce so rapid flicking fires 0 network calls!
    settleTimerRef.current = setTimeout(async () => {
      if (settledReelKeyRef.current !== activeReelKey || controller.signal.aborted) return;
      setPreviewBuffering(true);
      const source = await loadPlayableDigAudio(cand, controller.signal);
      if (settledReelKeyRef.current !== activeReelKey || controller.signal.aborted) return;
      setPreviewBuffering(false);

      if (!source) {
        setAudioStatusNote('Preview unavailable');
        return;
      }

      setIsFullStreamMode(source.isFullStream);
      isFullStreamRef.current = source.isFullStream;
      const startAt = source.isFullStream
        ? (detectChorusStartSeconds(syncedLinesRef.current, track.duration || 0) ??
          Math.min(35, Math.max(0, (track.duration || 140) * 0.25)))
        : 0;
      chorusStartRef.current = startAt;

      const deck = getActiveDeck();
      if (deck) {
        deck.src = source.url;
        deck.loop = !autoScrollRef.current && !source.isFullStream;
        void playDeckSafely(deck, activeReelKey, startAt);
      }

      if (!fastBrowseRef.current) {
        hydrateLyricsAndStandby(activeReelKey, track, activeIndexRef.current, controller);
      }
    }, SETTLE_DEBOUNCE_MS);

    return () => {
      controller.abort();
    };
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [activeReelKey]);

  const handleAudioError = useCallback(
    async (slot: 'A' | 'B') => {
      if (activeDeckSlotRef.current !== slot) return;
      const cand = candidatesRef.current[activeIndexRef.current];
      if (!cand) return;
      const tid = String(cand.track.providerTrackId || cand.track.id || '');
      if (!tid || fallbackAttemptedRef.current.has(tid)) {
        setIsPlaying(false);
        setAudioStatusNote('Stream unavailable');
        return;
      }
      fallbackAttemptedRef.current.add(tid);
      setAudioStatusNote('Trying fallback stream...');
      const controller = new AbortController();
      const fallback = await loadPlayableDigAudio(cand, controller.signal, { forceFullStream: true });
      if (settledReelKeyRef.current !== activeReelKey || !fallback) {
        setAudioStatusNote('Stream unavailable');
        return;
      }
      setIsFullStreamMode(true);
      isFullStreamRef.current = true;
      const startAt =
        detectChorusStartSeconds(syncedLinesRef.current, cand.track.duration || 0) ??
        Math.min(35, Math.max(0, (cand.track.duration || 140) * 0.25));
      chorusStartRef.current = startAt;
      const deck = getActiveDeck();
      if (deck) {
        deck.src = fallback.url;
        deck.loop = false;
        void playDeckSafely(deck, activeReelKey, startAt);
      }
    },
    [activeReelKey, getActiveDeck, loadPlayableDigAudio, playDeckSafely]
  );

  const navigateReel = useCallback(
    (delta: number) => {
      const list = candidatesRef.current;
      const curIdx = activeIndexRef.current;
      const next = Math.max(0, Math.min(list.length - 1, curIdx + delta));
      if (next === curIdx) return;

      const curTrack = list[curIdx]?.track;
      const dwellMs = Date.now() - dwellStartRef.current;
      if (curTrack) {
        if (dwellMs < 2000) penalizeArtist(curTrack.artist);
        else if (dwellMs > 10000) boostArtist(curTrack.artist);
      }

      const now = Date.now();
      skipTimestampsRef.current = [
        ...skipTimestampsRef.current.filter((t) => now - t < FAST_BROWSE_WINDOW_MS),
        now,
      ];
      if (skipTimestampsRef.current.length >= FAST_BROWSE_SKIP_THRESHOLD) {
        setFastBrowseMode(true);
        fastBrowseRef.current = true;
      }

      setActiveIndex(next);
    },
    [penalizeArtist, boostArtist]
  );

  // Non-passive wheel listener so trackpad/mouse wheel switches reels and NEVER scrolls MainLayout!
  useEffect(() => {
    const el = rootRef.current;
    if (!el) return;
    const onWheel = (e: WheelEvent) => {
      e.preventDefault();
      e.stopPropagation();
      const now = Date.now();
      if (now - wheelLockRef.current < 320) return;
      if (Math.abs(e.deltaY) < 24) return;
      wheelLockRef.current = now;
      navigateReel(e.deltaY > 0 ? 1 : -1);
    };
    el.addEventListener('wheel', onWheel, { passive: false });
    return () => el.removeEventListener('wheel', onWheel);
  }, [navigateReel]);

  const togglePlayPause = useCallback(() => {
    const deck = getActiveDeck();
    if (!deck) return;
    if (pulseTimerRef.current) clearTimeout(pulseTimerRef.current);
    if (deck.paused) {
      void playDeckSafely(deck, settledReelKeyRef.current);
      setCenterPulse('play');
    } else {
      deck.pause();
      setIsPlaying(false);
      setCenterPulse('pause');
    }
    pulseTimerRef.current = setTimeout(() => setCenterPulse(null), 480);
  }, [getActiveDeck, playDeckSafely]);

  const triggerLike = useCallback(
    (forceLike = false) => {
      if (!activeTrack) return;
      if (activeIsFavorite && !forceLike) {
        const matched = favorites?.find((f) => isSameTrack(f, activeTrack));
        removeFavorite.mutate(matched?.providerTrackId || matched?.id || activeTrack.id);
        toast('Removed from Favorites');
      } else if (!activeIsFavorite) {
        addFavorite.mutate(activeTrack);
        boostArtist(activeTrack.artist);
        toast.success('Saved to Favorites');
      }
      setHeartBurstKey((k) => k + 1);
    },
    [activeTrack, activeIsFavorite, favorites, removeFavorite, addFavorite, boostArtist]
  );

  const handlePlayFull = useCallback(() => {
    if (!activeTrack) return;
    deckARef.current?.pause();
    deckBRef.current?.pause();
    setIsPlaying(false);
    setQueue(
      candidatesRef.current.map((c) => c.track),
      activeIndexRef.current,
      { type: 'custom', name: 'Dig' }
    );
    navigate('/now-playing');
  }, [activeTrack, setQueue, navigate]);

  // Keyboard shortcuts: Up/Down/J/K, Space, L
  useEffect(() => {
    const onKey = (e: KeyboardEvent) => {
      const target = e.target as HTMLElement | null;
      if (target && ['INPUT', 'TEXTAREA'].includes(target.tagName)) return;
      if (e.key === 'ArrowDown' || e.key.toLowerCase() === 'j') {
        e.preventDefault();
        navigateReel(1);
      } else if (e.key === 'ArrowUp' || e.key.toLowerCase() === 'k') {
        e.preventDefault();
        navigateReel(-1);
      } else if (e.key === ' ') {
        e.preventDefault();
        e.stopPropagation();
        togglePlayPause();
      } else if (e.key.toLowerCase() === 'l') {
        e.preventDefault();
        triggerLike(true);
      }
    };
    window.addEventListener('keydown', onKey);
    return () => window.removeEventListener('keydown', onKey);
  }, [navigateReel, togglePlayPause, triggerLike]);

  // True 0ms single-click pause/play + 230ms double-click revert -> Heart Burst + Like
  const handleStageClick = () => {
    if (autoplayBlocked) {
      const deck = getActiveDeck();
      if (deck) void playDeckSafely(deck, settledReelKeyRef.current);
      return;
    }
    const now = Date.now();
    const isDouble = now - lastClickAtRef.current <= 230;
    lastClickAtRef.current = now;
    if (isDouble) {
      if (clickRevertTimerRef.current) {
        clearTimeout(clickRevertTimerRef.current);
        clickRevertTimerRef.current = null;
      }
      if (pulseTimerRef.current) clearTimeout(pulseTimerRef.current);
      setCenterPulse(null);
      const deck = getActiveDeck();
      if (deck) {
        if (deck.paused) void playDeckSafely(deck, settledReelKeyRef.current);
        else {
          deck.pause();
          setIsPlaying(false);
        }
      }
      lastClickAtRef.current = 0;
      triggerLike(true);
      return;
    }
    togglePlayPause();
    clickRevertTimerRef.current = setTimeout(() => {
      clickRevertTimerRef.current = null;
    }, 240);
  };

  const handlePreviewEnded = (slot: 'A' | 'B') => {
    if (activeDeckSlotRef.current !== slot) return;
    if (!autoScrollRef.current) return;
    if (autoAdvanceCount >= AUTO_SCROLL_SLEEP_LIMIT) {
      setAutoScroll(false);
      setIsPlaying(false);
      toast('Auto-scroll paused after 15 reels');
      return;
    }
    setAutoAdvanceCount((n) => n + 1);
    navigateReel(1);
  };

  const handleTimeUpdate = (slot: 'A' | 'B', e: React.SyntheticEvent<HTMLAudioElement>) => {
    if (activeDeckSlotRef.current !== slot) return;
    const el = e.currentTarget;
    const t = el.currentTime || 0;
    setCurrentTimeSec(t);

    if (isFullStreamRef.current) {
      const start = chorusStartRef.current;
      const elapsed = Math.max(0, t - start);
      setPreviewProgress(Math.min(1, elapsed / CHORUS_CLIP_SEC));
      if (elapsed >= CHORUS_CLIP_SEC) {
        if (autoScrollRef.current) {
          handlePreviewEnded(slot);
        } else {
          try {
            el.currentTime = start;
          } catch {}
        }
      }
      return;
    }

    if (el.duration > 0) setPreviewProgress(Math.min(1, t / el.duration));
  };

  const handleSeekBarClick = (e: React.MouseEvent<HTMLDivElement>) => {
    e.stopPropagation();
    const deck = getActiveDeck();
    if (!deck) return;
    const rect = e.currentTarget.getBoundingClientRect();
    const ratio = Math.max(0, Math.min(1, (e.clientX - rect.left) / Math.max(1, rect.width)));
    if (isFullStreamRef.current) {
      deck.currentTime = chorusStartRef.current + ratio * CHORUS_CLIP_SEC;
    } else if (deck.duration > 0) {
      deck.currentTime = ratio * deck.duration;
    }
    setPreviewProgress(ratio);
  };

  // Compute active synced lyric window for full-stream mode
  const syncedWindow = useMemo(() => {
    if (!isFullStreamMode || syncedLines.length < 6) return null;
    let activeIdx = 0;
    for (let i = 0; i < syncedLines.length; i++) {
      if (currentTimeSec >= syncedLines[i].start) activeIdx = i;
      else break;
    }
    const start = Math.max(0, activeIdx - 1);
    const end = Math.min(syncedLines.length, start + 5);
    return { items: syncedLines.slice(start, end), activeLineIdx: activeIdx - start };
  }, [isFullStreamMode, syncedLines, currentTimeSec]);

  const showLyricsColumn = hasLyrics && lyricsVisible && (Boolean(syncedWindow) || lyricExcerpt.length > 0);

  const activeChipId = useMemo(() => {
    if (query.era === 'deepCuts') return 'deep-cuts';
    if (query.language === 'punjabi') return 'punjabi';
    if (query.language === 'english') return 'english';
    if (query.language === 'hindi' && query.moods.includes('Indie')) return 'hindi-indie';
    return 'for-you';
  }, [query]);

  return (
    <div
      ref={rootRef}
      className="relative w-full h-full flex flex-col overflow-hidden bg-[#060608] select-none"
    >
      {/* Dual ping-pong preview audio decks (no hardcoded muted attribute!) */}
      <audio
        ref={deckARef}
        preload="auto"
        onTimeUpdate={(e) => handleTimeUpdate('A', e)}
        onEnded={() => handlePreviewEnded('A')}
        onError={() => void handleAudioError('A')}
      />
      <audio
        ref={deckBRef}
        preload="auto"
        onTimeUpdate={(e) => handleTimeUpdate('B', e)}
        onEnded={() => handlePreviewEnded('B')}
        onError={() => void handleAudioError('B')}
      />

      {/* Full-bleed Living Cover Backdrop extending cleanly behind floating PlayerBar */}
      <div className="absolute inset-0 pointer-events-none">
        <LivingCoverCanvas
          albumArtUrl={activeTrack?.albumArt}
          isPlaying={isPlaying}
          intensity={0.9}
          className="w-full h-full opacity-90"
        />
        <div
          className="absolute inset-0"
          style={{
            background:
              'linear-gradient(180deg, rgba(6,6,8,0.45) 0%, rgba(6,6,8,0.22) 48%, rgba(6,6,8,0.78) 100%)',
          }}
        />
      </div>

      {/* Dedicated Top Floating Vibe Bar (shrink-0 z-30 — never clipped or overlapped!) */}
      <header className="relative z-30 shrink-0 flex items-center justify-between gap-3 px-6 py-3.5">
        <div className="flex items-center gap-1.5 overflow-x-auto no-scrollbar">
          {DIG_VIBE_CHIPS.map((chip) => {
            const active = activeChipId === chip.id;
            return (
              <button
                key={chip.id}
                type="button"
                onClick={() =>
                  setQuery({
                    language: chip.language,
                    era: chip.era,
                    moods: chip.moods,
                    seedArtists: [],
                  })
                }
                className={`px-3.5 py-1.5 rounded-full text-xs font-semibold border whitespace-nowrap transition-colors cursor-pointer backdrop-blur-md ${
                  active
                    ? 'bg-white text-zinc-950 border-white'
                    : 'bg-black/45 text-white/80 border-white/15 hover:bg-black/65 hover:text-white'
                }`}
              >
                {chip.label}
              </button>
            );
          })}
        </div>

        <div className="flex items-center gap-2 shrink-0">
          <button
            type="button"
            onClick={() => {
              setAutoAdvanceCount(0);
              setAutoScroll(!autoScroll);
            }}
            className={`px-3 py-1.5 rounded-full text-xs font-semibold border transition-colors cursor-pointer backdrop-blur-md ${
              autoScroll
                ? 'bg-white text-zinc-950 border-white'
                : 'bg-black/45 text-white/75 border-white/15 hover:text-white'
            }`}
          >
            Auto
          </button>
          <button
            type="button"
            onClick={() => setTunerOpen(true)}
            className="flex items-center gap-1.5 px-3 py-1.5 rounded-full bg-black/45 hover:bg-black/70 border border-white/15 text-white text-xs font-semibold backdrop-blur-md cursor-pointer"
          >
            <SlidersHorizontal className="w-3.5 h-3.5" />
            <span>Tune</span>
          </button>
        </div>
      </header>

      {/* Main Stage Body (fits viewport precisely above floating PlayerBar!) */}
      <div
        onClick={handleStageClick}
        className="relative z-10 flex-1 min-h-0 flex items-center justify-center pl-8 pr-20 lg:pl-14 lg:pr-24 pb-[106px] pt-2 cursor-pointer overflow-hidden"
      >
        {loading && candidates.length === 0 ? (
          <div className="flex flex-col items-center gap-3 text-white/75">
            <Loader2 className="w-6 h-6 animate-spin" />
            <span className="text-xs font-medium">Curating unheard reels...</span>
          </div>
        ) : !activeTrack ? (
          <div className="max-w-sm text-center space-y-3 bg-black/60 border border-white/10 rounded-3xl p-8 backdrop-blur-xl">
            <p className="text-sm font-semibold text-white">No unheard reels matched yet</p>
            <button
              type="button"
              onClick={(e) => {
                e.stopPropagation();
                setTunerOpen(true);
              }}
              className="px-4 py-2 rounded-full bg-white text-zinc-950 text-xs font-bold cursor-pointer"
            >
              Adjust Filters
            </button>
          </div>
        ) : (
          <AnimatePresence mode="wait">
            <motion.div
              key={`${activeTrackId}-${activeIndex}`}
              initial={{ opacity: 0, y: 14 }}
              animate={{ opacity: 1, y: 0 }}
              exit={{ opacity: 0, y: -14 }}
              transition={{ duration: 0.2, ease: 'easeOut' }}
              className={
                showLyricsColumn
                  ? 'w-full max-w-5xl grid grid-cols-1 md:grid-cols-[300px_1fr] gap-8 lg:gap-12 items-center'
                  : 'w-full max-w-md flex flex-col items-center text-center'
              }
            >
              {/* Left / Hero Anchor (ALWAYS Visible — Never Hide Album Art!) */}
              <div
                className={`flex flex-col ${
                  showLyricsColumn ? 'items-center md:items-start text-center md:text-left' : 'items-center text-center'
                }`}
              >
                <div className="relative group">
                  {/* Subtle spinning vinyl peek behind sleeve while playing */}
                  <div
                    className={`hidden sm:block absolute -right-5 top-1/2 -translate-y-1/2 w-[210px] h-[210px] lg:w-[238px] lg:h-[238px] rounded-full bg-zinc-950 border border-white/10 shadow-2xl transition-transform duration-500 ${
                      isPlaying ? 'translate-x-2 animate-[spin_14s_linear_infinite]' : '-translate-x-3 opacity-70'
                    }`}
                  >
                    <div className="absolute inset-[42%] rounded-full bg-zinc-800 border border-white/15" />
                  </div>
                  <div className="relative w-56 h-56 lg:w-[264px] lg:h-[264px] rounded-3xl overflow-hidden border border-white/15 shadow-[0_24px_64px_rgba(0,0,0,0.85)] bg-zinc-900">
                    {activeTrack.albumArt ? (
                      <img
                        src={activeTrack.albumArt}
                        alt={activeTrack.title}
                        referrerPolicy="no-referrer"
                        className="w-full h-full object-cover"
                      />
                    ) : (
                      <div className="w-full h-full flex items-center justify-center">
                        <Radio className="w-10 h-10 text-white/40" />
                      </div>
                    )}
                    {/* Active equalizer badge */}
                    {isPlaying && (
                      <div className="absolute bottom-3 left-3 flex items-end gap-[3px] px-2 py-1.5 rounded-full bg-black/65 backdrop-blur-md border border-white/15">
                        {[0.45, 0.9, 0.65, 1, 0.55].map((h, i) => (
                          <span
                            key={i}
                            className="w-[2.5px] rounded-full bg-white animate-pulse"
                            style={{
                              height: `${Math.round(h * 11)}px`,
                              animationDelay: `${i * 110}ms`,
                            }}
                          />
                        ))}
                      </div>
                    )}
                  </div>
                </div>

                {/* Discovery metadata pill + autoplay / status indicator */}
                <div className="mt-5 flex flex-wrap items-center gap-2 justify-center md:justify-start">
                  <span className="inline-flex items-center gap-1.5 px-2.5 py-1 rounded-full bg-black/50 border border-white/12 text-[10.5px] font-semibold text-white/85 backdrop-blur-md">
                    <span
                      className={`w-1.5 h-1.5 rounded-full ${
                        isPlaying ? 'bg-white animate-pulse' : 'bg-white/35'
                      }`}
                    />
                    <span>{activeCandidate?.reasonTag || 'Unheard'}</span>
                    {activeCandidate?.releaseYear && <span>· {activeCandidate.releaseYear}</span>}
                    {activeCandidate?.bpm && <span>· {Math.round(activeCandidate.bpm)} BPM</span>}
                  </span>
                  <span className="inline-flex items-center gap-1 px-2.5 py-1 rounded-full bg-white/10 border border-white/10 text-[10px] font-semibold uppercase tracking-wider text-white/75">
                    {previewBuffering && <Loader2 className="w-2.5 h-2.5 animate-spin" />}
                    <span>{isFullStreamMode ? 'Chorus' : '30s Preview'}</span>
                  </span>
                </div>

                {autoplayBlocked && (
                  <button
                    type="button"
                    onClick={(e) => {
                      e.stopPropagation();
                      const deck = getActiveDeck();
                      if (deck) void playDeckSafely(deck, settledReelKeyRef.current);
                    }}
                    className="mt-2.5 inline-flex items-center gap-1.5 px-3 py-1 rounded-full bg-white text-zinc-950 text-[11px] font-bold shadow-lg cursor-pointer"
                  >
                    <Volume2 className="w-3.5 h-3.5" />
                    <span>Click anywhere to start audio</span>
                  </button>
                )}

                {audioStatusNote && !autoplayBlocked && (
                  <span className="mt-2 text-[11px] font-medium text-white/60">
                    {audioStatusNote}
                  </span>
                )}

                <h1
                  className="mt-3 text-2xl lg:text-[28px] font-black text-white tracking-tight leading-tight line-clamp-2"
                  style={{ textShadow: '0 2px 18px rgba(0,0,0,0.85)' }}
                >
                  {activeTrack.title}
                </h1>
                <p
                  className="mt-1 text-sm font-medium text-white/75 line-clamp-1"
                  style={{ textShadow: '0 1px 10px rgba(0,0,0,0.85)' }}
                >
                  {activeTrack.artist}
                </p>

                {/* Interactive compact preview progress bar + play/pause button */}
                <div
                  onClick={(e) => e.stopPropagation()}
                  className="mt-4 w-full max-w-[264px] flex items-center gap-2.5"
                >
                  <button
                    type="button"
                    onClick={togglePlayPause}
                    className="w-8 h-8 rounded-full bg-white hover:bg-zinc-200 text-zinc-950 flex items-center justify-center shrink-0 cursor-pointer transition-transform active:scale-95"
                    aria-label={isPlaying ? 'Pause preview' : 'Play preview'}
                  >
                    {isPlaying ? (
                      <Pause className="w-3.5 h-3.5 fill-current" />
                    ) : (
                      <Play className="w-3.5 h-3.5 fill-current ml-0.5" />
                    )}
                  </button>
                  <div
                    onClick={handleSeekBarClick}
                    className="flex-1 h-1.5 rounded-full bg-white/20 overflow-hidden cursor-pointer"
                  >
                    <div
                      className="h-full bg-white rounded-full transition-[width] duration-150 ease-linear"
                      style={{ width: `${Math.min(100, Math.max(0, previewProgress * 100))}%` }}
                    />
                  </div>
                </div>
              </div>

              {/* Right Column — Borderless Floating Editorial Chorus Typography */}
              {showLyricsColumn && (
                <div className="hidden md:flex flex-col justify-center space-y-3 text-left max-h-[60vh] overflow-hidden">
                  {syncedWindow ? (
                    <>
                      <p className="text-[10.5px] uppercase tracking-[0.22em] text-white/50 font-semibold">
                        Synced Chorus
                      </p>
                      <div className="space-y-3.5">
                        {syncedWindow.items.map((line, i) => {
                          const isActiveLine = i === syncedWindow.activeLineIdx;
                          return (
                            <p
                              key={`${line.start}-${i}`}
                              className={`font-bold tracking-tight leading-snug transition-all duration-300 ${
                                isActiveLine
                                  ? 'text-3xl lg:text-4xl text-white opacity-100'
                                  : 'text-xl lg:text-2xl text-white/45'
                              }`}
                              style={{ textShadow: '0 2px 20px rgba(0,0,0,0.75)' }}
                            >
                              {line.text}
                            </p>
                          );
                        })}
                      </div>
                    </>
                  ) : (
                    <>
                      <p className="text-[10.5px] uppercase tracking-[0.22em] text-white/50 font-semibold">
                        {activeCandidate?.languageTag ? `${activeCandidate.languageTag} · Chorus Excerpt` : 'Chorus Excerpt'}
                      </p>
                      <div
                        className="space-y-3"
                        style={{
                          WebkitMaskImage:
                            'linear-gradient(180deg, rgba(0,0,0,0.92) 0%, rgba(0,0,0,1) 75%, rgba(0,0,0,0.65) 100%)',
                        }}
                      >
                        {lyricExcerpt.map((line, i) => (
                          <p
                            key={i}
                            className="text-2xl lg:text-3xl font-bold tracking-tight text-white leading-snug"
                            style={{ textShadow: '0 2px 20px rgba(0,0,0,0.78)' }}
                          >
                            {line}
                          </p>
                        ))}
                      </div>
                    </>
                  )}
                </div>
              )}
            </motion.div>
          </AnimatePresence>
        )}

        {/* Isolated Center Play/Pause Pulse */}
        <AnimatePresence>
          {centerPulse && (
            <motion.div
              key={centerPulse}
              initial={{ opacity: 0.9, scale: 0.78 }}
              animate={{ opacity: 0, scale: 1.32 }}
              exit={{ opacity: 0 }}
              transition={{ duration: 0.42 }}
              className="absolute inset-0 flex items-center justify-center pointer-events-none pb-[106px]"
            >
              <div className="w-18 h-18 rounded-full bg-black/65 border border-white/25 flex items-center justify-center backdrop-blur-md">
                {centerPulse === 'play' ? (
                  <Play className="w-7 h-7 text-white fill-white ml-0.5" />
                ) : (
                  <Pause className="w-7 h-7 text-white fill-white" />
                )}
              </div>
            </motion.div>
          )}
        </AnimatePresence>

        {/* Isolated Heart Burst */}
        <AnimatePresence>
          {heartBurstKey > 0 && (
            <motion.div
              key={heartBurstKey}
              initial={{ opacity: 0.95, scale: 0.6 }}
              animate={{ opacity: 0, scale: 1.65 }}
              transition={{ duration: 0.55 }}
              className="absolute inset-0 flex items-center justify-center pointer-events-none pb-[106px]"
            >
              <Heart className="w-24 h-24 text-white fill-white drop-shadow-[0_12px_32px_rgba(0,0,0,0.75)]" />
            </motion.div>
          )}
        </AnimatePresence>

        {/* Right Single-Source Action Rail (centered inside stage body — never clipped on 720p!) */}
        {activeTrack && activeCandidate && (
          <div
            onClick={(e) => e.stopPropagation()}
            className="absolute right-5 lg:right-6 top-1/2 -translate-y-[calc(50%+44px)] z-20 flex flex-col items-center gap-2.5"
          >
            <button
              type="button"
              onClick={() => navigateReel(-1)}
              disabled={activeIndex <= 0}
              className="w-8 h-8 rounded-full bg-black/50 hover:bg-black/75 border border-white/15 flex items-center justify-center text-white disabled:opacity-30 cursor-pointer backdrop-blur-md"
              title="Previous (↑ / K)"
            >
              <ChevronUp className="w-4 h-4" />
            </button>

            <RailButton title="Like (Double-click / L)" active={activeIsFavorite} onClick={() => triggerLike(false)}>
              <Heart className={`w-4 h-4 ${activeIsFavorite ? 'fill-current' : ''}`} />
            </RailButton>

            <RailButton
              title="Add to Queue"
              onClick={() => {
                addToQueue(activeTrack);
                boostArtist(activeTrack.artist);
                toast.success('Added to queue');
              }}
            >
              <ListPlus className="w-4 h-4" />
            </RailButton>

            <RailButton title="Save to Playlist" onClick={() => openPlaylistModal(activeTrack)}>
              <Plus className="w-4 h-4" />
            </RailButton>

            <RailButton title="Play Full Track" onClick={handlePlayFull}>
              <Play className="w-4 h-4 fill-current ml-0.5" />
            </RailButton>

            {hasLyrics && (
              <RailButton
                title={lyricsVisible ? 'Hide Lyrics' : 'Show Lyrics'}
                active={lyricsVisible}
                onClick={() => setLyricsVisible((v) => !v)}
              >
                <AlignLeft className="w-4 h-4" />
              </RailButton>
            )}

            <TrackMenu
              track={activeTrack}
              triggerClassName="w-9 h-9 bg-black/50 hover:bg-black/75 border-white/15 flex items-center justify-center backdrop-blur-md"
              onWrongLanguage={() => {
                dismissCandidate(activeCandidate);
                toast('Hidden from Discovery');
              }}
              onNotInterested={() => dismissCandidate(activeCandidate)}
            />

            <button
              type="button"
              onClick={() => navigateReel(1)}
              disabled={activeIndex >= candidates.length - 1}
              className="w-8 h-8 rounded-full bg-black/50 hover:bg-black/75 border border-white/15 flex items-center justify-center text-white disabled:opacity-30 cursor-pointer backdrop-blur-md"
              title="Next (↓ / J)"
            >
              <ChevronDown className="w-4 h-4" />
            </button>
          </div>
        )}
      </div>
    </div>
  );
}

function RailButton({
  title,
  active = false,
  onClick,
  children,
}: {
  title: string;
  active?: boolean;
  onClick: () => void;
  children: React.ReactNode;
}) {
  return (
    <button
      type="button"
      title={title}
      onClick={onClick}
      className={`w-9 h-9 rounded-full border flex items-center justify-center transition-colors cursor-pointer backdrop-blur-md ${
        active
          ? 'bg-white text-zinc-950 border-white'
          : 'bg-black/50 hover:bg-black/75 text-white border-white/15'
      }`}
    >
      {children}
    </button>
  );
}
