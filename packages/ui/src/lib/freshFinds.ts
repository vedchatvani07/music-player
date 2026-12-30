/**
 * Fresh Finds desktop parity service.
 * Pure logic + injectable search adapters, local-only ring buffer (60 tracks).
 */

export const FRESH_FINDS_RING_CAPACITY = 60;
export const FRESH_FINDS_CACHE_TTL_MS = 4 * 60 * 60 * 1000;
export const FRESH_FINDS_MIN_DURATION_SEC = 105;
export const FRESH_FINDS_MAX_DURATION_SEC = 480;
export const FRESH_FINDS_RING_KEY = 'melo_fresh_finds_ring_v1';
export const FRESH_FINDS_CACHE_KEY = 'melo_fresh_finds_cache_v1';

export const INDIAN_LANGUAGE_IDS = [
  'hindi', 'punjabi', 'tamil', 'telugu', 'gujarati', 'marathi', 'bengali',
  'kannada', 'malayalam', 'bhojpuri', 'rajasthani', 'haryanvi', 'urdu', 'indian',
];

const LANGUAGE_ALIASES: Record<string, string> = {
  'k-pop': 'korean',
  'kpop': 'korean',
  'korean': 'korean',
  'latin / reggaeton': 'spanish',
  'latin': 'spanish',
  'spanish': 'spanish',
  'reggaeton': 'spanish',
  'japanese / j-pop': 'japanese',
  'j-pop': 'japanese',
  'jpop': 'japanese',
  'japanese': 'japanese',
  'english': 'english',
  'french': 'french',
  'german': 'german',
  'hindi': 'hindi',
  'punjabi': 'punjabi',
  'tamil': 'tamil',
  'telugu': 'telugu',
  'gujarati': 'gujarati',
  'marathi': 'marathi',
  'bengali': 'bengali',
  'kannada': 'kannada',
  'malayalam': 'malayalam',
  'bhojpuri': 'bhojpuri',
  'rajasthani': 'rajasthani',
  'haryanvi': 'haryanvi',
  'urdu': 'urdu',
  'indian': 'indian',
  'hindi / bollywood': 'hindi',
  'bollywood': 'hindi',
};

const LANGUAGE_LABELS: Record<string, string> = {
  english: 'English',
  hindi: 'Hindi',
  punjabi: 'Punjabi',
  tamil: 'Tamil',
  telugu: 'Telugu',
  gujarati: 'Gujarati',
  marathi: 'Marathi',
  bengali: 'Bengali',
  kannada: 'Kannada',
  malayalam: 'Malayalam',
  bhojpuri: 'Bhojpuri',
  rajasthani: 'Rajasthani',
  haryanvi: 'Haryanvi',
  urdu: 'Urdu',
  indian: 'Indian',
  spanish: 'Latin',
  korean: 'K-Pop',
  japanese: 'Japanese / J-Pop',
  french: 'French',
  german: 'German',
};

export function normalizeFreshLanguage(raw: string): string {
  const id = String(raw || '').trim().toLowerCase();
  if (!id) return 'english';
  if (LANGUAGE_ALIASES[id]) return LANGUAGE_ALIASES[id];
  for (const [k, v] of Object.entries(LANGUAGE_ALIASES)) {
    if (id.includes(k)) return v;
  }
  return id;
}

export function freshLanguageLabel(languageId: string): string {
  const id = normalizeFreshLanguage(languageId);
  return LANGUAGE_LABELS[id] || languageId.charAt(0).toUpperCase() + languageId.slice(1);
}

export function isIndianLanguage(languageId: string): boolean {
  const id = normalizeFreshLanguage(languageId);
  return INDIAN_LANGUAGE_IDS.includes(id) || id.includes('indian');
}

export function normalizeFreshLanguages(languages: string[]): string[] {
  const out: string[] = [];
  for (const l of languages || []) {
    const n = normalizeFreshLanguage(l);
    if (n && !out.includes(n)) out.push(n);
  }
  return out;
}

/** Single onboarding language -> no redundant "All" pill. */
export function buildLanguagePills(languages: string[]): string[] {
  const norm = normalizeFreshLanguages(languages);
  if (norm.length === 0) return ['All'];
  if (norm.length === 1) return [freshLanguageLabel(norm[0])];
  return ['All', ...norm.map(freshLanguageLabel)];
}

export const FRESH_GENRES = ['Mix', 'Indie', 'Pop', 'Hip-Hop', 'DHH', 'R&B', 'Sad', 'Rock', 'Jazz', 'Old'] as const;

/**
 * DHH is shown only when Indian languages are active/selected; switching to
 * English resets the genre to Mix.
 */
export function shouldShowDhh(activeLanguage: string, onboardingLanguages: string[]): boolean {
  const active = String(activeLanguage || 'All').toLowerCase();
  if (active === 'all') return normalizeFreshLanguages(onboardingLanguages).some(isIndianLanguage);
  return isIndianLanguage(active);
}

export function resetGenreForLanguage(activeLanguage: string, currentGenre: string, onboardingLanguages: string[]): string {
  const isEnglish = normalizeFreshLanguage(activeLanguage) === 'english';
  if (currentGenre === 'DHH' && isEnglish) return 'Mix';
  if (currentGenre === 'DHH' && !shouldShowDhh(activeLanguage, onboardingLanguages)) return 'Mix';
  return currentGenre || 'Mix';
}

export function buildGenrePills(activeLanguage: string, onboardingLanguages: string[]): string[] {
  const showDhh = shouldShowDhh(activeLanguage, onboardingLanguages);
  return FRESH_GENRES.filter((g) => g !== 'DHH' || showDhh);
}

export interface FreshRegion {
  gl: string;
  hl: string;
  skipJioSaavn: boolean;
  indian: boolean;
}

export function regionForLanguage(language: string): FreshRegion {
  const norm = normalizeFreshLanguage(language);
  if (norm === 'english') return { gl: 'US', hl: 'en', skipJioSaavn: true, indian: false };
  if (isIndianLanguage(norm)) return { gl: 'IN', hl: 'en', skipJioSaavn: false, indian: true };
  if (norm === 'spanish') return { gl: 'ES', hl: 'es', skipJioSaavn: true, indian: false };
  if (norm === 'korean') return { gl: 'KR', hl: 'ko', skipJioSaavn: true, indian: false };
  if (norm === 'japanese') return { gl: 'JP', hl: 'ja', skipJioSaavn: true, indian: false };
  if (norm === 'french') return { gl: 'FR', hl: 'fr', skipJioSaavn: true, indian: false };
  if (norm === 'german') return { gl: 'DE', hl: 'de', skipJioSaavn: true, indian: false };
  return { gl: 'US', hl: 'en', skipJioSaavn: true, indian: false };
}

const JUNK_WORDS =
  /\b(slowed|reverb|8d|16d|remix|mashup|lofi|lo-fi|cover|nightcore|sped up|karaoke|ringtone|jukebox|1 hour|live at|unplugged|full video|teaser|trailer)\b/i;

export function isJunkFreshTrack(title: string): boolean {
  return JUNK_WORDS.test(String(title || ''));
}

const JIO_REGION_KEYWORDS =
  /bollywood|punjabi|desi\s*hop|desihop|\bdhh\b|filmi|bhangra|t-series|saregama|zee music|tips official/i;
const INDIC_SCRIPT = /[\u0900-\u0D7F]/;
const KNOWN_INDIAN_ARTISTS = [
  'arijit singh', 'shreya ghoshal', 'diljit dosanjh', 'badshah', 'neha kakkar',
  'karan aujla', 'sidhu moose wala', 'ap dhillon', 'atif aslam', 'lata mangeshkar',
  'kishore kumar', 'sonu nigam', 'pritam', 'a.r. rahman', 'ar rahman',
];

export function passesEnglishConstraint(track: { title?: string; artist?: string; source?: string }): boolean {
  if (String(track.source || '').toLowerCase().includes('jiosaavn')) return false;
  const combined = `${track.title || ''} ${track.artist || ''}`;
  if (INDIC_SCRIPT.test(combined)) return false;
  if (JIO_REGION_KEYWORDS.test(combined)) return false;
  const artistLower = String(track.artist || '').toLowerCase();
  if (KNOWN_INDIAN_ARTISTS.some((a) => artistLower.includes(a))) return false;
  return true;
}

export function cleanFreshTitle(raw: string): string {
  return String(raw || '')
    .replace(/[\(\[][^\)\]]*[\)\]]/g, ' ')
    .replace(/\s+-\s*(remaster(ed)?|live|radio edit|acoustic|from\s+"[^"]*"|feat\.?.*|ft\.?.*).*$/i, ' ')
    .replace(/\s+(feat\.?|ft\.?|featuring)\s+.*$/i, ' ')
    .replace(/\b(official\s*(music)?\s*video|official\s*audio|lyric\s*video|visuali[sz]er)\b/gi, ' ')
    .replace(/\s+/g, ' ')
    .trim();
}

export function primaryFreshArtist(raw: string): string {
  return String(raw || '')
    .split(/\s*(?:,|&|•|\/|\bfeat\.?\b|\bft\.?\b|\bfeaturing\b|\bx\b)\s*/i)[0]
    .replace(/[\(\[][^\)\]]*[\)\]]/g, ' ')
    .replace(/\s+/g, ' ')
    .trim();
}

export function normalizeFingerprintPart(text: string): string {
  return String(text || '')
    .toLowerCase()
    .replace(/[^a-z0-9\u0080-\uffff]+/g, ' ')
    .replace(/\s+/g, ' ')
    .trim();
}

export function trackFingerprint(track: { title?: string; artist?: string }): string {
  return `${normalizeFingerprintPart(cleanFreshTitle(track.title || ''))}|${normalizeFingerprintPart(primaryFreshArtist(track.artist || ''))}`;
}

export interface ExclusionSourceTrack {
  trackId?: string;
  id?: string;
  title?: string;
  artist?: string;
  playCount?: number;
}

export interface ExclusionKeys {
  trackIds: Set<string>;
  fingerprints: Set<string>;
}

/** Dual-key exclusion over Favorites, Playlists, Downloads and played history. */
export function buildExclusionKeys(sources: {
  favorites?: ExclusionSourceTrack[];
  playlists?: ExclusionSourceTrack[];
  downloads?: ExclusionSourceTrack[];
  history?: ExclusionSourceTrack[];
}): ExclusionKeys {
  const trackIds = new Set<string>();
  const fingerprints = new Set<string>();
  const add = (list?: ExclusionSourceTrack[], minPlays = 1) => {
    for (const t of list || []) {
      if (!t) continue;
      if ((t.playCount || 1) < minPlays) continue;
      for (const id of [t.trackId, t.id]) {
        if (id) trackIds.add(String(id));
      }
      const fp = trackFingerprint(t);
      if (fp !== '|') fingerprints.add(fp);
    }
  };
  add(sources.favorites);
  add(sources.playlists);
  add(sources.downloads);
  add(sources.history, 2); // history >= 2 plays
  return { trackIds, fingerprints };
}

export function isExcludedFromFresh(track: { id?: string; trackId?: string; sourceId?: string; title?: string; artist?: string }, keys: ExclusionKeys): boolean {
  for (const id of [track.id, track.trackId, track.sourceId]) {
    if (id && keys.trackIds.has(String(id))) return true;
  }
  return keys.fingerprints.has(trackFingerprint(track));
}

const GENRE_TEMPLATES: Record<string, string[]> = {
  Mix: ['fresh finds playlist', 'indie new releases', 'new music friday picks', 'underground emerging artists', 'hidden gems playlist'],
  Indie: ['indie fresh finds', 'new indie artists', 'indie bedroom pop discoveries', 'indie rock new releases', 'emerging indie bands'],
  Pop: ['new pop discoveries', 'pop fresh finds', 'rising pop artists', 'fresh pop hits', 'pop new releases'],
  'Hip-Hop': ['underground hip hop discoveries', 'new hip hop artists', 'fresh hip hop finds', 'rising rap artists', 'hip hop deep cuts'],
  DHH: ['desi hip hop fresh finds', 'indian underground rap', 'dhh new artists', 'desi rap discoveries', 'indian hip hop rising'],
  'R&B': ['fresh r&b discoveries', 'new r&b artists', 'neo soul emerging artists', 'r&b hidden gems', 'alternative r&b new releases'],
  Sad: ['sad indie discoveries', 'melancholic new releases', 'sad acoustic fresh finds', 'emotional indie songs', 'slow sad new music'],
  Rock: ['new rock discoveries', 'emerging rock bands', 'indie rock fresh finds', 'modern rock new releases', 'garage rock discoveries'],
  Jazz: ['new jazz discoveries', 'contemporary jazz artists', 'jazz fresh finds', 'modern jazz new releases', 'neo soul jazz discoveries'],
  Old: ['classic hidden gems', 'underrated classics', 'timeless old songs', 'vintage deep cuts', 'classic album tracks'],
};

const LANGUAGE_DISCOVERY_HINT: Record<string, string> = {
  english: 'english',
  hindi: 'hindi',
  punjabi: 'punjabi',
  tamil: 'tamil',
  telugu: 'telugu',
  spanish: 'latin',
  korean: 'k-pop',
  japanese: 'japanese',
  french: 'french',
  german: 'german',
};

export function buildFreshQueries(params: {
  language: string;
  genre: string;
  favoriteArtists?: string[];
  rotation?: number;
}): string[] {
  const genre = GENRE_TEMPLATES[params.genre] ? params.genre : 'Mix';
  const templates = GENRE_TEMPLATES[genre];
  const rotation = Math.abs(params.rotation ?? Date.now());
  const lang = normalizeFreshLanguage(params.language);
  const hint = LANGUAGE_DISCOVERY_HINT[lang] || '';
  const discoveryA = templates[rotation % templates.length];
  const discoveryB = templates[(rotation + 1) % templates.length];
  const artists = (params.favoriteArtists || []).map((a) => primaryFreshArtist(a)).filter(Boolean);
  const seed = artists.length > 0 ? artists[rotation % artists.length] : '';
  const taste = seed
    ? [`${seed} similar artists deep cuts`, `${seed} radio underrated tracks`][rotation % 2]
    : [`${hint ? hint + ' ' : ''}${genre.toLowerCase()} deep cuts`, `${hint ? hint + ' ' : ''}emerging artists like top favorites`][rotation % 2];
  const decorate = (q: string) => (hint && !q.toLowerCase().includes(hint) ? `${hint} ${q}` : q).trim();
  // 50/50 taste-adjacent and rotating discovery queries, max 3 after dedupe.
  const ordered = [decorate(taste), decorate(discoveryA), decorate(discoveryB)];
  const out: string[] = [];
  for (const q of ordered) {
    if (q && !out.includes(q)) out.push(q);
  }
  return out.slice(0, 3);
}

export interface FreshFindsTrack {
  id: string;
  title: string;
  artist: string;
  album?: string;
  duration: number;
  source?: string;
  sourceId?: string;
  thumbnail?: string;
  audioUrl?: string;
  url?: string;
}

export interface FreshRingEntry {
  id: string;
  fingerprint: string;
  shownAt: number;
}

export interface FreshFindsDeps {
  searchInnerTube: (query: string, opts: { gl: string; hl: string }) => Promise<FreshFindsTrack[]>;
  searchJioSaavn?: (query: string) => Promise<FreshFindsTrack[]>;
  storage?: Pick<Storage, 'getItem' | 'setItem'> | null;
  now?: () => number;
}

export class FreshFindsService {
  private readonly storage: Pick<Storage, 'getItem' | 'setItem'> | null;
  private readonly now: () => number;

  constructor(private readonly deps: FreshFindsDeps) {
    this.storage = deps.storage ?? (typeof localStorage !== 'undefined' ? localStorage : null);
    this.now = deps.now ?? (() => Date.now());
  }

  public readRing(): FreshRingEntry[] {
    if (!this.storage) return [];
    try {
      const raw = this.storage.getItem(FRESH_FINDS_RING_KEY);
      const parsed = raw ? JSON.parse(raw) : [];
      return Array.isArray(parsed) ? parsed : [];
    } catch {
      return [];
    }
  }

  public pushRing(tracks: FreshFindsTrack[]): void {
    const ring = this.readRing();
    const now = this.now();
    for (const t of tracks) {
      const fp = trackFingerprint(t);
      if (!ring.some((r) => r.id === t.id || r.fingerprint === fp)) {
        ring.push({ id: t.id, fingerprint: fp, shownAt: now });
      }
    }
    // Keep the most recent 60 shown tracks.
    const trimmed = ring.slice(-FRESH_FINDS_RING_CAPACITY);
    if (this.storage) {
      try {
        this.storage.setItem(FRESH_FINDS_RING_KEY, JSON.stringify(trimmed));
      } catch {}
    }
  }

  public clearRing(): void {
    if (this.storage) {
      try {
        this.storage.setItem(FRESH_FINDS_RING_KEY, '[]');
      } catch {}
    }
  }

  public async generate(params: {
    languages: string[];
    activeLanguage?: string;
    genre?: string;
    exclusionKeys?: ExclusionKeys;
    favoriteArtists?: string[];
    rotation?: number;
    limit?: number;
  }): Promise<FreshFindsTrack[]> {
    const languages = normalizeFreshLanguages(params.languages);
    const activeRaw = params.activeLanguage || 'All';
    const active =
      activeRaw === 'All'
        ? (languages.includes('english') ? 'english' : languages[0] || 'english')
        : normalizeFreshLanguage(activeRaw);
    const region = regionForLanguage(active);
    const isEnglishMode = active === 'english';
    const genre = resetGenreForLanguage(activeRaw === 'All' && !isEnglishMode ? activeRaw : active, params.genre || 'Mix', languages);
    const queries = buildFreshQueries({
      language: active,
      genre,
      favoriteArtists: params.favoriteArtists,
      rotation: params.rotation ?? Math.floor(this.now() / 1000),
    });

    const candidates: FreshFindsTrack[] = [];
    for (const q of queries) {
      try {
        const inner = await this.deps.searchInnerTube(q, { gl: region.gl, hl: region.hl });
        if (Array.isArray(inner)) candidates.push(...inner);
      } catch {}
      if (!region.skipJioSaavn && this.deps.searchJioSaavn) {
        try {
          const jio = await this.deps.searchJioSaavn(q);
          if (Array.isArray(jio)) candidates.push(...jio);
        } catch {}
      }
    }

    const keys = params.exclusionKeys || { trackIds: new Set(), fingerprints: new Set() };
    const ring = this.readRing();
    const ringIds = new Set(ring.map((r) => r.id));
    const ringFps = new Set(ring.map((r) => r.fingerprint));
    const seenIds = new Set<string>();
    const seenFps = new Set<string>();
    const out: FreshFindsTrack[] = [];
    const limit = Math.max(1, Math.min(FRESH_FINDS_RING_CAPACITY, params.limit ?? 24));

    for (const t of candidates) {
      if (!t || !t.title) continue;
      const fp = trackFingerprint(t);
      if (isExcludedFromFresh(t, keys)) continue;
      if (ringIds.has(t.id) || ringFps.has(fp)) continue;
      if (seenIds.has(t.id) || seenFps.has(fp)) continue;
      if (isJunkFreshTrack(t.title)) continue;
      const dur = Number(t.duration) || 0;
      if (dur > 0 && (dur < FRESH_FINDS_MIN_DURATION_SEC || dur > FRESH_FINDS_MAX_DURATION_SEC)) continue;
      if (isEnglishMode && !passesEnglishConstraint(t)) continue;
      seenIds.add(t.id);
      seenFps.add(fp);
      out.push(t);
      if (out.length >= limit) break;
    }

    if (this.storage) {
      try {
        this.storage.setItem(
          FRESH_FINDS_CACHE_KEY,
          JSON.stringify({ cachedAt: this.now(), language: active, genre, tracks: out })
        );
      } catch {}
    }
    this.pushRing(out);
    return out;
  }
}
