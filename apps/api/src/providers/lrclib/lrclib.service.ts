import { Injectable, Logger } from '@nestjs/common';
import { ConfigService } from '@nestjs/config';
import { HttpService } from '@nestjs/axios';
import { firstValueFrom } from 'rxjs';

@Injectable()
export class LrclibService {
  private readonly logger = new Logger(LrclibService.name);
  private readonly baseUrl = 'https://lrclib.net/api';

  constructor(
    private configService: ConfigService,
    private httpService: HttpService,
  ) {}

  private cleanTitle(title: string): string {
    return (title || '')
      .replace(/\(.*?\)|\[.*?\]|official|music|video|audio|lyrics?|ft\.|feat\./gi, '')
      .trim();
  }

  async searchLyrics(
    trackName: string,
    artistName: string,
    albumName?: string,
    duration?: number,
  ): Promise<any> {
    const userAgent =
      this.configService.get<string>('LRCLIB_USER_AGENT') ||
      'LRCGET v0.2.0 (https://github.com/tranxuanthang/lrcget)';

    const cleanTrack = this.cleanTitle(trackName);
    const cleanArtist = this.cleanTitle(artistName || '');

    // 1. Exact match via LRCLIB /get
    try {
      const { data } = await firstValueFrom(
        this.httpService.get(`${this.baseUrl}/get`, {
          params: {
            track_name: cleanTrack,
            artist_name: cleanArtist,
            album_name: albumName,
            duration,
          },
          headers: {
            'Lrclib-Client': userAgent,
          },
          timeout: 3500,
        }),
      );
      if (data && (data.syncedLyrics || data.plainLyrics)) {
        return data;
      }
    } catch {
      // Proceed to fuzzy search
    }

    // 2. Fuzzy search via LRCLIB /search
    try {
      const query = cleanArtist ? `${cleanTrack} ${cleanArtist}` : cleanTrack;
      const { data } = await firstValueFrom(
        this.httpService.get(`${this.baseUrl}/search`, {
          params: { q: query },
          headers: { 'Lrclib-Client': userAgent },
          timeout: 4000,
        }),
      );
      if (Array.isArray(data) && data.length > 0) {
        const best = data.find((d: any) => d.syncedLyrics) || data[0];
        if (best && (best.syncedLyrics || best.plainLyrics)) {
          return best;
        }
      }
    } catch {
      // Proceed to secondary fallback
    }

    // 3. Secondary Fallback: NetEase Cloud Music Public Open API
    try {
      const query = cleanArtist ? `${cleanTrack} ${cleanArtist}` : cleanTrack;
      const searchRes = await firstValueFrom(
        this.httpService.get('https://music.xianqiao.wang/neteaseapiv2/search', {
          params: { keywords: query, type: 1, limit: 1 },
          timeout: 3500,
        }),
      );
      const songId = searchRes.data?.result?.songs?.[0]?.id;
      if (songId) {
        const lyricRes = await firstValueFrom(
          this.httpService.get('https://music.xianqiao.wang/neteaseapiv2/lyric', {
            params: { id: songId },
            timeout: 3000,
          }),
        );
        const lrc = lyricRes.data?.lrc?.lyric;
        if (lrc) {
          return {
            trackName: cleanTrack,
            artistName: cleanArtist,
            syncedLyrics: lrc,
            source: 'NetEase',
          };
        }
      }
    } catch {
      // Secondary fallback finished
    }

    return null;
  }
}
