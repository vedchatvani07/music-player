import { describe, it, expect, beforeEach, vi } from 'vitest';
import React from 'react';
import { renderToStaticMarkup } from 'react-dom/server';
import type { Track } from '../../store/usePlayerStore';
import { usePlayerStore } from '../../store/usePlayerStore';
import { UpcomingQueueTrackRow } from '../../components/ui/QueueDrawer';
import {
  classifyRadioCohort,
  createEmptyTasteProfile,
  filterAndRankRadioCandidates,
  isHardAllowedRadioCohort,
  isTrackNotInterested,
  loadTasteProfile,
  markTrackNotInterested,
  undoTrackNotInterested,
  buildDesktopDailyMixes,
} from '../recEngine';
import { filterRecommendedTracks } from '../recommendationFilter';
import { buildTopPicksMix } from '../topPicks';
import {
  fetchSeedCoherentRadioBatch,
  isHomonymArtistCollision,
} from '../../hooks/useAutoplay';
import { YtMusicProvider } from '../providers/YtMusicProvider';
import { DirectMusicProvider } from '../providers/DirectMusicProvider';

function makeTrack(
  id: string,
  title: string,
  artist: string,
  options: Partial<Track> = {}
): Track {
  return {
    id,
    providerTrackId: id,
    provider: options.provider ?? 'youtube',
    title,
    artist,
    duration: options.duration ?? 210,
    albumArt: options.albumArt ?? `https://lh3.googleusercontent.com/${id}=w544-h544-l90-rj`,
    album: options.album,
    isAutoplay: options.isAutoplay,
  };
}

describe('Desktop Radio Cohort, Not Interested & Queue Removal', () => {
  beforeEach(() => {
    const store = new Map<string, string>();
    vi.stubGlobal('localStorage', {
      getItem: (k: string) => (store.has(k) ? store.get(k)! : null),
      setItem: (k: string, v: string) => store.set(k, String(v)),
      removeItem: (k: string) => store.delete(k),
      clear: () => store.clear(),
    });
    vi.restoreAllMocks();
    usePlayerStore.setState({
      queue: [],
      originalQueue: [],
      currentIndex: -1,
      currentTrack: null,
      isPlaying: false,
      isAutoplayEnabled: true,
      isQueueOpen: false,
    });
  });

  it('classifies Justice - My Only Vice (feat. The Weeknd) as english_western and hard-rejects Haryanvi/regional & 0:00 tracks', () => {
    const seed = makeTrack('seed-justice', 'My Only Vice (feat. The Weeknd)', 'Justice', {
      duration: 224,
    });
    expect(classifyRadioCohort(seed)).toBe('english_western');

    const haryanviSpam = [
      makeTrack('hr-1', 'Bap To Bap Re', 'Masoom Sharma', { duration: 195 }),
      makeTrack('hr-2', 'Chambal K Dakku', 'Raj Mawar', { duration: 210 }),
      makeTrack('hr-3', 'Haryana', 'Narender Bhagana', { duration: 185 }),
      makeTrack('hr-4', 'Barati', 'Swara Verma', { duration: 205 }),
      makeTrack('zero-1', '4styx', 'Unknown Studio', { duration: 0 }),
    ];

    for (const spam of haryanviSpam.slice(0, 4)) {
      const cohort = classifyRadioCohort(spam);
      expect(cohort).toBe('regional_indian');
      expect(isHardAllowedRadioCohort('english_western', cohort)).toBe(false);
    }

    const englishPeers = [
      makeTrack('eng-1', 'After Hours', 'The Weeknd', { duration: 361 }),
      makeTrack('eng-2', 'Instant Crush', 'Daft Punk', { duration: 337 }),
      makeTrack('eng-3', 'Nightcall', 'Kavinsky', { duration: 258 }),
      makeTrack('eng-4', 'Midnight City', 'M83', { duration: 243 }),
    ];

    const { tracks, seedCohort } = filterAndRankRadioCandidates(
      [...haryanviSpam, ...englishPeers],
      {
        seedTrack: seed,
        profile: createEmptyTasteProfile(),
        limit: 20,
      }
    );

    expect(seedCohort).toBe('english_western');
    expect(tracks.map((t) => t.id)).toEqual(expect.arrayContaining(['eng-1', 'eng-2', 'eng-3', 'eng-4']));
    expect(tracks.some((t) => String(t.id || '').startsWith('hr-') || t.id === 'zero-1')).toBe(false);
  });

  it('prevents generic single-word artist homonym collisions (Justice vs Justice Skolnik) and skips JioSaavn for English Radio', async () => {
    const seed = makeTrack('seed-justice', 'My Only Vice (feat. The Weeknd)', 'Justice', {
      duration: 224,
    });

    expect(
      isHomonymArtistCollision(
        makeTrack('hom-1', 'Some Remix Track', 'Justice Skolnik', { duration: 210 }),
        seed
      )
    ).toBe(true);
    expect(
      isHomonymArtistCollision(
        makeTrack('legit-1', 'D.A.N.C.E.', 'Justice', { duration: 242 }),
        seed
      )
    ).toBe(false);
    expect(
      isHomonymArtistCollision(
        makeTrack('legit-2', 'Veridis Quo', 'Daft Punk', { duration: 345 }),
        seed
      )
    ).toBe(false);

    const ytNeighbors = Array.from({ length: 10 }, (_, i) =>
      makeTrack(`yt-${i}`, `Synth Cut ${i}`, i % 2 === 0 ? 'The Weeknd' : 'Daft Punk', { duration: 215 })
    );
    const upNextSpy = vi.spyOn(YtMusicProvider, 'getUpNext').mockResolvedValue(ytNeighbors);
    const ytSearchSpy = vi.spyOn(YtMusicProvider, 'searchSongs').mockResolvedValue([
      makeTrack('hom-2', 'Original Mix', 'Justice Skolnik', { duration: 210 }),
      makeTrack('yt-extra-1', 'Genesis', 'Justice', { duration: 234 }),
      makeTrack('yt-extra-2', 'Viol', 'Gesaffelstein', { duration: 245 }),
    ]);
    const directSpy = vi.spyOn(DirectMusicProvider, 'searchSongs').mockResolvedValue([
      makeTrack('js-spam', 'Bap To Bap Re', 'Masoom Sharma', { provider: 'jiosaavn', duration: 200 }),
    ]);

    const batch = await fetchSeedCoherentRadioBatch(seed, { limit: 22 });

    expect(upNextSpy).toHaveBeenCalled();
    expect(ytSearchSpy).toHaveBeenCalled();
    expect(directSpy).not.toHaveBeenCalled();
    expect(batch.some((t) => t.id === 'hom-2' || t.id === 'js-spam')).toBe(false);
    expect(batch.length).toBeGreaterThanOrEqual(10);
  });

  it('persists Not Interested dismissals, filters Home/Radio/Queue immediately, and supports Undo', () => {
    const unwanted = makeTrack('bad-track', 'Bap To Bap Re', 'Masoom Sharma', { duration: 195 });
    const wanted = makeTrack('good-track', 'Blinding Lights', 'The Weeknd', { duration: 200 });
    const backup = makeTrack('good-2', 'Starboy', 'The Weeknd', { duration: 230 });
    const extra1 = makeTrack('good-3', 'Take My Breath', 'The Weeknd', { duration: 220 });
    const extra2 = makeTrack('good-4', 'Save Your Tears', 'The Weeknd', { duration: 215 });

    usePlayerStore.setState({
      queue: [wanted, unwanted, backup],
      originalQueue: [wanted, unwanted, backup],
      currentIndex: 0,
      currentTrack: wanted,
      isPlaying: true,
    });

    const { profile, undo } = markTrackNotInterested(unwanted);
    expect(profile.notInterestedTrackIds).toContain('bad-track');
    expect(profile.notInterestedArtists).toContain('masoom sharma');
    expect(profile.artists['masoom sharma']?.skipScore).toBeGreaterThan(0);
    expect(isTrackNotInterested(unwanted)).toBe(true);

    usePlayerStore.getState().dismissTrackFromQueue(unwanted);
    expect(usePlayerStore.getState().queue.map((t) => t.id)).toEqual(['good-track', 'good-2']);
    expect(usePlayerStore.getState().currentTrack?.id).toBe('good-track');

    expect(filterRecommendedTracks([unwanted, wanted]).map((t) => t.id)).toEqual(['good-track']);

    const topPicks = buildTopPicksMix({
      history: [wanted],
      discoveryCandidates: [unwanted, backup, extra1, extra2],
      profile: loadTasteProfile(),
      limit: 6,
    });
    expect(topPicks.some((item) => item.track?.id === 'bad-track')).toBe(false);

    const dailyMixes = buildDesktopDailyMixes({
      comfortPool: [wanted, backup],
      discoveryPool: [unwanted, extra1, extra2, makeTrack('good-5', 'Less Than Zero', 'The Weeknd', { duration: 211 })],
      seedArtists: ['The Weeknd'],
      profile: loadTasteProfile(),
    });
    expect(dailyMixes.every((m) => m.tracks.every((t) => t.id !== 'bad-track'))).toBe(true);

    const { tracks: radioTracks } = filterAndRankRadioCandidates(
      [unwanted, backup, extra1, extra2],
      { seedTrack: wanted, profile: loadTasteProfile() }
    );
    expect(radioTracks.some((t) => t.id === 'bad-track')).toBe(false);

    undoTrackNotInterested(undo);
    expect(isTrackNotInterested(unwanted)).toBe(false);
    expect(loadTasteProfile().notInterestedTrackIds).not.toContain('bad-track');
  });

  it('renders Remove from Queue buttons for both manual and autoplay upcoming items and removes without interrupting active track', () => {
    const active = makeTrack('curr-1', 'Starboy', 'The Weeknd');
    const upUser = makeTrack('up-1', 'Blinding Lights', 'The Weeknd');
    const upAuto = makeTrack('auto-1', 'Nightcall', 'Kavinsky', { isAutoplay: true });

    usePlayerStore.setState({
      queue: [active, upUser, upAuto],
      originalQueue: [active, upUser, upAuto],
      currentIndex: 0,
      currentTrack: active,
      isPlaying: true,
      isQueueOpen: true,
    });

    const userRowHtml = renderToStaticMarkup(
      React.createElement(UpcomingQueueTrackRow, {
        track: upUser,
        actualIndex: 1,
        displayIndex: 1,
        onRemove: () => usePlayerStore.getState().removeFromQueue(1),
      })
    );
    const autoRowHtml = renderToStaticMarkup(
      React.createElement(UpcomingQueueTrackRow, {
        track: upAuto,
        actualIndex: 2,
        onRemove: () => usePlayerStore.getState().removeFromQueue(2),
      })
    );
    expect(userRowHtml).toContain('aria-label="Remove from Queue"');
    expect(autoRowHtml).toContain('aria-label="Remove from Queue"');

    // Removing upcoming autoplay item keeps active track playing uninterrupted
    usePlayerStore.getState().removeFromQueue(2);
    expect(usePlayerStore.getState().queue.map((t) => t.id)).toEqual(['curr-1', 'up-1']);
    expect(usePlayerStore.getState().currentTrack?.id).toBe('curr-1');
    expect(usePlayerStore.getState().isPlaying).toBe(true);

    // Removing upcoming manual queue item also preserves current playback
    usePlayerStore.getState().removeFromQueue(1);
    expect(usePlayerStore.getState().queue.map((t) => t.id)).toEqual(['curr-1']);
    expect(usePlayerStore.getState().currentTrack?.id).toBe('curr-1');
    expect(usePlayerStore.getState().isPlaying).toBe(true);
  });
});
