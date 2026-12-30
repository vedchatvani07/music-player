import { describe, it, expect, vi } from 'vitest';
import { hasActiveCollab, collabPillLabel, saveLocalCollabMeta, getLocalActiveCollab, markLocalCollabEndedMeta } from './collabState';
import {
  normalizeLyricsTitle,
  normalizeExactArtist,
  extractPrimaryArtist,
  passesStrictValidation,
  parseTtmlToLrc,
  parseLrcText,
  SlidingWindowRateLimiter,
  LyricsWaterfall,
} from './lyricsWaterfall';
import {
  normalizeFreshLanguage,
  buildLanguagePills,
  buildGenrePills,
  shouldShowDhh,
  resetGenreForLanguage,
  regionForLanguage,
  buildExclusionKeys,
  isExcludedFromFresh,
  trackFingerprint,
  passesEnglishConstraint,
  buildFreshQueries,
  FreshFindsService,
} from './freshFinds';
import {
  ConsecutiveFailureBreaker,
  ProviderCooldownStore,
  InnerTubeClientRotator,
  InFlightResolver,
  resolveSequentially,
  StallWatchdog,
  NetworkTransportRegistry,
  computeRampVolume,
  shouldApplyVolume,
  isRecoverableMediaStatus,
  isStreamUrlFresh,
  getStandbyLookaheadSeconds,
  PLAYBACK_INTERRUPTED_MESSAGE,
  LOSSLESS_ADDON_COOLDOWN_MS,
} from './playbackResilience';
import {
  resolveRedirects,
  normalizeAppleMusicUrl,
  normalizeSpotifyUrl,
  parseAppleSerializedServerData,
  extractAppleJsonLdTracks,
  parseSpotifyEmbedHtml,
  parseSpotifyEmbeddedFallback,
  fetchApplePlaylist,
  resolveImportedPlaylistTracks,
  PUBLIC_PLAYLIST_ERROR,
  type ResolvedImportCandidate,
} from './playlistImporter';
import { analyzeOsmosisTransition, isSameAlbumConsecutive } from './osmosisEngine';
import { LrclibLyricsProvider } from './providers/LrclibLyricsProvider';

function memoryStorage() {
  const data = new Map<string, string>();
  return {
    getItem: (k: string) => (data.has(k) ? data.get(k)! : null),
    setItem: (k: string, v: string) => {
      data.set(k, v);
    },
  };
}

describe('Task 1 collab pills', () => {
  it('treats memberCount 1 active/null as collaborative and hides ended', () => {
    expect(hasActiveCollab({ collabId: 'pl-1', status: 'active' })).toBe(true);
    expect(hasActiveCollab({ collabId: 'pl-1', status: null })).toBe(true);
    expect(hasActiveCollab({ collabId: 'pl-1', status: 'ended' })).toBe(false);
    expect(hasActiveCollab({ collabId: '   ', status: 'active' })).toBe(false);
    expect(collabPillLabel(1)).toBe('Collab · 1');
    expect(collabPillLabel(0)).toBe('Collab · 1');
  });

  it('persists local metadata immediately and clears on end', () => {
    const store = memoryStorage();
    (globalThis as any).localStorage = store;
    saveLocalCollabMeta({ playlistId: 'pl-2', status: null, memberCount: 1, updatedAt: 0 });
    expect(getLocalActiveCollab('pl-2')?.memberCount).toBe(1);
    markLocalCollabEndedMeta('pl-2');
    expect(getLocalActiveCollab('pl-2')).toBeNull();
  });
});

describe('Task 2 lyrics waterfall', () => {
  it('normalizes metadata for exact and primary search', () => {
    expect(normalizeLyricsTitle('Starboy (Official Video) [Remastered]')).toBe('Starboy');
    expect(normalizeExactArtist('The Weeknd feat. Daft Punk')).toBe('The Weeknd');
    expect(extractPrimaryArtist('The Weeknd, Daft Punk')).toBe('The Weeknd');
    expect(passesStrictValidation({ title: 'Starboy', duration: 230, candidateTitle: 'Starboy', candidateArtist: 'The Weeknd', candidateDuration: 234 })).toBe(true);
    expect(passesStrictValidation({ title: 'Starboy', duration: 230, candidateTitle: 'Starboy', candidateArtist: 'The Weeknd', candidateDuration: 236 })).toBe(false);
  });

  it('parses TTML into synced LRC timestamps', () => {
    const ttml = `<tt><body><div><p begin="00:01.50">Hello <span>world</span></p><p begin="00:05.000">Second line</p></div></body></tt>`;
    const lrc = parseTtmlToLrc(ttml);
    expect(lrc).toContain('[00:01.50]Hello world');
    expect(lrc).toContain('[00:05.00]Second line');
    expect(parseLrcText(lrc).length).toBe(2);
  });

  it('enforces 25 req/min token bucket', () => {
    let now = 0;
    const limiter = new SlidingWindowRateLimiter(25, 60_000, () => now);
    for (let i = 0; i < 25; i++) expect(limiter.tryAcquire()).toBe(true);
    expect(limiter.tryAcquire()).toBe(false);
    now = 60_001;
    expect(limiter.tryAcquire()).toBe(true);
  });

  it('tier 1 synced stops immediately and attributes source', async () => {
    const calls: string[] = [];
    const fetchMock = vi.fn(async (url: string) => {
      calls.push(url);
      if (url.startsWith('https://lrclib.net/api/get')) {
        return new Response(JSON.stringify({ trackName: 'Starboy', artistName: 'The Weeknd', duration: 230, syncedLyrics: '[00:01.00]Hello\n[00:04.00]World', submitter: 'tester' }), { status: 200 });
      }
      return new Response('{}', { status: 404 });
    });
    const wf = new LyricsWaterfall(fetchMock as any);
    const result = await wf.fetchLyrics({ title: 'Starboy (Official Video)', artist: 'The Weeknd feat. Daft Punk', duration: 230, trackId: 't1' });
    expect(result?.source).toBe('lrclib');
    expect(result?.submitter).toBe('tester');
    expect(result?.isLineSynced).toBe(true);
    expect(result?.lyrics.length).toBe(2);
    expect(calls.length).toBeGreaterThanOrEqual(1);
    expect(calls.some((u) => u.startsWith('https://lrclib.net/api/get'))).toBe(true);
  });

  it('keeps plain LRCLIB fallback and upgrades via Unison TTML', async () => {
    const fetchMock = vi.fn(async (url: string) => {
      if (url.startsWith('https://lrclib.net/api/get')) {
        return new Response(JSON.stringify({ trackName: 'Song', artistName: 'Artist', duration: 200, plainLyrics: 'plain line' }), { status: 200 });
      }
      if (url.startsWith('https://unison.mrbot.uk')) {
        return new Response(JSON.stringify({ data: { ttml: '<p begin="00:02.00">Timed line</p>', submitter: 'u' } }), { status: 200 });
      }
      return new Response('{}', { status: 404 });
    });
    const wf = new LyricsWaterfall(fetchMock as any);
    const result = await wf.fetchLyrics({ title: 'Song', artist: 'Artist', duration: 200, videoId: 'vid12345678' });
    expect(result?.source).toBe('unison');
    expect(result?.isLineSynced).toBe(true);
    expect(result?.lyrics[0].text).toBe('Timed line');
  });

  it('falls back to plain when no synced source exists and negatives cache misses', async () => {
    let calls = 0;
    const fetchMock = vi.fn(async (url: string) => {
      calls++;
      if (url.startsWith('https://lrclib.net/api/get')) {
        return new Response(JSON.stringify({ trackName: 'Song', artistName: 'Artist', duration: 200, plainLyrics: 'only plain' }), { status: 200 });
      }
      return new Response('{}', { status: 404 });
    });
    const wf = new LyricsWaterfall(fetchMock as any);
    const result = await wf.fetchLyrics({ title: 'Plain Song', artist: 'Plain Artist', duration: 200 });
    expect(result?.source).toBe('lrclib');
    expect(result?.isLineSynced).toBe(false);
    const callsAfter = calls;
    expect(await wf.fetchLyrics({ title: 'Miss', artist: 'Nobody', duration: 111 })).toBeNull();
    const missCalls = calls;
    expect(await wf.fetchLyrics({ title: 'Miss', artist: 'Nobody', duration: 111 })).toBeNull();
    expect(calls).toBe(missCalls);
    expect(callsAfter).toBeGreaterThan(0);
  });

  it('provider facade parses LRC', () => {
    expect(LrclibLyricsProvider.parseLrc('[00:01.00]Hi').length).toBe(1);
  });
});

describe('Task 3 Fresh Finds', () => {
  it('builds onboarding language pills without redundant All for one language', () => {
    expect(buildLanguagePills(['english'])).toEqual(['English']);
    expect(buildLanguagePills(['hindi', 'english'])).toEqual(['All', 'Hindi', 'English']);
    expect(normalizeFreshLanguage('K-Pop')).toBe('korean');
  });

  it('shows DHH only for Indian languages and resets to Mix on English', () => {
    expect(buildGenrePills('English', ['hindi', 'english'])).not.toContain('DHH');
    expect(shouldShowDhh('Hindi', ['hindi'])).toBe(true);
    expect(buildGenrePills('All', ['hindi', 'english'])).toContain('DHH');
    expect(resetGenreForLanguage('English', 'DHH', ['hindi'])).toBe('Mix');
    expect(resetGenreForLanguage('Hindi', 'DHH', ['hindi'])).toBe('DHH');
  });

  it('routes English with gl US/en and skips JioSaavn; excludes by dual keys', async () => {
    expect(regionForLanguage('english')).toEqual({ gl: 'US', hl: 'en', skipJioSaavn: true, indian: false });
    const innerCalls: Array<{ q: string; gl: string; hl: string }> = [];
    const jioCalls: string[] = [];
    const storage = memoryStorage();
    const service = new FreshFindsService({
      storage,
      now: () => 1000,
      searchInnerTube: async (q, o) => {
        innerCalls.push({ q, ...o });
        return [
          { id: 'excluded-id', title: 'Known Song', artist: 'Known', duration: 200, source: 'youtube' },
          { id: 'fp-same', title: 'Fingerprint Song (Remastered)', artist: 'Band', duration: 200, source: 'youtube' },
          { id: 'bolly-1', title: 'Bollywood Item', artist: 'Some Artist', duration: 200, source: 'youtube' },
          { id: 'ok-1', title: 'Fresh Indie Track', artist: 'New Band', duration: 200, source: 'youtube' },
          { id: 'junk-1', title: 'Fresh Indie Track slowed reverb', artist: 'New Band', duration: 200, source: 'youtube' },
        ];
      },
      searchJioSaavn: async (q) => {
        jioCalls.push(q);
        return [{ id: 'jio-1', title: 'Fresh Jio Track', artist: 'Artist', duration: 200, source: 'jiosaavn' }];
      },
    });
    const keys = buildExclusionKeys({
      favorites: [{ id: 'excluded-id', title: 'Other', artist: 'Other' }],
      playlists: [{ id: 'p1', title: 'Fingerprint Song', artist: 'Band' }],
      history: [{ id: 'h1', title: 'Played Twice', artist: 'X', playCount: 2 }],
    });
    expect(isExcludedFromFresh({ id: 'excluded-id' }, keys)).toBe(true);
    expect(isExcludedFromFresh({ title: 'Fingerprint Song', artist: 'Band' }, keys)).toBe(true);
    expect(isExcludedFromFresh({ title: 'Played Twice', artist: 'X' }, keys)).toBe(true);
    expect(trackFingerprint({ title: 'A (Live)', artist: 'B feat. C' })).toBe('a|b');

    const out = await service.generate({
      languages: ['english'],
      activeLanguage: 'English',
      genre: 'Mix',
      exclusionKeys: keys,
      favoriteArtists: ['Seed Artist'],
      rotation: 3,
      limit: 10,
    });
    expect(jioCalls.length).toBe(0);
    expect(innerCalls.length).toBeGreaterThan(0);
    expect(innerCalls.every((c) => c.gl === 'US' && c.hl === 'en')).toBe(true);
    expect(out.map((t) => t.id)).toEqual(['ok-1']);
    expect(service.readRing().length).toBe(1);
    expect(passesEnglishConstraint({ title: 'Bollywood Song', artist: 'X', source: 'youtube' })).toBe(false);
    expect(passesEnglishConstraint({ title: 'शीर्षक', artist: 'X', source: 'youtube' })).toBe(false);
  });

  it('blends taste-adjacent and rotating discovery queries', () => {
    const q = buildFreshQueries({ language: 'english', genre: 'Indie', favoriteArtists: ['Phoebe Bridgers'], rotation: 2 });
    expect(q.some((x) => x.includes('Phoebe Bridgers'))).toBe(true);
    expect(q.some((x) => x.includes('indie'))).toBe(true);
    expect(q.length).toBeLessThanOrEqual(3);
  });

  it('ring buffer caps at 60', () => {
    const storage = memoryStorage();
    const service = new FreshFindsService({ storage, searchInnerTube: async () => [] });
    service.pushRing(Array.from({ length: 70 }, (_, i) => ({ id: `t${i}`, title: `T${i}`, artist: 'A', duration: 200 })));
    expect(service.readRing().length).toBe(60);
    expect(service.readRing()[0].id).toBe('t10');
  });
});

describe('Task 4 osmosis & play next', () => {
  it('applies same-album beat-aligned crossfade matching mobile', () => {
    const a = { id: 'a', title: 'A', artist: 'X', album: 'Album (Deluxe)', duration: 200, bpm: 120 } as any;
    const b = { id: 'b', title: 'B', artist: 'X', album: 'Album', duration: 200, bpm: 120 } as any;
    expect(isSameAlbumConsecutive(a, b)).toBe(true);
    const plan = analyzeOsmosisTransition({ currentTrack: a, nextTrack: b, mode: 'osmosis', timedCrossfadeSeconds: 5 });
    expect(plan.reason).toBe('osmosisBeatAligned');
    expect(plan.useCrossfade).toBe(true);
    expect(plan.overlapSec).toBeGreaterThan(0);
  });
});

describe('Task 5 playback resilience', () => {
  it('trips after 2 failures and resets after >=2s real audio', () => {
    const b = new ConsecutiveFailureBreaker();
    expect(b.recordFailure().tripped).toBe(false);
    const second = b.recordFailure();
    expect(second.tripped).toBe(true);
    expect(second.message).toBe(PLAYBACK_INTERRUPTED_MESSAGE);
    b.recordAudioProgress(1999);
    expect(b.consecutiveFailures).toBe(2);
    b.recordAudioProgress(2000);
    expect(b.consecutiveFailures).toBe(0);
  });

  it('caps cooldowns 30-60s with 45s lossless addon and clears them', () => {
    let now = 0;
    const store = new ProviderCooldownStore(() => now);
    store.put('jiosaavn', 5_000);
    expect(store.isCoolingDown('jiosaavn')).toBe(true);
    now = 30_000;
    expect(store.isCoolingDown('jiosaavn')).toBe(false);
    store.putLosslessAddon();
    now += LOSSLESS_ADDON_COOLDOWN_MS - 1;
    expect(store.isCoolingDown('lossless_addon')).toBe(true);
    now += 1;
    expect(store.isCoolingDown('lossless_addon')).toBe(false);
    store.put('a');
    store.clearAll();
    expect(store.isCoolingDown('a')).toBe(false);
  });

  it('rotates InnerTube client with 90s cooldown only on failing client', () => {
    let now = 0;
    const cooldowns = new ProviderCooldownStore(() => now);
    const rotator = new InnerTubeClientRotator(['WEB_REMIX', 'ANDROID_MUSIC', 'IOS_MUSIC'], cooldowns, () => now);
    expect(rotator.isRetryableStatus(403)).toBe(true);
    expect(rotator.isRetryableStatus(429)).toBe(true);
    expect(rotator.isRetryableStatus(200, 'UNPLAYABLE')).toBe(true);
    expect(rotator.isRetryableStatus(200, 'LOGIN_REQUIRED')).toBe(true);
    expect(rotator.getActiveClient()).toBe('WEB_REMIX');
    const next = rotator.markFailure('WEB_REMIX');
    expect(next).not.toBe('WEB_REMIX');
    expect(cooldowns.isCoolingDown('WEB_REMIX')).toBe(true);
    expect(cooldowns.isCoolingDown('ANDROID_MUSIC')).toBe(false);
    now = 90_000;
    expect(cooldowns.isCoolingDown('WEB_REMIX')).toBe(false);
    rotator.resetCooldowns();
    expect(cooldowns.isCoolingDown('ANDROID_MUSIC')).toBe(false);
  });

  it('dedupes in-flight resolves and runs providers sequentially with timeout', async () => {
    const resolver = new InFlightResolver();
    let calls = 0;
    const factory = () => new Promise<string>((resolve) => setTimeout(() => { calls++; resolve('url'); }, 20));
    const [a, b] = await Promise.all([resolver.resolve('track1', factory), resolver.resolve('track1', factory)]);
    expect(a).toBe('url');
    expect(b).toBe('url');
    expect(calls).toBe(1);

    const order: string[] = [];
    let releaseSlow: ((v: string | null) => void) | null = null;
    const result = await resolveSequentially<string>([
      { name: 'p1', resolve: () => { order.push('p1'); return Promise.resolve(null); } },
      { name: 'p2', resolve: () => { order.push('p2'); return new Promise((r) => { releaseSlow = r; }); } },
      { name: 'p3', resolve: () => { order.push('p3'); return Promise.resolve('ok'); } },
    ], { timeoutMs: 25 });
    expect(result.value).toBe('ok');
    expect(order).toEqual(['p1', 'p2', 'p3']);
    expect(result.errors.some((e) => e.includes('timeout'))).toBe(true);
  });

  it('resetNetworkTransport runs resetters and generators', () => {
    const reg = new NetworkTransportRegistry();
    let resets = 0;
    let gens = 0;
    reg.register(() => resets++);
    reg.registerGenerator(() => gens++);
    reg.resetNetworkTransport();
    reg.resetNetworkTransport();
    expect(reg.resetCount).toBe(2);
    expect(resets).toBe(2);
    expect(gens).toBe(2);
  });

  it('stall watchdog fires at 6s initial and 8s mid-track with max 2 recoveries', async () => {
    let now = 0;
    const recoveries: number[] = [];
    let exhausted = 0;
    const wd = new StallWatchdog((a) => { recoveries.push(a); }, () => { exhausted++; }, () => now);
    const base = { currentTimeSec: 0, isPlaying: true, hasTrack: true };
    wd.sample({ ...base, now });
    now = 5999;
    expect(wd.sample({ ...base, now })).toBe(false);
    now = 6000;
    expect(wd.sample({ ...base, now })).toBe(true);
    expect(recoveries).toEqual([1]);
    wd.reset();
    // mid-track
    wd.sample({ ...base, currentTimeSec: 30, isMidTrack: true, now: 10000 });
    now = 17999;
    expect(wd.sample({ ...base, currentTimeSec: 30, isMidTrack: true, now })).toBe(false);
    now = 18000;
    expect(wd.sample({ ...base, currentTimeSec: 30, isMidTrack: true, now })).toBe(true);
    expect(recoveries).toEqual([1, 1]);
    wd.reset();
    wd.sample({ ...base, now: 30000 });
    now = 36000;
    expect(wd.sample({ ...base, now })).toBe(true);
    now = 42000;
    expect(wd.sample({ ...base, now })).toBe(true);
    now = 48000;
    expect(wd.sample({ ...base, now })).toBe(false);
    expect(exhausted).toBe(1);
  });

  it('validates TTL, volume ramp, statuses, lookahead', () => {
    expect(isStreamUrlFresh(0, 15 * 60 * 1000 - 1)).toBe(true);
    expect(isStreamUrlFresh(0, 15 * 60 * 1000)).toBe(false);
    expect(computeRampVolume(0.5, 0, 1)).toBeCloseTo(0.5);
    expect(shouldApplyVolume(0.5, 0.509)).toBe(false);
    expect(shouldApplyVolume(0.5, 0.51)).toBe(true);
    expect(isRecoverableMediaStatus(403)).toBe(true);
    expect(isRecoverableMediaStatus(410)).toBe(true);
    expect(isRecoverableMediaStatus(404)).toBe(false);
    expect(getStandbyLookaheadSeconds({ isLocal: false, crossfadeSeconds: 5, remainingSeconds: 20 })).toBe(true);
    expect(getStandbyLookaheadSeconds({ isLocal: false, crossfadeSeconds: 5, remainingSeconds: 21 })).toBe(false);
    expect(getStandbyLookaheadSeconds({ isLocal: true, crossfadeSeconds: 5, remainingSeconds: 7 })).toBe(true);
  });
});

describe('Task 6 playlist importer', () => {
  it('normalizes Apple URLs with storefront default us, pl. prefix and strips query', () => {
    const a = normalizeAppleMusicUrl('https://music.apple.com/playlist/My%20Mix/pl.u-abc123?l=en')!;
    expect(a.storefront).toBe('us');
    expect(a.id).toBe('pl.u-abc123');
    expect(a.canonicalUrl).not.toContain('?');
    const b = normalizeAppleMusicUrl('https://music.apple.com/in/playlist/Test/pl.12345?ls=1')!;
    expect(b.storefront).toBe('in');
    expect(b.id).toBe('pl.12345');
  });

  it('normalizes Spotify regional/embed/query URLs and URIs', () => {
    const s = normalizeSpotifyUrl('https://open.spotify.com/intl-en/embed/playlist/37i9dQZF1DXcBWIGoYBM5M?si=abc')!;
    expect(s.id).toBe('37i9dQZF1DXcBWIGoYBM5M');
    expect(normalizeSpotifyUrl('spotify:playlist:37i9dQZF1DXcBWIGoYBM5M')?.id).toBe('37i9dQZF1DXcBWIGoYBM5M');
  });

  it('follows redirects', async () => {
    const fetchMock = vi.fn(async (url: string) => {
      if (url === 'https://spoti.fi/abc') return new Response(null, { status: 302, headers: { location: 'https://open.spotify.com/playlist/37i9dQZF1DXcBWIGoYBM5M' } });
      return new Response('ok', { status: 200 });
    });
    const final = await resolveRedirects('https://spoti.fi/abc', fetchMock as any);
    expect(final).toBe('https://open.spotify.com/playlist/37i9dQZF1DXcBWIGoYBM5M');
  });

  it('extracts ALL trackLockups from array and object serialized-server-data roots in order', () => {
    const mk = (id: string, title: string) => ({ trackLockup: { id, songName: title, artistName: 'Artist', durationInMillis: 200000 } });
    const html = `
      <script type="application/json" id="serialized-server-data">${JSON.stringify([{ data: { sections: [{ items: [mk('1', 'One'), mk('2', 'Two')] }, { items: [mk('2', 'Two'), mk('3', 'Three')] }] } }])}</script>
      <script type="application/json" id="serialized-server-data">${JSON.stringify({ data: { sections: [{ items: [mk('4', 'Four')] }] } })}</script>
    `;
    const tracks = parseAppleSerializedServerData(html);
    expect(tracks.map((t) => t.title)).toEqual(['One', 'Two', 'Three', 'Four']);
  });

  it('amp-api pagination appends limit=100 and loops next up to 5 pages', async () => {
    const lockup = (i: number) => `<script type="application/json" id="serialized-server-data">${JSON.stringify([{ trackLockup: { id: 'only', songName: 'Only One', artistName: 'A' } }])}</script>`;
    const html = `<html><head><title>My Playlist</title></head><body>
      <meta property="og:title" content="My Playlist - Apple Music">
      ${lockup(1)}
      <script src="/assets/index~abc123.js"></script>
    </body></html>`;
    const jwt = 'eyJhbGciOiJFUzI1NiIsInR5cCI6IkpXVCJ9.' + 'a'.repeat(40);
    const requests: string[] = [];
    const fetchMock = vi.fn(async (url: string) => {
      if (url.includes('music.apple.com/us/playlist')) return new Response(html, { status: 200 });
      if (url.endsWith('.js')) return new Response(`const t="${jwt}";`, { status: 200 });
      if (url.startsWith('https://amp-api.music.apple.com')) {
        requests.push(url);
        const page = requests.length;
        const data = Array.from({ length: 100 }, (_, i) => ({ id: `p${page}-${i}`, attributes: { name: `Song ${page}-${i}`, artistName: 'A', durationInMillis: 200000 } }));
        const next = page < 7 ? `/v1/catalog/us/playlists/pl.123/tracks?offset=${page * 100}` : null;
        return new Response(JSON.stringify({ data, next }), { status: 200 });
      }
      return new Response('{}', { status: 404 });
    });
    const result = await fetchApplePlaylist({ url: 'https://music.apple.com/us/playlist/test/pl.123', fetchImpl: fetchMock as any });
    expect(requests.length).toBe(5);
    expect(requests.every((u) => u.includes('limit=100'))).toBe(true);
    expect(result.tracks.length).toBe(500);
  });

  it('extracts all Spotify embed trackList and falls back recursively', () => {
    const html = `<script id="__NEXT_DATA__" type="application/json">${JSON.stringify({ props: { pageProps: { state: { data: { entity: { name: 'My Spotify Mix', trackList: [
      { title: 'Song 1', subtitle: 'Artist 1', duration: 1000 },
      { title: 'Song 2', subtitle: 'Artist 2', duration: 2000 },
    ] } } } } } })}</script>`;
    const data = parseSpotifyEmbedHtml(html)!;
    expect(data.title).toBe('My Spotify Mix');
    expect(data.tracks.map((t) => t.title)).toEqual(['Song 1', 'Song 2']);

    const fallbackHtml = `<script type="application/json">${JSON.stringify({ a: { trackList: [{ title: 'F1', subtitle: 'A' }] }, b: { trackList: [{ title: 'F2', subtitle: 'B' }, { title: 'F3', subtitle: 'C' }] } })}</script>`;
    expect(parseSpotifyEmbeddedFallback(fallbackHtml)?.tracks.length).toBe(3);
  });

  it('rejects unreadable public playlist with clear message', async () => {
    const fetchMock = vi.fn(async (url: string) => {
      if (url.includes('/embed/')) return new Response('<html><body>Not found</body></html>', { status: 200 });
      return new Response('', { status: 404 });
    });
    await expect((async () => {
      const mod = await import('./playlistImporter');
      return mod.fetchSpotifyPlaylist({ url: 'https://open.spotify.com/playlist/37i9dQZF1DXcBWIGoYBM5M', fetchImpl: fetchMock as any });
    })()).rejects.toThrow(PUBLIC_PLAYLIST_ERROR);
  });

  it('runs max 2 workers with pacing, isolates errors, chunks every 10 and summarizes', async () => {
    const tracks = Array.from({ length: 12 }, (_, i) => ({ title: `Song ${i} (Remastered)`, artist: 'Artist feat. X', durationMs: 200000 }));
    let active = 0;
    let maxActive = 0;
    const searches: string[] = [];
    const chunks: number[] = [];
    let progressFinal = '';
    const result = await resolveImportedPlaylistTracks(tracks, {
      fetchImpl: (() => Promise.resolve(new Response())) as any,
      pacingMs: 5,
      timeoutMs: 60,
      searchInnerTube: async (query) => {
        searches.push(query);
        active += 1;
        maxActive = Math.max(maxActive, active);
        try {
          await new Promise((r) => setTimeout(r, 10));
          const num = Number(query.match(/Song (\d+)/)?.[1]);
          if (num === 3) throw new Error('miss');
          return [{ id: `id-${num}`, title: `Song ${num}`, artist: 'Artist', duration: 200 }] as ResolvedImportCandidate[];
        } finally {
          active -= 1;
        }
      },
      onChunk: (matched) => { chunks.push(matched.length); },
      onProgress: (m) => { progressFinal = m; },
    });
    expect(maxActive).toBeLessThanOrEqual(2);
    expect(searches.every((q) => q.startsWith('Song ') && !q.includes('Remastered') && !q.includes('feat'))).toBe(true);
    expect(result.matched.length).toBe(11);
    expect(result.skippedTracks.length).toBe(1);
    expect(result.summary).toBe('Imported 11 of 12 tracks (1 unavailable)');
    expect(chunks.length).toBeGreaterThanOrEqual(2);
    expect(chunks[chunks.length - 1]).toBe(11);
    expect(progressFinal).toBe('Imported 11 of 12 tracks (1 unavailable)');
  });
});
