import type { Track } from '../../store/usePlayerStore';

export type RadioCohort =
  | 'hindi_bollywood'
  | 'punjabi'
  | 'regional_indian'
  | 'english_western'
  | 'kpop'
  | 'latin'
  | 'instrumental';

export type RadioMoodBucket =
  | 'party_hype'
  | 'sad_emotional'
  | 'chill_pleasant'
  | 'romantic'
  | 'aggressive_phonk';

const DEVANAGARI_RE = /[\u0900-\u097F]/;
const GURMUKHI_RE = /[\u0A00-\u0A7F]/;
const REGIONAL_INDIAN_SCRIPT_RE = /[\u0980-\u09FF\u0A80-\u0DFF]/;
const HANGUL_RE = /[\uAC00-\uD7AF\u1100-\u11FF]/;

const PUNJABI_TOKENS = [
  'karan aujla',
  'diljit dosanjh',
  'ap dhillon',
  'sidhu moose wala',
  'shubh',
  'talwiinder',
  'prem dhillon',
  'navaan sandhu',
  'cheema y',
  'arjan dhillon',
  'parmish verma',
  'amrit maan',
  'nirvair pannu',
  'prophec',
  'the prophec',
  'jass manak',
  'harrdy sandhu',
  'guru randhawa',
  'b praak',
  'ammy virk',
  'gippy grewal',
  'satinder sartaaj',
  'garry sandhu',
  'mankirt aulakh',
  'jordan sandhu',
  'nimrat khaira',
  'sunanda sharma',
  'speed records',
  'white hill music',
  'geet mp3',
  'rehaan records',
  'brown munde',
  'excuses',
  'softly',
  'admirin',
  'wavy',
  'punjabi',
  'bhangra',
  'patiala',
  'jatt',
  'patola',
];

const HINDI_BOLLYWOOD_TOKENS = [
  'arijit singh',
  'pritam',
  'shreya ghoshal',
  'atif aslam',
  'king',
  'anuv jain',
  'prateek kuhad',
  'vishal-shekhar',
  'vishal dadlani',
  'shekhar ravjiani',
  'mohit chauhan',
  'sonu nigam',
  'kk',
  'darshan raval',
  'jubin nautiyal',
  'amit trivedi',
  'mithoon',
  'sachin-jigar',
  'salim-sulaiman',
  'armaan malik',
  'neha kakkar',
  'badshah',
  'honey singh',
  'yo yo honey singh',
  'raftaar',
  'divine',
  'kr$na',
  'seedhe maut',
  'tanishk bagchi',
  'qaran',
  'jasleen royal',
  'sachet tandon',
  'parampara',
  'kumar sanu',
  'udit narayan',
  'alka yagnik',
  'sunidhi chauhan',
  'shankar mahadevan',
  'raghav chaitanya',
  't-series',
  'desi melodies',
  'sony music india',
  'zee music',
  'yrf',
  'saregama',
  'tips official',
  'bollywood',
  'hindi',
  'tareefan',
  'veere di wedding',
  'kesariya',
  'tum hi ho',
  'channa mereya',
  'apna bana le',
  'raataan lambiyan',
  'ishq',
  'pyaar',
  'dilbar',
  'mohabbat',
  'aashiqui',
  'kabir singh',
  'brahmastra',
  'jawan',
  'pathaan',
];

const REGIONAL_INDIAN_TOKENS = [
  'anirudh',
  'a.r. rahman',
  'ar rahman',
  'ilaiyaraaja',
  'devi sri prasad',
  'thaman s',
  'sid sriram',
  'santhosh narayanan',
  'aditya gadhvi',
  'jigardan',
  'kinjal dave',
  'ajay-atul',
  'anupam roy',
  'vijay prakash',
  'k.s. chithra',
  'tamil',
  'telugu',
  'gujarati',
  'marathi',
  'bengali',
  'kannada',
  'malayalam',
  'bhojpuri',
  'garba',
  // Haryanvi / Bhojpuri / North-Indian regional artists, labels & Romanized tokens
  'masoom sharma',
  'raj mawar',
  'ruchika jangid',
  'narender bhagana',
  'swara verma',
  'renuka panwar',
  'sapna choudhary',
  'ajay hooda',
  'gulzaar chhaniwala',
  'amit saini rohtakiya',
  'sumit goswami',
  'kd desi rock',
  'dhanda nyoliwala',
  'pranjal dahiya',
  'raju punjabi',
  'masoom',
  'khesari lal',
  'pawan singh',
  'neelkamal singh',
  'shilpi raj',
  'haryanvi',
  'haryana',
  'jaat',
  'gujjar',
  'chambal',
  'barati',
  'bap to bap',
  'baap to baap',
  'badmoshi',
  'sonotek',
  'mor music',
  'ndj music',
  'white hill dhaakad',
  'nav haryanvi',
  'desi geet',
];

const ENGLISH_WESTERN_ARTIST_TOKENS = [
  'the weeknd',
  'coldplay',
  'ed sheeran',
  'travis scott',
  'drake',
  'taylor swift',
  'billie eilish',
  'dua lipa',
  'bruno mars',
  'post malone',
  'ariana grande',
  'kendrick lamar',
  'eminem',
  'justin bieber',
  'shawn mendes',
  '21 savage',
  'metro boomin',
  'daft punk',
  'justice',
  'gesaffelstein',
  'kavinsky',
  'm83',
  'fred again',
  'disclosure',
  'kaytranada',
  'tame impala',
  'chromeo',
  'empire of the sun',
  'the midnight',
  'chvrches',
  'caribou',
  'maroon 5',
  'linkin park',
  'imagine dragons',
  'sabrina carpenter',
  'sza',
  'frank ocean',
];

const KPOP_TOKENS = [
  'bts',
  'blackpink',
  'stray kids',
  'newjeans',
  'twice',
  'seventeen',
  'exo',
  'jung kook',
  'jungkook',
  'jimin',
  'jennie',
  'aespa',
  'itzy',
  'ive',
  'le sserafim',
  'k-pop',
  'kpop',
  'korean',
];

const LATIN_TOKENS = [
  'bad bunny',
  'shakira',
  'j balvin',
  'karol g',
  'maluma',
  'daddy yankee',
  'peso pluma',
  'rauw alejandro',
  'rosalia',
  'luis fonsi',
  'ozuna',
  'feid',
  'reggaeton',
  'bachata',
  'latin',
  'espanol',
  'spanish',
];

const INSTRUMENTAL_TOKENS = [
  'instrumental',
  'lofi beats',
  'piano solo',
  'acoustic guitar instrumental',
  'ambient study',
  'synthwave',
  'nocturne',
  'sonata',
  'orchestral score',
];

const PARTY_MOOD_TOKENS = [
  'party',
  'dance',
  'club',
  'upbeat',
  'hype',
  'banger',
  'straight up',
  'tareefan',
  'bom diggy',
  'patola',
  'brown munde',
  'gaddi',
  'swag',
  'bhangra',
  'disco',
  'dj',
  'pump',
  'saturday',
  'friday',
  'nach',
  'daaru',
  'tauba tauba',
  'on top',
  'wavy',
  'softly',
  'antidote',
  'admirin',
  'kar gayi chull',
  'making memories',
  '52 bars',
  'winning speech',
  'gangsta',
  'blinding lights',
  'starboy',
];

const SAD_MOOD_TOKENS = [
  'sad',
  'heartbreak',
  'bewafa',
  'judai',
  'yaad',
  'dard',
  'rona',
  'tadap',
  'lonely',
  'tears',
  'broken',
  'hurt',
  'pain',
  'channa mereya',
  'agar tum saath ho',
  'humdard',
  'alvida',
  'bhula dena',
  'khairiyat',
  'phir bhi tumko',
  'qismat',
  'pachtaoge',
  'mann bharya',
  'tu hai kahan',
];

const ROMANTIC_MOOD_TOKENS = [
  'ishq',
  'pyaar',
  'mohabbat',
  'love',
  'romance',
  'romantic',
  'kesariya',
  'apna bana le',
  'raataan lambiyan',
  'tum hi ho',
  'tera ban jaunga',
  'raabta',
  'zaalima',
  'tere sang yaara',
  'perfect',
  'lover',
  'tu jaane na',
];

const CHILL_MOOD_TOKENS = [
  'chill',
  'acoustic',
  'lofi',
  'unplugged',
  'husn',
  'jo tum mere ho',
  'baarishein',
  'anuv jain',
  'prateek kuhad',
  'smooth',
  'pleasant',
  'sunset',
  'midnight',
  'soft',
  'mellow',
  'ilahi',
  'kabira',
  'breeze',
];

const AGGRESSIVE_PHONK_TOKENS = [
  'phonk',
  'drill',
  '295',
  'levels',
  'moose',
  'trap',
  'dark',
  'flex',
  'undefeated',
  'gangster',
  'sigma',
  'hardcore',
];

function matchesAnyToken(haystack: string, tokens: string[]): boolean {
  for (const token of tokens) {
    if (token.length <= 7 && !token.includes(' ')) {
      const escaped = token.replace(/[.*+?^${}()|[\]\\]/g, '\\$&');
      if (new RegExp(`\\b${escaped}\\b`, 'i').test(haystack)) {
        return true;
      }
    } else if (haystack.includes(token)) {
      return true;
    }
  }
  return false;
}

function cohortFromExplicitLanguage(rawLang?: string): RadioCohort | null {
  const lang = String(rawLang || '').trim().toLowerCase();
  if (!lang) return null;
  if (lang.includes('punjab')) return 'punjabi';
  if (lang.includes('hindi') || lang.includes('urdu')) return 'hindi_bollywood';
  if (
    lang.includes('tamil') ||
    lang.includes('telugu') ||
    lang.includes('gujarati') ||
    lang.includes('marathi') ||
    lang.includes('bengali') ||
    lang.includes('kannada') ||
    lang.includes('malayalam') ||
    lang.includes('bhojpuri') ||
    lang.includes('odia') ||
    lang.includes('haryanvi')
  ) {
    return 'regional_indian';
  }
  if (lang.includes('korean')) return 'kpop';
  if (lang.includes('spanish') || lang.includes('latin') || lang.includes('portuguese')) {
    return 'latin';
  }
  if (lang.includes('english')) return 'english_western';
  return null;
}

export function isIndianFamilyCohort(cohort: RadioCohort): boolean {
  return (
    cohort === 'hindi_bollywood' ||
    cohort === 'punjabi' ||
    cohort === 'regional_indian'
  );
}

export type CohortTrackLike = Pick<
  Track,
  'title' | 'artist' | 'album' | 'provider' | 'genres' | 'language' | 'duration'
>;

export function classifyRadioCohort(
  track: CohortTrackLike,
  radioNeighbors?: CohortTrackLike[]
): RadioCohort {
  const genresText = Array.isArray(track.genres) ? track.genres.join(' ') : '';
  const text = `${track.title || ''} ${track.artist || ''} ${track.album || ''} ${genresText}`;

  if (DEVANAGARI_RE.test(text)) return 'hindi_bollywood';
  if (GURMUKHI_RE.test(text)) return 'punjabi';
  if (REGIONAL_INDIAN_SCRIPT_RE.test(text)) return 'regional_indian';
  if (HANGUL_RE.test(text)) return 'kpop';

  const lower = text.toLowerCase();
  if (matchesAnyToken(lower, KPOP_TOKENS)) return 'kpop';
  if (matchesAnyToken(lower, PUNJABI_TOKENS)) return 'punjabi';
  if (matchesAnyToken(lower, HINDI_BOLLYWOOD_TOKENS)) return 'hindi_bollywood';
  if (matchesAnyToken(lower, REGIONAL_INDIAN_TOKENS)) return 'regional_indian';
  if (matchesAnyToken(lower, ENGLISH_WESTERN_ARTIST_TOKENS)) return 'english_western';

  const explicitCohort = cohortFromExplicitLanguage(track.language);
  if (explicitCohort) return explicitCohort;

  if (matchesAnyToken(lower, LATIN_TOKENS)) return 'latin';
  if (matchesAnyToken(lower, INSTRUMENTAL_TOKENS)) return 'instrumental';

  if (radioNeighbors && radioNeighbors.length > 0) {
    const counts = new Map<RadioCohort, number>();
    for (const neighbor of radioNeighbors.slice(0, 12)) {
      const nc = classifyRadioCohort(neighbor);
      if (nc !== 'english_western') {
        counts.set(nc, (counts.get(nc) || 0) + 1);
      }
    }
    let bestCohort: RadioCohort | null = null;
    let bestCount = 0;
    for (const [cohort, count] of counts.entries()) {
      if (count > bestCount) {
        bestCount = count;
        bestCohort = cohort;
      }
    }
    const minConsensus = Math.max(3, Math.ceil(radioNeighbors.length * 0.35));
    if (bestCohort && bestCount >= minConsensus) {
      return bestCohort;
    }
  }

  if (String(track.provider || '').toLowerCase() === 'jiosaavn') {
    return 'hindi_bollywood';
  }
  return 'english_western';
}

export function classifyRadioMood(
  track: CohortTrackLike,
  radioNeighbors?: CohortTrackLike[]
): RadioMoodBucket {
  const genresText = Array.isArray(track.genres) ? track.genres.join(' ') : '';
  const lower = `${track.title || ''} ${track.artist || ''} ${track.album || ''} ${genresText}`.toLowerCase();

  if (matchesAnyToken(lower, SAD_MOOD_TOKENS)) return 'sad_emotional';
  if (matchesAnyToken(lower, AGGRESSIVE_PHONK_TOKENS)) return 'aggressive_phonk';
  if (matchesAnyToken(lower, PARTY_MOOD_TOKENS)) return 'party_hype';
  if (matchesAnyToken(lower, CHILL_MOOD_TOKENS)) return 'chill_pleasant';
  if (matchesAnyToken(lower, ROMANTIC_MOOD_TOKENS)) return 'romantic';

  if (radioNeighbors && radioNeighbors.length > 0) {
    const counts = new Map<RadioMoodBucket, number>();
    for (const neighbor of radioNeighbors.slice(0, 10)) {
      const nm = classifyRadioMood(neighbor);
      counts.set(nm, (counts.get(nm) || 0) + 1);
    }
    let bestMood: RadioMoodBucket | null = null;
    let bestCount = 0;
    for (const [mood, count] of counts.entries()) {
      if (count > bestCount) {
        bestCount = count;
        bestMood = mood;
      }
    }
    if (bestMood && bestCount >= 3) return bestMood;
  }

  const cohort = classifyRadioCohort(track);
  const dur = Number(track.duration) || 0;
  if (cohort === 'punjabi' && (dur === 0 || dur <= 220)) {
    return 'party_hype';
  }
  if (dur >= 265) {
    return 'chill_pleasant';
  }
  return 'chill_pleasant';
}

export function moodMatchScore(seed: RadioMoodBucket, candidate: RadioMoodBucket): number {
  if (seed === candidate) return 1.0;
  if (
    (seed === 'party_hype' && candidate === 'aggressive_phonk') ||
    (seed === 'aggressive_phonk' && candidate === 'party_hype')
  ) {
    return 0.55;
  }
  if (
    (seed === 'chill_pleasant' && candidate === 'romantic') ||
    (seed === 'romantic' && candidate === 'chill_pleasant')
  ) {
    return 0.7;
  }
  if (
    (seed === 'sad_emotional' && candidate === 'romantic') ||
    (seed === 'romantic' && candidate === 'sad_emotional')
  ) {
    return 0.6;
  }
  return -1.0;
}

export function isAdjacentRadioCohort(seed: RadioCohort, candidate: RadioCohort): boolean {
  if (seed === candidate) return false;
  if (
    (seed === 'hindi_bollywood' && candidate === 'punjabi') ||
    (seed === 'punjabi' && candidate === 'hindi_bollywood')
  ) {
    return true;
  }
  if (
    (seed === 'english_western' && candidate === 'latin') ||
    (seed === 'latin' && candidate === 'english_western')
  ) {
    return true;
  }
  return false;
}

export function isHardAllowedRadioCohort(seed: RadioCohort, candidate: RadioCohort): boolean {
  if (seed === candidate) return true;
  if (isIndianFamilyCohort(seed)) {
    return isIndianFamilyCohort(candidate) && isAdjacentRadioCohort(seed, candidate);
  }
  return isAdjacentRadioCohort(seed, candidate);
}

export function estimateRadioVibeCompatibility(
  seed: CohortTrackLike,
  candidate: CohortTrackLike
): number {
  const mScore = moodMatchScore(classifyRadioMood(seed), classifyRadioMood(candidate));
  let score = mScore > 0 ? 0.5 + mScore * 0.45 : 0.15;
  const seedDur = Number(seed.duration) || 0;
  const candDur = Number(candidate.duration) || 0;
  if (seedDur > 0 && candDur > 0) {
    const diffRatio = Math.abs(seedDur - candDur) / Math.max(seedDur, candDur);
    if (diffRatio <= 0.25) score += 0.1;
    else if (diffRatio >= 0.5) score -= 0.15;
  }
  return Math.max(0, Math.min(1, score));
}
