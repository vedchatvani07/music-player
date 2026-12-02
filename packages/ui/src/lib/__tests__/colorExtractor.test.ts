import { describe, it, expect } from 'vitest';
import { extractColorsFromImageData, NEUTRAL_FALLBACK_COLORS } from '../colorExtractor';
import { getSpiderManEra, isSpiderManTrack } from '../../lyrics/styles/spiderManEasterEgg';

function makeImageBuffer(totalPixels: number, fillFn: (idx: number) => [number, number, number]): Uint8ClampedArray {
  const buf = new Uint8ClampedArray(totalPixels * 4);
  for (let i = 0; i < totalPixels; i++) {
    const [r, g, b] = fillFn(i);
    buf[i * 4] = r;
    buf[i * 4 + 1] = g;
    buf[i * 4 + 2] = b;
    buf[i * 4 + 3] = 255;
  }
  return buf;
}

describe('Unified Smart Color Extractor & Spider-Man Eras', () => {
  it('returns crisp Pure White + Silver on monochrome/B&W covers without purple/cyan hallucination', () => {
    const pixels = makeImageBuffer(64 * 64, (i) => {
      const shade = (i * 13) % 240;
      return [shade, shade, shade];
    });
    expect(extractColorsFromImageData(pixels)).toEqual(NEUTRAL_FALLBACK_COLORS);
  });

  it('preserves dark crimson accents (e.g. Echoes of Silence) spanning only ~7% of a dark/B&W cover', () => {
    const total = 64 * 64;
    const pixels = makeImageBuffer(total, (i) => {
      if (i < Math.round(total * 0.07)) {
        return [82, 10, 16]; // dark crimson red
      }
      const gray = i % 2 === 0 ? 18 : 225;
      return [gray, gray, gray];
    });
    const [c1] = extractColorsFromImageData(pixels);
    const r = parseInt(c1.slice(1, 3), 16);
    const g = parseInt(c1.slice(3, 5), 16);
    const b = parseInt(c1.slice(5, 7), 16);
    expect(r).toBeGreaterThan(130);
    expect(r).toBeGreaterThan(g * 1.8);
    expect(r).toBeGreaterThan(b * 1.8);
  });

  it('routes Spider-Man eras, hardcoded non-OST tracks, and returns null for unrelated tracks', () => {
    // Spider-Verse
    expect(getSpiderManEra("What's Up Danger", 'Blackway & Black Caviar', 'Spider-Man: Into the Spider-Verse')).toBe('spiderverse');
    expect(getSpiderManEra('Sunflower (feat. Swae Lee)', 'Post Malone, Swae Lee', '')).toBe('spiderverse');
    expect(getSpiderManEra('Danger (Spider)', 'Offset & JID', '')).toBe('spiderverse');
    expect(getSpiderManEra('Hide', 'Juice WRLD', '')).toBe('spiderverse');
    expect(getSpiderManEra('Way Up', 'Jaden', '')).toBe('spiderverse');

    // MCU
    expect(getSpiderManEra('Left Hand Free (Remastered)', 'alt-J', '')).toBe('mcu');
    expect(getSpiderManEra('Blitzkrieg Bop', 'Ramones', '')).toBe('mcu');
    expect(getSpiderManEra('Back In Black', 'AC/DC', '')).toBe('mcu');
    expect(getSpiderManEra('Time to Pretend', 'MGMT', '')).toBe('mcu');
    expect(getSpiderManEra('Arachnoverture', 'Michael Giacchino', 'Spider-Man: No Way Home')).toBe('mcu');

    // Raimi
    expect(getSpiderManEra('Hero', 'Chad Kroeger & Josey Scott', '')).toBe('raimi');
    expect(getSpiderManEra('Vindicated', 'Dashboard Confessional', '')).toBe('raimi');
    expect(getSpiderManEra('Drive That Funky Soul', 'James Brown', '')).toBe('raimi');
    expect(getSpiderManEra('Gifts and Curses', 'Yellowcard', '')).toBe('raimi');

    // TASM 2
    expect(getSpiderManEra('Main Titles', 'Hans Zimmer', 'The Amazing Spider-Man 2')).toBe('tasm2');
    expect(getSpiderManEra("It's On Again (feat. Kendrick Lamar)", 'Alicia Keys', '')).toBe('tasm2');
    expect(getSpiderManEra('Gone, Gone, Gone', 'Phillip Phillips', '')).toBe('tasm2');
    expect(getSpiderManEra("'Til Kingdom Come", 'Coldplay', '')).toBe('tasm2');

    // Generic Spider-Man fallback -> tasm2
    expect(getSpiderManEra('Spider-Man Theme', 'Orchestra', '')).toBe('tasm2');

    // Non-Spider-Man -> null & false (and false positive checks)
    expect(getSpiderManEra('Blinding Lights', 'The Weeknd', 'After Hours')).toBeNull();
    expect(getSpiderManEra('Here', 'Alessia Cara', 'Know-It-All')).toBeNull();
    expect(getSpiderManEra('Hero', 'Enrique Iglesias', 'Escape')).toBeNull();
    expect(isSpiderManTrack('Blinding Lights', 'The Weeknd', 'After Hours')).toBe(false);
    expect(isSpiderManTrack('Am I Dreaming', 'Metro Boomin & A$AP Rocky', '')).toBe(true);
  });
});
