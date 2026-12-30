import React from 'react';
import type { SpiderManEra } from './styles/spiderManEasterEgg';

export type LyricStyleId =
  | 'ship'
  | 'visual'
  | 'codestyle'
  | 'codestyle_visual'
  | 'branches'
  | 'web'
  | 'constellation'
  | 'native'
  | 'split_flap'
  | 'redacted'
  | 'liquid_morph'
  | 'glass_lens'
  | 'gravity_drop'
  | 'starlight'
  | 'ink_water'
  | 'hyperspace';

export interface WordIconMatch {
  id: string;
  emoji: string;
  icon?: React.ComponentType<{ className?: string; style?: React.CSSProperties }>;
  accentColor: string;
}

export interface LyricWord {
  text: string;
  cleanText: string;
  startMs: number;
  endMs: number;
  isEmphatic: boolean;
  iconMatch: WordIconMatch | null;
  wordIndex: number;
  lineIndex: number;
  clusterIndex: number;
}

export interface LyricLine {
  id: string;
  text: string;
  startMs: number;
  endMs: number;
  words: LyricWord[];
  clusters: LyricWord[][];
  /** Stacked backing-vocal / response sub-lines for this line. */
  bg?: string[];
  /** Duet alignment side (left = lead vocalist 1, right = vocalist 2). */
  align?: 'left' | 'center' | 'right';
  /** Raw vocal agent id from TTML ttm:agent. */
  agent?: string;
}

export interface InstrumentalGap {
  /** Index of the line before the gap (-1 for an intro gap). */
  afterLineIndex: number;
  startMs: number;
  endMs: number;
  durationMs: number;
}

export interface LyricTimeline {
  mode: 'word_synced' | 'line_synced' | 'unsynced';
  lines: LyricLine[];
  plainLines: string[];
  rawLrc?: string;
}

export interface PlaybackSnapshot {
  activeLineIndex: number;
  activeClusterIndex: number;
  activeWordIndex: number;
  wordProgress: number; // 0..1
  lineProgress: number; // 0..1
  isInstrumental: boolean;
  gapProgress: number; // 0..1
  activeLine: LyricLine | null;
  activeWord: LyricWord | null;
  activeCluster: LyricWord[] | null;
}

export interface LyricStyleProps {
  timeline: LyricTimeline;
  currentTimeRef: React.MutableRefObject<number>;
  activeSnapshot: PlaybackSnapshot;
  onSeek?: (seconds: number) => void;
  showIcons?: boolean;
  className?: string;
  trackTitle?: string;
  trackArtist?: string;
  trackAlbum?: string;
  spiderManEra?: SpiderManEra | null;
}
