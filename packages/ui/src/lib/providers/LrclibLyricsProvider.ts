import { LyricsPayload, LyricLine } from '../../types/lyrics';
import { sharedLyricsWaterfall } from '../lyricsWaterfall';

export interface DesktopLyricsOptions {
  album?: string;
  isrc?: string;
  localPath?: string;
  offline?: boolean;
  signal?: AbortSignal;
  sourceUrlHint?: string;
}

/**
 * LrclibLyricsProvider
 * Desktop 8-tier lyrics waterfall facade:
 * Embedded/Sidecar -> BiniLyrics -> LrcRed -> LyricsPlus (6-mirror race) ->
 * Unison & LRCLIB -> KuGou -> YouTube Music -> Genius.
 */
export class LrclibLyricsProvider {
  /**
   * Parses standard .lrc format strings into LyricLine objects with start and end timestamps
   */
  public static parseLrc(lrcText: string): LyricLine[] {
    if (!lrcText) return [];
    const lines = lrcText.split('\n');
    const raw: Array<{ start: number; text: string }> = [];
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
        if (text) raw.push({ start: totalSeconds, text });
      }
    }

    raw.sort((a, b) => a.start - b.start);
    return raw.map((item, idx) => {
      const next = raw[idx + 1];
      return {
        text: item.text,
        start: item.start,
        end: next ? next.start : item.start + 5.0,
      };
    });
  }

  public static async getLyrics(
    title: string,
    artist?: string,
    duration?: number,
    videoId?: string,
    options?: DesktopLyricsOptions
  ): Promise<LyricsPayload | null> {
    if (!title) return null;
    return sharedLyricsWaterfall.fetchLyrics({
      title,
      artist,
      duration,
      videoId,
      album: options?.album,
      isrc: options?.isrc,
      localPath: options?.localPath,
      offline: options?.offline,
      signal: options?.signal,
      sourceUrlHint: options?.sourceUrlHint,
      trackId: videoId || options?.localPath || title,
    });
  }
}
