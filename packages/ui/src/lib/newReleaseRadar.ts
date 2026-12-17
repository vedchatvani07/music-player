import type { Track } from '../store/usePlayerStore';
import { isCleanRadioTrack, isRecommendedTrackEligible } from './recommendationFilter';
import { DirectMusicProvider } from './providers/DirectMusicProvider';
import { YtMusicProvider } from './providers/YtMusicProvider';
import { deduplicateTracks } from './trackDeduplication';

export const NEW_RELEASE_RADAR_CACHE_KEY = 'melo_desktop_new_release_radar_v2';
const SIX_HOURS_MS = 6 * 60 * 60 * 1000;
const SIXTY_DAYS_MS = 60 * 24 * 60 * 60 * 1000;

export const RADAR_DIRTY_RE =
  /\b(slowed|reverb|lofi|lo-fi|8d\s+audio|nightcore|karaoke|instrumental\s+cover|instrumental|tribute|greatest\s+hits|best\s+of|essential|anthology|deluxe|remaster(?:ed)?|anniversary|sped\s*up|reissue|compilation|soundtrack|ost|ringtone|status|live\s+at|live\s+from|concert)\b/i;

const OLD_COPYRIGHT_YEAR_RE = /\b(199\d|200\d|201\d|202[0-4])\b/;

export interface NewReleaseItem {
  id: string;
  collectionId: number;
  title: string;
  artist: string;
  albumArt: string;
  releaseDate: string;
  releasedAtMs: number;
  kind: 'Single' | 'EP' | 'Album';
  trackCount: number;
  track: Track;
}

interface RadarCacheEntry {
  key: string;
  fetchedAtMs: number;
  items: NewReleaseItem[];
}

export function classifyReleaseKind(title: string, trackCount: number): 'Single' | 'EP' | 'Album' {
  if (/\bEP\b/i.test(title) || (trackCount >= 3 && trackCount <= 6)) return 'EP';
  if (trackCount <= 2) return 'Single';
  return 'Album';
}

export function isWithinReleaseWindow(
  releaseDateIso: string,
  nowMs = Date.now(),
  maxAgeDays = 60
): { valid: boolean; releasedAtMs: number } {
  const ts = Date.parse(releaseDateIso);
  if (!Number.isFinite(ts) || ts <= 0) {
    return { valid: false, releasedAtMs: 0 };
  }
  const ageMs = nowMs - ts;
  if (ageMs < -36 * 60 * 60 * 1000 || ageMs > maxAgeDays * 24 * 60 * 60 * 1000) {
    return { valid: false, releasedAtMs: ts };
  }
  return { valid: true, releasedAtMs: ts };
}

function readRadarCache(key: string, nowMs: number): NewReleaseItem[] | null {
  if (typeof window === 'undefined' || !window.localStorage) return null;
  try {
    const raw = window.localStorage.getItem(NEW_RELEASE_RADAR_CACHE_KEY);
    if (!raw) return null;
    const parsed = JSON.parse(raw) as RadarCacheEntry;
    if (
      parsed?.key === key &&
      Array.isArray(parsed.items) &&
      nowMs - (parsed.fetchedAtMs || 0) < SIX_HOURS_MS
    ) {
      return parsed.items;
    }
  } catch {}
  return null;
}

function writeRadarCache(key: string, items: NewReleaseItem[], nowMs: number): void {
  if (typeof window === 'undefined' || !window.localStorage) return;
  try {
    const payload: RadarCacheEntry = { key, fetchedAtMs: nowMs, items };
    window.localStorage.setItem(NEW_RELEASE_RADAR_CACHE_KEY, JSON.stringify(payload));
  } catch {}
}

function normalizeArtistLookupName(raw: string): string {
  return raw.toLowerCase().replace(/[^a-z0-9]/g, '');
}

async function fetchJsonWithTimeout(url: string, timeoutMs: number): Promise<any | null> {
  const controller = typeof AbortController !== 'undefined' ? new AbortController() : null;
  const timer = controller ? setTimeout(() => controller.abort(), timeoutMs) : null;
  try {
    const res = await fetch(url, { signal: controller?.signal });
    if (!res.ok) return null;
    return await res.json();
  } catch {
    return null;
  } finally {
    if (timer) clearTimeout(timer);
  }
}

async function resolveItunesArtistId(cleanArtist: string, timeoutMs = 4000): Promise<number | null> {
  const url = `https://itunes.apple.com/search?term=${encodeURIComponent(
    cleanArtist
  )}&entity=musicArtist&limit=5`;
  const json = await fetchJsonWithTimeout(url, timeoutMs);
  const results = Array.isArray(json?.results) ? json.results : [];
  if (results.length === 0) return null;

  const targetNorm = normalizeArtistLookupName(cleanArtist);
  let bestId: number | null = null;
  for (const row of results) {
    const id = Number(row?.artistId) || 0;
    const name = String(row?.artistName || '').trim();
    if (!id || !name) continue;
    const rowNorm = normalizeArtistLookupName(name);
    if (rowNorm === targetNorm) return id;
    if (!bestId && (rowNorm.includes(targetNorm) || targetNorm.includes(rowNorm))) {
      bestId = id;
    }
  }
  return bestId;
}

async function fetchArtistItunesReleases(
  artistName: string,
  nowMs: number,
  timeoutMs = 4000
): Promise<NewReleaseItem[]> {
  const cleanArtist = artistName.trim();
  if (!cleanArtist) return [];

  const artistId = await resolveItunesArtistId(cleanArtist, timeoutMs);
  const lookupJson = artistId
    ? await fetchJsonWithTimeout(
        `https://itunes.apple.com/lookup?id=${artistId}&entity=album&limit=12`,
        timeoutMs
      )
    : await fetchJsonWithTimeout(
        `https://itunes.apple.com/search?term=${encodeURIComponent(
          cleanArtist
        )}&entity=album&limit=12`,
        timeoutMs
      );

  const rows = Array.isArray(lookupJson?.results) ? lookupJson.results : [];
  const targetNorm = normalizeArtistLookupName(cleanArtist);
  const hits: NewReleaseItem[] = [];

  for (const row of rows) {
    if (row?.wrapperType === 'artist' || !row?.collectionName) continue;
    const colArtist = String(row.artistName || '').trim();
    if (!colArtist) continue;
    const colArtistNorm = normalizeArtistLookupName(colArtist);
    if (
      colArtistNorm !== targetNorm &&
      !colArtistNorm.includes(targetNorm) &&
      !targetNorm.includes(colArtistNorm)
    ) {
      continue;
    }

    const trackCount = Number(row.trackCount) || 1;
    if (trackCount > 22) continue;

    const rawCollectionName = String(row.collectionName || '');
    const title = rawCollectionName
      .replace(/\s*-\s*Single$/i, '')
      .replace(/\s*-\s*EP$/i, '')
      .trim();
    if (!title || RADAR_DIRTY_RE.test(title) || RADAR_DIRTY_RE.test(rawCollectionName)) continue;

    const copyrightText = String(row.copyright || '');
    if (OLD_COPYRIGHT_YEAR_RE.test(copyrightText)) continue;

    const win = isWithinReleaseWindow(String(row.releaseDate || ''), nowMs, 60);
    if (!win.valid) continue;

    const rawArt = String(row.artworkUrl100 || row.artworkUrl60 || '');
    const albumArt = rawArt.replace(/100x100bb/i, '600x600bb');
    const collectionId = Number(row.collectionId) || 0;
    const kind = classifyReleaseKind(rawCollectionName, trackCount);

    const candidateTrack: Track = {
      id: `itunes-rel-${collectionId || title}`,
      providerTrackId: `itunes-rel-${collectionId || title}`,
      title,
      artist: colArtist,
      album: rawCollectionName || title,
      albumId: collectionId ? String(collectionId) : undefined,
      albumArt,
      duration: 210,
      provider: 'itunes',
      isStreamable: true,
      explicit: row.collectionExplicitness === 'explicit',
    };

    if (!isRecommendedTrackEligible(candidateTrack)) continue;

    hits.push({
      id: `${colArtist.toLowerCase()}::${title.toLowerCase()}`,
      collectionId,
      title,
      artist: colArtist,
      albumArt,
      releaseDate: String(row.releaseDate || ''),
      releasedAtMs: win.releasedAtMs,
      kind,
      trackCount,
      track: candidateTrack,
    });
  }
  return hits;
}

export async function fetchNewReleaseRadar(
  artists: string[],
  options: { nowMs?: number; forceRefresh?: boolean } = {}
): Promise<NewReleaseItem[]> {
  const nowMs = options.nowMs ?? Date.now();
  const dedupedArtists: string[] = [];
  const seenArtists = new Set<string>();
  for (const raw of artists) {
    const clean = raw.split(/[,/&]/)[0]?.trim() || '';
    const key = clean.toLowerCase();
    if (!clean || seenArtists.has(key)) continue;
    seenArtists.add(key);
    dedupedArtists.push(clean);
    if (dedupedArtists.length >= 15) break;
  }

  if (dedupedArtists.length === 0) return [];
  const cacheKey = dedupedArtists.map((a) => a.toLowerCase()).join('|');

  if (!options.forceRefresh) {
    const cached = readRadarCache(cacheKey, nowMs);
    if (cached) {
      return cached.filter((item) => nowMs - item.releasedAtMs <= SIXTY_DAYS_MS);
    }
  }

  const settled = await Promise.allSettled(
    dedupedArtists.map((artist) => fetchArtistItunesReleases(artist, nowMs, 4000))
  );

  const byKey = new Map<string, NewReleaseItem>();
  for (const res of settled) {
    if (res.status !== 'fulfilled') continue;
    for (const item of res.value) {
      if (!byKey.has(item.id)) {
        byKey.set(item.id, item);
      }
    }
  }

  const sorted = Array.from(byKey.values())
    .sort((a, b) => b.releasedAtMs - a.releasedAtMs)
    .slice(0, 20);

  writeRadarCache(cacheKey, sorted, nowMs);
  return sorted;
}

/**
 * Resolves playable studio tracks for a New Release Radar card when tapped/played.
 */
export async function resolveNewReleaseTracks(item: NewReleaseItem): Promise<Track[]> {
  const songTitles: Array<{ title: string; artist: string; albumArt: string }> = [];

  if (item.collectionId > 0) {
    const lookupJson = await fetchJsonWithTimeout(
      `https://itunes.apple.com/lookup?id=${item.collectionId}&entity=song&limit=15`,
      4500
    );
    const rows = Array.isArray(lookupJson?.results) ? lookupJson.results : [];
    for (const row of rows) {
      if (row?.wrapperType !== 'track' || !row?.trackName) continue;
      songTitles.push({
        title: String(row.trackName).trim(),
        artist: String(row.artistName || item.artist).trim(),
        albumArt: item.albumArt,
      });
    }
  }

  const queries =
    songTitles.length > 0
      ? songTitles.slice(0, 6).map((s) => `${s.title} ${s.artist}`)
      : [`${item.title} ${item.artist}`];

  const resolved: Track[] = [];
  await Promise.all(
    queries.map(async (q, idx) => {
      const [yt, direct] = await Promise.all([
        YtMusicProvider.searchSongs(q, 5).catch(() => []),
        DirectMusicProvider.searchSongs(q, 5).catch(() => []),
      ]);
      const pool = [...yt, ...direct].filter((t) => isCleanRadioTrack(t, item.track));
      const pick = pool[0] || yt[0] || direct[0];
      if (pick) {
        resolved.push({
          ...pick,
          albumArt: pick.albumArt || item.albumArt,
          album: pick.album || item.title,
          ...(idx === 0 && !pick.title ? { title: item.title } : {}),
        });
      }
    })
  );

  return deduplicateTracks(resolved, 12);
}
