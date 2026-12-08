import { describe, it, expect, beforeEach, vi } from 'vitest';
import { Track } from '../../store/usePlayerStore';
import { createEmptyTasteProfile } from '../recEngine';
import {
  TOP_PICKS_CACHE_TTL_MS,
  buildTopPicksMix,
  clearTopPicksCache,
  getTopPicksPlayableTracks,
  readTopPicksCache,
  writeTopPicksCache,
} from '../topPicks';

function makeTrack(
  id: string,
  title: string,
  artist: string,
  album?: string
): Track {
  return {
    id,
    providerTrackId: id,
    provider: 'youtube',
    title,
    artist,
    album,
    albumId: album ? `alb-${album.toLowerCase().replace(/\s+/g, '-')}` : undefined,
    albumArt: `https://example.com/art/${id}.jpg`,
    duration: 210,
  };
}

describe('Top Picks Smart Mix Engine', () => {
  beforeEach(() => {
    const store = new Map<string, string>();
    vi.stubGlobal('window', {});
    vi.stubGlobal('localStorage', {
      getItem: (k: string) => (store.has(k) ? store.get(k)! : null),
      setItem: (k: string, v: string) => store.set(k, String(v)),
      removeItem: (k: string) => store.delete(k),
      clear: () => store.clear(),
    });
  });

  it('builds a ~60/40 mix combining local albums, playlists, replay tracks, and unplayed discovery', () => {
    const history: Track[] = [
      makeTrack('h1', 'Kesariya', 'Arijit Singh', 'Brahmastra'),
      makeTrack('h1', 'Kesariya', 'Arijit Singh', 'Brahmastra'), // high replay
      makeTrack('h2', 'Deva Deva', 'Arijit Singh', 'Brahmastra'),
      makeTrack('h3', 'Lover', 'Diljit Dosanjh', 'MoonChild Era'),
      makeTrack('h4', 'Softly', 'Karan Aujla', 'Making Memories'),
      makeTrack('h5', '295', 'Sidhu Moose Wala', 'Moosetape'),
      makeTrack('h6', 'Apna Bana Le', 'Arijit Singh'),
      makeTrack('h7', 'Born to Shine', 'Diljit Dosanjh'),
      makeTrack('h8', 'Chaleya', 'Arijit Singh'),
    ];

    const discoveryCandidates: Track[] = [
      makeTrack('d1', 'Sajni', 'Arijit Singh'),
      makeTrack('d2', 'Vibe', 'Diljit Dosanjh'),
      makeTrack('d3', 'Admirin You', 'Karan Aujla'),
      makeTrack('d4', 'O Maahi', 'Arijit Singh'),
      makeTrack('d5', 'Naina', 'Diljit Dosanjh'),
      makeTrack('d6', 'G.O.A.T.', 'Diljit Dosanjh'),
      makeTrack('d7', '52 Bars', 'Karan Aujla'),
    ];

    const playlists = [
      {
        id: 'pl-1',
        name: 'Late Night Drive',
        tracks: [makeTrack('pl-t1', 'Starboy', 'The Weeknd')],
      },
    ];

    const items = buildTopPicksMix({
      history,
      playlists,
      discoveryCandidates,
      profile: createEmptyTasteProfile(),
      mood: 'balanced',
      limit: 16,
    });

    expect(items).toHaveLength(16);

    const rotationCount = items.filter((i) => i.sourceBucket === 'rotation').length;
    const discoveryCount = items.filter((i) => i.sourceBucket === 'discovery').length;

    // 60% of 16 = 10 rotation, 40% = 6 discovery
    expect(rotationCount).toBe(10);
    expect(discoveryCount).toBe(6);

    // Includes local played albums and playlists in rotation
    expect(items.some((i) => i.kind === 'album')).toBe(true);
    expect(items.some((i) => i.kind === 'playlist' && i.playlistId === 'pl-1')).toBe(true);
  });

  it('strictly deduplicates duplicate tracks across history and discovery variations', () => {
    const history: Track[] = [
      makeTrack('h-dup-1', 'Blinding Lights', 'The Weeknd'),
      makeTrack('h-dup-2', 'Blinding Lights (Official Audio)', 'The Weeknd'),
      makeTrack('h-uniq', 'Save Your Tears', 'The Weeknd'),
    ];

    const discoveryCandidates: Track[] = [
      makeTrack('d-dup', 'Blinding Lights', 'The Weeknd'),
      makeTrack('d-fresh-1', 'After Hours', 'The Weeknd'),
      makeTrack('d-fresh-1-alt', 'After Hours (Remix)', 'The Weeknd'),
      makeTrack('d-fresh-2', 'Die For You', 'The Weeknd'),
    ];

    const items = buildTopPicksMix({
      history,
      discoveryCandidates,
      profile: createEmptyTasteProfile(),
      mood: 'balanced',
      limit: 8,
    });

    const blindingItems = items.filter((i) =>
      i.title.toLowerCase().includes('blinding lights')
    );
    expect(blindingItems).toHaveLength(1);

    const playable = getTopPicksPlayableTracks(items);
    const titles = playable.map((t) => t.title.toLowerCase());
    expect(titles.filter((t) => t.includes('blinding lights'))).toHaveLength(1);
  });

  it('enforces 4-hour cache TTL, mood-dial invalidation, and manual cache clear', () => {
    const sample = buildTopPicksMix({
      history: [makeTrack('h1', 'Kesariya', 'Arijit Singh')],
      discoveryCandidates: [makeTrack('d1', 'Sajni', 'Arijit Singh')],
      profile: createEmptyTasteProfile(),
      mood: 'balanced',
      limit: 4,
    });

    const t0 = 1_700_000_000_000;
    writeTopPicksCache(sample, 'balanced', 'seed-1', t0);

    // Valid before 4 hours
    expect(readTopPicksCache('balanced', t0 + TOP_PICKS_CACHE_TTL_MS - 1000)).toEqual(sample);

    // Invalidates cleanly when moodDial changes
    expect(readTopPicksCache('hype', t0 + 1000)).toBeNull();

    // Expires cleanly after 4 hours
    expect(readTopPicksCache('balanced', t0 + TOP_PICKS_CACHE_TTL_MS + 1)).toBeNull();

    // Manual clear removes cached payload
    clearTopPicksCache();
    expect(readTopPicksCache('balanced', t0 + 1000)).toBeNull();
  });

  it('falls back cleanly to local library picks when offline / discovery is empty', () => {
    const history: Track[] = [
      makeTrack('loc-1', 'Kesariya', 'Arijit Singh', 'Brahmastra'),
      makeTrack('loc-2', 'Lover', 'Diljit Dosanjh', 'MoonChild Era'),
      makeTrack('loc-3', 'Softly', 'Karan Aujla', 'Making Memories'),
      makeTrack('loc-4', '295', 'Sidhu Moose Wala', 'Moosetape'),
      makeTrack('loc-5', 'Apna Bana Le', 'Arijit Singh'),
      makeTrack('loc-6', 'Chaleya', 'Arijit Singh'),
    ];

    const playlists = [
      {
        id: 'pl-offline',
        name: 'Offline Favorites',
        tracks: [makeTrack('pl-off-1', 'Nadaan Parinde', 'A.R. Rahman')],
      },
    ];

    const items = buildTopPicksMix({
      history,
      playlists,
      discoveryCandidates: [], // Simulated offline failure
      fallbackTracks: [],
      profile: createEmptyTasteProfile(),
      mood: 'chill',
      limit: 12,
    });

    expect(items.length).toBeGreaterThanOrEqual(8);
    expect(items.every((i) => i.sourceBucket === 'rotation')).toBe(true);
  });
});
