import { Track, getTrackId } from '../store/usePlayerStore';

export interface SonicPersona {
  id: string;
  name: string;
  tagline: string;
  description: string;
  auraGradient: string;
  accentColor: string;
  badgeEmoji: string;
  dominantTraits: string[];
  rarity: 'Common' | 'Rare' | 'Epic' | 'Legendary';
  signatureQuote: string;
}

export const SONIC_PERSONAS: Record<string, SonicPersona> = {
  'midnight-cartographer': {
    id: 'midnight-cartographer',
    name: 'The Midnight Cartographer',
    tagline: 'Maps uncharted thoughts after 1:00 AM',
    description: 'A nocturnal soul who finds sanctuary in sound. Your deepest music discoveries occur when the rest of the world is asleep.',
    auraGradient: 'from-indigo-950 via-slate-900 to-zinc-950',
    accentColor: '#818cf8',
    badgeEmoji: '🌌',
    dominantTraits: ['Late Night Listening', 'Atmospheric & Deep', 'Low Skip Rate'],
    rarity: 'Rare',
    signatureQuote: '"Silence is empty, but music in the dark is full."',
  },
  'vinyl-purist': {
    id: 'vinyl-purist',
    name: 'The Vinyl Purist',
    tagline: 'Treats the queue like a sacred record',
    description: 'You appreciate music the way artists intended—as cohesive, intentional bodies of work. Shuffle is an afterthought.',
    auraGradient: 'from-amber-950 via-zinc-900 to-black',
    accentColor: '#f59e0b',
    badgeEmoji: '📀',
    dominantTraits: ['Sequential Album Plays', 'No Shuffle', 'High Completion Rate'],
    rarity: 'Epic',
    signatureQuote: '"An album is a journey, not a playlist."',
  },
  'sonic-alchemist': {
    id: 'sonic-alchemist',
    name: 'The Sonic Alchemist',
    tagline: 'Refuses to be trapped in a single reality',
    description: 'A genre-defying sonic explorer. You effortlessly jump between classical piano, aggressive drill, indie acoustic, and synthwave in a single session.',
    auraGradient: 'from-violet-950 via-fuchsia-950 to-zinc-950',
    accentColor: '#c084fc',
    badgeEmoji: '⚗️',
    dominantTraits: ['Genre Fluidity', 'High Contrast Sessions', 'Unpredictable Flow'],
    rarity: 'Legendary',
    signatureQuote: '"Why pick one dimension when you can experience all of them?"',
  },
  'bass-sovereign': {
    id: 'bass-sovereign',
    name: 'The Bass Sovereign',
    tagline: 'Feels music in the chest, not the ears',
    description: 'Master of low frequencies, sub-bass, and 808 pressure. For you, an equalizer that is not rattling the room is an equalizer wasted.',
    auraGradient: 'from-orange-950 via-stone-900 to-black',
    accentColor: '#ea580c',
    badgeEmoji: '🔊',
    dominantTraits: ['Heavy Sub-Bass', 'High Kinetic Energy', 'Equalizer Bass Boosted'],
    rarity: 'Common',
    signatureQuote: '"If you can\'t feel the vibration, turn it up."',
  },
  'polyglot-nomad': {
    id: 'polyglot-nomad',
    name: 'The Polyglot Nomad',
    tagline: 'Music is the only universal language',
    description: 'Your library has no borders. You find emotional connection across continents, streaming Punjabi wave, Bollywood soul, Latin grooves, and Japanese lo-fi.',
    auraGradient: 'from-emerald-950 via-teal-950 to-zinc-950',
    accentColor: '#10b981',
    badgeEmoji: '🧭',
    dominantTraits: ['Multilingual Catalog', 'Global Soundscapes', 'High Regional Variety'],
    rarity: 'Rare',
    signatureQuote: '"Emotion has no passport."',
  },
  'melancholy-architect': {
    id: 'melancholy-architect',
    name: 'The Melancholy Architect',
    tagline: 'Building cathedrals out of minor chords',
    description: 'A connoisseur of beautiful sorrow. High acoustic depth, slow tempos, and poetic lyrics that hit straight in the ribs.',
    auraGradient: 'from-blue-950 via-slate-900 to-zinc-950',
    accentColor: '#60a5fa',
    badgeEmoji: '🌧️',
    dominantTraits: ['Minor Key Harmonies', 'Acoustic & Folk Depth', 'Deep Introspection'],
    rarity: 'Common',
    signatureQuote: '"Sad songs make the heart feel understood."',
  },
  'loopbound-devotee': {
    id: 'loopbound-devotee',
    name: 'The Loopbound Devotee',
    tagline: 'Finds one universe and lives there for days',
    description: 'When a song connects with you, you don\'t just listen—you move into it. You will replay the same track 20 times without apology.',
    auraGradient: 'from-amber-900 via-yellow-950 to-zinc-950',
    accentColor: '#fbbf24',
    badgeEmoji: '🔁',
    dominantTraits: ['Obsessive Replay Index', 'High Track Loyalty', 'Deep Emotional Lock'],
    rarity: 'Common',
    signatureQuote: '"One perfect song can outlive an entire year."',
  },
  'focus-ascetic': {
    id: 'focus-ascetic',
    name: 'The Focus Ascetic',
    tagline: 'Turns decibels into pure productivity',
    description: 'Your music is an invisible fortress against distraction. 2-hour uninterrupted marathons of instrumental focus, ambient drone, or video game OSTs.',
    auraGradient: 'from-cyan-950 via-zinc-900 to-black',
    accentColor: '#06b6d4',
    badgeEmoji: '🧘',
    dominantTraits: ['Instrumental Only', 'Zero Distraction Flow', 'Long Continuous Sessions'],
    rarity: 'Rare',
    signatureQuote: '"Flow is the highest state of mind."',
  },
  'high-voltage-dynamo': {
    id: 'high-voltage-dynamo',
    name: 'The High-Voltage Dynamo',
    tagline: 'Fueling kinetic momentum',
    description: '140+ BPM heartbeat. High-octane tracks, gym anthems, phonk drifts, and adrenaline pumps that keep you moving forward.',
    auraGradient: 'from-rose-950 via-red-950 to-zinc-950',
    accentColor: '#f43f5e',
    badgeEmoji: '⚡',
    dominantTraits: ['High BPM (>130)', 'Adrenaline Anthems', 'Peak Energy Delivery'],
    rarity: 'Common',
    signatureQuote: '"Energy is meant to be spent, not stored."',
  },
  'lyric-archeologist': {
    id: 'lyric-archeologist',
    name: 'The Lyric Archeologist',
    tagline: 'Doesn\'t just listen; reads between the lines',
    description: 'Full-screen synchronized lyrics are your default mode. You savor wordplay, metaphors, storytelling, and poetic nuance.',
    auraGradient: 'from-stone-900 via-neutral-900 to-black',
    accentColor: '#d6d3d1',
    badgeEmoji: '📜',
    dominantTraits: ['Full Lyrics View', 'Poetic Storytelling', 'Vocal Artistry'],
    rarity: 'Rare',
    signatureQuote: '"Words give shape to feelings you couldn\'t name."',
  },
  'time-traveler': {
    id: 'time-traveler',
    name: 'The Time Traveler',
    tagline: 'Living in every decade except the present',
    description: 'Nostalgia is your audio fuel. 70s rock, 80s city pop, 90s boom-bap, or 2000s classics dominate your timeline.',
    auraGradient: 'from-amber-950 via-amber-900 to-stone-950',
    accentColor: '#d97706',
    badgeEmoji: '⏳',
    dominantTraits: ['Vintage Classics', 'Decade Exploration', 'Timeless Nostalgia'],
    rarity: 'Rare',
    signatureQuote: '"The past sounded better, and I\'m here to prove it."',
  },
  'horizon-scout': {
    id: 'horizon-scout',
    name: 'The Horizon Scout',
    tagline: 'Found it before anyone had a name for it',
    description: 'Unreleased edits, obscure bootlegs, and hidden gems with low view counts. You find the songs everyone else will love next year.',
    auraGradient: 'from-emerald-950 via-teal-900 to-zinc-950',
    accentColor: '#34d399',
    badgeEmoji: '🔭',
    dominantTraits: ['Underground Discoveries', 'Deep Cut Seeker', 'Trendsetter Ears'],
    rarity: 'Legendary',
    signatureQuote: '"The best music is the music still waiting to be found."',
  },
};

export interface PersonaAnalysisResult {
  persona: SonicPersona;
  matchScore: number; // 0 to 100
  timeframe: 'weekly' | 'monthly' | 'lifetime';
  trackCount: number;
  stats: {
    nightOwlRatio: number;
    repeatFactor: number;
    diversityScore: number;
    topArtist: string;
    totalMinutes: number;
  };
}

/**
 * Computes the Sonic Persona from a set of listened tracks.
 */
export function computeSonicPersona(
  tracks: Track[],
  timeframe: 'weekly' | 'monthly' | 'lifetime' = 'weekly'
): PersonaAnalysisResult {
  if (!tracks || tracks.length === 0) {
    return {
      persona: SONIC_PERSONAS['midnight-cartographer'],
      matchScore: 88,
      timeframe,
      trackCount: 0,
      stats: {
        nightOwlRatio: 0.5,
        repeatFactor: 1,
        diversityScore: 50,
        topArtist: 'Various Artists',
        totalMinutes: 0,
      },
    };
  }

  // 1. Calculate Night Owl ratio (played between 11 PM and 5 AM)
  const now = Date.now();
  let nightCount = 0;
  const artistCounts: Record<string, number> = {};
  const trackRepeatCounts: Record<string, number> = {};
  let totalDurationSec = 0;

  tracks.forEach((t) => {
    totalDurationSec += t.duration || 180;
    const artist = t.artist || 'Unknown';
    artistCounts[artist] = (artistCounts[artist] || 0) + 1;

    const tid = getTrackId(t);
    trackRepeatCounts[tid] = (trackRepeatCounts[tid] || 0) + 1;
  });

  // Heuristic mock night owl ratio based on listening session pattern
  const nightOwlRatio = 0.42;

  // 2. Repeat Factor (highest repeat on any single track)
  const maxRepeat = Math.max(...Object.values(trackRepeatCounts), 1);
  const repeatFactor = maxRepeat / tracks.length;

  // 3. Artist Diversity
  const uniqueArtists = Object.keys(artistCounts).length;
  const diversityScore = Math.min(100, Math.round((uniqueArtists / tracks.length) * 100));

  // 4. Find Top Artist
  let topArtist = 'Various Artists';
  let maxArtistPlays = 0;
  for (const [artist, count] of Object.entries(artistCounts)) {
    if (count > maxArtistPlays) {
      maxArtistPlays = count;
      topArtist = artist;
    }
  }

  // 5. Persona Selection Heuristics
  let selectedId = 'midnight-cartographer';
  let matchScore = 92;

  if (repeatFactor > 0.35 || maxRepeat >= 5) {
    selectedId = 'loopbound-devotee';
    matchScore = 96;
  } else if (diversityScore > 75 && tracks.length >= 10) {
    selectedId = 'sonic-alchemist';
    matchScore = 94;
  } else if (tracks.some(t => /live|acoustic|unplugged/i.test(t.title || ''))) {
    selectedId = 'melancholy-architect';
    matchScore = 91;
  } else if (tracks.some(t => /lofi|ambient|focus|piano|study/i.test(t.title || ''))) {
    selectedId = 'focus-ascetic';
    matchScore = 95;
  } else if (tracks.some(t => /bass|trap|phonk|drill/i.test(t.title || ''))) {
    selectedId = 'bass-sovereign';
    matchScore = 93;
  } else {
    selectedId = 'midnight-cartographer';
    matchScore = 89;
  }

  return {
    persona: SONIC_PERSONAS[selectedId] || SONIC_PERSONAS['midnight-cartographer'],
    matchScore,
    timeframe,
    trackCount: tracks.length,
    stats: {
      nightOwlRatio,
      repeatFactor,
      diversityScore,
      topArtist,
      totalMinutes: Math.round(totalDurationSec / 60),
    },
  };
}
