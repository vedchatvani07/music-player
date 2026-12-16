import { Track } from '../store/usePlayerStore';
import { getPrimaryArtistKey } from './trackDeduplication';
import { isTrackNotInterested, type TasteProfile } from './recEngine/tasteStore';

export const RECOMMENDATION_MUSIC_WHITELIST_REGEX =
  /\b(mashup|medley|bhajan|aarti|arti|chalisa|mantra|stotra|kirtan|qawwali|unplugged|lofi|lo-fi|mix|jukebox)\b/i;

export const RECOMMENDATION_SAFE_EXEMPT_REGEX =
  /\b(mashup|medley|remix|prayer|bhajan|aarti|arti|chalisa|mantra|stotra|kirtan|qawwali|unplugged|lofi|lo-fi|jukebox)\b/i;

export const RECOMMENDATION_SPAM_BLOCKLIST_REGEX =
  /\b(podcast|interview|full episode|ep\.?\s*\d+|talk show|conversation|full movie|trailer|teaser|reaction|whatsapp status|status video|vlog|roast|standup|stand-up|news|debate|speech|lecture)\b|#shorts/i;

export const RECOMMENDATION_COMPILATION_REGEX =
  /\b(non[\s-]*stop|hits of|best of|superhits|workout mashup|party hits|top\s*\d+|greatest hits|evergreen hits|jukebox|collection)\b/i;

export function normalizeArtworkUrlForDedupe(rawUrl?: string | null): string {
  if (!rawUrl || typeof rawUrl !== 'string') return '';
  let trimmed = rawUrl.trim();
  if (!trimmed) return '';
  if (trimmed.startsWith('//')) trimmed = `https:${trimmed}`;

  try {
    const parsed = new URL(trimmed);
    let cleanPath = parsed.pathname
      // Google / YouTube Music size params attached to path segment (=w544-h544-l90-rj)
      .replace(/=w\d+[^/]*$/i, '')
      .replace(/=s\d+[^/]*$/i, '')
      // Apple / iTunes artwork dimensions (/600x600bb.jpg)
      .replace(/\/\d+x\d+[^/]*$/i, '')
      // JioSaavn dimension suffixes (-150x150.jpg / -500x500.jpg)
      .replace(/-\d+x\d+(?=\.[a-z0-9]+$)/i, '')
      // YouTube video thumbnail size filenames (/maxresdefault.jpg, /hqdefault.jpg, /sddefault.jpg)
      .replace(/\/(?:maxres|sd|hq|mq)?default\.(?:jpg|webp)$/i, '');

    return `${parsed.origin.toLowerCase()}${cleanPath.toLowerCase()}`;
  } catch {
    return trimmed
      .split('?')[0]
      .split('#')[0]
      .replace(/=w\d+.*$/i, '')
      .replace(/-\d+x\d+(?=\.[a-z0-9]+$)/i, '')
      .toLowerCase();
  }
}

function getTrackAlbumText(track: Track | null | undefined): string {
  if (!track) return '';
  const rawAlbum = (track as any).album;
  if (typeof rawAlbum === 'string') return rawAlbum;
  if (rawAlbum && typeof rawAlbum === 'object' && typeof rawAlbum.name === 'string') {
    return rawAlbum.name;
  }
  return '';
}

/**
 * Evaluates whether a track should appear in automated discovery/recommendation feeds
 * (Home, Discover cards, Autoplay). Never applied to explicit user searches.
 */
export function isRecommendedTrackEligible(track: Track | null | undefined): boolean {
  if (!track || !track.title) return false;

  const durationSec = Number(track.duration) || 0;
  if (durationSec <= 0 || durationSec < 60 || durationSec > 1500) {
    return false;
  }

  const albumText = getTrackAlbumText(track);
  const titleText = track.title || '';

  if (
    RECOMMENDATION_COMPILATION_REGEX.test(albumText) ||
    RECOMMENDATION_COMPILATION_REGEX.test(titleText)
  ) {
    return false;
  }

  const combinedText = `${titleText} ${track.artist || ''} ${albumText}`;

  if (durationSec > 900 && durationSec <= 1500) {
    if (!RECOMMENDATION_MUSIC_WHITELIST_REGEX.test(combinedText)) {
      return false;
    }
  }

  if (
    RECOMMENDATION_SPAM_BLOCKLIST_REGEX.test(combinedText) &&
    !RECOMMENDATION_SAFE_EXEMPT_REGEX.test(combinedText)
  ) {
    return false;
  }

  return true;
}

const RADIO_DIRTY_TOKENS = [
  'remix',
  'mashup',
  'megamix',
  'nonstop',
  'non-stop',
  'non stop',
  'jukebox',
  'dj mix',
  'club mix',
  'bootleg',
  'reverb',
  'slowed',
  'sped up',
  'nightcore',
  '8d',
  '16d',
  'bass boosted',
  'lofi flip',
  'lo-fi version',
  'trap mix',
  'tiktok version',
  'reels version',
  'whatsapp status',
  'status video',
  'ringtone',
  'karaoke',
  'instrumental cover',
  'cover by',
  'fan made',
  'fan video',
  'amv',
  'edit audio',
  'shorts',
  'full album',
  'audio jukebox',
  '1 hour',
  'looped',
  'reaction',
  'concert',
  'live performance',
  'live at',
  'unplugged',
];

const RADIO_DIRTY_PATTERN_LIST = RADIO_DIRTY_TOKENS.map((tok) => ({
  tok,
  re: new RegExp(`\\b${tok.replace(/[.*+?^${}()|[\\]\\\\]/g, '\\$&')}\\b`, 'i'),
}));

const OFFICIAL_RADIO_LABEL_TOKENS = [
  '- topic',
  't-series',
  'speed records',
  'desi melodies',
  'sony music india',
  'zee music',
  'saregama',
  'yrf',
  'tips',
  'vevo',
];

/**
 * Ironclad Anti-Dirt Filter applied strictly to Radio mixes across all languages:
 * rejects remixes, mashups, slowed/reverb, 8D, fan uploads, status clips (<90s)
 * and jukeboxes (>9 min) unless the seed track itself carries that exact token.
 */
export function isCleanRadioTrack(
  track: Track | null | undefined,
  seedTrack?: Track | null,
  options?: { allowAcousticUnplugged?: boolean }
): boolean {
  if (!track || !track.title || !track.artist) return false;
  if (!isRecommendedTrackEligible(track)) return false;
  if (isTrackNotInterested(track)) return false;

  const dur = Number(track.duration) || 0;
  if (dur <= 0 || dur < 90 || dur > 540) return false;

  const seedText = `${seedTrack?.title || ''} ${seedTrack?.artist || ''}`.toLowerCase();
  const albumText = getTrackAlbumText(track);
  const combined = `${track.title} ${track.artist} ${albumText}`.toLowerCase();

  for (const { tok, re } of RADIO_DIRTY_PATTERN_LIST) {
    if (options?.allowAcousticUnplugged && tok === 'unplugged') continue;
    if (seedText && re.test(seedText)) continue;
    if (re.test(combined)) return false;
  }

  return true;
}

export function radioOfficialStudioScore(track: Track): number {
  let score = 0;
  const artistLower = (track.artist || '').toLowerCase();
  if (track.provider === 'jiosaavn') score += 1.2;
  if (OFFICIAL_RADIO_LABEL_TOKENS.some((t) => artistLower.includes(t))) score += 1.0;
  return score;
}

export interface RecommendationShelfFilterOptions {
  maxPerArtwork?: number;
  maxPerArtist?: number;
  requireCleanRadio?: boolean;
  profile?: TasteProfile;
}

export function filterRecommendedTracks<T extends Track>(
  tracks: T[] | null | undefined,
  options: RecommendationShelfFilterOptions = {}
): T[] {
  if (!Array.isArray(tracks) || tracks.length === 0) return [];

  const maxPerArtwork = options.maxPerArtwork ?? 1;
  const maxPerArtist = options.maxPerArtist ?? 2;

  const artworkCounts = new Map<string, number>();
  const artistCounts = new Map<string, number>();
  const out: T[] = [];

  for (const track of tracks) {
    if (!isRecommendedTrackEligible(track)) continue;
    if (isTrackNotInterested(track, options.profile)) continue;
    if (options.requireCleanRadio && !isCleanRadioTrack(track)) continue;

    const rawArtwork =
      track.albumArt || (track as any).thumbnail || (track as any).coverUrl || '';
    const artKey = normalizeArtworkUrlForDedupe(rawArtwork);
    if (artKey && Number.isFinite(maxPerArtwork)) {
      const seenArtCount = artworkCounts.get(artKey) || 0;
      if (seenArtCount >= maxPerArtwork) continue;
      artworkCounts.set(artKey, seenArtCount + 1);
    }

    const primaryArtistKey = getPrimaryArtistKey(track.artist || '');
    if (primaryArtistKey && Number.isFinite(maxPerArtist)) {
      const seenArtistCount = artistCounts.get(primaryArtistKey) || 0;
      if (seenArtistCount >= maxPerArtist) continue;
      artistCounts.set(primaryArtistKey, seenArtistCount + 1);
    }

    out.push(track);
  }

  return out;
}

export interface LibrarySeedInput {
  history?: Track[];
  favorites?: Track[];
  playlists?: Array<{ tracks?: Track[] }>;
  preferredArtists?: string[];
  fallbackArtists?: string[];
  maxArtists?: number;
}

export interface LibrarySeedResult {
  primaryArtist: string;
  secondaryArtist: string;
  topArtists: string[];
  topTrack: Track | null;
}

/**
 * Derives recommendation seed artists and a seed track from Recently Played,
 * Favorites, and User Playlists first, before falling back to preferences/defaults.
 */
export function buildLibraryFirstSeeds({
  history = [],
  favorites = [],
  playlists = [],
  preferredArtists = [],
  fallbackArtists = ['Arijit Singh', 'Diljit Dosanjh'],
  maxArtists = 6,
}: LibrarySeedInput): LibrarySeedResult {
  const scores = new Map<string, { name: string; score: number }>();

  const bumpArtist = (rawArtist: string | undefined, weight: number) => {
    if (!rawArtist) return;
    const primary = rawArtist.split(/[,&/]/)[0]?.trim();
    if (!primary) return;
    const lower = primary.toLowerCase();
    if (
      lower === 'unknown artist' ||
      lower === 'local flac' ||
      lower === 'various artists'
    ) {
      return;
    }
    const existing = scores.get(lower);
    if (existing) {
      existing.score += weight;
    } else {
      scores.set(lower, { name: primary, score: weight });
    }
  };

  // Highest signal: Recently Played -> Favorites -> Playlists -> Onboarding Preferences
  for (const t of history) {
    if (isRecommendedTrackEligible(t)) bumpArtist(t.artist, 3);
  }
  for (const t of favorites) {
    if (isRecommendedTrackEligible(t)) bumpArtist(t.artist, 4);
  }
  for (const pl of playlists) {
    for (const t of pl.tracks || []) {
      if (isRecommendedTrackEligible(t)) bumpArtist(t.artist, 2);
    }
  }
  for (const pref of preferredArtists) {
    bumpArtist(pref, 1.5);
  }

  const ranked = Array.from(scores.values())
    .sort((a, b) => b.score - a.score)
    .map((entry) => entry.name);

  for (const fb of fallbackArtists) {
    if (!ranked.some((r) => r.toLowerCase() === fb.toLowerCase())) {
      ranked.push(fb);
    }
  }

  const topArtists = ranked.slice(0, maxArtists);

  // Pick a clean eligible seed track (favoring Favorites / Recent History)
  let topTrack: Track | null = null;
  const counts = new Map<string, { count: number; track: Track }>();
  for (const t of history) {
    if (!isRecommendedTrackEligible(t)) continue;
    const id = t.providerTrackId || t.id;
    if (!id) continue;
    const entry = counts.get(id);
    if (entry) entry.count += 1;
    else counts.set(id, { count: 1, track: t });
  }
  let bestCount = 0;
  for (const entry of counts.values()) {
    if (entry.count >= 2 && entry.count > bestCount) {
      bestCount = entry.count;
      topTrack = entry.track;
    }
  }
  if (!topTrack) {
    topTrack =
      favorites.find((t) => isRecommendedTrackEligible(t)) ||
      history.find((t) => isRecommendedTrackEligible(t)) ||
      null;
  }

  return {
    primaryArtist: topArtists[0] || fallbackArtists[0] || 'Arijit Singh',
    secondaryArtist: topArtists[1] || fallbackArtists[1] || 'Diljit Dosanjh',
    topArtists,
    topTrack,
  };
}
