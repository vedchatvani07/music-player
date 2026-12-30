import React from 'react';
import { renderToStaticMarkup } from 'react-dom/server';
import { describe, expect, it, beforeEach } from 'vitest';
import {
  canonicalArtistKey,
  canonicalTrackKey,
  mergeCloudBucketMaps,
  SYNC_BUCKET_KEYS,
} from '../cloudSync';
import { buildCanonicalJamTrack } from '../listenTogetherRelay';
import { computeDriftRateNudge } from '../../hooks/useListenTogetherSync';
import {
  hasAcceptedMeloPolicy,
  markMeloPolicyAccepted,
  POLICY_ACCEPTED_STORAGE_KEY,
} from '../../components/ui/PrivacyPolicyModal';
import { PlaybackTransitionsCard } from '../../components/ui/SettingsModal';
import { usePlayerStore } from '../../store/usePlayerStore';

describe('MELØ v1.0.0 Launch Pass — Canonical Sync, Wavelength Parity & Policy Gate', () => {
  beforeEach(() => {
    if (typeof window !== 'undefined' && window.localStorage) {
      window.localStorage.clear();
    }
  });

  it('includes artists bucket and merges bare vs prefixed favorite keys cleanly', () => {
    expect(SYNC_BUCKET_KEYS).toContain('artists');
    expect(canonicalTrackKey('34Na4j8AVgA', 'youtube')).toBe('yt:34Na4j8AVgA');
    expect(canonicalTrackKey('yt:34Na4j8AVgA', 'youtube')).toBe('yt:34Na4j8AVgA');
    expect(canonicalArtistKey('The Weeknd')).toBe('weeknd');

    const localFavs = {
      '34Na4j8AVgA': {
        data: { id: '34Na4j8AVgA', title: 'Starboy', source: 'youtube' },
        updatedAtMs: 1000,
        deleted: false,
      },
    };
    const remoteFavs = {
      'yt:J7p4bzqLvCw': {
        data: { id: 'yt:J7p4bzqLvCw', title: 'Blinding Lights', source: 'youtube' },
        updatedAtMs: 1200,
        deleted: false,
      },
    };
    const merged = mergeCloudBucketMaps(localFavs, remoteFavs, 'favorites');
    expect(Object.keys(merged)).toEqual(['yt:34Na4j8AVgA', 'yt:J7p4bzqLvCw']);
  });

  it('coalesces same-name playlists across devices and respects removedTrackTombstones', () => {
    const desktopPl = {
      pl_desktop_1: {
        data: {
          id: 'pl_desktop_1',
          name: 'Hindix',
          createdAtMs: 1000,
          tracks: [
            { id: 'yt:aaa', source: 'youtube', sourceId: 'aaa', title: 'Song A', addedAtMs: 1000 },
            { id: 'yt:bbb', source: 'youtube', sourceId: 'bbb', title: 'Song B', addedAtMs: 1000 },
          ],
          removedTrackTombstones: {},
        },
        updatedAtMs: 1000,
        deleted: false,
      },
    };
    const mobilePl = {
      pl_mobile_1: {
        data: {
          id: 'pl_mobile_1',
          name: 'hindix',
          createdAtMs: 1500,
          tracks: [
            { id: 'yt:ccc', source: 'youtube', sourceId: 'ccc', title: 'Song C', addedAtMs: 1500 },
          ],
          removedTrackTombstones: { 'yt:bbb': 1600 },
        },
        updatedAtMs: 1600,
        deleted: false,
      },
    };

    const merged = mergeCloudBucketMaps(desktopPl, mobilePl, 'playlists');
    expect(merged.pl_desktop_1.deleted).toBe(false);
    expect(merged.pl_mobile_1.deleted).toBe(true);
    const tracks = (merged.pl_desktop_1.data as any).tracks;
    expect(tracks.map((t: any) => t.id)).toEqual(['yt:aaa', 'yt:ccc']);
  });

  it('builds canonical Wavelength track with exact videoId & uses 50-200ms drift band', () => {
    const jamTrack = buildCanonicalJamTrack({
      id: 'yt:dQw4w9WgXcQ',
      providerTrackId: 'yt:dQw4w9WgXcQ',
      title: 'Never Gonna Give You Up',
      artist: 'Rick Astley',
      provider: 'youtube',
      duration: 213,
      albumArt: 'https://i.ytimg.com/vi/dQw4w9WgXcQ/hqdefault.jpg',
    });
    expect(jamTrack?.providerTrackId).toBe('dQw4w9WgXcQ');
    expect((jamTrack as any)?.videoId).toBe('dQw4w9WgXcQ');
    expect((jamTrack as any)?.durationMs).toBe(213000);

    expect(computeDriftRateNudge(45)).toBe(1.0);
    expect(computeDriftRateNudge(150)).toBe(1.02);
    expect(computeDriftRateNudge(-150)).toBe(0.98);
    expect(computeDriftRateNudge(250)).toBe(1.0);
  });

  it('persists melo_policy_accepted_v1 acceptance flag cleanly', () => {
    if (typeof window === 'undefined' || !window.localStorage) return;
    expect(hasAcceptedMeloPolicy()).toBe(false);
    markMeloPolicyAccepted();
    expect(window.localStorage.getItem(POLICY_ACCEPTED_STORAGE_KEY)).toBe('true');
    expect(hasAcceptedMeloPolicy()).toBe(true);
  });

  it('renders Desktop SettingsModal with Playback Transitions Off, Crossfade, Osmosis, and Solstice controls', () => {
    usePlayerStore.setState({ transitionMode: 'osmosis', crossfadeDuration: 5 });
    const html = renderToStaticMarkup(React.createElement(PlaybackTransitionsCard));
    expect(html).toContain('Playback Transitions');
    expect(html).toContain('Osmosis');
    expect(html).toContain('Crossfade');
    expect(html).toContain('Solstice');
    expect(html).toContain('Off');
    expect(html).toContain('Target Overlap Window');
  });
});
