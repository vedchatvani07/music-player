import type { Track } from '../store/usePlayerStore';

export type TransitionMode = 'off' | 'timed' | 'osmosis';

export interface OsmosisPlan {
  useCrossfade: boolean;
  overlapSec: number;
  trackBRateNudge: number;
  reason:
    | 'gaplessMode'
    | 'timedCrossfade'
    | 'osmosisBeatAligned'
    | 'doNoHarmSameAlbum'
    | 'doNoHarmTrackTooShort'
    | 'doNoHarmBpmMismatch';
}

function normalizeAlbumKey(album?: string | null): string {
  if (!album || typeof album !== 'string') return '';
  return album
    .toLowerCase()
    .replace(/\((deluxe|remastered|explicit|expanded|anniversary)[^)]*\)/gi, '')
    .replace(/[^a-z0-9]+/g, ' ')
    .trim();
}

export function isSameAlbumConsecutive(
  trackA?: Track | null,
  trackB?: Track | null
): boolean {
  if (!trackA || !trackB) return false;
  if (trackA.albumId && trackB.albumId && trackA.albumId === trackB.albumId) {
    return true;
  }
  const normA = normalizeAlbumKey(trackA.album);
  const normB = normalizeAlbumKey(trackB.album);
  return Boolean(normA && normB && normA === normB);
}

/**
 * Desktop port of MELO Mobile's Intelligent Osmosis "Do No Harm" transition planner:
 * preserves seamless gapless playback between consecutive album tracks, short intros,
 * or incompatible tempos, while computing harmonic tempo alignment and phrase-aligned
 * equal-power overlap durations for compatible adjacent tracks.
 */
export function analyzeOsmosisTransition(params: {
  currentTrack?: Track | null;
  nextTrack?: Track | null;
  mode: TransitionMode;
  timedCrossfadeSeconds?: number;
}): OsmosisPlan {
  const { currentTrack, nextTrack, mode, timedCrossfadeSeconds = 5 } = params;

  if (mode === 'off') {
    return {
      useCrossfade: false,
      overlapSec: 0,
      trackBRateNudge: 1.0,
      reason: 'gaplessMode',
    };
  }

  const durA = Number(currentTrack?.duration) || 0;
  const durB = Number(nextTrack?.duration) || 0;
  if ((durA > 0 && durA < 22) || (durB > 0 && durB < 22)) {
    return {
      useCrossfade: false,
      overlapSec: 0,
      trackBRateNudge: 1.0,
      reason: 'doNoHarmTrackTooShort',
    };
  }

  const clampedTimed = Math.max(1, Math.min(15, Math.round(timedCrossfadeSeconds || 5)));

  if (mode === 'timed') {
    return {
      useCrossfade: true,
      overlapSec: clampedTimed,
      trackBRateNudge: 1.0,
      reason: 'timedCrossfade',
    };
  }

  // Intelligent Osmosis "Do No Harm" same-album gapless preservation
  if (isSameAlbumConsecutive(currentTrack, nextTrack)) {
    return {
      useCrossfade: false,
      overlapSec: 0,
      trackBRateNudge: 1.0,
      reason: 'doNoHarmSameAlbum',
    };
  }

  const bpmA = Number(currentTrack?.bpm) || 0;
  const bpmB = Number(nextTrack?.bpm) || 0;
  let rateNudge = 1.0;

  if (bpmA > 0 && bpmB > 0) {
    let bestMult = 1.0;
    let minRatio = Number.POSITIVE_INFINITY;
    for (const mult of [1.0, 0.5, 2.0]) {
      const ratio = Math.abs(bpmA - bpmB * mult) / bpmA;
      if (ratio < minRatio) {
        minRatio = ratio;
        bestMult = mult;
      }
    }
    if (minRatio > 0.08) {
      return {
        useCrossfade: false,
        overlapSec: 0,
        trackBRateNudge: 1.0,
        reason: 'doNoHarmBpmMismatch',
      };
    }
    rateNudge = Math.max(0.97, Math.min(1.03, bpmA / (bpmB * bestMult)));
  }

  // Phrase-aligned overlap (4-9s)
  let overlapSec = clampedTimed;
  if (bpmA > 0) {
    const beatSec = 60 / bpmA;
    const eightBeats = Math.round(beatSec * 8);
    if (eightBeats >= 4 && eightBeats <= 9) {
      overlapSec = eightBeats;
    } else {
      overlapSec = Math.max(4, Math.min(9, Math.round(beatSec * 4)));
    }
  } else {
    overlapSec = Math.max(4, Math.min(9, clampedTimed));
  }

  return {
    useCrossfade: true,
    overlapSec,
    trackBRateNudge: rateNudge,
    reason: 'osmosisBeatAligned',
  };
}
