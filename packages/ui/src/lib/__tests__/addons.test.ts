import { beforeEach, describe, expect, it, vi } from 'vitest';
import { extractYouTubeVideoId } from '../sponsorBlock';
import {
  clearExternalLosslessCache,
  DEFAULT_EXTERNAL_LOSSLESS_URL,
  downloadTrackAsFlac,
  normalizeExternalAddonBaseUrl,
  resolveExternalLosslessStream,
} from '../externalLosslessAddon';
import { matchWordIcon } from '../../lyrics/wordIcons';
import { useUIStore } from '../../store/useUIStore';

describe('sponsorBlock helpers', () => {
  it('extracts valid 11-character YouTube IDs with or without yt- prefix', () => {
    expect(
      extractYouTubeVideoId({
        provider: 'youtube',
        providerTrackId: 'yt-yRVotpLaCD4',
        title: 'Test',
        artist: 'Artist',
      })
    ).toBe('yRVotpLaCD4');

    expect(
      extractYouTubeVideoId({
        provider: 'youtube',
        providerTrackId: 'dQw4w9WgXcQ',
        title: 'Test',
        artist: 'Artist',
      })
    ).toBe('dQw4w9WgXcQ');

    expect(
      extractYouTubeVideoId({
        provider: 'jiosaavn',
        providerTrackId: 'js_12345',
        title: 'Test',
        artist: 'Artist',
      })
    ).toBeNull();
  });
});

describe('externalLosslessAddon helpers', () => {
  beforeEach(() => {
    clearExternalLosslessCache();
    vi.restoreAllMocks();
  });

  it('preconfigures the default external lossless extension URL for fresh installs', () => {
    expect(DEFAULT_EXTERNAL_LOSSLESS_URL).toBe('');
  });

  it('normalizes valid http/https server URLs (including subpaths) and rejects invalid ones', () => {
    expect(normalizeExternalAddonBaseUrl('https://lossless.example.com///')).toBe(
      'https://lossless.example.com'
    );
    expect(normalizeExternalAddonBaseUrl('https://lossless.example.com/a/')).toBe(
      'https://lossless.example.com/a'
    );
    expect(normalizeExternalAddonBaseUrl('http://127.0.0.1:4500/echo/')).toBe(
      'http://127.0.0.1:4500/echo'
    );
    expect(normalizeExternalAddonBaseUrl('ftp://bad.example.com')).toBeNull();
    expect(normalizeExternalAddonBaseUrl('not a url')).toBeNull();
    expect(normalizeExternalAddonBaseUrl('')).toBeNull();
  });

  it('passes quality preference to /search and serves cached stream URLs for 15 minutes', async () => {
    useUIStore.getState().setExternalLosslessUrl('https://lossless.example.com/a/');
    useUIStore.getState().setExternalLosslessQuality('HIGH');

    const fetchSpy = vi
      .spyOn(globalThis, 'fetch')
      .mockResolvedValueOnce(
        new Response(JSON.stringify({ results: [{ id: 'trk-1' }] }), {
          status: 200,
          headers: { 'Content-Type': 'application/json' },
        })
      )
      .mockResolvedValueOnce(
        new Response(JSON.stringify({ url: 'https://cdn.example.com/audio.m4a' }), {
          status: 200,
          headers: { 'Content-Type': 'application/json' },
        })
      );

    const track = {
      id: 'yt-123',
      provider: 'youtube' as const,
      providerTrackId: '123',
      title: 'Starboy',
      artist: 'The Weeknd',
    };

    const hit1 = await resolveExternalLosslessStream(track);
    expect(hit1).toMatchObject({
      streamUrl: 'https://cdn.example.com/audio.m4a',
      label: 'Lossless Server',
      quality: 'HIGH',
    });
    expect(hit1?.addonUrl).toBe('https://lossless.example.com/a');
    expect(fetchSpy).toHaveBeenCalledTimes(2);
    expect(String(fetchSpy.mock.calls[0][0])).toBe(
      'https://lossless.example.com/a/search?q=Starboy+The+Weeknd&quality=HIGH'
    );

    const hit2 = await resolveExternalLosslessStream(track);
    expect(hit2).toEqual(hit1);
    expect(fetchSpy).toHaveBeenCalledTimes(2);
  });

  it('requires configured server URL for downloadTrackAsFlac', async () => {
    useUIStore.getState().setExternalLosslessUrl('');
    const res = await downloadTrackAsFlac({
      id: 'yt-123',
      provider: 'youtube',
      providerTrackId: '123',
      title: 'Starboy',
      artist: 'The Weeknd',
    });
    expect(res.ok).toBe(false);
  });

  it('matches expanded music-lyric vocabulary in wordIcons', () => {
    expect(matchWordIcon('money')?.emoji).toBe('💸');
    expect(matchWordIcon('cup')?.emoji).toBe('🥤');
    expect(matchWordIcon('pain')?.emoji).toBe('💔');
    expect(matchWordIcon('whip')?.emoji).toBe('🏎️');
    expect(matchWordIcon('starboy')?.emoji).toBe('⭐');
    expect(matchWordIcon('kill')?.emoji).toBe('💀');
  });
});
