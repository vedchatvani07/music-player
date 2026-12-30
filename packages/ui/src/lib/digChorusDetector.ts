/**
 * Pure-TS chorus / hook timestamp detector for MELØ Desktop `Dig` Reels.
 * Exact parity with `apps/mobile/lib/features/discovery/dig_chorus_detector.dart`:
 * - Unicode Indic matra-safe normalization (`\p{M}`) for Hindi / Punjabi choruses.
 * - Zero ML/ONNX cost, zero network calls.
 * - Never run full-song LRC timestamps against a 30s Deezer preview clock!
 */

import type { LyricLine } from '../types/lyrics';

const STRIP_PUNCT_RE = /[^\p{L}\p{M}\p{N}\s]+/gu;
const MULTI_SPACE_RE = /\s+/g;
const BRACKET_META_RE = /^\[.*\]$/;

function normalizeLyricLine(raw: string): string {
  const lower = String(raw || '').trim().toLowerCase();
  if (!lower || BRACKET_META_RE.test(lower)) return '';
  return lower.replace(STRIP_PUNCT_RE, ' ').replace(MULTI_SPACE_RE, ' ').trim();
}

/**
 * Detects the best chorus/hook start timestamp (in seconds) for a full stream.
 * Returns `null` when fewer than 6 usable synced lines exist.
 */
export function detectChorusStartSeconds(
  lines: ReadonlyArray<LyricLine> | undefined | null,
  trackDurationSec = 0
): number | null {
  if (!lines || lines.length < 6) return null;

  const usable: Array<{ timeSec: number; norm: string; raw: string }> = [];
  for (const line of lines) {
    const text = String(line?.text || '').trim();
    const timeSec = Number(line?.start);
    if (!Number.isFinite(timeSec) || timeSec < 0) continue;
    const norm = normalizeLyricLine(text);
    if (!norm) continue;
    usable.push({ timeSec, norm, raw: text });
  }
  if (usable.length < 6) return null;

  const hasDur = trackDurationSec > 30;
  const minStartSec = hasDur ? trackDurationSec * 0.12 : 18;
  const maxStartSec = hasDur ? trackDurationSec * 0.72 : usable[usable.length - 1].timeSec;

  const clampWithRunway = (sec: number): number => {
    if (!hasDur) return Math.max(0, sec);
    const maxAllowed = trackDurationSec - 25;
    if (maxAllowed <= 0) return 0;
    return Math.max(0, Math.min(maxAllowed, sec));
  };

  // 1. First repeated 2-consecutive-line stanza inside 12%..72% of duration.
  const pairHits = new Map<string, number>();
  for (let i = 0; i < usable.length - 1; i++) {
    const key = `${usable[i].norm}\n${usable[i + 1].norm}`;
    if (key.length < 8) continue;
    pairHits.set(key, (pairHits.get(key) || 0) + 1);
  }
  for (let i = 0; i < usable.length - 1; i++) {
    const t = usable[i].timeSec;
    if (t < minStartSec || t > maxStartSec) continue;
    const key = `${usable[i].norm}\n${usable[i + 1].norm}`;
    if ((pairHits.get(key) || 0) >= 2) return clampWithRunway(t);
  }

  // 2. First repeated single line (>= 3 words) starting after 15s.
  const singleCounts = new Map<string, number>();
  for (const item of usable) {
    singleCounts.set(item.norm, (singleCounts.get(item.norm) || 0) + 1);
  }
  for (const item of usable) {
    if (item.timeSec < 15) continue;
    if (hasDur && item.timeSec > maxStartSec) break;
    const words = item.norm.split(' ').filter(Boolean).length;
    if (words >= 3 && (singleCounts.get(item.norm) || 0) >= 2) {
      return clampWithRunway(item.timeSec);
    }
  }

  // 3. Fallback: first line at/after 25% of duration (or 20s).
  const targetSec = hasDur ? trackDurationSec * 0.25 : 20;
  for (const item of usable) {
    if (item.timeSec >= targetSec) return clampWithRunway(item.timeSec);
  }
  return clampWithRunway(usable[0].timeSec);
}

/**
 * Extracts 2–4 crisp chorus lines for Tier 2 unsynced quote cards
 * (plain lyrics or Deezer 30s previews).
 */
export function extractPlainChorusExcerpt(
  plainLyrics?: string | null,
  lines?: ReadonlyArray<LyricLine> | null
): string[] {
  const rawPlain = String(plainLyrics || '').trim();
  if (rawPlain) {
    const stanzaBlocks = rawPlain
      .split(/\r?\n\s*\r?\n/)
      .map((block) =>
        block
          .split(/\r?\n/)
          .map((l) => l.trim())
          .filter((l) => l && !BRACKET_META_RE.test(l))
      )
      .filter((b) => b.length >= 2);

    if (stanzaBlocks.length > 0) {
      const seen = new Map<string, number>();
      let repeated: string[] | null = null;
      for (const block of stanzaBlocks) {
        const key = block.slice(0, 3).map(normalizeLyricLine).join('|');
        if (!key) continue;
        const count = (seen.get(key) || 0) + 1;
        seen.set(key, count);
        if (count >= 2 && !repeated) repeated = block;
      }
      const chosen =
        repeated || (stanzaBlocks.length >= 2 ? stanzaBlocks[1] : stanzaBlocks[0]);
      return chosen.slice(0, 4);
    }
  }

  const rawLines: string[] = [];
  if (rawPlain) {
    for (const l of rawPlain.split(/\r?\n/)) {
      const t = l.trim();
      if (t && !BRACKET_META_RE.test(t)) rawLines.push(t);
    }
  } else if (lines && lines.length > 0) {
    for (const l of lines) {
      const t = String(l.text || '').trim();
      if (t && !BRACKET_META_RE.test(t)) rawLines.push(t);
    }
  }

  if (rawLines.length === 0) return [];
  if (rawLines.length <= 4) return rawLines;

  const chunks: string[][] = [];
  for (let i = 0; i < rawLines.length; i += 4) {
    const chunk = rawLines.slice(i, i + 4);
    if (chunk.length >= 2) chunks.push(chunk);
  }
  if (chunks.length > 0) {
    const seen = new Map<string, number>();
    for (const chunk of chunks) {
      const key = chunk.slice(0, 2).map(normalizeLyricLine).join('|');
      if (!key) continue;
      const count = (seen.get(key) || 0) + 1;
      seen.set(key, count);
      if (count >= 2) return chunk.slice(0, 4);
    }
    const fallback = chunks.length >= 2 ? chunks[1] : chunks[0];
    return fallback.slice(0, 4);
  }
  return rawLines.slice(0, 4);
}
