import {
  Injectable,
  Logger,
  Inject,
  BadRequestException,
} from '@nestjs/common';
import { CACHE_MANAGER } from '@nestjs/cache-manager';
import type { Cache } from 'cache-manager';
import { AudiusService } from '../providers/audius/audius.service';
import { JamendoService } from '../providers/jamendo/jamendo.service';
import { YoutubeService } from '../providers/youtube/youtube.service';
import { LrclibService } from '../providers/lrclib/lrclib.service';
import { ItunesService } from '../providers/itunes/itunes.service';
import { JioSaavnService } from '../providers/jiosaavn/jiosaavn.service';
import { ArchiveService } from '../providers/archive/archive.service';
import { HistoryService } from '../history/history.service';
import { NormalizedTrack } from '../providers/interfaces/normalized-track.interface';

@Injectable()
export class MusicService {
  private readonly logger = new Logger(MusicService.name);

  constructor(
    @Inject(CACHE_MANAGER) private cacheManager: Cache,
    private audiusService: AudiusService,
    private jamendoService: JamendoService,
    private youtubeService: YoutubeService,
    private lrclibService: LrclibService,
    private itunesService: ItunesService,
    private jiosaavnService: JioSaavnService,
    private archiveService: ArchiveService,
    private historyService: HistoryService,
  ) {}

  async searchTracks(query: string): Promise<NormalizedTrack[]> {
    const cleanQuery = query.toLowerCase().trim();
    const cacheKey = `search:tracks:${cleanQuery}`;
    const cachedResults =
      await this.cacheManager.get<NormalizedTrack[]>(cacheKey);

    if (cachedResults) {
      this.logger.log(`Cache hit for query: ${query}`);
      return cachedResults;
    }

    this.logger.log(
      `Cache miss for query: ${query}. Fetching from providers...`,
    );

    // Primary: YouTube
    let tracks: NormalizedTrack[] = [];
    try {
      tracks = await this.youtubeService.searchTracks(query);
    } catch (err: any) {
      this.logger.warn(`YouTube search failed or rate-limited: ${err.message}`);
    }

    // Auto-Fallback to JioSaavn if YouTube returned empty or failed
    if (!tracks || tracks.length === 0) {
      this.logger.log(
        `[Auto-Fallback] Querying JioSaavn for tracks matching: "${query}"`,
      );
      try {
        const saavnTracks = await this.jiosaavnService.searchTracks(query, 10);
        if (saavnTracks && saavnTracks.length > 0) {
          tracks = saavnTracks;
        }
      } catch (e: any) {
        this.logger.error(`JioSaavn fallback search error: ${e.message}`);
      }
    }

    // If query is for live concert, soundboard, or vintage recording, supplement with Internet Archive
    if (
      cleanQuery.includes('live') ||
      cleanQuery.includes('concert') ||
      cleanQuery.includes('soundboard') ||
      cleanQuery.includes('orchestra') ||
      cleanQuery.includes('symphony') ||
      cleanQuery.includes('78rpm')
    ) {
      try {
        const archiveTracks = await this.archiveService.searchTracks(query, 5);
        if (archiveTracks.length > 0) {
          tracks = [...tracks, ...archiveTracks];
        }
      } catch {}
    }

    // Filter out tracks that cannot be streamed
    const streamableTracks = tracks.filter(
      (track) => track.isStreamable && track.audioUrl,
    );

    // Cache the results for 1 hour
    await this.cacheManager.set(cacheKey, streamableTracks);

    return streamableTracks;
  }

  async getYoutubeStreamInfo(id: string) {
    return this.youtubeService.getRawStreamInfo(id);
  }

  getProviderService(provider: string) {
    if (provider === 'audius') return this.audiusService;
    if (provider === 'jamendo') return this.jamendoService;
    if (provider === 'youtube') return this.youtubeService;
    if (provider === 'itunes') return this.itunesService;
    if (provider === 'jiosaavn') return this.jiosaavnService;
    if (provider === 'archive') return this.archiveService;
    throw new BadRequestException(`Unsupported provider: ${provider}`);
  }

  async searchItunes(query: string, limit = 15) {
    return this.itunesService.searchTracks(query, limit);
  }

  async getItunesArtwork(title: string, artist?: string) {
    return this.itunesService.getHighResArtwork(title, artist);
  }

  async searchJioSaavn(query: string, limit = 15) {
    return this.jiosaavnService.searchTracks(query, limit);
  }

  async getJioSaavnStream(id: string) {
    return this.jiosaavnService.getStreamUrl(id);
  }

  async searchArchive(query: string, limit = 15) {
    return this.archiveService.searchTracks(query, limit);
  }

  async getArchiveStream(id: string) {
    return this.archiveService.getStreamUrl(id);
  }

  /**
   * Immediate auto-fallback resolver: when YouTube throws 429 or rate limit,
   * resolve the song via JioSaavn public endpoints (or Archive for live/classic)
   */
  async resolveFallbackStream(
    title: string,
    artist?: string,
  ): Promise<{ track: NormalizedTrack; streamUrl: string; source: string } | null> {
    // 1. Try JioSaavn 320kbps CDN
    try {
      const saavnResult = await this.jiosaavnService.resolveFallbackStream(
        title,
        artist,
      );
      if (saavnResult?.streamUrl) {
        return { ...saavnResult, source: 'jiosaavn' };
      }
    } catch (e: any) {
      this.logger.warn(`JioSaavn fallback resolution failed: ${e.message}`);
    }

    // 2. Try Internet Archive if classic / live query
    const lower = `${title} ${artist || ''}`.toLowerCase();
    if (
      lower.includes('live') ||
      lower.includes('concert') ||
      lower.includes('symphony') ||
      lower.includes('orchestra')
    ) {
      try {
        const archiveTracks = await this.archiveService.searchTracks(
          `${title} ${artist || ''}`,
          3,
        );
        if (archiveTracks.length > 0) {
          const streamUrl = await this.archiveService.getStreamUrl(
            archiveTracks[0].providerTrackId,
          );
          if (streamUrl) {
            return {
              track: archiveTracks[0],
              streamUrl,
              source: 'archive',
            };
          }
        }
      } catch (e: any) {
        this.logger.warn(`Archive fallback resolution failed: ${e.message}`);
      }
    }

    return null;
  }

  async getTrack(provider: string, id: string): Promise<NormalizedTrack> {
    const service = this.getProviderService(provider);
    const track = await service.getTrack(id);
    if (!track) throw new BadRequestException('Track not found');
    return track;
  }

  async getStreamUrl(
    provider: string,
    id: string,
    userId: string,
  ): Promise<string> {
    const track = await this.getTrack(provider, id);
    const url = await this.getProviderService(provider).getStreamUrl(id);
    if (!url) throw new BadRequestException('Stream URL not found');

    return url;
  }

  async getLyrics(trackName: string, artistName: string, duration?: number) {
    return this.lrclibService.searchLyrics(
      trackName,
      artistName,
      undefined,
      duration,
    );
  }

  async getArtist(id: string) {
    const cacheKey = `artist:${id.toLowerCase().trim()}`;
    const cached = await this.cacheManager.get(cacheKey);
    if (cached) {
      this.logger.log(`Cache hit for artist: ${id}`);
      return cached;
    }

    const { getArtistDetails } = await import('../scraper/youtubeScraper.js');
    const details = await getArtistDetails(id);
    if (!details)
      throw new BadRequestException(`Artist not found for id: ${id}`);

    // Cache for 1 hour
    await this.cacheManager.set(cacheKey, details, 3600000);
    return details;
  }

  async getAlbum(id: string) {
    const cacheKey = `album:${id.trim()}`;
    const cached = await this.cacheManager.get(cacheKey);
    if (cached) {
      this.logger.log(`Cache hit for album: ${id}`);
      return cached;
    }

    const { getAlbumDetails } = await import('../scraper/youtubeScraper.js');
    const details = await getAlbumDetails(id);
    if (!details)
      throw new BadRequestException(`Album not found for id: ${id}`);

    // Cache for 1 hour
    await this.cacheManager.set(cacheKey, details, 3600000);
    return details;
  }

  async searchCategorized(
    query: string,
    type: 'all' | 'song' | 'album' | 'artist' | 'playlist' = 'all',
  ) {
    const cacheKey = `search:${type}:${query.toLowerCase().trim()}`;
    const cached = await this.cacheManager.get(cacheKey);
    if (cached) {
      this.logger.log(`Cache hit for categorized search (${type}): ${query}`);
      return cached;
    }

    const { searchCategorized: ytSearch } =
      await import('../scraper/youtubeScraper.js');
    const results = await ytSearch(query, type);

    // Cache for 30 minutes
    await this.cacheManager.set(cacheKey, results, 1800000);
    return results;
  }
}
