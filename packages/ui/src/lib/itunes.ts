import { isOfficialSquareArtworkUrl, isVideoOrFallbackArt } from './artworkUtils';

const artworkCache = new Map<string, string>();

/**
 * Cleans song title & artist for optimal matching
 */
export function cleanArtworkKey(title: string, artist?: string): string {
  if (!title) return '';
  const cleanTitle = title
    .replace(/\(.*?\)|\[.*?\]|official|music|video|audio|lyric|lyrics|ft\.|feat\.|hd|4k/gi, '')
    .trim();
  const cleanArtist = artist
    ? artist.replace(/\(.*?\)|\[.*?\]|topic|vevo/gi, '').trim()
    : '';
  return `${cleanTitle} ${cleanArtist}`.toLowerCase().trim();
}

/**
 * Instant Synchronous Cached Artwork Lookup (0ms latency)
 * Checks in-memory cache first, then persistent localStorage cache.
 */
export function getCachedArtwork(title: string, artist?: string): string | null {
  const cacheKey = cleanArtworkKey(title, artist);
  if (!cacheKey) return null;

  if (artworkCache.has(cacheKey)) {
    const mem = artworkCache.get(cacheKey)!;
    if (isVideoOrFallbackArt(mem)) {
      artworkCache.delete(cacheKey);
    } else {
      return mem;
    }
  }

  if (typeof window !== 'undefined' && window.localStorage) {
    try {
      const stored = localStorage.getItem(`melo_art_${cacheKey}`);
      if (stored) {
        if (isVideoOrFallbackArt(stored) || !isOfficialSquareArtworkUrl(stored)) {
          localStorage.removeItem(`melo_art_${cacheKey}`);
          return null;
        }
        artworkCache.set(cacheKey, stored);
        return stored;
      }
    } catch {}
  }

  return null;
}

async function getSmartFetch(): Promise<typeof fetch> {
  if (typeof window !== 'undefined') {
    const w = window as any;
    if (w.__TAURI_INTERNALS__ || w.__TAURI__) {
      try {
        const httpPlugin = await import('@tauri-apps/plugin-http');
        if (httpPlugin && typeof httpPlugin.fetch === 'function') {
          return httpPlugin.fetch as any;
        }
      } catch (e) {}
    }
  }
  return fetch;
}

/**
 * Fast iTunes High-Resolution Album Artwork Fetcher
 * Queries Apple's CDN directly (is1-ssl.mzstatic.com) for 600x600 / 1200x1200bb artwork.
 * Caches immediately in memory & localStorage for zero-latency subsequent loads.
 */
export async function fetchFastItunesArtwork(
  title: string,
  artist?: string
): Promise<string | null> {
  if (!title) return null;

  // 1. Instant cache check (0ms)
  const cached = getCachedArtwork(title, artist);
  if (cached) return cached;

  const cleanTitle = title
    .replace(/\(.*?\)|\[.*?\]|official|music|video|audio|lyric|lyrics|ft\.|feat\.|hd|4k/gi, '')
    .trim();
  const cleanArtist = artist
    ? artist.replace(/\(.*?\)|\[.*?\]|topic|vevo/gi, '').trim()
    : '';

  const cacheKey = `${cleanTitle} ${cleanArtist}`.toLowerCase().trim();
  const searchTerm = cleanArtist ? `${cleanTitle} ${cleanArtist}` : cleanTitle;

  // 2. Direct Apple iTunes Search API (CORS enabled globally, ultra-fast CDN)
  try {
    const smartFetch = await getSmartFetch();
    const itunesUrl = `https://itunes.apple.com/search?term=${encodeURIComponent(
      searchTerm
    )}&entity=song&limit=1`;
    const res = await smartFetch(itunesUrl, { signal: AbortSignal.timeout(2500) });
    if (res.ok) {
      const data = await res.json();
      if (data?.results?.[0]?.artworkUrl100) {
        const highResUrl = data.results[0].artworkUrl100.replace('100x100bb', '1200x1200bb');
        artworkCache.set(cacheKey, highResUrl);
        if (typeof window !== 'undefined' && window.localStorage) {
          try {
            localStorage.setItem(`melo_art_${cacheKey}`, highResUrl);
          } catch {}
        }
        return highResUrl;
      }
    }
  } catch {
    // If direct iTunes lookup failed or timed out, attempt backend proxy
  }

  // 3. Backend Fallback Endpoint (Web only - skip dead localhost:3001 in Tauri desktop mode)
  const isTauri = typeof window !== 'undefined' && Boolean((window as any).__TAURI_INTERNALS__ || (window as any).__TAURI__);
  if (!isTauri) {
    try {
      const backendUrl = `http://localhost:3001/music/itunes/artwork?title=${encodeURIComponent(
        cleanTitle
      )}${cleanArtist ? `&artist=${encodeURIComponent(cleanArtist)}` : ''}`;
      const res = await fetch(backendUrl, { signal: AbortSignal.timeout(1500) });
      if (res.ok) {
        const json = await res.json();
        if (json?.data?.artworkUrl) {
          const url = json.data.artworkUrl;
          artworkCache.set(cacheKey, url);
          if (typeof window !== 'undefined' && window.localStorage) {
            try {
              localStorage.setItem(`melo_art_${cacheKey}`, url);
            } catch {}
          }
          return url;
        }
      }
    } catch {
      // Graceful silence on failure
    }
  }

  return null;
}

/**
 * Speculatively pre-fetches artwork for upcoming tracks in the queue
 * in the background so that song transitions display covers instantaneously.
 */
export function prefetchQueueArtwork(
  tracks: Array<{ title: string; artist?: string; albumArt?: string }>,
  startIndex: number = 0,
  count: number = 4
): void {
  if (!tracks || tracks.length === 0) return;
  const upcoming = tracks.slice(startIndex + 1, startIndex + 1 + count);
  for (const t of upcoming) {
    if (!t.title) continue;
    const isLowRes = !t.albumArt || t.albumArt.includes('ytimg.com');
    if (isLowRes && !getCachedArtwork(t.title, t.artist)) {
      // Fire and forget in the background
      fetchFastItunesArtwork(t.title, t.artist).catch(() => {});
    }
  }
}
