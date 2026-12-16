import { getTrackArt, getTrackId, Track } from '../../store/usePlayerStore';
import { isCleanRadioTrack, isRecommendedTrackEligible } from '../recommendationFilter';
import { deduplicateTracks, getPrimaryArtistKey, normalizeTrackTitle } from '../trackDeduplication';
import { classifyRadioCohort, classifyRadioMood, isHardAllowedRadioCohort } from './radioCohort';
import { moodMatchScore } from './radioCohort';
import { isTrackNotInterested, loadTasteProfile, type TasteProfile } from './tasteStore';
import { rankRecommendations } from './ranker';
import type { MoodDial } from './vibeVector';

export interface DesktopHomeMix {
  id: string;
  title: string;
  subtitle: string;
  tracks: Track[];
  covers: string[];
  accentLabel?: string;
}

function formatMixArtistsSubtitle(tracks: Track[]): string {
  const seen = new Set<string>();
  const names: string[] = [];
  for (const t of tracks) {
    const first = (t.artist || '').split(/,|&|\bfeat\.?\b|\bft\.?\b/i)[0]?.trim();
    if (!first) continue;
    const norm = first.toLowerCase();
    if (!seen.has(norm)) {
      seen.add(norm);
      names.push(first);
      if (names.length >= 3) break;
    }
  }
  return names.length > 0 ? `${names.join(', ')} and more` : 'Tailored to your listening';
}

function extractCovers(tracks: Track[]): string[] {
  const covers: string[] = [];
  const seen = new Set<string>();
  for (const t of tracks) {
    const art = getTrackArt(t);
    if (art && !seen.has(art)) {
      seen.add(art);
      covers.push(art);
      if (covers.length >= 4) break;
    }
  }
  return covers;
}

/**
 * Generates up to 4 multi-track Daily Mix playlists (each cohort+vibe coherent,
 * ~60% familiar + ~40% fresh discovery) matching MELO Mobile's Home Mix engine.
 */
export function buildDesktopDailyMixes(params: {
  comfortPool: Track[];
  discoveryPool: Track[];
  seedArtists: string[];
  profile: TasteProfile;
  mood?: MoodDial;
  maxMixes?: number;
}): DesktopHomeMix[] {
  const { comfortPool, discoveryPool, seedArtists, profile, mood = 'balanced', maxMixes = 4 } = params;

  const cleanComfort = deduplicateTracks(comfortPool).filter(
    (t) => isRecommendedTrackEligible(t) && !isTrackNotInterested(t, profile)
  );
  const cleanDiscovery = deduplicateTracks(discoveryPool).filter(
    (t) => isCleanRadioTrack(t) && !isTrackNotInterested(t, profile)
  );
  const combinedPool = deduplicateTracks([...cleanComfort, ...cleanDiscovery], 120);
  if (combinedPool.length < 4) return [];

  const comfortKeys = new Set(cleanComfort.map((t) => `${normalizeTrackTitle(t.title)}|${getPrimaryArtistKey(t.artist)}`));

  const rankedPool = rankRecommendations(combinedPool, {
    profile,
    mood,
    limit: 90,
    exploreRatio: 0.35,
  });
  const workingPool = rankedPool.length >= 4 ? rankedPool : combinedPool;

  // Build unique anchor artists ordered by seeds -> history/favorites frequency
  const anchors: string[] = [];
  const seenAnchor = new Set<string>();
  for (const a of seedArtists) {
    const clean = (a || '').trim();
    const k = getPrimaryArtistKey(clean);
    if (clean && k && !seenAnchor.has(k)) {
      seenAnchor.add(k);
      anchors.push(clean);
    }
  }
  for (const t of workingPool) {
    const first = (t.artist || '').split(/,|&|\bfeat\.?\b|\bft\.?\b/i)[0]?.trim();
    const k = getPrimaryArtistKey(first);
    if (first && k && !seenAnchor.has(k)) {
      seenAnchor.add(k);
      anchors.push(first);
    }
    if (anchors.length >= 8) break;
  }

  const mixCount = Math.min(maxMixes, Math.max(2, Math.min(4, Math.ceil(workingPool.length / 8))));
  const targetPerMix = 16;
  const mixes: DesktopHomeMix[] = [];

  for (let i = 0; i < mixCount; i += 1) {
    const primaryAnchor = i < anchors.length ? anchors[i] : undefined;
    const secondaryAnchor = i + mixCount < anchors.length ? anchors[i + mixCount] : undefined;
    const primaryKey = getPrimaryArtistKey(primaryAnchor);
    const secondaryKey = getPrimaryArtistKey(secondaryAnchor);

    // Anchor track determines cultural cohort & mood lock so a Daily Mix never mixes conflicting vibes
    const anchorSample =
      workingPool.find((t) => {
        const ak = getPrimaryArtistKey(t.artist);
        return (primaryKey && ak === primaryKey) || (secondaryKey && ak === secondaryKey);
      }) || workingPool[(i * Math.max(1, Math.floor(workingPool.length / mixCount))) % workingPool.length];

    const mixCohort = classifyRadioCohort(anchorSample, workingPool);
    const mixMood = classifyRadioMood(anchorSample, workingPool);

    const familiar: Track[] = [];
    const fresh: Track[] = [];
    const coherentRest: Track[] = [];
    const n = workingPool.length;
    const shift = n > 0 ? (i * Math.max(1, Math.floor(n / mixCount))) % n : 0;

    for (let step = 0; step < n; step += 1) {
      const t = workingPool[(shift + step) % n];
      const candCohort = classifyRadioCohort(t, workingPool);
      if (!isHardAllowedRadioCohort(mixCohort, candCohort)) continue;

      const ak = getPrimaryArtistKey(t.artist);
      const isAnchor = Boolean((primaryKey && ak === primaryKey) || (secondaryKey && ak === secondaryKey));
      const isFam = comfortKeys.has(`${normalizeTrackTitle(t.title)}|${ak}`);

      if (isAnchor && isFam) familiar.push(t);
      else if (isAnchor && !isFam) fresh.push(t);
      else if (moodMatchScore(mixMood, classifyRadioMood(t, workingPool)) > 0) coherentRest.push(t);
    }

    const mixTracks: Track[] = [];
    const usedIds = new Set<string>();
    const addTrack = (t: Track) => {
      const id = getTrackId(t);
      const normKey = `${normalizeTrackTitle(t.title)}|${getPrimaryArtistKey(t.artist)}`;
      if (!id || usedIds.has(id) || usedIds.has(normKey)) return;
      usedIds.add(id);
      usedIds.add(normKey);
      mixTracks.push(t);
    };

    const pattern = [true, true, false, true, false];
    let fIdx = 0;
    let dIdx = 0;
    let patIdx = 0;
    while (mixTracks.length < targetPerMix && (fIdx < familiar.length || dIdx < fresh.length)) {
      const wantFam = pattern[patIdx++ % pattern.length];
      if (wantFam && fIdx < familiar.length) addTrack(familiar[fIdx++]);
      else if (!wantFam && dIdx < fresh.length) addTrack(fresh[dIdx++]);
      else if (fIdx < familiar.length) addTrack(familiar[fIdx++]);
      else if (dIdx < fresh.length) addTrack(fresh[dIdx++]);
    }

    for (const t of coherentRest) {
      if (mixTracks.length >= targetPerMix) break;
      addTrack(t);
    }

    for (let step = 0; mixTracks.length < Math.min(8, targetPerMix) && step < n; step += 1) {
      const t = workingPool[(shift + step) % n];
      if (isHardAllowedRadioCohort(mixCohort, classifyRadioCohort(t, workingPool))) {
        addTrack(t);
      }
    }

    if (mixTracks.length < 3) continue;
    mixes.push({
      id: `daily-mix-${i + 1}`,
      title: `Daily Mix ${i + 1}`,
      subtitle: formatMixArtistsSubtitle(mixTracks),
      tracks: mixTracks,
      covers: extractCovers(mixTracks),
      accentLabel: primaryAnchor,
    });
  }

  return mixes;
}

/**
 * Generates Mood Mix cards (`Chill Mix`, `Party Mix`, `Energy Mix`, `Late Night Mix`)
 * ported directly from MELO Mobile's Home screen.
 */
export function buildDesktopMoodMixes(
  pool: Track[],
  profile: TasteProfile = loadTasteProfile()
): DesktopHomeMix[] {
  const clean = deduplicateTracks(pool).filter(
    (t) => isCleanRadioTrack(t) && !isTrackNotInterested(t, profile)
  );
  if (clean.length < 4) return [];

  const defs: Array<{ id: string; title: string; subtitle: string; match: (t: Track) => boolean }> = [
    {
      id: 'mood-party',
      title: 'Party Mix',
      subtitle: 'Upbeat bangers & high-tempo hits',
      match: (t) => {
        const m = classifyRadioMood(t, clean);
        return m === 'party_hype' || m === 'aggressive_phonk';
      },
    },
    {
      id: 'mood-chill',
      title: 'Chill Mix',
      subtitle: 'Laid-back cuts & smooth acoustics',
      match: (t) => {
        const m = classifyRadioMood(t, clean);
        return m === 'chill_pleasant' || m === 'romantic';
      },
    },
    {
      id: 'mood-sad',
      title: 'After-Hours Soul',
      subtitle: 'Heartfelt melodies & slow evenings',
      match: (t) => {
        const m = classifyRadioMood(t, clean);
        return m === 'sad_emotional' || m === 'romantic';
      },
    },
  ];

  const out: DesktopHomeMix[] = [];
  for (const def of defs) {
    const matched = clean.filter(def.match).slice(0, 16);
    if (matched.length < 3) continue;
    out.push({
      id: def.id,
      title: def.title,
      subtitle: def.subtitle,
      tracks: matched,
      covers: extractCovers(matched),
    });
  }
  return out;
}
