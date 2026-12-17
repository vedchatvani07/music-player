import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { formatUsername, formatUsernameLive } from '../username';
import { isPrivateSessionActive, setPrivateSessionActive } from '../privateSession';
import { sqliteAddHistory } from '../sqliteBridge';
import { loadTasteProfile, recordFeedback, saveTasteProfile } from '../recEngine/tasteStore';
import {
  classifyReleaseKind,
  fetchNewReleaseRadar,
  isWithinReleaseWindow,
  NEW_RELEASE_RADAR_CACHE_KEY,
} from '../newReleaseRadar';
import {
  computeLongestStreakDays,
  computeWrappedReport,
  createWrappedEdition,
  getAvailableWrappedEditions,
} from '../wrappedEngine';
import {
  decodeCapsuleLink,
  encodeCapsuleLink,
  formatCapsuleCountdown,
  isCapsuleUnlocked,
} from '../timeCapsule';
import { analyzeOsmosisTransition } from '../osmosisEngine';

describe('MELØ v1.1.0 Feature Pass', () => {
  beforeEach(() => {
    setPrivateSessionActive(false);
    if (typeof window !== 'undefined' && window.localStorage) {
      window.localStorage.clear();
    }
  });

  afterEach(() => {
    vi.restoreAllMocks();
    setPrivateSessionActive(false);
  });

  it('normalizes usernames with guaranteed capitalized first character', () => {
    expect(formatUsername('ved')).toBe('Ved');
    expect(formatUsername('  karan')).toBe('Karan');
    expect(formatUsername('@abel')).toBe('Abel');
    expect(formatUsername('vED')).toBe('VED');
    expect(formatUsername('   ')).toBe('');
    expect(formatUsernameLive('  @ved ')).toBe('Ved ');
  });

  it('blocks history and taste profile writes when Private Session is active', async () => {
    setPrivateSessionActive(true);
    expect(isPrivateSessionActive()).toBe(true);

    recordFeedback(
      {
        trackId: 'priv-1',
        artistKey: 'secret artist',
        title: 'Incognito Song',
        tags: [],
        type: 'complete',
      }
    );
    const taste = loadTasteProfile();
    expect(taste.artists['secret artist']).toBeUndefined();
    expect(taste.tracks['priv-1']).toBeUndefined();

    await expect(
      sqliteAddHistory({
        id: 'priv-1',
        providerTrackId: 'priv-1',
        title: 'Incognito Song',
        artist: 'Secret Artist',
        duration: 210,
        provider: 'youtube',
      })
    ).resolves.toBeUndefined();
  });

  it('filters New Release Radar to clean 60-day official releases via 2-step lookup and caches with 6h TTL', async () => {
    const now = Date.UTC(2026, 5, 20, 12, 0, 0);
    expect(isWithinReleaseWindow('2026-06-15T00:00:00Z', now).valid).toBe(true);
    expect(isWithinReleaseWindow('2026-03-01T00:00:00Z', now).valid).toBe(false);
    expect(classifyReleaseKind('Hurry Up Tomorrow - Single', 1)).toBe('Single');
    expect(classifyReleaseKind('Midnight EP', 4)).toBe('EP');
    expect(classifyReleaseKind('After Hours', 14)).toBe('Album');

    const fetchMock = vi.fn(async (url: string) => {
      if (url.includes('entity=musicArtist')) {
        return {
          ok: true,
          json: async () => ({
            results: [{ artistId: 999, artistName: 'The Weeknd' }],
          }),
        };
      }
      return {
        ok: true,
        json: async () => ({
          results: [
            { wrapperType: 'artist', artistId: 999, artistName: 'The Weeknd' },
            {
              wrapperType: 'collection',
              collectionId: 101,
              artistName: 'The Weeknd',
              collectionName: 'Neon Mirage - Single',
              releaseDate: '2026-06-18T00:00:00Z',
              artworkUrl100: 'https://is1-ssl.mzstatic.com/image/100x100bb.jpg',
              trackCount: 1,
            },
            {
              wrapperType: 'collection',
              collectionId: 102,
              artistName: 'The Weeknd',
              collectionName: 'Neon Mirage (Slowed Reverb Cover)',
              releaseDate: '2026-06-18T00:00:00Z',
              artworkUrl100: 'https://is1-ssl.mzstatic.com/image/100x100bb.jpg',
              trackCount: 1,
            },
            {
              wrapperType: 'collection',
              collectionId: 103,
              artistName: 'The Weeknd',
              collectionName: 'Old Era',
              releaseDate: '2025-12-01T00:00:00Z',
              artworkUrl100: 'https://is1-ssl.mzstatic.com/image/100x100bb.jpg',
              trackCount: 10,
            },
          ],
        }),
      };
    });
    vi.stubGlobal('fetch', fetchMock as any);

    const first = await fetchNewReleaseRadar(['The Weeknd'], { nowMs: now });
    expect(first).toHaveLength(1);
    expect(first[0].title).toBe('Neon Mirage');
    expect(first[0].kind).toBe('Single');
    expect(first[0].albumArt).toContain('600x600bb');
    expect(fetchMock).toHaveBeenCalledTimes(2);

    // Second call within 6h uses cache (0 extra fetches)
    const second = await fetchNewReleaseRadar(['The Weeknd'], { nowMs: now + 60_000 });
    expect(second).toHaveLength(1);
    expect(window.localStorage.getItem(NEW_RELEASE_RADAR_CACHE_KEY)).toBeTruthy();
    expect(fetchMock).toHaveBeenCalledTimes(2);
  });

  it('partitions Semi-Annual Wrapped H1 vs Annual, enforces earned-only editions, and omits Lyric DNA', () => {
    const h1 = createWrappedEdition(2026, 'h1');
    const annual = createWrappedEdition(2026, 'annual');

    const history: any[] = [
      {
        id: 't1',
        providerTrackId: 't1',
        title: 'Starboy',
        artist: 'The Weeknd',
        duration: 240,
        playCount: 4,
        totalSecondsStreamed: 960,
        playedAt: Date.UTC(2026, 2, 10, 23, 30),
        provider: 'youtube',
      },
      {
        id: 't2',
        providerTrackId: 't2',
        title: 'December Anthem',
        artist: 'Arijit Singh',
        duration: 240,
        playCount: 3,
        totalSecondsStreamed: 720,
        playedAt: Date.UTC(2026, 10, 12, 22, 0),
        provider: 'youtube',
      },
    ];

    const h1Report = computeWrappedReport({
      edition: h1,
      historyTracks: history,
      preferredLanguages: ['english'],
      downloadedCount: 1,
      isPreviewLive: false,
    });

    expect(h1Report.totalTracks).toBe(1);
    expect(h1Report.topTracks[0].title).toBe('Starboy');
    expect(h1Report.totalMinutes).toBe(16);
    expect(h1Report.totalHours).toBe('0.3');
    expect((h1Report as any).lyricDna).toBeUndefined();
    expect(h1Report.ecosystem.topLanguage).toBe('English');

    const annualReport = computeWrappedReport({
      edition: annual,
      historyTracks: history,
      isPreviewLive: false,
    });
    expect(annualReport.totalTracks).toBe(2);
    expect(annualReport.wrappedPlaylist.length).toBe(2);

    // Earned-only rule: <5 plays -> empty; >=5 plays before Jun 25 -> empty; >=5 plays after Jun 25 -> H1 earned
    const earlyTimestamps = Array.from({ length: 6 }, (_, i) => Date.UTC(2026, 2, 1 + i, 12, 0));
    expect(getAvailableWrappedEditions([], Date.UTC(2026, 6, 1))).toHaveLength(0);
    expect(getAvailableWrappedEditions(earlyTimestamps, Date.UTC(2026, 5, 10))).toHaveLength(0);
    expect(getAvailableWrappedEditions(earlyTimestamps, Date.UTC(2026, 5, 26)).map((e) => e.key)).toEqual(['2026-h1']);

    const streak = computeLongestStreakDays([
      Date.UTC(2026, 4, 1),
      Date.UTC(2026, 4, 2),
      Date.UTC(2026, 4, 3),
      Date.UTC(2026, 4, 10),
    ]);
    expect(streak).toBe(3);
  });

  it('encodes/decodes melo://capsule links and checks Time Capsule unlock state', () => {
    const unlockAt = Date.UTC(2027, 0, 1, 0, 0, 0);
    const link = encodeCapsuleLink({
      title: 'Winter Tape',
      note: 'Remember this night',
      unlockAtMs: unlockAt,
      tracks: [
        {
          id: 't1',
          providerTrackId: 't1',
          title: 'Cry For Me',
          artist: 'The Weeknd',
          duration: 210,
          provider: 'youtube',
        },
      ],
    });
    expect(link.startsWith('melo://capsule?d=')).toBe(true);
    const decoded = decodeCapsuleLink(link);
    expect(decoded).not.toBeNull();
    expect(decoded?.title).toBe('Winter Tape');
    expect(decoded?.note).toBe('Remember this night');
    expect(decoded?.tracks).toHaveLength(1);
    expect(isCapsuleUnlocked(decoded!, unlockAt - 1000)).toBe(false);
    expect(isCapsuleUnlocked(decoded!, unlockAt)).toBe(true);
    expect(formatCapsuleCountdown(unlockAt, unlockAt - 3661_000)).toBe('01:01:01');
  });

  it('allows Osmosis crossfade between distinct downloaded/offline tracks when enabled', () => {
    const plan = analyzeOsmosisTransition({
      currentTrack: {
        id: 'dl-1',
        providerTrackId: 'dl-1',
        title: 'Track One',
        artist: 'Artist A',
        album: 'Album Alpha',
        duration: 210,
        provider: 'youtube',
      },
      nextTrack: {
        id: 'dl-2',
        providerTrackId: 'dl-2',
        title: 'Track Two',
        artist: 'Artist B',
        album: 'Album Beta',
        duration: 215,
        provider: 'youtube',
      },
      mode: 'osmosis',
      timedCrossfadeSeconds: 6,
    });
    expect(plan.useCrossfade).toBe(true);
    expect(plan.overlapSec).toBeGreaterThanOrEqual(4);
  });
});
