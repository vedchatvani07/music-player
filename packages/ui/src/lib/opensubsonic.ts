import type { Track } from '../store/usePlayerStore';

// Clean-room RFC 1321 MD5 implementation (zero external npm dependencies)
const MD5_S = [
  7, 12, 17, 22, 7, 12, 17, 22, 7, 12, 17, 22, 7, 12, 17, 22,
  5, 9, 14, 20, 5, 9, 14, 20, 5, 9, 14, 20, 5, 9, 14, 20,
  4, 11, 16, 23, 4, 11, 16, 23, 4, 11, 16, 23, 4, 11, 16, 23,
  6, 10, 15, 21, 6, 10, 15, 21, 6, 10, 15, 21, 6, 10, 15, 21,
];
const MD5_K = Array.from({ length: 64 }, (_, i) =>
  Math.floor(Math.abs(Math.sin(i + 1)) * 0x100000000) >>> 0
);

export function md5Hex(input: string): string {
  const bytes = new TextEncoder().encode(input);
  const bitLen = bytes.length * 8;
  const paddedLen = (((bytes.length + 8) >> 6) + 1) << 6;
  const padded = new Uint8Array(paddedLen);
  padded.set(bytes);
  padded[bytes.length] = 0x80;

  const dv = new DataView(padded.buffer);
  dv.setUint32(paddedLen - 8, bitLen >>> 0, true);
  dv.setUint32(paddedLen - 4, Math.floor(bitLen / 0x100000000) >>> 0, true);

  let a0 = 0x67452301;
  let b0 = 0xefcdab89;
  let c0 = 0x98badcfe;
  let d0 = 0x10325476;

  for (let offset = 0; offset < paddedLen; offset += 64) {
    const M = new Uint32Array(16);
    for (let j = 0; j < 16; j++) {
      M[j] = dv.getUint32(offset + j * 4, true);
    }

    let A = a0;
    let B = b0;
    let C = c0;
    let D = d0;

    for (let i = 0; i < 64; i++) {
      let F = 0;
      let g = 0;
      if (i < 16) {
        F = (B & C) | (~B & D);
        g = i;
      } else if (i < 32) {
        F = (D & B) | (~D & C);
        g = (5 * i + 1) % 16;
      } else if (i < 48) {
        F = B ^ C ^ D;
        g = (3 * i + 5) % 16;
      } else {
        F = C ^ (B | ~D);
        g = (7 * i) % 16;
      }

      const temp = D;
      D = C;
      C = B;
      const sum = (A + F + MD5_K[i] + M[g]) >>> 0;
      const s = MD5_S[i];
      const rotated = ((sum << s) | (sum >>> (32 - s))) >>> 0;
      B = (B + rotated) >>> 0;
      A = temp;
    }

    a0 = (a0 + A) >>> 0;
    b0 = (b0 + B) >>> 0;
    c0 = (c0 + C) >>> 0;
    d0 = (d0 + D) >>> 0;
  }

  const out = new Uint8Array(16);
  const outView = new DataView(out.buffer);
  outView.setUint32(0, a0, true);
  outView.setUint32(4, b0, true);
  outView.setUint32(8, c0, true);
  outView.setUint32(12, d0, true);
  return Array.from(out)
    .map((b) => b.toString(16).padStart(2, '0'))
    .join('');
}

export interface OpenSubsonicCredentials {
  primaryUrl: string;
  alternateUrl?: string;
  username: string;
  password: string;
}

export interface OpenSubsonicPingResult {
  ok: boolean;
  usedUrl?: string;
  serverVersion?: string;
  serverType?: string;
  error?: string;
}

export function normalizeServerUrl(raw?: string | null): string {
  const trimmed = (raw || '').trim().replace(/\/+$/, '');
  if (!trimmed) return '';
  if (!trimmed.startsWith('http://') && !trimmed.startsWith('https://')) {
    return '';
  }
  try {
    const u = new URL(trimmed);
    const path = u.pathname.replace(/\/+$/, '');
    return `${u.origin}${path === '/' ? '' : path}`;
  } catch {
    return '';
  }
}

function generateSalt(len = 12): string {
  const chars = 'abcdefghijklmnopqrstuvwxyz0123456789';
  let out = '';
  for (let i = 0; i < len; i++) {
    out += chars[Math.floor(Math.random() * chars.length)];
  }
  return out;
}

export function buildOpenSubsonicUrl(
  baseUrl: string,
  endpoint: string,
  creds: { username: string; password: string },
  extraParams: Record<string, string | number | undefined> = {}
): string {
  const cleanBase = normalizeServerUrl(baseUrl);
  const salt = generateSalt();
  const token = md5Hex(`${creds.password}${salt}`);

  const params = new URLSearchParams();
  params.set('u', creds.username);
  params.set('t', token);
  params.set('s', salt);
  params.set('v', '1.16.1');
  params.set('c', 'MELO');
  params.set('f', 'json');

  for (const [k, v] of Object.entries(extraParams)) {
    if (v !== undefined && v !== null && String(v) !== '') {
      params.set(k, String(v));
    }
  }

  return `${cleanBase}/rest/${endpoint.replace(/^\/+/, '')}?${params.toString()}`;
}

async function getSmartFetch(): Promise<typeof fetch> {
  if (
    typeof window !== 'undefined' &&
    Boolean((window as any).__TAURI_INTERNALS__ || (window as any).__TAURI__)
  ) {
    try {
      const { fetch: tauriFetch } = await import('@tauri-apps/plugin-http');
      if (typeof tauriFetch === 'function') return tauriFetch as typeof fetch;
    } catch {}
  }
  return fetch;
}

let lastHealthyBaseUrl: string | null = null;

export function resetOpenSubsonicActiveHost(): void {
  lastHealthyBaseUrl = null;
}

export function getCandidateServerUrls(creds: {
  primaryUrl: string;
  alternateUrl?: string;
}): string[] {
  const primary = normalizeServerUrl(creds.primaryUrl);
  const alternate = normalizeServerUrl(creds.alternateUrl);
  const list: string[] = [];
  if (lastHealthyBaseUrl && (lastHealthyBaseUrl === primary || lastHealthyBaseUrl === alternate)) {
    list.push(lastHealthyBaseUrl);
  }
  if (primary && !list.includes(primary)) list.push(primary);
  if (alternate && !list.includes(alternate)) list.push(alternate);
  return list;
}

async function callOpenSubsonic<T = any>(
  creds: OpenSubsonicCredentials,
  endpoint: string,
  extraParams: Record<string, string | number | undefined> = {},
  timeoutMs = 2800
): Promise<{ data: T; usedUrl: string }> {
  const hosts = getCandidateServerUrls(creds);
  if (hosts.length === 0 || !creds.username || !creds.password) {
    throw new Error('Server connection is not configured.');
  }

  const fetcher = await getSmartFetch();
  let lastError: string = 'Could not reach server.';

  for (const host of hosts) {
    const controller = new AbortController();
    const timer = setTimeout(() => controller.abort(), timeoutMs);
    try {
      const url = buildOpenSubsonicUrl(host, endpoint, creds, extraParams);
      const res = await fetcher(url, { signal: controller.signal });
      if (!res.ok) {
        lastError = `Server returned status ${res.status}.`;
        continue;
      }
      const json: any = await res.json();
      const subResp = json?.['subsonic-response'];
      if (!subResp) {
        lastError = 'Invalid server response.';
        continue;
      }
      if (subResp.status !== 'ok') {
        const code = Number(subResp.error?.code || 0);
        if (code === 40 || code === 41) {
          throw new Error('Invalid username or password.');
        }
        throw new Error(subResp.error?.message || 'Server request failed.');
      }
      lastHealthyBaseUrl = host;
      return { data: subResp as T, usedUrl: host };
    } catch (err: any) {
      if (err?.message === 'Invalid username or password.') {
        throw err;
      }
      lastError = err?.message || 'Could not reach server.';
    } finally {
      clearTimeout(timer);
    }
  }

  throw new Error(lastError);
}

export function buildOpenSubsonicCoverUrl(
  creds: OpenSubsonicCredentials,
  coverArtId?: string | null,
  size = 600
): string | undefined {
  if (!coverArtId) return undefined;
  const host = getCandidateServerUrls(creds)[0];
  if (!host) return undefined;
  return buildOpenSubsonicUrl(host, 'getCoverArt.view', creds, {
    id: coverArtId,
    size,
  });
}

export function mapSubsonicSongToTrack(
  song: any,
  creds: OpenSubsonicCredentials
): Track {
  const rawId = String(song.id || '');
  const title = String(song.title || 'Unknown Title');
  const artist = String(song.artist || song.displayArtist || 'Unknown Artist');
  const coverUrl = song.coverArt
    ? buildOpenSubsonicCoverUrl(creds, String(song.coverArt))
    : undefined;
  const suffix = String(song.suffix || '').toLowerCase();
  const isRawLossless =
    suffix === 'flac' || suffix === 'alac' || suffix === 'wav' || suffix === 'aiff';

  return {
    id: `os:${rawId}`,
    providerTrackId: `os:${rawId}`,
    provider: 'opensubsonic',
    title,
    artist,
    album: song.album ? String(song.album) : undefined,
    albumId: song.albumId ? `os-alb:${String(song.albumId)}` : undefined,
    albumArt: coverUrl,
    duration: Number(song.duration) || 0,
    explicit: false,
    isStreamable: true,
    genres: song.genre ? [String(song.genre)] : undefined,
    ...(isRawLossless ? { qualityTag: 'Lossless' } : {}),
  } as Track;
}

export async function pingOpenSubsonic(
  creds: OpenSubsonicCredentials
): Promise<OpenSubsonicPingResult> {
  try {
    const { data, usedUrl } = await callOpenSubsonic<any>(creds, 'ping.view', {}, 3500);
    return {
      ok: true,
      usedUrl,
      serverVersion: data?.serverVersion || data?.version,
      serverType: data?.type || 'OpenSubsonic',
    };
  } catch (err: any) {
    return {
      ok: false,
      error: err?.message || 'Could not reach server.',
    };
  }
}

export async function searchOpenSubsonic(
  creds: OpenSubsonicCredentials,
  query: string,
  songCount = 25,
  albumCount = 12,
  artistCount = 8
): Promise<{
  songs: Track[];
  albums: Array<{ id: string; title: string; artist: string; year: string; thumbnail: string; type: string }>;
  artists: Array<{ id: string; name: string; subscribers: string; thumbnail: string }>;
}> {
  const { data } = await callOpenSubsonic<any>(creds, 'search3.view', {
    query,
    songCount,
    albumCount,
    artistCount,
  });
  const sr3 = data?.searchResult3 || {};
  const songs = Array.isArray(sr3.song)
    ? sr3.song.map((s: any) => mapSubsonicSongToTrack(s, creds))
    : [];
  const albums = Array.isArray(sr3.album)
    ? sr3.album.map((a: any) => ({
        id: `os-alb:${String(a.id || '')}`,
        title: String(a.name || a.title || ''),
        artist: String(a.artist || ''),
        year: a.year ? String(a.year) : '',
        thumbnail: a.coverArt ? buildOpenSubsonicCoverUrl(creds, String(a.coverArt)) || '' : '',
        type: 'Album',
      }))
    : [];
  const artists = Array.isArray(sr3.artist)
    ? sr3.artist.map((a: any) => ({
        id: String(a.name || a.id || ''),
        name: String(a.name || ''),
        subscribers: a.albumCount ? `${a.albumCount} Albums` : 'Personal Library',
        thumbnail: a.coverArt ? buildOpenSubsonicCoverUrl(creds, String(a.coverArt)) || '' : '',
      }))
    : [];

  return { songs, albums, artists };
}

export async function fetchOpenSubsonicLibraryIndex(
  creds: OpenSubsonicCredentials,
  size = 40
): Promise<{
  albums: Array<{ id: string; title: string; artist: string; year: string; thumbnail: string; trackCount?: number }>;
  tracks: Track[];
}> {
  const [albumListRes, randomRes] = await Promise.all([
    callOpenSubsonic<any>(creds, 'getAlbumList2.view', { type: 'newest', size }).catch(() => null),
    callOpenSubsonic<any>(creds, 'getRandomSongs.view', { size: Math.min(30, size) }).catch(() => null),
  ]);

  const rawAlbums = albumListRes?.data?.albumList2?.album || [];
  const albums = Array.isArray(rawAlbums)
    ? rawAlbums.map((a: any) => ({
        id: `os-alb:${String(a.id || '')}`,
        title: String(a.name || a.title || ''),
        artist: String(a.artist || 'Unknown Artist'),
        year: a.year ? String(a.year) : '',
        thumbnail: a.coverArt ? buildOpenSubsonicCoverUrl(creds, String(a.coverArt)) || '' : '',
        trackCount: Number(a.songCount) || undefined,
      }))
    : [];

  const rawSongs = randomRes?.data?.randomSongs?.song || [];
  const tracks = Array.isArray(rawSongs)
    ? rawSongs.map((s: any) => mapSubsonicSongToTrack(s, creds))
    : [];

  return { albums, tracks };
}

export async function fetchOpenSubsonicAlbumTracks(
  creds: OpenSubsonicCredentials,
  albumId: string
): Promise<{
  title: string;
  artist: string;
  year?: string;
  thumbnail?: string;
  tracks: Track[];
} | null> {
  const cleanId = albumId.replace(/^os-alb:/, '');
  const { data } = await callOpenSubsonic<any>(creds, 'getAlbum.view', { id: cleanId });
  const alb = data?.album;
  if (!alb) return null;
  const rawSongs = Array.isArray(alb.song) ? alb.song : [];
  return {
    title: String(alb.name || alb.title || 'Album'),
    artist: String(alb.artist || 'Unknown Artist'),
    year: alb.year ? String(alb.year) : undefined,
    thumbnail: alb.coverArt ? buildOpenSubsonicCoverUrl(creds, String(alb.coverArt)) : undefined,
    tracks: rawSongs.map((s: any) => mapSubsonicSongToTrack(s, creds)),
  };
}

/**
 * Resolves a streamable URL with primary -> alternate host failover.
 * For downloads (`rawDownload: true`) or lossless playback, enforces `format=raw`
 * so server-side FFmpeg transcoding never corrupts or truncates audio.
 */
export async function resolveOpenSubsonicStreamUrl(
  creds: OpenSubsonicCredentials,
  trackId: string,
  options: { rawDownload?: boolean; preferRaw?: boolean; maxBitRate?: number } = {}
): Promise<string | null> {
  const cleanId = trackId.replace(/^os:/, '').trim();
  if (!cleanId || !creds.username || !creds.password) return null;

  const hosts = getCandidateServerUrls(creds);
  if (hosts.length === 0) return null;

  const fetcher = await getSmartFetch();
  const useRaw = options.rawDownload !== false ? Boolean(options.rawDownload || options.preferRaw) : false;

  for (const host of hosts) {
    const streamParams: Record<string, string | number | undefined> = {
      id: cleanId,
      ...(useRaw
        ? { format: 'raw' }
        : options.maxBitRate
        ? { maxBitRate: options.maxBitRate }
        : {}),
    };

    const url = buildOpenSubsonicUrl(host, 'stream.view', creds, streamParams);
    const controller = new AbortController();
    const timer = setTimeout(() => controller.abort(), 2500);
    try {
      const probe = await fetcher(url, {
        headers: { Range: 'bytes=0-1023' },
        signal: controller.signal,
      });
      if (probe.ok || probe.status === 206) {
        lastHealthyBaseUrl = host;
        return url;
      }
    } catch {
      // Fail over to alternate URL
    } finally {
      clearTimeout(timer);
    }
  }

  // Last fallback: return URL for top candidate host if probes were strict
  return buildOpenSubsonicUrl(hosts[0], 'stream.view', creds, {
    id: cleanId,
    ...(useRaw ? { format: 'raw' } : {}),
  });
}
