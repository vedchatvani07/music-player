/**
 * Upgrades thumbnail / cover artwork URLs to maximum resolution across supported providers
 * so full-bleed Cinema Living Cover backgrounds stay razor sharp without stretching low-res tiles.
 */
export function getHighResArtworkUrl(url?: string | null): string {
  if (!url || typeof url !== 'string') return '';
  const trimmed = url.trim();
  if (!trimmed) return '';

  // YouTube Music / Google user content (=w60-h60-l90-rj, =s120, etc.)
  if (trimmed.includes('lh3.googleusercontent.com') || trimmed.includes('yt3.ggpht.com')) {
    if (/=w\d+-h\d+[^\s]*/i.test(trimmed)) {
      return trimmed.replace(/=w\d+-h\d+[^\s]*/i, '=w1200-h1200-l90-rj');
    }
    if (/=s\d+[^\s]*/i.test(trimmed)) {
      return trimmed.replace(/=s\d+[^\s]*/i, '=w1200-h1200-l90-rj');
    }
    return trimmed;
  }

  // Standard YouTube video thumbnails -> maxresdefault.jpg
  if (/i\.ytimg\.com\/vi\/[^/]+\/(?:mqdefault|hqdefault|sddefault|default)\.jpg/i.test(trimmed)) {
    return trimmed.replace(
      /(i\.ytimg\.com\/vi\/[^/]+\/)(?:mqdefault|hqdefault|sddefault|default)\.jpg/i,
      '$1maxresdefault.jpg'
    );
  }

  // JioSaavn (50x50 / 150x150 -> 500x500)
  if (trimmed.includes('saavncdn.com')) {
    return trimmed.replace(/50x50/g, '500x500').replace(/150x150/g, '500x500');
  }

  // SoundCloud (-large / -t200x200 -> -t500x500)
  if (trimmed.includes('sndcdn.com')) {
    return trimmed
      .replace(/-large(\.[a-z]+)$/i, '-t500x500$1')
      .replace(/-t200x200(\.[a-z]+)$/i, '-t500x500$1');
  }

  return trimmed;
}

/**
 * Returns the next fallback URL when maxresdefault.jpg is unavailable for a YouTube video.
 */
export function getArtworkFallbackUrl(currentUrl: string, originalUrl?: string | null): string | null {
  if (currentUrl.includes('maxresdefault.jpg')) {
    return currentUrl.replace('maxresdefault.jpg', 'sddefault.jpg');
  }
  if (originalUrl && currentUrl !== originalUrl) {
    return originalUrl;
  }
  return null;
}

const highResCoverCache = new Map<string, string | null>();

function cleanCoverSearchTerm(value: string): string {
  return value
    .replace(/\s*[\[(][^\]\)]*(?:feat\.?|ft\.?|official|lyric|lyrics|video|audio|remaster(?:ed)?|deluxe|explicit|version)[^\]\)]*[\])]/gi, '')
    .trim();
}

/**
 * Fetches ultra-sharp 1400x1400 cover artwork from the keyless Apple Music / iTunes Search API
 * and caches results by normalized artist::title, falling back cleanly to provider-upgraded artwork.
 */
export async function fetchHighResCoverArt(
  title: string,
  artist: string,
  fallbackUrl?: string | null
): Promise<string | null> {
  const cleanTitle = cleanCoverSearchTerm(title || '');
  const primaryArtist = (artist || '')
    .split(/,|&|\bfeat\.?\b|\bft\.?\b/i)[0]
    .trim();
  const fallbackHiRes = getHighResArtworkUrl(fallbackUrl) || null;

  if (!cleanTitle) return fallbackHiRes;

  const cacheKey = `${primaryArtist.toLowerCase()}::${cleanTitle.toLowerCase()}`;
  if (highResCoverCache.has(cacheKey)) {
    return highResCoverCache.get(cacheKey) || fallbackHiRes;
  }

  const query = `${primaryArtist} ${cleanTitle}`.trim();
  const controller = new AbortController();
  const timer = setTimeout(() => controller.abort(), 4000);

  try {
    const res = await fetch(
      `https://itunes.apple.com/search?term=${encodeURIComponent(query)}&entity=song&limit=3`,
      { signal: controller.signal }
    );
    if (!res.ok) return fallbackHiRes;

    const data = (await res.json()) as {
      results?: Array<{
        artworkUrl100?: string;
        artworkUrl60?: string;
        trackName?: string;
        artistName?: string;
      }>;
    };

    const results = Array.isArray(data?.results) ? data.results : [];
    const titleLower = cleanTitle.toLowerCase();
    const artistLower = primaryArtist.toLowerCase();

    const bestMatch =
      results.find((r) => {
        const tn = (r.trackName || '').toLowerCase();
        const an = (r.artistName || '').toLowerCase();
        return tn.includes(titleLower) && (!artistLower || an.includes(artistLower));
      }) || results[0];

    const rawArt = bestMatch?.artworkUrl100 || bestMatch?.artworkUrl60;
    if (!rawArt) {
      highResCoverCache.set(cacheKey, null);
      return fallbackHiRes;
    }

    const upgraded = rawArt.replace(/\d+x\d+bb/i, '1400x1400bb');
    highResCoverCache.set(cacheKey, upgraded);
    return upgraded;
  } catch {
    return fallbackHiRes;
  } finally {
    clearTimeout(timer);
  }
}

export function clearHighResCoverArtCache(): void {
  highResCoverCache.clear();
}

const SQUARE_CDN_HOSTS = [
  'lh3.googleusercontent.com',
  'yt3.ggpht.com',
  'yt3.googleusercontent.com',
  'saavncdn.com',
  'mzstatic.com',
  'dzcdn.net',
  'sndcdn.com',
  'scdn.co',
];

export function isVideoOrFallbackArt(url?: string | null): boolean {
  if (!url || typeof url !== 'string') return true;
  const trimmed = url.trim().toLowerCase();
  if (!trimmed) return true;
  if (
    trimmed.startsWith('data:') ||
    trimmed.startsWith('blob:') ||
    trimmed.includes('organic') ||
    trimmed.includes('placeholder')
  ) {
    return true;
  }
  return (
    trimmed.includes('i.ytimg.com') ||
    trimmed.includes('img.youtube.com') ||
    trimmed.includes('i9.ytimg.com') ||
    trimmed.includes('youtube.com/vi/')
  );
}

export function isOfficialSquareArtworkUrl(url?: string | null): boolean {
  if (!url || typeof url !== 'string') return false;
  const trimmed = url.trim();
  if (!trimmed || isVideoOrFallbackArt(trimmed)) return false;
  if (!/^https?:\/\//i.test(trimmed)) return false;
  try {
    const host = new URL(trimmed).hostname.toLowerCase();
    if (SQUARE_CDN_HOSTS.some((cdn) => host.includes(cdn))) {
      return true;
    }
  } catch {
    return false;
  }
  return true;
}

export function upgradeSquareCdnUrl(url?: string | null): string {
  if (!url || typeof url !== 'string') return '';
  const trimmed = url.trim();
  if (!trimmed || isVideoOrFallbackArt(trimmed)) return '';
  if (
    trimmed.includes('lh3.googleusercontent.com') ||
    trimmed.includes('yt3.ggpht.com') ||
    trimmed.includes('yt3.googleusercontent.com')
  ) {
    if (/=w\d+-h\d+[^\s]*/i.test(trimmed)) {
      return trimmed.replace(/=w\d+-h\d+[^\s]*/i, '=w544-h544-l90-rj');
    }
    if (/=s\d+[^\s]*/i.test(trimmed)) {
      return trimmed.replace(/=s\d+[^\s]*/i, '=w544-h544-l90-rj');
    }
  }
  if (trimmed.includes('saavncdn.com')) {
    return trimmed.replace(/50x50/g, '500x500').replace(/150x150/g, '500x500');
  }
  if (trimmed.includes('mzstatic.com')) {
    return trimmed.replace(/\d+x\d+bb/i, '600x600bb');
  }
  return trimmed;
}

const selfHealInFlight = new Map<string, Promise<string | null>>();
const selfHealRetryCounts = new Map<string, number>();

export function resetArtworkSelfHealStateForTests(): void {
  selfHealInFlight.clear();
  selfHealRetryCounts.clear();
}

export async function selfHealTrackArtwork(
  title: string,
  artist?: string,
  currentUrl?: string | null,
  options?: { force?: boolean; maxRetries?: number }
): Promise<string | null> {
  if (!options?.force && isOfficialSquareArtworkUrl(currentUrl)) {
    return upgradeSquareCdnUrl(currentUrl);
  }

  const cleanTitle = cleanCoverSearchTerm(title || '');
  const primaryArtist = (artist || '')
    .split(/,|&|\bfeat\.?\b|\bft\.?\b/i)[0]
    .trim();
  if (!cleanTitle) return null;

  const trackKey = `${primaryArtist.toLowerCase()}::${cleanTitle.toLowerCase()}`;
  const maxRetries = options?.maxRetries ?? 2;
  const attempts = selfHealRetryCounts.get(trackKey) ?? 0;
  if (attempts >= maxRetries) return null;

  const existingPromise = selfHealInFlight.get(trackKey);
  if (existingPromise) return existingPromise;

  const task = (async (): Promise<string | null> => {
    const query = `${cleanTitle} ${primaryArtist}`.trim();
    try {
      // 1. iTunes official square 600x600bb artwork
      const res = await fetch(
        `https://itunes.apple.com/search?term=${encodeURIComponent(query)}&entity=song&limit=3`,
        { signal: AbortSignal.timeout(3500) }
      ).catch(() => null);
      if (res?.ok) {
        const data = (await res.json()) as {
          results?: Array<{ artworkUrl100?: string; artworkUrl60?: string }>;
        };
        const raw = data?.results?.[0]?.artworkUrl100 || data?.results?.[0]?.artworkUrl60;
        if (raw) {
          const upgraded = upgradeSquareCdnUrl(raw);
          if (isOfficialSquareArtworkUrl(upgraded)) {
            if (typeof window !== 'undefined' && window.localStorage) {
              try {
                window.localStorage.setItem(
                  `melo_art_${cleanTitle.toLowerCase()} ${primaryArtist.toLowerCase()}`.trim(),
                  upgraded
                );
              } catch {}
            }
            return upgraded;
          }
        }
      }

      // 2. JioSaavn 500x500 square fallback
      const jioRes = await fetch(
        `https://www.jiosaavn.com/api.php?__call=search.getResults&_format=json&_marker=0&n=3&p=1&q=${encodeURIComponent(
          query
        )}`,
        { signal: AbortSignal.timeout(3500) }
      ).catch(() => null);
      if (jioRes?.ok) {
        const jioData = (await jioRes.json()) as {
          results?: Array<{ image?: string }>;
        };
        const rawImg = jioData?.results?.[0]?.image;
        if (rawImg) {
          const upgraded = upgradeSquareCdnUrl(rawImg);
          if (isOfficialSquareArtworkUrl(upgraded)) {
            if (typeof window !== 'undefined' && window.localStorage) {
              try {
                window.localStorage.setItem(
                  `melo_art_${cleanTitle.toLowerCase()} ${primaryArtist.toLowerCase()}`.trim(),
                  upgraded
                );
              } catch {}
            }
            return upgraded;
          }
        }
      }

      selfHealRetryCounts.set(trackKey, attempts + 1);
      return null;
    } catch {
      selfHealRetryCounts.set(trackKey, attempts + 1);
      return null;
    } finally {
      selfHealInFlight.delete(trackKey);
    }
  })();

  selfHealInFlight.set(trackKey, task);
  return task;
}
