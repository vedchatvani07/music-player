import { describe, it, expect, beforeEach } from 'vitest';
import type { Track } from '../../store/usePlayerStore';
import {
  bm25Saturate,
  computeNetAffinity,
  createEmptyTasteProfile,
  getSeedArtistsForColdStart,
  loadTasteProfile,
  normalizeArtistKey,
  recordFeedback,
  recordSessionTrack,
  recordSessionTransition,
  seedTasteFromOnboarding,
  type TasteProfile,
} from './tasteStore';
import {
  applyMoodDial,
  computeRollingSessionVibe,
  cosineSimilarity,
  extractVibeVector,
} from './vibeVector';
import { rankRecommendations } from './ranker';

function makeTrack(
  id: string,
  title: string,
  artist: string,
  options: Partial<Track> = {}
): Track {
  return {
    id,
    providerTrackId: id,
    provider: 'youtube',
    title,
    artist,
    duration: options.duration ?? 210,
    bpm: options.bpm,
    genres: options.genres,
    albumArt: options.albumArt ?? `https://cdn.example.com/${id}.jpg`,
    album: options.album,
  };
}

describe('recEngine', () => {
  beforeEach(() => {
    if (typeof localStorage !== 'undefined') {
      localStorage.clear();
    }
  });

  it('BM25 saturation prevents 40 plays of Artist A from infinitely drowning out 5 plays of Artist B', () => {
    const sat5 = bm25Saturate(5);
    const sat40 = bm25Saturate(40);

    // 40 plays has 8x raw plays, yet saturates well under ~1.35x of 5 plays (asymptote k1 + 1 = 2.6)
    expect(sat5).toBeGreaterThan(1.9);
    expect(sat40).toBeLessThan(2.6);
    expect(sat40 / sat5).toBeLessThan(1.35);

    const now = Date.now();
    const affinity5 = computeNetAffinity(5, 0, now, now);
    const affinity40 = computeNetAffinity(40, 0, now, now);
    expect(affinity40 - affinity5).toBeLessThan(0.6);
  });

  it('BPR early-skip penalty pushes repeatedly skipped tracks/artists negative and below unskipped tracks', () => {
    const now = Date.now();
    const skippedNet = computeNetAffinity(1.0, 4.5, now, now); // 1 complete, 3 early skips (3 * 1.5)
    expect(skippedNet).toBeLessThan(0);

    const profile: TasteProfile = {
      artists: {
        'skipped artist': {
          positiveScore: 0,
          skipScore: 4.5,
          lastUpdated: now,
          buckets: { morning: 0, afternoon: 0, evening: 0, night: 0 },
        },
        'fresh artist': {
          positiveScore: 1.0,
          skipScore: 0,
          lastUpdated: now,
          buckets: { morning: 1, afternoon: 0, evening: 0, night: 0 },
        },
      },
      tracks: {
        'track-skipped': {
          positiveScore: 0,
          skipScore: 4.5,
          playCount: 1,
          lastPlayed: now,
        },
        'track-good': {
          positiveScore: 1.0,
          skipScore: 0,
          playCount: 1,
          lastPlayed: now,
        },
      },
      coOccurrence: {},
      recentTrackIds: [],
    };

    const ranked = rankRecommendations(
      [
        makeTrack('track-skipped', 'Skipped Song', 'Skipped Artist'),
        makeTrack('track-good', 'Good Song', 'Fresh Artist'),
      ],
      { profile, bucket: 'morning', limit: 10 }
    );

    expect(ranked.map((t) => t.id)).toEqual(['track-good', 'track-skipped']);
  });

  it('applies time-of-day boost so an artist played heavily in morning scores higher during morning than night', () => {
    const now = Date.now();
    const profile: TasteProfile = {
      artists: {
        'morning star': {
          positiveScore: 2.0,
          skipScore: 0,
          lastUpdated: now,
          buckets: { morning: 8, afternoon: 0, evening: 0, night: 0 },
        },
        'night owl': {
          positiveScore: 2.0,
          skipScore: 0,
          lastUpdated: now,
          buckets: { morning: 0, afternoon: 0, evening: 0, night: 8 },
        },
      },
      tracks: {},
      coOccurrence: {},
      recentTrackIds: [],
    };

    const candidates = [
      makeTrack('m1', 'Sunrise Track', 'Morning Star'),
      makeTrack('n1', 'Midnight Track', 'Night Owl'),
    ];

    const morningRank = rankRecommendations(candidates, {
      profile,
      bucket: 'morning',
      limit: 10,
      exploreRatio: 0,
    });
    const nightRank = rankRecommendations(candidates, {
      profile,
      bucket: 'night',
      limit: 10,
      exploreRatio: 0,
    });

    expect(morningRank[0].id).toBe('m1');
    expect(nightRank[0].id).toBe('n1');
  });

  it('Mood Dial switches the top-ranked track from acoustic/lo-fi in chill to banger in hype', () => {
    const profile = createEmptyTasteProfile();
    const chillTrack = makeTrack(
      'chill-lofi',
      'Midnight Unplugged Acoustic Lo-Fi Session',
      'Artist Chill',
      { duration: 280 }
    );
    const hypeTrack = makeTrack(
      'hype-banger',
      'Club Bass Remix Party Banger Workout',
      'Artist Hype',
      { duration: 195 }
    );

    const chillTarget = applyMoodDial(extractVibeVector({ title: 'Song' }), 'chill');
    const hypeTarget = applyMoodDial(extractVibeVector({ title: 'Song' }), 'hype');
    expect(cosineSimilarity(chillTarget, extractVibeVector(chillTrack))).toBeGreaterThan(
      cosineSimilarity(chillTarget, extractVibeVector(hypeTrack))
    );
    expect(cosineSimilarity(hypeTarget, extractVibeVector(hypeTrack))).toBeGreaterThan(
      cosineSimilarity(hypeTarget, extractVibeVector(chillTrack))
    );

    const chillRanked = rankRecommendations([hypeTrack, chillTrack], {
      profile,
      mood: 'chill',
      limit: 5,
    });
    const hypeRanked = rankRecommendations([hypeTrack, chillTrack], {
      profile,
      mood: 'hype',
      limit: 5,
    });

    expect(chillRanked[0].id).toBe('chill-lofi');
    expect(hypeRanked[0].id).toBe('hype-banger');
  });

  it('enforces max 2 per artist, zero back-to-back same artist, and 80/20 explore/exploit blend', () => {
    const now = Date.now();
    const profile: TasteProfile = {
      artists: {
        'artist alpha': {
          positiveScore: 8,
          skipScore: 0,
          lastUpdated: now,
          buckets: { morning: 4, afternoon: 0, evening: 0, night: 0 },
        },
        'artist beta': {
          positiveScore: 5,
          skipScore: 0,
          lastUpdated: now,
          buckets: { morning: 3, afternoon: 0, evening: 0, night: 0 },
        },
      },
      tracks: {
        'a1': { positiveScore: 4, skipScore: 0, playCount: 2, lastPlayed: now },
        'a2': { positiveScore: 4, skipScore: 0, playCount: 2, lastPlayed: now },
        'a3': { positiveScore: 4, skipScore: 0, playCount: 2, lastPlayed: now },
        'a4': { positiveScore: 4, skipScore: 0, playCount: 2, lastPlayed: now },
        'b1': { positiveScore: 3, skipScore: 0, playCount: 1, lastPlayed: now },
        'b2': { positiveScore: 3, skipScore: 0, playCount: 1, lastPlayed: now },
      },
      coOccurrence: {},
      recentTrackIds: [],
    };

    const candidates: Track[] = [
      makeTrack('a1', 'Alpha One', 'Artist Alpha'),
      makeTrack('a2', 'Alpha Two', 'Artist Alpha'),
      makeTrack('a3', 'Alpha Three', 'Artist Alpha'),
      makeTrack('a4', 'Alpha Four', 'Artist Alpha'),
      makeTrack('b1', 'Beta One', 'Artist Beta'),
      makeTrack('b2', 'Beta Two', 'Artist Beta'),
      makeTrack('u1', 'Fresh Track One', 'Fresh Gamma'),
      makeTrack('u2', 'Fresh Track Two', 'Fresh Delta'),
      makeTrack('u3', 'Fresh Track Three', 'Fresh Epsilon'),
    ];

    const ranked = rankRecommendations(candidates, {
      profile,
      bucket: 'morning',
      limit: 6,
      exploreRatio: 0.2,
    });

    const artistCounts = new Map<string, number>();
    for (let i = 0; i < ranked.length; i++) {
      const artist = normalizeArtistKey(ranked[i].artist);
      artistCounts.set(artist, (artistCounts.get(artist) || 0) + 1);
      if (i > 0) {
        expect(artist).not.toBe(normalizeArtistKey(ranked[i - 1].artist));
      }
    }

    for (const count of artistCounts.values()) {
      expect(count).toBeLessThanOrEqual(2);
    }

    // At least one fresh/explore track must appear inside the ranked top 6
    const freshIds = new Set(['u1', 'u2', 'u3']);
    expect(ranked.some((t) => freshIds.has(t.id!))).toBe(true);
  });

  it('persists recordFeedback and recordSessionTransition cleanly into melo_taste_profile_v1', () => {
    recordFeedback(
      {
        trackId: 't-100',
        artistKey: 'The Weeknd ft. Daft Punk',
        title: 'Starboy',
        tags: ['Starboy'],
        type: 'favorite',
      },
      { bucket: 'evening', timestamp: 1_700_000_000_000 }
    );
    recordSessionTransition('t-100', 't-200');

    const loaded = loadTasteProfile();
    expect(loaded.artists['the weeknd']?.positiveScore).toBe(3.0);
    expect(loaded.artists['the weeknd']?.buckets.evening).toBe(1);
    expect(loaded.tracks['t-100']?.positiveScore).toBe(3.0);
    expect(loaded.coOccurrence['t-100']?.['t-200']).toBe(1);
  });

  it('onboarding cold-start impact: seeds TasteProfile and immediately elevates matching tracks', () => {
    const seeded = seedTasteFromOnboarding({
      artists: ['The Weeknd'],
      genres: ['synthwave'],
      languages: ['english'],
    });

    expect(seeded.onboardingArtists).toEqual(['the weeknd']);
    expect(seeded.preferredGenres).toEqual(['synthwave']);
    expect(seeded.preferredLanguages).toEqual(['english']);
    expect(seeded.onboardingCompletedAt).toBeTypeOf('number');
    expect(getSeedArtistsForColdStart(seeded, ['Fallback Artist'], 3)).toEqual([
      'the weeknd',
      'Fallback Artist',
    ]);

    const otherTrack = makeTrack('other-1', 'Random Tune', 'Unknown Singer', {
      genres: ['jazz'],
    });
    const onboardedTrack = makeTrack('wknd-1', 'After Hours', 'The Weeknd', {
      album: 'After Hours English Edition',
      genres: ['synthwave'],
    });

    const ranked = rankRecommendations([otherTrack, onboardedTrack], {
      profile: seeded,
      limit: 5,
    });
    expect(ranked[0].id).toBe('wknd-1');
  });

  it('BPM & genre vibe accuracy: differentiates abstract titles and flips ranking on Chill vs Hype', () => {
    const profile = createEmptyTasteProfile();
    const afterHours = makeTrack('ah-72', 'After Hours', 'Artist One', {
      bpm: 72,
      genres: ['r&b', 'chill'],
    });
    const blindingLights = makeTrack('bl-171', 'Blinding Lights', 'Artist Two', {
      bpm: 171,
      genres: ['synthwave', 'dance'],
    });

    const chillVec = extractVibeVector(afterHours);
    const hypeVec = extractVibeVector(blindingLights);
    expect(cosineSimilarity(chillVec, hypeVec)).toBeLessThan(0.9);
    expect(chillVec[1]).toBeGreaterThan(hypeVec[1]); // chill axis
    expect(hypeVec[0]).toBeGreaterThan(chillVec[0]); // energy axis

    const chillRanked = rankRecommendations([blindingLights, afterHours], {
      profile,
      mood: 'chill',
      limit: 5,
    });
    const hypeRanked = rankRecommendations([blindingLights, afterHours], {
      profile,
      mood: 'hype',
      limit: 5,
    });

    expect(chillRanked[0].id).toBe('ah-72');
    expect(hypeRanked[0].id).toBe('bl-171');
  });

  it('rolling 5-track session memory shifts vibe toward chill and skip repulsion pushes away from hype', () => {
    const now = Date.now();
    for (let i = 1; i <= 5; i++) {
      recordSessionTrack(
        {
          id: `s-${i}`,
          title: `Late Night Track ${i}`,
          artist: `Chill Artist ${i}`,
          bpm: 74,
          genres: ['chill', 'lofi'],
          skipped: false,
        },
        now - i * 60_000
      );
    }

    const afterChillSession = loadTasteProfile();
    const chillSessionVibe = computeRollingSessionVibe(
      afterChillSession.sessionHistory || [],
      null,
      now
    );
    expect(chillSessionVibe[1]).toBeGreaterThan(chillSessionVibe[0]);

    // Now skip a high-energy hype track in the current session
    recordSessionTrack(
      {
        id: 'skip-hype-1',
        title: 'Club Workout Banger Remix',
        artist: 'DJ Hyper',
        bpm: 172,
        genres: ['dance', 'electronic'],
        skipped: true,
      },
      now
    );

    const withSkip = loadTasteProfile();
    const repulsedVibe = computeRollingSessionVibe(withSkip.sessionHistory || [], null, now);
    expect(repulsedVibe[0]).toBeLessThanOrEqual(chillSessionVibe[0]);

    const chillCandidate = makeTrack('cand-chill', 'Quiet Rain', 'Indie Calm', {
      bpm: 76,
      genres: ['chill', 'acoustic'],
    });
    const hypeCandidate = makeTrack('cand-hype', 'Gym Trap Club', 'DJ Bass', {
      bpm: 174,
      genres: ['trap', 'dance'],
    });

    const ranked = rankRecommendations([hypeCandidate, chillCandidate], {
      profile: withSkip,
      mood: 'balanced',
      sessionHistory: withSkip.sessionHistory,
      limit: 5,
    });
    expect(ranked[0].id).toBe('cand-chill');
  });

  it('backwards compatibility: migrates legacy melo_taste_profile_v1 JSON safely without new fields', () => {
    const legacy = {
      artists: {
        'the weeknd': {
          positiveScore: 4,
          skipScore: 0,
          lastUpdated: 1_700_000_000_000,
          buckets: { morning: 1, afternoon: 1, evening: 2, night: 0 },
        },
      },
      tracks: {
        'old-track': {
          positiveScore: 2,
          skipScore: 0,
          playCount: 1,
          lastPlayed: 1_700_000_000_000,
        },
      },
      coOccurrence: {},
      recentTrackIds: ['old-track'],
    };

    localStorage.setItem('melo_taste_profile_v1', JSON.stringify(legacy));
    const migrated = loadTasteProfile();

    expect(migrated.artists['the weeknd']?.positiveScore).toBe(4);
    expect(migrated.preferredGenres).toEqual([]);
    expect(migrated.preferredLanguages).toEqual([]);
    expect(migrated.onboardingArtists).toEqual([]);
    expect(migrated.sessionHistory).toEqual([]);
    expect(() =>
      rankRecommendations([makeTrack('x1', 'Song', 'The Weeknd')], {
        profile: migrated,
        limit: 5,
      })
    ).not.toThrow();
  });
});
