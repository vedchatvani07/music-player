import { Track } from '../../store/usePlayerStore';
import { getPrimaryArtistKey } from '../trackDeduplication';
import {
  classifyRadioCohort,
  classifyRadioMood,
  isHardAllowedRadioCohort,
  moodMatchScore,
  RadioCohort,
  RadioMoodBucket,
} from './radioCohort';

export type TempoShift = 'neutral' | 'slower' | 'faster';

export interface VibeSteeringDirective {
  rawPrompt: string;
  targetCohort: RadioCohort | 'keep_current';
  targetMood: RadioMoodBucket | 'acoustic_unplugged' | 'late_night' | null;
  eraHint: string | null;
  tempoShift: TempoShift;
  isAcousticUnplugged: boolean;
  isLateNight: boolean;
  keywords: string[];
  artistHints: string[];
}

export const VIBE_STEERING_QUICK_SUGGESTIONS = [
  'Slower & acoustic',
  'More upbeat party',
  '2010s classics',
  'Late night chill',
] as const;

const GENRE_KEYWORDS = [
  'r&b',
  'hip hop',
  'hip-hop',
  'rap',
  'pop',
  'rock',
  'indie',
  'sufi',
  'ghazal',
  'qawwali',
  'jazz',
  'soul',
  'electronic',
  'synth',
  'house',
  'folk',
  'country',
  'metal',
  'drill',
  'trap',
  'gym',
  'workout',
  'drive',
  'rain',
  'lofi',
  'lo-fi',
  'acoustic',
  'unplugged',
  'piano',
];

const KNOWN_ARTISTS = [
  'karan aujla',
  'diljit dosanjh',
  'ap dhillon',
  'shubh',
  'sidhu moose wala',
  'arijit singh',
  'pritam',
  'atif aslam',
  'anuv jain',
  'the weeknd',
  'drake',
  'eminem',
  'kendrick lamar',
  'frank ocean',
  'sza',
  'coldplay',
  'taylor swift',
  'badshah',
  'shreya ghoshal',
  'kk',
  'sonu nigam',
  'talwiinder',
];

const STOP_ARTIST_PHRASES = new Set([
  'upbeat',
  'party',
  'acoustic',
  'unplugged',
  'chill',
  'sad',
  'romantic',
  'slower',
  'slow',
  'faster',
  'fast',
  'hype',
  'gym',
  'late night',
  'punjabi',
  'bollywood',
  'hindi',
  'english',
  'classic',
  'classics',
  'energy',
]);

/**
 * Fast on-device natural-language parser for Desktop Queue / Radio Vibe Steering.
 */
export function parseVibeSteeringPrompt(prompt: string): VibeSteeringDirective {
  const trimmed = (prompt || '').trim();
  if (!trimmed) {
    return {
      rawPrompt: '',
      targetCohort: 'keep_current',
      targetMood: null,
      eraHint: null,
      tempoShift: 'neutral',
      isAcousticUnplugged: false,
      isLateNight: false,
      keywords: [],
      artistHints: [],
    };
  }

  const lower = trimmed.toLowerCase();

  let targetCohort: RadioCohort | 'keep_current' = 'keep_current';
  if (/\b(punjabi|bhangra|pollywood)\b/.test(lower)) {
    targetCohort = 'punjabi';
  } else if (/\b(hindi|bollywood|desi|hindustani|indian)\b/.test(lower)) {
    targetCohort = 'hindi_bollywood';
  } else if (/\b(tamil|telugu|kollywood|tollywood|malayalam|kannada|marathi|gujarati|bengali)\b/.test(lower)) {
    targetCohort = 'regional_indian';
  } else if (/\b(english|western|american|british|us|uk)\b/.test(lower)) {
    targetCohort = 'english_western';
  } else if (/\b(k[\s-]?pop|korean|j[\s-]?pop|anime|japanese)\b/.test(lower)) {
    targetCohort = 'kpop';
  } else if (/\b(latin|spanish|reggaeton|salsa|urbano)\b/.test(lower)) {
    targetCohort = 'latin';
  } else if (/\b(instrumental|orchestral|classical|piano\s+only|ambient)\b/.test(lower)) {
    targetCohort = 'instrumental';
  }

  let eraHint: string | null = null;
  if (/\b(?:19)?80s\b/.test(lower)) eraHint = '80s';
  else if (/\b(?:19)?90s\b/.test(lower)) eraHint = '90s';
  else if (/\b(?:2000s|00s|early\s+2000s)\b/.test(lower)) eraHint = '2000s';
  else if (/\b(?:2010s|10s)\b/.test(lower)) eraHint = '2010s';
  else if (/\b(?:2020s|20s|modern|new|latest|fresh)\b/.test(lower)) {
    eraHint = /\b2020s\b/.test(lower) ? '2020s' : 'latest';
  } else if (/\b(classics?|old\s+school|retro|evergreen|golden|throwback)\b/.test(lower)) {
    eraHint = 'classic';
  }

  let tempoShift: TempoShift = 'neutral';
  if (/\b(slower|slow|down[\s-]?tempo|mellow|calm|soft|gentle|softer|laid[\s-]?back)\b/.test(lower)) {
    tempoShift = 'slower';
  } else if (/\b(faster|fast|upbeat|energetic|high[\s-]?energy|pump|tempo\s+up|harder)\b/.test(lower)) {
    tempoShift = 'faster';
  }

  const isAcousticUnplugged = /\b(acoustic|unplugged|stripped|intimate|guitar)\b/.test(lower);
  const isLateNight = /\b(late\s*night|midnight|after\s*hours|night\s*drive|2\s*am|3\s*am)\b/.test(lower);

  let targetMood: VibeSteeringDirective['targetMood'] = null;
  if (/\b(phonk|aggressive|rage|beast\s*mode|heavy)\b/.test(lower)) {
    targetMood = 'aggressive_phonk';
    if (tempoShift === 'neutral') tempoShift = 'faster';
  } else if (/\b(party|club|dance|banger|hype|gym|workout|turnt|festive)\b/.test(lower)) {
    targetMood = 'party_hype';
    if (tempoShift === 'neutral') tempoShift = 'faster';
  } else if (/\b(sad|heartbreak|emotional|cry|breakup|melancholy|lonely|hurt|pain)\b/.test(lower)) {
    targetMood = 'sad_emotional';
    if (tempoShift === 'neutral') tempoShift = 'slower';
  } else if (/\b(romantic|love|date|crush|ishq|pyar)\b/.test(lower)) {
    targetMood = 'romantic';
  } else if (isAcousticUnplugged) {
    targetMood = 'acoustic_unplugged';
  } else if (isLateNight) {
    targetMood = 'late_night';
  } else if (/\b(chill|pleasant|peaceful|relax|study|focus|breeze|lofi|lo-fi|vibe|smooth)\b/.test(lower)) {
    targetMood = 'chill_pleasant';
  }

  const keywords: string[] = [];
  for (const kw of GENRE_KEYWORDS) {
    const escaped = kw.replace(/[.*+?^${}()|[\]\\]/g, '\\$&');
    if (new RegExp(`\\b${escaped}\\b`, 'i').test(lower) && !keywords.includes(kw)) {
      keywords.push(kw);
    }
  }

  const artistHints: string[] = [];
  for (const known of KNOWN_ARTISTS) {
    if (lower.includes(known) && !artistHints.includes(known)) {
      artistHints.push(known);
    }
  }
  const artistRegex =
    /\b(?:like|similar to|artists? like|by|more)\s+([a-zA-Z0-9][a-zA-Z0-9\s&.\-]{1,28}?)(?=\s+(?:but|and|with|vibe|style|songs?|music|only|in|from|more|less|$)|$)/gi;
  for (const match of trimmed.matchAll(artistRegex)) {
    const cand = (match[1] || '').trim();
    if (!cand) continue;
    const cLower = cand.toLowerCase();
    if (STOP_ARTIST_PHRASES.has(cLower)) continue;
    if (!artistHints.some((a) => a.toLowerCase() === cLower)) {
      artistHints.push(cand);
    }
  }

  return {
    rawPrompt: trimmed,
    targetCohort,
    targetMood,
    eraHint,
    tempoShift,
    isAcousticUnplugged,
    isLateNight,
    keywords,
    artistHints,
  };
}

export function formatVibeSteeringPill(
  directive: VibeSteeringDirective,
  fallbackCohort?: RadioCohort
): string {
  const cohortMap: Record<RadioCohort, string> = {
    punjabi: 'Punjabi',
    hindi_bollywood: 'Bollywood',
    regional_indian: 'Regional',
    english_western: 'English',
    kpop: 'K-Pop',
    latin: 'Latin',
    instrumental: 'Instrumental',
  };
  const parts: string[] = [];
  const cohort =
    directive.targetCohort !== 'keep_current' ? directive.targetCohort : fallbackCohort;
  if (cohort) parts.push(cohortMap[cohort]);
  if (directive.eraHint) {
    parts.push(
      directive.eraHint === 'classic'
        ? 'Classics'
        : directive.eraHint === 'latest'
        ? 'Latest'
        : directive.eraHint
    );
  }
  if (directive.tempoShift === 'slower') parts.push('Slower');
  else if (directive.tempoShift === 'faster') parts.push('Upbeat');
  if (directive.isAcousticUnplugged) parts.push('Acoustic');
  else if (directive.isLateNight) parts.push('Late Night');
  else if (directive.targetMood) {
    const moodMap: Record<string, string> = {
      party_hype: 'Party',
      sad_emotional: 'Sad',
      chill_pleasant: 'Chill',
      romantic: 'Romantic',
      aggressive_phonk: 'Phonk / Gym',
    };
    if (moodMap[directive.targetMood]) parts.push(moodMap[directive.targetMood]);
  }
  return parts.length > 0 ? parts.join(' · ') : directive.rawPrompt;
}

export function resolveEffectiveMoodFromDirective(
  directive: VibeSteeringDirective,
  seedMood: RadioMoodBucket
): RadioMoodBucket {
  if (
    directive.targetMood &&
    directive.targetMood !== 'acoustic_unplugged' &&
    directive.targetMood !== 'late_night'
  ) {
    return directive.targetMood;
  }
  if (directive.isAcousticUnplugged || directive.isLateNight || directive.tempoShift === 'slower') {
    return 'chill_pleasant';
  }
  if (directive.tempoShift === 'faster') {
    return 'party_hype';
  }
  return seedMood;
}

export function buildVibeSteeringQueries(
  seedTrack: Track,
  directive: VibeSteeringDirective,
  effectiveCohort: RadioCohort
): string[] {
  const cohortWordMap: Record<RadioCohort, string> = {
    punjabi: 'punjabi',
    hindi_bollywood: 'hindi bollywood',
    regional_indian: seedTrack.language?.trim() || 'indian',
    english_western: 'english pop r&b',
    kpop: 'kpop',
    latin: 'latin urbano',
    instrumental: 'instrumental ambient',
  };
  const cohortWord = cohortWordMap[effectiveCohort] || 'music';
  const descriptors: string[] = [];
  if (directive.eraHint) descriptors.push(directive.eraHint);
  if (directive.isAcousticUnplugged) descriptors.push('acoustic unplugged');
  if (directive.isLateNight) descriptors.push('late night chill');
  if (directive.tempoShift === 'slower' && !directive.isAcousticUnplugged) descriptors.push('slow chill');
  if (directive.tempoShift === 'faster') descriptors.push('upbeat party');
  for (const kw of directive.keywords) {
    if (!['acoustic', 'unplugged', 'late night', 'chill'].includes(kw)) {
      descriptors.push(kw);
    }
  }
  if (descriptors.length === 0 && directive.targetMood) {
    descriptors.push(directive.targetMood.replace(/_/g, ' '));
  }

  const desc = descriptors.slice(0, 3).join(' ').trim();
  const seedArtist = getPrimaryArtistKey(seedTrack.artist);
  const queries: string[] = [
    ...directive.artistHints.slice(0, 2).map((a) => `${a} ${desc || cohortWord}`.trim()),
    ...(seedArtist && (directive.targetCohort === 'keep_current' || directive.targetCohort === classifyRadioCohort(seedTrack))
      ? [`${seedTrack.artist.split(/[,&]/)[0]?.trim()} ${desc || cohortWord} songs`.trim()]
      : []),
    `${cohortWord} ${desc || 'hits'} songs`.trim(),
    ...(desc ? [`${cohortWord} ${desc} mix`.trim()] : []),
  ];

  const out: string[] = [];
  const seen = new Set<string>();
  for (const q of queries) {
    const clean = q.replace(/\s+/g, ' ').trim();
    if (clean && !seen.has(clean.toLowerCase())) {
      seen.add(clean.toLowerCase());
      out.push(clean);
    }
  }
  return out.slice(0, 3);
}

export function scoreTrackAgainstDirective(
  track: Track,
  directive: VibeSteeringDirective,
  effectiveCohort: RadioCohort,
  contextPool: Track[] = []
): number {
  const candCohort = classifyRadioCohort(track, contextPool);
  if (!isHardAllowedRadioCohort(effectiveCohort, candCohort)) return -2;

  let score = candCohort === effectiveCohort ? 0.6 : 0.25;
  const hay = `${track.title || ''} ${track.artist || ''} ${(track as any).album || ''}`.toLowerCase();
  const effectiveMood = resolveEffectiveMoodFromDirective(directive, 'chill_pleasant');
  const candMood = classifyRadioMood(track, contextPool);
  const mScore = moodMatchScore(effectiveMood, candMood);
  score += mScore > 0 ? mScore * 0.7 : -0.65;

  if (
    directive.isAcousticUnplugged &&
    /\b(acoustic|unplugged|stripped|piano)\b/.test(hay)
  ) {
    score += 0.75;
  }
  if (directive.isLateNight && /\b(night|midnight|drive|chill|slow)\b/.test(hay)) {
    score += 0.55;
  }
  for (const kw of directive.keywords) {
    if (hay.includes(kw.toLowerCase())) score += 0.35;
  }
  for (const ah of directive.artistHints) {
    if ((track.artist || '').toLowerCase().includes(ah.toLowerCase())) score += 0.85;
  }
  return score;
}
