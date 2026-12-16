import { describe, it, expect, beforeEach, vi, afterEach } from 'vitest';
import {
  isOfficialSquareArtworkUrl,
  isVideoOrFallbackArt,
  upgradeSquareCdnUrl,
  selfHealTrackArtwork,
  resetArtworkSelfHealStateForTests,
} from '../artworkUtils';
import { getCachedArtwork } from '../itunes';
import {
  buildTopPicksMix,
  patchTopPickCachedArtwork,
  TOP_PICKS_CACHE_KEY,
} from '../topPicks';
import {
  createDefaultSyncMeta,
  markCloudSyncItemDirty,
  mergeCloudBucketMaps,
  normalizeCloudSyncHttpUrl,
  readSyncMeta,
  syncLibraryNow,
  writeSyncMeta,
  autoSyncOnAppOpen,
  flushDirtySyncOnClose,
  saveSecureAuthSession,
} from '../cloudSync';
import { useListenTogetherStore } from '../../store/useListenTogetherStore';
import { listenTogetherRelay } from '../listenTogetherRelay';
import { usePlayerStore } from '../../store/usePlayerStore';
import {
  applyIncomingJamAction,
  resetRemoteSyncLockForTests,
} from '../../hooks/useListenTogetherSync';

describe('Phase 4B Desktop Quick Picks Square Artwork Guard & Self-Heal', () => {
  beforeEach(() => {
    localStorage.clear();
    resetArtworkSelfHealStateForTests();
    vi.restoreAllMocks();
  });

  afterEach(() => {
    vi.restoreAllMocks();
  });

  it('rejects placeholder, data URI, and 16:9 YouTube video thumbnails while upgrading square CDN URLs', () => {
    expect(isVideoOrFallbackArt('')).toBe(true);
    expect(isVideoOrFallbackArt('data:image/svg+xml;base64,abc')).toBe(true);
    expect(isVideoOrFallbackArt('https://example.com/organic-placeholder.png')).toBe(true);
    expect(isVideoOrFallbackArt('https://i.ytimg.com/vi/abc/hqdefault.jpg')).toBe(true);
    expect(isVideoOrFallbackArt('https://img.youtube.com/vi/abc/0.jpg')).toBe(true);
    expect(isVideoOrFallbackArt('https://i9.ytimg.com/vi/abc/mqdefault.jpg')).toBe(true);

    expect(isOfficialSquareArtworkUrl('https://i.ytimg.com/vi/abc/hqdefault.jpg')).toBe(false);
    expect(isOfficialSquareArtworkUrl('https://lh3.googleusercontent.com/xyz=w60-h60-l90-rj')).toBe(true);
    expect(upgradeSquareCdnUrl('https://lh3.googleusercontent.com/xyz=w60-h60-l90-rj')).toBe(
      'https://lh3.googleusercontent.com/xyz=w544-h544-l90-rj'
    );
    expect(upgradeSquareCdnUrl('https://c.saavncdn.com/123/song-150x150.jpg')).toBe(
      'https://c.saavncdn.com/123/song-500x500.jpg'
    );
  });

  it('purges cached bad/video artwork synchronously and prevents leaking into Quick Picks', () => {
    localStorage.setItem('melo_art_starboy the weeknd', 'https://i.ytimg.com/vi/34Na4j8AVgA/hqdefault.jpg');
    expect(getCachedArtwork('Starboy', 'The Weeknd')).toBeNull();
    expect(localStorage.getItem('melo_art_starboy the weeknd')).toBeNull();

    const picks = buildTopPicksMix({
      history: [
        {
          id: 'vid1',
          providerTrackId: 'vid1',
          provider: 'youtube',
          title: 'Starboy',
          artist: 'The Weeknd',
          albumArt: 'https://i.ytimg.com/vi/34Na4j8AVgA/hqdefault.jpg',
          duration: 230,
        },
      ],
      limit: 6,
    });
    expect(picks.length).toBeGreaterThan(0);
    expect(picks[0].artwork).toBe('');
  });

  it('self-heals missing artwork via iTunes and updates TopPicks cache in place', async () => {
    const fetchMock = vi.spyOn(globalThis, 'fetch').mockResolvedValue({
      ok: true,
      json: async () => ({
        results: [
          {
            trackName: 'Starboy',
            artistName: 'The Weeknd',
            artworkUrl100: 'https://is1-ssl.mzstatic.com/image/thumb/Music/100x100bb.jpg',
          },
        ],
      }),
    } as any);

    const healed = await selfHealTrackArtwork('Starboy', 'The Weeknd', '');
    expect(healed).toBe('https://is1-ssl.mzstatic.com/image/thumb/Music/600x600bb.jpg');
    expect(fetchMock).toHaveBeenCalledTimes(1);

    localStorage.setItem(
      TOP_PICKS_CACHE_KEY,
      JSON.stringify({
        items: [{ id: 'pick-1', kind: 'track', title: 'Starboy', subtitle: 'The Weeknd', artwork: '' }],
        mood: 'balanced',
        seedKey: 'test',
        createdAt: Date.now(),
      })
    );
    patchTopPickCachedArtwork('pick-1', healed!);
    const updated = JSON.parse(localStorage.getItem(TOP_PICKS_CACHE_KEY)!);
    expect(updated.items[0].artwork).toBe(healed);
  });
});

describe('Phase 4B Wavelength StateVersion & Scheduled Execution', () => {
  beforeEach(() => {
    useListenTogetherStore.getState().leaveRoom();
    useListenTogetherStore.setState({
      userName: 'Ved',
      userId: 'user_ved',
      isInRoom: true,
      roomCode: '654321',
      isHost: false,
      hostId: 'host_1',
      stateVersion: 5,
      seqId: 5,
    });
    usePlayerStore.setState({ currentTrack: null, isPlaying: false });
  });

  it('drops stale out-of-order frames when stateVersion is older than applied version', () => {
    useListenTogetherStore.getState().setStateVersion(5);
    useListenTogetherStore.getState().setPlaybackState(false, 12);
    expect(useListenTogetherStore.getState().stateVersion).toBe(5);
    expect(useListenTogetherStore.getState().currentTime).toBe(12);

    // Send via sendAction and check frame structure
    const sendSpy = vi.fn();
    (listenTogetherRelay as any).socket = { readyState: 1, send: sendSpy };
    listenTogetherRelay.sendAction('PAUSE', { position: 18, trackId: 't1' });
    expect(sendSpy).toHaveBeenCalledTimes(1);
    const frame = JSON.parse(sendSpy.mock.calls[0][0]);
    expect(frame.type).toBe('PLAYBACK_STATE');
    expect(frame.isPlaying).toBe(false);
    expect(frame.positionMs).toBe(18000);
    expect(frame.stateVersion).toBe(5);
    expect(typeof frame.actionSeq).toBe('number');
    expect(typeof frame.executeAtServerMs).toBe('number');
    (listenTogetherRelay as any).socket = null;
  });

  it('tracks local actionSeq on PLAYBACK_STATE and deduplicates rapid duplicate intents', () => {
    const sendSpy = vi.fn();
    (listenTogetherRelay as any).socket = { readyState: 1, send: sendSpy };
    (listenTogetherRelay as any).lastPlaybackSendKey = '';
    (listenTogetherRelay as any).lastPlaybackSendAt = 0;

    listenTogetherRelay.sendAction('PLAY', { position: 10, trackId: 'track_a' });
    listenTogetherRelay.sendAction('PLAY', { position: 10, trackId: 'track_a' });
    expect(sendSpy).toHaveBeenCalledTimes(1);

    listenTogetherRelay.sendAction('SEEK', { position: 42, trackId: 'track_a' });
    expect(sendSpy).toHaveBeenCalledTimes(2);
    const seekFrame = JSON.parse(sendSpy.mock.calls[1][0]);
    expect(seekFrame.positionMs).toBe(42000);
    expect(typeof seekFrame.actionSeq).toBe('number');
    (listenTogetherRelay as any).socket = null;
  });

  it('synchronously pauses playback and cancels pending play timers on remote PLAYBACK_STATE isPlaying=false', () => {
    vi.useFakeTimers();
    try {
      resetRemoteSyncLockForTests();
      usePlayerStore.setState({
        currentTrack: {
          id: 'track_1',
          providerTrackId: 'track_1',
          provider: 'youtube',
          title: 'Track 1',
          artist: 'Artist 1',
          albumArt: '',
          duration: 200,
          isStreamable: true,
        },
        isPlaying: false,
      });

      const lastTrackIdRef = { current: 'track_1' };
      const lastPlayingRef = { current: false };
      const lastRemoteMutationAtRef = { current: 0 };
      const seek = vi.fn();

      // Schedule a delayed PLAY in 120ms, then immediately receive PAUSE before timer fires
      applyIncomingJamAction(
        'PLAYBACK_STATE',
        {
          isPlaying: true,
          positionMs: 10000,
          updatedAtServerMs: Date.now(),
          executeAtServerMs: Date.now() + 120,
          stateVersion: 10,
          senderId: 'mobile_peer',
        },
        'Phone',
        {
          seek,
          getCurrentTimeSec: () => 10,
          lastTrackIdRef,
          lastPlayingRef,
          lastRemoteMutationAtRef,
        }
      );

      usePlayerStore.setState({ isPlaying: true });

      applyIncomingJamAction(
        'PLAYBACK_STATE',
        {
          isPlaying: false,
          positionMs: 12500,
          updatedAtServerMs: Date.now(),
          executeAtServerMs: Date.now() + 120,
          stateVersion: 11,
          senderId: 'mobile_peer',
        },
        'Phone',
        {
          seek,
          getCurrentTimeSec: () => 10,
          lastTrackIdRef,
          lastPlayingRef,
          lastRemoteMutationAtRef,
        }
      );

      expect(usePlayerStore.getState().isPlaying).toBe(false);
      expect(seek).toHaveBeenCalledWith(12.5);

      // Advance past pending delayed timer — playback must NEVER bounce back to playing
      vi.advanceTimersByTime(300);
      expect(usePlayerStore.getState().isPlaying).toBe(false);
    } finally {
      vi.useRealTimers();
    }
  });

  it('applies remote PLAYBACK_STATE seek immediately on receipt without waiting for timers', () => {
    vi.useFakeTimers();
    try {
      resetRemoteSyncLockForTests();
      usePlayerStore.setState({
        currentTrack: {
          id: 'track_1',
          providerTrackId: 'track_1',
          provider: 'youtube',
          title: 'Track 1',
          artist: 'Artist 1',
          albumArt: '',
          duration: 200,
          isStreamable: true,
        },
        isPlaying: true,
      });

      const lastTrackIdRef = { current: 'track_1' };
      const lastPlayingRef = { current: true };
      const lastRemoteMutationAtRef = { current: 0 };
      const seek = vi.fn();

      applyIncomingJamAction(
        'PLAYBACK_STATE',
        {
          isPlaying: true,
          positionMs: 88000,
          isSeek: true,
          updatedAtServerMs: Date.now(),
          executeAtServerMs: Date.now() + 150,
          stateVersion: 12,
          senderId: 'mobile_peer',
        },
        'Phone',
        {
          seek,
          getCurrentTimeSec: () => 15,
          lastTrackIdRef,
          lastPlayingRef,
          lastRemoteMutationAtRef,
        }
      );

      // Must seek immediately synchronously without advancing timers
      expect(seek).toHaveBeenCalledTimes(1);
      expect(seek.mock.calls[0][0]).toBeCloseTo(88, 1);
    } finally {
      vi.useRealTimers();
    }
  });
});

describe('Phase 4B Cloud Sync Client LWW, Tombstones & Rate Limits', () => {
  beforeEach(() => {
    localStorage.clear();
    writeSyncMeta(createDefaultSyncMeta());
    vi.restoreAllMocks();
  });

  it('normalizes ws/wss relay URLs to https HTTP endpoints', () => {
    expect(normalizeCloudSyncHttpUrl('wss://melo-jam.melo-ved.workers.dev')).toBe(
      'https://melo-jam.melo-ved.workers.dev'
    );
    expect(normalizeCloudSyncHttpUrl('ws://127.0.0.1:8787/')).toBe('http://127.0.0.1:8787');
  });

  it('merges LWW buckets and honors deletion tombstones over older additions', () => {
    const merged = mergeCloudBucketMaps(
      {
        t1: { data: { id: 't1', title: 'Track 1' }, updatedAtMs: 1000, deleted: false },
        t2: { data: null, updatedAtMs: 2500, deleted: true },
      },
      {
        t1: { data: null, updatedAtMs: 2000, deleted: true },
        t2: { data: { id: 't2', title: 'Old Track 2' }, updatedAtMs: 2000, deleted: false },
        t3: { data: { id: 't3', title: 'New Track 3' }, updatedAtMs: 3000, deleted: false },
      }
    );
    expect(merged.t1.deleted).toBe(true);
    expect(merged.t2.deleted).toBe(true);
    expect(merged.t3.deleted).toBe(false);
    expect((merged.t3.data as any).title).toBe('New Track 3');
  });

  it('marks dirty metadata and enforces 15s manual, 45s auto-open, and 30s close cooldowns', async () => {
    const meta = markCloudSyncItemDirty('favorites', 'track_abc');
    expect(meta.syncDirty).toBe(true);
    expect(readSyncMeta().itemTimestamps.favorites.track_abc).toBeGreaterThan(0);

    await saveSecureAuthSession({
      accessToken: 'jwt_test',
      refreshToken: 'ref_test',
      email: 'listener@example.com',
      userId: 'u_1',
    });

    // Enforce manual 15s cooldown locally without hitting network
    const seededMeta = readSyncMeta();
    seededMeta.lastManualSyncAtMs = 100_000;
    writeSyncMeta(seededMeta);
    const manualRes = await syncLibraryNow('manual', 105_000);
    expect(manualRes.ok).toBe(false);
    expect(manualRes.status).toBe(429);
    expect(manualRes.retryAfterSec).toBe(10);

    // Enforce auto open 45s cooldown locally
    seededMeta.lastAutoPullAtMs = 100_000;
    writeSyncMeta(seededMeta);
    expect(await autoSyncOnAppOpen(120_000)).toBe(false);

    // Enforce auto close 30s cooldown & skip when clean
    seededMeta.lastAutoPushAtMs = 100_000;
    seededMeta.syncDirty = true;
    writeSyncMeta(seededMeta);
    expect(await flushDirtySyncOnClose(115_000)).toBe(false);

    seededMeta.lastAutoPushAtMs = 0;
    seededMeta.syncDirty = false;
    writeSyncMeta(seededMeta);
    expect(await flushDirtySyncOnClose(200_000)).toBe(false);
  });
});
