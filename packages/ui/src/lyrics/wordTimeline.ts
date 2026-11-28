import {
  LyricWord,
  LyricLine,
  LyricTimeline,
  PlaybackSnapshot,
} from './types';
import { matchWordIcon } from './wordIcons';

const STOP_WORDS = new Set([
  'the', 'a', 'an', 'in', 'on', 'of', 'to', 'and', 'or', 'is', 'are', 'am',
  'was', 'were', 'my', 'your', 'his', 'her', 'its', 'our', 'their', 'for',
  'with', 'at', 'by', 'from', 'up', 'down', 'out', 'it', 'that', 'this',
]);

/**
 * Strips punctuation and returns lowercase alphanumeric text
 */
export function cleanWord(raw: string): string {
  return raw
    .toLowerCase()
    .replace(/[^\p{L}\p{N}]/gu, '')
    .trim();
}

/**
 * Fast rule-based English syllable estimator
 */
export function syllableEstimate(word: string): number {
  const clean = cleanWord(word);
  if (!clean) return 1;
  if (clean.length <= 3) return 1;

  // Count vowel groups
  const matches = clean.match(/[aeiouy]{1,2}/g);
  let count = matches ? matches.length : 1;

  // Trailing 'e' deduction (silent e)
  if (clean.endsWith('e') && !clean.endsWith('le') && count > 1) {
    count--;
  }

  return Math.max(1, count);
}

/**
 * Splits a list of lyric words into balanced 3-to-6-word clusters
 */
function clusterWords(words: LyricWord[]): LyricWord[][] {
  if (words.length <= 7) {
    return [words];
  }

  const clusters: LyricWord[][] = [];
  let current: LyricWord[] = [];

  for (let i = 0; i < words.length; i++) {
    const word = words[i];
    current.push(word);

    const hasComma = word.text.includes(',') || word.text.includes(';') || word.text.includes('—');
    const hasPunctuation = word.text.includes('.') || word.text.includes('!') || word.text.includes('?');
    const remaining = words.length - (i + 1);

    // Natural split conditions
    const shouldSplitAtPunctuation = (hasComma || hasPunctuation) && current.length >= 3 && remaining >= 3;
    const shouldSplitAtMax = current.length >= 5 && remaining >= 3;
    const isAtEnd = i === words.length - 1;

    if (shouldSplitAtPunctuation || shouldSplitAtMax || isAtEnd) {
      if (remaining > 0 && remaining < 3) {
        // Don't leave a lonely 1 or 2 word cluster at the end — append remainder
        continue;
      }
      clusters.push(current);
      current = [];
    }
  }

  if (current.length > 0) {
    if (clusters.length > 0 && current.length <= 2) {
      clusters[clusters.length - 1].push(...current);
    } else {
      clusters.push(current);
    }
  }

  // Assign clusterIndex to each word
  clusters.forEach((cl, cIdx) => {
    cl.forEach((w) => {
      w.clusterIndex = cIdx;
    });
  });

  return clusters;
}

/**
 * Caps at max 2 emojis per cluster to ensure balanced, clean editorial visual layout
 */
function limitClusterEmojis(clusters: LyricWord[][]) {
  clusters.forEach((cluster) => {
    let emojiCount = 0;
    cluster.forEach((word) => {
      if (word.iconMatch) {
        emojiCount++;
        if (emojiCount > 2) {
          word.iconMatch = null;
        }
      }
    });
  });
}

/**
 * Deterministically marks exactly 1 emphatic punch word per cluster
 */
function assignClusterEmphasis(clusters: LyricWord[][]) {
  clusters.forEach((cluster) => {
    if (cluster.length === 0) return;

    // Filter candidate words excluding stop words and tiny words <= 3 chars
    let pool = cluster.filter((w) => !STOP_WORDS.has(w.cleanText) && w.cleanText.length >= 4);

    if (pool.length === 0) {
      pool = cluster.filter((w) => !STOP_WORDS.has(w.cleanText));
    }
    if (pool.length === 0) {
      pool = cluster;
    }

    // Pick word with highest punch weight (length + has icon + position score)
    let best = pool[0];
    let bestScore = -1;

    pool.forEach((w, idx) => {
      let score = w.cleanText.length;
      if (w.iconMatch) score += 6;
      if (idx === pool.length - 1) score += 2; // punch closing word
      if (score > bestScore) {
        bestScore = score;
        best = w;
      }
    });

    if (best) {
      best.isEmphatic = true;
    }
  });
}

interface NormalizedLine {
  text: string;
  startMs: number;
  endMs: number;
  words?: Array<{ word: string; startMs: number; endMs: number }>;
}

function parseTimestampToMs(str: string): number {
  const match = str.match(/(?:\[|<)?(\d{1,2}):(\d{2})(?:\.(\d{2,3}))?(?:\]|>)?/);
  if (!match) return 0;
  const mins = parseInt(match[1], 10);
  const secs = parseInt(match[2], 10);
  const frac = match[3] ? (match[3].length === 2 ? parseInt(match[3], 10) * 10 : parseInt(match[3], 10)) : 0;
  return mins * 60000 + secs * 1000 + frac;
}

function parseLrcString(lrc: string): { lines: NormalizedLine[]; mode: 'word_synced' | 'line_synced' | 'unsynced'; plainLines: string[] } {
  const rawLines = lrc.split('\n').map((l) => l.trim()).filter(Boolean);
  const parsed: NormalizedLine[] = [];
  const plain: string[] = [];
  let hasWordTags = false;

  const lineRegex = /\[(\d{1,2}):(\d{2})(?:\.(\d{2,3}))?\](.*)/;

  for (const raw of rawLines) {
    if (/^\[(ti|ar|al|by|offset|length):/i.test(raw)) continue;

    const match = raw.match(lineRegex);
    if (match) {
      const mins = parseInt(match[1], 10);
      const secs = parseInt(match[2], 10);
      const frac = match[3] ? (match[3].length === 2 ? parseInt(match[3], 10) * 10 : parseInt(match[3], 10)) : 0;
      const startMs = mins * 60000 + secs * 1000 + frac;
      const content = match[4].trim();

      if (content) {
        plain.push(content);

        // Check for inline word sync like <00:14.28> word <00:15.10>
        if (content.includes('<') && content.includes('>')) {
          hasWordTags = true;
          const wordMatches = Array.from(content.matchAll(/<(\d{1,2}):(\d{2})(?:\.(\d{2,3}))?>\s*([^<]+)/g));
          if (wordMatches.length > 0) {
            const words = wordMatches.map((wm, wIdx) => {
              const wMins = parseInt(wm[1], 10);
              const wSecs = parseInt(wm[2], 10);
              const wFrac = wm[3] ? (wm[3].length === 2 ? parseInt(wm[3], 10) * 10 : parseInt(wm[3], 10)) : 0;
              const wStart = wMins * 60000 + wSecs * 1000 + wFrac;
              const nextWm = wordMatches[wIdx + 1];
              let wEnd = wStart + 400;
              if (nextWm) {
                const nwMins = parseInt(nextWm[1], 10);
                const nwSecs = parseInt(nextWm[2], 10);
                const nwFrac = nextWm[3] ? (nextWm[3].length === 2 ? parseInt(nextWm[3], 10) * 10 : parseInt(nextWm[3], 10)) : 0;
                wEnd = nwMins * 60000 + nwSecs * 1000 + nwFrac;
              }
              return { word: wm[4].trim(), startMs: wStart, endMs: wEnd };
            });
            parsed.push({
              text: content.replace(/<\d{1,2}:\d{2}(?:\.\d{2,3})?>/g, '').trim(),
              startMs,
              endMs: startMs + 4000,
              words,
            });
            continue;
          }
        }

        parsed.push({
          text: content,
          startMs,
          endMs: startMs + 4000,
        });
      }
    } else {
      plain.push(raw);
    }
  }

  if (parsed.length === 0 && plain.length > 0) {
    return {
      lines: plain.map((t, i) => ({ text: t, startMs: i * 5000, endMs: (i + 1) * 5000 })),
      mode: 'unsynced',
      plainLines: plain,
    };
  }

  parsed.sort((a, b) => a.startMs - b.startMs);
  for (let i = 0; i < parsed.length; i++) {
    const cur = parsed[i];
    const next = parsed[i + 1];
    if (next) {
      cur.endMs = next.startMs;
    } else {
      cur.endMs = cur.startMs + 4500;
    }
  }

  return {
    lines: parsed,
    mode: hasWordTags ? 'word_synced' : (parsed.length > 0 ? 'line_synced' : 'unsynced'),
    plainLines: plain,
  };
}

/**
 * Universal Lyrics Adapter: normalizes any input shape into clean standardized lines
 */
function normalizeRawLyrics(input: any): { lines: NormalizedLine[]; mode: 'word_synced' | 'line_synced' | 'unsynced'; plainLines: string[] } {
  if (!input) {
    return { lines: [], mode: 'unsynced', plainLines: [] };
  }

  // 1. If string (LRC or raw text)
  if (typeof input === 'string') {
    return parseLrcString(input);
  }

  // 2. If object with syncedLyrics, plainLyrics, or lyrics array
  if (typeof input === 'object' && !Array.isArray(input)) {
    if (input.syncedLyrics && typeof input.syncedLyrics === 'string') {
      return parseLrcString(input.syncedLyrics);
    }
    if (input.lyrics && (Array.isArray(input.lyrics) || typeof input.lyrics === 'string')) {
      return normalizeRawLyrics(input.lyrics);
    }
    if (input.plainLyrics && typeof input.plainLyrics === 'string') {
      const plainLines = input.plainLyrics.split('\n').map((l: string) => l.trim()).filter(Boolean);
      return {
        lines: plainLines.map((t: string, i: number) => ({ text: t, startMs: i * 5000, endMs: (i + 1) * 5000 })),
        mode: 'unsynced',
        plainLines,
      };
    }
  }

  // 3. If array
  if (Array.isArray(input)) {
    if (input.length === 0) return { lines: [], mode: 'unsynced', plainLines: [] };

    if (typeof input[0] === 'string') {
      const plainLines = input.map((s) => String(s).trim()).filter(Boolean);
      return {
        lines: plainLines.map((t, i) => ({ text: t, startMs: i * 5000, endMs: (i + 1) * 5000 })),
        mode: 'unsynced',
        plainLines,
      };
    }

    const hasWordSync = input.some((l) => l && l.words && Array.isArray(l.words) && l.words.length > 0);
    const normalized: NormalizedLine[] = [];
    const plainLines: string[] = [];

    for (let i = 0; i < input.length; i++) {
      const item = input[i];
      if (!item) continue;
      const text = String(item.text || item.line || item.content || '').trim();
      if (!text) continue;
      plainLines.push(text);

      // Auto-detect seconds vs milliseconds
      let rawStart = item.startMs ?? item.startTime ?? item.start ?? item.time ?? item.timestamp ?? 0;
      let startMs = 0;
      if (typeof rawStart === 'string') {
        startMs = parseTimestampToMs(rawStart);
      } else if (typeof rawStart === 'number') {
        startMs = rawStart < 1000 ? Math.round(rawStart * 1000) : Math.round(rawStart);
      }

      let rawEnd = item.endMs ?? item.endTime ?? item.end ?? (startMs + 4000);
      let endMs = 0;
      if (typeof rawEnd === 'string') {
        endMs = parseTimestampToMs(rawEnd);
      } else if (typeof rawEnd === 'number') {
        endMs = rawEnd < 1000 ? Math.round(rawEnd * 1000) : Math.round(rawEnd);
      }

      let words: Array<{ word: string; startMs: number; endMs: number }> | undefined;
      if (item.words && Array.isArray(item.words)) {
        words = item.words.map((w: any) => {
          const wText = String(w.word || w.text || '');
          const wRawStart = w.startMs ?? w.startTime ?? w.start ?? w.time ?? startMs;
          const wStartMs = typeof wRawStart === 'number' ? (wRawStart < 1000 ? Math.round(wRawStart * 1000) : Math.round(wRawStart)) : startMs;
          const wRawEnd = w.endMs ?? w.endTime ?? w.end ?? (wStartMs + 300);
          const wEndMs = typeof wRawEnd === 'number' ? (wRawEnd < 1000 ? Math.round(wRawEnd * 1000) : Math.round(wRawEnd)) : (wStartMs + 300);
          return { word: wText, startMs: wStartMs, endMs: wEndMs };
        });
      }

      normalized.push({
        text,
        startMs,
        endMs,
        words,
      });
    }

    normalized.sort((a, b) => a.startMs - b.startMs);
    for (let i = 0; i < normalized.length; i++) {
      const cur = normalized[i];
      const next = normalized[i + 1];
      if (cur.endMs <= cur.startMs) {
        cur.endMs = next ? next.startMs : cur.startMs + 4000;
      }
    }

    return {
      lines: normalized,
      mode: hasWordSync ? 'word_synced' : (normalized.length > 0 ? 'line_synced' : 'unsynced'),
      plainLines,
    };
  }

  return { lines: [], mode: 'unsynced', plainLines: [] };
}

/**
 * Universal Timeline Parser: builds full LyricTimeline from ANY raw lyrics payload, array, or string
 */
export function parseTimelineFromLrc(rawInput: any): LyricTimeline {
  const { lines: normalized, mode, plainLines } = normalizeRawLyrics(rawInput);

  if (normalized.length === 0) {
    return {
      mode: 'unsynced',
      lines: [],
      plainLines: [],
    };
  }

  const parsedLines: LyricLine[] = [];

  for (let lIdx = 0; lIdx < normalized.length; lIdx++) {
    const rawLine = normalized[lIdx];
    const nextLine = normalized[lIdx + 1];

    const lineStartMs = rawLine.startMs;
    let lineEndMs = rawLine.endMs;

    if (lineEndMs <= lineStartMs) {
      lineEndMs = nextLine ? nextLine.startMs : lineStartMs + 4000;
    }

    const windowDurationMs = Math.max(1200, Math.min(lineEndMs - lineStartMs, 6500));
    const activeSingingDurationMs =
      windowDurationMs > 3200 ? Math.round(windowDurationMs * 0.88) : windowDurationMs;

    const words: LyricWord[] = [];

    if (rawLine.words && rawLine.words.length > 0) {
      // 1. Word-Synced LRC
      rawLine.words.forEach((rw, wIdx) => {
        const clean = cleanWord(rw.word);
        const iconMatch = matchWordIcon(clean);
        words.push({
          text: rw.word,
          cleanText: clean,
          startMs: rw.startMs,
          endMs: rw.endMs,
          isEmphatic: false,
          iconMatch,
          wordIndex: wIdx,
          lineIndex: lIdx,
          clusterIndex: 0,
        });
      });
    } else {
      // 2. Syllable-Weighted Smart Fallback for Line-Synced LRC
      const rawWords = rawLine.text.trim().split(/\s+/).filter(Boolean);

      if (rawWords.length === 0) {
        continue;
      }

      const weights = rawWords.map((w) => {
        const clean = cleanWord(w);
        const syl = syllableEstimate(clean);
        let weight = Math.max(1.2, syl * 1.15 + clean.length * 0.25);

        if (w.includes(',')) weight += 0.35;
        if (w.includes('.') || w.includes('!') || w.includes('?')) weight += 0.55;

        return weight;
      });

      const totalWeight = weights.reduce((acc, v) => acc + v, 0);
      let currentWordStartMs = lineStartMs;

      rawWords.forEach((rw, wIdx) => {
        const clean = cleanWord(rw);
        const iconMatch = matchWordIcon(clean);
        const wordShare = weights[wIdx] / totalWeight;
        const wordDur = Math.max(180, Math.round(activeSingingDurationMs * wordShare));
        const wordEndMs = Math.min(lineStartMs + windowDurationMs, currentWordStartMs + wordDur);

        words.push({
          text: rw,
          cleanText: clean,
          startMs: currentWordStartMs,
          endMs: wordEndMs,
          isEmphatic: false,
          iconMatch,
          wordIndex: wIdx,
          lineIndex: lIdx,
          clusterIndex: 0,
        });

        currentWordStartMs = wordEndMs;
      });
    }

    const clusters = clusterWords(words);
    assignClusterEmphasis(clusters);
    limitClusterEmojis(clusters);

    parsedLines.push({
      id: `line-${lIdx}`,
      text: rawLine.text,
      startMs: lineStartMs,
      endMs: lineStartMs + windowDurationMs,
      words,
      clusters,
    });
  }

  return {
    mode,
    lines: parsedLines,
    plainLines: parsedLines.map((l) => l.text).length > 0 ? parsedLines.map((l) => l.text) : plainLines,
  };
}

/**
 * Fast O(log n) binary search snapshot of playback state with auto seconds/ms detection
 */
export function getPlaybackSnapshot(
  timeline: LyricTimeline,
  currentTime: number,
  timingOffsetSeconds: number = 0
): PlaybackSnapshot {
  const empty: PlaybackSnapshot = {
    activeLineIndex: -1,
    activeClusterIndex: -1,
    activeWordIndex: -1,
    wordProgress: 0,
    lineProgress: 0,
    isInstrumental: false,
    gapProgress: 0,
    activeLine: null,
    activeWord: null,
    activeCluster: null,
  };

  const lines = timeline.lines;
  if (!lines || lines.length === 0) return empty;

  // Auto-detect seconds vs milliseconds for currentTime
  const currentMs =
    currentTime > 10000
      ? Math.round(currentTime + timingOffsetSeconds * 1000)
      : Math.round((currentTime + timingOffsetSeconds) * 1000);

  const firstLine = lines[0];

  // Instrumental intro check (>4000ms before song starts)
  if (firstLine.startMs > 4000 && currentMs < firstLine.startMs - 500) {
    const progress = Math.max(0, Math.min(1, currentMs / firstLine.startMs));
    return {
      ...empty,
      isInstrumental: true,
      gapProgress: progress,
    };
  }

  // Binary search for matching line
  let low = 0;
  let high = lines.length - 1;
  let lineIdx = -1;

  while (low <= high) {
    const mid = (low + high) >> 1;
    const line = lines[mid];

    if (currentMs >= line.startMs && currentMs <= line.endMs) {
      lineIdx = mid;
      break;
    } else if (currentMs < line.startMs) {
      high = mid - 1;
    } else {
      low = mid + 1;
    }
  }

  // If between two lines, check for mid-song instrumental gap (>4500ms)
  if (lineIdx === -1) {
    for (let i = 0; i < lines.length - 1; i++) {
      const prevLine = lines[i];
      const nextLine = lines[i + 1];
      if (currentMs > prevLine.endMs && currentMs < nextLine.startMs) {
        const gap = nextLine.startMs - prevLine.endMs;
        if (gap > 4500) {
          const progress = Math.max(0, Math.min(1, (currentMs - prevLine.endMs) / gap));
          return {
            ...empty,
            activeLineIndex: i,
            isInstrumental: true,
            gapProgress: progress,
          };
        }
        break;
      }
    }

    // Default to nearest past line if playback has started
    for (let i = lines.length - 1; i >= 0; i--) {
      if (currentMs >= lines[i].startMs) {
        lineIdx = i;
        break;
      }
    }
  }

  if (lineIdx === -1) {
    return empty;
  }

  const activeLine = lines[lineIdx];
  const lineDuration = Math.max(1, activeLine.endMs - activeLine.startMs);
  const lineProgress = Math.max(0, Math.min(1, (currentMs - activeLine.startMs) / lineDuration));

  // Find active word and active cluster inside the line
  const words = activeLine.words;
  let wordIdx = 0;
  let wordProgress = 0;

  for (let i = 0; i < words.length; i++) {
    const w = words[i];
    if (currentMs >= w.startMs && currentMs <= w.endMs) {
      wordIdx = i;
      const wDur = Math.max(1, w.endMs - w.startMs);
      wordProgress = Math.max(0, Math.min(1, (currentMs - w.startMs) / wDur));
      break;
    } else if (currentMs > w.endMs) {
      wordIdx = i;
      wordProgress = 1.0;
    }
  }

  const activeWord = words[wordIdx] || null;
  const clusterIdx = activeWord ? activeWord.clusterIndex : 0;
  const activeCluster = activeLine.clusters[clusterIdx] || activeLine.clusters[0] || null;

  return {
    activeLineIndex: lineIdx,
    activeClusterIndex: clusterIdx,
    activeWordIndex: wordIdx,
    wordProgress,
    lineProgress,
    isInstrumental: false,
    gapProgress: 0,
    activeLine,
    activeWord,
    activeCluster,
  };
}
