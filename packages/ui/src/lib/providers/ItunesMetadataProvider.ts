/**
 * ItunesMetadataProvider
 * Decentralized Apple Music CDN Artwork Enrichment Engine
 * Queries https://itunes.apple.com/search unauthenticated for 1200x1200bb & 2000x2000 artwork.
 */
export class ItunesMetadataProvider {
  private static cache = new Map<string, string>();

  /**
   * Cleans title and artist strings for optimal iTunes catalog match
   */
  private static cleanQuery(title: string, artist?: string): { cleanTitle: string; cleanArtist: string } {
    const cleanTitle = title
      .replace(/\(.*?\)|\[.*?\]|official|music|video|audio|lyric|lyrics|ft\.|feat\.|hd|4k/gi, '')
      .trim();
    const cleanArtist = artist
      ? artist.replace(/\(.*?\)|\[.*?\]|topic|vevo/gi, '').trim()
      : '';
    return { cleanTitle, cleanArtist };
  }

  /**
   * Fetches the ultra-high-resolution album cover URL from Apple's global CDN
   */
  public static async getArtwork(title: string, artist?: string): Promise<string | null> {
    if (!title) return null;

    const { cleanTitle, cleanArtist } = this.cleanQuery(title, artist);
    const cacheKey = `${cleanTitle} ${cleanArtist}`.toLowerCase().trim();

    if (this.cache.has(cacheKey)) {
      return this.cache.get(cacheKey)!;
    }

    const searchTerm = cleanArtist ? `${cleanTitle} ${cleanArtist}` : cleanTitle;

    // 1. Direct Apple iTunes Search API (CORS enabled, 0 auth, instant)
    try {
      const itunesUrl = `https://itunes.apple.com/search?term=${encodeURIComponent(
        searchTerm
      )}&entity=song&limit=1`;
      const res = await fetch(itunesUrl, { signal: AbortSignal.timeout(3000) });
      if (res.ok) {
        const data = await res.json();
        if (data?.results?.[0]?.artworkUrl100) {
          const highResUrl = data.results[0].artworkUrl100.replace('100x100bb', '1200x1200bb');
          this.cache.set(cacheKey, highResUrl);
          return highResUrl;
        }
      }
    } catch {
      // Direct iTunes request failed or timed out
    }

    // 2. Local Backend Fallback Proxy
    try {
      const backendUrl = `http://localhost:3001/music/itunes/artwork?title=${encodeURIComponent(
        cleanTitle
      )}${cleanArtist ? `&artist=${encodeURIComponent(cleanArtist)}` : ''}`;
      const res = await fetch(backendUrl, { signal: AbortSignal.timeout(2500) });
      if (res.ok) {
        const json = await res.json();
        if (json?.data?.artworkUrl) {
          this.cache.set(cacheKey, json.data.artworkUrl);
          return json.data.artworkUrl;
        }
      }
    } catch {
      // Backend not running or unreachable
    }

    return null;
  }
}
