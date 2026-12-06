import { beforeEach, describe, expect, it, vi } from 'vitest';
import {
  clearHighResCoverArtCache,
  fetchHighResCoverArt,
  getArtworkFallbackUrl,
  getHighResArtworkUrl,
} from '../artworkUtils';

describe('getHighResArtworkUrl', () => {
  it('upgrades Google / YT Music artwork URLs to 1200x1200', () => {
    expect(
      getHighResArtworkUrl('https://lh3.googleusercontent.com/abc=w120-h120-l90-rj')
    ).toBe('https://lh3.googleusercontent.com/abc=w1200-h1200-l90-rj');

    expect(
      getHighResArtworkUrl('https://yt3.ggpht.com/xyz=s176-c-k-c0x00ffffff-no-rj')
    ).toBe('https://yt3.ggpht.com/xyz=w1200-h1200-l90-rj');
  });

  it('upgrades i.ytimg.com thumbnails to maxresdefault.jpg with sddefault fallback', () => {
    const orig = 'https://i.ytimg.com/vi/dQw4w9WgXcQ/hqdefault.jpg';
    const hi = getHighResArtworkUrl(orig);
    expect(hi).toBe('https://i.ytimg.com/vi/dQw4w9WgXcQ/maxresdefault.jpg');
    expect(getArtworkFallbackUrl(hi, orig)).toBe(
      'https://i.ytimg.com/vi/dQw4w9WgXcQ/sddefault.jpg'
    );
    expect(getArtworkFallbackUrl('https://i.ytimg.com/vi/dQw4w9WgXcQ/sddefault.jpg', orig)).toBe(orig);
  });

  it('upgrades JioSaavn and SoundCloud artwork thumbnails to 500x500', () => {
    expect(getHighResArtworkUrl('https://c.saavncdn.com/123/art-150x150.jpg')).toBe(
      'https://c.saavncdn.com/123/art-500x500.jpg'
    );
    expect(getHighResArtworkUrl('https://i1.sndcdn.com/artworks-abc-large.jpg')).toBe(
      'https://i1.sndcdn.com/artworks-abc-t500x500.jpg'
    );
  });
});

describe('fetchHighResCoverArt', () => {
  beforeEach(() => {
    clearHighResCoverArtCache();
    vi.restoreAllMocks();
  });

  it('fetches 1400x1400 artwork from iTunes Search and caches by artist::title', async () => {
    const fetchSpy = vi.spyOn(globalThis, 'fetch').mockResolvedValueOnce(
      new Response(
        JSON.stringify({
          results: [
            {
              trackName: 'Blinding Lights',
              artistName: 'The Weeknd',
              artworkUrl100: 'https://is1-ssl.mzstatic.com/image/thumb/Music125/v4/100x100bb.jpg',
            },
          ],
        }),
        { status: 200, headers: { 'Content-Type': 'application/json' } }
      )
    );

    const first = await fetchHighResCoverArt(
      'Blinding Lights (Official Audio)',
      'The Weeknd',
      'https://i.ytimg.com/vi/abc/hqdefault.jpg'
    );
    expect(first).toBe('https://is1-ssl.mzstatic.com/image/thumb/Music125/v4/1400x1400bb.jpg');
    expect(fetchSpy).toHaveBeenCalledTimes(1);

    const second = await fetchHighResCoverArt(
      'Blinding Lights',
      'The Weeknd',
      'https://i.ytimg.com/vi/abc/hqdefault.jpg'
    );
    expect(second).toBe(first);
    expect(fetchSpy).toHaveBeenCalledTimes(1);
  });

  it('falls back cleanly to provider-upgraded artwork when iTunes Search fails', async () => {
    vi.spyOn(globalThis, 'fetch').mockRejectedValueOnce(new Error('network error'));
    const fallback = await fetchHighResCoverArt(
      'Unknown Track',
      'Unknown Artist',
      'https://c.saavncdn.com/123/art-150x150.jpg'
    );
    expect(fallback).toBe('https://c.saavncdn.com/123/art-500x500.jpg');
  });
});
