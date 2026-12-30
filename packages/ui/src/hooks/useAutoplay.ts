'use client';

import { useEffect, useRef } from 'react';
import { usePlayerStore, getTrackId, Track } from '../store/usePlayerStore';
import { useListenTogetherStore } from '../store/useListenTogetherStore';
import { useOfflineModeStore } from '../store/useOfflineModeStore';
import {
  isTauriEnvironment,
  sqliteGetHistory,
  sqliteGetFavorites,
  sqliteFetchCleanRecCandidates,
  sqliteFetchSimilarTracks,
} from '../lib/sqliteBridge';
import {
  deduplicateTracks,
  getPrimaryArtistKey,
  normalizeTrackTitle,
  isPreviewAudioUrl,
} from '../lib/trackDeduplication';
import { isCleanRadioTrack } from '../lib/recommendationFilter';
import {
  buildVibeSteeringQueries,
  classifyRadioCohort,
  classifyRadioMood,
  filterAndRankRadioCandidates,
  isHardAllowedRadioCohort,
  isIndianFamilyCohort,
  isTrackNotInterested,
  loadTasteProfile,
  moodMatchScore,
  parseVibeSteeringPrompt,
  resolveEffectiveMoodFromDirective,
  type VibeSteeringDirective,
} from '../lib/recEngine';

function extractCreditedArtists(track: Track): string[] {
  const seen = new Set<string>();
  const out: string[] = [];
  const push = (raw?: string) => {
    const clean = (raw || '').replace(/[()[\]]/g, '').trim();
    const key = getPrimaryArtistKey(clean);
    if (clean && key && !seen.has(key)) {
      seen.add(key);
      out.push(clean);
    }
  };
  for (const part of (track.artist || '').split(/,|&|\bfeat\.?\b|\bft\.?\b|\bwith\b|\bx\b/i)) {
    push(part);
  }
  const featMatch = (track.title || '').match(/(?:\bfeat\.?|\bft\.?|\bwith)\s+([^)\]]+)/i);
  if (featMatch && featMatch[1]) {
    for (const part of featMatch[1].split(/,|&|\band\b/i)) {
      push(part);
    }
  }
  return out;
}

/**
 * Prevents generic single-word artists (e.g. "Justice", "King", "Queen") in keyword
 * search results from colliding with unrelated homonym artists ("Justice Skolnik").
 */
export function isHomonymArtistCollision(cand: Track, seedTrack: Track): boolean {
  const seedPrimary = getPrimaryArtistKey(seedTrack.artist);
  if (!seedPrimary || seedPrimary.includes(' ')) return false;
  const candPrimary = getPrimaryArtistKey(cand.artist);
  if (!candPrimary || candPrimary === seedPrimary) return false;
  const candFirstWord = candPrimary.split(/\s+/)[0] || '';
  return candFirstWord === seedPrimary;
}
import api from '../lib/api';
import { filterRadioBatchForQueue } from '../lib/radioDedup';
import { LOW_WATER, WINDOW_AHEAD } from '../lib/queueWindow';

/**
 * Fetches a deep (20–30+ clean studio tracks), cohort-locked Song Radio batch
 * for Desktop playback (Start Radio, Search/Library Radio triggers, Vibe Steering,
 * and background replenishment).
 */
export async function fetchSeedCoherentRadioBatch(
  seedTrack: Track,
  options?: {
    excludeIds?: Set<string>;
    limit?: number;
    directive?: VibeSteeringDirective | null;
  }
): Promise<Track[]> {
  if (useOfflineModeStore.getState().effectiveOfflineMode) {
    return [];
  }
  const limit = options?.limit ?? 26;
  const directive = options?.directive ?? null;
  const excludeIds = new Set(options?.excludeIds ?? []);
  const anchorId = getTrackId(seedTrack);
  const seedCohort =
    directive && directive.targetCohort !== 'keep_current'
      ? directive.targetCohort
      : classifyRadioCohort(seedTrack);
  const seedMood = directive
    ? resolveEffectiveMoodFromDirective(directive, classifyRadioMood(seedTrack))
    : classifyRadioMood(seedTrack);
  const candidatePool: Track[] = [];
  const profile = loadTasteProfile();

  // Round 1 (Parallel): Native YouTube Music RDAMVM (+ JioSaavn strictly for Indian-family cohorts)
  const creditedArtists = extractCreditedArtists(seedTrack);
  const artistSeed = creditedArtists[0] || seedTrack.artist?.split(/,|&|\bfeat\.?\b|\bft\.?\b/i)[0]?.trim() || '';
  const featuredArtists = creditedArtists.slice(1);
  const titleSeed = seedTrack.title?.trim() || '';

  const round1Tasks: Promise<void>[] = [];
  if (anchorId && (!directive || directive.targetCohort === 'keep_current')) {
    round1Tasks.push(
      import('../lib/providers/YtMusicProvider')
        .then(({ YtMusicProvider }) => YtMusicProvider.getUpNext(seedTrack, 50))
        .then((related) => {
          if (related && related.length > 0) candidatePool.push(...related);
        })
        .catch(() => {})
    );
  }
  if (isIndianFamilyCohort(seedCohort)) {
    round1Tasks.push(
      (async () => {
        try {
          const { DirectMusicProvider } = await import('../lib/providers/DirectMusicProvider');
          const queries = directive
            ? buildVibeSteeringQueries(seedTrack, directive, seedCohort)
            : (() => {
                const moodHint =
                  seedMood === 'party_hype'
                    ? 'party upbeat'
                    : seedMood === 'sad_emotional'
                    ? 'sad heartbreak'
                    : seedMood === 'romantic'
                    ? 'romantic'
                    : 'chill';
                const q: string[] = [];
                if (seedCohort === 'hindi_bollywood') {
                  if (titleSeed || artistSeed) q.push(`${titleSeed} ${artistSeed}`.trim());
                  q.push(`${artistSeed} hindi ${moodHint}`.trim());
                } else if (seedCohort === 'punjabi') {
                  q.push(`${artistSeed} punjabi ${moodHint}`.trim());
                  q.push(`latest punjabi ${moodHint} hits`.trim());
                } else if (artistSeed) {
                  q.push(`${artistSeed} ${moodHint} mix`.trim());
                }
                return q;
              })();
          const directResults = await Promise.all(
            queries.filter(Boolean).map((q) => DirectMusicProvider.searchSongs(q, 24).catch(() => []))
          );
          for (const batch of directResults) {
            if (Array.isArray(batch) && batch.length > 0) {
              candidatePool.push(...batch);
            }
          }
        } catch {}
      })()
    );
  }
  await Promise.all(round1Tasks);

  const effectiveCohort =
    directive && directive.targetCohort !== 'keep_current'
      ? directive.targetCohort
      : classifyRadioCohort(seedTrack, candidatePool);
  const effectiveMood = directive
    ? resolveEffectiveMoodFromDirective(directive, classifyRadioMood(seedTrack, candidatePool))
    : classifyRadioMood(seedTrack, candidatePool);

  let { tracks } = filterAndRankRadioCandidates(candidatePool, {
    seedTrack,
    profile,
    excludeIds,
    limit,
    directive,
  });

  // Round 2 (If < 22 clean tracks): Parallel cohort+mood+artist searches (JioSaavn strictly Indian cohorts only)
  const targetDepth = Math.min(limit, 22);
  if (tracks.length < targetDepth) {
    const moodLabel =
      effectiveMood === 'party_hype'
        ? 'party upbeat'
        : effectiveMood === 'sad_emotional'
        ? 'sad emotional'
        : effectiveMood === 'romantic'
        ? 'romantic'
        : effectiveMood === 'aggressive_phonk'
        ? 'hype workout'
        : 'chill indie';
    const cohortLabel =
      effectiveCohort === 'punjabi'
        ? 'punjabi'
        : effectiveCohort === 'hindi_bollywood'
        ? 'hindi bollywood'
        : effectiveCohort === 'kpop'
        ? 'kpop'
        : effectiveCohort === 'latin'
        ? 'latin'
        : 'english';
    const genreHint = Array.isArray(seedTrack.genres) && seedTrack.genres[0]
      ? String(seedTrack.genres[0]).trim()
      : '';
    const contextParts = [
      artistSeed,
      featuredArtists[0] || '',
      genreHint,
    ]
      .filter(Boolean)
      .join(' ');
    const queries = directive
      ? buildVibeSteeringQueries(seedTrack, directive, effectiveCohort)
      : isIndianFamilyCohort(effectiveCohort)
      ? [
          artistSeed ? `${artistSeed} ${moodLabel} official audio` : `${cohortLabel} ${moodLabel} songs`,
          `${cohortLabel} ${moodLabel} hits`,
        ]
      : [
          featuredArtists.length > 0
            ? `${featuredArtists[0]} ${artistSeed} ${moodLabel} songs`
            : `${contextParts || artistSeed} ${titleSeed ? `"${titleSeed}"` : moodLabel} official audio`,
          featuredArtists.length > 0
            ? `${featuredArtists[0]} ${moodLabel} similar songs`
            : `${contextParts || cohortLabel} ${moodLabel} hits`,
        ];

    try {
      const useDirectMusic = isIndianFamilyCohort(effectiveCohort);
      const { YtMusicProvider } = await import('../lib/providers/YtMusicProvider');
      const ytPromise = Promise.all(
        queries.slice(0, 2).map((q) => YtMusicProvider.searchSongs(q, 25).catch(() => [] as Track[]))
      );
      const directPromise = useDirectMusic
        ? import('../lib/providers/DirectMusicProvider')
            .then(({ DirectMusicProvider }) =>
              Promise.all(
                queries.slice(0, 2).map((q) => DirectMusicProvider.searchSongs(q, 20).catch(() => [] as Track[]))
              )
            )
            .catch(() => [] as Track[][])
        : Promise.resolve([] as Track[][]);

      const [ytBatches, directBatches] = await Promise.all([ytPromise, directPromise]);
      for (const b of [...ytBatches, ...directBatches]) {
        if (Array.isArray(b) && b.length > 0) {
          candidatePool.push(...b.filter((cand) => !isHomonymArtistCollision(cand, seedTrack)));
        }
      }
    } catch {}
  }

  // Optional SQLite + backend related enrichment (strictly cohort & mood checked by ranker)
  if (isTauriEnvironment() && (titleSeed || artistSeed) && !directive) {
    try {
      const [similarClean, artistClean] = await Promise.all([
        sqliteFetchSimilarTracks(titleSeed, artistSeed, 15).catch(() => [] as Track[]),
        artistSeed
          ? sqliteFetchCleanRecCandidates([artistSeed], 20).catch(() => [] as Track[])
          : Promise.resolve([] as Track[]),
      ]);
      if (similarClean.length > 0) candidatePool.push(...similarClean);
      if (artistClean.length > 0) candidatePool.push(...artistClean);
    } catch {}
  }

  try {
    if (isTauriEnvironment()) {
      const favs = await sqliteGetFavorites();
      if (favs && favs.length > 0) {
        const matchedFavs = favs.filter(
          (f) =>
            isHardAllowedRadioCohort(effectiveCohort, classifyRadioCohort(f, candidatePool)) &&
            moodMatchScore(effectiveMood, classifyRadioMood(f, candidatePool)) > 0
        );
        if (matchedFavs.length > 0) {
          candidatePool.push(...matchedFavs);
        }
      }
    }
  } catch {}

  if (candidatePool.length < 6 && anchorId && !directive) {
    try {
      const res = await api.get(`/recommendations/related?trackId=${encodeURIComponent(anchorId)}`);
      if (res.data && Array.isArray(res.data) && res.data.length > 0) {
        candidatePool.push(...res.data);
      }
    } catch {}
  }

  // Overplayed exclusion from SQLite history
  const overplayedKeys = new Set<string>();
  const recentTracks: Track[] = [];
  try {
    if (isTauriEnvironment()) {
      const hist = await sqliteGetHistory(100);
      if (hist && hist.length > 0) {
        recentTracks.push(...hist.slice(0, 40));
        const playCounts: Record<string, number> = {};
        for (const item of hist) {
          const id = getTrackId(item);
          const norm = normalizeTrackTitle(item.title);
          if (id) playCounts[id] = (playCounts[id] || 0) + 1;
          if (norm) playCounts[norm] = (playCounts[norm] || 0) + 1;
        }
        for (const [key, count] of Object.entries(playCounts)) {
          if (count >= 3) overplayedKeys.add(key);
        }
      }
    }
  } catch {}

  ({ tracks } = filterAndRankRadioCandidates(candidatePool, {
    seedTrack,
    profile,
    excludeIds,
    overplayedKeys,
    limit,
    directive,
  }));

  // Round 3 (< 22 clean tracks): Seed-hop RDAMVM on top 2 highest-scoring clean candidates
  if (tracks.length < targetDepth && tracks.length > 0) {
    try {
      const { YtMusicProvider } = await import('../lib/providers/YtMusicProvider');
      const hopResults = await Promise.all(
        tracks.slice(0, 2).map((hop) => YtMusicProvider.getUpNext(hop, 25).catch(() => [] as Track[]))
      );
      for (const hb of hopResults) {
        if (hb && hb.length > 0) candidatePool.push(...hb);
      }
      ({ tracks } = filterAndRankRadioCandidates(candidatePool, {
        seedTrack,
        profile,
        excludeIds,
        overplayedKeys,
        limit,
        directive,
      }));
    } catch {}
  }

  // Safety relaxation only for overplayed keys (never relax cohort lock!)
  if (tracks.length < 6 && overplayedKeys.size > 0) {
    ({ tracks } = filterAndRankRadioCandidates(candidatePool, {
      seedTrack,
      profile,
      excludeIds,
      limit,
      directive,
    }));
  }

  const currentState = usePlayerStore.getState();
  const applyBatchGuard = (batch: Track[], capLimit: number): Track[] =>
    filterRadioBatchForQueue({
      candidates: batch,
      seedTrack,
      recentTracks,
      currentTrack: currentState.currentTrack,
      queuedTracks: currentState.queue,
      limit: capLimit,
    });

  if (tracks.length > 0) return applyBatchGuard(tracks, limit);

  // Final cohort-locked clean fallback (never leak Western tracks into Indian/Punjabi radio!)
  const fallback = deduplicateTracks(candidatePool).filter((t) => {
    const id = getTrackId(t);
    const dur = Number(t.duration) || 0;
    if (
      !id ||
      dur <= 0 ||
      excludeIds.has(id) ||
      isTrackNotInterested(t, profile) ||
      isPreviewAudioUrl(t.audioUrl) ||
      !isCleanRadioTrack(t, seedTrack, { allowAcousticUnplugged: Boolean(directive?.isAcousticUnplugged) })
    ) {
      return false;
    }
    return isHardAllowedRadioCohort(effectiveCohort, classifyRadioCohort(t, candidatePool));
  });
  const taggedFallback = fallback.slice(0, limit).map((t) => ({ ...t, isAutoplay: true }));
  return applyBatchGuard(taggedFallback, limit);
}

/**
 * Steers the active Desktop Radio / Autoplay upcoming queue from a natural-language
 * prompt while keeping the currently playing track uninterrupted.
 */
export async function steerDesktopRadioVibe(prompt: string | null): Promise<number> {
  if (useListenTogetherStore.getState().isInRoom) return 0;
  const { currentTrack, queue, currentIndex, setVibeDirective, replaceUpcomingAutoplayTracks } =
    usePlayerStore.getState();
  if (!currentTrack) return 0;

  const trimmed = (prompt || '').trim();
  const directive = trimmed ? parseVibeSteeringPrompt(trimmed) : null;
  setVibeDirective(directive);

  const headEnd = currentIndex >= 0 ? currentIndex + 1 : 0;
  const excludeIds = new Set(
    queue
      .slice(0, headEnd)
      .map((t) => getTrackId(t))
      .filter(Boolean)
  );
  const batch = await fetchSeedCoherentRadioBatch(currentTrack, {
    excludeIds,
    limit: 26,
    directive,
  });
  if (batch.length > 0) {
    replaceUpcomingAutoplayTracks(batch);
  }
  return batch.length;
}

export function useAutoplayObserver() {
  const {
    queue,
    currentIndex,
    queueWindowEnd,
    isAutoplayEnabled,
    autoplaySessionId,
    queueSource,
    vibeDirective,
    appendAutoplayTracks,
    ensureQueueWindow,
  } = usePlayerStore();
  const isInWavelengthRoom = useListenTogetherStore((s) => s.isInRoom);

  const isFetchingRef = useRef(false);
  const lastFetchedTrackIdRef = useRef<string | null>(null);
  const lastSessionIdRef = useRef<number>(autoplaySessionId);

  useEffect(() => {
    if (autoplaySessionId !== lastSessionIdRef.current) {
      lastSessionIdRef.current = autoplaySessionId;
      lastFetchedTrackIdRef.current = null;
    }
  }, [autoplaySessionId]);

  useEffect(() => {
    // Disable local radio auto-replenishment inside Wavelength rooms so host/room queue owns playback.
    if (isInWavelengthRoom) return;
    if (!isAutoplayEnabled || queue.length === 0 || currentIndex === -1) return;

    // Refill the bounded 25-track materialized window when remaining ahead items drop to <= 12.
    ensureQueueWindow();

    const effectiveWindowEnd =
      queueWindowEnd < 0
        ? Math.min(queue.length - 1, currentIndex + WINDOW_AHEAD)
        : Math.min(queue.length - 1, queueWindowEnd);
    const windowRemaining = Math.max(0, effectiveWindowEnd - currentIndex);
    const upcomingAutoplayCount = queue.slice(currentIndex + 1).filter((t) => t.isAutoplay).length;
    const isQueueClearOfAutoplay = upcomingAutoplayCount === 0;
    // Replenish proactively when materialized window ahead <= LOW_WATER (12) or no autoplay remains.
    const shouldFetch = (isQueueClearOfAutoplay || windowRemaining <= LOW_WATER) && !isFetchingRef.current;
    if (!shouldFetch) return;

    const anchorTrack: Track | undefined =
      queueSource?.type === 'radio'
        ? queue[currentIndex] || queue[0]
        : isQueueClearOfAutoplay
        ? queue[currentIndex]
        : queue[queue.length - 1] || queue[currentIndex];

    if (!anchorTrack) return;
    const anchorId = getTrackId(anchorTrack);
    if (!anchorId) return;
    if (!isQueueClearOfAutoplay && anchorId === lastFetchedTrackIdRef.current) return;

    const existingQueueIds = new Set(queue.map((t) => getTrackId(t)).filter(Boolean));
    isFetchingRef.current = true;
    fetchSeedCoherentRadioBatch(anchorTrack, {
      excludeIds: existingQueueIds,
      limit: isQueueClearOfAutoplay ? 26 : 16,
      directive: vibeDirective,
    })
      .then((nextBatch) => {
        if (nextBatch.length > 0) {
          lastFetchedTrackIdRef.current = anchorId;
          appendAutoplayTracks(nextBatch);
        }
      })
      .catch((err) => {
        console.warn('[Autoplay] Failed to fetch coherent radio batch:', err);
      })
      .finally(() => {
        isFetchingRef.current = false;
      });
  }, [
    currentIndex,
    queue.length,
    queueWindowEnd,
    isAutoplayEnabled,
    autoplaySessionId,
    queueSource?.type,
    vibeDirective,
    isInWavelengthRoom,
    appendAutoplayTracks,
    ensureQueueWindow,
    queue,
  ]);
}
