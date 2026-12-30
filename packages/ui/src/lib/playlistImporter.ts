/**
 * Playlist importer core (Apple Music + Spotify) desktop parity.
 * Pure parsers + rate-limit-safe worker pipeline, all injectable for tests.
 */

export type FetchLike = (input: string, init?: RequestInit) => Promise<Response>;

export const IMPORTER_USER_AGENT =
  'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36';
export const IMPORTER_TIMEOUT_MS = 10_000;
export const TRACK_RESOLVE_TIMEOUT_MS = 6000;
export const IMPORT_WORKERS = 2;
export const IMPORT_PACING_MS = 200;
export const CHUNK_FLUSH_EVERY = 10;
export const DURATION_MATCH_DELTA_MS = 15_000;
export const PUBLIC_PLAYLIST_ERROR = "Couldn't read tracks — make sure the playlist is set to Public";

export interface ImportedPlaylistTrack {
  title: string;
  artist: string;
  album?: string;
  durationMs?: number;
  isrc?: string;
  sourceId?: string;
}

export interface ImportedPlaylistData {
  provider: 'apple' | 'spotify';
  title: string;
  tracks: ImportedPlaylistTrack[];
}

export interface AppleNormalizedUrl {
  kind: 'playlist' | 'album';
  storefront: string;
  id: string;
  canonicalUrl: string;
  isSingleTrack: false;
}

export interface SpotifyNormalizedUrl {
  kind: 'playlist' | 'album' | 'track';
  id: string;
  canonicalUrl: string;
}

export function isShortLink(url: string): boolean {
  return /(?:spotify\.link|spoti\.fi|apple\.co|music\.apple\.com\/[a-z]{2}\/playlist\/[^/]+\/[A-Za-z0-9._-]+)/i.test(url) &&
    (/(?:spotify\.link|spoti\.fi|apple\.co)/i.test(url) || /[?&](?:ls|l)=/.test(url));
}

/** Follow 301/302/307/308 redirects manually so short links resolve to canonical URLs. */
export async function resolveRedirects(url: string, fetchImpl: FetchLike, maxHops = 5): Promise<string> {
  let current = String(url || '').trim();
  for (let i = 0; i < maxHops; i++) {
    try {
      const res = await fetchImpl(current, {
        method: 'GET',
        redirect: 'manual',
        headers: { 'User-Agent': IMPORTER_USER_AGENT },
        signal: AbortSignal.timeout(IMPORTER_TIMEOUT_MS),
      });
      const status = res.status;
      if ([301, 302, 303, 307, 308].includes(status)) {
        const location = res.headers?.get?.('location');
        if (location) {
          current = new URL(location, current).toString();
          continue;
        }
      }
      break;
    } catch {
      break;
    }
  }
  return current;
}

export function normalizeAppleMusicUrl(rawUrl: string): AppleNormalizedUrl | null {
  const raw = String(rawUrl || '').trim();
  if (!/music\.apple\.com/i.test(raw)) return null;
  let parsed: URL;
  try {
    parsed = new URL(raw);
  } catch {
    return null;
  }
  const path = parsed.pathname.replace(/\/+$/, '');
  const match = path.match(/(?:([a-z]{2})\/)?(playlist|album)\/([^/\s?#]+)\/([A-Za-z0-9._-]+)/i);
  if (!match) return null;
  const storefront = (match[1] || 'us').toLowerCase();
  const kind = match[2].toLowerCase() as 'playlist' | 'album';
  const rawId = decodeURIComponent(match[4]);
  const id = kind === 'playlist' && !rawId.startsWith('pl.') ? `pl.${rawId}` : rawId;
  return {
    kind,
    storefront,
    id,
    canonicalUrl: `https://music.apple.com/${storefront}/${kind}/${match[3]}/${id}`,
    isSingleTrack: false,
  };
}

export function normalizeSpotifyUrl(rawUrl: string): SpotifyNormalizedUrl | null {
  const raw = String(rawUrl || '').trim();
  const uriMatch = raw.match(/^spotify:(playlist|album|track):([A-Za-z0-9]{10,})$/i);
  if (uriMatch) {
    return {
      kind: uriMatch[1].toLowerCase() as any,
      id: uriMatch[2],
      canonicalUrl: `https://open.spotify.com/${uriMatch[1].toLowerCase()}/${uriMatch[2]}`,
    };
  }
  if (!/spotify\.com/i.test(raw)) return null;
  let parsed: URL;
  try {
    parsed = new URL(raw);
  } catch {
    return null;
  }
  // Strip regional /intl-*/ and /embed/ prefixes and query params.
  const match = parsed.pathname.match(/(?:intl-[a-z-]+\/)?(?:embed\/)?(playlist|album|track)\/([A-Za-z0-9]{10,})/i);
  if (!match) return null;
  const kind = match[1].toLowerCase() as 'playlist' | 'album' | 'track';
  return {
    kind,
    id: match[2],
    canonicalUrl: `https://open.spotify.com/${kind}/${match[2]}`,
  };
}

function decodeHtml(text: string): string {
  return String(text || '')
    .replace(/&amp;/g, '&')
    .replace(/&lt;/g, '<')
    .replace(/&gt;/g, '>')
    .replace(/&quot;/g, '"')
    .replace(/&#39;|&apos;/g, "'");
}

/** Recursively walks any JSON root (array/object) and collects all trackLockup entries in order. */
export function extractAppleTrackLockups(root: any): ImportedPlaylistTrack[] {
  const out: ImportedPlaylistTrack[] = [];
  const seen = new Set<string>();
  const visit = (node: any) => {
    if (!node) return;
    if (Array.isArray(node)) {
      for (const n of node) visit(n);
      return;
    }
    if (typeof node !== 'object') return;
    // Apple SSR uses trackLockup / songLockup shapes with playAction or songName/artistName.
    const isLockup = node.trackLockup || node.songLockup || (node.playAction && (node.playAction.title || node.artistName)) || (node.songName && node.artistName);
    const source = node.trackLockup || node.songLockup || node;
    if (isLockup && source && typeof source === 'object') {
      const title = source.songName || source.name || source.title || source.playAction?.title || '';
      const artist = source.artistName || source.subtitle || source.playAction?.subtitle || source.artist || '';
      const album = source.albumName || source.collectionName || source.album || '';
      const durationMs = source.durationInMillis || source.durationMillis || source.duration || undefined;
      const id = source.id || source.songId || source.playAction?.id || '';
      const key = id || `${title}|${artist}`;
      if (title && !seen.has(key)) {
        seen.add(key);
        out.push({
          title: decodeHtml(String(title)),
          artist: decodeHtml(String(artist)),
          album: album ? decodeHtml(String(album)) : undefined,
          durationMs: typeof durationMs === 'number' ? durationMs : undefined,
          sourceId: id ? String(id) : undefined,
        });
      }
    }
    for (const key of Object.keys(node)) {
      const val = node[key];
      if (val && typeof val === 'object') visit(val);
    }
  };
  visit(root);
  return out;
}

/** Extracts all serialized-server-data JSON blocks and collects all trackLockups. */
export function parseAppleSerializedServerData(html: string): ImportedPlaylistTrack[] {
  const out: ImportedPlaylistTrack[] = [];
  const seen = new Set<string>();
  const scriptRegex = /<script[^>]*id=["']serialized-server-data["'][^>]*>([\s\S]*?)<\/script>/gi;
  let match: RegExpExecArray | null;
  while ((match = scriptRegex.exec(html)) !== null) {
    try {
      const json = JSON.parse(match[1].trim());
      for (const track of extractAppleTrackLockups(json)) {
        const key = track.sourceId || `${track.title}|${track.artist}`;
        if (!seen.has(key)) {
          seen.add(key);
          out.push(track);
        }
      }
    } catch {}
  }
  return out;
}

export function extractApplePageTitle(html: string): string {
  const og = html.match(/<meta[^>]+property=["']og:title["'][^>]+content=["']([^"']+)["']/i);
  if (og) {
    const t = decodeHtml(og[1]).replace(/\s*[-–|]\s*Apple Music.*$/i, '').trim();
    if (t) return t;
  }
  const jsonTitle = html.match(/"title"\s*:\s*\{\s*"text"\s*:\s*"([^"]+)"/);
  return jsonTitle ? decodeHtml(jsonTitle[1]) : 'Imported Apple Music Playlist';
}

/** Layer 2: scrape anonymous web-storefront JWT from the JS bundle. */
export function extractAppleWebJwt(html: string, jsBundles: string[] = []): string | null {
  const candidates = [html, ...jsBundles];
  for (const text of candidates) {
    const m = String(text || '').match(/eyJhbGciOiJFUzI1NiIs[A-Za-z0-9._-]{30,}/);
    if (m) return m[0];
  }
  return null;
}

export function extractAppleJsBundleUrl(html: string): string | null {
  const m = html.match(/src=["']([^"']*\/assets\/index[^"']*\.js)["']/i) || html.match(/src=["']([^"']*index[~-][^"']*\.js)["']/i);
  if (!m) return null;
  try {
    return new URL(m[1], 'https://music.apple.com').toString();
  } catch {
    return null;
  }
}

export function extractAppleJsonLdTracks(html: string): ImportedPlaylistTrack[] {
  const out: ImportedPlaylistTrack[] = [];
  const seen = new Set<string>();
  const regex = /<script[^>]*type=["']application\/ld\+json["'][^>]*>([\s\S]*?)<\/script>/gi;
  let m: RegExpExecArray | null;
  while ((m = regex.exec(html)) !== null) {
    let json: any;
    try {
      json = JSON.parse(m[1].trim());
    } catch {
      continue;
    }
    const roots = Array.isArray(json) ? json : [json];
    const walk = (node: any) => {
      if (!node) return;
      if (Array.isArray(node)) {
        node.forEach(walk);
        return;
      }
      if (typeof node !== 'object') return;
      const type = node['@type'];
      const isPlaylist = type === 'MusicPlaylist' || (Array.isArray(type) && type.includes('MusicPlaylist'));
      if (isPlaylist) {
        const items = node.track?.itemListElement || node.itemListElement || node.track || [];
        for (const item of Array.isArray(items) ? items : [items]) {
          const song = item?.item || item;
          const name = song?.name || song?.title;
          if (!name) continue;
          const artist = typeof song?.byArtist === 'string' ? song.byArtist : song?.byArtist?.name || '';
          const key = `${name}|${artist}`;
          if (seen.has(key)) continue;
          seen.add(key);
          const durRaw = song?.duration || song?.durationISO8601;
          let durationMs: number | undefined;
          if (typeof durRaw === 'string') {
            const pm = durRaw.match(/PT(?:(\d+)M)?(?:(\d+)S)?/i);
            if (pm) durationMs = (parseInt(pm[1] || '0', 10) * 60 + parseInt(pm[2] || '0', 10)) * 1000;
          }
          out.push({ title: String(name), artist: String(artist), durationMs, sourceId: song?.['@id'] });
        }
      }
      for (const k of Object.keys(node)) {
        if (node[k] && typeof node[k] === 'object') walk(node[k]);
      }
    };
    walk(json);
  }
  return out;
}

export async function fetchApplePlaylist(params: {
  url: string;
  fetchImpl: FetchLike;
  onProgress?: (msg: string) => void;
}): Promise<ImportedPlaylistData> {
  const resolved = await resolveRedirects(params.url, params.fetchImpl);
  const norm = normalizeAppleMusicUrl(resolved) || normalizeAppleMusicUrl(params.url);
  if (!norm) throw new Error('Invalid Apple Music URL');
  const headers = {
    'User-Agent': IMPORTER_USER_AGENT,
    'Accept-Language': 'en-US,en;q=0.9',
    Accept: 'text/html,application/xhtml+xml',
  };
  const res = await params.fetchImpl(norm.canonicalUrl, { headers, signal: AbortSignal.timeout(IMPORTER_TIMEOUT_MS) });
  if (!res.ok) throw new Error(`Apple Music returned HTTP ${res.status}`);
  const html = await res.text();
  const title = extractApplePageTitle(html);
  let tracks = parseAppleSerializedServerData(html);

  if (tracks.length <= 1 || parseAppleSerializedServerData(html).length < 2) {
    // Layer 2: anonymous web storefront JWT + amp-api pagination.
    try {
      params.onProgress?.('Fetching full Apple Music tracklist...');
      let jwt = extractAppleWebJwt(html);
      if (!jwt) {
        const bundleUrl = extractAppleJsBundleUrl(html);
        if (bundleUrl) {
          const jsRes = await params.fetchImpl(bundleUrl, { headers, signal: AbortSignal.timeout(IMPORTER_TIMEOUT_MS) });
          if (jsRes.ok) jwt = extractAppleWebJwt(await jsRes.text());
        }
      }
      if (jwt) {
        const playlistId = norm.id.replace(/^pl\./, '');
        let nextUrl: string | null =
          `https://amp-api.music.apple.com/v1/catalog/${norm.storefront}/playlists/${encodeURIComponent(playlistId)}/tracks?limit=100`;
        const apiTracks: ImportedPlaylistTrack[] = [];
        const seen = new Set<string>();
        let pages = 0;
        while (nextUrl && pages < 5) {
          pages += 1;
          // Always append limit=100 when next omits it.
          const pageUrl = new URL(nextUrl);
          if (!pageUrl.searchParams.has('limit')) pageUrl.searchParams.set('limit', '100');
          const apiRes = await params.fetchImpl(pageUrl.toString(), {
            headers: {
              ...headers,
              Authorization: `Bearer ${jwt}`,
              Origin: 'https://music.apple.com',
              Referer: 'https://music.apple.com/',
            },
            signal: AbortSignal.timeout(IMPORTER_TIMEOUT_MS),
          });
          if (!apiRes.ok) break;
          const json: any = await apiRes.json();
          for (const item of json?.data || []) {
            const attrs = item?.attributes || {};
            const tTitle = attrs.name || item?.name;
            if (!tTitle) continue;
            const key = item.id || `${tTitle}|${attrs.artistName || ''}`;
            if (seen.has(key)) continue;
            seen.add(key);
            const dur = attrs.durationInMillis || attrs.durationMillis;
            apiTracks.push({
              title: String(tTitle),
              artist: String(attrs.artistName || ''),
              album: attrs.albumName || undefined,
              durationMs: typeof dur === 'number' ? dur : undefined,
              isrc: attrs.isrc || undefined,
              sourceId: item.id ? String(item.id) : undefined,
            });
          }
          nextUrl = json?.next ? new URL(json.next, 'https://amp-api.music.apple.com').toString() : null;
        }
        if (apiTracks.length > tracks.length) tracks = apiTracks;
      }
    } catch {}
  }

  if (tracks.length <= 1) {
    const jsonLd = extractAppleJsonLdTracks(html);
    if (jsonLd.length > tracks.length) tracks = jsonLd;
  }
  if (tracks.length === 0) throw new Error(PUBLIC_PLAYLIST_ERROR);
  return { provider: 'apple', title, tracks };
}

/** Layer 1: Spotify embed __NEXT_DATA__ parsing. */
export function parseSpotifyEmbedHtml(html: string): ImportedPlaylistData | null {
  const seen = new Set<string>();
  const tracks: ImportedPlaylistTrack[] = [];
  let title = 'Imported Spotify Playlist';
  const addTrack = (t: any) => {
    if (!t) return;
    const name = t.title || t.name || t.trackName;
    if (!name) return;
    const artist = t.subtitle || t.artists?.[0]?.name || (Array.isArray(t.artists) ? t.artists.map((a: any) => a?.name).filter(Boolean).join(', ') : '') || t.artist || '';
    const durMs = t.duration || t.durationMs || (typeof t.duration_ms === 'number' ? t.duration_ms : undefined);
    const key = t.uid || t.id || `${name}|${artist}`;
    if (seen.has(key)) return;
    seen.add(key);
    tracks.push({ title: String(name), artist: String(artist), durationMs: typeof durMs === 'number' ? durMs : undefined, sourceId: t.uid || t.id });
  };

  const scriptRegex = /<script[^>]*id=["']__NEXT_DATA__["'][^>]*>([\s\S]*?)<\/script>/gi;
  let m: RegExpExecArray | null;
  while ((m = scriptRegex.exec(html)) !== null) {
    try {
      const json = JSON.parse(m[1].trim());
      const entity = json?.props?.pageProps?.state?.data?.entity || json?.props?.pageProps?.entity;
      if (entity) {
        title = entity.name || entity.title || title;
        const list = entity.trackList || entity.tracks?.items || entity.tracks || [];
        if (Array.isArray(list)) list.forEach(addTrack);
      }
    } catch {}
  }
  return tracks.length > 0 ? { provider: 'spotify', title, tracks } : null;
}

/** Layer 2: recursive embedded JSON / meta fallback; never stop at one track. */
export function parseSpotifyEmbeddedFallback(html: string): ImportedPlaylistData | null {
  const tracks: ImportedPlaylistTrack[] = [];
  const seen = new Set<string>();
  const add = (title: string, artist: string, durationMs?: number, id?: string) => {
    if (!title) return;
    const key = id || `${title}|${artist}`;
    if (seen.has(key)) return;
    seen.add(key);
    tracks.push({ title: decodeHtml(title), artist: decodeHtml(artist || ''), durationMs, sourceId: id });
  };

  // music:song meta tags
  const metaRegex = /<meta[^>]+property=["']music:song["'][^>]+content=["']([^"']+)["']/gi;
  let m: RegExpExecArray | null;
  while ((m = metaRegex.exec(html)) !== null) {
    const parts = decodeHtml(m[1]).split(/\s+-\s+/);
    if (parts.length >= 2) add(parts[1], parts[0]);
  }

  // Recursive JSON-ish parse of any embedded script blocks.
  const scriptRegex = /<script[^>]*type=["']application\/json["'][^>]*>([\s\S]*?)<\/script>/gi;
  while ((m = scriptRegex.exec(html)) !== null) {
    let root: any;
    try {
      root = JSON.parse(m[1].trim());
    } catch {
      continue;
    }
    const visit = (node: any, depth = 0) => {
      if (!node || depth > 12) return;
      if (Array.isArray(node)) {
        for (const n of node) visit(n, depth + 1);
        return;
      }
      if (typeof node !== 'object') return;
      if (Array.isArray(node.trackList)) {
        for (const t of node.trackList) {
          const name = t?.title || t?.name;
          if (name) {
            const artist = t?.subtitle || t?.artists?.[0]?.name || t?.artist || '';
            add(String(name), String(artist), t?.duration || t?.durationMs, t?.uid || t?.id);
          }
        }
      }
      for (const v of Object.values(node)) {
        if (v && typeof v === 'object') visit(v, depth + 1);
      }
    };
    visit(root);
  }
  return tracks.length > 0 ? { provider: 'spotify', title: 'Imported Spotify Playlist', tracks } : null;
}

export async function fetchSpotifyPlaylist(params: {
  url: string;
  fetchImpl: FetchLike;
  onProgress?: (msg: string) => void;
}): Promise<ImportedPlaylistData> {
  const resolved = await resolveRedirects(params.url, params.fetchImpl);
  const norm = normalizeSpotifyUrl(resolved) || normalizeSpotifyUrl(params.url);
  if (!norm) throw new Error('Invalid Spotify URL');
  const headers = { 'User-Agent': IMPORTER_USER_AGENT, Accept: 'text/html,application/xhtml+xml' };
  const embedUrl = `https://open.spotify.com/embed/${norm.kind}/${norm.id}`;
  params.onProgress?.('Reading Spotify playlist...');
  const res = await params.fetchImpl(embedUrl, { headers, signal: AbortSignal.timeout(IMPORTER_TIMEOUT_MS) });
  if (!res.ok) throw new Error(`Spotify returned HTTP ${res.status}`);
  const html = await res.text();
  let data = parseSpotifyEmbedHtml(html);
  if (!data || data.tracks.length <= 1) {
    const fallback = parseSpotifyEmbeddedFallback(html);
    if (fallback && (!data || fallback.tracks.length > data.tracks.length)) {
      data = { ...fallback, title: data?.title || fallback.title };
    }
  }
  // Only playlist URLs have the public-playlist guard (never single tracks/1-track singles).
  if (norm.kind === 'playlist' && (!data || data.tracks.length <= 1)) {
    throw new Error(PUBLIC_PLAYLIST_ERROR);
  }
  if (!data || data.tracks.length === 0) throw new Error(PUBLIC_PLAYLIST_ERROR);
  return data;
}

export function cleanImportSearchTitle(title: string): string {
  return String(title || '')
    .replace(/[\(\[][^\)\]]*[\)\]]/g, ' ')
    .replace(/\s+-\s*(remaster(ed)?|live|radio edit|acoustic|from\s+"[^"]*"|feat\.?.*|ft\.?.*).*$/i, ' ')
    .replace(/\s+(feat\.?|ft\.?|featuring)\s+.*$/i, ' ')
    .replace(/\s+/g, ' ')
    .trim();
}

export function primaryImportArtist(artist: string): string {
  return String(artist || '')
    .split(/\s*(?:,|&|•|\/|\bfeat\.?\b|\bft\.?\b|\bfeaturing\b)\s*/i)[0]
    .trim();
}

export interface ResolvedImportCandidate {
  id?: string;
  title: string;
  artist: string;
  duration?: number; // seconds
  sourceId?: string;
}

export interface ImportPipelineOptions {
  fetchImpl: FetchLike;
  searchInnerTube: (query: string) => Promise<ResolvedImportCandidate[]>;
  searchJioSaavn?: (query: string) => Promise<ResolvedImportCandidate[]>;
  onProgress?: (message: string) => void;
  onChunk?: (matched: ResolvedImportCandidate[]) => Promise<void> | void;
  onMatched?: (track: ResolvedImportCandidate, source: ImportedPlaylistTrack) => void;
  signal?: AbortSignal;
  pacingMs?: number;
  timeoutMs?: number;
}

export interface ImportPipelineResult {
  matched: ResolvedImportCandidate[];
  skippedTracks: ImportedPlaylistTrack[];
  summary: string;
}

function withTimeout<T>(promise: Promise<T>, ms: number, label: string): Promise<T> {
  return new Promise<T>((resolve, reject) => {
    const timer = setTimeout(() => reject(new Error(`${label} timed out after ${ms}ms`)), ms);
    promise.then(
      (v) => {
        clearTimeout(timer);
        resolve(v);
      },
      (e) => {
        clearTimeout(timer);
        reject(e);
      }
    );
  });
}

function pickBestImportCandidate(track: ImportedPlaylistTrack, candidates: ResolvedImportCandidate[]): ResolvedImportCandidate | null {
  if (!Array.isArray(candidates) || candidates.length === 0) return null;
  const wantedMs = track.durationMs || 0;
  let best: ResolvedImportCandidate | null = null;
  let bestScore = Number.POSITIVE_INFINITY;
  for (const c of candidates) {
    if (!c) continue;
    const candMs = (Number(c.duration) || 0) * 1000;
    if (wantedMs > 0 && candMs > 0 && Math.abs(candMs - wantedMs) > DURATION_MATCH_DELTA_MS) continue;
    const score = wantedMs > 0 && candMs > 0 ? Math.abs(candMs - wantedMs) : 0;
    if (score < bestScore) {
      bestScore = score;
      best = c;
    }
  }
  return best;
}

/**
 * Rate-limit-safe matching pipeline:
 * max 2 concurrent workers, 200ms dispatch pacing, 6s per-track timeout,
 * isolated try/catch, chunks of 10 persisted, progress + final summary.
 */
export async function resolveImportedPlaylistTracks(
  tracks: ImportedPlaylistTrack[],
  options: ImportPipelineOptions
): Promise<ImportPipelineResult> {
  const total = tracks.length;
  const startedAt = Date.now();
  const pacingMs = options.pacingMs ?? IMPORT_PACING_MS;
  const timeoutMs = options.timeoutMs ?? TRACK_RESOLVE_TIMEOUT_MS;
  const matchedByIndex: Array<ResolvedImportCandidate | null> = new Array(total).fill(null);
  const skippedTracks: ImportedPlaylistTrack[] = [];
  let completed = 0;
  let matchedCount = 0;
  let nextIndex = 0;
  let dispatchGate = 0;

  options.onProgress?.(`Found ${total} tracks · Matching 0 / ${total}...`);

  const resolveOne = async (index: number): Promise<void> => {
    const track = tracks[index];
    options.onProgress?.(`Found ${total} tracks · Matching ${completed} / ${total}...`);
    let resolved: ResolvedImportCandidate | null = null;
    try {
      const cleanTitle = cleanImportSearchTitle(track.title);
      const artist = primaryImportArtist(track.artist);
      const query = [cleanTitle, artist].filter(Boolean).join(' ').trim();
      if (query) {
        const inner = await withTimeout(options.searchInnerTube(query), timeoutMs, `InnerTube search for ${cleanTitle}`);
        resolved = pickBestImportCandidate(track, inner);
        if (!resolved && options.searchJioSaavn) {
          const jio = await withTimeout(options.searchJioSaavn(query), timeoutMs, `JioSaavn search for ${cleanTitle}`);
          resolved = pickBestImportCandidate(track, jio);
        }
      }
    } catch {
      resolved = null;
    }
    if (resolved) {
      matchedByIndex[index] = resolved;
      matchedCount += 1;
      options.onMatched?.(resolved, track);
    } else {
      skippedTracks.push(track);
    }
    completed += 1;
    options.onProgress?.(`Found ${total} tracks · Matching ${completed} / ${total}...`);
    if (completed % CHUNK_FLUSH_EVERY === 0 && options.onChunk) {
      const chunk = matchedByIndex.filter(Boolean) as ResolvedImportCandidate[];
      if (chunk.length > 0) await options.onChunk(chunk);
    }
  };

  const worker = async () => {
    while (true) {
      if (options.signal?.aborted) throw new Error('Import canceled');
      const index = nextIndex++;
      if (index >= total) return;
      // 200ms pacing between dispatches (shared gate across workers).
      const now = Date.now();
      const wait = Math.max(0, dispatchGate - now);
      // Small initial stagger only; after each dispatch set the next gate.
      if (wait > 0) await new Promise((r) => setTimeout(r, wait));
      dispatchGate = Date.now() + pacingMs;
      await resolveOne(index);
    }
  };

  const workerCount = Math.min(IMPORT_WORKERS, Math.max(1, total));
  await Promise.all(Array.from({ length: workerCount }, () => worker()));

  const matched = matchedByIndex.filter(Boolean) as ResolvedImportCandidate[];
  if (options.onChunk && matched.length > 0) await options.onChunk(matched);
  const unavailable = total - matched.length;
  const summary =
    unavailable > 0
      ? `Imported ${matched.length} of ${total} tracks (${unavailable} unavailable)`
      : `Imported ${matched.length} of ${total} tracks`;
  options.onProgress?.(summary);
  return { matched, skippedTracks, summary };
}
