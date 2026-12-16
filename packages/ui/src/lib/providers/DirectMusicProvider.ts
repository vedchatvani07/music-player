import { Track } from '../../store/usePlayerStore';
import { CategorizedSearchResults, ArtistData, AlbumData, MusicSuggestion, RecommendationShelf } from '../../hooks/queries';
import { normalizeTrackTitle, deduplicateTracks, isPreviewAudioUrl, isSameTrack } from '../trackDeduplication';
import { unifiedCatalogClient, NormalizedCatalogTrack } from './CatalogIngestionClient';
import { getRememberedAlbumMetadata, rememberAlbumMetadata, KnownAlbumMetadata } from '../albumNavigationCache';

export function mapCatalogTrackToMeloTrack(item: NormalizedCatalogTrack): Track {
  return {
    id: item.id,
    provider: item.provider,
    providerTrackId: item.id,
    title: item.title,
    artist: item.artist,
    album: item.album,
    albumArt: item.albumArt,
    duration: item.duration,
    streamUrl: undefined,
  };
}

function decodeHtml(str: string): string {
  if (!str) return '';
  return str
    .replace(/&quot;/g, '"')
    .replace(/&#039;/g, "'")
    .replace(/&apos;/g, "'")
    .replace(/&amp;/g, '&')
    .replace(/&lt;/g, '<')
    .replace(/&gt;/g, '>')
    .replace(/&#(\d+);/g, (_, dec) => String.fromCharCode(dec));
}

function upgradeImageUrl(url: string | undefined): string {
  if (!url) return 'https://images.unsplash.com/photo-1514525253161-7a46d19cd819?w=500&auto=format&fit=crop&q=80';
  return url
    .replace('50x50', '500x500')
    .replace('150x150', '500x500')
    .replace('100x100bb', '600x600bb');
}

async function getSmartFetch(): Promise<typeof fetch> {
  if (typeof window !== 'undefined') {
    try {
      const { fetch: tauriFetch } = await import('@tauri-apps/plugin-http');
      if (typeof tauriFetch === 'function') return tauriFetch as any;
    } catch {}
  }
  return fetch;
}

// ── Pure TypeScript DES-ECB Decryptor for JioSaavn encrypted_media_url ──────────
const DES_IP = [
  58, 50, 42, 34, 26, 18, 10,  2, 60, 52, 44, 36, 28, 20, 12,  4,
  62, 54, 46, 38, 30, 22, 14,  6, 64, 56, 48, 40, 32, 24, 16,  8,
  57, 49, 41, 33, 25, 17,  9,  1, 59, 51, 43, 35, 27, 19, 11,  3,
  61, 53, 45, 37, 29, 21, 13,  5, 63, 55, 47, 39, 31, 23, 15,  7
];
const DES_FP = [
  40,  8, 48, 16, 56, 24, 64, 32, 39,  7, 47, 15, 55, 23, 63, 31,
  38,  6, 46, 14, 54, 22, 62, 30, 37,  5, 45, 13, 53, 21, 61, 29,
  36,  4, 44, 12, 52, 20, 60, 28, 35,  3, 43, 11, 51, 19, 59, 27,
  34,  2, 42, 10, 50, 18, 58, 26, 33,  1, 41,  9, 49, 17, 57, 25
];
const DES_PC1 = [
  57, 49, 41, 33, 25, 17,  9,  1, 58, 50, 42, 34, 26, 18,
  10,  2, 59, 51, 43, 35, 27, 19, 11,  3, 60, 52, 44, 36,
  63, 55, 47, 39, 31, 23, 15,  7, 62, 54, 46, 38, 30, 22,
  14,  6, 61, 53, 45, 37, 29, 21, 13,  5, 28, 20, 12,  4
];
const DES_PC2 = [
  14, 17, 11, 24,  1,  5,  3, 28, 15,  6, 21, 10,
  23, 19, 12,  4, 26,  8, 16,  7, 27, 20, 13,  2,
  41, 52, 31, 37, 47, 55, 30, 40, 51, 45, 33, 48,
  44, 49, 39, 56, 34, 53, 46, 42, 50, 36, 29, 32
];
const DES_SHIFTS = [1, 1, 2, 2, 2, 2, 2, 2, 1, 2, 2, 2, 2, 2, 2, 1];
const DES_E = [
  32,  1,  2,  3,  4,  5,  4,  5,  6,  7,  8,  9,
   8,  9, 10, 11, 12, 13, 12, 13, 14, 15, 16, 17,
  16, 17, 18, 19, 20, 21, 20, 21, 22, 23, 24, 25,
  24, 25, 26, 27, 28, 29, 28, 29, 30, 31, 32,  1
];
const DES_S = [
  [
    14,  4, 13,  1,  2, 15, 11,  8,  3, 10,  6, 12,  5,  9,  0,  7,
     0, 15,  7,  4, 14,  2, 13,  1, 10,  6, 12, 11,  9,  5,  3,  8,
     4,  1, 14,  8, 13,  6,  2, 11, 15, 12,  9,  7,  3, 10,  5,  0,
    15, 12,  8,  2,  4,  9,  1,  7,  5, 11,  3, 14, 10,  0,  6, 13
  ],
  [
    15,  1,  8, 14,  6, 11,  3,  4,  9,  7,  2, 13, 12,  0,  5, 10,
     3, 13,  4,  7, 15,  2,  8, 14, 12,  0,  1, 10,  6,  9, 11,  5,
     0, 14,  7, 11, 10,  4, 13,  1,  5,  8, 12,  6,  9,  3,  2, 15,
    13,  8, 10,  1,  3, 15,  4,  2, 11,  6,  7, 12,  0,  5, 14,  9
  ],
  [
    10,  0,  9, 14,  6,  3, 15,  5,  1, 13, 12,  7, 11,  4,  2,  8,
    13,  7,  0,  9,  3,  4,  6, 10,  2,  8,  5, 14, 12, 11, 15,  1,
    13,  6,  4,  9,  8, 15,  3,  0, 11,  1,  2, 12,  5, 10, 14,  7,
     1, 10, 13,  0,  6,  9,  8,  7,  4, 15, 14,  3, 11,  5,  2, 12
  ],
  [
     7, 13, 14,  3,  0,  6,  9, 10,  1,  2,  8,  5, 11, 12,  4, 15,
    13,  8, 11,  5,  6, 15,  0,  3,  4,  7,  2, 12,  1, 10, 14,  9,
    10,  6,  9,  0, 12, 11,  7, 13, 15,  1,  3, 14,  5,  2,  8,  4,
     3, 15,  0,  6, 10,  1, 13,  8,  9,  4,  5, 11, 12,  7,  2, 14
  ],
  [
     2, 12,  4,  1,  7, 10, 11,  6,  8,  5,  3, 15, 13,  0, 14,  9,
    14, 11,  2, 12,  4,  7, 13,  1,  5,  0, 15, 10,  3,  9,  8,  6,
     4,  2,  1, 11, 10, 13,  7,  8, 15,  9, 12,  5,  6,  3,  0, 14,
    11,  8, 12,  7,  1, 14,  2, 13,  6, 15,  0,  9, 10,  4,  5,  3
  ],
  [
    12,  1, 10, 15,  9,  2,  6,  8,  0, 13,  3,  4, 14,  7,  5, 11,
    10, 15,  4,  2,  7, 12,  9,  5,  6,  1, 13, 14,  0, 11,  3,  8,
     9, 14, 15,  5,  2,  8, 12,  3,  7,  0,  4, 10,  1, 13, 11,  6,
     4,  3,  2, 12,  9,  5, 15, 10, 11, 14,  1,  7,  6,  0,  8, 13
  ],
  [
     4, 11,  2, 14, 15,  0,  8, 13,  3, 12,  9,  7,  5, 10,  6,  1,
    13,  0, 11,  7,  4,  9,  1, 10, 14,  3,  5, 12,  2, 15,  8,  6,
     1,  4, 11, 13, 12,  3,  7, 14, 10, 15,  6,  8,  0,  5,  9,  2,
     6, 11, 13,  8,  1,  4, 10,  7,  9,  5,  0, 15, 14,  2,  3, 12
  ],
  [
    13,  2,  8,  4,  6, 15, 11,  1, 10,  9,  3, 14,  5,  0, 12,  7,
     1, 15, 13,  8, 10,  3,  7,  4, 12,  5,  6, 11,  0, 14,  9,  2,
     7, 11,  4,  1,  9, 12, 14,  2,  0,  6, 10, 13, 15,  3,  5,  8,
     2,  1, 14,  7,  4, 10,  8, 13, 15, 12,  9,  0,  3,  5,  6, 11
  ]
];
const DES_P = [
  16,  7, 20, 21, 29, 12, 28, 17,  1, 15, 23, 26,  5, 18, 31, 10,
   2,  8, 24, 14, 32, 27,  3,  9, 19, 13, 30,  6, 22, 11,  4, 25
];

function permuteBits(src: Uint8Array, map: number[]): number[] {
  return map.map((pos) => {
    const byteIdx = Math.floor((pos - 1) / 8);
    const bitIdx = 7 - ((pos - 1) % 8);
    return (src[byteIdx] >> bitIdx) & 1;
  });
}

function bitsToBytes(bits: number[]): Uint8Array {
  const bytes = new Uint8Array(bits.length / 8);
  for (let i = 0; i < bits.length; i++) {
    const byteIdx = Math.floor(i / 8);
    bytes[byteIdx] = (bytes[byteIdx] << 1) | bits[i];
  }
  return bytes;
}

function generateSubkeys(keyStr: string): number[][] {
  const keyBytes = new Uint8Array(8);
  for (let i = 0; i < 8 && i < keyStr.length; i++) {
    keyBytes[i] = keyStr.charCodeAt(i);
  }
  const pc1Bits = permuteBits(keyBytes, DES_PC1);
  let C = pc1Bits.slice(0, 28);
  let D = pc1Bits.slice(28, 56);
  const subkeys: number[][] = [];
  for (let round = 0; round < 16; round++) {
    const shift = DES_SHIFTS[round];
    C = C.slice(shift).concat(C.slice(0, shift));
    D = D.slice(shift).concat(D.slice(0, shift));
    const cd = C.concat(D);
    const k = DES_PC2.map((pos) => cd[pos - 1]);
    subkeys.push(k);
  }
  return subkeys;
}

function desDecryptBlock(block: Uint8Array, subkeys: number[][]): Uint8Array {
  const ipBits = permuteBits(block, DES_IP);
  let L = ipBits.slice(0, 32);
  let R = ipBits.slice(32, 64);
  for (let round = 15; round >= 0; round--) {
    const K = subkeys[round];
    const eBits = DES_E.map((pos) => R[pos - 1]);
    const xorBits = eBits.map((b, i) => b ^ K[i]);
    const sOutputBits: number[] = [];
    for (let s = 0; s < 8; s++) {
      const chunk = xorBits.slice(s * 6, (s + 1) * 6);
      const row = (chunk[0] << 1) | chunk[5];
      const col = (chunk[1] << 3) | (chunk[2] << 2) | (chunk[3] << 1) | chunk[4];
      const val = DES_S[s][row * 16 + col];
      for (let b = 3; b >= 0; b--) {
        sOutputBits.push((val >> b) & 1);
      }
    }
    const fBits = DES_P.map((pos) => sOutputBits[pos - 1]);
    const nextR = L.map((b, i) => b ^ fBits[i]);
    L = R;
    R = nextR;
  }
  const preOutput = R.concat(L);
  const fpBits = DES_FP.map((pos) => preOutput[pos - 1]);
  return bitsToBytes(fpBits);
}

const JIOSAAVN_DES_SUBKEYS = generateSubkeys('38346591');

export function decryptJioSaavnMediaUrl(encMediaUrl: string): string | null {
  if (!encMediaUrl || typeof encMediaUrl !== 'string') return null;
  try {
    let cleanB64 = encMediaUrl.trim();
    if (cleanB64.includes('%')) {
      try { cleanB64 = decodeURIComponent(cleanB64); } catch {}
    }
    let rawStr: string;
    if (typeof atob === 'function') {
      rawStr = atob(cleanB64);
    } else if (typeof (globalThis as any).Buffer !== 'undefined') {
      rawStr = (globalThis as any).Buffer.from(cleanB64, 'base64').toString('binary');
    } else {
      return null;
    }
    const cipherBytes = new Uint8Array(rawStr.length);
    for (let i = 0; i < rawStr.length; i++) {
      cipherBytes[i] = rawStr.charCodeAt(i);
    }
    if (cipherBytes.length === 0 || cipherBytes.length % 8 !== 0) {
      return null;
    }
    const decrypted = new Uint8Array(cipherBytes.length);
    for (let offset = 0; offset < cipherBytes.length; offset += 8) {
      const block = cipherBytes.subarray(offset, offset + 8);
      const decBlock = desDecryptBlock(block, JIOSAAVN_DES_SUBKEYS);
      decrypted.set(decBlock, offset);
    }
    const padLen = decrypted[decrypted.length - 1];
    let plainBytes: Uint8Array;
    if (padLen >= 1 && padLen <= 8) {
      let validPad = true;
      for (let i = decrypted.length - padLen; i < decrypted.length; i++) {
        if (decrypted[i] !== padLen) {
          validPad = false;
          break;
        }
      }
      plainBytes = validPad ? decrypted.subarray(0, decrypted.length - padLen) : decrypted;
    } else {
      plainBytes = decrypted;
    }
    let url = new TextDecoder('utf-8').decode(plainBytes).trim();
    if (url.startsWith('http://') || url.startsWith('https://')) {
      url = url.replace(/_96\.mp4/g, '_320.mp4').replace(/_160\.mp4/g, '_320.mp4');
      return url;
    }
  } catch (e) {
    console.warn('[DirectMusicProvider] DES decryption error:', e);
  }
  return null;
}

export async function fetchJioSaavnApi(url: string): Promise<any> {
  const isTauri = typeof window !== 'undefined' && Boolean((window as any).__TAURI_INTERNALS__ || (window as any).__TAURI__);
  if (isTauri) {
    try {
      const { invoke } = await import('@tauri-apps/api/core');
      const text = await invoke<string>('fetch_jiosaavn_api', { url });
      if (text) {
        try {
          return JSON.parse(text);
        } catch {
          return JSON.parse(text.replace(/^[^{]*/, '').replace(/[^}]*$/, ''));
        }
      }
    } catch (e: any) {
      console.warn('[DirectMusicProvider] fetch_jiosaavn_api error:', e?.message || e);
    }
  }

  const smartFetch = await getSmartFetch();
  const res = await smartFetch(url, {
    headers: {
      'User-Agent': 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/130.0.0.0 Safari/537.36',
      'Referer': 'https://www.jiosaavn.com/',
      'Accept': 'application/json, text/plain, */*',
      'Connection': 'keep-alive',
    },
    signal: AbortSignal.timeout(3500),
  });
  if (res.ok) {
    try {
      return typeof res.json === 'function' ? await res.json() : JSON.parse(await res.text());
    } catch {
      const txt = await res.text();
      return JSON.parse(txt.replace(/^[^{]*/, '').replace(/[^}]*$/, ''));
    }
  }
  return null;
}

function cleanMusicTitle(rawTitle: string): string {
  if (!rawTitle) return '';
  return rawTitle
    .replace(/\s*[\(\[](official\s*(music\s*)?(video|audio|lyric\s*video|visualizer|hd|4k|remastered|version|video\s*song)|lyrics?|4k|hd|remastered|explicit|audio|full\s*song|video\s*clip|slowed\s*\+?\s*reverb)[\)\]]/gi, '')
    .replace(/\s*\|.*$/g, '')
    .replace(/\s*[-–—]\s*(official\s*(music\s*)?video|lyrics?).*$/gi, '')
    .trim();
}

function isPlaceholderArtistImage(url: string = ''): boolean {
  if (!url) return true;
  const lower = url.toLowerCase();
  return (
    lower.includes('artist-default') ||
    lower.includes('default-artist') ||
    lower.includes('default_user') ||
    lower.includes('nopicture') ||
    lower.endsWith('/artist/')
  );
}

function isCleanSingleArtistName(name: string, query: string): boolean {
  if (!name) return false;
  const qLower = query.toLowerCase();
  // Reject multi-artist credit strings or nickname quotes unless the user explicitly searched for them
  if (!qLower.includes('&') && name.includes('&')) return false;
  if (!qLower.includes(',') && name.includes(',')) return false;
  if (!qLower.includes('"') && name.includes('"')) return false;
  if (/\b(feat|ft|vs|various artists)\b/i.test(name)) return false;
  return true;
}

export function cleanSearchQuery(rawQuery: string): string {
  if (!rawQuery) return '';
  return rawQuery
    // Strip markdown links like [Shankar Ehsaan Loy](https://...) -> Shankar Ehsaan Loy
    .replace(/\[([^\]]+)\]\([^\)]+\)/g, '$1')
    // Strip quotes
    .replace(/["'"]/g, '')
    // Normalize (From "...") or [From "..."] -> strip 'From' and keep film title cleanly
    .replace(/[\(\[]\s*From\s+([^\]\)]+)[\)\]]/gi, ' $1 ')
    // Strip official video, lyrics, 4k, audio parentheticals
    .replace(/\s*[\(\[](official\s*(music\s*)?(video|audio|lyric\s*video|visualizer|hd|4k|remastered|version|video\s*song)|lyrics?|4k|hd|remastered|explicit|audio|full\s*song|video\s*clip|slowed\s*\+?\s*reverb)[\)\]]/gi, '')
    // Replace commas, ampersands, semicolons with space
    .replace(/[,;&]/g, ' ')
    // Collapse excess spaces
    .replace(/\s+/g, ' ')
    .trim();
}

// In-memory cache for fast stream token generation
export const encryptedMediaUrlMap = new Map<string, string>();
export const artistMetadataCache = new Map<string, { followerCount: number; subscribers: string; thumbnail: string }>();
const directAudioCache = new Map<string, { url: string; expires: number }>();

function formatJioSaavnTrack(item: any): Track | null {
  if (!item || (!item.id && !item.song && !item.title)) return null;
  const title = cleanMusicTitle(decodeHtml(item.song || item.title || 'Unknown Title'));

  // Extract full singer + composer roster from v4 more_info.artistMap if present
  const artistMap = item.more_info?.artistMap;
  let rawArtist =
    item.primary_artists ||
    item.singers ||
    item.more_info?.singers ||
    item.more_info?.primary_artists ||
    item.subtitle ||
    item.music ||
    '';

  if (artistMap) {
    const primaryNames = (artistMap.primary_artists || [])
      .map((a: any) => a?.name)
      .filter(Boolean);
    const allNames = (artistMap.artists || [])
      .map((a: any) => a?.name)
      .filter(Boolean);
    const combined = Array.from(new Set([...primaryNames, ...allNames])).slice(0, 4);
    if (combined.length > 0) {
      rawArtist = combined.join(', ');
    }
  }

  const artist = decodeHtml(rawArtist || 'Unknown Artist');
  const album = decodeHtml(item.album || item.more_info?.album || title);
  const rawImage = (item.image || '').replace('http:', 'https:');
  const highResArt = upgradeImageUrl(rawImage);
  const duration = parseInt(item.duration || item.more_info?.duration || '0', 10) || 180;

  const encryptedMediaUrl =
    item.encrypted_media_url || item.more_info?.encrypted_media_url || '';
  const trackId = `jio-${item.id}`;
  if (encryptedMediaUrl) {
    encryptedMediaUrlMap.set(trackId, encryptedMediaUrl);
    if (item.id) encryptedMediaUrlMap.set(String(item.id), encryptedMediaUrl);
  }

  return {
    id: trackId,
    providerTrackId: String(item.id || trackId),
    title,
    artist,
    album,
    albumId: (item.albumid || item.more_info?.album_id)
      ? `jio-album-${item.albumid || item.more_info?.album_id}`
      : undefined,
    albumArt: highResArt,
    duration,
    language:
      String(item.language || item.more_info?.language || '').trim().toLowerCase() || undefined,
    provider: 'jiosaavn',
    audioUrl: '',
  };
}

async function searchJioSaavnTracks(query: string, limit = 20): Promise<Track[]> {
  // 1. Query JioSaavn v4 API first
  try {
    const v4Url = `https://www.jiosaavn.com/api.php?p=1&q=${encodeURIComponent(
      query
    )}&_format=json&_marker=0&api_version=4&ctx=web6dot0&n=${limit}&__call=search.getResults`;
    const data = await fetchJioSaavnApi(v4Url);
    const results = data?.results || [];
    if (Array.isArray(results) && results.length > 0) {
      return results
        .map(formatJioSaavnTrack)
        .filter((t): t is Track => Boolean(t && t.title));
    }
  } catch {}

  // 2. Fallback to v1 API if needed
  try {
    const v1Url = `https://www.jiosaavn.com/api.php?__call=search.getResults&_format=json&_marker=0&cc=in&p=1&n=${limit}&q=${encodeURIComponent(query)}`;
    const data = await fetchJioSaavnApi(v1Url);
    const results = data?.results || [];
    return results
      .map(formatJioSaavnTrack)
      .filter((t: any): t is Track => Boolean(t && t.title));
  } catch {}

  return [];
}

async function searchItunesTracks(query: string, limit = 20): Promise<Track[]> {
  try {
    const smartFetch = await getSmartFetch();
    const encoded = encodeURIComponent(query);
    const [inRes, usRes] = await Promise.all([
      smartFetch(`https://itunes.apple.com/search?term=${encoded}&media=music&entity=song&country=IN&limit=${limit}`, {
        signal: AbortSignal.timeout(3500),
      }).then((r) => (r.ok ? r.json() : null)).catch(() => null),
      smartFetch(`https://itunes.apple.com/search?term=${encoded}&media=music&entity=song&country=US&limit=${Math.min(12, limit)}`, {
        signal: AbortSignal.timeout(3500),
      }).then((r) => (r.ok ? r.json() : null)).catch(() => null),
    ]);

    const combined = [
      ...(Array.isArray(inRes?.results) ? inRes.results : []),
      ...(Array.isArray(usRes?.results) ? usRes.results : []),
    ];

    const seenTrackIds = new Set<number>();
    const tracks: Track[] = [];

    for (const item of combined) {
      if (!item?.trackId || seenTrackIds.has(item.trackId)) continue;
      seenTrackIds.add(item.trackId);
      const highResArt = upgradeImageUrl(item.artworkUrl100 || '');
      tracks.push({
        id: `itunes-${item.trackId}`,
        providerTrackId: `itunes-${item.trackId}`,
        provider: 'itunes',
        title: item.trackName || 'Unknown Title',
        artist: item.artistName || 'Unknown Artist',
        album: item.collectionName || item.trackName || '',
        albumId: item.collectionId ? `itunes-album-${item.collectionId}` : undefined,
        albumArt: highResArt,
        duration: Math.round((item.trackTimeMillis || 0) / 1000),
        audioUrl: undefined,
        previewUrl: undefined,
      });
    }
    return tracks;
  } catch {
    return [];
  }
}

async function searchDeezerStudioTracks(query: string, limit = 15): Promise<Track[]> {
  try {
    const smartFetch = await getSmartFetch();
    const url = `https://api.deezer.com/search/track?q=${encodeURIComponent(query)}&limit=${limit}`;
    const res = await smartFetch(url, { signal: AbortSignal.timeout(3500) });
    if (!res.ok) return [];
    const data = await res.json();
    const items = Array.isArray(data?.data) ? data.data : [];
    return items
      .filter((item: any) => item?.id && item?.title)
      .map((item: any) => ({
        id: `dz-${item.id}`,
        providerTrackId: `dz-${item.id}`,
        provider: 'itunes',
        title: item.title_short || item.title,
        artist: item.artist?.name || 'Unknown Artist',
        album: item.album?.title || item.title,
        albumId: item.album?.id ? `dz-album-${item.album.id}` : undefined,
        albumArt:
          item.album?.cover_xl ||
          item.album?.cover_big ||
          item.album?.cover_medium ||
          '',
        duration: Number(item.duration) || 0,
        source: 'itunes' as any,
        audioUrl: '',
      }));
  } catch {
    return [];
  }
}

export function hasUnwantedVersionWord(targetTitle: string, candidateTitle: string, candidateAlbum = ''): boolean {
  const tLower = (targetTitle || '').toLowerCase();
  const cLower = `${candidateTitle || ''} ${candidateAlbum || ''}`.toLowerCase();
  const bannedWords = [
    'cover',
    'instrumental',
    'karaoke',
    'tribute',
    'lofi',
    'lo-fi',
    'slowed',
    'reverb',
    'mashup',
    '8d',
    'ringtone',
    'dialogue',
    'dj ',
    'remix',
    'unplugged',
    'reprise',
    'female version',
    'male version',
  ];
  for (const word of bannedWords) {
    if (cLower.includes(word) && !tLower.includes(word)) return true;
    if (tLower.includes(word) && !cLower.includes(word)) return true;
  }
  return false;
}

export function isVerifiedStudioAudioMatch(
  target: Track,
  candidate: { title: string; artist: string; album?: string; duration?: number }
): boolean {
  if (!target || !candidate) return false;
  if (hasUnwantedVersionWord(target.title || '', candidate.title || '', candidate.album || '')) return false;

  const cleanTargetTitle = (target.title || '')
    .toLowerCase()
    .replace(/\s*\([^)]*\)/g, '')
    .replace(/\s*\[[^\]]*\]/g, '')
    .replace(/[^a-z0-9\s]/g, '')
    .replace(/\s+/g, ' ')
    .trim();
  const cleanCandTitle = (candidate.title || '')
    .toLowerCase()
    .replace(/\s*\([^)]*\)/g, '')
    .replace(/\s*\[[^\]]*\]/g, '')
    .replace(/[^a-z0-9\s]/g, '')
    .replace(/\s+/g, ' ')
    .trim();

  if (!cleanTargetTitle || !cleanCandTitle) return false;
  const titleMatches =
    cleanTargetTitle === cleanCandTitle ||
    (cleanTargetTitle.length >= 5 &&
      (cleanCandTitle.startsWith(cleanTargetTitle) || cleanTargetTitle.startsWith(cleanCandTitle)));
  if (!titleMatches) return false;

  const targetArtistTokens = (target.artist || '')
    .toLowerCase()
    .split(/[,&/|\s]+/)
    .map((s) => s.replace(/[^a-z0-9]/g, ''))
    .filter((s) => s.length >= 3 && !['the', 'and', 'feat', 'ft', 'official', 'music', 'unknown', 'artist'].includes(s));

  const candArtistLower = `${candidate.artist || ''} ${candidate.album || ''}`.toLowerCase();
  const hasArtistOverlap =
    targetArtistTokens.length === 0 ||
    targetArtistTokens.some((token) => candArtistLower.includes(token));
  if (!hasArtistOverlap) return false;

  const tDur = Number(target.duration) || 0;
  const cDur = Number(candidate.duration) || 0;
  if (tDur > 30 && cDur > 30 && Math.abs(tDur - cDur) > 12) {
    return false;
  }

  return true;
}

/**
 * DirectMusicProvider
 * Decentralized, Zero-Cloud, Standalone Music Engine
 * Directly integrates JioSaavn 320kbps CDNs, Apple iTunes, and Deezer.
 * Zero dependency on localhost:3001 or cloud backend hosting.
 */
export class DirectMusicProvider {
  /**
   * Search songs directly across JioSaavn v4, Apple iTunes (IN & US), and Deezer Studio Tracks
   */
  public static async searchSongs(query: string, limit = 25): Promise<Track[]> {
    if (!query || !query.trim()) return [];
    const cleanQuery = cleanSearchQuery(query.trim());

    const [jioTracks, itunesTracks, deezerTracks] = await Promise.all([
      searchJioSaavnTracks(cleanQuery, limit),
      searchItunesTracks(cleanQuery, limit),
      searchDeezerStudioTracks(cleanQuery, Math.min(15, limit)),
    ]);

    const combined = [...jioTracks, ...itunesTracks, ...deezerTracks];

    // Rank exact/relevant matches first so official versions beat obscure covers
    combined.sort((a, b) => {
      const qLower = cleanQuery.toLowerCase();
      const aTitleMatch = a.title.toLowerCase() === qLower;
      const bTitleMatch = b.title.toLowerCase() === qLower;
      if (aTitleMatch && !bTitleMatch) return -1;
      if (!aTitleMatch && bTitleMatch) return 1;

      const words = qLower.split(' ').filter((w) => w.length > 2);
      const aArtistScore = words.filter((w) => a.artist.toLowerCase().includes(w)).length;
      const bArtistScore = words.filter((w) => b.artist.toLowerCase().includes(w)).length;
      if (aArtistScore !== bArtistScore) return bArtistScore - aArtistScore;

      return 0;
    });

    return deduplicateTracks(combined, limit);
  }

  public static async searchTracks(query: string, limit = 25): Promise<Track[]> {
    return this.searchSongs(query, limit);
  }

  /**
   * Categorized search returning songs, artists, albums, and playlists
   */
  public static async searchCategorized(
    query: string,
    type: string = 'all'
  ): Promise<CategorizedSearchResults> {
    if (!query || !query.trim()) {
      return { songs: [], albums: [], artists: [], playlists: [] };
    }

    const cleanQuery = query.trim();
    const smartFetch = await getSmartFetch();

    const isSongs = type === 'all' || type === 'song' || type === 'songs';
    const isArtists = type === 'all' || type === 'artist' || type === 'artists';
    const isAlbums = type === 'all' || type === 'album' || type === 'albums';
    const isPlaylists = type === 'all' || type === 'playlist' || type === 'playlists';

    let artists: CategorizedSearchResults['artists'] = [];
    let albums: CategorizedSearchResults['albums'] = [];
    let playlists: CategorizedSearchResults['playlists'] = [];

    // 1. Fetch JioSaavn Autocomplete
    const autoPromise = (async () => {
      try {
        const autoUrl = `https://www.jiosaavn.com/api.php?__call=autocomplete.get&_format=json&_marker=0&cc=in&query=${encodeURIComponent(cleanQuery)}`;
        const res = await smartFetch(autoUrl, {
          headers: {
            'User-Agent': 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36',
          },
          signal: AbortSignal.timeout(3500),
        });

        if (res.ok) {
          const data = await res.json();

          if (isArtists) {
            const rawArtists = data?.artists?.data || [];
            for (const a of rawArtists) {
              const name = decodeHtml(a.title || a.name || '');
              if (!isCleanSingleArtistName(name, cleanQuery)) continue;
              const rawThumb = upgradeImageUrl(a.image);
              const thumb = isPlaceholderArtistImage(rawThumb) ? '' : rawThumb;
              const followerCount = Number(a.more_info?.follower_count || a.follower_count || 0) || 0;
              artists.push({
                id: a.id || name,
                name,
                subscribers: followerCount > 0 ? `${followerCount.toLocaleString('en-IN')} Followers` : (a.description || 'Verified Artist'),
                thumbnail: thumb,
                followerCount,
              });
            }
          }

          if (isAlbums) {
            const rawAlbums = data?.albums?.data || [];
            albums = rawAlbums.map((alb: any) => ({
              id: alb.id || alb.title,
              title: decodeHtml(alb.title || ''),
              artist: decodeHtml(alb.music || alb.description || 'Various Artists'),
              year: alb.more_info?.year || '2024',
              thumbnail: upgradeImageUrl(alb.image),
              type: 'album',
            }));
          }

          if (isPlaylists) {
            const rawPlaylists = data?.playlists?.data || [];
            playlists = rawPlaylists.map((p: any) => ({
              id: p.id || p.title,
              title: decodeHtml(p.title || ''),
              author: decodeHtml(p.extra || p.description || 'MELØ Curator'),
              itemCount: p.more_info?.song_count ? `${p.more_info.song_count} songs` : 'Curated',
              thumbnail: upgradeImageUrl(p.image),
            }));
          }
        }
      } catch (e: any) {
        console.warn('[DirectMusicProvider] Categorized auto error:', e?.message || e);
      }
    })();

    // 2. Additional enrichment for Artists / Albums
    const enrichmentPromise = (async () => {
      if (isArtists) {
        // Deezer Artists (up to 15)
        try {
          const dzRes = await smartFetch(
            `https://api.deezer.com/search/artist?q=${encodeURIComponent(cleanQuery)}&limit=15`,
            { signal: AbortSignal.timeout(3000) }
          );
          if (dzRes.ok) {
            const dzData = await dzRes.json();
            if (dzData?.data && Array.isArray(dzData.data)) {
              for (const dz of dzData.data) {
                if (!isCleanSingleArtistName(dz.name, cleanQuery)) continue;
                const rawThumb = dz.picture_xl || dz.picture_big || dz.picture_medium || dz.picture || '';
                const thumb = isPlaceholderArtistImage(rawThumb) ? '' : rawThumb;
                const followerCount = Number(dz.nb_fan || 0) || 0;
                const existing = artists.find(a => a.name.toLowerCase() === dz.name.toLowerCase());
                if (existing) {
                  if (thumb && (!existing.thumbnail || isPlaceholderArtistImage(existing.thumbnail))) {
                    existing.thumbnail = thumb;
                  }
                  if (followerCount > (existing.followerCount || 0)) {
                    existing.followerCount = followerCount;
                    existing.subscribers = `${followerCount.toLocaleString('en-IN')} Followers`;
                  }
                } else {
                  artists.push({
                    id: dz.name,
                    name: dz.name,
                    subscribers: followerCount > 0 ? `${followerCount.toLocaleString('en-IN')} Followers` : 'Verified Artist',
                    thumbnail: thumb,
                    followerCount,
                  });
                }
              }
            }
          }
        } catch {}

        // JioSaavn Artists (search.getArtistResults)
        try {
          const jioArtRes = await smartFetch(
            `https://www.jiosaavn.com/api.php?__call=search.getArtistResults&_format=json&_marker=0&cc=in&api_version=4&ctx=web6dot0&q=${encodeURIComponent(cleanQuery)}&n=15`,
            {
              headers: {
                'User-Agent': 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36',
              },
              signal: AbortSignal.timeout(3000),
            }
          );
          if (jioArtRes.ok) {
            const jioArtData = await jioArtRes.json();
            const jioList = Array.isArray(jioArtData?.results)
              ? jioArtData.results
              : Array.isArray(jioArtData?.data)
              ? jioArtData.data
              : [];
            for (const item of jioList) {
              const name = decodeHtml(item.name || item.title || '');
              if (!isCleanSingleArtistName(name, cleanQuery)) continue;
              const rawThumb = upgradeImageUrl(item.image);
              const thumb = isPlaceholderArtistImage(rawThumb) ? '' : rawThumb;
              const followerCount = Number(item.follower_count || item.more_info?.follower_count || 0) || 0;
              const existing = artists.find(a => a.name.toLowerCase() === name.toLowerCase());
              if (existing) {
                if (thumb && (!existing.thumbnail || isPlaceholderArtistImage(existing.thumbnail))) {
                  existing.thumbnail = thumb;
                }
                if (followerCount > (existing.followerCount || 0)) {
                  existing.followerCount = followerCount;
                  existing.subscribers = `${followerCount.toLocaleString('en-IN')} Followers`;
                }
              } else {
                artists.push({
                  id: item.id || name,
                  name,
                  subscribers: followerCount > 0 ? `${followerCount.toLocaleString('en-IN')} Followers` : 'Verified Artist',
                  thumbnail: thumb,
                  followerCount,
                });
              }
            }
          }
        } catch {}
      }

      if (isAlbums) {
        // iTunes album lookup (India catalog + Global studio)
        try {
          const itunesRes = await smartFetch(`https://itunes.apple.com/search?term=${encodeURIComponent(cleanQuery)}&media=music&entity=album&country=IN&limit=15`, { signal: AbortSignal.timeout(3500) });
          if (itunesRes.ok) {
            const itunesData = await itunesRes.json();
            if (itunesData?.results && Array.isArray(itunesData.results)) {
              for (const item of itunesData.results) {
                const title = item.collectionName;
                if (!title) continue;
                const exists = albums.some(a => a.title.toLowerCase() === title.toLowerCase());
                if (!exists) {
                  albums.push({
                    id: `itunes-${item.collectionId}`,
                    title,
                    artist: item.artistName || 'Artist',
                    year: item.releaseDate ? item.releaseDate.slice(0, 4) : '2024',
                    thumbnail: item.artworkUrl100 ? item.artworkUrl100.replace('100x100bb', '600x600bb') : '',
                    type: 'album',
                  });
                }
              }
            }
          }
        } catch {}

        // Deezer album lookup
        try {
          const dzAlbRes = await smartFetch(`https://api.deezer.com/search/album?q=${encodeURIComponent(cleanQuery)}&limit=12`, { signal: AbortSignal.timeout(3000) });
          if (dzAlbRes.ok) {
            const dzAlbData = await dzAlbRes.json();
            if (dzAlbData?.data && Array.isArray(dzAlbData.data)) {
              for (const alb of dzAlbData.data) {
                const title = alb.title;
                if (!title) continue;
                const exists = albums.some(a => a.title.toLowerCase() === title.toLowerCase());
                if (!exists) {
                  albums.push({
                    id: `deezer-${alb.id}`,
                    title,
                    artist: alb.artist?.name || 'Artist',
                    year: alb.release_date ? alb.release_date.slice(0, 4) : '2024',
                    thumbnail: alb.cover_xl || alb.cover_big || alb.cover_medium || '',
                    type: 'album',
                  });
                }
              }
            }
          }
        } catch {}
      }
    })();

    const songsPromise = isSongs ? this.searchSongs(cleanQuery, 15) : Promise.resolve([]);
    const catalogPromise = isSongs
      ? unifiedCatalogClient.searchAll(cleanQuery, 12).catch(() => [])
      : Promise.resolve([]);

    await Promise.all([autoPromise, enrichmentPromise]);
    const [rawSongs, catalogResults] = await Promise.all([songsPromise, catalogPromise]);
    const mappedCatalog = (catalogResults || []).map(mapCatalogTrackToMeloTrack);
    const songs = isSongs ? deduplicateTracks([...rawSongs, ...mappedCatalog], 25) : [];

    if (type === 'artist') {
      return {
        topResult: artists[0] ? {
          type: 'artist',
          id: artists[0].id,
          name: artists[0].name,
          thumbnail: artists[0].thumbnail,
        } : undefined,
        songs: [],
        albums: [],
        playlists: [],
        artists,
      };
    }

    if (type === 'album') {
      return {
        topResult: albums[0] ? {
          type: 'album',
          id: albums[0].id,
          title: albums[0].title,
          artist: albums[0].artist,
          thumbnail: albums[0].thumbnail,
        } : undefined,
        songs: [],
        artists: [],
        playlists: [],
        albums,
      };
    }

    // Check if the queried artist exists in songs but JioSaavn autocomplete failed to provide an exact match
    if (isArtists && songs.length > 0) {
      const isExactArtistMatch = songs.some(s => s.artist.toLowerCase().includes(cleanQuery.toLowerCase()));
      if (isExactArtistMatch) {
        const exactMatchExists = artists.some(a => a.name.toLowerCase() === cleanQuery.toLowerCase());
        if (!exactMatchExists) {
          const matchingSong = songs.find(s => s.artist.toLowerCase().includes(cleanQuery.toLowerCase())) || songs[0];
          if (isCleanSingleArtistName(cleanQuery, cleanQuery)) {
            artists.unshift({
              id: cleanQuery, // Use raw name as ID so getArtist resolves it via search!
              name: cleanQuery,
              subscribers: 'Verified Artist',
              thumbnail: matchingSong.albumArt || '',
              followerCount: 0,
            });
          }
        }
      }
    }

    // Pick top result
    let topResult: CategorizedSearchResults['topResult'] = undefined;
    if (artists.length > 0 && artists.some(a => a.name.toLowerCase() === cleanQuery.toLowerCase())) {
      const match = artists.find(a => a.name.toLowerCase() === cleanQuery.toLowerCase()) || artists[0];
      topResult = {
        type: 'artist',
        id: match.id,
        name: match.name,
        thumbnail: match.thumbnail,
      };
    } else if (songs.length > 0) {
      topResult = {
        type: 'song',
        id: songs[0].id || songs[0].providerTrackId || '',
        title: songs[0].title,
        artist: songs[0].artist,
        thumbnail: songs[0].albumArt,
        albumArt: songs[0].albumArt,
        providerTrackId: songs[0].providerTrackId,
        duration: songs[0].duration,
      };
    }

    for (const a of artists) {
      if (a.name) {
        const normKey = a.name.toLowerCase().trim();
        const existing = artistMetadataCache.get(normKey);
        const count = Math.max(a.followerCount || 0, existing?.followerCount || 0);
        const sub = count > 0 ? `${count.toLocaleString('en-IN')} Followers` : (a.subscribers || 'Verified Artist');
        const thumb = (a.thumbnail && !isPlaceholderArtistImage(a.thumbnail)) ? a.thumbnail : (existing?.thumbnail || '');
        artistMetadataCache.set(normKey, {
          followerCount: count,
          subscribers: sub,
          thumbnail: thumb,
        });
      }
    }

    return {
      topResult,
      songs: isSongs ? songs : [],
      albums: isAlbums ? albums : [],
      artists: isArtists ? artists : [],
      playlists: isPlaylists ? playlists : [],
    };
  }

  /**
   * Search suggestions for live typing
   */
  public static async suggest(query: string): Promise<MusicSuggestion[]> {
    if (!query || query.trim().length < 2) return [];
    const cleanQuery = query.trim();
    const suggestions: MusicSuggestion[] = [];

    const smartFetch = await getSmartFetch();
    try {
      const autoUrl = `https://www.jiosaavn.com/api.php?__call=autocomplete.get&_format=json&query=${encodeURIComponent(cleanQuery)}`;
      const res = await smartFetch(autoUrl, {
        headers: {
          'User-Agent': 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36',
        },
        signal: AbortSignal.timeout(2000),
      });

      if (res.ok) {
        const data = await res.json();

        // 1. Top query suggestions first
        const queries = data?.topquery?.data || [];
        for (const q of queries.slice(0, 3)) {
          if (q.title) {
            suggestions.push({
              type: 'query',
              text: decodeHtml(q.title),
            });
          }
        }

        // 2. High-confidence song suggestions
        const songs = data?.songs?.data || [];
        for (const s of songs.slice(0, 5)) {
          const sTitle = decodeHtml(s.title || '');
          if (!sTitle) continue;
          suggestions.push({
            type: 'song',
            id: s.id ? `jio-${s.id}` : s.id,
            title: sTitle,
            artist: decodeHtml(s.description || s.more_info?.primary_artists || 'Artist'),
          });
        }

        // 3. Artist suggestions as queries if not already present
        const artists = data?.artists?.data || [];
        for (const a of artists.slice(0, 2)) {
          const aName = decodeHtml(a.title || a.name || '');
          if (aName && !suggestions.some((s) => s.type === 'query' && s.text.toLowerCase() === aName.toLowerCase())) {
            suggestions.push({
              type: 'query',
              text: aName,
            });
          }
        }
      }
    } catch {}

    // Fallback query if list is empty
    if (suggestions.length === 0) {
      suggestions.push({ type: 'query', text: cleanQuery });
    }

    return suggestions;
  }

  /**
   * Fetch Artist Details & Top Songs directly
   */
  public static async getArtist(artistId: string): Promise<ArtistData | null> {
    if (!artistId) return null;
    const smartFetch = await getSmartFetch();

    // 1. If artistId is numeric or jio-numeric, try direct JioSaavn page details
    const numMatch = artistId.trim().match(/^(?:jio-)?(\d+)$/);
    if (numMatch) {
      const pureId = numMatch[1];
      try {
        const url = `https://www.jiosaavn.com/api.php?__call=artist.getArtistPageDetails&_format=json&cc=in&artistId=${encodeURIComponent(pureId)}`;
        const res = await smartFetch(url, {
          headers: {
            'User-Agent': 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36',
          },
          signal: AbortSignal.timeout(4000),
        });

        if (res.ok) {
          const data = await res.json();
          if (data && data.name) {
            const topSongsArray = Array.isArray(data?.topSongs) ? data.topSongs : (data?.topSongs?.songs || []);
            const topSongs: Track[] = topSongsArray.map((s: any) => {
              const trackId = `jio-${s.id}`;
              if (s.encrypted_media_url) {
                encryptedMediaUrlMap.set(trackId, s.encrypted_media_url);
                if (s.id) encryptedMediaUrlMap.set(s.id, s.encrypted_media_url);
              }
              return {
                id: trackId,
                providerTrackId: s.id,
                provider: 'jiosaavn',
                title: decodeHtml(s.song || s.title || ''),
                artist: decodeHtml(s.primary_artists || data.name || ''),
                album: decodeHtml(s.album || ''),
                albumArt: upgradeImageUrl(s.image),
                duration: parseInt(s.duration, 10) || 180,
                audioUrl: '',
              };
            });

            const topAlbumsArray = Array.isArray(data?.topAlbums) ? data.topAlbums : (data?.topAlbums?.albums || []);
            const singles = topAlbumsArray.slice(0, 8).map((alb: any) => ({
              id: alb.albumid || alb.id,
              title: decodeHtml(alb.title || alb.name || alb.album || ''),
              year: alb.year || '2024',
              thumbnail: upgradeImageUrl(alb.image || alb.imageUrl),
              type: 'single',
            }));

            const albums = topAlbumsArray.slice(0, 10).map((alb: any) => ({
              id: alb.albumid || alb.id,
              title: decodeHtml(alb.title || alb.name || alb.album || ''),
              year: alb.year || '2024',
              thumbnail: upgradeImageUrl(alb.image || alb.imageUrl),
              type: 'album',
            }));

            let uniqueTopSongs: Track[] = deduplicateTracks(topSongs);
            if (uniqueTopSongs.length < 15) {
              try {
                const songs = await this.searchSongs(data.name, 40);
                if (songs.length > 0) {
                  const targetLower = data.name.toLowerCase().replace(/[\$\*\+\.]/g, '');
                  const matchingSongs = songs.filter(
                    (s) => s.artist.toLowerCase().includes(targetLower) || targetLower.includes(s.artist.toLowerCase())
                  );
                  const candidatePool = [...uniqueTopSongs, ...(matchingSongs.length > 0 ? matchingSongs : songs)];
                  uniqueTopSongs = deduplicateTracks(candidatePool, 15);
                }
              } catch (e) {
                console.warn('[DirectMusicProvider] Failed to backfill topSongs for artist page:', e);
              }
            } else {
              uniqueTopSongs = uniqueTopSongs.slice(0, 15);
            }

            // Ensure albums and singles are populated
            if (albums.length === 0) {
              const albumMap = new Map<string, any>();
              for (const s of uniqueTopSongs) {
                if (s.album && !albumMap.has(s.album)) {
                  albumMap.set(s.album, {
                    id: s.id,
                    title: s.album,
                    year: '2024',
                    thumbnail: s.albumArt,
                    type: 'album',
                  });
                }
              }
              albums.push(...Array.from(albumMap.values()));
              if (singles.length === 0) {
                singles.push(...Array.from(albumMap.values()).slice(0, 4));
              }
            }

            const cleanName = decodeHtml(data.name || 'Artist').trim();
            const normKey = cleanName.toLowerCase();
            const cachedArtist = artistMetadataCache.get(normKey);
            let deezerFollowerCount = 0;
            let deezerAvatar = '';
            try {
              const dzRes = await smartFetch(`https://api.deezer.com/search/artist?q=${encodeURIComponent(cleanName)}&limit=5`, { signal: AbortSignal.timeout(2500) });
              if (dzRes.ok) {
                const dzData = await dzRes.json();
                if (dzData?.data && Array.isArray(dzData.data)) {
                  const match = dzData.data.find((a: any) => a.name?.toLowerCase() === cleanName.toLowerCase()) || dzData.data[0];
                  if (match) {
                    deezerFollowerCount = Number(match.nb_fan || 0) || 0;
                    deezerAvatar = match.picture_xl || match.picture_big || match.picture_medium || '';
                  }
                }
              }
            } catch {}

            const jioFollowerCount = Number(data.follower_count || 0) || 0;
            const bestFollowerCount = Math.max(jioFollowerCount, deezerFollowerCount, cachedArtist?.followerCount || 0);
            const subscribers = bestFollowerCount > 0 ? `${bestFollowerCount.toLocaleString('en-IN')} Followers` : 'Verified Studio Artist';
            const thumbnail = deezerAvatar || upgradeImageUrl(data.image) || uniqueTopSongs[0]?.albumArt || cachedArtist?.thumbnail || '';

            artistMetadataCache.set(normKey, {
              followerCount: bestFollowerCount,
              subscribers,
              thumbnail,
            });

            return {
              id: artistId,
              name: cleanName,
              subscribers,
              description: decodeHtml(data.bio || `${data.name} is a renowned artist on MELØ.`),
              thumbnail,
              topSongs: uniqueTopSongs,
              topTracks: uniqueTopSongs,
              singles,
              albums,
            };
          }
        }
      } catch (e: any) {
        console.warn('[DirectMusicProvider] Numeric getArtist error:', e?.message || e);
      }
    }

    // 2. iTunes Artist ID Lookup if prefixed with itunes-
    const itunesMatch = artistId.trim().match(/^itunes-(\d+)$/);
    if (itunesMatch) {
      try {
        const itunesUrl = `https://itunes.apple.com/lookup?id=${itunesMatch[1]}&entity=song&limit=25`;
        const res = await smartFetch(itunesUrl, { signal: AbortSignal.timeout(3500) });
        if (res.ok) {
          const itunesData = await res.json();
          if (itunesData.results && itunesData.results.length > 0) {
            const artistItem = itunesData.results[0];
            const songItems = itunesData.results.slice(1);
            const topSongs: Track[] = deduplicateTracks(songItems.map((s: any) => ({
              id: `itunes-${s.trackId}`,
              providerTrackId: String(s.trackId),
              provider: 'itunes',
              title: s.trackName,
              artist: s.artistName,
              album: s.collectionName,
              albumArt: s.artworkUrl100 ? s.artworkUrl100.replace('100x100bb', '1200x1200bb') : '',
              duration: Math.round((s.trackTimeMillis || 180000) / 1000),
              audioUrl: undefined,
              previewUrl: undefined,
            })), 15);

            return {
              id: artistId,
              name: artistItem.artistName,
              subscribers: `${artistItem.primaryGenreName || 'Verified'} Artist`,
              description: `${artistItem.artistName} on MELØ. Listen to official releases and chart singles.`,
              thumbnail: topSongs[0]?.albumArt || '',
              topSongs,
              topTracks: topSongs,
              singles: [],
              albums: [],
            };
          }
        }
      } catch {}
    }

    // 3. Fallback: Lookup artist by name via JioSaavn Search (Most reliable for primary artist IDs)
    const cleanName = artistId.replace(/^itunes-|^deezer-|^jio-/, '').replace(/[-_]/g, ' ').trim();
    try {
      const searchUrl = `https://www.jiosaavn.com/api.php?__call=search.getResults&_format=json&n=5&p=1&cc=in&q=${encodeURIComponent(cleanName)}`;
      const searchRes = await smartFetch(searchUrl, { signal: AbortSignal.timeout(3000) });
      if (searchRes.ok) {
        const searchData = await searchRes.json();
        if (searchData.results && searchData.results.length > 0) {
          for (const s of searchData.results) {
            const priArtists = s.primary_artists ? String(s.primary_artists).split(',').map(a => a.trim()) : [];
            const exactIdx = priArtists.findIndex(a => a.toLowerCase() === cleanName.toLowerCase());
            if (exactIdx !== -1) {
              const priIds = s.primary_artists_id ? String(s.primary_artists_id).split(',').map(id => id.trim()) : [];
              if (priIds[exactIdx] && /^\d+$/.test(priIds[exactIdx])) {
                const resolved = await this.getArtist(priIds[exactIdx]);
                if (resolved) return resolved;
              }
            }
          }
        }
      }

      // If search exact match fails, fallback to Autocomplete
      const autoUrl = `https://www.jiosaavn.com/api.php?__call=autocomplete.get&_format=json&query=${encodeURIComponent(cleanName)}`;
      const autoRes = await smartFetch(autoUrl, { signal: AbortSignal.timeout(3000) });
      if (autoRes.ok) {
        const autoData = await autoRes.json();
        const foundArtist = (autoData?.artists?.data || [])[0];
        if (foundArtist && foundArtist.id && /^\d+$/.test(foundArtist.id)) {
          const resolved = await this.getArtist(foundArtist.id);
          if (resolved) return resolved;
        }
      }
    } catch {}

    // 4. Fallback: Automatically resolve the catalog using searchCategorized + Deezer Artist lookup
    try {
      const [cat, dzRes] = await Promise.all([
        this.searchCategorized(cleanName, 'all').catch(() => null),
        smartFetch(`https://api.deezer.com/search/artist?q=${encodeURIComponent(cleanName)}&limit=5`, { signal: AbortSignal.timeout(3500) }).catch(() => null),
      ]);

      let dzArtist: any = null;
      if (dzRes && dzRes.ok) {
        const dzData = await dzRes.json().catch(() => null);
        if (dzData?.data && Array.isArray(dzData.data) && dzData.data.length > 0) {
          dzArtist = dzData.data.find((a: any) => a.name.toLowerCase() === cleanName.toLowerCase()) || dzData.data[0];
        }
      }

      const resolvedArtistName = dzArtist?.name || (cat?.artists && cat.artists[0]?.name) || cleanName;
      const normKey = resolvedArtistName.toLowerCase().trim();
      const cachedArtist = artistMetadataCache.get(normKey);
      const jioFollowerCount = (cat?.artists && cat.artists[0]?.followerCount) || 0;
      const deezerFollowerCount = Number(dzArtist?.nb_fan || 0) || 0;
      const bestFollowerCount = Math.max(jioFollowerCount, deezerFollowerCount, cachedArtist?.followerCount || 0);
      const subscribers = bestFollowerCount > 0 ? `${bestFollowerCount.toLocaleString('en-IN')} Followers` : 'Verified Studio Artist';
      const highResArtistAvatar = dzArtist?.picture_xl || dzArtist?.picture_big || dzArtist?.picture_medium || (cat?.artists && cat.artists[0]?.thumbnail) || cachedArtist?.thumbnail || '';

      artistMetadataCache.set(normKey, {
        followerCount: bestFollowerCount,
        subscribers,
        thumbnail: highResArtistAvatar,
      });

      let candidateSongs: Track[] = (cat?.songs as Track[]) || [];
      if (candidateSongs.length === 0) {
        candidateSongs = await this.searchSongs(resolvedArtistName, 30).catch(() => []);
      }

      const targetLower = resolvedArtistName.toLowerCase().replace(/[\$\*\+\.]/g, '');
      const matchedArtistSongs: Track[] = candidateSongs.filter(
        (s: Track) => s.artist && (s.artist.toLowerCase().includes(targetLower) || targetLower.includes(s.artist.toLowerCase()))
      );
      const topSongs: Track[] = deduplicateTracks<Track>(matchedArtistSongs.length > 0 ? matchedArtistSongs : candidateSongs, 15);

      const albumMap = new Map<string, any>();
      if (cat?.albums && cat.albums.length > 0) {
        for (const alb of cat.albums) {
          if (alb.title && !albumMap.has(alb.title.toLowerCase())) {
            const enrichedAlb = {
              ...alb,
              artist: alb.artist || resolvedArtistName,
            };
            rememberAlbumMetadata({
              id: enrichedAlb.id,
              title: enrichedAlb.title,
              artist: enrichedAlb.artist,
              coverUrl: enrichedAlb.thumbnail,
              thumbnail: enrichedAlb.thumbnail,
              year: enrichedAlb.year,
            });
            albumMap.set(alb.title.toLowerCase(), enrichedAlb);
          }
        }
      }
      for (const s of topSongs) {
        if (s.album && !albumMap.has(s.album.toLowerCase())) {
          const albId = s.albumId || `query-${encodeURIComponent(`${s.album} ${resolvedArtistName}`)}`;
          const albEntry = {
            id: albId,
            title: s.album,
            artist: resolvedArtistName,
            year: '2024',
            thumbnail: s.albumArt,
            type: 'album',
          };
          rememberAlbumMetadata({
            id: albEntry.id,
            title: albEntry.title,
            artist: albEntry.artist,
            coverUrl: albEntry.thumbnail,
            thumbnail: albEntry.thumbnail,
            year: albEntry.year,
          });
          albumMap.set(s.album.toLowerCase(), albEntry);
        }
      }

      const matchedArtistAlbums = Array.from(albumMap.values());

      if (topSongs.length > 0 || matchedArtistAlbums.length > 0 || highResArtistAvatar) {
        return {
          id: artistId,
          name: resolvedArtistName,
          subscribers,
          description: `${resolvedArtistName} on MELØ High-Fidelity. Stream top popular tracks, curated releases, and studio discography.`,
          thumbnail: highResArtistAvatar || topSongs[0]?.albumArt || '',
          topSongs,
          topTracks: topSongs,
          singles: matchedArtistAlbums.slice(0, 4),
          albums: matchedArtistAlbums.slice(0, 12),
        };
      }
    } catch (e) {
      console.warn('[DirectMusicProvider] getArtist catalog fallback error:', e);
    }

    return null;
  }

  /**
   * Fetch Album Details & Tracks via ID-Prefix Routing + 3-Step Multi-Source Waterfall:
   * 1. Native ID Lookup (iTunes itunes- / itunes-album-, YTM MPREb_/OLAK5uy_, Deezer, JioSaavn)
   * 2. Apple Music / iTunes Metadata Search Fallback (by title + artist)
   * 3. YouTube Music / JioSaavn Track Search Fallback (for indie / fan / YT-only releases)
   */
  public static async getAlbum(albumId: string, hints?: Partial<KnownAlbumMetadata>): Promise<AlbumData | null> {
    if (!albumId) return null;
    const smartFetch = await getSmartFetch();
    const cleanId = albumId.trim();
    const cachedMeta = getRememberedAlbumMetadata(cleanId);
    const meta: Partial<KnownAlbumMetadata> = {
      ...cachedMeta,
      ...hints,
      id: cleanId,
      title: hints?.title || cachedMeta?.title || '',
      artist: hints?.artist || cachedMeta?.artist || '',
      coverUrl: hints?.coverUrl || hints?.thumbnail || cachedMeta?.coverUrl || cachedMeta?.thumbnail || '',
      year: hints?.year || cachedMeta?.year || '',
    };

    const normalizeStr = (s?: string) =>
      (s || '')
        .toLowerCase()
        .replace(/\(deluxe[^)]*\)|\(remaster[^)]*\)|\(explicit\)|\[[^\]]*\]/gi, ' ')
        .replace(/[^a-z0-9\s]/g, ' ')
        .replace(/\s+/g, ' ')
        .trim();

    const isOpaqueId = (raw: string) =>
      /^(itunes-|jio-|deezer-|dz-|yt-|MPREb_|OLAK5uy_|VL|PL|RD|\d+$)/i.test(raw) ||
      (/^[a-zA-Z0-9_-]{11,}$/.test(raw) && !raw.includes(' '));

    const mapItunesLookupResults = (results: any[], fallbackId: string): { album: AlbumData | null; title?: string; artist?: string; cover?: string } => {
      if (!Array.isArray(results) || results.length === 0) return { album: null };
      const collection = results.find((r) => r.wrapperType === 'collection' || r.collectionType) || results[0];
      const songItems = results.filter((r) => r.wrapperType === 'track' || r.kind === 'song');
      const albumTitle = collection?.collectionName || meta.title || 'Album';
      const albumArtist = collection?.artistName || meta.artist || 'Various Artists';
      const rawArt = collection?.artworkUrl100 || meta.coverUrl || '';
      const hiResArt = rawArt ? rawArt.replace('100x100bb', '1200x1200bb') : meta.coverUrl || '';
      const releaseYear = collection?.releaseDate ? String(collection.releaseDate).substring(0, 4) : meta.year || '2024';

      const tracks: Track[] = songItems
        .filter((s: any) => s.trackName)
        .map((s: any) => ({
          id: `itunes-${s.trackId}`,
          providerTrackId: String(s.trackId),
          provider: 'itunes',
          title: s.trackName,
          artist: s.artistName || albumArtist,
          album: s.collectionName || albumTitle,
          albumId: fallbackId,
          albumArt: s.artworkUrl100 ? s.artworkUrl100.replace('100x100bb', '1200x1200bb') : hiResArt,
          duration: Math.round((s.trackTimeMillis || 180000) / 1000),
          trackNumber: typeof s.trackNumber === 'number' ? s.trackNumber : undefined,
          audioUrl: undefined,
          previewUrl: undefined,
        }));

      if (tracks.length === 0) {
        return { album: null, title: albumTitle, artist: albumArtist, cover: hiResArt };
      }

      return {
        album: {
          id: fallbackId,
          title: albumTitle,
          artist: albumArtist,
          year: releaseYear,
          trackCount: tracks.length,
          thumbnail: hiResArt,
          description: `${albumTitle} by ${albumArtist}. Official album release.`,
          tracks,
        },
        title: albumTitle,
        artist: albumArtist,
        cover: hiResArt,
      };
    };

    let knownTitle = meta.title || '';
    let knownArtist = meta.artist || '';
    let knownCover = meta.coverUrl || '';
    let knownYear = meta.year || '';

    // ── STEP 1: Provider-Matched Native ID Lookup ────────────────────────
    // 1A. iTunes Album IDs: itunes-12345 or itunes-album-12345 (from native Rust search)
    const itunesMatch = cleanId.match(/^itunes-(?:album-)?(\d+)$/i) || (meta.provider === 'itunes' && /^\d+$/.test(cleanId) ? [cleanId, cleanId] : null);
    if (itunesMatch) {
      const itunesCollectionId = itunesMatch[1];
      for (const countryParam of ['', '&country=US']) {
        try {
          const itunesUrl = `https://itunes.apple.com/lookup?id=${itunesCollectionId}&entity=song&limit=100${countryParam}`;
          const res = await smartFetch(itunesUrl, { signal: AbortSignal.timeout(4000) });
          if (res.ok) {
            const itunesData = await res.json();
            const mapped = mapItunesLookupResults(itunesData?.results || [], cleanId);
            if (mapped.title && !knownTitle) knownTitle = mapped.title;
            if (mapped.artist && !knownArtist) knownArtist = mapped.artist;
            if (mapped.cover && !knownCover) knownCover = mapped.cover;
            if (mapped.album) return mapped.album;
          }
        } catch {}
      }
    }

    // 1B. YouTube Music Album/Playlist IDs (MPREb_..., OLAK5uy_..., VL..., PL...)
    if (/^(MPREb_|OLAK5uy_|VL|PL|yt-)/i.test(cleanId)) {
      try {
        const { YtMusicProvider } = await import('./YtMusicProvider');
        const targetYtmId = cleanId.startsWith('yt-') ? cleanId.slice(3) : cleanId;
        const ytAlbum = await YtMusicProvider.getAlbum(targetYtmId);
        if (ytAlbum) {
          if (ytAlbum.title && !knownTitle) knownTitle = ytAlbum.title;
          if (ytAlbum.artist && !knownArtist) knownArtist = ytAlbum.artist;
          if (ytAlbum.thumbnail && !knownCover) knownCover = ytAlbum.thumbnail;
          if (ytAlbum.tracks && ytAlbum.tracks.length > 0) {
            return ytAlbum;
          }
        }
      } catch (e: any) {
        console.warn('[AlbumWaterfall] Step 1 YTM lookup error:', e?.message || e);
      }
    }

    // 1C. Deezer Album IDs (deezer-12345)
    const deezerMatch = cleanId.match(/^deezer-(\d+)$/i);
    if (deezerMatch) {
      try {
        const dzUrl = `https://api.deezer.com/album/${deezerMatch[1]}`;
        const res = await smartFetch(dzUrl, { signal: AbortSignal.timeout(4000) });
        if (res.ok) {
          const data = await res.json();
          if (data && !data.error) {
            const dzTitle = data.title || knownTitle || 'Album';
            const dzArtist = data.artist?.name || knownArtist || 'Various Artists';
            const dzCover = data.cover_xl || data.cover_big || data.cover_medium || knownCover || '';
            const dzYear = data.release_date ? String(data.release_date).slice(0, 4) : knownYear || '2024';
            knownTitle = knownTitle || dzTitle;
            knownArtist = knownArtist || dzArtist;
            knownCover = knownCover || dzCover;

            const rawTracks = data.tracks?.data || [];
            const tracks: Track[] = rawTracks.map((s: any, idx: number) => ({
              id: `deezer-${s.id}`,
              providerTrackId: String(s.id),
              provider: 'deezer',
              title: s.title || '',
              artist: s.artist?.name || dzArtist,
              album: dzTitle,
              albumId: cleanId,
              albumArt: dzCover,
              duration: Number(s.duration) || 180,
              trackNumber: typeof s.track_position === 'number' ? s.track_position : idx + 1,
            }));
            if (tracks.length > 0) {
              return {
                id: cleanId,
                title: dzTitle,
                artist: dzArtist,
                year: dzYear,
                trackCount: tracks.length,
                thumbnail: dzCover,
                description: `${dzTitle} by ${dzArtist}.`,
                tracks,
              };
            }
          }
        }
      } catch {}
    }

    // 1D. JioSaavn Album IDs (jio-12345 or numeric IDs not from iTunes)
    const jioNumMatch = meta.provider !== 'itunes' ? cleanId.match(/^(?:jio-)?(\d+)$/) : null;
    if (jioNumMatch) {
      const pureId = jioNumMatch[1];
      try {
        const url = `https://www.jiosaavn.com/api.php?__call=content.getAlbumDetails&_format=json&cc=in&albumid=${encodeURIComponent(pureId)}`;
        const res = await smartFetch(url, {
          headers: {
            'User-Agent': 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36',
          },
          signal: AbortSignal.timeout(4000),
        });

        if (res.ok) {
          const data = await res.json();
          if (data && (data.title || data.name)) {
            const jioTitle = decodeHtml(data.title || data.name || 'Album');
            const jioArtist = decodeHtml(data.primary_artists || 'Various Artists');
            const jioCover = upgradeImageUrl(data.image);
            knownTitle = knownTitle || jioTitle;
            knownArtist = knownArtist || jioArtist;
            knownCover = knownCover || jioCover;

            const rawSongs = data?.songs || data?.list || [];
            const tracks: Track[] = rawSongs.map((s: any, idx: number) => {
              const trackId = `jio-${s.id}`;
              if (s.encrypted_media_url) {
                encryptedMediaUrlMap.set(trackId, s.encrypted_media_url);
                if (s.id) encryptedMediaUrlMap.set(s.id, s.encrypted_media_url);
              }
              return {
                id: trackId,
                providerTrackId: s.id,
                provider: 'jiosaavn',
                title: decodeHtml(s.song || s.title || ''),
                artist: decodeHtml(s.primary_artists || data.primary_artists || ''),
                album: jioTitle,
                albumId: cleanId,
                albumArt: upgradeImageUrl(s.image || data.image),
                duration: parseInt(s.duration, 10) || 180,
                trackNumber: idx + 1,
                audioUrl: '',
              };
            });

            if (tracks.length > 0) {
              return {
                id: cleanId,
                title: jioTitle,
                artist: jioArtist,
                year: data.year || knownYear || '2024',
                trackCount: tracks.length,
                thumbnail: jioCover,
                description: decodeHtml(data.description || `${jioTitle} released in ${data.year || '2024'}`),
                tracks,
              };
            }
          }
        }
      } catch (e: any) {
        console.warn('[AlbumWaterfall] Step 1 JioSaavn error:', e?.message || e);
      }
    }

    // Derive human-readable query if Step 1 had no metadata and ID was slug/query-style
    if (!knownTitle) {
      if (cleanId.startsWith('query-')) {
        try {
          knownTitle = decodeURIComponent(cleanId.slice(6)).trim();
        } catch {
          knownTitle = cleanId.slice(6).replace(/[-_]+/g, ' ').trim();
        }
      } else if (!isOpaqueId(cleanId)) {
        knownTitle = cleanId.replace(/[-_]+/g, ' ').trim();
      }
    }

    // ── STEP 2: Apple Music / iTunes Metadata Fallback (Official Releases) ─
    if (knownTitle) {
      try {
        const searchTerm = `${knownTitle} ${knownArtist}`.trim();
        const searchUrl = `https://itunes.apple.com/search?term=${encodeURIComponent(searchTerm)}&media=music&entity=album&limit=5`;
        const searchRes = await smartFetch(searchUrl, { signal: AbortSignal.timeout(4000) });
        if (searchRes.ok) {
          const searchData = await searchRes.json();
          const candidates: any[] = searchData?.results || [];
          const targetTitleNorm = normalizeStr(knownTitle);
          const targetArtistNorm = normalizeStr(knownArtist);

          let bestCandidate: any = null;
          let bestScore = -1;

          for (const cand of candidates) {
            if (!cand.collectionId || !cand.collectionName) continue;
            const cTitle = normalizeStr(cand.collectionName);
            const cArtist = normalizeStr(cand.artistName);
            let score = 0;

            if (cTitle === targetTitleNorm) score += 60;
            else if (cTitle.includes(targetTitleNorm) || targetTitleNorm.includes(cTitle)) score += 35;
            else {
              const words = targetTitleNorm.split(' ').filter((w) => w.length >= 2);
              const matched = words.filter((w) => cTitle.includes(w)).length;
              if (words.length > 0) score += (matched / words.length) * 30;
            }

            if (targetArtistNorm) {
              if (cArtist === targetArtistNorm) score += 40;
              else if (cArtist.includes(targetArtistNorm) || targetArtistNorm.includes(cArtist)) score += 25;
              else {
                const aWords = targetArtistNorm.split(' ').filter((w) => w.length >= 2);
                const aMatched = aWords.filter((w) => cArtist.includes(w)).length;
                if (aWords.length > 0 && aMatched === 0) score -= 20;
                else if (aWords.length > 0) score += (aMatched / aWords.length) * 20;
              }
            }

            if (score > bestScore) {
              bestScore = score;
              bestCandidate = cand;
            }
          }

          if (bestCandidate && bestScore >= 25) {
            const lookupUrl = `https://itunes.apple.com/lookup?id=${bestCandidate.collectionId}&entity=song&limit=100`;
            const lookupRes = await smartFetch(lookupUrl, { signal: AbortSignal.timeout(4000) });
            if (lookupRes.ok) {
              const lookupData = await lookupRes.json();
              const mapped = mapItunesLookupResults(lookupData?.results || [], cleanId);
              if (mapped.album) {
                return {
                  ...mapped.album,
                  thumbnail: mapped.album.thumbnail || knownCover || '',
                  title: mapped.album.title || knownTitle,
                  artist: mapped.album.artist || knownArtist || 'Various Artists',
                };
              }
            }
          }
        }
      } catch (e: any) {
        console.warn('[AlbumWaterfall] Step 2 iTunes search fallback error:', e?.message || e);
      }
    }

    // ── STEP 3: YouTube Music / JioSaavn Track Search Fallback (Indie / YT-Only) ─
    const fallbackQuery = `${knownTitle} ${knownArtist}`.trim();
    if (fallbackQuery) {
      try {
        const ytmPromise: Promise<Track[]> = (async () => {
          try {
            const { YtMusicProvider } = await import('./YtMusicProvider');
            return await YtMusicProvider.searchSongs(fallbackQuery, 15);
          } catch {
            return [];
          }
        })();

        const tauriYtmPromise: Promise<Track[]> = (async () => {
          if (typeof window === 'undefined' || !(window as any).__TAURI_INTERNALS__) return [];
          try {
            const { invoke } = await import('@tauri-apps/api/core');
            const items = await invoke<any[]>('search_ytmusic_native', { query: fallbackQuery });
            if (!Array.isArray(items)) return [];
            return items
              .filter((c) => c?.videoId && c?.title)
              .slice(0, 15)
              .map((c) => ({
                id: `yt-${c.videoId}`,
                providerTrackId: c.videoId,
                provider: 'youtubei' as any,
                title: c.title,
                artist: c.artist || knownArtist || 'Artist',
                album: c.album || knownTitle,
                albumId: cleanId,
                albumArt: c.thumbnail || knownCover || '',
                duration: Number(c.duration) || 180,
              }));
          } catch {
            return [];
          }
        })();

        const jioPromise = this.searchSongs(fallbackQuery, 15).catch(() => [] as Track[]);

        const [ytmSongs, tauriSongs, jioSongs] = await Promise.all([ytmPromise, tauriYtmPromise, jioPromise]);
        const merged = deduplicateTracks<Track>([...tauriSongs, ...ytmSongs, ...jioSongs], 20);

        if (merged.length > 0) {
          const enrichedTracks = merged.map((t, idx) => ({
            ...t,
            album: t.album || knownTitle || 'Album',
            albumId: t.albumId || cleanId,
            albumArt: t.albumArt || knownCover || '',
            trackNumber: t.trackNumber || idx + 1,
          }));

          return {
            id: cleanId,
            title: knownTitle || enrichedTracks[0].album || 'Album',
            artist: knownArtist || enrichedTracks[0].artist || 'Various Artists',
            year: knownYear || '2024',
            trackCount: enrichedTracks.length,
            thumbnail: knownCover || enrichedTracks[0].albumArt || '',
            description: `Collection matching ${knownTitle || fallbackQuery}.`,
            tracks: enrichedTracks,
          };
        }
      } catch (e: any) {
        console.warn('[AlbumWaterfall] Step 3 search fallback error:', e?.message || e);
      }
    }

    return null;
  }

  /**
   * Resolve 320kbps Authentic CDN Stream URL Directly
   * Generates direct CloudFront / Azure high-speed CDN URLs (https://aac.saavncdn.com/...)
   * Guaranteed hard 2500ms Promise.race timeout to completely prevent UI hangs on dead connections
   */
  public static async resolveDirectAudioUrl(track: Track): Promise<string | null> {
    const trackId = track.providerTrackId || track.id;
    const title = track.title?.trim();
    const artist = track.artist?.trim() || '';
    const metaCacheKey = title
      ? `meta:${title.toLowerCase()}|${artist.split(/[,&/]/)[0]?.trim().toLowerCase() || ''}`
      : '';

    // Fast-path 0ms: Check direct 30-min cache by trackId or title+artist metadata key
    for (const key of [trackId, track.id, track.providerTrackId, metaCacheKey]) {
      if (key && directAudioCache.has(key)) {
        const cached = directAudioCache.get(key)!;
        if (Date.now() < cached.expires) {
          return cached.url;
        }
        directAudioCache.delete(key);
      }
    }

    const timeoutPromise = new Promise<null>((resolve) =>
      setTimeout(() => {
        resolve(null);
      }, 3000)
    );

    const resolveInternal = async (): Promise<string | null> => {
      // Check if we already have the encrypted media URL in memory
      let encryptedMediaUrl = trackId ? encryptedMediaUrlMap.get(trackId) : undefined;
      if (!encryptedMediaUrl && track.id) {
        encryptedMediaUrl = encryptedMediaUrlMap.get(track.id);
      }
      if (!encryptedMediaUrl && track.providerTrackId) {
        encryptedMediaUrl = encryptedMediaUrlMap.get(track.providerTrackId);
      }
      if (!encryptedMediaUrl && metaCacheKey) {
        encryptedMediaUrl = encryptedMediaUrlMap.get(metaCacheKey);
      }

      // If not cached, search JioSaavn for the encrypted media URL
      if (!encryptedMediaUrl && title) {
        try {
          const cleanedTitle = cleanSearchQuery(cleanMusicTitle(title));
          const primaryArtist = artist ? cleanSearchQuery(artist).split(/[,&/]/)[0]?.trim() : '';
          const searchQueries = [
            primaryArtist ? `${cleanedTitle} ${primaryArtist}` : cleanedTitle,
            cleanedTitle,
          ];

          for (const query of searchQueries) {
            if (encryptedMediaUrl) break;
            const searchUrl = `https://www.jiosaavn.com/api.php?__call=search.getResults&_format=json&_marker=0&cc=in&p=1&n=5&q=${encodeURIComponent(query)}`;
            const data = await fetchJioSaavnApi(searchUrl);
            const results = data?.results || [];
            for (const firstSong of results) {
              const candTitle = decodeHtml(firstSong?.song || firstSong?.title || '');
              const candArtist = decodeHtml(
                firstSong?.subtitle ||
                firstSong?.more_info?.music ||
                firstSong?.more_info?.primary_artists ||
                firstSong?.primary_artists ||
                firstSong?.singers ||
                firstSong?.music ||
                firstSong?.more_info?.singers ||
                ''
              );
              const candAlbum = decodeHtml(firstSong?.album || firstSong?.more_info?.album || '');
              const candDur = parseInt(firstSong?.duration || firstSong?.more_info?.duration || '0', 10) || undefined;
              // Verification: accept media URL ONLY if candidate passes strict 3-point studio lock
              if (isVerifiedStudioAudioMatch(track, { title: candTitle, artist: candArtist, album: candAlbum, duration: candDur })) {
                const enc = firstSong?.encrypted_media_url || firstSong?.more_info?.encrypted_media_url;
                if (enc) {
                  encryptedMediaUrl = enc;
                  if (trackId) encryptedMediaUrlMap.set(trackId, enc);
                  if (metaCacheKey) encryptedMediaUrlMap.set(metaCacheKey, enc);
                  break;
                }
              }
            }
          }
        } catch (e: any) {
          console.warn('[DirectMusicProvider] Direct search for media url error:', e?.message || e);
        }
      }

      // Decrypt or generate 320kbps direct CDN URL (30-min cache TTL)
      const cacheExpiresAt = Date.now() + 30 * 60 * 1000;
      if (encryptedMediaUrl) {
        // Fast-path: Pure DES-ECB in 0ms!
        const directDecrypted = decryptJioSaavnMediaUrl(encryptedMediaUrl);
        if (directDecrypted) {
          if (trackId) {
            directAudioCache.set(trackId, { url: directDecrypted, expires: cacheExpiresAt });
          }
          if (metaCacheKey) {
            directAudioCache.set(metaCacheKey, { url: directDecrypted, expires: cacheExpiresAt });
          }
          return directDecrypted;
        }

        // Fallback: Generate Auth Token via api.php
        try {
          const tokenUrl = `https://www.jiosaavn.com/api.php?__call=song.generateAuthToken&_format=json&bitrate=320&url=${encodeURIComponent(encryptedMediaUrl)}`;
          const tokenData = await fetchJioSaavnApi(tokenUrl);
          const authUrl = tokenData?.auth_url;
          if (authUrl && typeof authUrl === 'string' && authUrl.startsWith('http')) {
            try {
              const u = new URL(authUrl);
              const cleanCdnUrl = `https://aac.saavncdn.com${u.pathname}`;
              if (trackId) {
                directAudioCache.set(trackId, { url: cleanCdnUrl, expires: cacheExpiresAt });
              }
              if (metaCacheKey) {
                directAudioCache.set(metaCacheKey, { url: cleanCdnUrl, expires: cacheExpiresAt });
              }
              return cleanCdnUrl;
            } catch {
              if (trackId) {
                directAudioCache.set(trackId, { url: authUrl, expires: cacheExpiresAt });
              }
              if (metaCacheKey) {
                directAudioCache.set(metaCacheKey, { url: authUrl, expires: cacheExpiresAt });
              }
              return authUrl;
            }
          }
        } catch (e: any) {
          console.warn('[DirectMusicProvider] Token generation fallback error:', e?.message || e);
        }
      }

      // Direct full-length audio URL fallback if available (NEVER 30-second preview clips, NEVER raw googlevideo.com in Tauri)
      if (
        track.audioUrl &&
        track.audioUrl.startsWith('http') &&
        !track.audioUrl.includes('localhost:3001') &&
        !track.audioUrl.includes('googlevideo.com') &&
        !isPreviewAudioUrl(track.audioUrl)
      ) {
        return track.audioUrl;
      }

      return null;
    };

    return Promise.race([resolveInternal(), timeoutPromise]);
  }
}
