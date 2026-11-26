import { describe, it, expect } from 'vitest';
import { THEME_PALETTES, colorToRgba, ThemePaletteConfig } from '../themePalettes';

describe('Theme Palettes & Visual System', () => {
  it('should have all 8 supported theme palettes defined', () => {
    const requiredPalettes = [
      'chameleon',
      'amber',
      'cyberpunk',
      'tokyo',
      'nordic',
      'emerald',
      'oled',
      'minimal',
    ];

    for (const id of requiredPalettes) {
      expect(THEME_PALETTES).toHaveProperty(id);
      const palette = THEME_PALETTES[id as keyof typeof THEME_PALETTES];
      expect(palette.name).toBeTruthy();
      expect(palette.accent).toBeTruthy();
      expect(palette.glow).toBeTruthy();
    }
  });

  it('should identify minimal theme as matte with no glowing halo', () => {
    const minimal = THEME_PALETTES.minimal;
    expect(minimal.isMatte).toBe(true);
    expect(minimal.accent).toBe('#f4f4f5');
    // Glow must be transparent or strictly non-neon
    expect(minimal.glow).toContain('0)');
  });

  it('should support dynamic album chameleon theme without hardcoding orange', () => {
    const chameleon = THEME_PALETTES.chameleon;
    expect(chameleon.isChameleon).toBe(true);
    // Default fallback accent should be sky cyan (#38bdf8), not orange
    expect(chameleon.accent).toBe('#38bdf8');
    expect(chameleon.accent).not.toBe('#f59e0b');
  });

  it('should accurately convert 6-character hex colors to RGBA', () => {
    const rgba = colorToRgba('#38bdf8', 0.5);
    expect(rgba).toBe('rgba(56, 189, 248, 0.5)');
  });

  it('should accurately convert 3-character hex colors to RGBA', () => {
    const rgba = colorToRgba('#fff', 0.8);
    expect(rgba).toBe('rgba(255, 255, 255, 0.8)');
  });

  it('should apply new alpha opacity to existing rgba strings', () => {
    const input = 'rgba(100, 200, 50, 0.4)';
    const result = colorToRgba(input, 0.9);
    expect(result).toBe('rgba(100, 200, 50, 0.9)');
  });
});
