import { getTrackId, Track } from '../../store/usePlayerStore';
import { filterRadioBatchForQueue } from '../radioDedup';
import {
  isCleanRadioTrack,
  radioOfficialStudioScore,
} from '../recommendationFilter';
import {
  deduplicateTracks,
  getPrimaryArtistKey,
  isPreviewAudioUrl,
  normalizeTrackTitle,
} from '../trackDeduplication';
import {
  classifyRadioCohort,
  classifyRadioMood,
  isAdjacentRadioCohort,
  isHardAllowedRadioCohort,
  moodMatchScore,
  RadioCohort,
  RadioMoodBucket,
} from './radioCohort';
import { computeNetAffinity, isTrackNotInterested, normalizeArtistKey, TasteProfile } from './tasteStore';
import {
  resolveEffectiveMoodFromDirective,
  scoreTrackAgainstDirective,
  type VibeSteeringDirective,
} from './vibeSteerer';

export interface RadioFilterOptions {
  seedTrack: Track;
  profile: TasteProfile;
  excludeIds?: Set<string>;
  overplayedKeys?: Set<string>;
  limit?: number;
  directive?: VibeSteeringDirective | null;
}

/**
 * Ranks & cohort+mood locks Radio / Autoplay candidates:
 * - Applies ironclad Anti-Dirt filtering (`isCleanRadioTrack`)
 * - HARD-REJECTS cross-language tracks (e.g. English favorites in a Punjabi/Hindi mix)
 * - Locks >= 85% of tracks to matching language cohort + mood bucket (or VibeSteeringDirective)
 * - Enforces same-artist spacing >= 3 tracks apart
 */
export function filterAndRankRadioCandidates(
  rawCandidates: Track[],
  options: RadioFilterOptions
): { tracks: Track[]; seedCohort: RadioCohort; seedMood: RadioMoodBucket } {
  const {
    seedTrack,
    profile,
    excludeIds = new Set<string>(),
    overplayedKeys = new Set<string>(),
    limit = 26,
    directive = null,
  } = options;

  const seedId = getTrackId(seedTrack);
  const seedTitleNorm = normalizeTrackTitle(seedTrack.title);
  const allowAcoustic = Boolean(directive?.isAcousticUnplugged);

  const deduped = deduplicateTracks(rawCandidates).filter((t) => {
    const id = getTrackId(t);
    if (!id || id === seedId || excludeIds.has(id)) return false;
    if (isTrackNotInterested(t, profile)) return false;
    const dur = Number(t.duration) || 0;
    if (dur <= 0) return false;
    const norm = normalizeTrackTitle(t.title);
    if (seedTitleNorm && norm === seedTitleNorm) return false;
    if (isPreviewAudioUrl(t.audioUrl)) return false;
    if (!isCleanRadioTrack(t, seedTrack, { allowAcousticUnplugged: allowAcoustic })) return false;
    if (overplayedKeys.has(id) || (norm && overplayedKeys.has(norm))) return false;
    return true;
  });

  const baseSeedCohort = classifyRadioCohort(seedTrack, deduped);
  const baseSeedMood = classifyRadioMood(seedTrack, deduped);
  const seedCohort =
    directive && directive.targetCohort !== 'keep_current'
      ? directive.targetCohort
      : baseSeedCohort;
  const seedMood = directive
    ? resolveEffectiveMoodFromDirective(directive, baseSeedMood)
    : baseSeedMood;

  if (deduped.length === 0) {
    return { tracks: [], seedCohort, seedMood };
  }

  const now = Date.now();
  const maxShift = Math.max(1.0, deduped.length * 0.15);

  const primaryPool: Array<{ track: Track; rank: number; adjacent: boolean }> = [];
  const moodRelaxedPool: Array<{ track: Track; rank: number; adjacent: boolean }> = [];

  for (let i = 0; i < deduped.length; i += 1) {
    const track = deduped[i];
    const id = getTrackId(track);
    const candCohort = classifyRadioCohort(track, deduped);

    // HARD COHORT GATE: Zero cross-language bleed (never inject Western English in Punjabi/Hindi mixes)
    if (!isHardAllowedRadioCohort(seedCohort, candCohort)) {
      continue;
    }

    const isExact = candCohort === seedCohort;
    const isAdjacent = isAdjacentRadioCohort(seedCohort, candCohort);
    const candMood = classifyRadioMood(track, deduped);
    const moodScore = moodMatchScore(seedMood, candMood);
    const isExactMood = moodScore >= 0.99;

    const artistKey = normalizeArtistKey(track.artist);
    const artistStats = profile.artists?.[artistKey];
    const trackStats = profile.tracks?.[id];
    const artistAff = artistStats
      ? computeNetAffinity(artistStats.positiveScore, artistStats.skipScore, artistStats.lastUpdated, now)
      : 0;
    const trackAff = trackStats
      ? computeNetAffinity(trackStats.positiveScore, trackStats.skipScore, trackStats.lastPlayed, now)
      : 0;
    const coHits = seedId ? profile.coOccurrence?.[seedId]?.[id] || 0 : 0;
    const coBoost = Math.min(0.8, coHits * 0.25);

    const studioBoost = radioOfficialStudioScore(track) * 0.6;
    const directiveBoost = directive
      ? scoreTrackAgainstDirective(track, directive, seedCohort, deduped) * maxShift * 0.55
      : 0;

    const normalizedAffinity = Math.max(-0.6, Math.min(1.0, (artistAff + trackAff) * 0.15 + coBoost * 0.35));
    const cohortPenalty = isExact ? 0.0 : -0.25;
    const moodBias = isExactMood ? 0.35 : moodScore > 0 ? 0.05 : -0.6;
    const rank =
      i -
      normalizedAffinity * maxShift -
      cohortPenalty * deduped.length -
      moodBias * maxShift -
      studioBoost -
      directiveBoost;

    if (moodScore > 0) {
      primaryPool.push({ track, rank, adjacent: isAdjacent });
    } else {
      moodRelaxedPool.push({ track, rank, adjacent: isAdjacent });
    }
  }

  primaryPool.sort((a, b) => a.rank - b.rank);
  moodRelaxedPool.sort((a, b) => a.rank - b.rank);

  // Enforce >= 85% exact cohort match (at most ~15% adjacent sub-cohort).
  const maxAdjacent = Math.max(1, Math.floor(limit * 0.15));
  let adjacentUsed = 0;
  const ordered: Track[] = [];
  const overflowAdjacent: Track[] = [];

  for (const entry of primaryPool) {
    if (entry.adjacent) {
      if (adjacentUsed < maxAdjacent) {
        adjacentUsed += 1;
        ordered.push(entry.track);
      } else {
        overflowAdjacent.push(entry.track);
      }
    } else {
      ordered.push(entry.track);
    }
  }
  if (ordered.length < limit && overflowAdjacent.length > 0) {
    ordered.push(...overflowAdjacent);
  }
  if (ordered.length < Math.min(limit, 4) && moodRelaxedPool.length > 0) {
    ordered.push(...moodRelaxedPool.map((e) => e.track));
  }

  // Enforce artist spacing >= 3 intervening tracks across all credited artists.
  const minArtistGap = 3;
  const result: Track[] = [];
  const deferred: Track[] = [];
  const lastSeenIdx = new Map<string, number>();

  const extractArtistTokens = (raw: string): string[] => {
    const tokens = (raw || '')
      .split(/,|&|\/|\bfeat\.?\b|\bft\.?\b/i)
      .map((part) => getPrimaryArtistKey(part))
      .filter(Boolean);
    if (tokens.length === 0) {
      const primary = getPrimaryArtistKey(raw);
      if (primary) tokens.push(primary);
    }
    return tokens;
  };

  for (const t of ordered) {
    if (result.length >= limit) break;
    const artists = extractArtistTokens(t.artist);
    const tooClose = artists.some((ak) => {
      const prevIdx = lastSeenIdx.get(ak);
      return prevIdx !== undefined && result.length - prevIdx <= minArtistGap;
    });
    if (tooClose) {
      deferred.push(t);
      continue;
    }
    const idx = result.length;
    result.push(t);
    for (const ak of artists) lastSeenIdx.set(ak, idx);
  }

  // Two-pass O(N) deferred backfill so bounded completion never stalls on tight artist pools
  const deferredRemaining: Track[] = [];
  for (const next of deferred) {
    if (result.length >= limit) break;
    const artists = extractArtistTokens(next.artist);
    const tooClose = artists.some((ak) => {
      const prevIdx = lastSeenIdx.get(ak);
      return prevIdx !== undefined && result.length - prevIdx <= minArtistGap;
    });
    if (tooClose) {
      deferredRemaining.push(next);
      continue;
    }
    const idx = result.length;
    result.push(next);
    for (const ak of artists) lastSeenIdx.set(ak, idx);
  }
  for (const next of deferredRemaining) {
    if (result.length >= limit) break;
    result.push(next);
  }

  // Enforce per-artist caps (2 regular, 4 seed artists) + audio/video variant dedup on the generated batch.
  const guardedTracks = filterRadioBatchForQueue({
    candidates: result.slice(0, limit).map((t) => ({
      ...t,
      isAutoplay: true,
      audioUrl: isPreviewAudioUrl(t.audioUrl) ? '' : t.audioUrl,
    })),
    seedTrack,
    currentTrack: seedTrack,
    queuedTracks: [],
    recentTracks: [],
    limit,
  });

  return {
    tracks: guardedTracks,
    seedCohort,
    seedMood,
  };
}
