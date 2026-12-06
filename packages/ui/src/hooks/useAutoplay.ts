'use client';

import { useEffect, useRef } from 'react';
import { usePlayerStore, getTrackId, Track } from '../store/usePlayerStore';
import { useUIStore } from '../store/useUIStore';
import {
  isTauriEnvironment,
  sqliteGetHistory,
  sqliteGetFavorites,
  sqliteFetchCleanRecCandidates,
  sqliteFetchSimilarTracks,
} from '../lib/sqliteBridge';
import { deduplicateTracks, normalizeTrackTitle, isPreviewAudioUrl } from '../lib/trackDeduplication';
import { isRecommendedTrackEligible } from '../lib/recommendationFilter';
import { loadTasteProfile, rankRecommendations } from '../lib/recEngine';
import api from '../lib/api';

/**
 * Fisher-Yates Shuffle for true uniform randomization
 */
function fisherYatesShuffle<T>(items: T[]): T[] {
  const result = [...items];
  for (let i = result.length - 1; i > 0; i--) {
    const j = Math.floor(Math.random() * (i + 1));
    [result[i], result[j]] = [result[j], result[i]];
  }
  return result;
}

export function useAutoplayObserver() {
  const {
    queue,
    currentIndex,
    isAutoplayEnabled,
    autoplaySessionId,
    appendAutoplayTracks,
  } = usePlayerStore();

  const isFetchingRef = useRef(false);
  const lastFetchedTrackIdRef = useRef<string | null>(null);
  const lastSessionIdRef = useRef<number>(autoplaySessionId);

  // When Autoplay is toggled off and on, reset the seed cache to trigger fresh fetch & shuffle
  useEffect(() => {
    if (autoplaySessionId !== lastSessionIdRef.current) {
      lastSessionIdRef.current = autoplaySessionId;
      lastFetchedTrackIdRef.current = null;
    }
  }, [autoplaySessionId]);

  useEffect(() => {
    if (!isAutoplayEnabled || queue.length === 0 || currentIndex === -1) return;

    const remainingTracks = queue.length - 1 - currentIndex;
    const upcomingAutoplayCount = queue.slice(currentIndex + 1).filter((t) => t.isAutoplay).length;

    // Check if the upcoming queue is empty / clear of autoplay tracks
    const isQueueClearOfAutoplay = upcomingAutoplayCount === 0;

    // Trigger fetch if upcoming queue has 0 autoplay tracks (queue cleared, single song playing, or toggled on)
    // OR when 3 or fewer tracks remain ahead in the queue for seamless continuous playback
    const shouldFetch = (isQueueClearOfAutoplay || remainingTracks <= 3) && !isFetchingRef.current;
    if (!shouldFetch) return;

    // If queue is clear of autoplay tracks, seed from the current playing song!
    // Otherwise seed from the last track in the queue to extend radio continuously.
    const anchorTrack: Track | undefined = isQueueClearOfAutoplay
      ? queue[currentIndex]
      : queue[queue.length - 1] || queue[currentIndex];

    const anchorId = getTrackId(anchorTrack);
    if (!anchorId) return;

    // If upcoming queue is NOT clear, avoid duplicate fetches for the exact same seed track
    if (!isQueueClearOfAutoplay && anchorId === lastFetchedTrackIdRef.current) {
      return;
    }

    const fetchRelated = async () => {
      isFetchingRef.current = true;

      try {
        const candidatePool: Track[] = [];

        // 1. PRIMARY SOURCE: YouTube Music Infinite DJ Radio
        try {
          const { YtMusicProvider } = await import('../lib/providers/YtMusicProvider');
          const relatedTracks = await YtMusicProvider.getUpNext(anchorTrack || anchorId, 50);
          if (relatedTracks && relatedTracks.length > 0) {
            candidatePool.push(...relatedTracks);
          }
        } catch (ytErr) {
          console.debug('[Autoplay] YtMusicProvider getUpNext failed:', ytErr);
        }

        // 1.5 CLEAN TRACK-LEVEL & ARTIST DISCOVERY: Official Deezer Similar Tracks + Artist Candidates
        if (isTauriEnvironment()) {
          try {
            const artistSeed = anchorTrack?.artist?.split(/,|&|\bfeat\.?\b|\bft\.?\b/i)[0]?.trim() || '';
            const titleSeed = anchorTrack?.title?.trim() || '';
            const [similarClean, deezerClean] = await Promise.all([
              sqliteFetchSimilarTracks(titleSeed, artistSeed, 15).catch(() => [] as Track[]),
              artistSeed
                ? sqliteFetchCleanRecCandidates([artistSeed], 24).catch(() => [] as Track[])
                : Promise.resolve([] as Track[]),
            ]);
            if (similarClean.length > 0) {
              candidatePool.push(...similarClean);
            }
            if (deezerClean.length > 0) {
              candidatePool.push(...deezerClean);
            }
          } catch {}
        }

        // 2. DISCOVERY SOURCE: Direct Music Catalog (artist & genre exploration for fresh options)
        try {
          const { DirectMusicProvider } = await import('../lib/providers/DirectMusicProvider');
          const artistSeed = anchorTrack?.artist?.split(/[,&]/)[0]?.trim();
          const titleSeed = anchorTrack?.title?.trim();

          const queries: string[] = [];
          if (artistSeed) {
            queries.push(`${artistSeed} hits`);
            queries.push(`${artistSeed} similar songs`);
          }
          if (titleSeed && queries.length < 2) {
            queries.push(`${titleSeed} radio`);
          }

          const directResults = await Promise.all(
            queries.map((q) => DirectMusicProvider.searchSongs(q, 20).catch(() => []))
          );
          for (const res of directResults) {
            if (Array.isArray(res) && res.length > 0) {
              candidatePool.push(...res);
            }
          }
        } catch (directErr) {
          console.debug('[Autoplay] Direct catalog discovery skipped:', directErr);
        }

        // 3. SERVER RECOMMENDATIONS (if online backend is reachable)
        try {
          const res = await api.get(`/recommendations/related?trackId=${encodeURIComponent(anchorId)}`);
          if (res.data && Array.isArray(res.data) && res.data.length > 0) {
            candidatePool.push(...res.data);
          }
        } catch {}

        // 4. LOCAL TASTE DISCOVERY: Mix in local favorites
        try {
          if (isTauriEnvironment()) {
            const favs = await sqliteGetFavorites();
            if (favs && favs.length > 0) {
              candidatePool.push(...favs);
            }
          }
        } catch {}

        // 5. Build Overplayed Set from Local SQLite History (exclude songs heard 3-4+ times)
        const overplayedKeys = new Set<string>();
        try {
          if (isTauriEnvironment()) {
            const hist = await sqliteGetHistory(100);
            if (hist && hist.length > 0) {
              const playCounts: Record<string, number> = {};
              for (const item of hist) {
                const id = getTrackId(item);
                const norm = normalizeTrackTitle(item.title);
                if (id) playCounts[id] = (playCounts[id] || 0) + 1;
                if (norm) playCounts[norm] = (playCounts[norm] || 0) + 1;
              }
              for (const [key, count] of Object.entries(playCounts)) {
                if (count >= 3) {
                  overplayedKeys.add(key);
                }
              }
            }
          }
        } catch {}

        // 6. Deduplicate & Filter Candidates
        const existingQueueIds = new Set(queue.map((t) => getTrackId(t)).filter(Boolean));
        const currentTitleNorm = normalizeTrackTitle(anchorTrack?.title);

        const dedupedPool = deduplicateTracks(candidatePool);

        // Filter: remove existing queue tracks, same title, 30s previews, and overplayed tracks
        let filteredCandidates = dedupedPool.filter((t: Track) => {
          const id = getTrackId(t);
          if (!id || existingQueueIds.has(id)) return false;

          const norm = normalizeTrackTitle(t.title);
          if (currentTitleNorm && norm === currentTitleNorm) return false;

          // NEVER allow 30-second preview audio or non-music/podcast/short noise
          if (isPreviewAudioUrl(t.audioUrl)) return false;
          if (!isRecommendedTrackEligible(t)) return false;

          // Exclude tracks listened to 3+ times to ensure fresh discovery
          if (overplayedKeys.has(id) || (norm && overplayedKeys.has(norm))) {
            return false;
          }

          return true;
        });

        // Safety fallback: if strict overplayed filter leaves fewer than 6 songs, allow non-duplicate eligible candidates
        if (filteredCandidates.length < 6) {
          filteredCandidates = dedupedPool.filter((t: Track) => {
            const id = getTrackId(t);
            if (!id || existingQueueIds.has(id)) return false;
            const norm = normalizeTrackTitle(t.title);
            if (currentTitleNorm && norm === currentTitleNorm) return false;
            if (isPreviewAudioUrl(t.audioUrl)) return false;
            if (!isRecommendedTrackEligible(t)) return false;
            return true;
          });
        }

        if (filteredCandidates.length > 0) {
          // 7. Pre-shuffle for equal-tier variety, then apply 5-stage Hybrid Recommendation Ranker
          const shuffled = fisherYatesShuffle(filteredCandidates);
          const tasteProfile = loadTasteProfile();
          const currentMood = useUIStore.getState().moodDial;
          const rankedTracks = rankRecommendations(shuffled, {
            profile: tasteProfile,
            anchorTrack,
            sessionHistory: tasteProfile.sessionHistory,
            mood: currentMood,
            limit: 30,
            exploreRatio: 0.2,
            excludeIds: existingQueueIds,
          });

          const finalSource = rankedTracks.length > 0 ? rankedTracks : shuffled.slice(0, 30);

          // Take up to 30 songs and ensure full stream validity
          const finalTracks = finalSource.slice(0, 30).map((t) => ({
            ...t,
            isAutoplay: true,
            // Sanitize audioUrl so player resolves authentic 320kbps stream, never 30s preview
            audioUrl: isPreviewAudioUrl(t.audioUrl) ? '' : t.audioUrl,
          }));

          lastFetchedTrackIdRef.current = anchorId;
          appendAutoplayTracks(finalTracks);
        }
      } catch (err) {
        console.warn('[Autoplay] Failed to fetch related tracks:', err);
      } finally {
        isFetchingRef.current = false;
      }
    };

    fetchRelated();
  }, [currentIndex, queue.length, isAutoplayEnabled, autoplaySessionId, appendAutoplayTracks, queue]);
}
