import { Track, getTrackId } from '../../store/usePlayerStore';
import { filterRecommendedTracks } from '../recommendationFilter';
import {
  SessionTrackSnapshot,
  TasteProfile,
  TimeBucket,
  computeNetAffinity,
  getTimeBucket,
  normalizeArtistKey,
} from './tasteStore';
import {
  MoodDial,
  VibeVector,
  applyMoodDial,
  computeRollingSessionVibe,
  cosineSimilarity,
  extractVibeVector,
} from './vibeVector';

export interface RankOptions {
  profile: TasteProfile;
  anchorTrack?: Track | null;
  sessionHistory?: SessionTrackSnapshot[];
  mood?: MoodDial;
  bucket?: TimeBucket;
  limit?: number;
  exploreRatio?: number; // Default 0.20 (80% exploit / 20% explore)
  excludeIds?: Set<string>;
}

export function rankRecommendations(candidates: Track[], options: RankOptions): Track[] {
  const {
    profile,
    anchorTrack = null,
    sessionHistory,
    mood = 'balanced',
    bucket = getTimeBucket(),
    limit = 20,
    exploreRatio = 0.2,
    excludeIds = new Set<string>(),
  } = options;

  // 1. Hard quality shield first (no podcasts, <60s clips, compilation dumps, duplicate posters)
  const clean = filterRecommendedTracks(candidates).filter((t) => {
    const id = getTrackId(t);
    return Boolean(id) && !excludeIds.has(id);
  });
  if (clean.length === 0) {
    return [];
  }

  // 2. Build target vibe vector from rolling 5-track session trajectory + Mood Dial
  const activeSession = sessionHistory ?? profile.sessionHistory ?? [];
  const baseVibe: VibeVector = computeRollingSessionVibe(activeSession, anchorTrack);
  const targetVibe = applyMoodDial(baseVibe, mood);
  const anchorId = anchorTrack ? getTrackId(anchorTrack) : null;
  const now = Date.now();

  const preferredGenres = Array.isArray(profile.preferredGenres) ? profile.preferredGenres : [];
  const preferredLanguages = Array.isArray(profile.preferredLanguages)
    ? profile.preferredLanguages
    : [];
  const onboardingArtists = Array.isArray(profile.onboardingArtists)
    ? profile.onboardingArtists
    : [];

  // 3. Score every candidate
  const scored = clean.map((track) => {
    const id = getTrackId(track);
    const artistKey = normalizeArtistKey(track.artist);
    const artistStats = profile.artists[artistKey];
    const trackStats = profile.tracks[id];

    const artistAffinity = artistStats
      ? computeNetAffinity(
          artistStats.positiveScore,
          artistStats.skipScore,
          artistStats.lastUpdated,
          now
        )
      : 0;
    const trackAffinity = trackStats
      ? computeNetAffinity(trackStats.positiveScore, trackStats.skipScore, trackStats.lastPlayed, now)
      : 0;

    // Time-of-day context boost
    const bucketHits = artistStats?.buckets?.[bucket] || 0;
    const totalBucketHits = artistStats
      ? Object.values(artistStats.buckets).reduce((a, b) => a + b, 0)
      : 0;
    const timeBoost = totalBucketHits >= 3 ? (bucketHits / totalBucketHits) * 0.6 : 0;

    // Session co-occurrence boost (songs frequently played after anchorTrack)
    const coHits = anchorId ? profile.coOccurrence[anchorId]?.[id] || 0 : 0;
    const coBoost = Math.min(0.8, coHits * 0.25);

    // Hybrid vibe cosine similarity (enhanced with real BPM & genres when available)
    const vibeSim = cosineSimilarity(targetVibe, extractVibeVector(track));

    // Onboarding preference boosts
    const candidateText = `${track.title || ''} ${track.album || ''} ${track.artist || ''} ${(
      track.genres || []
    ).join(' ')}`.toLowerCase();

    const genreBoost =
      preferredGenres.length > 0 && preferredGenres.some((g) => g && candidateText.includes(g))
        ? 0.3
        : 0;
    const langBoost =
      preferredLanguages.length > 0 && preferredLanguages.some((l) => l && candidateText.includes(l))
        ? 0.25
        : 0;

    const isUnplayed = !trackStats || trackStats.playCount === 0;
    const onboardingBoost =
      isUnplayed && artistKey && onboardingArtists.includes(artistKey) ? 0.2 : 0;

    const isFamiliar = Boolean(trackStats && trackStats.playCount > 0);
    const totalScore =
      0.35 * artistAffinity +
      0.25 * trackAffinity +
      0.25 * vibeSim +
      timeBoost +
      coBoost +
      genreBoost +
      langBoost +
      onboardingBoost;

    return { track, id, artistKey, totalScore, isFamiliar };
  });

  // 4. Split into Exploit (familiar / high-confidence) vs Explore (unplayed / fresh)
  const exploitPool = scored
    .filter((s) => s.isFamiliar || s.totalScore >= 0.45)
    .sort((a, b) => b.totalScore - a.totalScore);
  const explorePool = scored
    .filter((s) => !s.isFamiliar && s.totalScore < 0.45)
    .sort((a, b) => b.totalScore - a.totalScore);

  const exploreTarget = Math.max(1, Math.round(limit * exploreRatio));
  const merged = [
    ...exploitPool.slice(0, Math.max(0, limit - exploreTarget)),
    ...explorePool.slice(0, exploreTarget),
    ...exploitPool.slice(Math.max(0, limit - exploreTarget)),
    ...explorePool.slice(exploreTarget),
  ];

  // 5. Diversity re-ranking: max 2 per artist, never back-to-back same artist
  const result: Track[] = [];
  const seenIds = new Set<string>();
  const artistCounts = new Map<string, number>();

  for (const item of merged) {
    if (result.length >= limit) {
      break;
    }
    if (seenIds.has(item.id)) {
      continue;
    }
    const count = artistCounts.get(item.artistKey) || 0;
    if (item.artistKey && count >= 2) {
      continue;
    }
    const prevArtist = result.length > 0 ? normalizeArtistKey(result[result.length - 1].artist) : '';
    if (item.artistKey && item.artistKey === prevArtist) {
      continue;
    }

    seenIds.add(item.id);
    if (item.artistKey) {
      artistCounts.set(item.artistKey, count + 1);
    }
    result.push(item.track);
  }

  return result;
}
