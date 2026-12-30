import type { LyricAlignment, LyricLine, LyricsPayload, WordSync } from '../types/lyrics';
import {
  decodeHtmlEntities,
  extractBackingFromText,
  isCreditBoilerplateLine,
  isInstrumentalStubText,
  parseLrcWordTags,
  parseTtmlLyrics,
  stripCreditAndStubLines,
  stripLrcWordTags,
} from './ttmlKaraoke';
import { useOfflineModeStore } from '../store/useOfflineModeStore';

export type LyricsSource =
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

export const LYRICS_SOURCE_LABELS: Record<LyricsSource, string> = {
  embedded: 'Embedded Tag',
  sidecar: 'Sidecar LRC',
  binilyrics: 'BiniLyrics',
  lrcred: 'LrcRed',
  lyricsplus: 'LyricsPlus',
  unison: 'Unison',
  lrclib: 'LRCLIB',
  simpmusic: 'SimpMusic',
  kugou: 'KuGou',
  youtube_music: 'YouTube Music',
  genius: 'Genius',
};

export const MAX_DURATION_DELTA_MS = 4000;
export const NEGATIVE_CACHE_TTL_MS = 10 * 60 * 1000;
export const BINI_ISRC_TIMEOUT_MS = 2500;
const LOCAL_CACHE_KEY = 'melo_lyrics_cache_v2';
const LAST_GOOD_MIRROR_KEY = 'melo_lyrics_last_good_mirror_v1';
const RUST_LYRICS_UA = 'MELO';

export const LYRICSPLUS_MIRRORS = [
  'https://lyricsplus.prjktla.my.id',
  'https://lyricsplus.atomix.one',
  'https://lyricsplus.binimum.org',
  'https://lyricsplus.prjktla.workers.dev',
  'https://lyricsplus-seven.vercel.app',
  'https://lyrics-plus-backend.vercel.app',
];

export function normalizeLyricsTitle(raw: string): string {
  if (!raw) return '';
  let title = String(raw);
  title = title.replace(/[\(\[][^\)\]]*[\)\]]/g, ' ');
  title = title.replace(/\s+-\s*(remaster(ed)?|live|radio edit|acoustic|version|bonus|mono|stereo|from\s+"[^"]*"|feat\.?.*|ft\.?.*).*$/i, ' ');
  title = title.replace(/\s+(feat\.?|ft\.?|featuring)\s+.*$/i, ' ');
  title = title.replace(/\b(official\s*(music)?\s*video|official\s*audio|lyric\s*video|visuali[sz]er|audio|video)\b/gi, ' ');
  return title.replace(/\s+/g, ' ').trim();
}

export function normalizeExactArtist(raw?: string): string {
  if (!raw) return '';
  let artist = String(raw);
  artist = artist.replace(/[\(\[][^\)\]]*[\)\]]/g, ' ');
  artist = artist.replace(/\s+(feat\.?|ft\.?|featuring)\s+.*$/i, ' ');
  return artist.replace(/\s+/g, ' ').trim();
}

export function extractPrimaryArtist(raw?: string): string {
  if (!raw) return '';
  const cleaned = normalizeExactArtist(raw);
  if (!cleaned) return '';
  const primary = cleaned.split(/\s*(?:,|&|•|\/|\bfeat\.?\b|\bft\.?\b|\bfeaturing\b|\bx\b)\s*/i)[0];
  return (primary || cleaned).trim();
}

export function normalizeCompareText(text: string): string {
  return String(text || '')
    .toLowerCase()
    .replace(/[^a-z0-9\u0080-\uffff]+/g, ' ')
    .replace(/\s+/g, ' ')
    .trim();
}

function tokenOverlap(a: string, b: string): number {
  const ta = normalizeCompareText(a).split(' ').filter(Boolean);
  const tb = new Set(normalizeCompareText(b).split(' ').filter(Boolean));
  if (ta.length === 0 || tb.size === 0) return 0;
  let hit = 0;
  for (const t of ta) if (tb.has(t)) hit++;
  return hit / ta.length;
}

export function passesStrictValidation(params: {
  title: string;
  artist?: string;
  duration?: number;
  candidateTitle?: string;
  candidateArtist?: string;
  candidateDuration?: number;
}): boolean {
  const { title, duration, candidateTitle, candidateArtist, candidateDuration } = params;
  if (!candidateTitle) return false;
  const nt = normalizeCompareText(normalizeLyricsTitle(title));
  const nc = normalizeCompareText(normalizeLyricsTitle(candidateTitle));
  if (!nt || !nc) return false;
  const titleMatch = nt === nc || nt.includes(nc) || nc.includes(nt) || tokenOverlap(nt, nc) >= 0.6;
  if (!titleMatch) return false;
  if (duration && duration > 0 && candidateDuration && candidateDuration > 0) {
    if (Math.abs(duration - candidateDuration) > 4) return false;
  }
  const targetArtist = extractPrimaryArtist(params.artist);
  if (targetArtist && candidateArtist) {
    const a = normalizeCompareText(targetArtist);
    const b = normalizeCompareText(candidateArtist);
    if (a && b && !(a.includes(b) || b.includes(a) || tokenOverlap(a, b) >= 0.6)) {
      return false;
    }
  }
  return true;
}

function applyBackingAndAlignment(lines: LyricLine[]): LyricLine[] {
  const out: LyricLine[] = [];
  for (const line of lines) {
    const extracted = extractBackingFromText(line.text || '');
    const bg = [...(line.bg || []), ...extracted.bg];
    const lead = extracted.lead;
    if (!lead) {
      if (bg.length > 0 && out.length > 0) {
        const prev = out[out.length - 1];
        prev.bg = [...(prev.bg || []), ...bg];
      }
      continue;
    }
    out.push({
      ...line,
      text: lead,
      ...(bg.length > 0 ? { bg } : {}),
    });
  }
  return out;
}

export function parseLrcText(lrcText: string): LyricLine[] {
  if (!lrcText) return [];
  const raw: Array<{ start: number; text: string; rawContent: string; agent?: string }> = [];
  const regex = /\[(\d{1,2}):(\d{2})(?:[.:](\d{2,3}))?\]/g;
  for (const rawLine of String(lrcText).split(/\r?\n/)) {
    const line = rawLine.trimEnd();
    if (!line) continue;
    if (/^\[(ti|ar|al|by|offset|length|re|ve|tool|au|id|isrc):/i.test(line)) continue;
    const matches = Array.from(line.matchAll(regex));
    if (matches.length === 0) continue;
    let content = line.replace(regex, '').trim();
    let agent: string | undefined;
    const agentTag = /^\[(v\d+|agent:[^\]]+)\]\s*/i.exec(line);
    if (agentTag && matches.length === 0) {
      agent = agentTag[1];
    }
    const leadingVoice = /^(v\d+)\s*[:：]\s*/i.exec(content);
    if (leadingVoice) {
      agent = leadingVoice[1];
      content = content.slice(leadingVoice[0].length).trim();
    }
    const inlineAgentTag = /^\[(v\d+)\]\s*/i.exec(content);
    if (inlineAgentTag) {
      agent = inlineAgentTag[1];
      content = content.slice(inlineAgentTag[0].length).trim();
    }
    if (!content) continue;
    for (const m of matches) {
      const minutes = parseInt(m[1], 10);
      const seconds = parseInt(m[2], 10);
      const frac = m[3] || '0';
      const ms = frac.length === 2 ? parseInt(frac, 10) * 10 : parseInt(frac, 10);
      raw.push({
        start: minutes * 60 + seconds + ms / 1000,
        text: content,
        rawContent: content,
        agent,
      });
    }
  }
  raw.sort((a, b) => a.start - b.start);

  const baseLines: LyricLine[] = raw.map((item, idx) => {
    const hasWordTags = /<\d{1,2}:\d{2}(?:[.:]\d{2,3})?>/.test(item.rawContent);
    const nextStart = raw[idx + 1] ? raw[idx + 1].start : item.start + 5;
    if (hasWordTags) {
      const words = parseLrcWordTags(item.rawContent, item.start, nextStart);
      return {
        text: stripLrcWordTags(item.rawContent),
        start: item.start,
        end: nextStart,
        ...(words.length > 0 ? { words } : {}),
        ...(item.agent ? { agent: item.agent } : {}),
      };
    }
    return {
      text: item.text,
      start: item.start,
      end: nextStart,
      ...(item.agent ? { agent: item.agent } : {}),
    };
  });

  // Duet alignment for voice-tagged LRC lines (v1/v2 tags).
  const agents = baseLines.map((l) => l.agent);
  const hasAgent = agents.some(Boolean);
  if (hasAgent) {
    let lastVoice: string | null = null;
    let left = true;
    baseLines.forEach((line) => {
      if (!line.agent) {
        line.align = 'center';
        return;
      }
      if (lastVoice === null) {
        left = line.agent !== 'v2';
      } else if (line.agent !== lastVoice) {
        left = !left;
      }
      lastVoice = line.agent;
      line.align = left ? 'left' : 'right';
    });
    const placed = baseLines.filter((l) => l.agent).length;
    const rightward = baseLines.filter((l) => l.align === 'right').length;
    if (placed > 0 && rightward / placed >= 0.85) {
      baseLines.forEach((line) => {
        if (line.align === 'left') line.align = 'right';
        else if (line.align === 'right') line.align = 'left';
      });
    }
  }

  return applyBackingAndAlignment(baseLines);
}

export function plainToLines(plainText: string, startOffset = 0): LyricLine[] {
  return String(plainText || '')
    .split(/\r?\n/)
    .map((l) => l.trim())
    .filter(Boolean)
    .map((text, i) => ({ text, start: startOffset + i * 4, end: startOffset + (i + 1) * 4 }));
}

function parseTtmlTime(raw: string): number | null {
  const t = raw.trim();
  if (/^\d+(\.\d+)?$/.test(t)) return parseFloat(t);
  const parts = t.split(':').map((p) => parseFloat(p));
  if (parts.some((n) => Number.isNaN(n))) return null;
  if (parts.length === 2) return parts[0] * 60 + parts[1];
  if (parts.length === 3) return parts[0] * 3600 + parts[1] * 60 + parts[2];
  return null;
}

/** Converts TTML timed <p> lines to synced LRC text. */
export function parseTtmlToLrc(ttml: string): string {
  if (!ttml) return '';
  const out: Array<{ time: number; text: string }> = [];
  const pRegex = /<p\b([^>]*)>([\s\S]*?)<\/p>/gi;
  let match: RegExpExecArray | null;
  while ((match = pRegex.exec(String(ttml))) !== null) {
    const attrs = match[1] || '';
    const beginMatch = attrs.match(/\bbegin\s*=\s*"([^"]+)"/i);
    if (!beginMatch) continue;
    const time = parseTtmlTime(beginMatch[1]);
    if (time === null || time < 0) continue;
    const text = decodeHtmlEntities(
      match[2]
        .replace(/<br\s*\/?>/gi, ' ')
        .replace(/<[^>]+>/g, '')
    ).replace(/\s+/g, ' ').trim();
    if (!text) continue;
    out.push({ time, text });
  }
  out.sort((a, b) => a.time - b.time);
  const fmt = (sec: number) => {
    const totalCs = Math.round(sec * 100);
    const mm = Math.floor(totalCs / 6000);
    const ss = Math.floor((totalCs % 6000) / 100);
    const cs = totalCs % 100;
    return `[${String(mm).padStart(2, '0')}:${String(ss).padStart(2, '0')}.${String(cs).padStart(2, '0')}]`;
  };
  return out.map((l) => `${fmt(l.time)}${l.text}`).join('\n');
}

/** Sliding-window token limiter (25 req/min for SimpMusic). */
export class SlidingWindowRateLimiter {
  private timestamps: number[] = [];
  constructor(
    private readonly maxRequests = 25,
    private readonly windowMs = 60_000,
    private readonly now: () => number = () => Date.now()
  ) {}

  public canAcquire(): boolean {
    const now = this.now();
    this.timestamps = this.timestamps.filter((t) => now - t < this.windowMs);
    return this.timestamps.length < this.maxRequests;
  }

  public tryAcquire(): boolean {
    if (!this.canAcquire()) return false;
    this.timestamps.push(this.now());
    return true;
  }

  public async waitForSlot(): Promise<void> {
    while (!this.tryAcquire()) {
      const now = this.now();
      const oldest = this.timestamps[0] ?? now;
      const wait = Math.max(10, this.windowMs - (now - oldest) + 5);
      await new Promise((r) => setTimeout(r, wait));
    }
  }
}

type FetchLike = (input: any, init?: any) => Promise<any>;

interface WaterfallFetchParams {
  title: string;
  artist?: string;
  duration?: number;
  videoId?: string;
  album?: string;
  isrc?: string;
  localPath?: string;
  trackId: string;
  signal?: AbortSignal;
  sourceUrlHint?: string;
}

function isTauriRuntime(): boolean {
  if (typeof window === 'undefined') return false;
  const w = window as any;
  return Boolean(w.__TAURI_INTERNALS__ || w.__TAURI__);
}

async function invokeRust<T>(cmd: string, args: Record<string, any>): Promise<T | null> {
  if (!isTauriRuntime()) return null;
  try {
    const core = await import('@tauri-apps/api/core');
    return await core.invoke<T>(cmd, args);
  } catch {
    return null;
  }
}

async function resolveDefaultFetch(): Promise<FetchLike> {
  if (isTauriRuntime()) {
    try {
      const mod = await import('@tauri-apps/plugin-http');
      if (mod?.fetch) {
        return (input: any, init?: any) => {
          const url = typeof input === 'string' ? input : String(input?.url || input);
          return mod.fetch(url, init);
        };
      }
    } catch {
      // fall through to global fetch
    }
  }
  return ((...args: any[]) => (globalThis.fetch as any)(...args)) as FetchLike;
}

function decodeBase64Utf8(b64: string): string {
  try {
    const clean = String(b64 || '').replace(/\s+/g, '');
    if (typeof atob === 'function') {
      const binary = atob(clean);
      const bytes = new Uint8Array(binary.length);
      for (let i = 0; i < binary.length; i++) bytes[i] = binary.charCodeAt(i);
      if (typeof TextDecoder !== 'undefined') {
        return new TextDecoder('utf-8').decode(bytes);
      }
      let out = '';
      for (let i = 0; i < bytes.length; i++) out += String.fromCharCode(bytes[i]);
      return out;
    }
    return '';
  } catch {
    return '';
  }
}

function readLastGoodMirror(): string | null {
  if (typeof localStorage === 'undefined') return null;
  try {
    const stored = localStorage.getItem(LAST_GOOD_MIRROR_KEY);
    if (stored && LYRICSPLUS_MIRRORS.includes(stored)) return stored;
  } catch {}
  return null;
}

function writeLastGoodMirror(base: string): void {
  if (typeof localStorage === 'undefined') return;
  try {
    localStorage.setItem(LAST_GOOD_MIRROR_KEY, base);
  } catch {}
}

function isAborted(signal?: AbortSignal): boolean {
  return Boolean(signal && signal.aborted);
}

export class LyricsWaterfall {
  private cache = new Map<string, LyricsPayload>();
  private negative = new Map<string, number>();
  private etags = new Map<string, string>();
  private limiter: SlidingWindowRateLimiter;
  private fetchImpl: FetchLike;
  private readonly customFetch: boolean;

  constructor(
    fetchImpl?: FetchLike,
    private readonly nativeLyricsFetcher?: (videoId: string) => Promise<string | null>,
    limiter?: SlidingWindowRateLimiter,
    private readonly isOfflineFn?: () => boolean
  ) {
    this.customFetch = Boolean(fetchImpl);
    this.fetchImpl = fetchImpl || ((...args: any[]) => (globalThis.fetch as any)(...args)) as FetchLike;
    this.limiter = limiter || new SlidingWindowRateLimiter(25, 60_000);
    if (typeof localStorage !== 'undefined') {
      try {
        const raw = localStorage.getItem(LOCAL_CACHE_KEY);
        if (raw) {
          const entries = JSON.parse(raw) as Record<string, LyricsPayload>;
          for (const [k, v] of Object.entries(entries)) this.cache.set(k, v);
        }
      } catch {}
    }
  }

  private async getFetch(): Promise<FetchLike> {
    if (!this.customFetch) {
      const resolved = await resolveDefaultFetch().catch(() => this.fetchImpl);
      if (resolved) this.fetchImpl = resolved;
    }
    return this.fetchImpl;
  }

  public cacheKeyFor(title: string, artist?: string, duration?: number): string {
    return `${normalizeCompareText(normalizeLyricsTitle(title))}|${normalizeCompareText(extractPrimaryArtist(artist))}|${Math.floor(duration || 0)}`;
  }

  private cacheKey(title: string, artist?: string, duration?: number): string {
    return this.cacheKeyFor(title, artist, duration);
  }

  private persistCache(): void {
    if (typeof localStorage === 'undefined') return;
    try {
      const obj: Record<string, LyricsPayload> = {};
      let i = 0;
      for (const [k, v] of this.cache.entries()) {
        if (i++ >= 200) break;
        obj[k] = v;
      }
      localStorage.setItem(LOCAL_CACHE_KEY, JSON.stringify(obj));
    } catch {}
  }

  public clearMemoryCaches(): void {
    this.cache.clear();
    this.negative.clear();
    this.etags.clear();
  }

  private isOffline(): boolean {
    if (this.isOfflineFn) {
      try {
        if (this.isOfflineFn()) return true;
      } catch {}
    }
    try {
      if (useOfflineModeStore.getState().effectiveOfflineMode) return true;
    } catch {}
    return false;
  }

  private async getText(url: string, headers?: Record<string, string>, timeoutMs = 5000, signal?: AbortSignal): Promise<string | null> {
    if (isAborted(signal)) return null;
    const controller = typeof AbortController !== 'undefined' ? new AbortController() : null;
    const timer = setTimeout(() => controller?.abort(), timeoutMs);
    const onOuterAbort = () => controller?.abort();
    signal?.addEventListener?.('abort', onOuterAbort, { once: true });
    try {
      const f = await this.getFetch();
      const res = await f(url, {
        headers,
        signal: controller?.signal,
      });
      if (!res || !res.ok) return null;
      return await res.text();
    } catch {
      return null;
    } finally {
      clearTimeout(timer);
      signal?.removeEventListener?.('abort', onOuterAbort);
    }
  }

  private async getJson(url: string, headers?: Record<string, string>, timeoutMs = 4500, signal?: AbortSignal): Promise<any | null> {
    if (isAborted(signal)) return null;
    const controller = typeof AbortController !== 'undefined' ? new AbortController() : null;
    const timer = setTimeout(() => controller?.abort(), timeoutMs);
    const onOuterAbort = () => controller?.abort();
    signal?.addEventListener?.('abort', onOuterAbort, { once: true });
    try {
      const f = await this.getFetch();
      const res = await f(url, {
        headers,
        signal: controller?.signal,
      });
      if (!res || !res.ok) return null;
      return await res.json();
    } catch {
      return null;
    } finally {
      clearTimeout(timer);
      signal?.removeEventListener?.('abort', onOuterAbort);
    }
  }

  private makePayload(
    trackId: string,
    lines: LyricLine[],
    sync: boolean,
    source: LyricsSource,
    submitter?: string,
    sourceUrl?: string,
    wordSynced = false
  ): LyricsPayload {
    return {
      trackId,
      isLineSynced: sync,
      isWordSynced: wordSynced || lines.some((l) => Boolean(l.words && l.words.length > 0)),
      lyrics: lines,
      source,
      submitter,
      sourceUrl,
    };
  }

  private ttmlPayload(trackId: string, ttml: string, source: LyricsSource, submitter?: string, sourceUrl?: string): LyricsPayload | null {
    const parsed = parseTtmlLyrics(ttml);
    if (parsed.lines.length === 0) return null;
    const cleaned = stripCreditAndStubLines(parsed.lines);
    if (cleaned.length === 0) return null;
    return this.makePayload(trackId, cleaned, true, source, submitter, sourceUrl, parsed.hasWordSync);
  }

  private store(key: string, payload: LyricsPayload): LyricsPayload {
    this.cache.set(key, payload);
    this.persistCache();
    void this.persistSqliteCache(key, payload);
    return payload;
  }

  private async persistSqliteCache(key: string, payload: LyricsPayload): Promise<void> {
    if (!isTauriRuntime()) return;
    try {
      await invokeRust('lyrics_cache_set', {
        trackId: key,
        lyricsJson: JSON.stringify(payload),
      });
    } catch {}
  }

  private isNegative(key: string): boolean {
    const stamp = this.negative.get(key);
    if (!stamp) return false;
    if (Date.now() - stamp > NEGATIVE_CACHE_TTL_MS) {
      this.negative.delete(key);
      return false;
    }
    return true;
  }

  /** Tier 1: Sidecar .lrc, embedded tags and local SQLite cached lyrics (zero network). */
  private async tryLocalTier(params: WaterfallFetchParams, key: string): Promise<LyricsPayload | null> {
    if (params.localPath && isTauriRuntime()) {
      const local = await invokeRust<any>('read_local_lyrics', { filePath: params.localPath });
      if (local && (local.lrc || local.plain)) {
        const source: LyricsSource = local.origin === 'sidecar' ? 'sidecar' : 'embedded';
        if (local.synced && local.lrc) {
          let lines = parseLrcText(String(local.lrc));
          lines = stripCreditAndStubLines(lines);
          if (lines.length > 0) {
            return this.makePayload(params.trackId, lines, true, source);
          }
        }
        if (local.plain) {
          const plainLines = plainToLines(String(local.plain)).filter((l) => !isInstrumentalStubText(l.text));
          if (plainLines.length > 0) {
            return this.makePayload(params.trackId, plainLines, false, source);
          }
        }
      }
    }

    if (isTauriRuntime()) {
      const cachedRaw = await invokeRust<string>('lyrics_cache_get', { trackId: key });
      if (cachedRaw) {
        try {
          const parsed = JSON.parse(cachedRaw) as LyricsPayload;
          if (parsed && Array.isArray(parsed.lyrics) && parsed.lyrics.length > 0) {
            this.cache.set(key, parsed);
            return parsed;
          }
        } catch {}
      }
    }
    return null;
  }

  /** Tier 2: BiniLyrics 2.5s ISRC pre-pass. */
  private async tryBiniLyrics(params: WaterfallFetchParams): Promise<{ isrc?: string; payload?: LyricsPayload }> {
    const cleanTitle = normalizeLyricsTitle(params.title);
    const primaryArtist = extractPrimaryArtist(params.artist);
    if (!cleanTitle || !primaryArtist) return {};
    let url = `https://lyrics-api.binimum.org/?track=${encodeURIComponent(cleanTitle)}&artist=${encodeURIComponent(primaryArtist)}`;
    if (params.duration && params.duration > 0) url += `&duration=${Math.floor(params.duration)}`;
    if (params.album) url += `&album=${encodeURIComponent(params.album)}`;
    const json = await this.getJson(
      url,
      { Accept: 'application/json', 'User-Agent': RUST_LYRICS_UA },
      BINI_ISRC_TIMEOUT_MS,
      params.signal
    );
    const results: any[] = Array.isArray(json?.results) ? json.results : [];
    for (const item of results.slice(0, 3)) {
      if (!item) continue;
      if (
        !passesStrictValidation({
          title: params.title,
          artist: params.artist,
          duration: params.duration,
          candidateTitle: item.track_name || item.trackName || item.title,
          candidateArtist: item.artist_name || item.artistName || item.artist,
          candidateDuration: item.duration ? Number(item.duration) : undefined,
        })
      ) {
        continue;
      }
      const isrc = typeof item.isrc === 'string' ? item.isrc.trim() : undefined;
      const lyricsUrl = typeof item.lyricsUrl === 'string' ? item.lyricsUrl : undefined;
      if (lyricsUrl) {
        const ttml = await this.getText(lyricsUrl, { 'User-Agent': RUST_LYRICS_UA }, 3500, params.signal);
        if (ttml && ttml.includes('<')) {
          const payload = this.ttmlPayload(params.trackId, ttml, 'binilyrics', undefined, 'https://lyrics.binimum.org');
          if (payload) return { isrc, payload };
        }
      }
      return { isrc };
    }
    return {};
  }

  /** Tier 3: LrcRed Apple Music TTML via ISRC, then search. */
  private async tryLrcRed(params: WaterfallFetchParams): Promise<LyricsPayload | null> {
    const headers = {
      Accept: 'application/json, application/ttml+xml, text/xml, */*',
      'User-Agent': 'MELO/1.0 (https://github.com/vedchatvani07/music-player)',
      'X-Client-ID': 'MELO/1.0',
    };
    const fetchTtmlByIsrc = async (isrc?: string): Promise<LyricsPayload | null> => {
      if (!isrc) return null;
      const ttml = await this.getText(
        `https://lrc.red/s/${encodeURIComponent(isrc)}.ttml`,
        headers,
        4500,
        params.signal
      );
      if (!ttml || !ttml.includes('<')) return null;
      return this.ttmlPayload(params.trackId, ttml, 'lrcred', undefined, 'https://lrc.red');
    };

    if (params.isrc) {
      const direct = await fetchTtmlByIsrc(params.isrc);
      if (direct) return direct;
    }
    if (isAborted(params.signal)) return null;

    const q = [normalizeLyricsTitle(params.title), extractPrimaryArtist(params.artist)].filter(Boolean).join(' ');
    const json = await this.getJson(
      `https://lrc.red/search.json?q=${encodeURIComponent(q)}`,
      headers,
      4500,
      params.signal
    );
    const hits: any[] = Array.isArray(json?.hits) ? json.hits : [];
    for (const hit of hits.slice(0, 5)) {
      if (!hit) continue;
      const valid = passesStrictValidation({
        title: params.title,
        artist: params.artist,
        duration: params.duration,
        candidateTitle: hit.title,
        candidateArtist: hit.artist,
        candidateDuration: hit.duration ? Number(hit.duration) : undefined,
      });
      if (!valid) continue;
      const payload = await fetchTtmlByIsrc(typeof hit.isrc === 'string' ? hit.isrc : undefined);
      if (payload) return payload;
      if (isAborted(params.signal)) return null;
    }
    return null;
  }

  private parseLyricsPlusResponse(json: any, trackId: string, base: string): LyricsPayload | null {
    if (!json || typeof json !== 'object') return null;
    if (typeof json.ttml === 'string' && json.ttml.includes('<')) {
      return this.ttmlPayload(trackId, json.ttml, 'lyricsplus', undefined, base);
    }
    const meta = json.metadata || {};
    const linesRaw: any[] = Array.isArray(json.lyrics) ? json.lyrics : [];
    if (linesRaw.length === 0) {
      const lrc = json.lrc || json.syncedLyrics || (typeof json.lyrics === 'string' ? json.lyrics : '');
      if (typeof lrc === 'string' && lrc.trim()) {
        const parsed = parseLrcText(lrc);
        if (parsed.length > 0) return this.makePayload(trackId, parsed, true, 'lyricsplus', undefined, base);
      }
      const plain = json.plainLyrics || json.plain;
      if (typeof plain === 'string' && plain.trim()) {
        return this.makePayload(trackId, plainToLines(plain), false, 'lyricsplus', undefined, base);
      }
      return null;
    }

    const lines: LyricLine[] = [];
    let hasWord = false;
    for (const item of linesRaw) {
      if (!item) continue;
      const textRaw = String(item.text || item.line || '').trim();
      if (!textRaw) continue;
      const startMs = Number(item.time ?? item.startMs ?? item.start ?? 0);
      const durMs = Number(item.duration ?? item.endMs ?? 0);
      const start = startMs > 10000 ? startMs / 1000 : startMs;
      let end = durMs > 0 ? (durMs > 10000 ? durMs / 1000 : start + durMs) : start + 5;
      if (end <= start) end = start + 5;

      let words: WordSync[] | undefined;
      const syllabus = Array.isArray(item.syllabus) ? item.syllabus : [];
      if (syllabus.length > 0) {
        hasWord = true;
        const built: WordSync[] = [];
        const syllables: Array<{ text: string; start: number; end: number }> = [];
        for (const syl of syllabus) {
          const sText = String(syl?.text || '');
          if (!sText) continue;
          const sStartRaw = Number(syl.time ?? 0);
          const sDurRaw = Number(syl.duration ?? 0);
          const sStart = sStartRaw > 10000 ? sStartRaw / 1000 : sStartRaw;
          const sEnd = sDurRaw > 0 ? (sDurRaw > 10000 ? sDurRaw / 1000 : sStart + sDurRaw) : sStart + 0.3;
          syllables.push({ text: sText, start: sStart, end: sEnd > sStart ? sEnd : sStart + 0.1 });
        }
        // Glue adjacent syllables without whitespace into one cohesive word.
        let buf = '';
        let bufStart = 0;
        let bufEnd = 0;
        let bufSyls: Array<{ text: string; start: number; end: number }> = [];
        const flush = () => {
          const wText = buf.trim();
          if (wText) {
            built.push({
              word: wText,
              start: bufStart,
              end: bufEnd > bufStart ? bufEnd : bufStart + 0.12,
              ...(bufSyls.length > 1 ? { syllables: bufSyls } : {}),
            });
          }
          buf = '';
          bufSyls = [];
          bufStart = 0;
          bufEnd = 0;
        };
        for (const s of syllables) {
          if (/^\s/.test(s.text)) flush();
          if (!buf) bufStart = s.start;
          const trimmed = s.text.trim();
          if (!trimmed) {
            if (buf) flush();
            continue;
          }
          buf += trimmed;
          bufSyls.push({ ...s, text: trimmed });
          if (s.end > bufEnd) bufEnd = s.end;
          if (/\s$/.test(s.text)) flush();
        }
        flush();
        if (built.length > 0) words = built;
      }
      const extracted = extractBackingFromText(textRaw);
      const singer = item.element?.singer;
      lines.push({
        text: extracted.lead || textRaw,
        start,
        end,
        ...(words ? { words } : {}),
        ...(extracted.bg.length > 0 ? { bg: extracted.bg } : {}),
        ...(singer === 'v1' ? { align: 'left' as LyricAlignment, agent: 'v1' } :
          singer === 'v2' ? { align: 'right' as LyricAlignment, agent: 'v2' } :
          singer === 'v1000' ? { align: 'center' as LyricAlignment, agent: 'v1000' } : {}),
      });
    }
    if (lines.length === 0) return null;
    lines.sort((a, b) => a.start - b.start);
    for (let i = 0; i < lines.length; i++) {
      const next = lines[i + 1];
      if (next && next.start > lines[i].start) lines[i].end = Math.max(lines[i].end, next.start);
    }
    const cleaned = stripCreditAndStubLines(lines);
    if (cleaned.length === 0) return null;
    const type = String(json.type || '').toLowerCase();
    return this.makePayload(trackId, cleaned, true, 'lyricsplus', undefined, base, hasWord || type.includes('word'));
  }

  /** Tier 4: LyricsPlus 6-mirror concurrent race with sticky lastGood preference. */
  private async tryLyricsPlus(params: WaterfallFetchParams): Promise<LyricsPayload | null> {
    const lastGood = readLastGoodMirror();
    const ordered = lastGood
      ? [lastGood, ...LYRICSPLUS_MIRRORS.filter((m) => m !== lastGood)]
      : [...LYRICSPLUS_MIRRORS];
    let query = `title=${encodeURIComponent(normalizeLyricsTitle(params.title))}&artist=${encodeURIComponent(extractPrimaryArtist(params.artist))}`;
    if (params.duration && params.duration > 0) query += `&duration=${Math.floor(params.duration)}`;
    if (params.album) query += `&album=${encodeURIComponent(params.album)}`;
    if (params.isrc) query += `&isrc=${encodeURIComponent(params.isrc)}`;

    const controllers: AbortController[] = [];
    const outer = params.signal;
    let abortedAll = false;

    const abortAll = () => {
      abortedAll = true;
      controllers.forEach((c) => {
        try {
          c.abort();
        } catch {}
      });
    };
    const onOuterAbort = () => abortAll();
    outer?.addEventListener?.('abort', onOuterAbort, { once: true });

    let bestPlain: LyricsPayload | null = null;
    try {
      const race = ordered.map(async (base) => {
        const controller = typeof AbortController !== 'undefined' ? new AbortController() : null;
        if (controller) controllers.push(controller);
        const timer = setTimeout(() => {
          try {
            controller?.abort();
          } catch {}
        }, 5000);
        try {
          const f = await this.getFetch();
          const res = await f(`${base}/v2/lyrics/get?${query}`, {
            headers: { Accept: 'application/json' },
            signal: controller?.signal,
          });
          if (!res || !res.ok) return null;
          const json = await res.json();
          if (abortedAll) return null;
          const payload = this.parseLyricsPlusResponse(json, params.trackId, base);
          if (!payload) return null;
          if (!payload.isLineSynced) {
            if (!bestPlain) bestPlain = payload;
            return null;
          }
          writeLastGoodMirror(base);
          return payload;
        } catch {
          return null;
        } finally {
          clearTimeout(timer);
          controller?.abort();
        }
      });

      const winner = await new Promise<LyricsPayload | null>((resolve) => {
        let pending = race.length;
        let settled = false;
        if (pending === 0) {
          resolve(null);
          return;
        }
        race.forEach((p) => {
          p.then((result) => {
            if (settled) return;
            if (result) {
              settled = true;
              abortAll();
              resolve(result);
              return;
            }
            pending--;
            if (pending <= 0) {
              settled = true;
              resolve(null);
            }
          }).catch(() => {
            pending--;
            if (!settled && pending <= 0) {
              settled = true;
              resolve(null);
            }
          });
        });
      });

      return winner || bestPlain;
    } finally {
      outer?.removeEventListener?.('abort', onOuterAbort);
      abortAll();
    }
  }

  /** Tier 5a: Unison API with LRC / plain / TTML and ETag support. */
  private async tryUnison(params: WaterfallFetchParams): Promise<LyricsPayload | null> {
    const cleanTitle = normalizeLyricsTitle(params.title);
    const primary = extractPrimaryArtist(params.artist);
    const url = params.videoId
      ? `https://unison.mrbot.uk/api/lyrics?v=${encodeURIComponent(params.videoId)}`
      : `https://unison.mrbot.uk/api/lyrics?song=${encodeURIComponent(cleanTitle)}&artist=${encodeURIComponent(primary)}`;
    const headers: Record<string, string> = { Accept: 'application/json' };
    const priorEtag = this.etags.get(url);
    if (priorEtag) headers['If-None-Match'] = priorEtag;
    try {
      const f = await this.getFetch();
      const controller = typeof AbortController !== 'undefined' ? new AbortController() : null;
      const timer = setTimeout(() => controller?.abort(), 4500);
      let res: any;
      try {
        res = await f(url, { headers, signal: controller?.signal });
      } finally {
        clearTimeout(timer);
      }
      const etag = res?.headers?.get?.('etag');
      if (etag) this.etags.set(url, etag);
      if (!res || !res.ok) return null;
      const json: any = await res.json();
      const data = json?.data && typeof json.data === 'object' ? json.data : json;
      const meta = data?.metadata || data;
      const submitter = data?.submitter || data?.submittedBy || meta?.submitter || json?.submitter || undefined;

      const ttml = data?.ttml || data?.lyrics?.ttml || json?.ttml;
      const lrc = data?.lrc || data?.syncedLyrics || data?.lyrics?.lrc || data?.lyrics?.synced;
      const plain = data?.plain || data?.plainLyrics || data?.lyrics?.plain || data?.lyrics?.text;

      if (ttml && typeof ttml === 'string') {
        const payload = this.ttmlPayload(params.trackId, ttml, 'unison', submitter, 'https://unison.mrbot.uk');
        if (payload) return payload;
      }
      if (lrc && typeof lrc === 'string') {
        const lines = stripCreditAndStubLines(parseLrcText(lrc));
        if (lines.length > 0) return this.makePayload(params.trackId, lines, true, 'unison', submitter, 'https://unison.mrbot.uk');
      }
      if (plain && typeof plain === 'string' && plain.trim()) {
        return this.makePayload(params.trackId, plainToLines(plain), false, 'unison', submitter, 'https://unison.mrbot.uk');
      }
    } catch {}
    return null;
  }

  /** Tier 5b: LRCLIB exact get then search. */
  private async tryLrclib(params: WaterfallFetchParams): Promise<{ synced?: LyricsPayload; plain?: LyricsPayload }> {
    const cleanTitle = normalizeLyricsTitle(params.title);
    const exactArtist = normalizeExactArtist(params.artist);
    const primaryArtist = extractPrimaryArtist(params.artist);
    const out: { synced?: LyricsPayload; plain?: LyricsPayload } = {};

    let getUrl = `https://lrclib.net/api/get?track_name=${encodeURIComponent(cleanTitle)}`;
    if (exactArtist) getUrl += `&artist_name=${encodeURIComponent(exactArtist)}`;
    if (params.duration && params.duration > 0) getUrl += `&duration=${Math.floor(params.duration)}`;
    const exact = await this.getJson(getUrl, { 'User-Agent': RUST_LYRICS_UA }, 4500, params.signal);
    if (exact) {
      const valid = passesStrictValidation({
        title: params.title,
        artist: params.artist,
        duration: params.duration,
        candidateTitle: exact.trackName || exact.name,
        candidateArtist: exact.artistName,
        candidateDuration: exact.duration,
      });
      if (valid) {
        if (exact.syncedLyrics) {
          const lines = stripCreditAndStubLines(parseLrcText(exact.syncedLyrics));
          if (lines.length > 0) {
            out.synced = this.makePayload(params.trackId, lines, true, 'lrclib', exact.submitter || undefined, 'https://lrclib.net');
            return out;
          }
        }
        if (exact.plainLyrics) {
          out.plain = this.makePayload(params.trackId, plainToLines(exact.plainLyrics), false, 'lrclib', exact.submitter || undefined, 'https://lrclib.net');
        }
      }
    }

    const query = [cleanTitle, primaryArtist].filter(Boolean).join(' ');
    const results = await this.getJson(
      `https://lrclib.net/api/search?q=${encodeURIComponent(query)}`,
      { 'User-Agent': RUST_LYRICS_UA },
      4500,
      params.signal
    );
    if (Array.isArray(results)) {
      const validated = results.filter((r: any) =>
        passesStrictValidation({
          title: params.title,
          artist: params.artist,
          duration: params.duration,
          candidateTitle: r.trackName || r.name,
          candidateArtist: r.artistName,
          candidateDuration: r.duration,
        })
      );
      const synced = validated.find((r: any) => r.syncedLyrics && stripCreditAndStubLines(parseLrcText(r.syncedLyrics)).length > 0);
      if (synced) {
        out.synced = this.makePayload(
          params.trackId,
          stripCreditAndStubLines(parseLrcText(synced.syncedLyrics)),
          true,
          'lrclib',
          synced.submitter || undefined,
          'https://lrclib.net'
        );
        return out;
      }
      const plain = validated.find((r: any) => r.plainLyrics);
      if (!out.plain && plain) {
        out.plain = this.makePayload(params.trackId, plainToLines(plain.plainLyrics), false, 'lrclib', plain.submitter || undefined, 'https://lrclib.net');
      }
    }
    return out;
  }

  /** Tier 5c: SimpMusic lyrics API with 25 req/min token bucket. */
  private async trySimpMusic(params: WaterfallFetchParams): Promise<LyricsPayload | null> {
    if (!this.limiter.canAcquire()) return null;
    const cleanTitle = normalizeLyricsTitle(params.title);
    const primary = extractPrimaryArtist(params.artist);

    if (params.videoId && this.limiter.tryAcquire()) {
      const json = await this.getJson(`https://api-lyrics.simpmusic.org/v1/${encodeURIComponent(params.videoId)}`, undefined, 4500, params.signal);
      const data = json?.data && typeof json.data === 'object' ? json.data : json;
      const candidate = this.parseSimpMusicCandidate(data, params.trackId);
      if (candidate) return candidate;
    }

    if (!this.limiter.tryAcquire()) return null;
    const q = [cleanTitle, primary].filter(Boolean).join(' ');
    const search = await this.getJson(`https://api-lyrics.simpmusic.org/v1/search?q=${encodeURIComponent(q)}&limit=5`, undefined, 4500, params.signal);
    const items: any[] = Array.isArray(search) ? search : search?.data?.results || search?.results || search?.data || [];
    if (Array.isArray(items)) {
      for (const item of items.slice(0, 5)) {
        const candidateTitle = item?.title || item?.trackName || item?.song || cleanTitle;
        const candidateArtist = item?.artist || item?.artistName || item?.artists;
        const candidateDuration = item?.duration ? Number(item.duration) / (Number(item.duration) > 1000 ? 1000 : 1) : undefined;
        if (
          item?.trackName &&
          !passesStrictValidation({
            title: params.title,
            artist: params.artist,
            duration: params.duration,
            candidateTitle,
            candidateArtist,
            candidateDuration,
          })
        ) {
          continue;
        }
        const parsed = this.parseSimpMusicCandidate(item, params.trackId);
        if (parsed) return parsed;
      }
    }
    return null;
  }

  private parseSimpMusicCandidate(item: any, trackId: string): LyricsPayload | null {
    if (!item || typeof item !== 'object') return null;
    const d = item.data && typeof item.data === 'object' ? item.data : item;
    const submitter = d.contributor || d.submitter || d.contributedBy || item.contributor || undefined;
    const lrc = d.syncedLyrics || d.richSyncLyrics || d.lrc || d.synced || undefined;
    if (typeof lrc === 'string') {
      const lines = stripCreditAndStubLines(parseLrcText(lrc));
      if (lines.length > 0) return this.makePayload(trackId, lines, true, 'simpmusic', submitter, 'https://simpmusic.org');
    }
    const plain = d.plainLyrics || d.plainLyric || d.lyrics || item.plainLyrics;
    if (typeof plain === 'string' && plain.trim()) {
      return this.makePayload(trackId, plainToLines(plain), false, 'simpmusic', submitter, 'https://simpmusic.org');
    }
    return null;
  }

  /** Tier 6: KuGou with instrumental guard and credit line stripping. */
  private async tryKuGou(params: WaterfallFetchParams): Promise<LyricsPayload | null> {
    const keyword = [normalizeLyricsTitle(params.title), extractPrimaryArtist(params.artist)].filter(Boolean).join(' ');
    if (!keyword) return null;
    const durationMs = params.duration && params.duration > 0 ? Math.round(params.duration * 1000) : 0;
    const headers = { Accept: 'application/json', 'User-Agent': RUST_LYRICS_UA };

    interface Candidate {
      id: string;
      accesskey: string;
      song?: string;
      singer?: string;
      duration?: number;
      score?: number;
    }
    const candidates: Candidate[] = [];

    const kugouSearch = await this.getJson(
      `https://mobileservice.kugou.com/api/v3/search/song?version=9108&plat=0&pagesize=8&showtype=0&keyword=${encodeURIComponent(keyword)}`,
      headers,
      4500,
      params.signal
    );
    const info: any[] = Array.isArray(kugouSearch?.data?.info) ? kugouSearch.data.info : [];
    for (const song of info.slice(0, 3)) {
      if (!song?.hash) continue;
      const candDur = Number(song.duration) || 0;
      if (params.duration && params.duration > 0 && candDur > 0 && Math.abs(candDur - params.duration) > 6) continue;
      const lyricSearch = await this.getJson(
        `https://lyrics.kugou.com/search?ver=1&man=yes&client=pc&hash=${encodeURIComponent(song.hash)}`,
        headers,
        4000,
        params.signal
      );
      const list: any[] = Array.isArray(lyricSearch?.candidates) ? lyricSearch.candidates : [];
      for (const c of list.slice(0, 4)) {
        if (!c?.id || !c?.accesskey) continue;
        candidates.push({
          id: String(c.id),
          accesskey: String(c.accesskey),
          song: c.song,
          singer: c.singer,
          duration: Number(c.duration) || 0,
          score: Number(c.score) || 0,
        });
      }
      if (candidates.length > 0) break;
    }

    if (candidates.length === 0) {
      const keywordSearch = await this.getJson(
        `https://lyrics.kugou.com/search?ver=1&man=yes&client=pc&keyword=${encodeURIComponent(keyword)}${durationMs > 0 ? `&duration=${durationMs}` : ''}`,
        headers,
        4500,
        params.signal
      );
      const list: any[] = Array.isArray(keywordSearch?.candidates) ? keywordSearch.candidates : [];
      for (const c of list.slice(0, 6)) {
        if (!c?.id || !c?.accesskey) continue;
        candidates.push({
          id: String(c.id),
          accesskey: String(c.accesskey),
          song: c.song,
          singer: c.singer,
          duration: Number(c.duration) || 0,
          score: Number(c.score) || 0,
        });
      }
    }

    if (candidates.length === 0) return null;

    candidates.sort((a, b) => {
      const aDurDiff = params.duration && a.duration ? Math.abs(a.duration / 1000 - params.duration) : 99;
      const bDurDiff = params.duration && b.duration ? Math.abs(b.duration / 1000 - params.duration) : 99;
      if (Math.abs(aDurDiff - bDurDiff) > 2) return aDurDiff - bDurDiff;
      return (b.score || 0) - (a.score || 0);
    });

    for (const cand of candidates.slice(0, 3)) {
      if (isAborted(params.signal)) return null;
      const dl = await this.getJson(
        `https://lyrics.kugou.com/download?ver=1&client=pc&id=${encodeURIComponent(cand.id)}&accesskey=${encodeURIComponent(cand.accesskey)}&fmt=lrc&charset=utf8`,
        headers,
        4500,
        params.signal
      );
      if (!dl || typeof dl.content !== 'string') continue;
      let text = '';
      try {
        text = decodeBase64Utf8(dl.content);
      } catch {
        text = '';
      }
      if (!text || !text.trim()) continue;
      text = text.replace(/\r/g, '');
      const rawLines = parseLrcText(text);
      if (rawLines.length === 0) {
        const plainText = text.replace(/\[[^\]]*\]/g, ' ').trim();
        if (!plainText || isInstrumentalStubText(plainText)) continue;
        const plainLines = plainToLines(plainText).filter((l) => !isInstrumentalStubText(l.text) && !isCreditBoilerplateLine(l.text));
        if (plainLines.length === 0) continue;
        return this.makePayload(params.trackId, plainLines, false, 'kugou', cand.singer || undefined, 'https://www.kugou.com');
      }
      // Instrumental guard: reject stub payloads and credit-only payloads.
      const allInstrumental =
        rawLines.length <= 2 && rawLines.every((l) => isInstrumentalStubText(l.text) || isCreditBoilerplateLine(l.text));
      if (allInstrumental) continue;
      const cleaned = stripCreditAndStubLines(rawLines);
      if (cleaned.length === 0) continue;
      const contentLines = cleaned.filter((l) => l.text.replace(/[^\p{L}\p{N}]/gu, '').length > 0);
      if (contentLines.length === 0) continue;
      return this.makePayload(params.trackId, cleaned, true, 'kugou', cand.singer || undefined, 'https://www.kugou.com');
    }
    return null;
  }

  /** Tier 7: YouTube Music InnerTube native lyrics (untimed/timed plain fallback). */
  private async tryYoutubeMusicNative(videoId: string | undefined, trackId: string): Promise<LyricsPayload | null> {
    if (this.nativeLyricsFetcher && videoId) {
      try {
        const text = await this.nativeLyricsFetcher(videoId);
        if (text && text.trim()) return this.makePayload(trackId, plainToLines(text), false, 'youtube_music');
      } catch {}
    }
    if (!videoId) return null;
    try {
      const context = {
        client: {
          clientName: 'WEB_REMIX',
          clientVersion: '1.20250101.01.00',
          hl: 'en',
          gl: 'US',
        },
      };
      const f = await this.getFetch();
      const nextRes = await f('https://music.youtube.com/youtubei/v1/next?prettyPrint=false', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json', Origin: 'https://music.youtube.com', Referer: 'https://music.youtube.com/' },
        body: JSON.stringify({ context, videoId }),
        signal: AbortSignal.timeout(4500),
      });
      if (!nextRes || !nextRes.ok) return null;
      const nextJson: any = await nextRes.json();
      let browseId: string | null = null;
      const findBrowse = (node: any) => {
        if (!node || browseId) return;
        if (Array.isArray(node)) {
          for (const n of node) findBrowse(n);
          return;
        }
        if (typeof node === 'object') {
          if (typeof node.browseId === 'string' && node.browseId.startsWith('MPLYt')) {
            browseId = node.browseId;
            return;
          }
          for (const v of Object.values(node)) findBrowse(v);
        }
      };
      findBrowse(nextJson);
      if (!browseId) return null;
      const browseRes = await f('https://music.youtube.com/youtubei/v1/browse?prettyPrint=false', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json', Origin: 'https://music.youtube.com', Referer: 'https://music.youtube.com/' },
        body: JSON.stringify({ context, browseId }),
        signal: AbortSignal.timeout(4500),
      });
      if (!browseRes || !browseRes.ok) return null;
      const browseJson: any = await browseRes.json();
      let lyricsText = '';
      const walk = (node: any) => {
        if (!node || lyricsText) return;
        if (Array.isArray(node)) {
          for (const n of node) walk(n);
          return;
        }
        if (typeof node === 'object') {
          if (typeof node.description === 'string' && node.description.length > 40) {
            lyricsText = node.description;
            return;
          }
          if (Array.isArray(node.runs) && node.text !== undefined) {
            const txt = node.runs.map((r: any) => r?.text || '').join('');
            if (txt.trim().length > 80) {
              lyricsText = txt;
              return;
            }
          }
          for (const v of Object.values(node)) walk(v);
        }
      };
      walk(browseJson);
      if (lyricsText.trim()) {
        return this.makePayload(trackId, plainToLines(lyricsText), false, 'youtube_music');
      }
    } catch {}
    return null;
  }

  private async fetchTextViaRust(url: string): Promise<string | null> {
    if (isTauriRuntime()) {
      const text = await invokeRust<string>('fetch_lyrics_text', { url });
      if (typeof text === 'string') return text;
      return null;
    }
    return this.getText(url, { 'User-Agent': RUST_LYRICS_UA }, 6000);
  }

  /** Tier 8: Genius last-resort plain text via non-browser Rust HTTP client (UA "MELO"). */
  private async tryGenius(params: WaterfallFetchParams): Promise<LyricsPayload | null> {
    const query = [normalizeLyricsTitle(params.title), extractPrimaryArtist(params.artist)].filter(Boolean).join(' ');
    if (!query) return null;
    let songUrl: string | null = params.sourceUrlHint || null;
    if (!songUrl) {
      const searchRaw = await this.fetchTextViaRust(
        `https://genius.com/api/search/multi?q=${encodeURIComponent(query)}&per_page=5`
      );
      if (!searchRaw) return null;
      try {
        const json = JSON.parse(searchRaw);
        const sections: any[] = Array.isArray(json?.response?.sections) ? json.response.sections : [];
        for (const section of sections) {
          const hits: any[] = Array.isArray(section?.hits) ? section.hits : [];
          for (const hit of hits) {
            const result = hit?.result || {};
            if (String(hit?.type || section?.type || '').toLowerCase() !== 'song' && !result?.url?.includes('genius.com/')) continue;
            if (
              result?.url &&
              passesStrictValidation({
                title: params.title,
                artist: params.artist,
                candidateTitle: result.title || result.full_title,
                candidateArtist: result.primary_artist?.name || result.artist_names,
              })
            ) {
              songUrl = result.url;
              break;
            }
          }
          if (songUrl) break;
        }
      } catch {
        return null;
      }
    }
    if (!songUrl) return null;
    if (isAborted(params.signal)) return null;
    const html = await this.fetchTextViaRust(songUrl);
    if (!html) return null;

    const blocks: string[] = [];
    const containerRe = /data-lyrics-container\s*=\s*["']true["'][^>]*>([\s\S]*?)<\/div>/gi;
    let m: RegExpExecArray | null;
    while ((m = containerRe.exec(html)) !== null) {
      blocks.push(m[1]);
    }
    if (blocks.length === 0) {
      const altRe = /class="[^"]*Lyrics__Container[^"]*"[^>]*>([\s\S]*?)<\/div>/gi;
      while ((m = altRe.exec(html)) !== null) blocks.push(m[1]);
    }
    if (blocks.length === 0) return null;

    const lines: string[] = [];
    for (const block of blocks) {
      const normalized = block
        .replace(/<br\s*\/?>/gi, '\n')
        .replace(/<\/(p|div)>/gi, '\n')
        .replace(/<[^>]+>/g, '');
      const decoded = decodeHtmlEntities(normalized);
      for (const line of decoded.split(/\r?\n/)) {
        const clean = line.replace(/\s+/g, ' ').trim();
        if (!clean) continue;
        if (/^\d+ Contributors.*Lyrics$/i.test(clean)) continue;
        if (/^.{0,80}Lyrics$/i.test(clean) && clean.length < 90 && lines.length === 0) continue;
        if (isCreditBoilerplateLine(clean)) continue;
        lines.push(clean);
      }
    }
    const finalLines = lines.filter((l) => !isInstrumentalStubText(l));
    if (finalLines.length < 2) return null;
    const payload = this.makePayload(params.trackId, plainToLines(finalLines.join('\n')), false, 'genius', undefined, songUrl);
    payload.isWordSynced = false;
    return payload;
  }

  /**
   * 8-tier waterfall:
   * 1 Embedded tags & sidecar .lrc + local SQLite cached lyrics (zero network; only tier when offline)
   * 2 BiniLyrics 2.5s ISRC pre-pass
   * 3 LrcRed (Apple Music TTML via ISRC or search)
   * 4 LyricsPlus (6-mirror concurrent race with sticky lastGood mirror)
   * 5 Unison & LRCLIB (+ SimpMusic rate-limited)
   * 6 KuGou (instrumental guard + credit line stripping)
   * 7 YouTube Music / transcript
   * 8 Genius (last-resort plain text via Rust UA "MELO")
   */
  public async fetchLyrics(params: {
    title: string;
    artist?: string;
    duration?: number;
    videoId?: string;
    album?: string;
    isrc?: string;
    localPath?: string;
    trackId?: string;
    offline?: boolean;
    signal?: AbortSignal;
    sourceUrlHint?: string;
  }): Promise<LyricsPayload | null> {
    if (!params.title) return null;
    const key = this.cacheKey(params.title, params.artist, params.duration);
    const trackId = params.trackId || params.videoId || params.title;
    const fetchParams: WaterfallFetchParams = {
      title: params.title,
      artist: params.artist,
      duration: params.duration,
      videoId: params.videoId,
      album: params.album,
      isrc: params.isrc,
      localPath: params.localPath,
      trackId,
      signal: params.signal,
      sourceUrlHint: params.sourceUrlHint,
    } as WaterfallFetchParams;

    const offline = Boolean(params.offline) || this.isOffline();

    // Tier 1: local sidecar / embedded tags, then local SQLite cached lyrics.
    if (this.cache.has(key)) {
      const cached = this.cache.get(key)!;
      if (cached.isLineSynced || offline) return cached;
    }
    const localPayload = await this.tryLocalTier(fetchParams, key);
    if (localPayload) {
      this.cache.set(key, localPayload);
      this.persistCache();
      if (localPayload.isLineSynced || offline) return localPayload;
    }
    if (offline || isAborted(params.signal)) {
      return localPayload || null;
    }

    const memoryCached = this.cache.get(key);
    if (memoryCached && memoryCached.isLineSynced) return memoryCached;
    if (this.isNegative(key)) return localPayload || null;

    let fallbackPlain: LyricsPayload | null = localPayload && !localPayload.isLineSynced ? localPayload : null;

    const consider = (candidate: LyricsPayload | null): LyricsPayload | null => {
      if (!candidate) return null;
      if (candidate.isLineSynced) return this.store(key, candidate);
      if (!fallbackPlain || (candidate.lyrics?.length || 0) > (fallbackPlain.lyrics?.length || 0)) {
        fallbackPlain = candidate;
      }
      return null;
    };
    const abortCheck = () => isAborted(params.signal);

    // Tier 2: BiniLyrics 2.5s ISRC pre-pass (non-blocking fallback on miss).
    let isrc = params.isrc;
    if (!isrc) {
      const bini = await this.tryBiniLyrics(fetchParams).catch(() => ({}) as { isrc?: string; payload?: LyricsPayload });
      if (bini.isrc) isrc = bini.isrc;
      if (bini.payload) {
        const done = consider(bini.payload);
        if (done) return done;
      }
    }
    if (abortCheck()) return null;
    fetchParams.isrc = isrc;

    // Tier 3: LrcRed.
    if (!abortCheck()) {
      const lrcred = await this.tryLrcRed(fetchParams).catch(() => null);
      const done = consider(lrcred);
      if (done) return done;
    }

    // Tier 4: LyricsPlus 6-mirror race.
    if (!abortCheck()) {
      const lyricsPlus = await this.tryLyricsPlus(fetchParams).catch(() => null);
      const done = consider(lyricsPlus);
      if (done) return done;
    }

    // Tier 5: Unison, LRCLIB, SimpMusic.
    if (!abortCheck()) {
      const unison = await this.tryUnison(fetchParams).catch(() => null);
      const doneUnison = consider(unison);
      if (doneUnison) return doneUnison;
    }
    if (!abortCheck()) {
      const lrclib = await this.tryLrclib(fetchParams).catch(() => ({}) as { synced?: LyricsPayload; plain?: LyricsPayload });
      if (lrclib.synced) return this.store(key, lrclib.synced);
      if (lrclib.plain && (!fallbackPlain || lrclib.plain.lyrics.length > fallbackPlain.lyrics.length)) {
        fallbackPlain = lrclib.plain;
      }
    }
    if (!abortCheck()) {
      const simp = await this.trySimpMusic(fetchParams).catch(() => null);
      const doneSimp = consider(simp);
      if (doneSimp) return doneSimp;
    }

    // Tier 6: KuGou (instrumental guard).
    if (!abortCheck()) {
      const kugou = await this.tryKuGou(fetchParams).catch(() => null);
      const doneKugou = consider(kugou);
      if (doneKugou) return doneKugou;
    }

    // Tier 7: YouTube Music / transcript.
    if (!abortCheck()) {
      const yt = await this.tryYoutubeMusicNative(params.videoId, trackId).catch(() => null);
      const doneYt = consider(yt);
      if (doneYt) return doneYt;
    }

    if (fallbackPlain) return this.store(key, fallbackPlain);

    // Tier 8: Genius last-resort plain text.
    if (!abortCheck()) {
      const genius = await this.tryGenius(fetchParams).catch(() => null);
      if (genius) return this.store(key, genius);
    }

    if (!abortCheck()) {
      this.negative.set(key, Date.now());
    }
    return null;
  }
}

export const sharedLyricsWaterfall = new LyricsWaterfall();
