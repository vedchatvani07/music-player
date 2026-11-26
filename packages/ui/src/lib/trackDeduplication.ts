/**
 * Canonical Track Deduplication Utility for MELØ
 * 
 * Accurately detects and deduplicates duplicate track releases across albums, singles,
 * EPs, compilations, soundtracks, acoustic/remix variations, and multi-source streaming providers.
 */

export function getPrimaryArtistKey(artist: string = ''): string {
  return artist
    .toLowerCase()
    .split(/[,&/]|(?:\b(?:feat|ft|featuring|with|x)\b\.?)/i)[0]
    .replace(/[^a-z0-9\s]/g, '')
    .replace(/\s+/g, ' ')
    .trim();
}

export function getNormalizedTitleKey(title: string = ''): string {
  const lower = title.toLowerCase();
  const versionMatch = lower.match(
    /\b(duet|remix|lofi|lo-fi|unplugged|acoustic|reprise|female|male|slowed|reverb|instrumental|live)\b/i
  );
  const versionTag = versionMatch ? `__${versionMatch[1].toLowerCase().replace('lo-fi', 'lofi')}` : '';

  const base = lower
    .replace(/\s*\((?:from|music from|original|official|lyric|audio|video|full|feat|ft)[^)]*\)/gi, '')
    .replace(/\s*\[[^\]]*\]/g, '')
    .replace(/\s*\([^)]*\)/g, '')
    .replace(/[^a-z0-9\s]/g, '')
    .replace(/\s+/g, ' ')
    .trim();

  return `${base}${versionTag}`;
}

export function normalizeTrackTitle(title?: string): string {
  if (!title) return '';
  return getNormalizedTitleKey(title);
}

export function getArtworkQualityScore(url?: string): number {
  if (!url || typeof url !== 'string') return 0;
  const lower = url.toLowerCase();
  if (lower.includes('default') || lower.includes('placeholder') || lower.includes('nopicture')) return 1;
  if (lower.includes('1280x1280') || lower.includes('resources.tidal.com')) return 10;
  if (lower.includes('1000x1000') || lower.includes('cover_xl') || lower.includes('dzcdn.net/images/cover')) return 9;
  if (lower.includes('600x600') || lower.includes('500x500') || lower.includes('480x480')) return 8;
  if (lower.includes('300x300') || lower.includes('250x250')) return 6;
  if (lower.includes('175x175') || lower.includes('150x150')) return 4;
  if (lower.includes('100x100') || lower.includes('80x80') || lower.includes('50x50')) return 2;
  return 5;
}

/**
 * Deduplicate an array of tracks based on canonical normalized title and track identity.
 * Merges duplicate tracks (e.g. varying feature lists) while preserving version variations.
 * Prefers tracks with working YouTube / stream URLs and high-res square album art.
 */
export function deduplicateTracks<
  T extends {
    title?: string;
    name?: string;
    id?: string;
    providerTrackId?: string;
    artist?: string;
    author?: string;
    albumArt?: string;
    thumbnail?: string;
    streamUrl?: string;
    audioUrl?: string;
  }
>(tracks: T[], maxCount?: number): T[] {
  if (!Array.isArray(tracks) || tracks.length === 0) return [];

  const seenMap = new Map<string, T>();
  const order: string[] = [];

  for (const track of tracks) {
    const rawTitle = track.title || (track as any).name || (track as any).song || '';
    const rawArtist = track.artist || (track as any).author || (track as any).artists || '';
    const titleKey = getNormalizedTitleKey(rawTitle);
    const artistKey = getPrimaryArtistKey(rawArtist);
    const fallbackId = track.providerTrackId || track.id || '';

    const dedupeKey = titleKey ? `${titleKey}::${artistKey}` : (fallbackId ? `id:${fallbackId}` : '');
    if (!dedupeKey) continue;

    if (!seenMap.has(dedupeKey)) {
      seenMap.set(dedupeKey, track);
      order.push(dedupeKey);
    } else {
      // Collision: keep the candidate with a valid 11-char YouTube ID or direct streamUrl, and preserve best art
      const existing = seenMap.get(dedupeKey)!;
      const existingId = String(existing.providerTrackId || existing.id || '');
      const candidateId = String(track.providerTrackId || track.id || '');

      const existingHasYt = existingId.startsWith('yt-') || /^[a-zA-Z0-9_-]{11}$/.test(existingId);
      const candidateHasYt = candidateId.startsWith('yt-') || /^[a-zA-Z0-9_-]{11}$/.test(candidateId);

      const existingDur = Number((existing as any).duration) || 0;
      const candidateDur = Number((track as any).duration) || 0;
      const bothHaveDur = existingDur > 30 && candidateDur > 30;
      const durDiff = Math.abs(existingDur - candidateDur);

      // Guard against stream poisoning: only consider a stream valid if it's studio-accurate
      let existingStream = (existing as any).streamUrl || (existing as any).audioUrl || '';
      let candidateStream = (track as any).streamUrl || (track as any).audioUrl || '';

      const isCandidateSaavn = (track as any).provider === 'jiosaavn' || candidateId.startsWith('jio-');
      const isExistingSaavn = (existing as any).provider === 'jiosaavn' || existingId.startsWith('jio-');

      const isCatalogCandidate =
        candidateId.startsWith('gaana:') ||
        candidateId.startsWith('deezer:') ||
        candidateId.startsWith('tidal:') ||
        (track as any).provider === 'gaana' ||
        (track as any).provider === 'deezer' ||
        (track as any).provider === 'tidal';

      const isCatalogExisting =
        existingId.startsWith('gaana:') ||
        existingId.startsWith('deezer:') ||
        existingId.startsWith('tidal:') ||
        (existing as any).provider === 'gaana' ||
        (existing as any).provider === 'deezer' ||
        (existing as any).provider === 'tidal';

      // Catalog tracks never provide direct streamUrls (playback is routed via YoutubeStreamProvider)
      if (isCatalogCandidate) candidateStream = '';
      if (isCatalogExisting) existingStream = '';

      if (isPreviewAudioUrl(candidateStream)) candidateStream = '';
      if (isPreviewAudioUrl(existingStream)) existingStream = '';

      // If candidate is Saavn and duration mismatch > 6s, invalidate candidateStream for merging
      if (isCandidateSaavn && bothHaveDur && durDiff > 6) {
        candidateStream = '';
      }
      // If existing is Saavn and duration mismatch > 6s, invalidate existingStream for merging
      if (isExistingSaavn && bothHaveDur && durDiff > 6) {
        existingStream = '';
      }

      // If durations differ by > 8s, discard the mismatched streamUrl
      if (bothHaveDur && durDiff > 8) {
        if (isCandidateSaavn) candidateStream = '';
        if (isExistingSaavn) existingStream = '';
      }

      const existingHasStream = Boolean(existingStream);
      const candidateHasStream = Boolean(candidateStream);

      const existingScore = (existingHasStream ? 3 : 0) + (existingHasYt ? 2 : 0);
      const candidateScore = (candidateHasStream ? 3 : 0) + (candidateHasYt ? 2 : 0);

      const bestTrack = candidateScore > existingScore ? track : existing;
      const finalStreamUrl = candidateScore > existingScore ? candidateStream : (existingStream || candidateStream);

      const existingArt = existing.albumArt || (existing as any).thumbnail || '';
      const candidateArt = track.albumArt || (track as any).thumbnail || '';
      const existingScoreArt = getArtworkQualityScore(existingArt);
      const candidateScoreArt = getArtworkQualityScore(candidateArt);
      const bestArt = candidateScoreArt > existingScoreArt ? candidateArt : (existingArt || candidateArt);

      const bestDuration = existingDur > 30 ? existingDur : (candidateDur > 30 ? candidateDur : (existingDur || candidateDur));
      const bestAlbum = (existing as any).album || (track as any).album || (bestTrack as any).album;
      const bestIsrc = (existing as any).isrc || (track as any).isrc;

      seenMap.set(dedupeKey, {
        ...bestTrack,
        album: bestAlbum,
        albumArt: bestArt,
        thumbnail: bestArt,
        duration: bestDuration || (bestTrack as any).duration,
        isrc: bestIsrc,
        streamUrl: finalStreamUrl || undefined,
      });
    }
  }

  const result: T[] = [];
  for (const key of order) {
    result.push(seenMap.get(key)!);
    if (maxCount !== undefined && result.length >= maxCount) {
      break;
    }
  }
  return result;
}

/**
 * Detects whether a URL is a truncated 30-second preview clip (e.g. from Apple/iTunes or demo CDN)
 * rather than an authentic full-length stream.
 */
export function isPreviewAudioUrl(url?: string): boolean {
  if (!url) return false;
  const lower = url.toLowerCase();
  return (
    lower.includes('itunes.apple.com') ||
    lower.includes('audio-ssl.itunes') ||
    lower.includes('mzstatic.com') ||
    lower.includes('dzcdn.net') ||
    lower.includes('/preview') ||
    (lower.endsWith('.m4a') && lower.includes('apple'))
  );
}

/**
 * Canonical check if two track objects represent the same song.
 * Safely compares IDs, handles 'yt-' prefixes, and compares normalized title & primary artist.
 */
export function isSameTrack(a?: any | null, b?: any | null): boolean {
  if (!a || !b) return false;
  const aId = String(a.providerTrackId || a.id || '').trim();
  const bId = String(b.providerTrackId || b.id || '').trim();

  // If both have valid non-empty IDs
  if (aId && bId) {
    if (aId === bId) return true;
    const cleanA = aId.replace(/^yt-/, '');
    const cleanB = bId.replace(/^yt-/, '');
    if (cleanA && cleanB && cleanA === cleanB) return true;
    
    // Cross-check id and providerTrackId
    const aAlt = String(a.id || '').trim().replace(/^yt-/, '');
    const bAlt = String(b.id || '').trim().replace(/^yt-/, '');
    const aProv = String(a.providerTrackId || '').trim().replace(/^yt-/, '');
    const bProv = String(b.providerTrackId || '').trim().replace(/^yt-/, '');
    if ((aAlt && (aAlt === bAlt || aAlt === bProv)) || (aProv && (aProv === bAlt || aProv === bProv))) {
      return true;
    }
  }

  // Cross-check normalized title and artist
  const aTitle = a.title || (a as any).name || (a as any).song || '';
  const bTitle = b.title || (b as any).name || (b as any).song || '';
  if (aTitle && bTitle) {
    const normA = getNormalizedTitleKey(aTitle);
    const normB = getNormalizedTitleKey(bTitle);
    if (normA && normB && normA === normB) {
      const aArtistKey = getPrimaryArtistKey(a.artist || (a as any).author || '');
      const bArtistKey = getPrimaryArtistKey(b.artist || (b as any).author || '');
      if (!aArtistKey || !bArtistKey || aArtistKey === bArtistKey) {
        return true;
      }

      const aArtist = String(a.artist || (a as any).author || '').toLowerCase().trim();
      const bArtist = String(b.artist || (b as any).author || '').toLowerCase().trim();
      if (aArtist.includes(bArtistKey) || bArtist.includes(aArtistKey)) {
        return true;
      }

      // Check if artists share at least one primary artist across delimiters (, & / feat ft)
      const splitArtists = (art: string) =>
        art.split(/[,&/]|feat\.?|ft\.?/i).map((s) => s.trim().toLowerCase().replace(/[^a-z0-9\s]/g, '')).filter((s) => s.length > 2);
      const aArtists = splitArtists(aArtist);
      const bArtists = splitArtists(bArtist);
      const sharesArtist = aArtists.some((x) => bArtists.some((y) => x === y || x.includes(y) || y.includes(x)));
      if (sharesArtist) {
        return true;
      }
    }
  }

  return false;
}

