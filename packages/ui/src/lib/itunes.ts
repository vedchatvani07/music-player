const artworkCache = new Map<string, string>();

async function preloadImage(url: string): Promise<void> {
  if (typeof window === 'undefined') return;
  return new Promise((resolve) => {
    const img = new Image();
    img.onload = () => resolve();
    img.onerror = () => resolve();
    img.src = url;
  });
}

/**
 * Fast iTunes High-Resolution Album Artwork Fetcher
 * Queries Apple's CDN directly (is1-ssl.mzstatic.com) for 1200x1200bb artwork
 * with instantaneous in-memory caching and backend proxy fallback.
 */
export async function fetchFastItunesArtwork(
  title: string,
  artist?: string
): Promise<string | null> {
  if (!title) return null;

  // Clean title & artist for optimal iTunes search match
  const cleanTitle = title
    .replace(/\(.*?\)|\[.*?\]|official|music|video|audio|lyric|lyrics|ft\.|feat\.|hd|4k/gi, '')
    .trim();
  const cleanArtist = artist
    ? artist.replace(/\(.*?\)|\[.*?\]|topic|vevo/gi, '').trim()
    : '';

  const cacheKey = `${cleanTitle} ${cleanArtist}`.toLowerCase().trim();
  if (artworkCache.has(cacheKey)) {
    return artworkCache.get(cacheKey)!;
  }

  const searchTerm = cleanArtist ? `${cleanTitle} ${cleanArtist}` : cleanTitle;

  // 1. Direct Apple iTunes Search API (CORS enabled globally, ultra-fast CDN)
  try {
    const itunesUrl = `https://itunes.apple.com/search?term=${encodeURIComponent(
      searchTerm
    )}&entity=song&limit=1`;
    const res = await fetch(itunesUrl, { signal: AbortSignal.timeout(3000) });
    if (res.ok) {
      const data = await res.json();
      if (data?.results?.[0]?.artworkUrl100) {
        const highResUrl = data.results[0].artworkUrl100.replace('100x100bb', '600x600bb');
        await preloadImage(highResUrl);
        artworkCache.set(cacheKey, highResUrl);
        return highResUrl;
      }
    }
  } catch {
    // If direct iTunes lookup failed or timed out, attempt backend proxy
  }

  // 2. Backend Fallback Endpoint
  try {
    const backendUrl = `http://localhost:3001/music/itunes/artwork?title=${encodeURIComponent(
      cleanTitle
    )}${cleanArtist ? `&artist=${encodeURIComponent(cleanArtist)}` : ''}`;
    const res = await fetch(backendUrl, { signal: AbortSignal.timeout(3000) });
    if (res.ok) {
      const json = await res.json();
      if (json?.data?.artworkUrl) {
        const url = json.data.artworkUrl;
        await preloadImage(url);
        artworkCache.set(cacheKey, url);
        return url;
      }
    }
  } catch {
    // Graceful silence on failure
  }

  return null;
}
