import { describe, it, expect } from 'vitest';
import { isSameTrack, normalizeTrackTitle } from '../trackDeduplication';
import { Track } from '../../store/usePlayerStore';

describe('Playlist Deduplication and Duplicate Warning Logic', () => {
  const existingTrack1: Track = {
    id: 'track-1',
    providerTrackId: 'yt-1',
    provider: 'youtubei',
    title: 'Pehli Nazar Mein',
    artist: 'Pritam, Atif Aslam',
    duration: 310,
  };

  const existingTrack2: Track = {
    id: 'track-2',
    providerTrackId: 'yt-2',
    provider: 'youtubei',
    title: 'O Rangrez (From "Bhaag Milkha Bhaag")',
    artist: 'Shankar Ehsaan Loy, Shreya Ghoshal',
    duration: 385,
  };

  const playlistTracks: Track[] = [existingTrack1, existingTrack2];

  it('correctly identifies duplicates when title and artist match closely', () => {
    const candidateDuplicate: Track = {
      id: 'itunes-123',
      providerTrackId: 'itunes-123',
      provider: 'itunes',
      title: 'Pehli Nazar Mein (From "Race")',
      artist: 'Atif Aslam & Pritam',
      duration: 312,
    };

    expect(isSameTrack(existingTrack1, candidateDuplicate)).toBe(true);
  });

  it('does not flag completely different songs as duplicates', () => {
    const candidateDifferent: Track = {
      id: 'yt-3',
      providerTrackId: 'yt-3',
      provider: 'youtubei',
      title: 'Tu Jaane Na',
      artist: 'Atif Aslam',
      duration: 340,
    };

    expect(isSameTrack(existingTrack1, candidateDifferent)).toBe(false);
    expect(isSameTrack(existingTrack2, candidateDifferent)).toBe(false);
  });

  it('filters out duplicates when merging an imported playlist into an existing playlist', () => {
    const incomingImportedTracks: Track[] = [
      // Duplicate of track 1
      {
        id: 'spot-1',
        providerTrackId: 'spot-1',
        provider: 'spotify',
        title: 'Pehli Nazar Mein',
        artist: 'Atif Aslam',
      },
      // Brand new track
      {
        id: 'spot-2',
        providerTrackId: 'spot-2',
        provider: 'spotify',
        title: 'Jeena Jeena',
        artist: 'Atif Aslam',
      },
      // Duplicate of track 2
      {
        id: 'spot-3',
        providerTrackId: 'spot-3',
        provider: 'spotify',
        title: 'O Rangrez',
        artist: 'Shreya Ghoshal, Javed Bashir',
      },
      // Brand new track
      {
        id: 'spot-4',
        providerTrackId: 'spot-4',
        provider: 'spotify',
        title: 'Tere Sang Yaara',
        artist: 'Atif Aslam',
      },
    ];

    const newTracks = incomingImportedTracks.filter(
      (incoming) => !playlistTracks.some((ex) => isSameTrack(ex, incoming))
    );
    const skippedCount = incomingImportedTracks.length - newTracks.length;

    expect(skippedCount).toBe(2);
    expect(newTracks.length).toBe(2);
    expect(newTracks.map((t) => t.title)).toEqual(['Jeena Jeena', 'Tere Sang Yaara']);
  });

  it('triggers duplicate warning flag when a single track is already in the target playlist', () => {
    const trackToAdd: Track = {
      id: 'jio-99',
      providerTrackId: 'jio-99',
      provider: 'jiosaavn',
      title: 'Pehli Nazar Mein',
      artist: 'Atif Aslam',
    };

    const isDuplicate = playlistTracks.some((t) => isSameTrack(t, trackToAdd));
    expect(isDuplicate).toBe(true);

    const nonDuplicateTrack: Track = {
      id: 'jio-100',
      providerTrackId: 'jio-100',
      provider: 'jiosaavn',
      title: 'Woh Lamhe',
      artist: 'Atif Aslam',
    };
    const isNonDuplicate = playlistTracks.some((t) => isSameTrack(t, nonDuplicateTrack));
    expect(isNonDuplicate).toBe(false);
  });

  it('relevance sorting prioritizes official matching songs over obscure covers', () => {
    const cleanQuery = 'pehli nazar mein atif aslam';
    const rawResults: Track[] = [
      { id: '1', providerTrackId: '1', provider: 'youtubei', title: 'Pehli Nazar Mein', artist: 'Kumar Sanu' },
      { id: '2', providerTrackId: '2', provider: 'youtubei', title: 'Pehli Nazar Mein', artist: 'Akhil Gautam' },
      { id: '3', providerTrackId: '3', provider: 'youtubei', title: 'Pehli Nazar Mein', artist: 'Pritam, Atif Aslam' },
      { id: '4', providerTrackId: '4', provider: 'youtubei', title: 'Raja Ko Rani Se', artist: 'Kumar Sanu' },
    ];

    const qLower = cleanQuery.toLowerCase();
    const words = qLower.split(' ').filter((w) => w.length > 2);

    const sorted = [...rawResults].sort((a, b) => {
      const aTitleMatch = a.title.toLowerCase() === qLower;
      const bTitleMatch = b.title.toLowerCase() === qLower;
      if (aTitleMatch && !bTitleMatch) return -1;
      if (!aTitleMatch && bTitleMatch) return 1;

      const aArtistScore = words.filter((w) => a.artist.toLowerCase().includes(w)).length;
      const bArtistScore = words.filter((w) => b.artist.toLowerCase().includes(w)).length;
      if (aArtistScore !== bArtistScore) return bArtistScore - aArtistScore;

      return 0;
    });

    expect(sorted[0].artist).toBe('Pritam, Atif Aslam');
  });

  it('strictly prevents metadata-audio mismatch by rejecting unrelated candidate tracks', () => {
    const westernTrack: Track = {
      id: 'itunes-blinding-lights',
      providerTrackId: 'itunes-blinding-lights',
      provider: 'itunes',
      title: 'Blinding Lights',
      artist: 'The Weeknd',
      duration: 200,
    };

    // A random candidate returned by search when query is fuzzy
    const unrelatedCandidate = {
      title: 'Chori Chori',
      artist: 'Sunidhi Chauhan',
    };

    expect(isSameTrack(westernTrack, unrelatedCandidate)).toBe(false);

    // Another candidate with partial generic word match
    const partialMatchDifferentSong = {
      title: 'Lights Go Down',
      artist: 'The Weeknd',
    };
    expect(isSameTrack(westernTrack, partialMatchDifferentSong)).toBe(false);

    // Exact matching candidate
    const authenticMatch = {
      title: 'Blinding Lights',
      artist: 'The Weeknd',
    };
    expect(isSameTrack(westernTrack, authenticMatch)).toBe(true);
  });
});
