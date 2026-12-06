import { describe, expect, it } from 'vitest';
import { ALL_LYRIC_STYLES, sanitizeLyricStyleId } from '../useLyricsStyleStore';
import { LYRIC_STYLES, getLyricStyle } from '../styles';

describe('useLyricsStyleStore migration & registry', () => {
  it('migrates removed style ids safely to native', () => {
    expect(sanitizeLyricStyleId('swiss_grid')).toBe('native');
    expect(sanitizeLyricStyleId('oscilloscope')).toBe('native');
    expect(sanitizeLyricStyleId('dot_matrix')).toBe('native');
    expect(sanitizeLyricStyleId('spotlight_sweep')).toBe('native');
    expect(sanitizeLyricStyleId('camera_shutter')).toBe('native');
    expect(sanitizeLyricStyleId('midnight_rain')).toBe('native');
    expect(sanitizeLyricStyleId('ember')).toBe('native');
    expect(sanitizeLyricStyleId('fisheye')).toBe('native');
    expect(sanitizeLyricStyleId('fisheye_visual')).toBe('native');
    expect(sanitizeLyricStyleId('fisheye-visual')).toBe('native');
    expect(sanitizeLyricStyleId('unknown_style')).toBe('native');
    expect(sanitizeLyricStyleId(undefined)).toBe('native');
  });

  it('keeps all 16 lyric styles aligned between store list and style registry', () => {
    const registryIds = LYRIC_STYLES.map((s) => s.id);
    expect(ALL_LYRIC_STYLES).toHaveLength(16);
    expect(registryIds).toEqual(ALL_LYRIC_STYLES);
    for (const id of [
      'liquid_morph',
      'glass_lens',
      'gravity_drop',
      'starlight',
      'ink_water',
      'hyperspace',
    ] as const) {
      expect(sanitizeLyricStyleId(id)).toBe(id);
    }
    expect(getLyricStyle('hyperspace').name).toBe('HYPERSPACE');
  });
});
