import { describe, it, expect, beforeEach } from 'vitest';
import {
  trackMatchesTargetArtist,
  isJunkDiscoveryVariant,
  discoveryBaseTrackKey,
} from '../unheardDiscovery';
import {
  detectChorusStartSeconds,
  extractPlainChorusExcerpt,
} from '../digChorusDetector';
import { useDiscoveryStore } from '../../store/useDiscoveryStore';
import type { LyricLine } from '../../types/lyrics';

describe('unheardDiscovery exact matching & normalization', () => {
  it('matches exact artists and collaborators without substring leaks', () => {
    expect(trackMatchesTargetArtist('Drake', 'Drake')).toBe(true);
    expect(trackMatchesTargetArtist('Drake, 21 Savage', 'Drake')).toBe(true);
    expect(trackMatchesTargetArtist('21 Savage feat. Drake', 'Drake')).toBe(true);
    expect(trackMatchesTargetArtist('Nick Drake', 'Drake')).toBe(false);
    expect(trackMatchesTargetArtist('The Libertines - Indie Classics', 'Drake')).toBe(false);
  });

  it('blocks junk variants and normalizes base track keys', () => {
    expect(isJunkDiscoveryVariant('Starboy (Live)')).toBe(true);
    expect(isJunkDiscoveryVariant('Starboy (Slowed + Reverb)')).toBe(true);
    expect(isJunkDiscoveryVariant('Starboy (Instrumental)')).toBe(true);
    expect(isJunkDiscoveryVariant('Starboy (Instrumental)', { allowInstrumental: true })).toBe(false);
    expect(isJunkDiscoveryVariant('Starboy')).toBe(false);

    expect(discoveryBaseTrackKey('Starboy (Live)', 'The Weeknd')).toBe(
      discoveryBaseTrackKey('Starboy', 'The Weeknd')
    );
    expect(discoveryBaseTrackKey('Midnight City - Remastered', 'M83')).toBe(
      discoveryBaseTrackKey('Midnight City', 'M83')
    );
  });
});

describe('digChorusDetector English & Hindi Devanagari matras', () => {
  it('detects repeated 2-line chorus with English and Hindi combining matras', () => {
    const englishLines: LyricLine[] = [
      { text: 'Walking down the quiet street', start: 4, end: 8 },
      { text: 'Shadows dancing at my feet', start: 8, end: 12 },
      { text: 'We are golden in the night', start: 26, end: 30 },
      { text: 'Hold the fire till the light', start: 30, end: 34 },
      { text: 'Another verse goes slowly by', start: 52, end: 56 },
      { text: 'Looking up into the sky', start: 56, end: 60 },
      { text: 'We are golden in the night', start: 84, end: 88 },
      { text: 'Hold the fire till the light', start: 88, end: 92 },
    ];
    expect(detectChorusStartSeconds(englishLines, 180)).toBe(26);

    const hindiLines: LyricLine[] = [
      { text: 'शाम की हवा चली थी', start: 5, end: 9 },
      { text: 'दिल की बात कही थी', start: 9, end: 13 },
      { text: 'तुम मिले तो खिल गए हम', start: 30, end: 35 },
      { text: 'सारी दुनिया भूल गए हम', start: 35, end: 40 },
      { text: 'राहों में उजाला है', start: 60, end: 64 },
      { text: 'ख़्वाबों ने संभाला है', start: 64, end: 68 },
      { text: 'तुम मिले तो खिल गए हम', start: 90, end: 95 },
      { text: 'सारी दुनिया भूल गए हम', start: 95, end: 100 },
    ];
    expect(detectChorusStartSeconds(hindiLines, 200)).toBe(30);
  });

  it('extracts repeated 2–4 line plain chorus excerpt', () => {
    const plain = [
      'First verse line one',
      'First verse line two',
      '',
      'Hook line alpha',
      'Hook line beta',
      '',
      'Second verse line one',
      'Second verse line two',
      '',
      'Hook line alpha',
      'Hook line beta',
    ].join('\n');
    expect(extractPlainChorusExcerpt(plain)).toEqual([
      'Hook line alpha',
      'Hook line beta',
    ]);
  });
});

describe('useDiscoveryStore steering & dismissal', () => {
  beforeEach(() => {
    useDiscoveryStore.setState({
      query: {
        language: 'any',
        era: 'any',
        artistScope: 'selectedArtists',
        moods: [],
        seedArtists: [],
        limit: 24,
      },
      candidates: [],
      loadedQueryKey: null,
      boostedArtists: [],
      penalizedArtists: [],
    });
  });

  it('clears boostedArtists and penalizedArtists when query changes', () => {
    const store = useDiscoveryStore.getState();
    store.boostArtist('The Weeknd');
    store.penalizeArtist('Drake');
    expect(useDiscoveryStore.getState().boostedArtists).toEqual(['The Weeknd']);
    expect(useDiscoveryStore.getState().penalizedArtists).toEqual(['Drake']);

    store.setQuery({ language: 'hindi' });
    expect(useDiscoveryStore.getState().boostedArtists).toEqual([]);
    expect(useDiscoveryStore.getState().penalizedArtists).toEqual([]);
  });

  it('removes dismissed candidate immediately and records loadedQueryKey', () => {
    const candA = {
      track: {
        id: 'dz-1',
        providerTrackId: 'dz-1',
        provider: 'youtube' as const,
        title: 'Alpha Song',
        artist: 'Artist A',
        duration: 180,
      },
      previewUrl: 'https://cdnt-preview.dzcdn.net/expired-token.mp3',
      reasonTag: 'Unheard',
    };
    const candB = {
      track: {
        id: 'dz-2',
        providerTrackId: 'dz-2',
        provider: 'youtube' as const,
        title: 'Beta Song',
        artist: 'Artist B',
        duration: 190,
      },
      reasonTag: 'Unheard',
    };

    const store = useDiscoveryStore.getState();
    store.setCandidates([candA, candB]);
    expect(useDiscoveryStore.getState().loadedQueryKey).toBeTruthy();

    // Warm cache MUST strip ephemeral Deezer previewUrl tokens
    const rawCached = localStorage.getItem(
      `dig_warm_${useDiscoveryStore.getState().loadedQueryKey}`
    );
    expect(rawCached).toBeTruthy();
    expect(rawCached).not.toContain('previewUrl');
    expect(rawCached).not.toContain('expired-token');

    store.dismissCandidate(candA);
    expect(useDiscoveryStore.getState().candidates.map((c) => c.track.id)).toEqual(['dz-2']);
  });
});
