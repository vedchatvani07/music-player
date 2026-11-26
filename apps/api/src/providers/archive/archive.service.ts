import { Injectable, Logger, Inject } from '@nestjs/common';
import { HttpService } from '@nestjs/axios';
import { CACHE_MANAGER } from '@nestjs/cache-manager';
import type { Cache } from 'cache-manager';
import { firstValueFrom } from 'rxjs';
import { MusicProvider } from '../interfaces/music-provider.interface';
import { NormalizedTrack } from '../interfaces/normalized-track.interface';

export interface ArchiveFile {
  name: string;
  source?: string;
  format?: string;
  title?: string;
  creator?: string;
  album?: string;
  track?: string;
  length?: string | number;
  size?: string | number;
}

export interface ArchiveMetadata {
  identifier: string;
  server?: string;
  dir?: string;
  metadata?: {
    identifier?: string;
    title?: string;
    creator?: string;
    date?: string;
    year?: string;
    description?: string;
    collection?: string[];
  };
  files?: ArchiveFile[];
}

@Injectable()
export class ArchiveService implements MusicProvider {
  private readonly logger = new Logger(ArchiveService.name);
  private readonly baseUrl = 'https://archive.org';
  private readonly headers = {
    'User-Agent':
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36',
    Accept: 'application/json, text/plain, */*',
  };

  constructor(
    private readonly httpService: HttpService,
    @Inject(CACHE_MANAGER) private readonly cacheManager: Cache,
  ) {}

  /**
   * Helper to parse MM:SS or seconds into integer seconds
   */
  private parseDuration(length?: string | number): number {
    if (!length) return 0;
    if (typeof length === 'number') return Math.round(length);
    if (length.includes(':')) {
      const parts = length.split(':').map((p) => parseFloat(p));
      if (parts.length === 2) return Math.round(parts[0] * 60 + parts[1]);
      if (parts.length === 3)
        return Math.round(parts[0] * 3600 + parts[1] * 60 + parts[2]);
    }
    const parsed = parseFloat(length);
    return isNaN(parsed) ? 0 : Math.round(parsed);
  }

  /**
   * Search Internet Archive for classic, vintage vinyl, and live concert recordings
   */
  async searchTracks(query: string, limit = 15): Promise<NormalizedTrack[]> {
    const cleanQuery = query.toLowerCase().trim();
    const cacheKey = `archive:search:${cleanQuery}:${limit}`;
    const cached = await this.cacheManager.get<NormalizedTrack[]>(cacheKey);
    if (cached) return cached;

    try {
      this.logger.log(`Searching Internet Archive for: "${query}"`);
      // Target audio items, live music archive soundboards, 78rpm records, and concerts
      const searchParam = `(${encodeURIComponent(query)}) AND mediatype:(audio)`;
      const url = `${this.baseUrl}/advancedsearch.php?q=${searchParam}&fl[]=identifier,title,creator,year,duration,description&sort[]=downloads+desc&rows=${limit}&page=1&output=json`;

      const { data } = await firstValueFrom(
        this.httpService.get(url, { headers: this.headers }),
      );

      const docs = data?.response?.docs || [];
      if (!Array.isArray(docs) || docs.length === 0) {
        return [];
      }

      const tracks: NormalizedTrack[] = docs.map((doc: any) => {
        const id = doc.identifier;
        const title = doc.title || id;
        const artist = doc.creator || 'Internet Archive / Live';
        const album = doc.description
          ? doc.description.replace(/<[^>]*>/g, '').slice(0, 60)
          : 'Live Archive Soundboard';
        const duration = this.parseDuration(doc.duration);
        const albumArt = `${this.baseUrl}/services/img/${id}`;

        return {
          provider: 'archive',
          providerTrackId: id,
          title,
          artist,
          album,
          albumArt,
          duration,
          explicit: false,
          isStreamable: true,
          audioUrl: `/api/music/proxy/archive/${id}`,
        };
      });

      await this.cacheManager.set(cacheKey, tracks, 3600000); // 1 hour cache
      return tracks;
    } catch (err: any) {
      this.logger.error(`Archive search failed for "${query}": ${err.message}`);
      return [];
    }
  }

  /**
   * Retrieves full archive item metadata and file inventory
   */
  async getMetadata(identifier: string): Promise<ArchiveMetadata | null> {
    const cacheKey = `archive:meta:${identifier}`;
    const cached = await this.cacheManager.get<ArchiveMetadata>(cacheKey);
    if (cached) return cached;

    try {
      const url = `${this.baseUrl}/metadata/${identifier}`;
      const { data } = await firstValueFrom(
        this.httpService.get<ArchiveMetadata>(url, { headers: this.headers }),
      );
      if (data && data.files) {
        await this.cacheManager.set(cacheKey, data, 86400000); // 24 hours
        return data;
      }
      return null;
    } catch (err: any) {
      this.logger.error(`Archive metadata lookup failed for ${identifier}: ${err.message}`);
      return null;
    }
  }

  /**
   * Resolves a direct MP3 / FLAC stream URL for an archive.org item identifier
   */
  async getStreamUrl(id: string): Promise<string | null> {
    const streamCacheKey = `archive:stream:${id}`;
    const cached = await this.cacheManager.get<string>(streamCacheKey);
    if (cached) return cached;

    try {
      const meta = await this.getMetadata(id);
      if (!meta || !meta.files || meta.files.length === 0) {
        return null;
      }

      // 1. Look for VBR MP3 or MP3
      const mp3Files = meta.files.filter(
        (f) =>
          f.name &&
          (f.format === 'VBR MP3' ||
            f.format === 'MP3' ||
            f.name.toLowerCase().endsWith('.mp3')),
      );

      // 2. Fallback to FLAC / OGG if no MP3
      const audioFiles =
        mp3Files.length > 0
          ? mp3Files
          : meta.files.filter(
              (f) =>
                f.name &&
                (f.format === 'Flac' ||
                  f.format === 'Ogg Vorbis' ||
                  f.name.toLowerCase().endsWith('.flac') ||
                  f.name.toLowerCase().endsWith('.ogg')),
            );

      if (audioFiles.length === 0) {
        this.logger.warn(`No playable audio files found in archive item: ${id}`);
        return null;
      }

      // Pick the primary or first track file
      const selectedFile = audioFiles[0];
      const encodedFilename = encodeURIComponent(selectedFile.name).replace(
        /%2F/g,
        '/',
      );
      const directUrl = `${this.baseUrl}/download/${id}/${encodedFilename}`;

      this.logger.log(`Resolved Internet Archive stream URL: ${directUrl}`);
      await this.cacheManager.set(streamCacheKey, directUrl, 86400000);
      return directUrl;
    } catch (err: any) {
      this.logger.error(`Failed to resolve archive stream for ${id}: ${err.message}`);
      return null;
    }
  }

  async getTrack(id: string): Promise<NormalizedTrack | null> {
    const cacheKey = `archive:track:${id}`;
    const cached = await this.cacheManager.get<NormalizedTrack>(cacheKey);
    if (cached) return cached;

    try {
      const meta = await this.getMetadata(id);
      if (!meta) return null;

      const title = meta.metadata?.title || id;
      const artist = meta.metadata?.creator || 'Internet Archive Live Recording';
      const album = meta.metadata?.description
        ? meta.metadata.description.replace(/<[^>]*>/g, '').slice(0, 60)
        : 'Live Concert Soundboard';

      // Find first audio file for duration
      let duration = 0;
      const firstAudio = meta.files?.find(
        (f) =>
          f.name &&
          (f.name.endsWith('.mp3') ||
            f.name.endsWith('.flac') ||
            f.format === 'VBR MP3' ||
            f.format === 'MP3'),
      );
      if (firstAudio?.length) {
        duration = this.parseDuration(firstAudio.length);
      }

      const track: NormalizedTrack = {
        provider: 'archive',
        providerTrackId: id,
        title,
        artist,
        album,
        albumArt: `${this.baseUrl}/services/img/${id}`,
        duration,
        explicit: false,
        isStreamable: true,
        audioUrl: `/api/music/proxy/archive/${id}`,
      };

      await this.cacheManager.set(cacheKey, track, 86400000);
      return track;
    } catch (err: any) {
      this.logger.error(`Archive getTrack failed for ${id}: ${err.message}`);
      return null;
    }
  }

  async getAlbum(id: string): Promise<any> {
    const meta = await this.getMetadata(id);
    if (!meta) return null;

    const audioFiles = (meta.files || []).filter(
      (f) =>
        f.name &&
        (f.name.endsWith('.mp3') ||
          f.name.endsWith('.flac') ||
          f.format === 'VBR MP3' ||
          f.format === 'MP3'),
    );

    return {
      id,
      title: meta.metadata?.title || id,
      artist: meta.metadata?.creator || 'Internet Archive',
      year: meta.metadata?.year || meta.metadata?.date,
      tracks: audioFiles.map((f, idx) => ({
        trackNumber: idx + 1,
        title: f.title || f.name.replace(/\.[^/.]+$/, ''),
        duration: this.parseDuration(f.length),
        streamUrl: `${this.baseUrl}/download/${id}/${encodeURIComponent(f.name)}`,
      })),
    };
  }

  async getArtist(id: string): Promise<any> {
    return null;
  }

  async getArtwork(id: string): Promise<string | null> {
    return `${this.baseUrl}/services/img/${id}`;
  }

  getCapabilities() {
    return {
      canSearch: true,
      canStream: true,
      hasLyrics: false,
      isConcertArchive: true,
    };
  }
}
