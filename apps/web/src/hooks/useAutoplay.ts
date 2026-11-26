'use client';

import { useEffect, useRef } from 'react';
import { usePlayerStore, getTrackId, Track } from '@/store/usePlayerStore';
import { deduplicateTracks, normalizeTrackTitle } from '@/lib/trackDeduplication';
import api from '@/lib/api';

export function useAutoplayObserver() {
  const {
    queue,
    currentIndex,
    isAutoplayEnabled,
    appendAutoplayTracks,
  } = usePlayerStore();

  const isFetchingRef = useRef(false);
  const lastFetchedTrackIdRef = useRef<string | null>(null);

  useEffect(() => {
    if (!isAutoplayEnabled || queue.length === 0 || currentIndex === -1) return;

    const remainingTracks = queue.length - 1 - currentIndex;
    const upcomingAutoplayCount = queue.slice(currentIndex + 1).filter((t) => t.isAutoplay).length;

    // Check if the upcoming queue is empty / clear of autoplay tracks
    const isQueueClearOfAutoplay = upcomingAutoplayCount === 0;

    // Trigger fetch if upcoming queue has 0 autoplay tracks (queue cleared or single song playing)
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

    // If upcoming queue is NOT clear, avoid duplicate fetches for the same seed track
    if (!isQueueClearOfAutoplay && anchorId === lastFetchedTrackIdRef.current) {
      return;
    }

    const fetchRelated = async () => {
      isFetchingRef.current = true;

      try {
        const res = await api.get(`/recommendations/related?trackId=${encodeURIComponent(anchorId)}`);
        if (res.data && Array.isArray(res.data) && res.data.length > 0) {
          const existingIds = new Set(queue.map((t) => getTrackId(t)));
          const currentTitleNorm = normalizeTrackTitle(anchorTrack?.title);

          const uniqueTracks = deduplicateTracks(res.data).filter((t: Track) => {
            const id = getTrackId(t);
            if (!id || existingIds.has(id)) return false;
            if (currentTitleNorm && normalizeTrackTitle(t.title) === currentTitleNorm) return false;
            return true;
          });

          if (uniqueTracks.length > 0) {
            lastFetchedTrackIdRef.current = anchorId;
            appendAutoplayTracks(uniqueTracks);
          }
        }
      } catch (error: any) {
        console.debug('Failed to fetch autoplay recommendations:', error?.message || error);
      } finally {
        isFetchingRef.current = false;
      }
    };

    fetchRelated();
  }, [currentIndex, queue.length, isAutoplayEnabled, appendAutoplayTracks, queue]);
}
