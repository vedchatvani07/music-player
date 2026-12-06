import { describe, it, expect } from 'vitest';
import {
  parseFollowerCount,
  sortArtistsByRank,
  selectTopResult,
  resolveSpellingSuggestion,
  matchLocalLibrarySuggestions,
} from '../searchRanking';

describe('searchRanking', () => {
  describe('parseFollowerCount', () => {
    it('strips commas including Indian grouping and parses suffixes', () => {
      expect(parseFollowerCount('654 Followers')).toBe(654);
      expect(parseFollowerCount('1,83,893 Followers')).toBe(183893);
      expect(parseFollowerCount('85')).toBe(85);
      expect(parseFollowerCount('2.5K subscribers')).toBe(2500);
      expect(parseFollowerCount('45.6M Followers')).toBe(45600000);
      expect(parseFollowerCount('1.2B')).toBe(1200000000);
      expect(parseFollowerCount({ subscribers: '1,83,893 Followers' })).toBe(183893);
    });
  });

  describe('sortArtistsByRank', () => {
    it('places major artists (>= 100k followers) above tiny 85/654-follower channels', () => {
      const ranked = sortArtistsByRank(
        [
          { id: 'small-exact', name: 'After Hours', subscribers: '654 Followers' },
          { id: 'tiny-exact', name: 'Weekend', subscribers: '85 Followers' },
          { id: 'major-1', name: 'The Weeknd', subscribers: '82,500,000 Followers' },
          { id: 'major-2', name: 'Arijit Singh', subscribers: '1,83,893 Followers' },
        ],
        'After Hours'
      );

      expect(ranked[0].name).toBe('The Weeknd');
      expect(ranked[1].name).toBe('Arijit Singh');
      expect(ranked[2].name).toBe('After Hours');
      expect(ranked[3].name).toBe('Weekend');
    });

    it('keeps exact major-artist match at the very front ahead of larger non-exact major artists', () => {
      const ranked = sortArtistsByRank(
        [
          { id: 'other-major', name: 'Weeknd Remixes', subscribers: '2,000,000 Followers' },
          { id: 'exact-major', name: 'The Weeknd', subscribers: '1,83,893 Followers' },
          { id: 'tiny-exact', name: 'The Weeknd', subscribers: '85 Followers' },
        ],
        'weeknd'
      );

      expect(ranked[0].id).toBe('exact-major');
      expect(ranked[1].id).toBe('other-major');
      expect(ranked[2].id).toBe('tiny-exact');
    });
  });

  describe('selectTopResult', () => {
    it('demotes < 100k artist match and promotes Songs[0] for "After Hours"', () => {
      const top = selectTopResult({
        query: 'After Hours',
        songs: [
          {
            id: 'song-after-hours',
            title: 'After Hours',
            artist: 'The Weeknd',
            providerTrackId: 'yt-after-hours',
            albumArt: 'https://example.com/after-hours.jpg',
          },
        ],
        artists: [
          {
            id: 'tiny-ah',
            name: 'After Hours',
            subscribers: '654 Followers',
            thumbnail: 'https://example.com/tiny.jpg',
          },
          {
            id: 'major-wknd',
            name: 'The Weeknd',
            subscribers: '82M Followers',
            thumbnail: 'https://example.com/weeknd.jpg',
          },
        ],
      });

      expect(top).not.toBeNull();
      expect(top?.type).toBe('song');
      expect(top?.data.title).toBe('After Hours');
      expect(top?.data.artist).toBe('The Weeknd');
    });

    it('keeps Artist in TOP RESULT when the matched artist clears >= 100,000 followers', () => {
      const top = selectTopResult({
        query: 'The Weeknd',
        songs: [{ id: 's1', title: 'Blinding Lights', artist: 'The Weeknd' }],
        artists: [
          { id: 'tiny', name: 'The Weeknd', subscribers: '85 Followers' },
          { id: 'real', name: 'The Weeknd', subscribers: '1,83,893 Followers' },
        ],
      });

      expect(top?.type).toBe('artist');
      expect(top?.data.id).toBe('real');
      expect(top?.data.followerCount).toBe(183893);
    });

    it('keeps a < 100k Artist in TOP RESULT only when no songs matched', () => {
      const top = selectTopResult({
        query: 'Obscure Bedroom Project',
        songs: [],
        artists: [{ id: 'niche', name: 'Obscure Bedroom Project', subscribers: '654 Followers' }],
      });

      expect(top?.type).toBe('artist');
      expect(top?.data.id).toBe('niche');
    });
  });

  describe('resolveSpellingSuggestion', () => {
    it('corrects "weekend" to "The Weeknd" when top artist is under 100k', () => {
      const fix = resolveSpellingSuggestion('weekend', 'the weeknd', [
        { id: 'tiny', name: 'Weekend', subscribers: '654 Followers' },
      ]);

      expect(fix).not.toBeNull();
      expect(fix?.suggestedQuery).toBe('The Weeknd');
    });

    it('does not suggest a spelling override when a major artist already matches', () => {
      const fix = resolveSpellingSuggestion('the weeknd', 'the weeknd', [
        { id: 'major', name: 'The Weeknd', subscribers: '82,000,000 Followers' },
      ]);

      expect(fix).toBeNull();
    });
  });

  describe('matchLocalLibrarySuggestions', () => {
    it('returns up to 2 deduplicated fuzzy matches from Favorites and Recently Played', () => {
      const matches = matchLocalLibrarySuggestions(
        'after',
        [
          { id: '1', title: 'After Hours', artist: 'The Weeknd' },
          { id: '2', title: 'Afterglow', artist: 'Ed Sheeran' },
          { id: '3', title: 'After Dark', artist: 'Mr.Kitty' },
        ],
        [{ id: '1', title: 'After Hours', artist: 'The Weeknd' }],
        2
      );

      expect(matches).toHaveLength(2);
      expect(matches.map((m) => m.id)).toEqual(['1', '2']);
    });
  });
});
