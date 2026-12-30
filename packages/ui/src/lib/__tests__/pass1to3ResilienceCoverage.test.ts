import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import {
  HEDGED_SLOW_START_MS,
  InFlightResolver,
  raceWithHedgedSlowStart,
} from '../playbackResilience';
import { sanitizeVerifiedTelemetry } from '../audioOutputPolicy';
import {
  clearExternalLosslessCooldown,
  getAddonQuietRemainingMs,
  normalizeExternalAddonBaseUrl,
  resetExternalLosslessTransport,
  testExternalLosslessAddon,
} from '../externalLosslessAddon';
import {
  buildOpenSubsonicUrl,
  getCandidateServerUrls,
  normalizeServerUrl,
  resetOpenSubsonicActiveHost,
  resolveOpenSubsonicStreamUrl,
} from '../opensubsonic';
import {
  computeDuetAlignments,
  computeInstrumentalGaps,
  extractBackingFromText,
  MOSTLY_RIGHT_THRESHOLD,
} from '../ttmlKaraoke';
import {
  LOW_WATER,
  WINDOW_AHEAD,
  computeWindowEnd,
  shuffleQueuePreservingUserQueue,
  shouldRefillWindow,
} from '../queueWindow';
import { filterRadioBatchForQueue } from '../radioDedup';
import {
  OFFLINE_LOSS_DEBOUNCE_MS,
  isTrackLocallyPlayable,
} from '../../store/useOfflineModeStore';
import { useOfflineModeStore } from '../../store/useOfflineModeStore';
import { useUIStore } from '../../store/useUIStore';
import type { Track } from '../../store/usePlayerStore';

const makeTrack = (id: string, title: string, artist: string, extra: Partial<Track> = {}): Track => ({
  id,
  providerTrackId: id,
  provider: 'youtube',
  title,
  artist,
  duration: 210,
  ...extra,
});

describe('Pass 1 playback resilience', () => {
  it('launches backup after the 1.5s hedge delay and aborts the slow primary', async () => {
    expect(HEDGED_SLOW_START_MS).toBe(1500);
    let primaryAborted = false;
    let backupStarted = false;
    const result = await raceWithHedgedSlowStart<string>(
      (signal) => {
        signal.addEventListener('abort', () => {
          primaryAborted = true;
        });
        return new Promise<string | null>(() => {});
      },
      async () => {
        backupStarted = true;
        return 'backup-stream';
      },
      15
    );
    expect(result).toBe('backup-stream');
    expect(backupStarted).toBe(true);
    expect(primaryAborted).toBe(true);
  });

  it('does not start backup when primary resolves before the hedge delay', async () => {
    let backupCalls = 0;
    const result = await raceWithHedgedSlowStart<string>(
      async () => 'primary-stream',
      async () => {
        backupCalls += 1;
        return 'backup-stream';
      },
      30
    );
    expect(result).toBe('primary-stream');
    expect(backupCalls).toBe(0);
  });

  it('deduplicates concurrent resolves with InFlightResolver', async () => {
    const resolver = new InFlightResolver();
    let calls = 0;
    let release!: (value: string) => void;
    const gate = new Promise<string>((resolve) => {
      release = resolve;
    });
    const fn = async () => {
      calls += 1;
      return gate;
    };
    const p1 = resolver.resolve('track-1', fn);
    const p2 = resolver.resolve('track-1', fn);
    expect(resolver.size).toBe(1);
    release('ok');
    await expect(Promise.all([p1, p2])).resolves.toEqual(['ok', 'ok']);
    expect(calls).toBe(1);
    expect(resolver.size).toBe(0);
  });
});

describe('Pass 1 verified audio telemetry sanitization', () => {
  it('never reports lossless for a lossy codec even when raw flags claim lossless', () => {
    const safe = sanitizeVerifiedTelemetry({
      codec: 'OPUS',
      isLossless: true,
      verified: true,
      sampleRateHz: 48000,
      bitDepth: 24,
    });
    expect(safe.isLossless).toBe(false);
    expect(safe.bitDepth).toBeNull();
    expect(safe.bitrateKbps).toBe(160);
    expect(safe.displayBadge).toContain('OPUS');
  });

  it('keeps lossless only when verified and non-lossy', () => {
    const safe = sanitizeVerifiedTelemetry({
      codec: 'FLAC',
      isLossless: true,
      verified: true,
      sampleRateHz: 96000,
      bitDepth: 24,
    });
    expect(safe.isLossless).toBe(true);
    expect(safe.bitDepth).toBe(24);
    expect(safe.sampleRateHz).toBe(96000);
  });
});

describe('Pass 1 external lossless addon hardening', () => {
  beforeEach(() => {
    resetExternalLosslessTransport();
    vi.restoreAllMocks();
    useOfflineModeStore.setState({ effectiveOfflineMode: false });
    useUIStore.setState({ externalLosslessUrl: '', losslessAddons: [] });
  });
  afterEach(() => {
    resetExternalLosslessTransport();
  });

  it('never hardcodes a default proxy URL and normalizes addon base URLs', () => {
    expect(normalizeExternalAddonBaseUrl('https://lossless.example.com/a///')).toBe(
      'https://lossless.example.com/a'
    );
    expect(normalizeExternalAddonBaseUrl('ftp://bad')).toBeNull();
  });

  it('exponentially quiets an addon after repeated 429 responses (500ms → 8s cap)', async () => {
    vi.spyOn(globalThis, 'fetch').mockImplementation(async () => new Response('', { status: 429 }));
    const base = 'https://lossless.example.com';
    await testExternalLosslessAddon(base);
    const firstQuiet = getAddonQuietRemainingMs(base);
    expect(firstQuiet).toBeGreaterThan(0);
    expect(firstQuiet).toBeLessThanOrEqual(500);
    for (let i = 0; i < 4; i++) await testExternalLosslessAddon(base);
    const cappedQuiet = getAddonQuietRemainingMs(base);
    expect(cappedQuiet).toBeGreaterThan(4000);
    expect(cappedQuiet).toBeLessThanOrEqual(8000);
    clearExternalLosslessCooldown(base);
    expect(getAddonQuietRemainingMs(base)).toBe(0);
  });

  it('identifies incompatible bitchordAuth hardware-attested addons', async () => {
    vi.spyOn(globalThis, 'fetch').mockResolvedValue(
      new Response(JSON.stringify({ name: 'Locked', bitchordAuth: true }), {
        status: 200,
        headers: { 'Content-Type': 'application/json' },
      })
    );
    const result = await testExternalLosslessAddon('https://locked.example.com');
    expect(result.ok).toBe(false);
    expect(result.status).toBe('auth_required');
    expect(result.isBitchordAuth).toBe(true);
  });

  it('respects Offline Mode and returns null without network calls', async () => {
    const fetchSpy = vi.spyOn(globalThis, 'fetch');
    useOfflineModeStore.setState({ effectiveOfflineMode: true });
    await expect(testExternalLosslessAddon('')).resolves.toMatchObject({ ok: false });
    expect(fetchSpy).not.toHaveBeenCalled();
  });
});

describe('Pass 1 OpenSubsonic failover and raw stream policy', () => {
  beforeEach(() => {
    resetOpenSubsonicActiveHost();
    vi.restoreAllMocks();
  });

  const creds = {
    primaryUrl: 'https://primary.example.com/',
    alternateUrl: 'https://alternate.example.com/',
    username: 'u',
    password: 'p',
  };

  it('normalizes server URLs and lists primary before alternate', () => {
    expect(normalizeServerUrl('https://music.example.com/sub///')).toBe(
      'https://music.example.com/sub'
    );
    expect(normalizeServerUrl('not-a-url')).toBe('');
    expect(getCandidateServerUrls(creds)).toEqual([
      'https://primary.example.com',
      'https://alternate.example.com',
    ]);
  });

  it('builds authenticated endpoints with a per-request salt token pair', () => {
    const url = buildOpenSubsonicUrl('https://music.example.com', 'stream.view', creds, {
      id: '42',
      format: 'raw',
    });
    expect(url).toContain('https://music.example.com/rest/stream.view?');
    expect(url).toContain('u=u');
    expect(url).toContain('format=raw');
    expect(url).toContain('id=42');
    expect(url).toMatch(/[?&]t=[a-f0-9]{32}/);
  });

  it('fails over to the alternate host and enforces format=raw for lossless/download', async () => {
    const fetchSpy = vi
      .spyOn(globalThis, 'fetch')
      .mockResolvedValueOnce(new Response('', { status: 503 }))
      .mockResolvedValueOnce(new Response('raw-bytes', { status: 206 }));
    const resolved = await resolveOpenSubsonicStreamUrl(creds, 'os:42', {
      rawDownload: true,
    });
    expect(fetchSpy).toHaveBeenCalledTimes(2);
    expect(resolved).toContain('https://alternate.example.com/rest/stream.view?');
    expect(resolved).toContain('format=raw');
    expect(getCandidateServerUrls(creds)[0]).toBe('https://alternate.example.com');
  });
});

describe('Pass 2 lyrics karaoke helpers', () => {
  it('extracts backing responses and parentheticals from lead lines', () => {
    expect(extractBackingFromText('Lead line (ooh yeah)')).toEqual({
      lead: 'Lead line',
      bg: ['ooh yeah'],
    });
    expect(extractBackingFromText('Lead [bg: echo]')).toEqual({
      lead: 'Lead',
      bg: ['echo'],
    });
  });

  it('flips duet alignment when >= 85% of lines would land on the right', () => {
    expect(MOSTLY_RIGHT_THRESHOLD).toBe(0.85);
    const sides = computeDuetAlignments(
      ['v1000', 'v2000', 'v2000', 'v2000', 'v2000', 'v2000', 'v2000'],
      { v1000: 'group', v2000: 'other' }
    );
    expect(sides[0]).toBe('center');
    expect(sides.slice(1).every((s) => s === 'left')).toBe(true);
  });

  it('detects instrumental gaps >= 4000ms including intro gaps', () => {
    const gaps = computeInstrumentalGaps([
      { startMs: 5000, endMs: 9000 },
      { startMs: 13_000, endMs: 17_000 },
      { startMs: 19_000, endMs: 22_000 },
    ]);
    expect(gaps.length).toBe(2);
    expect(gaps[0]).toMatchObject({ afterLineIndex: -1, durationMs: 5000 });
    expect(gaps[1]).toMatchObject({ afterLineIndex: 0, durationMs: 4000 });
  });
});

describe('Pass 2/3 queue window, radio dedup, and offline helpers', () => {
  it('keeps user-queued tracks pinned in order during shuffle', () => {
    const active = makeTrack('a', 'Active', 'Artist A');
    const u1 = makeTrack('u1', 'Next One', 'Artist B', { isUserQueued: true });
    const u2 = makeTrack('u2', 'Next Two', 'Artist C', { isUserQueued: true });
    const context = Array.from({ length: 6 }, (_, i) =>
      makeTrack(`c${i}`, `Context ${i}`, `Artist ${i}`)
    );
    const shuffled = shuffleQueuePreservingUserQueue([active, u1, u2, ...context], 0, active);
    expect(shuffled[0].id).toBe('a');
    expect(shuffled[1].id).toBe('u1');
    expect(shuffled[2].id).toBe('u2');
    expect(new Set(shuffled.slice(3).map((t) => t.id))).toEqual(new Set(context.map((t) => t.id)));
  });

  it('enforces bounded queue window constants and refill watermark', () => {
    expect(WINDOW_AHEAD).toBe(25);
    expect(LOW_WATER).toBe(12);
    expect(computeWindowEnd(0, 100)).toBe(25);
    expect(shouldRefillWindow(0, 100, 25)).toBe(false);
    expect(shouldRefillWindow(13, 100, 25)).toBe(true);
  });

  it('filters audio/video duplicates and enforces per-artist caps in radio batches', () => {
    const seed = makeTrack('seed', 'Starboy', 'The Weeknd');
    const candidates = [
      makeTrack('dup', 'Starboy (Official Video)', 'The Weeknd'),
      makeTrack('a1', 'Song One', 'Regular Artist'),
      makeTrack('a2', 'Song Two', 'Regular Artist'),
      makeTrack('a3', 'Song Three', 'Regular Artist'),
      makeTrack('b1', 'Other Song', 'Second Artist'),
    ];
    const out = filterRadioBatchForQueue({
      candidates,
      seedTrack: seed,
      limit: 10,
    });
    expect(out.some((t) => t.id === 'dup')).toBe(false);
    expect(out.filter((t) => t.artist === 'Regular Artist').length).toBeLessThanOrEqual(2);
    expect(out.some((t) => t.id === 'b1')).toBe(true);
  });

  it('detects locally playable tracks for Offline Mode', () => {
    expect(OFFLINE_LOSS_DEBOUNCE_MS).toBe(3000);
    expect(isTrackLocallyPlayable(makeTrack('local', 'Song', 'Artist', { provider: 'local' }))).toBe(
      true
    );
    expect(
      isTrackLocallyPlayable(makeTrack('blob', 'Song', 'Artist', { streamUrl: 'blob:https://x/1' }))
    ).toBe(true);
    expect(
      isTrackLocallyPlayable(makeTrack('yt-abc', 'Song', 'Artist'), {
        downloadedIds: new Set(['abc']),
      })
    ).toBe(true);
    expect(isTrackLocallyPlayable(makeTrack('remote', 'Song', 'Artist'))).toBe(false);
    expect(isTrackLocallyPlayable(null)).toBe(false);
  });
});
