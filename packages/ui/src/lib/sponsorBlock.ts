import { Track, getTrackId } from '../store/usePlayerStore';

export interface SponsorSegment {
  uuid: string;
  category: string;
  start: number;
  end: number;
}

const segmentCache = new Map<string, SponsorSegment[]>();

export function extractYouTubeVideoId(track?: Track | null): string | null {
  if (!track) return null;
  const raw = getTrackId(track).trim();
  if (!raw) return null;
  if (raw.startsWith('yt-') && /^[a-zA-Z0-9_-]{11}$/.test(raw.slice(3))) {
    return raw.slice(3);
  }
  if (/^[a-zA-Z0-9_-]{11}$/.test(raw)) {
    return raw;
  }
  return null;
}

async function getSmartFetch(): Promise<typeof fetch> {
  if (typeof window !== 'undefined') {
    try {
      const { fetch: tauriFetch } = await import('@tauri-apps/plugin-http');
      if (typeof tauriFetch === 'function') return tauriFetch as typeof fetch;
    } catch {}
  }
  return fetch;
}

export async function fetchSponsorBlockSegments(videoId: string): Promise<SponsorSegment[]> {
  if (!videoId) return [];
  if (segmentCache.has(videoId)) {
    return segmentCache.get(videoId)!;
  }

  const categories = encodeURIComponent(
    JSON.stringify(['music_offtopic', 'intro', 'outro', 'sponsor'])
  );
  const url = `https://sponsor.ajay.app/api/skipSegments?videoID=${encodeURIComponent(videoId)}&categories=${categories}`;

  try {
    const fetcher = await getSmartFetch();
    const controller = new AbortController();
    const timer = setTimeout(() => controller.abort(), 3000);

    const res = await fetcher(url, { signal: controller.signal }).finally(() => clearTimeout(timer));
    if (!res.ok) {
      segmentCache.set(videoId, []);
      return [];
    }

    const json = await res.json();
    const parsed: SponsorSegment[] = Array.isArray(json)
      ? json
          .map((item: any) => ({
            uuid: String(item.UUID || item.uuid || `${item.category}-${item.segment?.[0]}`),
            category: String(item.category || 'music_offtopic'),
            start: Number(item.segment?.[0] ?? 0),
            end: Number(item.segment?.[1] ?? 0),
          }))
          .filter((s) => Number.isFinite(s.start) && Number.isFinite(s.end) && s.end > s.start + 0.8)
      : [];

    segmentCache.set(videoId, parsed);
    return parsed;
  } catch {
    // Silent fail on network error or timeout; retry allowed on future tracks
    return [];
  }
}
