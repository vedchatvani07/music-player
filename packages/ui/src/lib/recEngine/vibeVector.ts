import type { SessionTrackSnapshot } from './tasteStore';

export type MoodDial = 'chill' | 'balanced' | 'hype';
export type VibeVector = [number, number, number, number, number, number, number, number];

export interface VibeTrackInput {
  id?: string;
  title?: string;
  artist?: string;
  album?: string;
  duration?: number;
  bpm?: number;
  genres?: string[];
}

const DEFAULT_NEUTRAL_BASE: VibeVector = [0.3, 0.3, 0.2, 0.1, 0.3, 0.15, 0.2, 0.15];
const SESSION_RECENCY_WEIGHTS = [0.4, 0.25, 0.15, 0.12, 0.08];
const SKIP_REPULSION_WINDOW_MS = 30 * 60 * 1000;

const VIBE_KEYWORDS: Array<{ index: number; regex: RegExp; weight: number }> = [
  {
    index: 0,
    regex:
      /\b(banger|club|bass|remix|drill|rap|trap|workout|gym|hype|rock|metal|phonk|hip\s*hop|electronic|edm|synthwave)\b/i,
    weight: 1.0,
  },
  {
    index: 1,
    regex:
      /\b(chill|lofi|lo-fi|ambient|sleep|calm|soft|slowed|reverb|night|midnight|r&b|rnb|soul)\b/i,
    weight: 1.0,
  },
  {
    index: 2,
    regex:
      /\b(unplugged|acoustic|piano|guitar|live|stripped|cover|session|indie|classical)\b/i,
    weight: 1.0,
  },
  {
    index: 3,
    regex:
      /\b(chalisa|bhajan|aarti|mantra|stotra|shiva|krishna|hanuman|devotional|kirtan)\b/i,
    weight: 1.0,
  },
  {
    index: 4,
    regex:
      /\b(party|dance|mashup|dj|bollywood|punjabi|bhangra|festival|disco|pop)\b/i,
    weight: 0.9,
  },
  {
    index: 5,
    regex: /\b(sad|heartbreak|alone|tears|dard|bewafa|broken|melancholy|cry)\b/i,
    weight: 0.9,
  },
  {
    index: 6,
    regex: /\b(instrumental|study|focus|beats|ost|soundtrack|score|synthwave)\b/i,
    weight: 0.9,
  },
  {
    index: 7,
    regex: /\b(90s|80s|classic|old|retro|evergreen|vintage|golden)\b/i,
    weight: 0.8,
  },
];

export function extractVibeVector(track: VibeTrackInput): VibeVector {
  const vec: VibeVector = [0.15, 0.15, 0.1, 0.05, 0.15, 0.1, 0.1, 0.1];
  const genresText = Array.isArray(track.genres) ? track.genres.join(' ') : '';
  const text = `${track.title || ''} ${track.album || ''} ${track.artist || ''} ${genresText}`;

  for (const rule of VIBE_KEYWORDS) {
    if (rule.regex.test(text)) {
      vec[rule.index] += rule.weight;
    }
  }

  // Real BPM enrichment from Deezer track metadata
  const bpm = Number(track.bpm);
  if (typeof track.bpm === 'number' && Number.isFinite(bpm) && bpm > 0) {
    if (bpm < 85) {
      vec[1] += 0.55; // chill
      vec[2] += 0.25; // acoustic
      vec[5] += 0.25; // sad / moody
    } else if (bpm >= 85 && bpm <= 115) {
      vec[6] += 0.3; // focus
      vec[1] += 0.2; // chill
    } else if (bpm > 122) {
      vec[0] += 0.6; // energy
      vec[4] += 0.4; // party
    }
  }

  // Longer tracks (>7m) lean slightly devotional/unplugged/focus; crisp 2.5–4m tracks lean slightly energetic
  const dur = Number(track.duration) || 0;
  if (dur > 420) {
    vec[1] += 0.25;
    vec[3] += 0.25;
  } else if (dur >= 140 && dur <= 240) {
    vec[0] += 0.2;
  }

  return normalizeVector(vec);
}

export function normalizeVector(v: VibeVector): VibeVector {
  const norm = Math.sqrt(v.reduce((sum, x) => sum + x * x, 0)) || 1;
  return v.map((x) => x / norm) as VibeVector;
}

export function cosineSimilarity(a: VibeVector, b: VibeVector): number {
  let dot = 0;
  for (let i = 0; i < a.length; i++) {
    dot += a[i] * b[i];
  }
  return dot; // Both inputs are unit-normalized
}

export function applyMoodDial(base: VibeVector, mood: MoodDial): VibeVector {
  if (mood === 'balanced') {
    return base;
  }
  const shifted = [...base] as VibeVector;
  if (mood === 'chill') {
    shifted[1] += 0.7; // chill
    shifted[2] += 0.4; // acoustic
    shifted[0] *= 0.4; // reduce hype
  } else if (mood === 'hype') {
    shifted[0] += 0.7; // energy
    shifted[4] += 0.5; // party
    shifted[1] *= 0.4; // reduce chill
  }
  return normalizeVector(shifted);
}

function isSameAnchor(a: VibeTrackInput, b: SessionTrackSnapshot): boolean {
  if (a.id && b.id && a.id === b.id) {
    return true;
  }
  const tA = (a.title || '').trim().toLowerCase();
  const tB = (b.title || '').trim().toLowerCase();
  const arA = (a.artist || '').trim().toLowerCase();
  const arB = (b.artist || '').trim().toLowerCase();
  return Boolean(tA && tA === tB && arA && arA === arB);
}

/**
 * Computes a rolling session vibe vector from the last 5 completed/non-skipped
 * session tracks (recency weights [0.40, 0.25, 0.15, 0.12, 0.08]), optionally
 * anchored by `anchorTrack`, and repulsed away from recent skipped tracks.
 */
export function computeRollingSessionVibe(
  sessionHistory: SessionTrackSnapshot[],
  anchorTrack?: VibeTrackInput | null,
  now = Date.now()
): VibeVector {
  const history = Array.isArray(sessionHistory) ? sessionHistory : [];
  const completedRecent = history.filter((item) => !item.skipped);
  const recentSkips = history
    .filter((item) => item.skipped && now - (item.timestamp || 0) <= SKIP_REPULSION_WINDOW_MS)
    .slice(0, 3);

  const sequence: VibeTrackInput[] = [...completedRecent];
  if (anchorTrack && (anchorTrack.title || anchorTrack.artist)) {
    const alreadyFirst = completedRecent.length > 0 && isSameAnchor(anchorTrack, completedRecent[0]);
    if (!alreadyFirst) {
      sequence.unshift(anchorTrack);
    }
  }

  const topFive = sequence.slice(0, 5);
  if (topFive.length === 0 && recentSkips.length === 0) {
    return normalizeVector([...DEFAULT_NEUTRAL_BASE] as VibeVector);
  }

  let accum: VibeVector;
  if (topFive.length === 0) {
    accum = normalizeVector([...DEFAULT_NEUTRAL_BASE] as VibeVector);
  } else {
    accum = [0, 0, 0, 0, 0, 0, 0, 0];
    let weightSum = 0;
    for (let i = 0; i < topFive.length; i++) {
      const weight = SESSION_RECENCY_WEIGHTS[i] ?? 0.08;
      const vec = extractVibeVector(topFive[i]);
      for (let d = 0; d < 8; d++) {
        accum[d] += vec[d] * weight;
      }
      weightSum += weight;
    }
    if (weightSum > 0) {
      accum = accum.map((val) => val / weightSum) as VibeVector;
    }
  }

  for (const skipped of recentSkips) {
    const skipVec = extractVibeVector(skipped);
    for (let d = 0; d < 8; d++) {
      accum[d] -= 0.2 * skipVec[d];
    }
  }

  for (let d = 0; d < 8; d++) {
    if (accum[d] < 0.02) {
      accum[d] = 0.02;
    }
  }

  return normalizeVector(accum);
}
