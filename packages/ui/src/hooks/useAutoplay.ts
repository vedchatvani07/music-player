'use client';

import { useEffect, useRef } from 'react';
import { usePlayerStore, getTrackId, Track } from '../store/usePlayerStore';
import { isTauriEnvironment, sqliteGetHistory, sqliteGetFavorites } from '../lib/sqliteBridge';
import api from '../lib/api';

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

    // Trigger fetch when 3 or fewer tracks remain ahead in the queue for seamless uninterrupted radio
    if (remainingTracks <= 3 && !isFetchingRef.current) {
      // Use the last track or current track as seed for continuous radio discovery
      const anchorTrack: Track | undefined = queue[queue.length - 1] || queue[currentIndex];
      const anchorId = getTrackId(anchorTrack);

      if (!anchorId || anchorId === lastFetchedTrackIdRef.current) return;

      const fetchRelated = async () => {
        isFetchingRef.current = true;

        try {
          const res = await api.get(`/recommendations/related?trackId=${encodeURIComponent(anchorId)}`);
          if (res.data && Array.isArray(res.data) && res.data.length > 0) {
            // Deduplicate: remove tracks already present anywhere in current queue
            const existingIds = new Set(queue.map((t) => getTrackId(t)));
            const uniqueTracks = res.data.filter((t: Track) => {
              const id = getTrackId(t);
              return id && !existingIds.has(id);
            });

            if (uniqueTracks.length > 0) {
              lastFetchedTrackIdRef.current = anchorId;
              appendAutoplayTracks(uniqueTracks);
              return;
            }
          }
        } catch (error: any) {
          console.debug('Online autoplay fetch failed, attempting local fallback:', error?.message);
        }

        // Offline / Local Library Fallback: If offline or API fails, draw from local favorites or history
        try {
          if (isTauriEnvironment()) {
            const [favs, hist] = await Promise.all([
              sqliteGetFavorites(),
              sqliteGetHistory(30)
            ]);
            const existingIds = new Set(queue.map((t) => getTrackId(t)));
            const candidates = [...favs, ...hist].filter((t) => {
              const id = getTrackId(t);
              return id && !existingIds.has(id);
            });

            if (candidates.length > 0) {
              // Shuffle candidates to create organic local radio
              const shuffled = candidates.sort(() => Math.random() - 0.5).slice(0, 5);
              lastFetchedTrackIdRef.current = anchorId;
              appendAutoplayTracks(shuffled);
            }
          }
        } catch (localErr) {
          console.debug('Local autoplay fallback skipped:', localErr);
        } finally {
          isFetchingRef.current = false;
        }
      };

      fetchRelated();
    }
  }, [currentIndex, queue.length, isAutoplayEnabled, appendAutoplayTracks, queue]);
}
