import type { LyricAlignment, LyricLine, WordSync, WordSyncedSyllable } from '../types/lyrics';

export const MIN_INSTRUMENTAL_GAP_MS = 4000;
export const MOSTLY_RIGHT_THRESHOLD = 0.85;

const INSTRUMENTAL_STUB_RE =
  /^\s*(纯音乐[，,\s]*(请|請)?欣赏|純音樂|instrumental(\s+music)?|this song is purely instrumental)\s*[。.!！]?\s*$/i;

const CREDIT_LINE_RE =
  /^\s*(作词|作詞|作曲|编曲|編曲|填词|填詞|监制|監製|制作人|製作人|混音|母带|母帶|出品|发行|發行|录音|錄音|和声|和聲|音乐总监|音樂總監|词|詞|曲|op|sp|lyricist|lyrics?|composer|arranger|producer|mixed\s+by|mastered\s+by|recorded\s+by|written\s+by|music\s+by|vocals?\s+by|backing\s+vocals?)\s*[:：]/i;

const BACKING_HINT_RE = /^(backing|vocals?|ooh|oh+|ah+|yeah|hey|la+|na+|mm+|echo|woah+|whoa+)\b/i;

const AGENT_TAG_RE = /<(?:ttm:)?agent\b([^>]*)\/?>/gi;
const P_TAG_RE = /<p\b([^>]*)>([\s\S]*?)<\/p>/gi;
const TOKEN_RE = /<(\/?)span\b([^>]*)>|([^<]+)/gi;
const P_TAG_OPEN_RE = /<p\b([^>]*)>([\s\S]*?)<\/p>/gi;

export function decodeHtmlEntities(text: string): string {
  return String(text || '')
    .replace(/&amp;/g, '&')
    .replace(/&lt;/g, '<')
    .replace(/&gt;/g, '>')
    .replace(/&quot;/g, '"')
    .replace(/&#39;|&apos;/g, "'")
    .replace(/&nbsp;/g, ' ')
    .replace(/&#(\d+);/g, (_, n) => String.fromCharCode(parseInt(n, 10)))
    .replace(/&#x([0-9a-f]+);/gi, (_, n) => String.fromCharCode(parseInt(n, 16)));
}

export function parseTtmlTimestampMs(raw?: string | null): number | null {
  const value = (raw || '').trim();
  if (!value) return null;
  if (/^[\d.]+ms$/i.test(value)) {
    return Math.round(parseFloat(value.slice(0, -2)));
  }
  const stripped = /^[\d.]+s$/i.test(value) ? value.slice(0, -1).trim() : value;
  const parts = stripped.split(':');
  let seconds: number | null = null;
  if (parts.length === 1) {
    const v = parseFloat(parts[0]);
    if (!Number.isNaN(v)) seconds = v;
  } else if (parts.length === 2) {
    const m = parseFloat(parts[0]);
    const s = parseFloat(parts[1]);
    if (!Number.isNaN(m) && !Number.isNaN(s)) seconds = m * 60 + s;
  } else if (parts.length === 3) {
    const h = parseFloat(parts[0]);
    const m = parseFloat(parts[1]);
    const s = parseFloat(parts[2]);
    if (!Number.isNaN(h) && !Number.isNaN(m) && !Number.isNaN(s)) seconds = h * 3600 + m * 60 + s;
  }
  return seconds === null ? null : Math.round(seconds * 1000);
}

function readAttr(attrs: string, name: string): string | undefined {
  const escaped = name.replace(/[.*+?^${}()|[\]\\]/g, '\\$&');
  const m = new RegExp(`(?:^|\\s)${escaped}\\s*=\\s*(?:"([^"]*)"|'([^']*)')`, 'i').exec(attrs || '');
  return (m?.[1] ?? m?.[2])?.trim();
}

export function isInstrumentalStubText(text: string): boolean {
  const cleaned = String(text || '').replace(/\s+/g, ' ').trim();
  return Boolean(cleaned) && INSTRUMENTAL_STUB_RE.test(cleaned);
}

export function isCreditBoilerplateLine(text: string): boolean {
  return CREDIT_LINE_RE.test(String(text || '').trim());
}

export function stripCreditAndStubLines<T extends { text: string }>(lines: T[]): T[] {
  const out = lines.filter((line) => {
    const text = (line.text || '').trim();
    if (!text) return false;
    if (isInstrumentalStubText(text)) return false;
    if (isCreditBoilerplateLine(text)) return false;
    return true;
  });
  if (out.length === 1 && isInstrumentalStubText(out[0].text)) return [];
  return out;
}

/**
 * Extracts `[bg:...]` tags, explicit `(backing vocal)` markers and trailing
 * parenthetical responses from a lyric line into stacked backing sub-lines.
 */
export function extractBackingFromText(rawText: string): { lead: string; bg: string[] } {
  let lead = String(rawText || '').trim();
  const bg: string[] = [];
  if (!lead) return { lead: '', bg };

  // [bg: ...] inline tags
  lead = lead.replace(/\[\s*bg\s*:\s*([^\]]*)\]/gi, (_m, inner) => {
    const clean = String(inner || '').trim();
    if (clean) bg.push(clean);
    return ' ';
  }).trim();

  // Explicit backing markers anywhere
  lead = lead.replace(
    /\((?:backing\s+vocals?|backing|harmonies|adlibs?|ad-libs?)\)/gi,
    (m) => {
      bg.push(m.slice(1, -1).trim());
      return ' ';
    }
  ).replace(/\s+/g, ' ').trim();

  // Trailing parenthetical responses, e.g. "Lead line (ooh yeah)" or "Lead (backing vocal)"
  const trailing: string[] = [];
  let guard = 0;
  while (guard++ < 4) {
    const m = /^(.*[A-Za-z0-9\u0080-\uffff][^()]*?)\s*\(([^()]{1,60})\)\s*$/.exec(lead);
    if (!m) break;
    const head = m[1].trim();
    const tail = m[2].trim();
    if (!head || !tail) break;
    if (!/[A-Za-z0-9\u0080-\uffff]/.test(head)) break;
    // Whole-line parentheticals are lead lines, not backing responses.
    if (/^\(.*\)$/.test(lead.trim())) break;
    // Do not treat common non-vocal directives as backing lines.
    if (/^(verse|chorus|bridge|intro|outro|hook|pre-?chorus|refrain|instrumental|solo)\b/i.test(tail)) break;
    trailing.unshift(tail);
    lead = head;
  }
  if (trailing.length > 0) {
    bg.unshift(...trailing);
  }

  const seen = new Set<string>();
  const cleanBg: string[] = [];
  for (const item of bg) {
    const clean = item.replace(/\s+/g, ' ').trim();
    if (!clean) continue;
    const key = clean.toLowerCase();
    if (seen.has(key)) continue;
    seen.add(key);
    cleanBg.push(clean);
  }

  return { lead: lead.replace(/\s+/g, ' ').trim(), bg: cleanBg };
}

export function looksLikeBackingParenthetical(text: string): boolean {
  return BACKING_HINT_RE.test(String(text || '').trim());
}

interface RawPiece {
  text: string;
  timed: boolean;
  startMs: number;
  endMs: number;
}

/**
 * Glues adjacent timed span syllables that have NO whitespace between them into
 * one cohesive word (so wrapping never splits mid-word).
 */
function piecesToWords(pieces: RawPiece[]): WordSync[] {
  const words: WordSync[] = [];
  let buf = '';
  let syllables: WordSyncedSyllable[] = [];
  let wordStart = 0;
  let wordEnd = 0;
  let hasTimed = false;

  const flush = () => {
    const text = buf.trim();
    if (text && hasTimed) {
      const startSec = wordStart / 1000;
      const endSec = (wordEnd > wordStart ? wordEnd : wordStart + 80) / 1000;
      const norm: WordSyncedSyllable[] = [];
      let cursor = 0;
      const trimmedFull = buf.trimStart();
      const leadingTrim = buf.length - trimmedFull.length;
      for (const s of syllables) {
        const relStart = Math.max(0, s.start - leadingTrim - cursor);
        void relStart;
        const textSoFar = trimmedFull;
        const idx = textSoFar.indexOf(s.text, cursor);
        const charStart = idx >= 0 ? idx : cursor;
        const charEnd = Math.min(text.length, charStart + s.text.length);
        norm.push({
          text: s.text,
          start: s.start,
          end: s.end,
        });
        // Store char offsets indirectly via order; renderer recomputes by matching.
        void charEnd;
        cursor = Math.max(cursor, charStart + s.text.length);
      }
      words.push({
        word: text,
        start: startSec,
        end: endSec,
        ...(norm.length > 1 ? { syllables: norm } : {}),
      });
    }
    buf = '';
    syllables = [];
    wordStart = 0;
    wordEnd = 0;
    hasTimed = false;
  };

  for (const piece of pieces) {
    if (!piece.timed) {
      const text = decodeHtmlEntities(piece.text);
      if (!text.trim()) {
        flush();
      } else if (buf) {
        buf += text.trim();
      }
      continue;
    }
    const decoded = decodeHtmlEntities(piece.text);
    if (!decoded.trim()) continue;
    const startsWithSpace = /^\s/.test(decoded);
    const endsWithSpace = /\s$/.test(decoded);
    if (startsWithSpace) flush();
    if (!buf) wordStart = piece.startMs;
    const trimmed = decoded.trim();
    buf += trimmed;
    syllables.push({ text: trimmed, start: piece.startMs / 1000, end: piece.endMs / 1000 });
    if (piece.endMs > wordEnd) wordEnd = piece.endMs;
    hasTimed = true;
    if (endsWithSpace) flush();
  }
  flush();
  return words;
}

function parseParagraphBody(
  body: string,
  pBeginMs: number | null,
  pEndMs: number | null
): { text: string; words: WordSync[]; bgText: string[]; startMs: number; endMs: number } | null {
  const leadPieces: RawPiece[] = [];
  const bgPieces: RawPiece[] = [];
  interface Frame {
    beginMs: number | null;
    endMs: number | null;
    isSkip: boolean;
    isBg: boolean;
    hasNested: boolean;
  }
  const stack: Frame[] = [];
  let skipDepth = 0;
  let bgDepth = 0;

  TOKEN_RE.lastIndex = 0;
  let m: RegExpExecArray | null;
  while ((m = TOKEN_RE.exec(body)) !== null) {
    const isClosing = m[1] === '/';
    const attrs = m[2] || '';
    const textNode = m[3];

    if (textNode !== undefined) {
      if (skipDepth > 0) continue;
      const top = stack.length > 0 ? stack[stack.length - 1] : null;
      const target = bgDepth > 0 ? bgPieces : leadPieces;
      if (top && top.beginMs !== null && top.endMs !== null && !top.hasNested) {
        target.push({ text: textNode, timed: true, startMs: top.beginMs, endMs: top.endMs });
      } else {
        target.push({ text: textNode, timed: false, startMs: 0, endMs: 0 });
      }
      continue;
    }

    if (!isClosing) {
      const role = (readAttr(attrs, 'ttm:role') || readAttr(attrs, 'role') || '').toLowerCase();
      const isSkip = role === 'x-translation' || role === 'x-roman';
      const isBg = role === 'x-bg';
      const selfClosing = attrs.trimEnd().endsWith('/');
      if (stack.length > 0) stack[stack.length - 1].hasNested = true;
      if (isSkip) skipDepth++;
      if (isBg) bgDepth++;
      const frame: Frame = {
        beginMs: parseTtmlTimestampMs(readAttr(attrs, 'begin')),
        endMs: parseTtmlTimestampMs(readAttr(attrs, 'end')),
        isSkip,
        isBg,
        hasNested: false,
      };
      if (!selfClosing) {
        stack.push(frame);
      } else {
        if (isSkip && skipDepth > 0) skipDepth--;
        if (isBg && bgDepth > 0) bgDepth--;
      }
    } else if (stack.length > 0) {
      const popped = stack.pop()!;
      if (popped.isSkip && skipDepth > 0) skipDepth--;
      if (popped.isBg && bgDepth > 0) bgDepth--;
    }
  }

  const leadWords = piecesToWords(leadPieces);
  const bgWords = piecesToWords(bgPieces);

  const bgTexts: string[] = [];
  if (bgWords.length > 0) {
    bgTexts.push(bgWords.map((w) => w.word).join(' '));
  } else if (bgPieces.length > 0) {
    const plainBg = decodeHtmlEntities(bgPieces.map((p) => p.text).join('')).replace(/\s+/g, ' ').trim();
    if (plainBg) bgTexts.push(plainBg);
  }

  if (leadWords.length === 0) {
    const plain = decodeHtmlEntities(body.replace(/<[^>]+>/g, ' ')).replace(/\s+/g, ' ').trim();
    if (!plain || pBeginMs === null) return null;
    const fallbackEnd = pEndMs !== null && pEndMs > pBeginMs ? pEndMs : pBeginMs + 4000;
    return { text: plain, words: [], bgText: bgTexts, startMs: pBeginMs, endMs: fallbackEnd };
  }

  const startMs = pBeginMs !== null ? Math.min(pBeginMs, leadWords[0].start * 1000) : leadWords[0].start * 1000;
  const wordsEndMs = leadWords[leadWords.length - 1].end * 1000;
  const endMs = pEndMs !== null && pEndMs > wordsEndMs ? pEndMs : wordsEndMs;
  return {
    text: leadWords.map((w) => w.word).join(' '),
    words: leadWords,
    bgText: bgTexts,
    startMs: Math.round(startMs),
    endMs: Math.round(endMs),
  };
}

/**
 * Computes duet alignment sides from TTML agents. Group lines stay centered;
 * the whole track flips if >= 85% of lines would land on the right.
 */
export function computeDuetAlignments(
  agents: Array<string | undefined>,
  agentTypes: Record<string, string>
): LyricAlignment[] {
  let left = true;
  let lastVoice: string | null = null;
  let rightward = 0;
  let placed = 0;
  const sides: LyricAlignment[] = [];

  for (const agent of agents) {
    if (!agent) {
      sides.push('center');
      continue;
    }
    const type =
      agentTypes[agent] ||
      (agent === 'v1000' ? 'group' : agent === 'v2000' ? 'other' : 'person');
    placed++;
    if (type === 'group') {
      sides.push('center');
      continue;
    }
    if (lastVoice === null) {
      left = type !== 'other';
    } else if (agent !== lastVoice) {
      left = !left;
    }
    lastVoice = agent;
    if (!left) rightward++;
    sides.push(left ? 'left' : 'right');
  }

  if (placed === 0 || rightward / placed < MOSTLY_RIGHT_THRESHOLD) {
    return sides;
  }
  return sides.map((side) => (side === 'left' ? 'right' : side === 'right' ? 'left' : side));
}

/**
 * Parses Apple Music-style TTML into rich word-synced lyric lines with glued
 * syllables, stacked backing vocals and duet alignment.
 */
export function parseTtmlLyrics(ttml: string): { lines: LyricLine[]; hasWordSync: boolean } {
  const xml = String(ttml || '').trim();
  if (!xml) return { lines: [], hasWordSync: false };

  const agentTypes: Record<string, string> = {};
  AGENT_TAG_RE.lastIndex = 0;
  let am: RegExpExecArray | null;
  while ((am = AGENT_TAG_RE.exec(xml)) !== null) {
    const attrs = am[1] || '';
    const id = readAttr(attrs, 'xml:id') || readAttr(attrs, 'id');
    const type = readAttr(attrs, 'type');
    if (id && type) agentTypes[id] = type.toLowerCase();
  }

  interface Sung {
    line: LyricLine;
    agent?: string;
    startMs: number;
    endMs: number;
  }
  const sung: Sung[] = [];

  const scanXml = xml;
  let pm: RegExpExecArray | null;
  const pRegex = new RegExp(P_TAG_RE.source, 'gi');
  while ((pm = pRegex.exec(scanXml)) !== null) {
    const attrs = pm[1] || '';
    const body = pm[2] || '';
    const agent = readAttr(attrs, 'ttm:agent') || readAttr(attrs, 'agent');
    const beginMs = parseTtmlTimestampMs(readAttr(attrs, 'begin'));
    const endMs = parseTtmlTimestampMs(readAttr(attrs, 'end'));
    const parsed = parseParagraphBody(body, beginMs, endMs);
    if (!parsed) continue;
    const words = parsed.words;
    const start = parsed.startMs / 1000;
    let end = parsed.endMs / 1000;
    if (end <= start) end = start + 2;

    const extracted = extractBackingFromText(parsed.text);
    const bg = [...parsed.bgText, ...extracted.bg];
    const text = extracted.lead || parsed.text;

    sung.push({
      startMs: Math.round(start * 1000),
      endMs: Math.round(end * 1000),
      agent,
      line: {
        text,
        start,
        end,
        ...(words.length > 0 ? { words } : {}),
        ...(bg.length > 0 ? { bg } : {}),
        ...(agent ? { agent } : {}),
      },
    });
  }

  if (sung.length === 0) return { lines: [], hasWordSync: false };

  sung.sort((a, b) => a.startMs - b.startMs);
  const alignments = computeDuetAlignments(sung.map((s) => s.agent), agentTypes);
  const hasAgent = sung.some((s) => Boolean(s.agent));

  const lines: LyricLine[] = sung.map((entry, idx) => {
    const next = sung[idx + 1];
    const resolvedEnd = next && next.startMs > entry.startMs ? Math.max(entry.line.end, next.startMs / 1000) : entry.line.end;
    const line: LyricLine = {
      ...entry.line,
      end: resolvedEnd,
    };
    if (hasAgent) {
      line.align = alignments[idx];
    }
    return line;
  });

  const hasWordSync = lines.some((l) => Boolean(l.words && l.words.length > 0));
  return { lines, hasWordSync };
}

/** Parses inline LRC word tags like `<00:14.28>Word <00:15.10>next` into glued words. */
export function parseLrcWordTags(content: string, lineStartSec: number, lineEndSec: number): WordSync[] {
  const matches = Array.from(
    String(content).matchAll(/<(\d{1,2}):(\d{2})(?:[.:](\d{2,3}))?>\s*([^<]*)/g)
  );
  if (matches.length === 0) return [];
  const pieces: RawPiece[] = [];
  matches.forEach((wm, idx) => {
    const mins = parseInt(wm[1], 10);
    const secs = parseInt(wm[2], 10);
    const frac = wm[3] || '0';
    const ms = frac.length === 2 ? parseInt(frac, 10) * 10 : frac.length === 3 ? parseInt(frac, 10) : 0;
    const startMs = mins * 60000 + secs * 1000 + ms;
    const next = matches[idx + 1];
    let endMs = startMs + 400;
    if (next) {
      const nm = parseInt(next[1], 10);
      const ns = parseInt(next[2], 10);
      const nf = next[3] || '0';
      const nms = nf.length === 2 ? parseInt(nf, 10) * 10 : nf.length === 3 ? parseInt(nf, 10) : 0;
      endMs = nm * 60000 + ns * 1000 + nms;
    } else {
      endMs = Math.max(endMs, Math.round(lineEndSec * 1000));
    }
    if (endMs <= startMs) endMs = startMs + 120;
    let text = wm[4] || '';
    if (idx === matches.length - 1 && !text.trim()) return;
    if (!text) text = ' ';
    pieces.push({ text, timed: true, startMs, endMs });
  });
  void lineStartSec;
  const words = piecesToWords(pieces);
  return words;
}

/** Strips LRC word tags from a line's display text. */
export function stripLrcWordTags(content: string): string {
  return String(content || '')
    .replace(/<\d{1,2}:\d{2}(?:[.:]\d{2,3})?>/g, '')
    .replace(/\s+/g, ' ')
    .trim();
}

/**
 * Detects instrumental gaps >= 4000ms between consecutive lines, including a
 * >= 4000ms intro before the first line.
 */
export function computeInstrumentalGaps(
  lines: Array<{ startMs: number; endMs: number }>,
  minGapMs: number = MIN_INSTRUMENTAL_GAP_MS
): Array<{ afterLineIndex: number; startMs: number; endMs: number; durationMs: number }> {
  const gaps: Array<{ afterLineIndex: number; startMs: number; endMs: number; durationMs: number }> = [];
  if (!lines || lines.length === 0) return gaps;
  if (lines[0].startMs >= minGapMs) {
    gaps.push({ afterLineIndex: -1, startMs: 0, endMs: lines[0].startMs, durationMs: lines[0].startMs });
  }
  for (let i = 0; i < lines.length - 1; i++) {
    const gapStart = lines[i].endMs;
    const gapEnd = lines[i + 1].startMs;
    const duration = gapEnd - gapStart;
    if (duration >= minGapMs) {
      gaps.push({ afterLineIndex: i, startMs: gapStart, endMs: gapEnd, durationMs: duration });
    }
  }
  return gaps;
}
