import localforage from 'localforage';

const MAX_CACHED_TRACKS = 100;

const autoCacheStore = localforage.createInstance({
  name: 'MELØPlayer',
  storeName: 'auto_audio_cache',
});

const autoCacheIndexStore = localforage.createInstance({
  name: 'MELØPlayer',
  storeName: 'auto_audio_index',
});

/**
 * One-time purge of corrupted or truncated IndexedDB cached audio blobs (v3)
 */
export async function purgeCorruptedAudioCache(): Promise<void> {
  if (typeof window === 'undefined') return;
  try {
    if (localStorage.getItem('melo_audio_cache_purged_v3') !== 'true') {
      console.log('[AudioCache] Running one-time purge of auto_audio_cache (v3)...');
      await autoCacheStore.clear();
      await autoCacheIndexStore.clear();
      localStorage.setItem('melo_audio_cache_purged_v3', 'true');
      console.log('[AudioCache] auto_audio_cache successfully purged.');
    }
  } catch (e) {
    console.warn('[AudioCache] Error purging cache:', e);
  }
}

// Auto-run once on module load
if (typeof window !== 'undefined') {
  purgeCorruptedAudioCache().catch(() => {});
}

/**
 * Evict a corrupted or unplayable cached track from IndexedDB
 */
export async function evictCachedAudio(trackId: string): Promise<void> {
  if (typeof window === 'undefined' || !trackId) return;
  try {
    await autoCacheStore.removeItem(trackId);
    await autoCacheIndexStore.removeItem(trackId);
    console.log(`[AudioCache] Evicted cached blob for trackId=${trackId}`);
  } catch (e) {
    console.warn('[AudioCache] Error evicting cache:', e);
  }
}

/**
 * Retrieve cached audio blob as an object URL if available (0ms instant playback)
 */
export async function getCachedAudioBlobUrl(trackId: string): Promise<string | null> {
  if (typeof window === 'undefined' || !trackId) return null;
  try {
    const blobPromise = autoCacheStore.getItem<Blob>(trackId);
    const timeoutPromise = new Promise<null>((resolve) => setTimeout(() => resolve(null), 400));
    const blob = await Promise.race([blobPromise, timeoutPromise]);
    if (blob && blob.size > 600000) {
      // Touch timestamp for LRU
      await autoCacheIndexStore.setItem(trackId, Date.now()).catch(() => {});
      return URL.createObjectURL(blob);
    }
  } catch (e) {
    console.debug('[AudioCache] Failed to read cached blob:', e);
  }
  return null;
}

const cachingInProgress = new Set<string>();
const downloadedTrackIds = new Set<string>();
const downloadedCanonicalKeys = new Set<string>();

function normalizeCacheCanonicalKey(title?: string, artist?: string): string {
  const clean = (raw?: string) =>
    String(raw || '')
      .toLowerCase()
      .replace(/[\(\[][^\)\]]*[\)\]]/g, ' ')
      .replace(/[^a-z0-9\u0080-\uffff]+/g, ' ')
      .replace(/\s+/g, ' ')
      .trim();
  const t = clean(title);
  const a = clean(artist);
  return t && a ? `${t}|${a}` : '';
}

/**
 * Registers a completed offline download so it is strictly excluded from
 * IndexedDB auto-cache and any duplicate cached blob is purged immediately.
 */
export async function registerDownloadedAudioKey(
  trackId: string,
  meta?: { title?: string; artist?: string }
): Promise<void> {
  if (trackId) downloadedTrackIds.add(String(trackId));
  const canonical = normalizeCacheCanonicalKey(meta?.title, meta?.artist);
  if (canonical) downloadedCanonicalKeys.add(canonical);
  await purgeCachedAudioForDownload(trackId);
}

/**
 * Purges any duplicate auto-cache copy matching a downloaded track so Storage
 * stats never double-count offline downloads as cache.
 */
export async function purgeCachedAudioForDownload(trackId: string): Promise<void> {
  if (typeof window === 'undefined' || !trackId) return;
  try {
    await autoCacheStore.removeItem(trackId);
    await autoCacheIndexStore.removeItem(trackId);
  } catch {}
}

/**
 * Opportunistically saves a track audio stream into the browser's local cache in the background.
 * Strictly requires 200 OK, complete Content-Length, and skips downloaded tracks.
 */
export async function autoCacheTrackAudio(
  trackId: string,
  streamUrl: string,
  meta?: { title?: string; artist?: string; isDownloaded?: boolean }
): Promise<void> {
  if (typeof window === 'undefined' || !trackId || !streamUrl) return;
  // Skip if already blob or data url
  if (streamUrl.startsWith('blob:') || streamUrl.startsWith('data:')) return;
  if (cachingInProgress.has(trackId)) return;

  // Strict separation: downloaded tracks (by ID or canonical title|artist) NEVER enter auto-cache.
  const canonical = normalizeCacheCanonicalKey(meta?.title, meta?.artist);
  if (
    meta?.isDownloaded ||
    downloadedTrackIds.has(String(trackId)) ||
    (canonical && downloadedCanonicalKeys.has(canonical))
  ) {
    await purgeCachedAudioForDownload(trackId);
    return;
  }

  try {
    const exists = await autoCacheStore.getItem<Blob>(trackId);
    if (exists && exists.size > 600000) return;

    cachingInProgress.add(trackId);

    // Opportunistically fetch in background (browser request queue)
    const token = typeof window !== 'undefined' ? localStorage.getItem('token') : null;
    const res = await fetch(streamUrl, {
      headers: token ? { Authorization: `Bearer ${token}` } : {},
    });

    // NEVER cache a 206 Partial Content or non-200 response:
    if (!res.ok || res.status !== 200) {
      console.warn(`[AudioCache] Skipping cache for track ${trackId}: status=${res.status} (expected 200)`);
      return;
    }

    const clHeader = res.headers.get('content-length');
    const expectedLength = clHeader ? parseInt(clHeader, 10) : null;

    const blob = await res.blob();
    // A complete song stream must be at least 600 KB
    if (blob.size < 600000) {
      console.warn(`[AudioCache] Skipping cache for track ${trackId}: size=${blob.size} bytes (< 600 KB)`);
      return;
    }

    if (expectedLength && Math.abs(blob.size - expectedLength) > 1024) {
      console.warn(`[AudioCache] Skipping cache for track ${trackId}: size mismatch (blob=${blob.size}, header=${expectedLength})`);
      return;
    }

    await autoCacheStore.setItem(trackId, blob);
    await autoCacheIndexStore.setItem(trackId, Date.now());

    // Evict oldest if exceeding MAX_CACHED_TRACKS
    const keys: Array<{ trackId: string; timestamp: number }> = [];
    await autoCacheIndexStore.iterate<number, void>((timestamp, key) => {
      keys.push({ trackId: key, timestamp });
    });

    if (keys.length > MAX_CACHED_TRACKS) {
      keys.sort((a, b) => a.timestamp - b.timestamp);
      const toRemove = keys.slice(0, keys.length - MAX_CACHED_TRACKS);
      for (const item of toRemove) {
        await autoCacheStore.removeItem(item.trackId);
        await autoCacheIndexStore.removeItem(item.trackId);
      }
    }
  } catch (err) {
    console.debug('[AudioCache] Background caching skipped:', err);
  } finally {
    cachingInProgress.delete(trackId);
  }
}
