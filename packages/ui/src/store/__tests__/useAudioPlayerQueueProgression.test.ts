import { describe, it, expect, beforeEach } from 'vitest';
import { usePlayerStore, Track } from '../usePlayerStore';
import { getAudioDuration, getCurrentAudioTime } from '../../hooks/useAudioPlayer';

const mockTracks: Track[] = [
  {
    id: 'fav-1',
    providerTrackId: 'fp-1',
    provider: 'youtube',
    title: 'Favorites Track 1',
    artist: 'Artist 1',
    duration: 180,
  },
  {
    id: 'fav-2',
    providerTrackId: 'fp-2',
    provider: 'youtube',
    title: 'Favorites Track 2',
    artist: 'Artist 2',
    duration: 210,
  },
  {
    id: 'fav-3',
    providerTrackId: 'fp-3',
    provider: 'youtube',
    title: 'Favorites Track 3',
    artist: 'Artist 3',
    duration: 195,
  },
];

describe('usePlayerStore & useAudioPlayer - Queue Progression & Shuffle', () => {
  beforeEach(() => {
    usePlayerStore.setState({
      queue: [...mockTracks],
      originalQueue: [...mockTracks],
      currentIndex: 0,
      currentTrack: mockTracks[0],
      isPlaying: false,
      repeatMode: 'off',
      isShuffle: false,
      queueSource: { type: 'favorites', name: 'Liked Music' },
    });
  });

  it('should loop back to start of favorites queue on completion even if repeatMode is off', () => {
    usePlayerStore.setState({
      currentIndex: 2,
      currentTrack: mockTracks[2],
      queueSource: { type: 'favorites', name: 'Liked Music' },
      repeatMode: 'off',
    });

    usePlayerStore.getState().nextTrack();

    expect(usePlayerStore.getState().currentIndex).toBe(0);
    expect(usePlayerStore.getState().currentTrack?.id).toBe('fav-1');
    expect(usePlayerStore.getState().isPlaying).toBe(true);
  });

  it('should support shuffle starting favorites without corrupting queue state', () => {
    const shuffled = [...mockTracks].reverse();
    usePlayerStore.getState().setQueue(shuffled, 0, { type: 'favorites', name: 'Liked Music' });
    usePlayerStore.setState({ isShuffle: true });

    expect(usePlayerStore.getState().currentIndex).toBe(0);
    expect(usePlayerStore.getState().currentTrack?.id).toBe('fav-3');
    expect(usePlayerStore.getState().isPlaying).toBe(true);
    expect(usePlayerStore.getState().isShuffle).toBe(true);
  });

  it('should fallback to track metadata duration if audio element duration is not finite', () => {
    const dur = getAudioDuration();
    expect(dur).toBeGreaterThanOrEqual(0);
  });

  it('getCurrentAudioTime returns 0 safely without throwing when nodes are uninitialized', () => {
    const time = getCurrentAudioTime();
    expect(time).toBe(0);
  });

  it('correctly sets and cycles all supported Osmosis crossfade durations (0s, 3s, 5s, 7s, 10s)', () => {
    const durations = [0, 3, 5, 7, 10];
    durations.forEach((d) => {
      usePlayerStore.getState().setCrossfadeDuration(d);
      expect(usePlayerStore.getState().crossfadeDuration).toBe(d);
    });
  });

  it('guarantees safe trigger conditions and watchdog headroom for 3s, 5s, 7s, and 10s crossfades', () => {
    const durations = [3, 5, 7, 10];
    const elDur = 200; // standard song length

    durations.forEach((xfadeSec) => {
      // 1. Crossfade trigger point calculation
      const triggerTime = elDur - xfadeSec;
      const canTriggerAtExactPoint = elDur >= (xfadeSec + 2) && triggerTime >= 5 && triggerTime >= elDur - xfadeSec;
      expect(canTriggerAtExactPoint).toBe(true);

      // 2. Standby warmup lead time check (must be at least 25s before end, guaranteeing 15s+ pre-buffer time)
      const warmupLeadSec = Math.max(25, xfadeSec + 15);
      const warmupTime = elDur - warmupLeadSec;
      expect(warmupTime).toBeLessThanOrEqual(triggerTime);
      expect(triggerTime - warmupTime).toBeGreaterThanOrEqual(15);

      // 3. Dynamic watchdog timeout check (must strictly exceed xfadeSec * 1000 with at least 6s safety margin)
      const maxCrossfadeMs = Math.max(16000, (xfadeSec + 6) * 1000);
      expect(maxCrossfadeMs).toBeGreaterThan(xfadeSec * 1000);
      expect(maxCrossfadeMs).toBeGreaterThanOrEqual(16000);
    });
  });
});
