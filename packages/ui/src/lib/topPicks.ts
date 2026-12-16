import { getTrackArt, getTrackId, Track } from '../store/usePlayerStore';
import type { PinnedSidebarItem } from '../store/useUIStore';
import { getPrimaryArtistKey, getNormalizedTitleKey, deduplicateTracks } from './trackDeduplication';
import {
  getSeedArtistsForColdStart,
  isTrackNotInterested,
  loadTasteProfile,
  rankRecommendations,
  TasteProfile,
  MoodDial,
} from './recEngine';
import { isCleanRadioTrack } from './recommendationFilter';
import { sqliteFetchCleanRecCandidates, type SqlitePlaylist } from './sqliteBridge';
import { YtMusicProvider } from './providers/YtMusicProvider';
import {
  isOfficialSquareArtworkUrl,
  isVideoOrFallbackArt,
  upgradeSquareCdnUrl,
} from './artworkUtils';

function sanitizeTopPickArt(raw?: string | null): string {
  if (!raw || isVideoOrFallbackArt(raw) || !isOfficialSquareArtworkUrl(raw)) {
    return '';
  }
  return upgradeSquareCdnUrl(raw);
}

export const TOP_PICKS_CACHE_KEY = 'melo_top_picks_cache_v1';
export const TOP_PICKS_CACHE_TTL_MS = 4 * 60 * 60 * 1000; // 4 hours

export type TopPickKind = 'track' | 'album' | 'playlist';

export interface TopPickItem {
  id: string;
  kind: TopPickKind;
  title: string;
  subtitle: string;
  artwork: string;
  sourceBucket: 'rotation' | 'discovery';
  track?: Track;
  tracks?: Track[];
  albumId?: string;
  albumName?: string;
  artistName?: string;
  playlistId?: string;
  href?: string;
}

export interface TopPicksCachePayload {
  items: TopPickItem[];
  mood: MoodDial;
  seedKey: string;
  createdAt: number;
}

export interface BuildTopPicksInput {
  history: Track[];
  favorites?: Track[];
  playlists?: Partial<SqlitePlaylist>[];
  pinnedItems?: PinnedSidebarItem[];
  discoveryCandidates?: Track[];
  fallbackTracks?: Track[];
  profile?: TasteProfile;
  mood?: MoodDial;
  limit?: number;
}

function normalizeAlbumKey(albumTitle: string, artist: string): string {
  const cleanTitle = albumTitle
    .toLowerCase()
    .replace(/[^a-z0-9\s]/g, ' ')
    .replace(/\s+/g, ' ')
    .trim();
  const primaryArtist = getPrimaryArtistKey(artist);
  return `${cleanTitle}::${primaryArtist}`;
}

function getTrackIdentityKeys(track?: Track | null): string[] {
  if (!track) return [];
  const keys: string[] = [];
  const rawId = getTrackId(track);
  if (rawId) keys.push(`id:${rawId}`);
  const titleKey = getNormalizedTitleKey(track.title || '');
  const artistKey = getPrimaryArtistKey(track.artist || '');
  if (titleKey && artistKey) {
    keys.push(`ta:${titleKey}::${artistKey}`);
  } else if (titleKey) {
    keys.push(`t:${titleKey}`);
  }
  return keys;
}

function hasSeenTrack(seen: Set<string>, track?: Track | null): boolean {
  const keys = getTrackIdentityKeys(track);
  return keys.some((k) => seen.has(k));
}

function markTrackSeen(seen: Set<string>, track?: Track | null): void {
  for (const k of getTrackIdentityKeys(track)) {
    seen.add(k);
  }
}

function extractAlbumName(track: Track): string {
  if (!track.album) return '';
  if (typeof track.album === 'string') return track.album.trim();
  return ((track.album as any)?.name || (track.album as any)?.title || '').trim();
}

function extractAlbumId(track: Track): string | undefined {
  if (track.albumId && track.albumId.trim()) return track.albumId.trim();
  if (track.album && typeof track.album === 'object' && (track.album as any).id) {
    return String((track.album as any).id);
  }
  return undefined;
}

function interleaveTopPicks(
  rotation: TopPickItem[],
  discovery: TopPickItem[],
  limit: number
): TopPickItem[] {
  const result: TopPickItem[] = [];
  let rIdx = 0;
  let dIdx = 0;

  // Cadence ~60% rotation / ~40% discovery: 2 rotation, 1 discovery, 1 rotation, 1 discovery
  const pattern: Array<'rotation' | 'discovery'> = [
    'rotation',
    'rotation',
    'discovery',
    'rotation',
    'discovery',
  ];

  let step = 0;
  while (result.length < limit && (rIdx < rotation.length || dIdx < discovery.length)) {
    const slot = pattern[step % pattern.length];
    step++;
    if (slot === 'rotation' && rIdx < rotation.length) {
      result.push(rotation[rIdx++]);
    } else if (slot === 'discovery' && dIdx < discovery.length) {
      result.push(discovery[dIdx++]);
    } else if (rIdx < rotation.length) {
      result.push(rotation[rIdx++]);
    } else if (dIdx < discovery.length) {
      result.push(discovery[dIdx++]);
    }
  }

  return result;
}

/**
 * Build a balanced 60/40 Top Picks mix (Your Rotation + Fresh Discovery)
 * with strict track deduplication and offline-safe local fallbacks.
 */
export function buildTopPicksMix(input: BuildTopPicksInput): TopPickItem[] {
  const {
    history = [],
    favorites = [],
    playlists = [],
    pinnedItems = [],
    discoveryCandidates = [],
    fallbackTracks = [],
    profile = loadTasteProfile(),
    mood = 'balanced',
    limit = 16,
  } = input;

  const cleanHistory = history.filter((t) => !isTrackNotInterested(t, profile));
  const cleanFavorites = favorites.filter((t) => !isTrackNotInterested(t, profile));

  const targetTotal = Math.max(4, Math.min(16, limit));
  const targetRotation = Math.round(targetTotal * 0.6); // e.g. 10 of 16, 7 of 12
  const targetDiscovery = targetTotal - targetRotation; // e.g. 6 of 16, 5 of 12

  const seenTrackKeys = new Set<string>();
  const historyTrackKeys = new Set<string>();
  for (const h of cleanHistory) {
    markTrackSeen(historyTrackKeys, h);
  }

  // ── 1. Your Rotation (~60%): Albums, Playlists, High-Replay & Favorite Tracks ──
  const rotationAlbums: TopPickItem[] = [];
  const albumMap = new Map<
    string,
    { title: string; artist: string; albumId?: string; artwork: string; tracks: Track[] }
  >();

  for (const item of pinnedItems) {
    if (item.type === 'album' && item.title) {
      const key = normalizeAlbumKey(item.title, item.subtitle || '');
      if (!albumMap.has(key)) {
        albumMap.set(key, {
          title: item.title,
          artist: item.subtitle || 'Album',
          albumId: item.id,
          artwork: item.art || '',
          tracks: [],
        });
      }
    }
  }

  for (const track of cleanHistory) {
    const albumName = extractAlbumName(track);
    if (!albumName) continue;
    const key = normalizeAlbumKey(albumName, track.artist || '');
    const existing = albumMap.get(key);
    const artwork = getTrackArt(track) || '';
    if (existing) {
      if (!existing.artwork && artwork) existing.artwork = artwork;
      if (!existing.albumId) existing.albumId = extractAlbumId(track);
      existing.tracks.push(track);
    } else {
      albumMap.set(key, {
        title: albumName,
        artist: track.artist || 'Various Artists',
        albumId: extractAlbumId(track),
        artwork,
        tracks: [track],
      });
    }
  }

  for (const [key, entry] of albumMap.entries()) {
    if (rotationAlbums.length >= 3) break;
    if (!entry.artwork && entry.tracks.length === 0) continue;
    const uniqueAlbumTracks = deduplicateTracks(entry.tracks, 20);
    const repTrack = uniqueAlbumTracks[0];
    rotationAlbums.push({
      id: `top-album-${entry.albumId || key}`,
      kind: 'album',
      title: entry.title,
      subtitle: `${entry.artist} • Album`,
      artwork: sanitizeTopPickArt(entry.artwork || (repTrack ? getTrackArt(repTrack) : '')),
      sourceBucket: 'rotation',
      track: repTrack,
      tracks: uniqueAlbumTracks,
      albumId: entry.albumId,
      albumName: entry.title,
      artistName: entry.artist,
    });
  }

  // Pinned & user playlists
  const rotationPlaylists: TopPickItem[] = [];
  const seenPlaylistIds = new Set<string>();

  const pushPlaylistItem = (
    id: string,
    title: string,
    tracks: Track[],
    artwork?: string
  ) => {
    if (!id || seenPlaylistIds.has(id) || rotationPlaylists.length >= 2) return;
    if (tracks.length === 0 && !artwork) return;
    seenPlaylistIds.add(id);
    const cleanTracks = deduplicateTracks(tracks, 30);
    const countLabel = cleanTracks.length > 0 ? `${cleanTracks.length} songs` : 'Saved mix';
    rotationPlaylists.push({
      id: `top-playlist-${id}`,
      kind: 'playlist',
      title,
      subtitle: `Playlist • ${countLabel}`,
      artwork: sanitizeTopPickArt(artwork || (cleanTracks[0] ? getTrackArt(cleanTracks[0]) : '')),
      sourceBucket: 'rotation',
      track: cleanTracks[0],
      tracks: cleanTracks,
      playlistId: id,
    });
  };

  for (const item of pinnedItems) {
    if (item.type === 'playlist') {
      const matched = playlists.find((p) => (p.id || p._id) === item.id);
      const plTracks = Array.isArray(matched?.tracks) ? matched!.tracks! : [];
      pushPlaylistItem(item.id, item.title, plTracks, item.art || matched?.coverImage || undefined);
    }
  }
  for (const pl of playlists) {
    const pid = pl.id || pl._id || '';
    if (!pid || !pl.name) continue;
    const plTracks = Array.isArray(pl.tracks) ? pl.tracks : [];
    pushPlaylistItem(pid, pl.name, plTracks, pl.coverImage || undefined);
  }

  // Score high-replay & recent local tracks + favorites for Rotation track picks
  const freqMap = new Map<string, { track: Track; score: number }>();
  cleanHistory.forEach((track, idx) => {
    if (!track || !track.title) return;
    const idKey = getTrackId(track) || `${getNormalizedTitleKey(track.title)}::${getPrimaryArtistKey(track.artist || '')}`;
    if (!idKey) return;
    const recencyWeight = Math.max(0.2, 1.5 - idx * 0.04);
    const existing = freqMap.get(idKey);
    if (existing) {
      existing.score += 1 + recencyWeight * 0.4;
    } else {
      freqMap.set(idKey, { track, score: 1 + recencyWeight });
    }
  });
  for (const fav of cleanFavorites) {
    if (!fav || !fav.title) continue;
    const idKey = getTrackId(fav) || `${getNormalizedTitleKey(fav.title)}::${getPrimaryArtistKey(fav.artist || '')}`;
    if (!idKey) continue;
    const existing = freqMap.get(idKey);
    if (existing) {
      existing.score += 1.2;
    } else {
      freqMap.set(idKey, { track: fav, score: 1.8 });
    }
  }

  const rankedRotationTracks = Array.from(freqMap.values())
    .sort((a, b) => b.score - a.score)
    .map((entry) => entry.track);

  const rotationPool: TopPickItem[] = [];
  const pushRotationTrack = (track: Track) => {
    if (!track || !track.title || hasSeenTrack(seenTrackKeys, track)) return;
    markTrackSeen(seenTrackKeys, track);
    rotationPool.push({
      id: `top-rot-${getTrackId(track) || rotationPool.length}`,
      kind: 'track',
      title: track.title,
      subtitle: track.artist || 'Unknown Artist',
      artwork: sanitizeTopPickArt(getTrackArt(track)),
      sourceBucket: 'rotation',
      track,
    });
  };

  // Assemble rotation pool prioritizing tracks, albums (at most 3), and playlists (at most 2)
  const reserveTracksForRotation = Math.max(2, targetRotation - rotationAlbums.length - rotationPlaylists.length);
  for (const t of rankedRotationTracks) {
    if (rotationPool.length >= reserveTracksForRotation) break;
    pushRotationTrack(t);
  }
  rotationPool.push(...rotationAlbums, ...rotationPlaylists);

  // If still short in rotation pool (e.g. brand new listener with minimal albums/playlists), add more history/favorites
  for (const t of rankedRotationTracks) {
    if (rotationPool.length >= targetTotal) break;
    pushRotationTrack(t);
  }

  // ── 2. Fresh Discovery (~40%): Unplayed Personalized Candidates ──────────────
  const unplayedRaw = [...discoveryCandidates, ...fallbackTracks].filter((t) => {
    if (!t || !t.title) return false;
    if (isTrackNotInterested(t, profile)) return false;
    if (!isCleanRadioTrack(t)) return false;
    return !hasSeenTrack(historyTrackKeys, t) && !hasSeenTrack(seenTrackKeys, t);
  });

  const rankedDiscovery = rankRecommendations(unplayedRaw, {
    profile,
    anchorTrack: history[0] || favorites[0] || null,
    sessionHistory: profile.sessionHistory,
    mood,
    limit: targetTotal * 2,
    exploreRatio: 0.3,
  });

  const orderedDiscoverySource = deduplicateTracks(
    rankedDiscovery.length > 0 ? [...rankedDiscovery, ...unplayedRaw] : unplayedRaw,
    targetTotal * 2
  );

  const discoveryPool: TopPickItem[] = [];
  for (const track of orderedDiscoverySource) {
    if (discoveryPool.length >= targetDiscovery) break;
    if (!track || !track.title || hasSeenTrack(seenTrackKeys, track)) continue;
    markTrackSeen(seenTrackKeys, track);
    discoveryPool.push({
      id: `top-disc-${getTrackId(track) || discoveryPool.length}`,
      kind: 'track',
      title: track.title,
      subtitle: track.artist || 'Fresh Find',
      artwork: sanitizeTopPickArt(getTrackArt(track)),
      sourceBucket: 'discovery',
      track,
    });
  }

  // ── 3. Offline / Cold-Start Top-Up + 60/40 Interleave ─────────────────────
  const selectedRotation = rotationPool.slice(0, targetRotation);
  const selectedDiscovery = discoveryPool.slice(0, targetDiscovery);

  // If offline (no discovery candidates available), fill remaining slots with unique local/fallback picks
  if (selectedRotation.length + selectedDiscovery.length < targetTotal) {
    const extraRotation = rotationPool.slice(targetRotation);
    for (const item of extraRotation) {
      if (selectedRotation.length + selectedDiscovery.length >= targetTotal) break;
      selectedRotation.push(item);
    }
  }
  if (selectedRotation.length + selectedDiscovery.length < targetTotal) {
    for (const track of deduplicateTracks(fallbackTracks, targetTotal)) {
      if (selectedRotation.length + selectedDiscovery.length >= targetTotal) break;
      if (!track || !track.title || hasSeenTrack(seenTrackKeys, track)) continue;
      if (isTrackNotInterested(track, profile) || !isCleanRadioTrack(track)) continue;
      markTrackSeen(seenTrackKeys, track);
      selectedDiscovery.push({
        id: `top-fallback-${getTrackId(track) || selectedDiscovery.length}`,
        kind: 'track',
        title: track.title,
        subtitle: track.artist || 'Fresh Find',
        artwork: sanitizeTopPickArt(getTrackArt(track)),
        sourceBucket: 'discovery',
        track,
      });
    }
  }

  return interleaveTopPicks(selectedRotation, selectedDiscovery, targetTotal);
}

/**
 * Flatten TopPickItems into a unique playable Track queue for "Play All".
 */
export function getTopPicksPlayableTracks(items: TopPickItem[]): Track[] {
  const collected: Track[] = [];
  for (const item of items) {
    if (item.track) {
      collected.push(item.track);
    } else if (item.tracks && item.tracks.length > 0) {
      collected.push(item.tracks[0]);
    }
  }
  return deduplicateTracks(collected, items.length);
}

/**
 * Fetch fresh personalized discovery candidates using top 2-3 recent artists
 * across SQLite/Deezer clean recommendation candidates and YtMusic UpNext.
 * Never throws when offline.
 */
export async function fetchTopPicksDiscovery(params: {
  history: Track[];
  favorites?: Track[];
  preferredArtists?: string[];
  profile?: TasteProfile;
}): Promise<Track[]> {
  const { history = [], favorites = [], preferredArtists = [], profile = loadTasteProfile() } = params;

  const recentArtists: string[] = [];
  const seenArtists = new Set<string>();
  for (const t of [...history, ...favorites]) {
    const name = (t.artist || '').split(/[,&/]|(?:\b(?:feat|ft|featuring|with)\b\.?)/i)[0]?.trim();
    const key = getPrimaryArtistKey(name || '');
    if (name && key && !seenArtists.has(key)) {
      seenArtists.add(key);
      recentArtists.push(name);
      if (recentArtists.length >= 3) break;
    }
  }

  const seeds = getSeedArtistsForColdStart(
    profile,
    recentArtists.length > 0 ? recentArtists : preferredArtists,
    3
  );
  const anchorTrack = history[0] || favorites[0] || null;

  const [cleanRecsRes, upNextRes] = await Promise.allSettled([
    seeds.length > 0 ? sqliteFetchCleanRecCandidates(seeds, 28) : Promise.resolve([]),
    anchorTrack ? YtMusicProvider.getUpNext(anchorTrack, 16) : Promise.resolve([]),
  ]);

  const combined: Track[] = [];
  if (upNextRes.status === 'fulfilled' && Array.isArray(upNextRes.value)) {
    combined.push(...upNextRes.value);
  }
  if (cleanRecsRes.status === 'fulfilled' && Array.isArray(cleanRecsRes.value)) {
    combined.push(...cleanRecsRes.value);
  }

  return deduplicateTracks(combined, 40);
}

export function readTopPicksCache(
  mood: MoodDial,
  now: number = Date.now()
): TopPickItem[] | null {
  if (typeof window === 'undefined' || typeof localStorage === 'undefined') return null;
  try {
    const raw = localStorage.getItem(TOP_PICKS_CACHE_KEY);
    if (!raw) return null;
    const parsed = JSON.parse(raw) as TopPicksCachePayload;
    if (!parsed || !Array.isArray(parsed.items) || parsed.items.length === 0) return null;
    if (parsed.mood !== mood) return null;
    if (typeof parsed.createdAt !== 'number' || now - parsed.createdAt >= TOP_PICKS_CACHE_TTL_MS) {
      return null;
    }
    return parsed.items
      .filter((item) => {
        if (item.track) return !isTrackNotInterested(item.track);
        if (item.artistName) return !isTrackNotInterested({ artist: item.artistName });
        return true;
      })
      .map((item) => {
        const clean = sanitizeTopPickArt(item.artwork);
        return clean === item.artwork ? item : { ...item, artwork: clean };
      });
  } catch {
    return null;
  }
}

export function writeTopPicksCache(
  items: TopPickItem[],
  mood: MoodDial,
  seedKey: string,
  now: number = Date.now()
): void {
  if (typeof window === 'undefined' || typeof localStorage === 'undefined') return;
  if (!items || items.length === 0) return;
  try {
    const sanitizedItems = items.map((item) => {
      const clean = sanitizeTopPickArt(item.artwork);
      return clean === item.artwork ? item : { ...item, artwork: clean };
    });
    const payload: TopPicksCachePayload = {
      items: sanitizedItems,
      mood,
      seedKey,
      createdAt: now,
    };
    localStorage.setItem(TOP_PICKS_CACHE_KEY, JSON.stringify(payload));
  } catch {
    // Ignore storage quota / private mode errors cleanly
  }
}

export function patchTopPickCachedArtwork(itemId: string, verifiedArt: string): void {
  if (!isOfficialSquareArtworkUrl(verifiedArt)) return;
  if (typeof window === 'undefined' || typeof localStorage === 'undefined') return;
  try {
    const raw = localStorage.getItem(TOP_PICKS_CACHE_KEY);
    if (!raw) return;
    const parsed = JSON.parse(raw) as TopPicksCachePayload;
    if (!parsed || !Array.isArray(parsed.items)) return;
    let mutated = false;
    parsed.items = parsed.items.map((item) => {
      if (item.id === itemId && item.artwork !== verifiedArt) {
        mutated = true;
        return {
          ...item,
          artwork: verifiedArt,
          track: item.track ? { ...item.track, albumArt: verifiedArt } : item.track,
        };
      }
      return item;
    });
    if (mutated) {
      localStorage.setItem(TOP_PICKS_CACHE_KEY, JSON.stringify(parsed));
    }
  } catch {}
}

export function clearTopPicksCache(): void {
  if (typeof window === 'undefined' || typeof localStorage === 'undefined') return;
  try {
    localStorage.removeItem(TOP_PICKS_CACHE_KEY);
  } catch {
    // Ignore cleanly
  }
}
