export const MAJOR_ARTIST_FOLLOWER_THRESHOLD = 100_000;

export interface RankableArtist {
  id?: string;
  name: string;
  followerCount?: number | string | null;
  followers?: number | string | null;
  subscribers?: number | string | null;
  subscriberCount?: number | string | null;
  nb_fan?: number | string | null;
  [key: string]: any;
}

export interface SearchTopResultInput<
  TSong = any,
  TArtist extends RankableArtist = RankableArtist,
  TAlbum = any,
  TPlaylist = any,
> {
  query: string;
  songs: TSong[];
  artists: TArtist[];
  albums?: TAlbum[];
  playlists?: TPlaylist[];
  fallbackTopResult?: { type: 'song' | 'artist' | 'album' | 'playlist'; data: any } | null;
}

export interface SpellingSuggestion {
  suggestedQuery: string;
  reason: 'alias' | 'autocomplete';
}

export interface LocalLibraryTrackLike {
  id?: string;
  providerTrackId?: string;
  title: string;
  artist?: string;
  album?: string;
  coverUrl?: string;
  artwork?: string;
  [key: string]: any;
}

/**
 * Common artist spelling aliases (misspellings & partial short forms) used
 * when live search returns no verified/major artist match (`< 100,000` followers).
 */
export const ARTIST_SPELLING_ALIASES: Record<string, string> = {
  weekend: 'The Weeknd',
  'the weekend': 'The Weeknd',
  weeknd: 'The Weeknd',
  arjit: 'Arijit Singh',
  'arjit singh': 'Arijit Singh',
  'arijit sing': 'Arijit Singh',
  'atif aslam': 'Atif Aslam',
  'atif aslm': 'Atif Aslam',
  'shreya ghosal': 'Shreya Ghoshal',
  'kishor kumar': 'Kishore Kumar',
  'diljit dosanj': 'Diljit Dosanjh',
  'tayler swift': 'Taylor Swift',
  'tailor swift': 'Taylor Swift',
  emniem: 'Eminem',
  eminemm: 'Eminem',
  'billy eilish': 'Billie Eilish',
  'billie eilish': 'Billie Eilish',
  'ed sheran': 'Ed Sheeran',
  'justin beiber': 'Justin Bieber',
  'bruno mars': 'Bruno Mars',
  'kendrik lamar': 'Kendrick Lamar',
  'kendrick lamarr': 'Kendrick Lamar',
  'post malon': 'Post Malone',
  'cold play': 'Coldplay',
  'imagne dragons': 'Imagine Dragons',
  'imaginedragons': 'Imagine Dragons',
  'linkin park': 'Linkin Park',
  'lincoln park': 'Linkin Park',
  'alan walker': 'Alan Walker',
  'pritam chakraborty': 'Pritam',
  'kk singer': 'KK',
  'sonu nigam': 'Sonu Nigam',
  'ap dhillon': 'AP Dhillon',
  'ap dhilon': 'AP Dhillon',
  'karan aujla': 'Karan Aujla',
  'karan aujila': 'Karan Aujla',
  'sidhu moosewala': 'Sidhu Moose Wala',
  'sidhu moose wala': 'Sidhu Moose Wala',
  'badshah': 'Badshah',
};

function stripLeadingThe(value: string): string {
  return String(value || '')
    .toLowerCase()
    .trim()
    .replace(/^the\s+/i, '')
    .replace(/\s+/g, ' ');
}

function normalizeText(value: string): string {
  return String(value || '')
    .toLowerCase()
    .replace(/[^\p{L}\p{N}\s]/gu, ' ')
    .replace(/\s+/g, ' ')
    .trim();
}

/**
 * Parses follower/subscriber counts from numbers, objects, or formatted strings.
 * Strips all commas (including Indian grouping like `"1,83,893 Followers"`) and
 * supports `K`, `M`, `B`, `lakh`/`lac`, and `cr`/`crore` multipliers.
 */
export function parseFollowerCount(input: unknown): number {
  if (typeof input === 'number') {
    return Number.isFinite(input) && input > 0 ? Math.round(input) : 0;
  }

  if (input && typeof input === 'object') {
    const obj = input as Record<string, unknown>;
    const numericCandidate =
      typeof obj.followerCount === 'number' && obj.followerCount > 0
        ? obj.followerCount
        : typeof obj.nb_fan === 'number' && obj.nb_fan > 0
          ? obj.nb_fan
          : null;
    if (numericCandidate !== null && Number.isFinite(numericCandidate)) {
      return Math.round(numericCandidate);
    }

    const candidates = [
      obj.followerCount,
      obj.followers,
      obj.subscribers,
      obj.subscriberCount,
      obj.nb_fan,
    ];
    let best = 0;
    for (const candidate of candidates) {
      if (candidate !== undefined && candidate !== null) {
        const parsed = parseFollowerCount(candidate);
        if (parsed > best) best = parsed;
      }
    }
    return best;
  }

  if (typeof input !== 'string') return 0;

  const cleaned = input.replace(/,/g, '').trim();
  if (!cleaned) return 0;

  const match = cleaned.match(/(\d+(?:\.\d+)?)\s*(crores?|crs?|lakhs?|lacs?|k|m|b)?/i);
  if (!match) return 0;

  const num = parseFloat(match[1]);
  if (!Number.isFinite(num) || num <= 0) return 0;

  const suffix = (match[2] || '').toLowerCase();
  if (suffix === 'k') return Math.round(num * 1_000);
  if (suffix === 'm') return Math.round(num * 1_000_000);
  if (suffix === 'b') return Math.round(num * 1_000_000_000);
  if (suffix.startsWith('lakh') || suffix.startsWith('lac')) return Math.round(num * 100_000);
  if (suffix.startsWith('cr')) return Math.round(num * 10_000_000);
  return Math.round(num);
}

/**
 * Sorts artists with major artists (`>= 100,000` followers) and exact major-artist
 * matches ahead of small/spam channels (`< 100,000`), ordered by follower count descending.
 */
export function sortArtistsByRank<T extends RankableArtist>(artists: T[], query: string): T[] {
  const qCore = stripLeadingThe(query);

  return [...artists]
    .map((artist) => ({
      ...artist,
      followerCount: parseFollowerCount(artist),
    }))
    .sort((a, b) => {
      const aFollowers = a.followerCount || 0;
      const bFollowers = b.followerCount || 0;
      const aMajor = aFollowers >= MAJOR_ARTIST_FOLLOWER_THRESHOLD ? 1 : 0;
      const bMajor = bFollowers >= MAJOR_ARTIST_FOLLOWER_THRESHOLD ? 1 : 0;

      if (aMajor !== bMajor) return bMajor - aMajor;

      const aCore = stripLeadingThe(a.name);
      const bCore = stripLeadingThe(b.name);

      if (aMajor === 1 && bMajor === 1 && qCore) {
        const aExact = aCore === qCore ? 1 : 0;
        const bExact = bCore === qCore ? 1 : 0;
        if (aExact !== bExact) return bExact - aExact;
      }

      if (bFollowers !== aFollowers) return bFollowers - aFollowers;

      if (qCore) {
        const aExact = aCore === qCore ? 1 : 0;
        const bExact = bCore === qCore ? 1 : 0;
        if (aExact !== bExact) return bExact - aExact;

        const aPrefix = aCore.startsWith(qCore) ? 1 : 0;
        const bPrefix = bCore.startsWith(qCore) ? 1 : 0;
        if (aPrefix !== bPrefix) return bPrefix - aPrefix;
      }

      return 0;
    });
}

function artistMatchesQuery(artistName: string, query: string): boolean {
  const aCore = stripLeadingThe(artistName);
  const qCore = stripLeadingThe(query);
  if (!aCore || !qCore) return false;
  if (aCore === qCore) return true;
  if (qCore.length >= 3 && (aCore.startsWith(qCore) || qCore.startsWith(aCore))) return true;
  if (qCore.length >= 4 && aCore.includes(qCore)) return true;
  return false;
}

/**
 * Computes the TOP RESULT card for the All tab:
 * - Only keeps an Artist in TOP RESULT if they have `>= 100,000` followers (and match the query)
 *   OR when `songs.length === 0`.
 * - If the matched Artist has `< 100,000` followers and at least one song exists, demotes that
 *   artist and promotes `songs[0]`.
 */
export function selectTopResult<
  TSong = any,
  TArtist extends RankableArtist = RankableArtist,
  TAlbum = any,
  TPlaylist = any,
>({
  query,
  songs,
  artists,
  albums = [],
  playlists = [],
  fallbackTopResult = null,
}: SearchTopResultInput<TSong, TArtist, TAlbum, TPlaylist>): {
  type: 'song' | 'artist' | 'album' | 'playlist';
  data: any;
} | null {
  const sortedArtists = sortArtistsByRank(artists, query);
  const qNorm = normalizeText(query);
  const qCore = stripLeadingThe(query);
  const firstSongTitleNorm = songs.length > 0 ? normalizeText((songs[0] as any)?.title || '') : '';
  const exactSongMatch = Boolean(qNorm && firstSongTitleNorm && firstSongTitleNorm === qNorm);

  // Only allow an Artist in TOP RESULT when a matching artist clears >= 100,000 followers
  const matchingMajorArtist = sortedArtists.find((artist) => {
    const followers = parseFollowerCount(artist);
    if (followers < MAJOR_ARTIST_FOLLOWER_THRESHOLD) return false;
    return artistMatchesQuery(artist.name, query);
  });

  if (matchingMajorArtist) {
    const artistIsExact = stripLeadingThe(matchingMajorArtist.name) === qCore;
    if (artistIsExact || !exactSongMatch) {
      return { type: 'artist', data: matchingMajorArtist };
    }
  }

  // Fallback topResult from provider if it's already a qualifying major artist
  if (fallbackTopResult?.type === 'artist') {
    const followers = parseFollowerCount(fallbackTopResult.data);
    if (
      followers >= MAJOR_ARTIST_FOLLOWER_THRESHOLD &&
      artistMatchesQuery(fallbackTopResult.data?.name || '', query) &&
      (!exactSongMatch || stripLeadingThe(fallbackTopResult.data?.name || '') === qCore)
    ) {
      return {
        type: 'artist',
        data: { ...fallbackTopResult.data, followerCount: followers },
      };
    }
  }

  // Demote small artists (< 100,000 followers) whenever at least one song matched
  if (songs.length > 0) {
    return { type: 'song', data: songs[0] };
  }

  if (sortedArtists.length > 0) {
    return { type: 'artist', data: sortedArtists[0] };
  }

  if (fallbackTopResult) {
    return fallbackTopResult;
  }

  if (albums.length > 0) {
    return { type: 'album', data: albums[0] };
  }

  if (playlists.length > 0) {
    return { type: 'playlist', data: playlists[0] };
  }

  return null;
}

function levenshtein(a: string, b: string): number {
  const m = a.length;
  const n = b.length;
  if (m === 0) return n;
  if (n === 0) return m;

  const dp = Array.from({ length: m + 1 }, (_, i) => i);
  for (let j = 1; j <= n; j++) {
    let prev = dp[0];
    dp[0] = j;
    for (let i = 1; i <= m; i++) {
      const temp = dp[i];
      const cost = a[i - 1] === b[j - 1] ? 0 : 1;
      dp[i] = Math.min(dp[i] + 1, dp[i - 1] + 1, prev + cost);
      prev = temp;
    }
  }
  return dp[m];
}

/**
 * Detects whether a search query is likely misspelled / incomplete when search results
 * lack a major (`>= 100,000` follower) artist match, comparing against known artist aliases
 * and YouTube Music's top autocomplete suggestion.
 */
export function resolveSpellingSuggestion(
  query: string,
  ytAutocompleteTop1: string | null | undefined,
  artists: RankableArtist[]
): SpellingSuggestion | null {
  const trimmed = query.trim();
  if (trimmed.length < 2) return null;

  const qNorm = normalizeText(trimmed);
  const qCore = stripLeadingThe(trimmed);
  if (!qNorm) return null;

  // If results already contain a matching major artist (>= 100,000 followers), no correction needed
  const hasMajorExactOrPrefixMatch = artists.some(
    (artist) => parseFollowerCount(artist) >= MAJOR_ARTIST_FOLLOWER_THRESHOLD && artistMatchesQuery(artist.name, trimmed)
  );
  if (hasMajorExactOrPrefixMatch) {
    return null;
  }

  // 1. Check built-in canonical artist alias map (exact query or stripped leading "the")
  const aliasMatch = ARTIST_SPELLING_ALIASES[qNorm] || ARTIST_SPELLING_ALIASES[qCore];
  if (aliasMatch && normalizeText(aliasMatch) !== qNorm) {
    return { suggestedQuery: aliasMatch, reason: 'alias' };
  }

  // 2. Compare against #1 YouTube autocomplete suggestion when it looks like a spelling correction
  const autoClean = String(ytAutocompleteTop1 || '').trim();
  if (autoClean) {
    const autoNorm = normalizeText(autoClean);
    const autoCore = stripLeadingThe(autoClean);
    if (autoNorm && autoNorm !== qNorm && autoCore !== qCore) {
      // Check alias table on autocomplete output too
      const nestedAlias = ARTIST_SPELLING_ALIASES[autoNorm] || ARTIST_SPELLING_ALIASES[autoCore];
      if (nestedAlias && normalizeText(nestedAlias) !== qNorm) {
        return { suggestedQuery: nestedAlias, reason: 'autocomplete' };
      }

      // Spelling correction if autocomplete is within reasonable edit distance
      const dist = levenshtein(qCore, autoCore);
      const maxDist = Math.max(2, Math.floor(Math.max(qCore.length, autoCore.length) * 0.4));
      if (dist > 0 && dist <= maxDist) {
        return { suggestedQuery: autoClean, reason: 'autocomplete' };
      }

      // Also match single-token prefix + short phonetic difference (e.g. "arijit" -> "arijit singh", "weekend" -> "the weeknd")
      const qWords = qCore.split(' ').filter(Boolean);
      const autoWords = autoCore.split(' ').filter(Boolean);
      if (
        qWords.length > 0 &&
        autoWords.length > 0 &&
        levenshtein(qWords[0], autoWords[0]) <= 2 &&
        autoWords.length <= qWords.length + 1
      ) {
        return { suggestedQuery: autoClean, reason: 'autocomplete' };
      }
    }
  }

  return null;
}

/**
 * Returns up to `limit` instant fuzzy matches from local Favorites & Recently Played tracks.
 */
export function matchLocalLibrarySuggestions<T extends LocalLibraryTrackLike>(
  query: string,
  favorites: T[],
  history: T[],
  limit = 2
): T[] {
  const qNorm = normalizeText(query);
  if (qNorm.length < 2) return [];

  const tokens = qNorm.split(' ').filter(Boolean);
  const seenIds = new Set<string>();
  const seenKeys = new Set<string>();
  const scored: { track: T; score: number }[] = [];

  const consider = (tracks: T[], sourceBoost: number) => {
    for (const track of tracks) {
      if (!track || !track.title) continue;
      const id = String(track.id || track.providerTrackId || '');
      const titleNorm = normalizeText(track.title);
      const artistNorm = normalizeText(track.artist || '');
      const dedupeKey = `${titleNorm}::${artistNorm}`;

      if ((id && seenIds.has(id)) || seenKeys.has(dedupeKey)) continue;

      const combined = `${titleNorm} ${artistNorm}`.trim();
      const allTokensMatch = tokens.every((tok) => combined.includes(tok));
      if (!allTokensMatch) continue;

      let score = sourceBoost;
      if (titleNorm === qNorm) score += 100;
      else if (titleNorm.startsWith(qNorm)) score += 60;
      else if (artistNorm.startsWith(qNorm)) score += 45;
      else if (titleNorm.includes(qNorm)) score += 30;
      else score += 15;

      if (id) seenIds.add(id);
      seenKeys.add(dedupeKey);
      scored.push({ track, score });
    }
  };

  consider(favorites || [], 10);
  consider(history || [], 5);

  return scored
    .sort((a, b) => b.score - a.score)
    .slice(0, limit)
    .map((item) => item.track);
}
