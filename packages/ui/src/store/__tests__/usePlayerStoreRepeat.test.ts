import { describe, it, expect, beforeEach } from 'vitest';
import { usePlayerStore, Track } from '../usePlayerStore';

const mockTracks: Track[] = [
  {
    id: 'track-1',
    providerTrackId: 'p-1',
    provider: 'youtube',
    title: 'Song One',
    artist: 'Artist A',
    albumArt: 'https://example.com/art1.jpg',
    duration: 200,
  },
  {
    id: 'track-2',
    providerTrackId: 'p-2',
    provider: 'youtube',
    title: 'Song Two',
    artist: 'Artist B',
    albumArt: 'https://example.com/art2.jpg',
    duration: 180,
  },
  {
    id: 'track-3',
    providerTrackId: 'p-3',
    provider: 'youtube',
    title: 'Song Three',
    artist: 'Artist C',
    albumArt: 'https://example.com/art3.jpg',
    duration: 240,
  },
];

describe('usePlayerStore - Repeat Functionality', () => {
  beforeEach(() => {
    usePlayerStore.setState({
      queue: [...mockTracks],
      originalQueue: [...mockTracks],
      currentIndex: 0,
      currentTrack: mockTracks[0],
      isPlaying: false,
      repeatMode: 'off',
      isAutoplayEnabled: false,
    });
  });

  it('should initialize with repeatMode = "off"', () => {
    expect(usePlayerStore.getState().repeatMode).toBe('off');
  });

  it('should cycle repeatMode: off -> all -> one -> off via toggleRepeatMode', () => {
    const store = usePlayerStore.getState();

    store.toggleRepeatMode();
    expect(usePlayerStore.getState().repeatMode).toBe('all');

    store.toggleRepeatMode();
    expect(usePlayerStore.getState().repeatMode).toBe('one');

    store.toggleRepeatMode();
    expect(usePlayerStore.getState().repeatMode).toBe('off');
  });

  it('should allow setting repeatMode directly via setRepeatMode', () => {
    const store = usePlayerStore.getState();

    store.setRepeatMode('one');
    expect(usePlayerStore.getState().repeatMode).toBe('one');

    store.setRepeatMode('all');
    expect(usePlayerStore.getState().repeatMode).toBe('all');

    store.setRepeatMode('off');
    expect(usePlayerStore.getState().repeatMode).toBe('off');
  });

  it('should advance normally when not at the end of the queue regardless of repeatMode', () => {
    usePlayerStore.setState({ currentIndex: 0, currentTrack: mockTracks[0], repeatMode: 'all' });

    usePlayerStore.getState().nextTrack();
    expect(usePlayerStore.getState().currentIndex).toBe(1);
    expect(usePlayerStore.getState().currentTrack?.id).toBe('track-2');
  });

  it('should loop back to index 0 when nextTrack is called at end of queue with repeatMode = "all"', () => {
    // Set at last track (index 2)
    usePlayerStore.setState({
      currentIndex: 2,
      currentTrack: mockTracks[2],
      repeatMode: 'all',
    });

    usePlayerStore.getState().nextTrack();

    expect(usePlayerStore.getState().currentIndex).toBe(0);
    expect(usePlayerStore.getState().currentTrack?.id).toBe('track-1');
    expect(usePlayerStore.getState().isPlaying).toBe(true);
  });

  it('should not loop back when nextTrack is called at end of queue with repeatMode = "off" and autoplay disabled', () => {
    usePlayerStore.setState({
      currentIndex: 2,
      currentTrack: mockTracks[2],
      repeatMode: 'off',
      isAutoplayEnabled: false,
    });

    usePlayerStore.getState().nextTrack();

    // Remains at index 2
    expect(usePlayerStore.getState().currentIndex).toBe(2);
    expect(usePlayerStore.getState().currentTrack?.id).toBe('track-3');
  });
});
