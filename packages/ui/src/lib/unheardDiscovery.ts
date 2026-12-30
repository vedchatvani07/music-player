/**
 * Shared Unheard Discovery accuracy, matching, artist-picker, and live catalog
 * engine for MELØ Desktop (clean-room parity with MELØ Android 1.0.0+117–118).
 *
 * - Zero Spotify scraping, zero paid APIs, zero Cloudflare D1 writes.
 * - Strict canonical artist matching (`trackMatchesTargetArtist`).
 * - Anti-compilation & junk-variant guards (`discoveryBaseTrackKey`).
 * - Mode A (`selectedArtists` / "By Selected") & Mode B (`similarArtists` / Hop-1 only).
 */

import type { Track } from '../store/usePlayerStore';

export type UnheardLanguage = 'any' | 'english' | 'hindi' | 'punjabi' | 'instrumental';
export type UnheardEra = 'any' | 'fresh' | 'deepCuts';
export type UnheardArtistScope = 'selectedArtists' | 'similarArtists';

export interface UnheardTunerQuery {
  language: UnheardLanguage;
  era: UnheardEra;
  artistScope: UnheardArtistScope;
  moods: string[];
  seedArtists: string[];
  limit: number;
}

export const DEFAULT_UNHEARD_QUERY: UnheardTunerQuery = {
  language: 'any',
  era: 'any',
  artistScope: 'selectedArtists',
  moods: [],
  seedArtists: [],
  limit: 24,
};

export const UNHEARD_LANGUAGE_OPTIONS: ReadonlyArray<{ id: UnheardLanguage; label: string }> = [
  { id: 'any', label: 'Any' },
  { id: 'english', label: 'English' },
  { id: 'hindi', label: 'Hindi' },
  { id: 'punjabi', label: 'Punjabi' },
  { id: 'instrumental', label: 'Instrumental' },
];

export const UNHEARD_ERA_OPTIONS: ReadonlyArray<{ id: UnheardEra; label: string }> = [
  { id: 'any', label: 'Any Era' },
  { id: 'fresh', label: 'Fresh <90d' },
  { id: 'deepCuts', label: 'Deep Cuts' },
];

export const UNHEARD_SCOPE_OPTIONS: ReadonlyArray<{ id: UnheardArtistScope; label: string }> = [
  { id: 'selectedArtists', label: 'By Selected' },
  { id: 'similarArtists', label: 'Similar Artists' },
];

export const UNHEARD_MOODS = [
  'Late Night',
  'Indie',
  'DHH',
  'Drive',
  'Chill',
  'Melancholic',
  'Energetic',
  'Acoustic',
  'Dreamy',
  'Workout',
] as const;

export interface DiscoveryArtistHit {
  id: string;
  name: string;
  artworkUrl?: string;
  source: 'deezer' | 'youtube';
}

export interface UnheardDiscoveryCandidate {
  track: Track;
  reasonTag: string;
  previewUrl?: string;
  releaseYear?: number;
  languageTag?: string;
  bpm?: number;
  camelotCode?: string;
}

export interface DiscoveryExclusionSets {
  trackIds: Set<string>;
  baseKeys: Set<string>;
  dismissedIds: Set<string>;
  dismissedBaseKeys: Set<string>;
}

const DISMISS_STORAGE_KEY = 'melo_discovery_dismissed_v1';

const INDIC_SCRIPT_RE = /[\u0900-\u0D7F]/;
const GURMUKHI_RE = /[\u0A00-\u0A7F]/;
const DEVANAGARI_RE = /[\u0900-\u097F]/;

const COMPILATION_ARTIST_RE =
  /\b(various\s+artists?|top\s+hits?|indie\s+classics|bollywood\s+hits|punjabi\s+hits|playlist|soundtrack|original\s+motion\s+picture|tribute\s+to|karaoke|lullaby\s+babies|compilation|best\s+of)\b/i;

const JUNK_VARIANT_RE =
  /(\(\s*live\b|\[\s*live\b|\s+-\s*live\b|\blive\s+(at|from|in|version|recording|session)\b|\(\s*acoustic\b|\[\s*acoustic\b|\s+-\s*acoustic\b|\bslowed\b|\bsped\s*up\b|\bnightcore\b|\b8d\b|\b16d\b|\bremix\b|\bmashup\b|\bkaraoke\b|\bcover\b|\breverb\b|\bringtone\b|\bjukebox\b|\b1\s*hour\b|\bfull\s+video\b|\bteaser\b|\btrailer\b)/i;

const INSTRUMENTAL_VARIANT_RE = /\(\s*instrumental\s*\)|\[\s*instrumental\s*\]|\binstrumental\s+version\b/i;

const KNOWN_PUNJABI_ARTISTS = [
  'karan aujla', 'diljit dosanjh', 'sidhu moose wala', 'ap dhillon', 'gurinder gill',
  'shinda kahlon', 'shubh', 'ammy virk', 'hardy sandhu', 'harrdy sandhu', 'b praak',
  'parmish verma', 'garry sandhu', 'jassie gill', 'nimrat khaira', 'amrit maan',
  'cheema y', 'arshe', 'prem dhillon', 'arjan dhillon', 'talwiinder', 'talu',
];

const KNOWN_HINDI_ARTISTS = [
  'arijit singh', 'pritam', 'shreya ghoshal', 'atif aslam', 'sonu nigam', 'kk',
  'vishal mishra', 'mohit chauhan', 'a.r. rahman', 'ar rahman', 'jubin nautiyal',
  'darshan raval', 'amit trivedi', 'sachin-jigar', 'anuv jain', 'prateek kuhad',
  'the local train', 'seedhe maut', 'kr$na', 'krsna', 'divine', 'raftaar', 'mc stan',
  'badshah', 'yo yo honey singh', 'honey singh', 'neha kakkar', 'kishore kumar',
  'lata mangeshkar', 'mohammed rafi', 'sachet-parampara', 'bismil', 'oaff',
];

const ARTIST_SPLIT_RE = /\s*(?:,|&|\/|\bfeat\.?\b|\bft\.?\b|\bfeaturing\b|\bx\b|\bwith\b|•)\s*/i;

export function buildUnheardQueryCacheKey(query: UnheardTunerQuery): string {
  const seeds = [...query.seedArtists]
    .map((s) => unheardCanonicalArtistKey(s))
    .filter(Boolean)
    .sort()
    .join(',');
  const moods = [...query.moods].map((m) => m.trim().toLowerCase()).filter(Boolean).sort().join(',');
  return `${query.language}|${query.era}|${query.artistScope}|${seeds}|${moods}`;
}

export function unheardCanonicalArtistKey(raw?: string | null): string {
  if (!raw) return '';
  return String(raw)
    .toLowerCase()
    .replace(/[\(\[][^\)\]]*[\)\]]/g, ' ')
    .replace(/[^\p{L}\p{M}\p{N}\s]+/gu, ' ')
    .replace(/\b(the|vevo|official|music|topic)\b/g, ' ')
    .replace(/\s+/g, ' ')
    .trim();
}

export function splitCollaboratorArtists(rawArtist?: string | null): string[] {
  if (!rawArtist) return [];
  return String(rawArtist)
    .split(ARTIST_SPLIT_RE)
    .map((part) => part.trim())
    .filter((part) => part.length > 0);
}

/**
 * Exact canonical artist equality across collaborators so `"Drake"` NEVER
 * matches `"Nick Drake"` or `"The Libertines - Indie Classics"`.
 */
export function trackMatchesTargetArtist(trackArtist: string, targetArtist: string): boolean {
  const targetKey = unheardCanonicalArtistKey(targetArtist);
  if (!targetKey) return false;
  if (isCompilationOrPlaylistArtist(trackArtist)) return false;

  const fullKey = unheardCanonicalArtistKey(trackArtist);
  if (fullKey === targetKey) return true;

  const parts = splitCollaboratorArtists(trackArtist);
  for (const part of parts) {
    if (unheardCanonicalArtistKey(part) === targetKey) return true;
  }
  return false;
}

export function isCompilationOrPlaylistArtist(rawArtist?: string | null): boolean {
  const clean = String(rawArtist || '').trim();
  if (!clean) return true;
  if (COMPILATION_ARTIST_RE.test(clean)) return true;
  if (/\s[-–—]\s*(indie|chill|hits|classics|workout|party|essential|playlist)/i.test(clean)) {
    return true;
  }
  return false;
}

export function isJunkDiscoveryVariant(
  title?: string | null,
  options?: { allowInstrumental?: boolean }
): boolean {
  const clean = String(title || '').trim();
  if (!clean) return true;
  if (JUNK_VARIANT_RE.test(clean)) return true;
  if (!options?.allowInstrumental && INSTRUMENTAL_VARIANT_RE.test(clean)) return true;
  return false;
}

/**
 * Canonical base title+artist fingerprint stripping parenthetical editions,
 * `(Live)`, `(Remix)`, `(Slowed)`, `- Remastered`, etc.
 */
export function discoveryBaseTrackKey(title?: string | null, artist?: string | null): string {
  const cleanTitle = String(title || '')
    .toLowerCase()
    .replace(/[\(\[][^\)\]]*[\)\]]/g, ' ')
    .replace(/\s*[-–—]\s*(live|remix|remaster(ed)?|acoustic|slowed|sped\s*up|instrumental|radio\s*edit|single\s*version|version|mono|stereo|karaoke).*$/i, ' ')
    .replace(/\b(official\s*(music)?\s*video|official\s*audio|lyric\s*video|visuali[sz]er)\b/gi, ' ')
    .replace(/[^\p{L}\p{M}\p{N}\s]+/gu, ' ')
    .replace(/\s+/g, ' ')
    .trim();
  const primary = splitCollaboratorArtists(artist)[0] || String(artist || '');
  const artistKey = unheardCanonicalArtistKey(primary);
  if (!cleanTitle || !artistKey) return '';
  return `${cleanTitle}|${artistKey}`;
}

export function deduplicateArtistHits(hits: DiscoveryArtistHit[]): DiscoveryArtistHit[] {
  const byKey = new Map<string, DiscoveryArtistHit>();
  for (const hit of hits) {
    const cleanName = hit.name.trim();
    if (!cleanName || isCompilationOrPlaylistArtist(cleanName)) continue;
    const key = unheardCanonicalArtistKey(cleanName);
    if (!key) continue;
    const existing = byKey.get(key);
    if (!existing) {
      byKey.set(key, { ...hit, name: cleanName });
    } else if (!existing.artworkUrl && hit.artworkUrl) {
      byKey.set(key, { ...hit, name: cleanName });
    }
  }
  return Array.from(byKey.values());
}

export function inferLanguageTag(title: string, artist: string): string {
  const combined = `${title} ${artist}`;
  const lower = combined.toLowerCase();
  if (INSTRUMENTAL_VARIANT_RE.test(lower)) return 'Instrumental';
  if (GURMUKHI_RE.test(combined) || KNOWN_PUNJABI_ARTISTS.some((a) => lower.includes(a))) {
    return 'Punjabi';
  }
  if (DEVANAGARI_RE.test(combined) || KNOWN_HINDI_ARTISTS.some((a) => lower.includes(a))) {
    return 'Hindi';
  }
  if (INDIC_SCRIPT_RE.test(combined)) return 'Indic';
  return 'English';
}

export function matchesRequestedLanguage(
  track: { title: string; artist: string; provider?: string },
  requested: UnheardLanguage
): boolean {
  if (requested === 'any') return true;
  const tag = inferLanguageTag(track.title, track.artist).toLowerCase();
  if (requested === 'instrumental') {
    return INSTRUMENTAL_VARIANT_RE.test(track.title) || /\binstrumental\b/i.test(track.title);
  }
  if (requested === 'english') {
    if (String(track.provider || '').toLowerCase().includes('jiosaavn')) return false;
    if (tag === 'hindi' || tag === 'punjabi' || tag === 'indic') return false;
    if (INDIC_SCRIPT_RE.test(`${track.title} ${track.artist}`)) return false;
    return true;
  }
  if (requested === 'punjabi') {
    return tag === 'punjabi';
  }
  if (requested === 'hindi') {
    return tag === 'hindi' || tag === 'indic' || String(track.provider || '').toLowerCase() === 'jiosaavn';
  }
  return true;
}

// ── Local dismissal store (0 D1 writes) ─────────────────────────────────────

interface DismissedRecord {
  ids: string[];
  baseKeys: string[];
}

export function loadDiscoveryDismissed(): { ids: Set<string>; baseKeys: Set<string> } {
  if (typeof localStorage === 'undefined') {
    return { ids: new Set(), baseKeys: new Set() };
  }
  try {
    const raw = localStorage.getItem(DISMISS_STORAGE_KEY);
    if (!raw) return { ids: new Set(), baseKeys: new Set() };
    const parsed = JSON.parse(raw) as Partial<DismissedRecord>;
    return {
      ids: new Set(Array.isArray(parsed.ids) ? parsed.ids : []),
      baseKeys: new Set(Array.isArray(parsed.baseKeys) ? parsed.baseKeys : []),
    };
  } catch {
    return { ids: new Set(), baseKeys: new Set() };
  }
}

export function persistDiscoveryDismissed(track: Track): void {
  if (typeof localStorage === 'undefined') return;
  const current = loadDiscoveryDismissed();
  const id = track.providerTrackId || track.id;
  if (id) current.ids.add(String(id));
  const bk = discoveryBaseTrackKey(track.title, track.artist);
  if (bk) current.baseKeys.add(bk);
  try {
    const payload: DismissedRecord = {
      ids: Array.from(current.ids).slice(-400),
      baseKeys: Array.from(current.baseKeys).slice(-400),
    };
    localStorage.setItem(DISMISS_STORAGE_KEY, JSON.stringify(payload));
  } catch {}
}

export function buildDiscoveryExclusions(sources: {
  favorites?: Track[];
  playlists?: Track[];
  downloads?: Track[];
  history?: Track[];
}): DiscoveryExclusionSets {
  const trackIds = new Set<string>();
  const baseKeys = new Set<string>();
  const add = (list?: Track[]) => {
    for (const t of list || []) {
      if (!t) continue;
      if (t.id) trackIds.add(String(t.id));
      if (t.providerTrackId) trackIds.add(String(t.providerTrackId));
      const bk = discoveryBaseTrackKey(t.title, t.artist);
      if (bk) baseKeys.add(bk);
    }
  };
  add(sources.favorites);
  add(sources.playlists);
  add(sources.downloads);
  add(sources.history);
  const dismissed = loadDiscoveryDismissed();
  return {
    trackIds,
    baseKeys,
    dismissedIds: dismissed.ids,
    dismissedBaseKeys: dismissed.baseKeys,
  };
}

export function isCandidateExcluded(
  track: { id?: string; providerTrackId?: string; title?: string; artist?: string },
  excl: DiscoveryExclusionSets
): boolean {
  for (const id of [track.id, track.providerTrackId]) {
    if (!id) continue;
    if (excl.trackIds.has(String(id)) || excl.dismissedIds.has(String(id))) return true;
  }
  const bk = discoveryBaseTrackKey(track.title, track.artist);
  if (!bk) return true;
  return excl.baseKeys.has(bk) || excl.dismissedBaseKeys.has(bk);
}

// ── Network helper (Tauri HTTP preferred for CORS bypass, clean fallback) ───

async function safeJsonFetch<T = any>(url: string, signal?: AbortSignal): Promise<T | null> {
  try {
    let fetcher: typeof fetch = fetch;
    if (typeof window !== 'undefined' && (window as any).__TAURI_INTERNALS__) {
      try {
        const mod = await import('@tauri-apps/plugin-http');
        if (typeof mod.fetch === 'function') fetcher = mod.fetch as unknown as typeof fetch;
      } catch {}
    }
    const controller = new AbortController();
    const timer = setTimeout(() => controller.abort(), 5500);
    const onAbort = () => controller.abort();
    signal?.addEventListener('abort', onAbort, { once: true });
    try {
      const res = await fetcher(url, { method: 'GET', signal: controller.signal });
      if (!res.ok) return null;
      return (await res.json()) as T;
    } finally {
      clearTimeout(timer);
      signal?.removeEventListener('abort', onAbort);
    }
  } catch {
    return null;
  }
}

async function invokeTauriSafe<T = any>(cmd: string, args: Record<string, unknown>): Promise<T | null> {
  if (typeof window === 'undefined') return null;
  try {
    const { invoke } = await import('@tauri-apps/api/core');
    return (await invoke(cmd, args)) as T;
  } catch {
    return null;
  }
}

function cleanHtmlEntities(raw: string): string {
  return raw
    .replace(/&quot;/g, '"')
    .replace(/&#0?39;/g, "'")
    .replace(/&amp;/g, '&')
    .trim();
}

// ── Live artist search (reuses Deezer public API, zero duplicate clients) ───

export async function searchDiscoveryArtists(
  query: string,
  signal?: AbortSignal
): Promise<DiscoveryArtistHit[]> {
  const clean = query.trim();
  if (!clean) return [];

  const data = await safeJsonFetch<{ data?: Array<any> }>(
    `https://api.deezer.com/search/artist?q=${encodeURIComponent(clean)}&limit=10`,
    signal
  );
  if (!data?.data || !Array.isArray(data.data)) return [];

  const hits: DiscoveryArtistHit[] = data.data
    .map((item) => ({
      id: String(item.id || ''),
      name: String(item.name || '').trim(),
      artworkUrl:
        item.picture_big || item.picture_medium || item.picture_xl || item.picture || undefined,
      source: 'deezer' as const,
    }))
    .filter((h) => h.id && h.name);

  return deduplicateArtistHits(hits).slice(0, 6);
}

// ── Deezer catalog fetchers (with inline headerless 30s previews) ───────────

async function resolveDeezerArtistId(artistName: string, signal?: AbortSignal): Promise<{ id: string; name: string } | null> {
  const data = await safeJsonFetch<{ data?: Array<any> }>(
    `https://api.deezer.com/search/artist?q=${encodeURIComponent(artistName)}&limit=6`,
    signal
  );
  const rows = data?.data || [];
  const exact = rows.find((r) => unheardCanonicalArtistKey(r?.name) === unheardCanonicalArtistKey(artistName));
  const picked = exact || rows[0];
  if (!picked?.id) return null;
  return { id: String(picked.id), name: String(picked.name || artistName) };
}

function mapDeezerTrack(
  item: any,
  opts: {
    fallbackArtist: string;
    albumTitle?: string;
    albumArt?: string;
    releaseYear?: number;
    reasonTag: string;
  }
): UnheardDiscoveryCandidate | null {
  const title = String(item?.title || item?.title_short || '').trim();
  const artist = String(item?.artist?.name || opts.fallbackArtist || '').trim();
  if (!title || !artist) return null;
  const dur = Number(item?.duration) || 0;
  const albumArt =
    item?.album?.cover_big || item?.album?.cover_xl || item?.album?.cover_medium || opts.albumArt || '';
  const preview = typeof item?.preview === 'string' && item.preview.startsWith('http')
    ? item.preview
    : undefined;
  const track: Track = {
    id: `dz-${item.id}`,
    providerTrackId: `dz-${item.id}`,
    provider: 'deezer' as Track['provider'],
    title,
    artist,
    album: item?.album?.title || opts.albumTitle || undefined,
    albumArt,
    duration: dur,
  };
  return {
    track,
    previewUrl: preview,
    releaseYear: opts.releaseYear,
    languageTag: inferLanguageTag(title, artist),
    reasonTag: opts.reasonTag,
  };
}

async function fetchSelectedArtistDeezerTracks(
  artistName: string,
  era: UnheardEra,
  signal?: AbortSignal
): Promise<UnheardDiscoveryCandidate[]> {
  const artist = await resolveDeezerArtistId(artistName, signal);
  if (!artist) return [];

  const [topResp, albumsResp] = await Promise.all([
    safeJsonFetch<{ data?: Array<any> }>(
      `https://api.deezer.com/artist/${artist.id}/top?limit=18`,
      signal
    ),
    safeJsonFetch<{ data?: Array<any> }>(
      `https://api.deezer.com/artist/${artist.id}/albums?limit=8`,
      signal
    ),
  ]);

  const out: UnheardDiscoveryCandidate[] = [];
  for (const item of topResp?.data || []) {
    const mapped = mapDeezerTrack(item, {
      fallbackArtist: artist.name,
      reasonTag: `By ${artist.name}`,
    });
    if (mapped) out.push(mapped);
  }

  const albums = (albumsResp?.data || []).slice(0, 4);
  const albumResponses = await Promise.all(
    albums.map(async (alb) => {
      const yearStr = typeof alb?.release_date === 'string' ? alb.release_date.slice(0, 4) : '';
      const releaseYear = /^\d{4}$/.test(yearStr) ? Number(yearStr) : undefined;
      const tracksResp = await safeJsonFetch<{ data?: Array<any> }>(
        `https://api.deezer.com/album/${alb.id}/tracks?limit=12`,
        signal
      );
      return { alb, releaseYear, tracks: tracksResp?.data || [] };
    })
  );

  for (const { alb, releaseYear, tracks } of albumResponses) {
    if (era === 'fresh' && releaseYear && releaseYear < new Date().getFullYear() - 1) continue;
    for (const item of tracks) {
      const mapped = mapDeezerTrack(item, {
        fallbackArtist: artist.name,
        albumTitle: alb?.title,
        albumArt: alb?.cover_big || alb?.cover_medium,
        releaseYear,
        reasonTag: releaseYear ? `${artist.name} · ${releaseYear}` : `Deep Cut · ${artist.name}`,
      });
      if (mapped) out.push(mapped);
    }
  }
  return out;
}

/**
 * Fetches Hop-1 direct sonic neighbor tracks (NEVER 2-hop pop drift or `"$seed indie"` queries).
 */
async function fetchSimilarArtistDeezerTracks(
  seedName: string,
  allSeedKeys: Set<string>,
  signal?: AbortSignal
): Promise<UnheardDiscoveryCandidate[]> {
  const artist = await resolveDeezerArtistId(seedName, signal);
  if (!artist) return [];

  const relResp = await safeJsonFetch<{ data?: Array<any> }>(
    `https://api.deezer.com/artist/${artist.id}/related?limit=10`,
    signal
  );
  const neighbors = (relResp?.data || [])
    .filter((r) => r?.id && r?.name && !allSeedKeys.has(unheardCanonicalArtistKey(r.name)))
    .filter((r) => !isCompilationOrPlaylistArtist(r.name))
    .slice(0, 5);

  const neighborResults = await Promise.all(
    neighbors.map(async (nb) => {
      const top = await safeJsonFetch<{ data?: Array<any> }>(
        `https://api.deezer.com/artist/${nb.id}/top?limit=5`,
        signal
      );
      return (top?.data || [])
        .map((item) =>
          mapDeezerTrack(item, {
            fallbackArtist: String(nb.name),
            reasonTag: `Similar to ${artist.name}`,
          })
        )
        .filter((c): c is UnheardDiscoveryCandidate => c !== null)
        .filter((c) => trackMatchesTargetArtist(c.track.artist, String(nb.name)));
    })
  );

  return neighborResults.flat();
}

async function fetchYoutubeCatalogTracks(
  query: string,
  gl: string,
  reasonTag: string
): Promise<UnheardDiscoveryCandidate[]> {
  const rows = await invokeTauriSafe<Array<any>>('search_ytmusic_native', {
    query,
    gl,
    hl: 'en',
  });
  if (!Array.isArray(rows)) return [];
  return rows
    .filter((r) => r?.videoId && r?.title)
    .map((r) => {
      const id = String(r.videoId || r.id);
      const title = String(r.title || '').trim();
      const artist = String(r.artist || r.uploader || '').trim();
      return {
        track: {
          id,
          providerTrackId: id,
          provider: 'youtube' as Track['provider'],
          title,
          artist,
          album: r.album || undefined,
          albumArt: r.thumbnail || r.albumArt || '',
          duration: Number(r.duration) || 0,
        },
        languageTag: inferLanguageTag(title, artist),
        reasonTag,
      };
    });
}

async function fetchJioSaavnTracks(
  query: string,
  reasonTag: string,
  signal?: AbortSignal
): Promise<UnheardDiscoveryCandidate[]> {
  const data = await safeJsonFetch<{ data?: { results?: Array<any> } }>(
    `https://saavn.dev/api/search/songs?query=${encodeURIComponent(query)}&limit=16`,
    signal
  );
  const results = data?.data?.results || [];
  return results
    .map((item): UnheardDiscoveryCandidate | null => {
      const title = cleanHtmlEntities(String(item?.name || ''));
      const artist = (item?.artists?.primary || [])
        .map((a: any) => String(a?.name || '').trim())
        .filter(Boolean)
        .join(', ');
      if (!title || !artist) return null;
      return {
        track: {
          id: `jio-${item.id}`,
          providerTrackId: String(item.id || ''),
          provider: 'jiosaavn' as Track['provider'],
          title,
          artist,
          album: item?.album?.name ? cleanHtmlEntities(String(item.album.name)) : undefined,
          albumArt: item?.image?.[2]?.url || item?.image?.[1]?.url || '',
          duration: Number(item?.duration) || 0,
        },
        languageTag: inferLanguageTag(title, artist),
        reasonTag,
      };
    })
    .filter((c): c is UnheardDiscoveryCandidate => c !== null);
}

/**
 * Fetches inline headerless Deezer 30s preview URL for Fast-Browse Mode or instant reels.
 */
export async function fetchDeezerPreviewUrl(
  title: string,
  artist: string,
  signal?: AbortSignal
): Promise<string | null> {
  const q = `${title} ${splitCollaboratorArtists(artist)[0] || artist}`.trim();
  if (!q) return null;
  const data = await safeJsonFetch<{ data?: Array<any> }>(
    `https://api.deezer.com/search?q=${encodeURIComponent(q)}&limit=5`,
    signal
  );
  const rows = data?.data || [];
  const targetBase = discoveryBaseTrackKey(title, artist);
  const matched =
    rows.find((r) => discoveryBaseTrackKey(r?.title, r?.artist?.name) === targetBase) || rows[0];
  return typeof matched?.preview === 'string' && matched.preview.startsWith('http')
    ? matched.preview
    : null;
}

/**
 * Fetches an external preview MP3 through Tauri HTTP and returns an in-memory
 * `blob:` URL so WebView2 (Windows) and WKWebView (macOS 26) play it reliably
 * with zero CORS/referer/CSP stalls. Falls back to raw URL outside Tauri.
 */
export async function fetchPreviewAsBlobUrl(
  previewUrl: string,
  signal?: AbortSignal
): Promise<{ url: string; isBlob: boolean } | null> {
  if (!previewUrl || !previewUrl.startsWith('http')) return null;
  const isTauri =
    typeof window !== 'undefined' &&
    Boolean((window as any).__TAURI_INTERNALS__ || (window as any).__TAURI__);
  if (!isTauri) {
    return { url: previewUrl, isBlob: false };
  }
  try {
    const mod = await import('@tauri-apps/plugin-http');
    if (typeof mod.fetch !== 'function') {
      return { url: previewUrl, isBlob: false };
    }
    const controller = new AbortController();
    const timer = setTimeout(() => controller.abort(), 8000);
    const onAbort = () => controller.abort();
    signal?.addEventListener('abort', onAbort, { once: true });
    try {
      const res = await mod.fetch(previewUrl, {
        method: 'GET',
        signal: controller.signal,
      });
      if (!res.ok) return null;
      const buf = await res.arrayBuffer();
      if (!buf || buf.byteLength < 1024) return null;
      const blob = new Blob([buf], { type: 'audio/mpeg' });
      return { url: URL.createObjectURL(blob), isBlob: true };
    } finally {
      clearTimeout(timer);
      signal?.removeEventListener('abort', onAbort);
    }
  } catch {
    return null;
  }
}

// ── Round-robin balanced runner ─────────────────────────────────────────────

function roundRobinSelect(
  buckets: UnheardDiscoveryCandidate[][],
  limit: number,
  maxPerArtist: number
): UnheardDiscoveryCandidate[] {
  const out: UnheardDiscoveryCandidate[] = [];
  const seenIds = new Set<string>();
  const seenBaseKeys = new Set<string>();
  const artistCounts = new Map<string, number>();

  let round = 0;
  let addedAny = true;
  while (out.length < limit && addedAny) {
    addedAny = false;
    for (const bucket of buckets) {
      if (round >= bucket.length) continue;
      addedAny = true;
      const cand = bucket[round];
      const id = String(cand.track.providerTrackId || cand.track.id || '');
      const bk = discoveryBaseTrackKey(cand.track.title, cand.track.artist);
      if (!id || !bk || seenIds.has(id) || seenBaseKeys.has(bk)) continue;
      const artistKey = unheardCanonicalArtistKey(splitCollaboratorArtists(cand.track.artist)[0] || cand.track.artist);
      const count = artistCounts.get(artistKey) || 0;
      if (count >= maxPerArtist) continue;
      seenIds.add(id);
      seenBaseKeys.add(bk);
      artistCounts.set(artistKey, count + 1);
      out.push(cand);
      if (out.length >= limit) break;
    }
    round++;
  }
  return out;
}

function buildMoodSearchQueries(query: UnheardTunerQuery, rotation: number): string[] {
  const langPrefix =
    query.language === 'english'
      ? 'english'
      : query.language === 'hindi'
        ? 'hindi'
        : query.language === 'punjabi'
          ? 'punjabi'
          : query.language === 'instrumental'
            ? 'instrumental'
            : '';
  const eraTerm =
    query.era === 'fresh'
      ? 'new releases'
      : query.era === 'deepCuts'
        ? 'deep cuts hidden gems'
        : 'discover';
  const moodTerm =
    query.moods.length > 0
      ? query.moods[rotation % query.moods.length]
      : query.language === 'instrumental'
        ? 'ambient focus'
        : 'indie alternative';
  const q1 = `${langPrefix} ${moodTerm} ${eraTerm}`.trim();
  const q2 = `${langPrefix} ${eraTerm} songs`.trim();
  return q1 === q2 ? [q1] : [q1, q2];
}

/**
 * Main Unheard Discovery orchestrator matching MELØ Android 1.0.0+117–118 accuracy.
 */
export async function runUnheardDiscovery(params: {
  query: UnheardTunerQuery;
  fallbackSeeds?: string[];
  penalizedArtists?: string[];
  exclusions: DiscoveryExclusionSets;
  rotation?: number;
  signal?: AbortSignal;
}): Promise<UnheardDiscoveryCandidate[]> {
  const { query, exclusions, signal } = params;
  const rotation = params.rotation ?? Math.floor(Date.now() / 60000);
  const limit = Math.max(6, Math.min(40, query.limit || 24));
  const allowInstrumental = query.language === 'instrumental';
  const gl = query.language === 'hindi' || query.language === 'punjabi' ? 'IN' : 'US';
  const allowJio = query.language === 'hindi' || query.language === 'punjabi' || query.language === 'any';
  const explicitSeedKeys = new Set(
    query.seedArtists.map(unheardCanonicalArtistKey).filter(Boolean)
  );
  const penalizedKeys = new Set(
    (params.penalizedArtists || [])
      .map(unheardCanonicalArtistKey)
      .filter((k) => k && !explicitSeedKeys.has(k))
  );

  const filterPool = (
    list: UnheardDiscoveryCandidate[],
    targetArtist?: string,
    excludeKeys?: Set<string>
  ): UnheardDiscoveryCandidate[] => {
    const out: UnheardDiscoveryCandidate[] = [];
    const seen = new Set<string>();
    for (const cand of list) {
      const t = cand.track;
      if (!t.title || !t.artist) continue;
      if (isCompilationOrPlaylistArtist(t.artist)) continue;
      if (isJunkDiscoveryVariant(t.title, { allowInstrumental })) continue;
      const dur = Number(t.duration) || 0;
      if (dur > 0 && (dur < 75 || dur > 540)) continue;
      if (isCandidateExcluded(t, exclusions)) continue;
      if (!matchesRequestedLanguage(t, query.language)) continue;
      if (targetArtist && !trackMatchesTargetArtist(t.artist, targetArtist)) continue;
      const primaryKey = unheardCanonicalArtistKey(splitCollaboratorArtists(t.artist)[0] || t.artist);
      if (penalizedKeys.size > 0 && penalizedKeys.has(primaryKey)) continue;
      if (excludeKeys && excludeKeys.has(primaryKey)) continue;
      const bk = discoveryBaseTrackKey(t.title, t.artist);
      if (!bk || seen.has(bk)) continue;
      seen.add(bk);
      out.push(cand);
    }
    return out;
  };

  const explicitSeeds = query.seedArtists.map((s) => s.trim()).filter(Boolean).slice(0, 3);

  // Mode A: By Selected (exact tracks BY ALL selected artists, round-robin balanced)
  if (explicitSeeds.length > 0 && query.artistScope === 'selectedArtists') {
    const perSeedBuckets = await Promise.all(
      explicitSeeds.map(async (seed) => {
        const [dz, yt, jio] = await Promise.all([
          fetchSelectedArtistDeezerTracks(seed, query.era, signal),
          fetchYoutubeCatalogTracks(`${seed} official audio`, gl, `By ${seed}`),
          allowJio ? fetchJioSaavnTracks(seed, `By ${seed}`, signal) : Promise.resolve([]),
        ]);
        const merged = [...dz, ...yt, ...jio];
        return filterPool(merged, seed);
      })
    );
    const maxPerArtist = Math.ceil(limit / explicitSeeds.length) + 3;
    return roundRobinSelect(perSeedBuckets, limit, maxPerArtist);
  }

  // Mode B: Similar Artists (Hop-1 direct sonic neighbors only, excluding seeds)
  if (explicitSeeds.length > 0 && query.artistScope === 'similarArtists') {
    const seedKeys = new Set(explicitSeeds.map(unheardCanonicalArtistKey).filter(Boolean));
    const perSeedBuckets = await Promise.all(
      explicitSeeds.map(async (seed) => {
        const neighbors = await fetchSimilarArtistDeezerTracks(seed, seedKeys, signal);
        return filterPool(neighbors, undefined, seedKeys);
      })
    );
    return roundRobinSelect(perSeedBuckets, limit, 2);
  }

  // Open Unheard Mix (using mood/language/era + optional library artist seeds)
  const fallback = (params.fallbackSeeds || []).filter(Boolean).slice(0, 3);
  const queries = buildMoodSearchQueries(query, rotation);
  const seedBuckets = await Promise.all([
    ...fallback.map(async (seed) => {
      const rel = await fetchSimilarArtistDeezerTracks(seed, new Set([unheardCanonicalArtistKey(seed)]), signal);
      return filterPool(rel);
    }),
    ...queries.map(async (q) => {
      const [dzData, yt, jio] = await Promise.all([
        safeJsonFetch<{ data?: Array<any> }>(
          `https://api.deezer.com/search?q=${encodeURIComponent(q)}&limit=18`,
          signal
        ),
        fetchYoutubeCatalogTracks(q, gl, query.moods[0] || (query.era === 'deepCuts' ? 'Deep Cut' : 'Unheard')),
        allowJio ? fetchJioSaavnTracks(q, query.moods[0] || 'Unheard', signal) : Promise.resolve([]),
      ]);
      const dzMapped = (dzData?.data || [])
        .map((item) =>
          mapDeezerTrack(item, {
            fallbackArtist: String(item?.artist?.name || ''),
            reasonTag: query.moods[0] || (query.era === 'deepCuts' ? 'Deep Cut' : 'Fresh Unheard'),
          })
        )
        .filter((c): c is UnheardDiscoveryCandidate => c !== null);
      return filterPool([...dzMapped, ...yt, ...jio]);
    }),
  ]);

  return roundRobinSelect(seedBuckets, limit, 2);
}
