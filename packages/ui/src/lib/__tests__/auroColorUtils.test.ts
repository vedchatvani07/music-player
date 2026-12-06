import { describe, expect, it } from 'vitest';
import { resolveDistinctAuroColors } from '../auroColorUtils';

function hexToHsl(hex: string) {
  const clean = hex.replace('#', '');
  const r = parseInt(clean.slice(0, 2), 16) / 255;
  const g = parseInt(clean.slice(2, 4), 16) / 255;
  const b = parseInt(clean.slice(4, 6), 16) / 255;
  const max = Math.max(r, g, b);
  const min = Math.min(r, g, b);
  const l = (max + min) / 2;
  if (max === min) return { h: 0, s: 0, l };
  const d = max - min;
  const s = l > 0.5 ? d / (2 - max - min) : d / (max + min);
  let h = 0;
  if (max === r) h = (g - b) / d + (g < b ? 6 : 0);
  else if (max === g) h = (b - r) / d + 2;
  else h = (r - g) / d + 4;
  return { h: (h / 6) * 360, s, l };
}

describe('resolveDistinctAuroColors', () => {
  it('bypasses auto-pairing completely for user custom colors', () => {
    expect(resolveDistinctAuroColors('#FF0000', '#FF0505', true)).toEqual(['#FF0000', '#FF0505']);
    expect(resolveDistinctAuroColors('#181818', '#222222', true)).toEqual(['#181818', '#222222']);
  });

  it('pairs monochrome / B&W album covers into crisp white + silver-slate', () => {
    expect(resolveDistinctAuroColors('#111111', '#E2E2E2', false)).toEqual(['#FFFFFF', '#A8B3C5']);
    expect(resolveDistinctAuroColors('#808080', '#929292', false)).toEqual(['#FFFFFF', '#A8B3C5']);
  });

  it('synthesizes an analogous contrast hue when red/blue/emerald album colors are nearly identical', () => {
    const cases: Array<[string, string]> = [
      ['#DC2626', '#E11D2E'], // single-tone red
      ['#1D4ED8', '#2563EB'], // single-tone blue
      ['#059669', '#10B981'], // single-tone emerald
    ];

    for (const [c1, c2] of cases) {
      const [out1, out2] = resolveDistinctAuroColors(c1, c2, false);
      expect(out1).toBe(c1.toUpperCase());
      expect(out2).not.toBe(c2.toUpperCase());
      const hsl1 = hexToHsl(out1);
      const hsl2 = hexToHsl(out2);
      const hueDiff = Math.min(Math.abs(hsl1.h - hsl2.h), 360 - Math.abs(hsl1.h - hsl2.h));
      expect(hueDiff).toBeGreaterThanOrEqual(35);
      expect(hsl2.s).toBeGreaterThanOrEqual(0.7);
    }
  });

  it('preserves already distinct extracted dual-color palettes', () => {
    expect(resolveDistinctAuroColors('#FF3B30', '#0A84FF', false)).toEqual(['#FF3B30', '#0A84FF']);
  });
});
