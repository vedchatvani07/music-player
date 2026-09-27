import { Injectable, Logger, Inject } from '@nestjs/common';
import { HttpService } from '@nestjs/axios';
import { CACHE_MANAGER } from '@nestjs/cache-manager';
import type { Cache } from 'cache-manager';
import { firstValueFrom } from 'rxjs';
import { MusicProvider } from '../interfaces/music-provider.interface';
import { NormalizedTrack } from '../interfaces/normalized-track.interface';

@Injectable()
export class ItunesService implements MusicProvider {
  private readonly logger = new Logger(ItunesService.name);
  private readonly baseUrl = 'https://itunes.apple.com';

  constructor(
    private readonly httpService: HttpService,
    @Inject(CACHE_MANAGER) private readonly cacheManager: Cache,
  ) {}

  /**
   * Search iTunes store for songs and returns normalized tracks with pristine 1200x1200 artwork
   */
  async searchTracks(query: string, limit = 15): Promise<NormalizedTrack[]> {
    const cacheKey = `itunes:search:${query.toLowerCase().trim()}:${limit}`;
    const cached = await this.cacheManager.get<NormalizedTrack[]>(cacheKey);
    if (cached) return cached;

    try {
      this.logger.log(`Searching iTunes for: ${query}`);
      const { data } = await firstValueFrom(
        this.httpService.get(`${this.baseUrl}/search`, {
          params: {
            term: query,
            entity: 'song',
            limit,
          },
        }),
      );

      if (!data?.results || !Array.isArray(data.results)) {
        return [];
      }

      const tracks: NormalizedTrack[] = data.results.map((item: any) => {
        // Upgrade 100x100 thumbnail to ultra-high-definition 1200x1200bb artwork
        const highResArt = item.artworkUrl100
          ? item.artworkUrl100.replace('100x100bb', '1200x1200bb')
          : '';

        return {
          provider: 'itunes',
          providerTrackId: String(item.trackId),
          title: item.trackName,
          artist: item.artistName,
          album: item.collectionName,
          albumArt: highResArt,
          duration: Math.round((item.trackTimeMillis || 0) / 1000),
          explicit: item.trackExplicitness === 'explicit',
          isStreamable: !!item.previewUrl,
          audioUrl: item.previewUrl || `/api/music/proxy/youtube/${item.trackId}`,
        };
      });

      await this.cacheManager.set(cacheKey, tracks, 3600000); // 1 hour cache
      return tracks;
    } catch (err: any) {
      this.logger.error(`iTunes search failed for "${query}": ${err.message}`);
      return [];
    }
  }

  /**
   * Resolves ultra-high-resolution 1200x1200 album artwork for any song/artist pair
   */
  async getHighResArtwork(title: string, artist?: string): Promise<string | null> {
    const term = artist ? `${title} ${artist}` : title;
    const cacheKey = `itunes:art:${term.toLowerCase().trim()}`;
    const cached = await this.cacheManager.get<string>(cacheKey);
    if (cached) return cached;

    try {
      const results = await this.searchTracks(term, 3);
      if (results.length > 0 && results[0].albumArt) {
        const art = results[0].albumArt;
        await this.cacheManager.set(cacheKey, art, 86400000); // 24 hour cache
        return art;
      }
      return null;
    } catch (err: any) {
      this.logger.warn(`Could not resolve iTunes high-res artwork for ${term}: ${err.message}`);
      return null;
    }
  }

  async getTrack(id: string): Promise<NormalizedTrack | null> {
    const cacheKey = `itunes:track:${id}`;
    const cached = await this.cacheManager.get<NormalizedTrack>(cacheKey);
    if (cached) return cached;

    try {
      const { data } = await firstValueFrom(
        this.httpService.get(`${this.baseUrl}/lookup`, {
          params: { id, entity: 'song' },
        }),
      );

      const item = data?.results?.[0];
      if (!item) return null;

      const track: NormalizedTrack = {
        provider: 'itunes',
        providerTrackId: String(item.trackId),
        title: item.trackName,
        artist: item.artistName,
        album: item.collectionName,
        albumArt: item.artworkUrl100
          ? item.artworkUrl100.replace('100x100bb', '1200x1200bb')
          : '',
        duration: Math.round((item.trackTimeMillis || 0) / 1000),
        explicit: item.trackExplicitness === 'explicit',
        isStreamable: !!item.previewUrl,
        audioUrl: item.previewUrl || '',
      };

      await this.cacheManager.set(cacheKey, track, 86400000);
      return track;
    } catch (err: any) {
      this.logger.error(`iTunes lookup failed for ${id}: ${err.message}`);
      return null;
    }
  }

  async getStreamUrl(id: string): Promise<string | null> {
    const track = await this.getTrack(id);
    return track?.audioUrl || null;
  }

  async getAlbum(id: string): Promise<any> {
    try {
      const { data } = await firstValueFrom(
        this.httpService.get(`${this.baseUrl}/lookup`, {
          params: { id, entity: 'song' },
        }),
      );
      return data?.results || null;
    } catch (err: any) {
      return null;
    }
  }

  async getArtist(id: string): Promise<any> {
    try {
      const { data } = await firstValueFrom(
        this.httpService.get(`${this.baseUrl}/lookup`, {
          params: { id, entity: 'album' },
        }),
      );
      return data?.results || null;
    } catch (err: any) {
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
      hasLyrics: false,
    };
  }
}
