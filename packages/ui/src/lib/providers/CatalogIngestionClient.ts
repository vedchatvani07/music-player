/**
 * Unified Studio Catalog Metadata Ingestion Client
 *
 * Ingests rich studio-grade metadata from Deezer, Tidal, and Gaana
 * strictly for track titles, primary artists, high-res album covers (1000x1000 / 1280x1280),
 * accurate durations, and ISRCs.
 *
 * Audio playback routes exclusively through the existing studio-verified
 * JioSaavn / YouTube Music (MUSIC_VIDEO_TYPE_ATV) / yt-dlp pipeline.
 */

export type CatalogProvider = 'gaana' | 'deezer' | 'tidal';

export interface NormalizedCatalogTrack {
  id: string;
  provider: CatalogProvider;
  title: string;
  artist: string;
  album: string;
  albumArt: string;
  duration: number;
  previewUrl: string | null;
  isrc: string | null;
}

import { isTauriEnvironment } from '../sqliteBridge';

async function getSmartFetch(): Promise<typeof fetch> {
  if (isTauriEnvironment()) {
    try {
      const { fetch: tauriFetch } = await import('@tauri-apps/plugin-http');
      if (typeof tauriFetch === 'function') return tauriFetch as any;
    } catch {}
  }
  return fetch;
}

const DEFAULT_HEADERS: Record<string, string> = {
  'User-Agent':
    'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0.0.0 Safari/537.36',
  'Sec-Ch-Ua': '"Chromium";v="124", "Google Chrome";v="124", "Not-A.Brand";v="99"',
  'Sec-Ch-Ua-Mobile': '?0',
  'Sec-Ch-Ua-Platform': '"Windows"',
  Accept: 'application/json, text/plain, */*',
  'Accept-Language': 'en-US,en;q=0.9',
};

async function withTimeout<T>(promise: Promise<T>, ms: number, fallback: T): Promise<T> {
  let timer: any;
  const timeoutPromise = new Promise<T>((resolve) => {
    timer = setTimeout(() => resolve(fallback), ms);
  });
  return Promise.race([
    promise.then((val) => {
      clearTimeout(timer);
      return val;
    }),
    timeoutPromise,
  ]).catch(() => {
    clearTimeout(timer);
    return fallback;
  });
}

/**
 * Resilient fetch with exponential backoff + jitter on 429/503 and per-request timeout
 */
export async function fetchWithRetry(
  url: string,
  options: RequestInit = {},
  maxRetries = 2,
  timeoutMs = 5000
): Promise<Response> {
  const smartFetch = await getSmartFetch();
  let attempt = 0;

  while (attempt <= maxRetries) {
    try {
      const controller = new AbortController();
      const timer = setTimeout(() => controller.abort(), timeoutMs);

      if (options.signal) {
        if (options.signal.aborted) {
          clearTimeout(timer);
          throw new Error('Aborted');
        }
        options.signal.addEventListener('abort', () => controller.abort(), { once: true });
      }

      const mergedHeaders = {
        ...DEFAULT_HEADERS,
        ...(options.headers as Record<string, string>),
      };

      const response = await smartFetch(url, {
        ...options,
        headers: mergedHeaders,
        signal: controller.signal,
      });

      clearTimeout(timer);

      if ((response.status === 429 || response.status === 503) && attempt < maxRetries) {
        attempt++;
        const jitter = Math.random() * 1000;
        const delay = attempt * 2500 + jitter;
        await new Promise((r) => setTimeout(r, delay));
        continue;
      }

      return response;
    } catch (err: any) {
      if (attempt < maxRetries && err?.name !== 'AbortError') {
        attempt++;
        const jitter = Math.random() * 1000;
        const delay = attempt * 2500 + jitter;
        await new Promise((r) => setTimeout(r, delay));
        continue;
      }
      throw err;
    }
  }

  throw new Error(`fetchWithRetry failed after ${maxRetries} retries: ${url}`);
}

/**
 * Worker pool for bounded concurrent batch tasks
 */
export async function runWithConcurrency<T, R>(
  items: T[],
  worker: (item: T) => Promise<R>,
  concurrency = 4
): Promise<R[]> {
  if (!items || items.length === 0) return [];
  const results: R[] = new Array(items.length);
  let nextIdx = 0;

  const pool = Array.from({ length: Math.min(concurrency, items.length) }, async () => {
    while (nextIdx < items.length) {
      const idx = nextIdx++;
      try {
        results[idx] = await worker(items[idx]);
      } catch {
        results[idx] = null as any;
      }
    }
  });

  await Promise.all(pool);
  return results;
}

function cleanTitle(raw: string): string {
  if (!raw) return '';
  return raw
    .replace(/\s*[\(\[](official\s*(music\s*)?(video|audio|lyric\s*video|visualizer|hd|4k|remastered|version|video\s*song)|lyrics?|4k|hd|remastered|explicit|audio|full\s*song|video\s*clip|slowed\s*\+?\s*reverb)[\)\]]/gi, '')
    .replace(/\s*\|.*$/g, '')
    .trim();
}

/**
 * Deezer Catalog Ingestion Client
 */
export class DeezerCatalogClient {
  private getHighResCover(item: any): string {
    const md5 = item.album?.md5_image || item.md5_image;
    if (md5 && typeof md5 === 'string' && md5.length >= 10) {
      return `https://e-cdns-images.dzcdn.net/images/cover/${md5}/1000x1000-000000-80-0-0.jpg`;
    }
    return (
      item.album?.cover_xl ||
      item.album?.cover_big ||
      item.album?.cover_medium ||
      item.cover_xl ||
      item.cover_big ||
      item.cover_medium ||
      ''
    );
  }

  private normalizeTrack(t: any, albumFallback?: any): NormalizedCatalogTrack {
    const albumObj = t.album || albumFallback || {};
    return {
      id: `deezer:${t.id}`,
      provider: 'deezer',
      title: cleanTitle(t.title || t.title_short || ''),
      artist: t.artist?.name || albumFallback?.artist?.name || 'Artist',
      album: albumObj.title || '',
      albumArt: this.getHighResCover({ ...t, album: albumObj }),
      duration: Number(t.duration) || 0,
      previewUrl: t.preview || null,
      isrc: t.isrc || null,
    };
  }

  public async searchTracks(query: string, limit = 25): Promise<NormalizedCatalogTrack[]> {
    if (!query || !query.trim()) return [];
    try {
      const url = `https://api.deezer.com/search?q=${encodeURIComponent(query.trim())}&limit=${limit}`;
      const res = await fetchWithRetry(url, {}, 1, 4000);
      if (!res.ok) return [];
      const json = await res.json();
      if (!json?.data || !Array.isArray(json.data)) return [];
      return json.data.map((item: any) => this.normalizeTrack(item));
    } catch {
      return [];
    }
  }

  public async getTrack(trackId: string | number): Promise<NormalizedCatalogTrack | null> {
    const cleanId = String(trackId).replace(/^deezer[:-]/, '');
    if (!cleanId) return null;
    try {
      const url = `https://api.deezer.com/track/${cleanId}`;
      const res = await fetchWithRetry(url, {}, 1, 4000);
      if (!res.ok) return null;
      const json = await res.json();
      if (!json || json.error || !json.id) return null;
      return this.normalizeTrack(json);
    } catch {
      return null;
    }
  }

  public async getArtistTopTracks(artistId: string | number, limit = 50): Promise<NormalizedCatalogTrack[]> {
    const cleanId = String(artistId).replace(/^deezer[:-]/, '');
    if (!cleanId) return [];
    try {
      const url = `https://api.deezer.com/artist/${cleanId}/top?limit=${limit}`;
      const res = await fetchWithRetry(url, {}, 1, 4000);
      if (!res.ok) return [];
      const json = await res.json();
      if (!json?.data || !Array.isArray(json.data)) return [];
      return json.data.map((item: any) => this.normalizeTrack(item));
    } catch {
      return [];
    }
  }

  public async getAlbumTracks(albumId: string | number): Promise<NormalizedCatalogTrack[]> {
    const cleanId = String(albumId).replace(/^deezer[:-]/, '');
    if (!cleanId) return [];
    try {
      const url = `https://api.deezer.com/album/${cleanId}`;
      const res = await fetchWithRetry(url, {}, 1, 4000);
      if (!res.ok) return [];
      const json = await res.json();
      if (!json || json.error) return [];
      const trackList = json.tracks?.data;
      if (!Array.isArray(trackList)) return [];
      return trackList.map((t: any) => this.normalizeTrack(t, json));
    } catch {
      return [];
    }
  }
}

/**
 * Tidal Catalog Ingestion Client
 */
export class TidalCatalogClient {
  private cachedToken: string | null = null;
  private tokenExpiresAt = 0;

  private getEnvCredentials(): { clientId: string; clientSecret: string; publicToken: string } {
    try {
      const meta = typeof import.meta !== 'undefined' ? (import.meta as any).env : {};
      return {
        clientId: meta?.VITE_TIDAL_CLIENT_ID || '',
        clientSecret: meta?.VITE_TIDAL_CLIENT_SECRET || '',
        publicToken: meta?.VITE_TIDAL_PUBLIC_TOKEN || '',
      };
    } catch {
      return { clientId: '', clientSecret: '', publicToken: '' };
    }
  }

  private getHighResCover(coverUuid?: string): string {
    if (!coverUuid || typeof coverUuid !== 'string') return '';
    return `https://resources.tidal.com/images/${coverUuid.replace(/-/g, '/')}/1280x1280.jpg`;
  }

  private async getAuthHeaders(): Promise<Record<string, string> | null> {
    const { clientId, clientSecret, publicToken } = this.getEnvCredentials();

    if (clientId && clientSecret) {
      if (this.cachedToken && Date.now() < this.tokenExpiresAt - 60000) {
        return { Authorization: `Bearer ${this.cachedToken}` };
      }
      try {
        const authBasic = btoa(`${clientId}:${clientSecret}`);
        const res = await fetchWithRetry(
          'https://auth.tidal.com/v1/oauth2/token',
          {
            method: 'POST',
            headers: {
              Authorization: `Basic ${authBasic}`,
              'Content-Type': 'application/x-www-form-urlencoded',
            },
            body: 'grant_type=client_credentials',
          },
          1,
          4000
        );
        if (res.ok) {
          const json = await res.json();
          if (json?.access_token) {
            this.cachedToken = json.access_token;
            this.tokenExpiresAt = Date.now() + (Number(json.expires_in) || 86400) * 1000;
            return { Authorization: `Bearer ${this.cachedToken}` };
          }
        }
      } catch {}
    }

    if (publicToken) {
      return { 'x-tidal-token': publicToken };
    }

    return null;
  }

  private normalizeTrack(t: any): NormalizedCatalogTrack {
    const artists = Array.isArray(t.artists)
      ? t.artists.map((a: any) => a.name).filter(Boolean).join(', ')
      : t.artist?.name || 'Artist';

    const coverUuid = t.album?.cover || t.cover;

    return {
      id: `tidal:${t.id}`,
      provider: 'tidal',
      title: cleanTitle(t.title || ''),
      artist: artists,
      album: t.album?.title || '',
      albumArt: this.getHighResCover(coverUuid),
      duration: Number(t.duration) || 0,
      previewUrl: null,
      isrc: t.isrc || null,
    };
  }

  public async searchTracks(query: string, limit = 25): Promise<NormalizedCatalogTrack[]> {
    if (!query || !query.trim()) return [];
    const headers = await this.getAuthHeaders();
    if (!headers) return [];

    try {
      const url = `https://api.tidal.com/v1/search/tracks?query=${encodeURIComponent(query.trim())}&limit=${limit}&countryCode=US`;
      const res = await fetchWithRetry(url, { headers }, 1, 4000);
      if (!res.ok) return [];
      const json = await res.json();
      const items = json?.items;
      if (!Array.isArray(items)) return [];
      return items.map((item: any) => this.normalizeTrack(item));
    } catch {
      return [];
    }
  }

  public async getTrack(trackId: string | number): Promise<NormalizedCatalogTrack | null> {
    const cleanId = String(trackId).replace(/^tidal[:-]/, '');
    if (!cleanId) return null;
    const headers = await this.getAuthHeaders();
    if (!headers) return null;

    try {
      const url = `https://api.tidal.com/v1/tracks/${cleanId}?countryCode=US`;
      const res = await fetchWithRetry(url, { headers }, 1, 4000);
      if (!res.ok) return null;
      const json = await res.json();
      if (!json || !json.id) return null;
      return this.normalizeTrack(json);
    } catch {
      return null;
    }
  }

  public async getAlbumTracks(albumId: string | number): Promise<NormalizedCatalogTrack[]> {
    const cleanId = String(albumId).replace(/^tidal[:-]/, '');
    if (!cleanId) return [];
    const headers = await this.getAuthHeaders();
    if (!headers) return [];

    try {
      const url = `https://api.tidal.com/v1/albums/${cleanId}/tracks?countryCode=US`;
      const res = await fetchWithRetry(url, { headers }, 1, 4000);
      if (!res.ok) return [];
      const json = await res.json();
      const items = json?.items;
      if (!Array.isArray(items)) return [];
      return items.map((item: any) => this.normalizeTrack(item));
    } catch {
      return [];
    }
  }
}

/**
 * Gaana Catalog Ingestion Client
 */
export class GaanaCatalogClient {
  private upgradeArtwork(url?: string): string {
    if (!url || typeof url !== 'string') return '';
    return url
      .replace('/size_m/', '/size_l/')
      .replace('/size_s/', '/size_l/')
      .replace('_175x175_', '_480x480_')
      .replace('_80x80_', '_480x480_');
  }

  private normalizeTrack(item: any): NormalizedCatalogTrack | null {
    const id = item.track_id || item.entity_id || item.id;
    const rawTitle = item.track_title || item.name || item.title;
    if (!id || !rawTitle) return null;

    const rawArt = item.artwork || item.artwork_large || item.track_artwork || item.album_artwork || item.atw || '';

    return {
      id: `gaana:${id}`,
      provider: 'gaana',
      title: cleanTitle(rawTitle),
      artist: item.artist_name || item.artist || item.singers || 'Artist',
      album: item.album_title || item.album || '',
      albumArt: this.upgradeArtwork(rawArt),
      duration: Number(item.duration) || 0,
      previewUrl: null,
      isrc: item.isrc || null,
    };
  }

  public async scrapePageHydration(pageUrl: string): Promise<any> {
    try {
      const res = await fetchWithRetry(pageUrl, {
        headers: {
          Referer: 'https://gaana.com/',
        },
      }, 1, 4000);
      if (!res.ok) return null;
      const html = await res.text();
      const match = html.match(/<script\s+id="__NEXT_DATA__"\s+type="application\/json">([\s\S]*?)<\/script>/i);
      if (match && match[1]) {
        return JSON.parse(match[1]);
      }
    } catch {}
    return null;
  }

  public async searchTracks(query: string, limit = 25): Promise<NormalizedCatalogTrack[]> {
    if (!query || !query.trim()) return [];
    const cleanQ = query.trim();

    // Tier 1A: Dedicated search_song endpoint
    try {
      const tier1AUrl = `https://api.gaana.com/index.php?type=search&subtype=search_song&key=${encodeURIComponent(cleanQ)}&format=JSON`;
      const res = await fetchWithRetry(
        tier1AUrl,
        {
          headers: {
            Referer: 'https://gaana.com/',
            Origin: 'https://gaana.com',
          },
        },
        1,
        3500
      );
      if (res.ok) {
        const json = await res.json();
        const rawTracks = json?.tracks || json?.data?.tracks || json?.results;
        if (Array.isArray(rawTracks) && rawTracks.length > 0) {
          const list: NormalizedCatalogTrack[] = [];
          for (const item of rawTracks) {
            const track = this.normalizeTrack(item);
            if (track) list.push(track);
            if (list.length >= limit) break;
          }
          if (list.length > 0) return list;
        }
      }
    } catch {}

    // Tier 1B Fallback: apiv2 search
    try {
      const tier1BUrl = `https://gaana.com/apiv2?type=search&key=${encodeURIComponent(cleanQ)}`;
      const res = await fetchWithRetry(
        tier1BUrl,
        {
          headers: {
            Referer: 'https://gaana.com/',
            Origin: 'https://gaana.com',
          },
        },
        1,
        3500
      );
      if (res.ok) {
        const json = await res.json();
        const rawTracks = json?.tracks || json?.songs?.data || json?.data;
        if (Array.isArray(rawTracks) && rawTracks.length > 0) {
          const list: NormalizedCatalogTrack[] = [];
          for (const item of rawTracks) {
            const track = this.normalizeTrack(item);
            if (track) list.push(track);
            if (list.length >= limit) break;
          }
          if (list.length > 0) return list;
        }
      }
    } catch {}

    return [];
  }
}

/**
 * Unified Catalog Client
 */
export class UnifiedCatalogClient {
  public deezer = new DeezerCatalogClient();
  public tidal = new TidalCatalogClient();
  public gaana = new GaanaCatalogClient();

  public async searchAll(query: string, limitPerProvider = 15): Promise<NormalizedCatalogTrack[]> {
    if (!query || !query.trim()) return [];
    const cleanQuery = query.trim();

    const results = await Promise.allSettled([
      withTimeout(this.deezer.searchTracks(cleanQuery, limitPerProvider), 4000, []),
      withTimeout(this.gaana.searchTracks(cleanQuery, limitPerProvider), 4000, []),
      withTimeout(this.tidal.searchTracks(cleanQuery, limitPerProvider), 4000, []),
    ]);

    const allTracks: NormalizedCatalogTrack[] = [];
    for (const res of results) {
      if (res.status === 'fulfilled' && Array.isArray(res.value)) {
        allTracks.push(...res.value);
      }
    }
    return allTracks;
  }

  public async batchSearch(
    queries: string[],
    limitPerProvider = 10
  ): Promise<Record<string, NormalizedCatalogTrack[]>> {
    const results: Record<string, NormalizedCatalogTrack[]> = {};
    await runWithConcurrency(
      queries,
      async (q) => {
        results[q] = await this.searchAll(q, limitPerProvider);
      },
      4
    );
    return results;
  }
}

export const unifiedCatalogClient = new UnifiedCatalogClient();
