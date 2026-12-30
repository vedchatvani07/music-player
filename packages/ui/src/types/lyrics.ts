export interface WordSyncedSyllable {
  text: string;
  start: number;
  end: number;
}

export interface WordSync {
  word: string;
  start: number;
  end: number;
  /** Per-syllable timings for glued TTML word groups (seconds). */
  syllables?: WordSyncedSyllable[];
}

export type LyricAlignment = 'left' | 'center' | 'right';

export interface LyricLine {
  text: string;
  start: number;
  end: number;
  words?: WordSync[];
  /** Stacked backing-vocal / response sub-lines rendered below the lead line. */
  bg?: string[];
  /** Duet alignment side for this line. */
  align?: LyricAlignment;
  /** Raw vocal agent identifier from TTML ttm:agent. */
  agent?: string;
}

export type LyricsAttributionSource =
  | 'embedded'
  | 'sidecar'
  | 'binilyrics'
  | 'lrcred'
  | 'lyricsplus'
  | 'unison'
  | 'lrclib'
  | 'simpmusic'
  | 'kugou'
  | 'youtube_music'
  | 'genius';

export interface LyricsPayload {
  trackId: string;
  isWordSynced: boolean;
  isLineSynced: boolean;
  lyrics: LyricLine[];
  source?: LyricsAttributionSource | string;
  submitter?: string;
  sourceUrl?: string;
  isInstrumental?: boolean;
  isDuet?: boolean;
}
