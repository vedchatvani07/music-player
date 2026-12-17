import type { Track } from '../store/usePlayerStore';
import { DirectMusicProvider } from './providers/DirectMusicProvider';
import { YtMusicProvider } from './providers/YtMusicProvider';
import { isTauriEnvironment, sqliteGetSearchSuggestions } from './sqliteBridge';
import type { MusicSuggestion } from '../hooks/queries';

export const SEARCH_SUGGEST_MAX_ITEMS = 7;
export const SEARCH_SUGGEST_DEBOUNCE_MS = 180;
export const SEARCH_SUGGEST_TIMEOUT_MS = 2500;
const SUGGEST_CACHE_MAX_ENTRIES = 60;
const SUGGEST_CACHE_TTL_MS = 5 * 60 * 1000;
const RECENT_SEARCHES_KEY = 'melo_recent_search_queries_v1';

interface CacheEntry {
  fetchedAtMs: number;
  items: MusicSuggestion[];
}

const remoteSuggestCache = new Map<string, CacheEntry>();

export function clearSearchSuggestionsCache(): void {
  remoteSuggestCache.clear();
}

function readCache(queryKey: string, nowMs = Date.now()): MusicSuggestion[] | null {
  const entry = remoteSuggestCache.get(queryKey);
  if (!entry) return null;
  if (nowMs - entry.fetchedAtMs > SUGGEST_CACHE_TTL_MS) {
    remoteSuggestCache.delete(queryKey);
    return null;
  }
  // LRU bump
  remoteSuggestCache.delete(queryKey);
  remoteSuggestCache.set(queryKey, entry);
  return entry.items;
}

function writeCache(queryKey: string, items: MusicSuggestion[], nowMs = Date.now()): void {
  if (remoteSuggestCache.has(queryKey)) {
    remoteSuggestCache.delete(queryKey);
  }
  while (remoteSuggestCache.size >= SUGGEST_CACHE_MAX_ENTRIES) {
    const oldestKey = remoteSuggestCache.keys().next().value;
    if (!oldestKey) break;
    remoteSuggestCache.delete(oldestKey);
  }
  remoteSuggestCache.set(queryKey, { fetchedAtMs: nowMs, items });
}

export function loadRecentSearchQueries(): string[] {
  if (typeof window === 'undefined' || !window.localStorage) return [];
  try {
    const raw = window.localStorage.getItem(RECENT_SEARCHES_KEY);
    const parsed = raw ? JSON.parse(raw) : [];
    return Array.isArray(parsed)
      ? parsed.filter((s): s is string => typeof s === 'string' && s.trim().length > 0)
      : [];
  } catch {
    return [];
  }
}

export function recordRecentSearchQuery(query: string): void {
  const clean = query.trim();
  if (!clean || typeof window === 'undefined' || !window.localStorage) return;
  try {
    const prev = loadRecentSearchQueries().filter(
      (q) => q.toLowerCase() !== clean.toLowerCase()
    );
    window.localStorage.setItem(RECENT_SEARCHES_KEY, JSON.stringify([clean, ...prev].slice(0, 20)));
  } catch {}
}

export interface LocalSuggestionEntry {
  kind: 'recent' | 'playlist' | 'track';
  text: string;
  track?: Track;
}

export function buildLocalSearchSuggestions(params: {
  query: string;
  favorites?: Track[];
  history?: Track[];
  playlists?: Array<{ name?: string | null }>;
  recentSearches?: string[];
  limit?: number;
}): LocalSuggestionEntry[] {
  const q = params.query.trim().toLowerCase();
  if (q.length < 2) return [];
  const limit = params.limit ?? 3;
  const out: LocalSuggestionEntry[] = [];
  const seen = new Set<string>();

  const pushUnique = (entry: LocalSuggestionEntry) => {
    const key = entry.text.toLowerCase().trim();
    if (!key || seen.has(key) || out.length >= limit) return;
    seen.add(key);
    out.push(entry);
  };

  for (const r of params.recentSearches || []) {
    if (r.toLowerCase().includes(q)) {
      pushUnique({ kind: 'recent', text: r.trim() });
    }
  }

  for (const pl of params.playlists || []) {
    const name = String(pl?.name || '').trim();
    if (name && name.toLowerCase().includes(q)) {
      pushUnique({ kind: 'playlist', text: name });
    }
  }

  for (const tr of [...(params.favorites || []), ...(params.history || [])]) {
    const title = String(tr?.title || '').trim();
    const artist = String(tr?.artist || '').trim();
    if (!title) continue;
    const combined = `${title} ${artist}`.toLowerCase();
    if (combined.includes(q)) {
      pushUnique({ kind: 'track', text: title, track: tr });
    }
  }

  return out;
}

function withTimeout<T>(promise: Promise<T>, timeoutMs: number, fallback: T): Promise<T> {
  return new Promise<T>((resolve) => {
    let settled = false;
    const timer = setTimeout(() => {
      if (!settled) {
        settled = true;
        resolve(fallback);
      }
    }, timeoutMs);

    promise
      .then((res) => {
        if (!settled) {
          settled = true;
          clearTimeout(timer);
          resolve(res);
        }
      })
      .catch(() => {
        if (!settled) {
          settled = true;
          clearTimeout(timer);
          resolve(fallback);
        }
      });
  });
}

export async function fetchGoogleYtAutocomplete(
  query: string,
  timeoutMs = SEARCH_SUGGEST_TIMEOUT_MS
): Promise<string[]> {
  const controller = typeof AbortController !== 'undefined' ? new AbortController() : null;
  const timer = controller ? setTimeout(() => controller.abort(), timeoutMs) : null;
  try {
    const resp = await fetch(
      `https://suggestqueries.google.com/complete/search?client=firefox&ds=yt&q=${encodeURIComponent(
        query
      )}`,
      { signal: controller?.signal }
    );
    if (!resp.ok) return [];
    const json = await resp.json();
    if (!Array.isArray(json?.[1])) return [];
    return (json[1] as unknown[])
      .filter((s): s is string => typeof s === 'string' && s.trim().length > 0)
      .slice(0, SEARCH_SUGGEST_MAX_ITEMS);
  } catch {
    return [];
  } finally {
    if (timer) clearTimeout(timer);
  }
}

export interface AutocompleteFetchDeps {
  fetchNative?: (q: string) => Promise<string[]>;
  fetchYtm?: (q: string) => Promise<MusicSuggestion[]>;
  fetchGoogle?: (q: string) => Promise<string[]>;
  fetchDirect?: (q: string) => Promise<MusicSuggestion[]>;
  isTauri?: boolean;
}

/**
 * 3-Tier Real-Time Remote Autocomplete with 2.5s timeout, 60-entry 5-min LRU cache,
 * and case-insensitive deduplication capped at 7 items.
 */
export async function fetchRemoteSearchSuggestions(
  query: string,
  deps: AutocompleteFetchDeps = {}
): Promise<MusicSuggestion[]> {
  const q = query.trim();
  if (q.length < 2) return [];

  const cacheKey = q.toLowerCase();
  const cached = readCache(cacheKey);
  if (cached) return cached;

  const collected: MusicSuggestion[] = [];
  const seen = new Set<string>();
  const pushItem = (item: MusicSuggestion) => {
    const label = (item.type === 'query' ? item.text : item.title || '').trim();
    const key = label.toLowerCase();
    if (!key || seen.has(key) || collected.length >= SEARCH_SUGGEST_MAX_ITEMS) return;
    seen.add(key);
    collected.push(item);
  };

  // Tier 2A: Native / InnerTube YTM get_search_suggestions (WEB_REMIX)
  const useTauri = deps.isTauri ?? isTauriEnvironment();
  if (useTauri) {
    const nativeFn = deps.fetchNative ?? sqliteGetSearchSuggestions;
    const nativeTerms = await withTimeout(nativeFn(q), SEARCH_SUGGEST_TIMEOUT_MS, []);
    for (const term of nativeTerms) {
      pushItem({ type: 'query', text: term });
    }
  }

  if (collected.length < SEARCH_SUGGEST_MAX_ITEMS) {
    const ytmFn = deps.fetchYtm ?? ((text: string) => YtMusicProvider.getSearchSuggestions(text));
    const ytmItems = await withTimeout(ytmFn(q), SEARCH_SUGGEST_TIMEOUT_MS, []);
    for (const item of ytmItems || []) {
      pushItem(item);
    }
  }

  // Tier 3: Google Suggest / Direct catalog fallback when still thin
  if (collected.length < 4) {
    const googleFn =
      deps.fetchGoogle ?? ((text: string) => fetchGoogleYtAutocomplete(text, SEARCH_SUGGEST_TIMEOUT_MS));
    const gTerms = await withTimeout(googleFn(q), SEARCH_SUGGEST_TIMEOUT_MS, []);
    for (const term of gTerms) {
      pushItem({ type: 'query', text: term });
    }
  }

  if (collected.length === 0) {
    const directFn = deps.fetchDirect ?? ((text: string) => DirectMusicProvider.suggest(text));
    const directItems = await withTimeout(directFn(q), SEARCH_SUGGEST_TIMEOUT_MS, []);
    for (const item of directItems || []) {
      pushItem(item);
    }
  }

  if (collected.length > 0) {
    writeCache(cacheKey, collected);
  }
  return collected;
}

/**
 * Stale-response guard + case-insensitive merger across Tier 1 local + Tier 2/3 remote.
 */
export async function resolveGuardedAutocomplete(params: {
  query: string;
  requestId: number;
  getLatestRequestId: () => number;
  localSuggestions: LocalSuggestionEntry[];
  fetchRemote?: (q: string) => Promise<MusicSuggestion[]>;
}): Promise<{
  stale: boolean;
  local: LocalSuggestionEntry[];
  remote: MusicSuggestion[];
}> {
  const q = params.query.trim();
  if (q.length < 2) {
    return { stale: false, local: [], remote: [] };
  }
  const remoteFn = params.fetchRemote ?? fetchRemoteSearchSuggestions;
  const remoteRaw = await remoteFn(q);
  if (params.requestId !== params.getLatestRequestId()) {
    return { stale: true, local: [], remote: [] };
  }
  const seen = new Set(params.localSuggestions.map((l) => l.text.toLowerCase().trim()));
  const remote = remoteRaw
    .filter((item) => {
      const label = (item.type === 'query' ? item.text : item.title || '').toLowerCase().trim();
      if (!label || seen.has(label)) return false;
      seen.add(label);
      return true;
    })
    .slice(0, Math.max(0, SEARCH_SUGGEST_MAX_ITEMS - params.localSuggestions.length));
  return { stale: false, local: params.localSuggestions, remote };
}
