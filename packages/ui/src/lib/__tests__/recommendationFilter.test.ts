import { describe, it, expect } from 'vitest';
import {
  buildLibraryFirstSeeds,
  filterRecommendedTracks,
  isCleanRadioTrack,
  isRecommendedTrackEligible,
} from '../recommendationFilter';

describe('recommendationFilter', () => {
  it('filters out a 56-minute interview or podcast from recommendations', () => {
    expect(
      isRecommendedTrackEligible({
        id: 'pod-1',
        provider: 'youtube',
        providerTrackId: 'pod-1',
        title: 'Hrithik Roshan & Diljit Dosanjh Unfiltered Podcast Interview',
        artist: 'BeerBiceps',
        duration: 56 * 60,
      })
    ).toBe(false);

    expect(
      isRecommendedTrackEligible({
        id: 'pod-2',
        provider: 'youtube',
        providerTrackId: 'pod-2',
        title: 'Diljit Dosanjh Full Episode Podcast Conversation Ep. 42',
        artist: 'Talk Show',
        duration: 600,
      })
    ).toBe(false);
  });

  it('filters out a 30-second WhatsApp status clip or short', () => {
    expect(
      isRecommendedTrackEligible({
        id: 'short-1',
        provider: 'youtube',
        providerTrackId: 'short-1',
        title: 'Sad Song WhatsApp Status Video #shorts',
        artist: 'Status Hub',
        duration: 30,
      })
    ).toBe(false);

    expect(
      isRecommendedTrackEligible({
        id: 'short-2',
        provider: 'youtube',
        providerTrackId: 'short-2',
        title: 'Quick Intro Clip',
        artist: 'Music Artist',
        duration: 45,
      })
    ).toBe(false);
  });

  it('keeps an 18-minute Hanuman Chalisa / Aarti or Bollywood Mashup', () => {
    expect(
      isRecommendedTrackEligible({
        id: 'bhajan-18m',
        provider: 'youtube',
        providerTrackId: 'bhajan-18m',
        title: 'Shri Hanuman Chalisa & Aarti Complete Devotional',
        artist: 'Hariharan',
        duration: 18 * 60,
      })
    ).toBe(true);

    expect(
      isRecommendedTrackEligible({
        id: 'mashup-18m',
        provider: 'youtube',
        providerTrackId: 'mashup-18m',
        title: 'Bollywood Romantic Mashup 2024',
        artist: 'Arijit Singh & DJ Chetas',
        duration: 18 * 60,
      })
    ).toBe(true);
  });

  it('keeps normal 3-6 minute songs and handles longer spoken videos strictly', () => {
    const filtered = filterRecommendedTracks([
      {
        id: 'song-1',
        provider: 'youtube',
        providerTrackId: 'song-1',
        title: 'Tum Hi Ho',
        artist: 'Arijit Singh',
        duration: 262,
      },
      {
        id: 'song-2',
        provider: 'youtube',
        providerTrackId: 'song-2',
        title: 'Blinding Lights',
        artist: 'The Weeknd',
        duration: 200,
      },
      {
        id: 'doc-20m',
        provider: 'youtube',
        providerTrackId: 'doc-20m',
        title: 'Complete History Documentary Part 1',
        artist: 'Channel X',
        duration: 20 * 60,
      },
    ]);

    expect(filtered.map((t) => t.id)).toEqual(['song-1', 'song-2']);
  });

  it('prioritizes Recently Played, Favorites, and Playlists before fallback charts when seeding', () => {
    const seeds = buildLibraryFirstSeeds({
      history: [
        {
          id: 'h1',
          provider: 'youtube',
          providerTrackId: 'h1',
          title: 'Starboy',
          artist: 'The Weeknd',
          duration: 230,
        },
        {
          id: 'h1',
          provider: 'youtube',
          providerTrackId: 'h1',
          title: 'Starboy',
          artist: 'The Weeknd',
          duration: 230,
        },
      ],
      favorites: [
        {
          id: 'f1',
          provider: 'youtube',
          providerTrackId: 'f1',
          title: 'Save Your Tears',
          artist: 'The Weeknd',
          duration: 215,
        },
        {
          id: 'f2',
          provider: 'youtube',
          providerTrackId: 'f2',
          title: 'G.O.A.T.',
          artist: 'Diljit Dosanjh',
          duration: 223,
        },
      ],
      playlists: [
        {
          tracks: [
            {
              id: 'p1',
              provider: 'youtube',
              providerTrackId: 'p1',
              title: 'Lover',
              artist: 'Taylor Swift',
              duration: 221,
            },
          ],
        },
      ],
      preferredArtists: ['Arijit Singh'],
    });

    expect(seeds.primaryArtist).toBe('The Weeknd');
    expect(seeds.topTrack?.id).toBe('h1');
    expect(seeds.topArtists).toContain('Diljit Dosanjh');
    expect(seeds.topArtists).toContain('Taylor Swift');
  });

  it('rejects compilation album dumps while keeping original soundtracks and normal mashups', () => {
    const filtered = filterRecommendedTracks([
      {
        id: 'comp-1',
        provider: 'jiosaavn',
        providerTrackId: 'comp-1',
        title: 'Badtameez Dil',
        artist: 'Pritam',
        album: 'Pritam NON-STOP Hits',
        albumArt: 'https://c.saavncdn.com/111/pritam-nonstop-500x500.jpg',
        duration: 240,
      },
      {
        id: 'comp-2',
        provider: 'youtube',
        providerTrackId: 'comp-2',
        title: 'Best of Arijit Singh Jukebox',
        artist: 'T-Series',
        album: 'Greatest Hits Collection',
        albumArt: 'https://c.saavncdn.com/222/hits-500x500.jpg',
        duration: 500,
      },
      {
        id: 'ost-1',
        provider: 'jiosaavn',
        providerTrackId: 'ost-1',
        title: 'Ilahi',
        artist: 'Arijit Singh',
        album: 'Yeh Jawaani Hai Deewani (Original Motion Picture Soundtrack)',
        albumArt: 'https://c.saavncdn.com/333/yjhd-500x500.jpg',
        duration: 213,
      },
      {
        id: 'mashup-clean',
        provider: 'youtube',
        providerTrackId: 'mashup-clean',
        title: 'Bollywood Romantic Mashup 2024',
        artist: 'DJ Chetas',
        album: 'Single',
        albumArt: 'https://c.saavncdn.com/444/mashup-500x500.jpg',
        duration: 320,
      },
    ]);

    expect(filtered.map((t) => t.id)).toEqual(['ost-1', 'mashup-clean']);
  });

  it('collapses 5 tracks sharing the same poster artwork URL across sizes/params to 1 card per shelf', () => {
    const sharedThumbVariants = [
      'https://c.saavncdn.com/999/pritam-poster-500x500.jpg?quality=high',
      'https://c.saavncdn.com/999/pritam-poster-150x150.jpg?size=small',
      'https://c.saavncdn.com/999/pritam-poster-500x500.jpg',
      'https://c.saavncdn.com/999/pritam-poster-150x150.jpg',
      'https://c.saavncdn.com/999/pritam-poster-500x500.jpg?v=2',
    ];

    const items = sharedThumbVariants.map((thumb, idx) => ({
      id: `track-${idx}`,
      provider: 'jiosaavn',
      providerTrackId: `track-${idx}`,
      title: `Track Title ${idx}`,
      artist: `Artist ${idx}`,
      album: 'Original Soundtrack',
      albumArt: thumb,
      duration: 210,
    }));

    const filtered = filterRecommendedTracks(items);
    expect(filtered).toHaveLength(1);
    expect(filtered[0].id).toBe('track-0');
  });

  it('caps any single primary artist to at most 2 tracks per recommendation shelf', () => {
    const tracks = [1, 2, 3, 4].map((n) => ({
      id: `arijit-${n}`,
      provider: 'youtube',
      providerTrackId: `arijit-${n}`,
      title: `Song ${n}`,
      artist: n === 3 ? 'Arijit Singh, Pritam' : 'Arijit Singh',
      album: `Film Soundtrack ${n}`,
      albumArt: `https://example.com/art-${n}.jpg`,
      duration: 220,
    }));
    tracks.push({
      id: 'shreya-1',
      provider: 'youtube',
      providerTrackId: 'shreya-1',
      title: 'Teri Meri',
      artist: 'Shreya Ghoshal',
      album: 'Bodyguard',
      albumArt: 'https://example.com/shreya.jpg',
      duration: 250,
    });

    const filtered = filterRecommendedTracks(tracks);
    expect(filtered.map((t) => t.id)).toEqual(['arijit-1', 'arijit-2', 'shreya-1']);
  });

  it('Ironclad Radio Anti-Dirt filter rejects Slowed+Reverb, DJ Remix, Mashup, WhatsApp Status, 8D Audio, Jukebox & Fan Covers', () => {
    const seed = {
      id: 'seed-1',
      provider: 'youtube' as const,
      providerTrackId: 'seed-1',
      title: 'Softly',
      artist: 'Karan Aujla',
      duration: 180,
    };

    const dirtyList = [
      { title: 'Softly (Slowed + Reverb)', artist: 'LoFi', duration: 200 },
      { title: 'Softly (DJ Remix)', artist: 'DJ Shadow', duration: 200 },
      { title: 'Bollywood Mashup 2025', artist: 'DJ Chetas', duration: 240 },
      { title: 'Sad Song WhatsApp Status', artist: 'Status Hub', duration: 180 },
      { title: 'With You (8D Audio)', artist: 'Audio 8D', duration: 180 },
      { title: 'Full Jukebox (45 min)', artist: 'T-Series', duration: 2700 },
      { title: 'G.O.A.T. Acoustic Cover By Fan', artist: 'Alex', duration: 195 },
      { title: 'Short Reel Snippet', artist: 'Diljit Dosanjh', duration: 45 },
    ];

    for (const bad of dirtyList) {
      expect(
        isCleanRadioTrack(
          {
            id: bad.title,
            provider: 'youtube',
            providerTrackId: bad.title,
            title: bad.title,
            artist: bad.artist,
            duration: bad.duration,
          },
          seed
        )
      ).toBe(false);
    }

    expect(
      isCleanRadioTrack(
        {
          id: 'clean-1',
          provider: 'jiosaavn',
          providerTrackId: 'clean-1',
          title: 'With You',
          artist: 'AP Dhillon',
          duration: 170,
        },
        seed
      )
    ).toBe(true);
  });
});
