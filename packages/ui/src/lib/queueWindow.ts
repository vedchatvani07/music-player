import type { Track } from '../store/usePlayerStore';

function trackKey(track?: Track | null): string {
  if (!track) return '';
  return track.providerTrackId || track.id || '';
}

/** Number of upcoming tracks materialized ahead of the active track. */
export const WINDOW_AHEAD = 25;
/** Refill the bounded window when materialized ahead items drop to this level. */
export const LOW_WATER = 12;

export function computeWindowEnd(currentIndex: number, queueLength: number, ahead: number = WINDOW_AHEAD): number {
  if (queueLength <= 0) return -1;
  const idx = Math.max(0, currentIndex);
  return Math.min(queueLength - 1, idx + Math.max(0, ahead));
}

/** Inclusive index slice of the bounded active playback / render / prefetch window. */
export function getBoundedWindowRange(
  currentIndex: number,
  queueLength: number,
  windowEnd?: number
): { start: number; end: number } {
  if (queueLength <= 0) return { start: 0, end: -1 };
  const idx = Math.max(0, Math.min(currentIndex, queueLength - 1));
  const start = Math.max(0, idx - 1);
  const computedEnd = computeWindowEnd(idx, queueLength);
  const end = windowEnd === undefined || windowEnd < 0 ? computedEnd : Math.min(windowEnd, computedEnd);
  return { start, end: Math.max(start, end) };
}

export function countMaterializedAhead(currentIndex: number, queueLength: number, windowEnd: number): number {
  if (queueLength <= 0) return 0;
  const idx = Math.max(0, currentIndex);
  return Math.max(0, Math.min(windowEnd, queueLength - 1) - idx);
}

export function shouldRefillWindow(
  currentIndex: number,
  queueLength: number,
  windowEnd: number,
  lowWater: number = LOW_WATER
): boolean {
  if (queueLength <= 0) return false;
  if (currentIndex >= queueLength - 1) return false;
  return countMaterializedAhead(currentIndex, queueLength, windowEnd) <= lowWater && windowEnd < queueLength - 1;
}

/** Materializes a fresh bounded window ahead of the current track. */
export function nextWindowEnd(currentIndex: number, queueLength: number, ahead: number = WINDOW_AHEAD): number {
  return computeWindowEnd(currentIndex, queueLength, ahead);
}

/**
 * Picks the user-queued upcoming tracks ("Play Next" / "Add to Queue") that
 * must stay pinned right after the current track during shuffle.
 */
export function splitUserAndContextUpcoming(
  queue: Track[],
  currentIndex: number
): { userTracks: Track[]; contextTracks: Track[] } {
  const upcoming = queue.slice(Math.max(0, currentIndex + 1));
  const userTracks: Track[] = [];
  const contextTracks: Track[] = [];
  for (const track of upcoming) {
    if (track && (track as any).isUserQueued) userTracks.push(track);
    else contextTracks.push(track);
  }
  return { userTracks, contextTracks };
}

function fisherYates<T>(items: T[]): T[] {
  const out = [...items];
  for (let i = out.length - 1; i > 0; i--) {
    const j = Math.floor(Math.random() * (i + 1));
    [out[i], out[j]] = [out[j], out[i]];
  }
  return out;
}

function antiClusterShuffle(tracks: Track[]): Track[] {
  const shuffled = fisherYates(tracks);
  const artistOf = (t: Track) => (t?.artist || '').toLowerCase().trim();
  if (new Set(shuffled.map(artistOf)).size <= 1) return shuffled;
  for (let i = 0; i < shuffled.length - 1; i++) {
    if (artistOf(shuffled[i]) && artistOf(shuffled[i]) === artistOf(shuffled[i + 1])) {
      for (let k = i + 2; k < shuffled.length; k++) {
        if (artistOf(shuffled[k]) !== artistOf(shuffled[i])) {
          [shuffled[i + 1], shuffled[k]] = [shuffled[k], shuffled[i + 1]];
          break;
        }
      }
    }
  }
  return shuffled;
}

/**
 * User-queue-safe in-place shuffle. Keeps the active track first, pins manually
 * queued user tracks in their relative order right after it, and only shuffles
 * context / playlist / autoplay tracks.
 */
export function shuffleQueuePreservingUserQueue(queue: Track[], currentIndex: number, currentTrack: Track): Track[] {
  const curIdx =
    currentIndex >= 0 && currentIndex < queue.length
      ? currentIndex
      : queue.findIndex((t) => trackKey(t) === trackKey(currentTrack));
  const active = curIdx >= 0 ? queue[curIdx] : currentTrack;
  const { userTracks, contextTracks } = splitUserAndContextUpcoming(queue, curIdx);
  const past = curIdx > 0 ? queue.slice(0, curIdx) : [];
  void past;
  return [active, ...userTracks, ...antiClusterShuffle(contextTracks)];
}

/**
 * Restores the original context order on shuffle OFF without discarding
 * remaining user-queued tracks.
 */
export function restoreOriginalQueueOrder(
  originalQueue: Track[],
  currentTrack: Track
): { queue: Track[]; currentIndex: number } {
  const currentId = trackKey(currentTrack);
  const restored = [...originalQueue];
  const existingIdx = restored.findIndex(
    (t) =>
      (currentId && trackKey(t) === currentId) ||
      (t.title === currentTrack?.title && t.artist === currentTrack?.artist)
  );
  if (existingIdx === -1) {
    const active = { ...currentTrack };
    const firstUserIdx = restored.findIndex((t) => (t as any).isUserQueued);
    const insertAt = firstUserIdx >= 0 ? firstUserIdx : 0;
    restored.splice(insertAt, 0, active);
    return { queue: restored, currentIndex: insertAt };
  }
  return { queue: restored, currentIndex: existingIdx };
}
