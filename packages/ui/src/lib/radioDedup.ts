import type { Track } from '../store/usePlayerStore';
import { getTrackId } from '../store/usePlayerStore';

export const PER_ARTIST_LIMIT = 2;
export const SEED_ARTIST_LIMIT = 4;

const NOISE_PATTERNS: RegExp[] = [
  /[\(\[]\s*(?:official\s*(?:music\s*)?(?:video|audio)|lyrics?\s*video|visuali[sz]er|audio|video|m\/?v|4k|hd|hq|full\s*video|with\s*lyrics|lyric\s*version)\s*[\)\]]/gi,
  /[\(\[]\s*(?:remaster(?:ed)?|re-?master(?:ed)?)(?:\s*(?:version|\d{4}|\d{2}))?\s*[\)\]]/gi,
  /[\(\[]\s*(?:topic|auto-?generated|provided\s+to\s+youtube(?:\s+by[^\)\]]*)?)\s*[\)\]]/gi,
  /[\(\[]\s*(?:official\s+audio\s*only|mono|stereo|color\s*coded|color\s*coded\s+lyrics)\s*[\)\]]/gi,
];

/** Normalizes audio vs video title variants for Radio/Autoplay dedup. */
export function normalizeMediaTitle(raw?: string): string {
  let title = String(raw || '').toLowerCase();
  // Clean Decoration
  for (const re of NOISE_PATTERNS) {
    title = title.replace(re, ' ');
  }
  title = title.replace(/\b(official\s+music\s+video|official\s+video|official\s+audio|lyric\s+video|lyrics\s+video|visualizer|topic|remastered|remaster|4k|uhd|hd|hq)\b/gi, ' ');
  title = title.replace(/\s*[-–—|]\s*topic\s*$/gi, ' ');
  // Strip common "Artist - Title" prefix when it repeats the artist later
  title = title.replace(/\([^)]*\)|\[[^\]]*\]/g, ' ');
  title = title.replace(/[^a-z0-9\u0080-\uffff]+/g, ' ').replace(/\s+/g, ' ').trim();
  return title;
}

/** Normalized set of credited artists with feat/topic/music noise removed. */
export function normalizeArtistSetKey(rawArtist?: string, rawTitle?: string): string {
  let text = String(rawArtist || '').toLowerCase();
  text = text.replace(/\s*[-–—]\s*topic\s*$/gi, ' ');
  text = text.replace(/\b(topic|vevo)\b/gi, ' ');
  text = text.replace(/[\(\[][^\)\]]*[\)\]]/g, ' ');
  if (rawTitle) {
    const feat = /(?:feat\.?|ft\.?|featuring|with)\s+([^)\]]+)/i.exec(String(rawTitle));
    if (feat && feat[1]) {
      text += ' ' + feat[1].toLowerCase();
    }
  }
  const parts = text
    .split(/,|&|\bfeat\.?\b|\bft\.?\b|\bfeaturing\b|\bwith\b|\bx\b|\/|\+|;/i)
    .map((p) => p.replace(/[^a-z0-9\u0080-\uffff]+/g, ' ').replace(/\s+/g, ' ').trim())
    .filter(Boolean);
  // Ignore generic topic/vevo-only tokens.
  const filtered = parts.filter((p) => p !== 'vevo' && p !== 'topic');
  return Array.from(new Set(filtered)).sort().join('|');
}

export function getSecondaryArtistKeys(track: Track): string[] {
  const raw = String(track?.artist || '');
  const title = String(track?.title || '');
  let text = raw.toLowerCase();
  const feat = /(?:feat\.?|ft\.?|featuring|with)\s+([^)\]]+)/i.exec(title);
  if (feat && feat[1]) text += ', ' + feat[1].toLowerCase();
  return text
    .split(/,|&|\bfeat\.?\b|\bft\.?\b|\bfeaturing\b|\bwith\b|\bx\b|\/|\+|;/i)
    .map((p) => p.replace(/[^a-z0-9\u0080-\uffff]+/g, ' ').replace(/\s+/g, ' ').trim())
    .filter((p) => p && p !== 'topic' && p !== 'vevo');
}

export function getSeedArtistKeys(seedTrack: Track): Set<string> {
  return new Set(getSecondaryArtistKeys(seedTrack));
}

export function radioTrackFingerprint(track: { title?: string; artist?: string }): string {
  const title = normalizeMediaTitle(track?.title || '');
  const artist = normalizeArtistSetKey(track?.artist || '', track?.title || '');
  if (!title) return '';
  return `${title}::${artist}`;
}

export function isAudioVideoVariantOf(a: { title?: string; artist?: string }, b: { title?: string; artist?: string }): boolean {
  const fa = radioTrackFingerprint(a);
  const fb = radioTrackFingerprint(b);
  if (!fa || !fb) return false;
  if (fa === fb) return true;
  const ta = normalizeMediaTitle(a.title);
  const tb = normalizeMediaTitle(b.title);
  if (ta && ta === tb) {
    const artistsA = new Set(getSecondaryArtistKeys(a as Track));
    const artistsB = getSecondaryArtistKeys(b as Track);
    if (artistsA.size === 0 || artistsB.length === 0) return true;
    return artistsB.some((x) => artistsA.has(x));
  }
  return false;
}

export interface RadioBatchFilterOptions {
  candidates: Track[];
  seedTrack: Track;
  recentTracks?: Track[];
  currentTrack?: Track | null;
  queuedTracks?: Track[];
  limit?: number;
  perArtistLimit?: number;
  seedArtistLimit?: number;
}

/**
 * Final guard for generated Radio/Autoplay batches: removes audio/video
 * duplicates of current, recently played and queued tracks, then enforces
 * per-artist caps (2 regular artists, 4 for the seed track's artists).
 */
export function filterRadioBatchForQueue(options: RadioBatchFilterOptions): Track[] {
  const {
    candidates,
    seedTrack,
    recentTracks = [],
    currentTrack = null,
    queuedTracks = [],
    limit = 26,
    perArtistLimit = PER_ARTIST_LIMIT,
    seedArtistLimit = SEED_ARTIST_LIMIT,
  } = options;
  if (!Array.isArray(candidates) || candidates.length === 0) return [];

  const knownIdSet = new Set<string>();
  const knownList: Array<{ title?: string; artist?: string }> = [];
  const addKnown = (t: Track | null | undefined) => {
    if (!t) return;
    const id = getTrackId(t);
    if (id) knownIdSet.add(id);
    if (t.title) knownList.push({ title: t.title, artist: t.artist });
  };
  addKnown(seedTrack);
  addKnown(currentTrack);
  queuedTracks.forEach(addKnown);
  recentTracks.slice(0, 40).forEach(addKnown);

  const seedArtists = getSeedArtistKeys(seedTrack);
  const protectedArtistKeys = new Set<string>();
  for (const key of seedArtists) protectedArtistKeys.add(key);
  for (const key of getSecondaryArtistKeys(seedTrack)) protectedArtistKeys.add(key);
  const seedPrimary = normalizeArtistSetKey(seedTrack.artist, seedTrack.title);
  if (seedPrimary) protectedArtistKeys.add(seedPrimary);

  const artistCounts = new Map<string, number>();
  const acceptedFingerprints: string[] = [];
  const out: Track[] = [];

  for (const cand of candidates) {
    if (!cand) continue;
    const id = getTrackId(cand);
    if (id && knownIdSet.has(id)) continue;
    if (knownList.some((k) => isAudioVideoVariantOf(cand, k))) continue;
    const fp = radioTrackFingerprint(cand);
    if (fp && acceptedFingerprints.includes(fp)) continue;

    const artistKeys = getSecondaryArtistKeys(cand);
    const primaryKey = artistKeys[0] || normalizeArtistSetKey(cand.artist, cand.title) || 'unknown';
    const isProtected = artistKeys.some((k) => protectedArtistKeys.has(k)) || protectedArtistKeys.has(primaryKey);
    const cap = isProtected ? seedArtistLimit : perArtistLimit;

    let blocked = false;
    for (const key of artistKeys.length > 0 ? artistKeys : [primaryKey]) {
      const used = isProtected
        ? Math.max(...artistKeys.map((k) => artistCounts.get(k) || 0), 0)
        : artistCounts.get(key) || 0;
      if (used >= cap) {
        blocked = true;
        break;
      }
    }
    if (blocked) continue;

    for (const key of artistKeys.length > 0 ? artistKeys : [primaryKey]) {
      artistCounts.set(key, (artistCounts.get(key) || 0) + 1);
    }
    if (fp) acceptedFingerprints.push(fp);
    if (id) {
      knownIdSet.add(id);
      knownList.push({ title: cand.title, artist: cand.artist });
    }
    out.push({ ...cand, isAutoplay: true });
    if (out.length >= limit) break;
  }
  return out;
}
