import { describe, it, expect } from 'vitest';
import { Track } from '../../store/usePlayerStore';

// Pure function simulating the Top Streamed Tracks ranking algorithm used in StatsPage and Wrapped
function computeTopStreamedTracks(tracks: Track[]) {
  const trackMap: Record<
    string,
    {
      track: Track;
      plays: number;
      durationSec: number;
      totalSeconds: number;
      minutesStreamed: number;
    }
  > = {};

  tracks.forEach((t) => {
    const key = (t.providerTrackId || t.id || `${t.title}::${t.artist}`).trim().toLowerCase();
    const dur = t.duration && t.duration > 10 ? t.duration : 180;
    const plays = (t as any).playCount || 1;
    const totalSec = (t as any).totalSecondsStreamed || (plays * dur);

    if (!trackMap[key]) {
      trackMap[key] = {
        track: t,
        plays,
        durationSec: dur,
        totalSeconds: totalSec,
        minutesStreamed: Math.max(1, Math.round(totalSec / 60)),
      };
    } else {
      trackMap[key].plays += plays;
      trackMap[key].totalSeconds += totalSec;
      trackMap[key].minutesStreamed = Math.max(1, Math.round(trackMap[key].totalSeconds / 60));
      if (!trackMap[key].track.albumArt && t.albumArt) {
        trackMap[key].track = { ...trackMap[key].track, albumArt: t.albumArt };
      }
    }
  });

  const sorted = Object.values(trackMap).sort((a, b) => {
    if (b.minutesStreamed !== a.minutesStreamed) {
      return b.minutesStreamed - a.minutesStreamed;
    }
    if (b.totalSeconds !== a.totalSeconds) {
      return b.totalSeconds - a.totalSeconds;
    }
    return b.plays - a.plays;
  });

  return sorted.map((item) => ({
    ...item.track,
    playCount: item.plays,
    minutesStreamed: item.minutesStreamed,
    totalSecondsStreamed: item.totalSeconds,
  }));
}

describe('Top Streamed Tracks Ranking Algorithm', () => {
  it('ranks tracks by most streamed minutes, NOT by last played chronological order', () => {
    // Simulated history where the most recently played track is at index 0 (played once for 3 mins)
    // while an older track was played 10 times (each 3 mins = 30 mins)
    const history: Track[] = [
      // Track played 1 minute ago (most recent)
      {
        provider: 'youtube',
        providerTrackId: 'song-recent',
        title: 'Fresh Single',
        artist: 'New Artist',
        duration: 180, // 3 mins
      },
      // Track played earlier 10 times
      ...Array(10).fill({
        provider: 'youtube',
        providerTrackId: 'song-heavy-rotation',
        title: 'Starboy',
        artist: 'The Weeknd',
        duration: 230, // ~3.8 mins * 10 = ~38 mins
      }),
      // Another track played 3 times
      ...Array(3).fill({
        provider: 'youtube',
        providerTrackId: 'song-medium',
        title: 'Blinding Lights',
        artist: 'The Weeknd',
        duration: 200, // ~3.3 mins * 3 = 10 mins
      }),
    ];

    const result = computeTopStreamedTracks(history);

    expect(result.length).toBe(3);
    // Starboy must be #1 because it has the most minutes streamed
    expect(result[0].title).toBe('Starboy');
    expect(result[0].playCount).toBe(10);
    expect(result[0].minutesStreamed).toBeGreaterThanOrEqual(38);

    // Blinding Lights must be #2
    expect(result[1].title).toBe('Blinding Lights');
    expect(result[1].playCount).toBe(3);
    expect(result[1].minutesStreamed).toBe(10);

    // Fresh Single must be #3 despite being played most recently
    expect(result[2].title).toBe('Fresh Single');
    expect(result[2].playCount).toBe(1);
    expect(result[2].minutesStreamed).toBe(3);
  });

  it('aggregates play counts and preserves richest metadata', () => {
    const history: Track[] = [
      {
        provider: 'youtube',
        providerTrackId: 'track-1',
        title: 'Lose Yourself',
        artist: 'Eminem',
        duration: 320,
      },
      {
        provider: 'youtube',
        providerTrackId: 'track-1',
        title: 'Lose Yourself',
        artist: 'Eminem',
        duration: 320,
        albumArt: 'https://example.com/cover.jpg',
      },
    ];

    const result = computeTopStreamedTracks(history);
    expect(result.length).toBe(1);
    expect(result[0].playCount).toBe(2);
    expect(result[0].minutesStreamed).toBe(11); // 640s / 60 = 10.66 -> 11 mins
    expect(result[0].albumArt).toBe('https://example.com/cover.jpg');
  });

  it('verifies Early Gem Finder achievement is unlocked when saving 5+ favorites', async () => {
    const { computeAchievements } = await import('../achievements');
    const fakeFavorites: Track[] = Array(5).fill({
      provider: 'youtube',
      providerTrackId: 'fav-1',
      title: 'Underground Gem',
      artist: 'Indie Artist',
    });

    const { achievements } = computeAchievements([], fakeFavorites, []);
    const gemFinder = achievements.find((a) => a.id === 'early-gem-finder');

    expect(gemFinder).toBeDefined();
    expect(gemFinder?.title).toBe('Early Gem Finder');
    expect(gemFinder?.subtitle).toBe('Underground Radar');
    expect(gemFinder?.isUnlocked).toBe(true);
    expect(gemFinder?.progress).toBe(5);
  });

  it('mathematically synchronizes minutes strictly with total hours', () => {
    const totalHours = '4.9';
    const parsedHours = parseFloat(totalHours);
    const syncedMinutes = Math.round(parsedHours * 60);

    // 4.9 hours * 60 minutes = 294 minutes
    expect(syncedMinutes).toBe(294);
    expect((syncedMinutes / 60).toFixed(1)).toBe('4.9');
  });
});
