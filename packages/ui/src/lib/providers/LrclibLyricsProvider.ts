import { LyricsPayload, LyricLine } from '../../types/lyrics';

/**
 * LrclibLyricsProvider
 * Decentralized, Zero-API-Key Synchronized Lyrics Engine
 * Direct integration with LRCLIB (https://lrclib.net) with instant client-side LRC parsing.
 */
export class LrclibLyricsProvider {
  private static cache = new Map<string, LyricsPayload>();

  /**
   * Parses standard .lrc format strings into LyricLine objects with start and end timestamps
   */
  public static parseLrc(lrcText: string): LyricLine[] {
    if (!lrcText) return [];
    const lines = lrcText.split('\n');
    const raw: Array<{ start: number; text: string }> = [];

    // Format: [mm:ss.xx] or [mm:ss.xxx]
    const regex = /\[(\d{2}):(\d{2})\.(\d{2,3})\](.*)/;

    for (const line of lines) {
      const match = line.match(regex);
      if (match) {
        const minutes = parseInt(match[1], 10);
        const seconds = parseInt(match[2], 10);
        const msStr = match[3];
        const ms = msStr.length === 2 ? parseInt(msStr, 10) * 10 : parseInt(msStr, 10);
        const totalSeconds = minutes * 60 + seconds + ms / 1000;
        const text = match[4].trim();

        if (text) {
          raw.push({
            start: totalSeconds,
            text,
          });
        }
      }
    }

    raw.sort((a, b) => a.start - b.start);

    // Compute end timestamps from the start of subsequent lines
    return raw.map((item, idx) => {
      const next = raw[idx + 1];
      const end = next ? next.start : item.start + 5.0;
      return {
        text: item.text,
        start: item.start,
        end,
      };
    });
  }

  /**
   * Cleans title and artist for maximum LRCLIB matching accuracy
   */
  private static sanitize(text: string): string {
    return text
      .replace(/\(.*?\)|\[.*?\]|official|music|video|audio|lyrics?|ft\.|feat\./gi, '')
      .trim();
  }

  /**
   * Fetches synchronized or plain lyrics from LRCLIB directly from the user's client
   */
  public static async getLyrics(
    title: string,
    artist?: string,
    duration?: number
  ): Promise<LyricsPayload | null> {
    if (!title) return null;

    const cleanTitle = this.sanitize(title);
    const cleanArtist = artist ? this.sanitize(artist) : '';
    const cacheKey = `${cleanTitle}_${cleanArtist}_${Math.floor(duration || 0)}`.toLowerCase();

    if (this.cache.has(cacheKey)) {
      return this.cache.get(cacheKey)!;
    }

    // 1. Direct LRCLIB /api/get (Exact Match)
    try {
      let getUrl = `https://lrclib.net/api/get?track_name=${encodeURIComponent(cleanTitle)}`;
      if (cleanArtist) getUrl += `&artist_name=${encodeURIComponent(cleanArtist)}`;
      if (duration && duration > 0) getUrl += `&duration=${Math.floor(duration)}`;

      const res = await fetch(getUrl, { signal: AbortSignal.timeout(4000) });
      if (res.ok) {
        const item = await res.json();
        if (item.syncedLyrics) {
          const parsedLines = this.parseLrc(item.syncedLyrics);
          const payload: LyricsPayload = {
            trackId: title,
            isLineSynced: true,
            isWordSynced: false,
            lyrics: parsedLines,
          };
          this.cache.set(cacheKey, payload);
          return payload;
        } else if (item.plainLyrics) {
          const plainLines: LyricLine[] = item.plainLyrics
            .split('\n')
            .filter((l: string) => l.trim().length > 0)
            .map((line: string, i: number) => ({
              text: line.trim(),
              start: i * 4,
              end: (i + 1) * 4,
            }));
          const payload: LyricsPayload = {
            trackId: title,
            isLineSynced: false,
            isWordSynced: false,
            lyrics: plainLines,
          };
          this.cache.set(cacheKey, payload);
          return payload;
        }
      }
    } catch {
      // Exact match failed or timed out, attempt fuzzy search
    }

    // 2. Direct LRCLIB /api/search (Fuzzy Match)
    try {
      const query = cleanArtist ? `${cleanTitle} ${cleanArtist}` : cleanTitle;
      const searchUrl = `https://lrclib.net/api/search?q=${encodeURIComponent(query)}`;
      const res = await fetch(searchUrl, { signal: AbortSignal.timeout(4000) });
      if (res.ok) {
        const results = await res.json();
        if (Array.isArray(results) && results.length > 0) {
          const best = results.find((r) => r.syncedLyrics) || results[0];
          if (best?.syncedLyrics) {
            const parsedLines = this.parseLrc(best.syncedLyrics);
            const payload: LyricsPayload = {
              trackId: title,
              isLineSynced: true,
              isWordSynced: false,
              lyrics: parsedLines,
            };
            this.cache.set(cacheKey, payload);
            return payload;
          } else if (best?.plainLyrics) {
            const plainLines: LyricLine[] = best.plainLyrics
              .split('\n')
              .filter((l: string) => l.trim().length > 0)
              .map((line: string, i: number) => ({
                text: line.trim(),
                start: i * 4,
                end: (i + 1) * 4,
              }));
            const payload: LyricsPayload = {
              trackId: title,
              isLineSynced: false,
              isWordSynced: false,
              lyrics: plainLines,
            };
            this.cache.set(cacheKey, payload);
            return payload;
          }
        }
      }
    } catch {
      // LRCLIB fuzzy search failed
    }

    // 3. Secondary Fallback: Query NestJS Backend Multi-Provider Engine
    try {
      const backendUrl = `http://localhost:3001/music/lyrics?track=${encodeURIComponent(cleanTitle)}&artist=${encodeURIComponent(cleanArtist)}&duration=${Math.floor(duration || 0)}`;
      const res = await fetch(backendUrl, { signal: AbortSignal.timeout(3000) });
      if (res.ok) {
        const json = await res.json();
        const data = json.data;
        if (data?.syncedLyrics) {
          const parsedLines = this.parseLrc(data.syncedLyrics);
          const payload: LyricsPayload = {
            trackId: title,
            isLineSynced: true,
            isWordSynced: false,
            lyrics: parsedLines,
          };
          this.cache.set(cacheKey, payload);
          return payload;
        } else if (data?.plainLyrics) {
          const plainLines: LyricLine[] = data.plainLyrics
            .split('\n')
            .filter((l: string) => l.trim().length > 0)
            .map((line: string, i: number) => ({
              text: line.trim(),
              start: i * 4,
              end: (i + 1) * 4,
            }));
          const payload: LyricsPayload = {
            trackId: title,
            isLineSynced: false,
            isWordSynced: false,
            lyrics: plainLines,
          };
          this.cache.set(cacheKey, payload);
          return payload;
        }
      }
    } catch {
      // Backend fallback failed
    }

    return null;
  }
}
