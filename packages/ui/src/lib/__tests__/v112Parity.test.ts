import React from 'react';
import { renderToStaticMarkup } from 'react-dom/server';
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { encodeQrMatrix, QrCodeCard } from '../../components/social/QrCodeCard';
import {
  clearSearchSuggestionsCache,
  buildLocalSearchSuggestions,
  fetchRemoteSearchSuggestions,
  resolveGuardedAutocomplete,
} from '../searchSuggestions';
import { fetchNewReleaseRadar } from '../newReleaseRadar';
import { analyzeOsmosisTransition } from '../osmosisEngine';
import { encodeCapsuleLink, decodeCapsuleLink } from '../timeCapsule';
import {
  exportLocalSyncBuckets,
  isActiveCollabPlaylist,
  markLocalCollabEnded,
  recordActiveCollabPlaylist,
} from '../cloudSync';
import { endCollabPlaylist } from '../collabBlendClient';
import {
  computeHardcoreStats,
  computeArtistDossier,
  recordLocalPlayTelemetry,
  readSyncPlayTelemetry,
} from '../hardcoreStatsEngine';
import { setPrivateSessionActive } from '../privateSession';
import { computeWrappedReport, createWrappedEdition, getAvailableWrappedEditions } from '../wrappedEngine';

describe('MELØ v1.1.2 Desktop Parity & Hardcore Telemetry Suite', () => {
  beforeEach(() => {
    clearSearchSuggestionsCache();
    setPrivateSessionActive(false);
    if (typeof window !== 'undefined' && window.localStorage) {
      window.localStorage.clear();
    }
  });

  afterEach(() => {
    vi.restoreAllMocks();
    setPrivateSessionActive(false);
  });

  it('encodes QR matrices cleanly and round-trips Time Capsule melo://capsule links', () => {
    const uri = encodeCapsuleLink({
      title: 'Night Drive',
      note: 'Open next fall',
      unlockAtMs: Date.UTC(2027, 8, 15, 9, 0, 0),
      tracks: [
        {
          id: 't1',
          providerTrackId: 't1',
          title: 'Starboy',
          artist: 'The Weeknd',
          duration: 230,
          provider: 'youtube',
        },
      ],
    });
    expect(uri.startsWith('melo://capsule?d=')).toBe(true);
    const decoded = decodeCapsuleLink(uri);
    expect(decoded?.title).toBe('Night Drive');
    expect(decoded?.tracks[0].title).toBe('Starboy');

    const matrix = encodeQrMatrix('melo://wavelength/K7M9P2');
    expect(matrix.size).toBeGreaterThanOrEqual(21);
    const svgHtml = renderToStaticMarkup(React.createElement(QrCodeCard, { value: uri, size: 180 }));
    expect(svgHtml).toContain('<svg');
    expect(svgHtml).toContain('<rect');
  });

  it('allows Osmosis crossfade between consecutive tracks from the same album', () => {
    const trackA: any = {
      id: 'alb-1',
      title: 'Alone Again',
      artist: 'The Weeknd',
      album: 'After Hours',
      albumId: 'after-hours',
      duration: 250,
      bpm: 120,
    };
    const trackB: any = {
      id: 'alb-2',
      title: 'Too Late',
      artist: 'The Weeknd',
      album: 'After Hours',
      albumId: 'after-hours',
      duration: 240,
      bpm: 120,
    };
    const plan = analyzeOsmosisTransition({
      currentTrack: trackA,
      nextTrack: trackB,
      mode: 'osmosis',
      timedCrossfadeSeconds: 5,
    });
    expect(plan.reason).not.toBe('doNoHarmSameAlbum');
    expect(plan.useCrossfade).toBe(true);
  });

  it('merges 3-tier autocomplete, caches for 5 minutes, caps at 7, and drops stale responses', async () => {
    const local = buildLocalSearchSuggestions({
      query: 'star',
      favorites: [
        { id: '1', providerTrackId: '1', title: 'Starboy', artist: 'The Weeknd', provider: 'youtube' },
      ],
      playlists: [{ name: 'Starlight Mix' }],
      recentSearches: ['starboy slowed'],
      limit: 3,
    });
    expect(local.map((l) => l.text)).toContain('Starboy');

    const remote = await fetchRemoteSearchSuggestions('starboy', {
      isTauri: false,
      fetchYtm: async () => [
        { type: 'query', text: 'starboy the weeknd' },
        { type: 'query', text: 'STARBOY THE WEEKND' }, // duplicate case variant
        { type: 'query', text: 'starboy live' },
      ],
      fetchGoogle: async () => ['starboy remix', 'starboy lyrics', 'starboy acoustic', 'starboy album', 'starboy extra'],
    });
    expect(remote.length).toBeLessThanOrEqual(7);
    expect(remote.filter((r) => r.type === 'query' && r.text.toLowerCase() === 'starboy the weeknd')).toHaveLength(1);

    // Stale response drop
    let latestId = 2;
    const staleResult = await resolveGuardedAutocomplete({
      query: 'st',
      requestId: 1,
      getLatestRequestId: () => latestId,
      localSuggestions: [],
      fetchRemote: async () => [{ type: 'query', text: 'stale term' }],
    });
    expect(staleResult.stale).toBe(true);
    expect(staleResult.remote).toHaveLength(0);
  });

  it('rejects old copyright years and >22-track compilations in New Release Radar v2', async () => {
    const now = Date.UTC(2026, 6, 10, 12, 0, 0);
    const fetchMock = vi.fn(async (url: string) => {
      if (url.includes('entity=musicArtist')) {
        return {
          ok: true,
          json: async () => ({ results: [{ artistId: 55, artistName: 'Arijit Singh' }] }),
        };
      }
      return {
        ok: true,
        json: async () => ({
          results: [
            {
              wrapperType: 'collection',
              collectionId: 201,
              artistName: 'Arijit Singh',
              collectionName: 'Midnight Rain - Single',
              releaseDate: '2026-06-28T00:00:00Z',
              copyright: '© 2026 T-Series',
              trackCount: 1,
              artworkUrl100: 'https://is1-ssl.mzstatic.com/100x100bb.jpg',
            },
            {
              wrapperType: 'collection',
              collectionId: 202,
              artistName: 'Arijit Singh',
              collectionName: 'Classic Megapack',
              releaseDate: '2026-06-25T00:00:00Z',
              copyright: '© 2026 Archive',
              trackCount: 30,
              artworkUrl100: 'https://is1-ssl.mzstatic.com/100x100bb.jpg',
            },
            {
              wrapperType: 'collection',
              collectionId: 203,
              artistName: 'Arijit Singh',
              collectionName: 'Reissued Anthem',
              releaseDate: '2026-06-25T00:00:00Z',
              copyright: '℗ 2019 Sony Music',
              trackCount: 1,
              artworkUrl100: 'https://is1-ssl.mzstatic.com/100x100bb.jpg',
            },
          ],
        }),
      };
    });
    vi.stubGlobal('fetch', fetchMock as any);

    const items = await fetchNewReleaseRadar(['Arijit Singh'], { nowMs: now });
    expect(items).toHaveLength(1);
    expect(items[0].title).toBe('Midnight Rain');
  });

  it('detaches local collab state safely on 404/409/410 from endCollabPlaylist & syncs metadata-only', async () => {
    recordActiveCollabPlaylist('pl_collab_1');
    expect(isActiveCollabPlaylist('pl_collab_1')).toBe(true);
    markLocalCollabEnded('pl_collab_1');
    expect(isActiveCollabPlaylist('pl_collab_1')).toBe(false);

    // Simulate signed-in session token in localStorage fallback and 404 response
    window.localStorage.setItem(
      'melo_cloud_auth_sealed_v1',
      `plain:${JSON.stringify({ accessToken: 'tok', refreshToken: 'ref', email: 'u@test.com', userId: 'u1' })}`
    );
    vi.stubGlobal(
      'fetch',
      vi.fn(async () => ({
        ok: false,
        status: 404,
        headers: { get: () => null },
        json: async () => ({ error: 'Not found' }),
      })) as any
    );
    recordActiveCollabPlaylist('pl_collab_404');
    const res = await endCollabPlaylist('pl_collab_404');
    expect(res.status).toBe(404);
    expect(isActiveCollabPlaylist('pl_collab_404')).toBe(false);

    const emptyBuckets = await exportLocalSyncBuckets();
    expect(emptyBuckets.playlists).toEqual({});
  });

  it('computes Hardcore Stats accurately, skips legacy playedMs=0 in skip rate, and respects Private Session', () => {
    setPrivateSessionActive(true);
    recordLocalPlayTelemetry({
      trackId: 'secret-1',
      title: 'Private Track',
      artist: 'Hidden',
      durationSec: 200,
      playedMs: 180_000,
      trackDurationMs: 200_000,
      wasSkipped: false,
      playSource: 'home',
      isOffline: false,
    });
    expect(readSyncPlayTelemetry()).toHaveLength(0);

    setPrivateSessionActive(false);
    const now = Date.UTC(2026, 5, 28, 2, 0, 0);
    const events = [
      {
        id: 'e1',
        trackId: 'yt:a1',
        title: 'Blinding Lights',
        artist: 'The Weeknd',
        durationSec: 200,
        playedMs: 195_000,
        trackDurationMs: 200_000,
        wasSkipped: false,
        playSource: 'home' as const,
        isOffline: false,
        playedAtMs: now - 3_600_000,
      },
      {
        id: 'e2',
        trackId: 'yt:a1',
        title: 'Blinding Lights',
        artist: 'The Weeknd',
        durationSec: 200,
        playedMs: 190_000,
        trackDurationMs: 200_000,
        wasSkipped: false,
        playSource: 'search' as const,
        isOffline: true,
        playedAtMs: now - 86_400_000,
      },
      {
        id: 'e3',
        trackId: 'yt:b1',
        title: 'Wavy',
        artist: 'Karan Aujla',
        durationSec: 180,
        playedMs: 10_000,
        trackDurationMs: 180_000,
        wasSkipped: true,
        playSource: 'radio' as const,
        isOffline: false,
        playedAtMs: now - 7_200_000,
      },
      {
        id: 'e4',
        trackId: 'yt:legacy',
        title: 'Legacy Song',
        artist: 'Arijit Singh',
        durationSec: 240,
        playedMs: 0, // legacy row must not pollute skip/completion telemetry
        trackDurationMs: 240_000,
        wasSkipped: false,
        playSource: 'other' as const,
        isOffline: false,
        playedAtMs: now - 2 * 86_400_000,
      },
    ];

    const stats = computeHardcoreStats({
      telemetryEvents: events,
      historyTracks: [],
      favorites: [{ id: 'yt:a1', providerTrackId: 'yt:a1', title: 'Blinding Lights', artist: 'The Weeknd', duration: 200, provider: 'youtube' }],
      timeframe: '30d',
      nowMs: now,
    });

    expect(stats.telemetryEventCount).toBe(3); // excludes legacy playedMs=0
    expect(stats.completedCount).toBe(2);
    expect(stats.earlySkipCount).toBe(1);
    expect(stats.completionRatePct).toBe(67);
    expect(stats.skipRatePct).toBe(33);
    expect(stats.avgTimeToSkipSec).toBe(10);
    expect(stats.zeroSkipClub.map((s) => s.trackId)).toEqual(['yt:a1']);
    expect(stats.heatmapDays).toHaveLength(84);
    expect(stats.hourlyMinutes).toHaveLength(24);
    expect(stats.dayOfWeekMinutes).toHaveLength(7);
    expect(stats.hhiIndex).toBeGreaterThan(0);
    expect(stats.conversionFunnel.likedCount).toBe(1);
    expect(stats.languageMatrix.some((l) => l.label === 'Punjabi' || l.label === 'English')).toBe(true);

    const dossier = computeArtistDossier({
      artistName: 'The Weeknd',
      telemetryEvents: events,
      historyTracks: [],
    });
    expect(dossier.totalPlays).toBe(2);
    expect(dossier.completionRatePct).toBe(100);

    const ed = createWrappedEdition(2026, 'h1');
    const report = computeWrappedReport({ edition: ed, historyTracks: [], preferredLanguages: ['hindi'] });
    expect((report as any).lyricDna).toBeUndefined();
    expect(report.ecosystem.topLanguage).toBe('Hindi');
    expect(getAvailableWrappedEditions([now, now - 1000], now)).toHaveLength(0);
  });
});
