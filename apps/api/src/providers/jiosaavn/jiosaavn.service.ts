import { Injectable, Logger, Inject } from '@nestjs/common';
import { HttpService } from '@nestjs/axios';
import { CACHE_MANAGER } from '@nestjs/cache-manager';
import type { Cache } from 'cache-manager';
import { firstValueFrom } from 'rxjs';
import { MusicProvider } from '../interfaces/music-provider.interface';
import { NormalizedTrack } from '../interfaces/normalized-track.interface';

export interface JioSaavnSong {
  id: string;
  song: string;
  album: string;
  year?: string;
  primary_artists?: string;
  singers?: string;
  music?: string;
  image?: string;
  duration?: string | number;
  encrypted_media_url?: string;
  media_preview_url?: string;
  perma_url?: string;
  explicit_content?: string;
}

@Injectable()
export class JioSaavnService implements MusicProvider {
  private readonly logger = new Logger(JioSaavnService.name);
  private readonly apiUrl = 'https://www.jiosaavn.com/api.php';
  private readonly headers = {
    'User-Agent':
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36',
    Accept: 'application/json, text/plain, */*',
    'Accept-Language': 'en-US,en;q=0.9',
  };

  constructor(
    private readonly httpService: HttpService,
    @Inject(CACHE_MANAGER) private readonly cacheManager: Cache,
  ) {}

  /**
   * Helper to clean HTML entities commonly returned by JioSaavn
   */
  private cleanText(str?: string): string {
    if (!str) return '';
    return str
      .replace(/&quot;/g, '"')
      .replace(/&#039;/g, "'")
      .replace(/&amp;/g, '&')
      .replace(/&lt;/g, '<')
      .replace(/&gt;/g, '>')
      .trim();
  }

  /**
   * Search JioSaavn catalog for songs
   */
  async searchTracks(query: string, limit = 15): Promise<NormalizedTrack[]> {
    const cleanQuery = query.toLowerCase().trim();
    const cacheKey = `jiosaavn:search:${cleanQuery}:${limit}`;
    const cached = await this.cacheManager.get<NormalizedTrack[]>(cacheKey);
    if (cached) return cached;

    try {
      this.logger.log(`Searching JioSaavn for: "${query}"`);
      const { data } = await firstValueFrom(
        this.httpService.get(this.apiUrl, {
          params: {
            __call: 'search.getResults',
            _format: 'json',
            _marker: '0',
            cc: 'in',
            p: 1,
            n: limit,
            q: query,
          },
          headers: this.headers,
        }),
      );

      const results: JioSaavnSong[] = data?.results || [];
      if (!Array.isArray(results) || results.length === 0) {
        return [];
      }

      const tracks: NormalizedTrack[] = [];

      for (const item of results) {
        const title = this.cleanText(item.song);
        const artist = this.cleanText(
          item.primary_artists || item.singers || item.music || 'Unknown Artist',
        );
        const album = this.cleanText(item.album || '');
        const duration = item.duration ? parseInt(String(item.duration), 10) : 0;

        // Upgrade 150x150 or 50x50 thumbnail to high-res 500x500
        const albumArt = item.image
          ? item.image.replace(/-\d+x\d+\./, '-500x500.')
          : '';

        // Cache raw song metadata by ID so we can resolve its stream URL immediately later
        if (item.id && item.encrypted_media_url) {
          await this.cacheManager.set(
            `jiosaavn:raw:${item.id}`,
            item,
            86400000, // 24 hours
          );
        }

        tracks.push({
          provider: 'jiosaavn',
          providerTrackId: item.id,
          title,
          artist,
          album,
          albumArt,
          duration,
          explicit: item.explicit_content === '1',
          isStreamable: true,
          audioUrl: `/api/music/proxy/jiosaavn/${item.id}`,
        });
      }

      await this.cacheManager.set(cacheKey, tracks, 3600000); // 1 hour cache
      return tracks;
    } catch (err: any) {
      this.logger.error(`JioSaavn search failed for "${query}": ${err.message}`);
      return [];
    }
  }

  /**
   * Resolves a direct 320kbps CloudFront/Akamai CDN stream URL for a given JioSaavn song ID
   */
  async getStreamUrl(id: string): Promise<string | null> {
    const streamCacheKey = `jiosaavn:stream:${id}`;
    const cachedUrl = await this.cacheManager.get<string>(streamCacheKey);
    if (cachedUrl) return cachedUrl;

    try {
      let rawSong = await this.cacheManager.get<JioSaavnSong>(`jiosaavn:raw:${id}`);

      // If not in cache, retrieve song details via JioSaavn API
      if (!rawSong || !rawSong.encrypted_media_url) {
        this.logger.log(`Fetching JioSaavn song metadata for ID: ${id}`);
        const { data } = await firstValueFrom(
          this.httpService.get(this.apiUrl, {
            params: {
              __call: 'song.getDetails',
              cc: 'in',
              _marker: '0',
              _format: 'json',
              pids: id,
            },
            headers: this.headers,
          }),
        );

        if (data && data[id]) {
          rawSong = data[id];
        } else if (Array.isArray(data?.songs) && data.songs[0]) {
          rawSong = data.songs[0];
        }
      }

      if (!rawSong?.encrypted_media_url) {
        this.logger.warn(`Could not find encrypted_media_url for JioSaavn ID: ${id}`);
        return null;
      }

      // Generate direct authenticated 320kbps stream URL from JioSaavn CDN
      this.logger.log(`Generating JioSaavn 320kbps stream token for: ${rawSong.song || id}`);
      const body = new URLSearchParams({
        __call: 'song.generateAuthToken',
        _format: 'json',
        bitrate: '320',
        url: rawSong.encrypted_media_url,
      }).toString();

      const tokenRes = await firstValueFrom(
        this.httpService.post(this.apiUrl, body, {
          headers: {
            ...this.headers,
            'Content-Type': 'application/x-www-form-urlencoded',
          },
        }),
      );

      const authUrl = tokenRes?.data?.auth_url;
      if (authUrl && typeof authUrl === 'string' && authUrl.startsWith('http')) {
        // Cache stream URL for 2 hours (JioSaavn auth token expiration is typically 4 hours)
        await this.cacheManager.set(streamCacheKey, authUrl, 7200000);
        return authUrl;
      }

      // Fallback: If 320kbps fails, try 160kbps
      const fallbackBody = new URLSearchParams({
        __call: 'song.generateAuthToken',
        _format: 'json',
        bitrate: '160',
        url: rawSong.encrypted_media_url,
      }).toString();

      const fallbackRes = await firstValueFrom(
        this.httpService.post(this.apiUrl, fallbackBody, {
          headers: {
            ...this.headers,
            'Content-Type': 'application/x-www-form-urlencoded',
          },
        }),
      );

      const fallbackUrl = fallbackRes?.data?.auth_url;
      if (fallbackUrl && typeof fallbackUrl === 'string' && fallbackUrl.startsWith('http')) {
        await this.cacheManager.set(streamCacheKey, fallbackUrl, 7200000);
        return fallbackUrl;
      }

      return null;
    } catch (err: any) {
      this.logger.error(`Failed to resolve JioSaavn stream URL for ${id}: ${err.message}`);
      return null;
    }
  }

  /**
   * Immediate Auto-Fallback: Query JioSaavn by track title and artist when YouTube 429 or rate limits
   */
  async resolveFallbackStream(
    title: string,
    artist?: string,
  ): Promise<{ track: NormalizedTrack; streamUrl: string } | null> {
    const cleanKey = `jiosaavn:fallback:${title.toLowerCase().trim()}:${(artist || '').toLowerCase().trim()}`;
    const cached = await this.cacheManager.get<{ track: NormalizedTrack; streamUrl: string }>(cleanKey);
    if (cached) {
      this.logger.log(`[JioSaavn Auto-Fallback] Cache hit for "${title} - ${artist}"`);
      return cached;
    }

    const query = artist ? `${title} ${artist}` : title;
    this.logger.warn(
      `[JioSaavn Auto-Fallback] Attempting fallback for YouTube 429: "${query}"`,
    );

    const tracks = await this.searchTracks(query, 5);
    if (!tracks || tracks.length === 0) {
      // Try with title only
      if (artist) {
        const titleOnlyTracks = await this.searchTracks(title, 3);
        if (titleOnlyTracks.length > 0) {
          const streamUrl = await this.getStreamUrl(titleOnlyTracks[0].providerTrackId);
          if (streamUrl) {
            const result = { track: titleOnlyTracks[0], streamUrl };
            await this.cacheManager.set(cleanKey, result, 86400000); // 24 hours
            return result;
          }
        }
      }
      return null;
    }

    // Try resolving stream for the best candidate
    for (const track of tracks) {
      const streamUrl = await this.getStreamUrl(track.providerTrackId);
      if (streamUrl) {
        this.logger.log(
          `[JioSaavn Auto-Fallback] Successfully resolved fallback stream for "${track.title}" (${track.providerTrackId})`,
        );
        const result = { track, streamUrl };
        await this.cacheManager.set(cleanKey, result, 86400000); // 24 hours
        return result;
      }
    }

    return null;
  }

  async getTrack(id: string): Promise<NormalizedTrack | null> {
    const cacheKey = `jiosaavn:track:${id}`;
    const cached = await this.cacheManager.get<NormalizedTrack>(cacheKey);
    if (cached) return cached;

    try {
      const rawSong = await this.cacheManager.get<JioSaavnSong>(`jiosaavn:raw:${id}`);
      if (rawSong) {
        const track: NormalizedTrack = {
          provider: 'jiosaavn',
          providerTrackId: rawSong.id,
          title: this.cleanText(rawSong.song),
          artist: this.cleanText(
            rawSong.primary_artists || rawSong.singers || rawSong.music || 'Unknown Artist',
          ),
          album: this.cleanText(rawSong.album || ''),
          albumArt: rawSong.image ? rawSong.image.replace(/-\d+x\d+\./, '-500x500.') : '',
          duration: rawSong.duration ? parseInt(String(rawSong.duration), 10) : 0,
          explicit: rawSong.explicit_content === '1',
          isStreamable: true,
          audioUrl: `/api/music/proxy/jiosaavn/${rawSong.id}`,
        };
        await this.cacheManager.set(cacheKey, track, 86400000);
        return track;
      }

      // If not in cache, search by id
      const { data } = await firstValueFrom(
        this.httpService.get(this.apiUrl, {
          params: {
            __call: 'song.getDetails',
            cc: 'in',
            _marker: '0',
            _format: 'json',
            pids: id,
          },
          headers: this.headers,
        }),
      );

      const song = data?.[id] || data?.songs?.[0];
      if (!song) return null;

      const track: NormalizedTrack = {
        provider: 'jiosaavn',
        providerTrackId: song.id,
        title: this.cleanText(song.song),
        artist: this.cleanText(
          song.primary_artists || song.singers || song.music || 'Unknown Artist',
        ),
        album: this.cleanText(song.album || ''),
        albumArt: song.image ? song.image.replace(/-\d+x\d+\./, '-500x500.') : '',
        duration: song.duration ? parseInt(String(song.duration), 10) : 0,
        explicit: song.explicit_content === '1',
        isStreamable: true,
        audioUrl: `/api/music/proxy/jiosaavn/${song.id}`,
      };

      await this.cacheManager.set(cacheKey, track, 86400000);
      return track;
    } catch (err: any) {
      this.logger.error(`JioSaavn getTrack failed for ${id}: ${err.message}`);
      return null;
    }
  }

  async getAlbum(id: string): Promise<any> {
    try {
      const { data } = await firstValueFrom(
        this.httpService.get(this.apiUrl, {
          params: {
            __call: 'content.getAlbumDetails',
            _format: 'json',
            albumid: id,
          },
          headers: this.headers,
        }),
      );
      return data || null;
    } catch {
      return null;
    }
  }

  async getArtist(id: string): Promise<any> {
    try {
      const { data } = await firstValueFrom(
        this.httpService.get(this.apiUrl, {
          params: {
            __call: 'artist.getArtistPageDetails',
            _format: 'json',
            artistId: id,
          },
          headers: this.headers,
        }),
      );
      return data || null;
    } catch {
      return null;
    }
  }

  async getArtwork(id: string): Promise<string | null> {
    const track = await this.getTrack(id);
    return track?.albumArt || null;
  }

  getCapabilities() {
    return {
      canSearch: true,
      canStream: true,
      hasLyrics: true,
      isAutoFallback: true,
    };
  }
}
