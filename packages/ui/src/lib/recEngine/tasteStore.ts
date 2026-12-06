export type TimeBucket = 'morning' | 'afternoon' | 'evening' | 'night';
export type FeedbackType = 'complete' | 'partial' | 'skip_early' | 'replay' | 'favorite' | 'queue_add';

export interface TasteEvent {
  trackId: string;
  artistKey: string;
  title: string;
  tags: string[];
  type: FeedbackType;
  timestamp: number;
  bucket: TimeBucket;
}

export interface ArtistStats {
  positiveScore: number;
  skipScore: number;
  lastUpdated: number;
  buckets: Record<TimeBucket, number>;
}

export interface TrackStats {
  positiveScore: number;
  skipScore: number;
  playCount: number;
  lastPlayed: number;
}

export interface SessionTrackSnapshot {
  id: string;
  title: string;
  artist: string;
  album?: string;
  duration?: number;
  bpm?: number;
  genres?: string[];
  skipped?: boolean;
  timestamp: number;
}

export interface OnboardingSeedInput {
  artists?: string[];
  genres?: string[];
  languages?: string[];
  mood?: 'chill' | 'balanced' | 'hype';
}

export interface TasteProfile {
  artists: Record<string, ArtistStats>;
  tracks: Record<string, TrackStats>;
  coOccurrence: Record<string, Record<string, number>>; // trackId -> { nextTrackId: count }
  recentTrackIds: string[];
  preferredGenres?: string[];
  preferredLanguages?: string[];
  onboardingArtists?: string[];
  onboardingCompletedAt?: number;
  sessionHistory?: SessionTrackSnapshot[];
}

const STORAGE_KEY = 'melo_taste_profile_v1';
const HALF_LIFE_DAYS = 21; // Exponential decay half-life
const DECAY_LAMBDA = Math.LN2 / HALF_LIFE_DAYS;

const MAX_ARTISTS = 200;
const MAX_TRACKS = 400;
const MAX_CO_SOURCES = 150;
const MAX_CO_TRANSITIONS = 10;
const MAX_RECENT_IDS = 50;
const MAX_SESSION_HISTORY = 10;

const FEEDBACK_WEIGHTS: Record<FeedbackType, { pos: number; skip: number }> = {
  complete: { pos: 1.0, skip: 0 },
  partial: { pos: 0.25, skip: 0 },
  replay: { pos: 2.5, skip: 0 },
  favorite: { pos: 3.0, skip: 0 },
  queue_add: { pos: 2.0, skip: 0 },
  skip_early: { pos: 0, skip: 1.5 },
};

function createEmptyBuckets(): Record<TimeBucket, number> {
  return {
    morning: 0,
    afternoon: 0,
    evening: 0,
    night: 0,
  };
}

function normalizeStringList(values: unknown): string[] {
  if (!Array.isArray(values)) {
    return [];
  }
  const seen = new Set<string>();
  const out: string[] = [];
  for (const val of values) {
    if (typeof val !== 'string') {
      continue;
    }
    const clean = val.trim().toLowerCase();
    if (clean && !seen.has(clean)) {
      seen.add(clean);
      out.push(clean);
    }
  }
  return out;
}

export function createEmptyTasteProfile(): TasteProfile {
  return {
    artists: {},
    tracks: {},
    coOccurrence: {},
    recentTrackIds: [],
    preferredGenres: [],
    preferredLanguages: [],
    onboardingArtists: [],
    sessionHistory: [],
  };
}

export function getTimeBucket(date = new Date()): TimeBucket {
  const h = date.getHours();
  if (h >= 5 && h < 12) {
    return 'morning';
  }
  if (h >= 12 && h < 17) {
    return 'afternoon';
  }
  if (h >= 17 && h < 22) {
    return 'evening';
  }
  return 'night';
}

export function normalizeArtistKey(artist?: string): string {
  if (!artist) {
    return '';
  }
  return artist
    .split(/,|&|\bfeat\.?\b|\bft\.?\b|\bx\b/i)[0]
    .trim()
    .toLowerCase();
}

/** BM25-style saturation: prevents 1 looped song/artist from drowning out the rest of the library */
export function bm25Saturate(rawScore: number, k1 = 1.6): number {
  if (rawScore <= 0) {
    return 0;
  }
  return (rawScore * (k1 + 1)) / (rawScore + k1);
}

/** Exponential time decay based on days elapsed */
export function timeDecay(lastTimestamp: number, now = Date.now()): number {
  const days = Math.max(0, (now - lastTimestamp) / (1000 * 60 * 60 * 24));
  return Math.exp(-DECAY_LAMBDA * days);
}

/** BPR-inspired net affinity: positive BM25 score minus penalized early-skip score */
export function computeNetAffinity(
  pos: number,
  skip: number,
  lastTimestamp: number,
  now = Date.now()
): number {
  const decay = timeDecay(lastTimestamp, now);
  const posSat = bm25Saturate(pos * decay);
  const skipSat = bm25Saturate(skip * decay, 1.2);
  return posSat - 1.25 * skipSat;
}

function capProfileSize(profile: TasteProfile): TasteProfile {
  const artistEntries = Object.entries(profile.artists || {});
  artistEntries.sort((a, b) => (b[1].lastUpdated || 0) - (a[1].lastUpdated || 0));
  const cappedArtists: Record<string, ArtistStats> = {};
  for (const [key, stats] of artistEntries.slice(0, MAX_ARTISTS)) {
    cappedArtists[key] = stats;
  }

  const trackEntries = Object.entries(profile.tracks || {});
  trackEntries.sort((a, b) => (b[1].lastPlayed || 0) - (a[1].lastPlayed || 0));
  const cappedTracks: Record<string, TrackStats> = {};
  for (const [key, stats] of trackEntries.slice(0, MAX_TRACKS)) {
    cappedTracks[key] = stats;
  }

  const coEntries = Object.entries(profile.coOccurrence || {});
  coEntries.sort((a, b) => {
    const scoreA = Object.values(a[1] || {}).reduce((sum, val) => sum + val, 0);
    const scoreB = Object.values(b[1] || {}).reduce((sum, val) => sum + val, 0);
    const recencyA = cappedTracks[a[0]]?.lastPlayed || profile.tracks[a[0]]?.lastPlayed || 0;
    const recencyB = cappedTracks[b[0]]?.lastPlayed || profile.tracks[b[0]]?.lastPlayed || 0;
    if (recencyB !== recencyA) {
      return recencyB - recencyA;
    }
    return scoreB - scoreA;
  });

  const cappedCo: Record<string, Record<string, number>> = {};
  for (const [srcId, targets] of coEntries.slice(0, MAX_CO_SOURCES)) {
    const sortedTargets = Object.entries(targets || {})
      .sort((a, b) => b[1] - a[1])
      .slice(0, MAX_CO_TRANSITIONS);
    if (sortedTargets.length > 0) {
      cappedCo[srcId] = Object.fromEntries(sortedTargets);
    }
  }

  const recentIds = Array.isArray(profile.recentTrackIds)
    ? profile.recentTrackIds.slice(0, MAX_RECENT_IDS)
    : [];

  const sessionHistory = Array.isArray(profile.sessionHistory)
    ? profile.sessionHistory.slice(0, MAX_SESSION_HISTORY)
    : [];

  return {
    artists: cappedArtists,
    tracks: cappedTracks,
    coOccurrence: cappedCo,
    recentTrackIds: recentIds,
    preferredGenres: normalizeStringList(profile.preferredGenres),
    preferredLanguages: normalizeStringList(profile.preferredLanguages),
    onboardingArtists: normalizeStringList(profile.onboardingArtists),
    onboardingCompletedAt:
      typeof profile.onboardingCompletedAt === 'number' ? profile.onboardingCompletedAt : undefined,
    sessionHistory,
  };
}

export function loadTasteProfile(): TasteProfile {
  if (typeof window === 'undefined' || typeof localStorage === 'undefined') {
    return createEmptyTasteProfile();
  }
  try {
    const raw = localStorage.getItem(STORAGE_KEY);
    if (!raw) {
      return createEmptyTasteProfile();
    }
    const parsed = JSON.parse(raw);
    if (!parsed || typeof parsed !== 'object') {
      return createEmptyTasteProfile();
    }
    return {
      artists: parsed.artists && typeof parsed.artists === 'object' ? parsed.artists : {},
      tracks: parsed.tracks && typeof parsed.tracks === 'object' ? parsed.tracks : {},
      coOccurrence:
        parsed.coOccurrence && typeof parsed.coOccurrence === 'object' ? parsed.coOccurrence : {},
      recentTrackIds: Array.isArray(parsed.recentTrackIds) ? parsed.recentTrackIds : [],
      preferredGenres: normalizeStringList(parsed.preferredGenres),
      preferredLanguages: normalizeStringList(parsed.preferredLanguages),
      onboardingArtists: normalizeStringList(parsed.onboardingArtists),
      onboardingCompletedAt:
        typeof parsed.onboardingCompletedAt === 'number'
          ? parsed.onboardingCompletedAt
          : undefined,
      sessionHistory: Array.isArray(parsed.sessionHistory)
        ? parsed.sessionHistory.slice(0, MAX_SESSION_HISTORY)
        : [],
    };
  } catch {
    return createEmptyTasteProfile();
  }
}

export function saveTasteProfile(profile: TasteProfile): TasteProfile {
  const capped = capProfileSize(profile);
  if (typeof window !== 'undefined' && typeof localStorage !== 'undefined') {
    try {
      localStorage.setItem(STORAGE_KEY, JSON.stringify(capped));
    } catch {
      // Ignore quota errors cleanly
    }
  }
  return capped;
}

export function recordFeedback(
  event: Omit<TasteEvent, 'timestamp' | 'bucket'>,
  options?: { timestamp?: number; bucket?: TimeBucket }
): TasteProfile {
  const profile = loadTasteProfile();
  const now = options?.timestamp ?? Date.now();
  const bucket = options?.bucket ?? getTimeBucket(new Date(now));
  const weights = FEEDBACK_WEIGHTS[event.type] || { pos: 0, skip: 0 };

  const trackId = (event.trackId || '').trim();
  const artistKey = normalizeArtistKey(event.artistKey);

  if (artistKey) {
    const existingArtist = profile.artists[artistKey] || {
      positiveScore: 0,
      skipScore: 0,
      lastUpdated: now,
      buckets: createEmptyBuckets(),
    };
    const nextBuckets: Record<TimeBucket, number> = {
      ...createEmptyBuckets(),
      ...existingArtist.buckets,
    };
    if (weights.pos > 0) {
      nextBuckets[bucket] = (nextBuckets[bucket] || 0) + 1;
    }

    profile.artists[artistKey] = {
      positiveScore: existingArtist.positiveScore + weights.pos,
      skipScore: existingArtist.skipScore + weights.skip,
      lastUpdated: now,
      buckets: nextBuckets,
    };
  }

  if (trackId) {
    const existingTrack = profile.tracks[trackId] || {
      positiveScore: 0,
      skipScore: 0,
      playCount: 0,
      lastPlayed: now,
    };
    const playIncrement = event.type === 'complete' || event.type === 'replay' ? 1 : 0;

    profile.tracks[trackId] = {
      positiveScore: existingTrack.positiveScore + weights.pos,
      skipScore: existingTrack.skipScore + weights.skip,
      playCount: existingTrack.playCount + playIncrement,
      lastPlayed: now,
    };

    profile.recentTrackIds = [
      trackId,
      ...profile.recentTrackIds.filter((id) => id !== trackId),
    ].slice(0, MAX_RECENT_IDS);
  }

  return saveTasteProfile(profile);
}

export function recordSessionTransition(prevTrackId: string, nextTrackId: string): TasteProfile {
  const prev = (prevTrackId || '').trim();
  const next = (nextTrackId || '').trim();
  if (!prev || !next || prev === next) {
    return loadTasteProfile();
  }

  const profile = loadTasteProfile();
  const existingMap = { ...(profile.coOccurrence[prev] || {}) };
  existingMap[next] = (existingMap[next] || 0) + 1;

  // Keep only the top 10 transitions for this source track
  const topTransitions = Object.entries(existingMap)
    .sort((a, b) => b[1] - a[1])
    .slice(0, MAX_CO_TRANSITIONS);

  profile.coOccurrence[prev] = Object.fromEntries(topTransitions);
  return saveTasteProfile(profile);
}

/**
 * Seeds TasteProfile immediately after onboarding completion (or lazy startup migration)
 * so cold-start users get tailored artists, genres, and languages across all time buckets.
 */
export function seedTasteFromOnboarding(
  input: OnboardingSeedInput,
  now = Date.now()
): TasteProfile {
  const profile = loadTasteProfile();

  const normalizedArtists: string[] = [];
  const seenArtists = new Set<string>();
  for (const raw of input.artists || []) {
    const key = normalizeArtistKey(raw);
    if (key && !seenArtists.has(key)) {
      seenArtists.add(key);
      normalizedArtists.push(key);
    }
  }

  profile.onboardingArtists = normalizedArtists;
  for (const key of normalizedArtists) {
    const existing = profile.artists[key];
    const buckets = existing?.buckets || createEmptyBuckets();
    profile.artists[key] = {
      positiveScore: Math.max(existing?.positiveScore || 0, 3.5),
      skipScore: existing?.skipScore || 0,
      lastUpdated: now,
      buckets: {
        morning: Math.max(buckets.morning || 0, 1),
        afternoon: Math.max(buckets.afternoon || 0, 1),
        evening: Math.max(buckets.evening || 0, 1),
        night: Math.max(buckets.night || 0, 1),
      },
    };
  }

  profile.preferredGenres = normalizeStringList(input.genres);
  profile.preferredLanguages = normalizeStringList(input.languages);
  profile.onboardingCompletedAt = now;

  return saveTasteProfile(profile);
}

/**
 * Prepends a playback/skip snapshot to rolling session history, deduplicating
 * consecutive identical track IDs and keeping the latest 10 entries.
 */
export function recordSessionTrack(
  snapshot: Omit<SessionTrackSnapshot, 'timestamp'>,
  timestamp = Date.now()
): TasteProfile {
  const profile = loadTasteProfile();
  const id = (snapshot.id || '').trim();
  if (!id && !(snapshot.title || '').trim()) {
    return profile;
  }

  const nextEntry: SessionTrackSnapshot = {
    ...snapshot,
    id: id || `${snapshot.title}-${snapshot.artist}`,
    timestamp,
  };

  const existing = Array.isArray(profile.sessionHistory) ? profile.sessionHistory : [];
  const filtered =
    existing.length > 0 && existing[0]?.id === nextEntry.id ? existing.slice(1) : existing;

  profile.sessionHistory = [nextEntry, ...filtered].slice(0, MAX_SESSION_HISTORY);
  return saveTasteProfile(profile);
}

/**
 * Selects up to `limit` seed artists ordered by net affinity descending, falling back
 * to onboardingArtists and explicit fallbackArtists for cold-start discovery.
 */
export function getSeedArtistsForColdStart(
  profile: TasteProfile,
  fallbackArtists: string[] = [],
  limit = 3
): string[] {
  const now = Date.now();
  const seen = new Set<string>();
  const seeds: string[] = [];

  const pushUnique = (artistName?: string) => {
    const clean = (artistName || '').trim();
    const norm = clean.toLowerCase();
    if (!clean || seen.has(norm) || seeds.length >= limit) {
      return;
    }
    seen.add(norm);
    seeds.push(clean);
  };

  const rankedArtists = Object.entries(profile.artists || {})
    .map(([key, stats]) => ({
      key,
      affinity: computeNetAffinity(stats.positiveScore, stats.skipScore, stats.lastUpdated, now),
    }))
    .filter((item) => item.affinity > 0)
    .sort((a, b) => b.affinity - a.affinity);

  for (const item of rankedArtists) {
    if (seeds.length >= limit) {
      break;
    }
    pushUnique(item.key);
  }

  for (const artistKey of profile.onboardingArtists || []) {
    if (seeds.length >= limit) {
      break;
    }
    pushUnique(artistKey);
  }

  for (const fb of fallbackArtists) {
    if (seeds.length >= limit) {
      break;
    }
    pushUnique(fb);
  }

  return seeds;
}
