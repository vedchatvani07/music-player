import { describe, it, expect, beforeEach } from 'vitest';
import {
  NEUTRAL_DARK_PALETTE,
  WHITE_SILVER_PALETTE,
  buildPaletteVariants,
  clearLivingCoverPaletteCacheForTest,
  resolveInitialLivingCoverState,
  seedLivingCoverPaletteCache,
} from '../../components/visualizer/LivingCoverCanvas';
import { isCinemaHidePlayerShortcut } from '../AuroCinemaPage';

describe('LivingCoverCanvas non-purple initial palette guarantees', () => {
  beforeEach(() => {
    clearLivingCoverPaletteCacheForTest();
  });

  it('starts in neutral dark (#000000/#0a0a0c) at unready opacity when no palette is extracted yet', () => {
    const state = resolveInitialLivingCoverState({
      albumArtUrl: 'https://example.com/red-cover.jpg',
      accentPrimary: '#FFFFFF',
      accentSecondary: '#CBD5E1',
    });

    expect(state.ready).toBe(false);
    expect(state.palette).toEqual(NEUTRAL_DARK_PALETTE);
    // Ensure zero purple/violet channel anywhere in initial palette
    for (const vec of Object.values(state.palette)) {
      const [r, g, b] = vec;
      expect(r).toBeLessThanOrEqual(12);
      expect(g).toBeLessThanOrEqual(12);
      expect(b).toBeLessThanOrEqual(12);
    }
  });

  it('hydrates synchronously from cached palette with ready=true on mount/re-toggle', () => {
    const redPalette = buildPaletteVariants([210, 28, 42]);
    seedLivingCoverPaletteCache('https://example.com/crimson.jpg', redPalette);

    const state = resolveInitialLivingCoverState({
      albumArtUrl: 'https://example.com/crimson.jpg',
      accentPrimary: '#FFFFFF',
      accentSecondary: '#CBD5E1',
    });

    expect(state.ready).toBe(true);
    expect(state.palette).toEqual(redPalette);
    // Red album should never drift into blue/violet secondary blobs
    expect(state.palette.c2[0]).toBeGreaterThan(state.palette.c2[2]);
    expect(state.palette.c4[0]).toBeGreaterThan(state.palette.c4[2]);
  });

  it('preserves pure White & Silver palette for monochrome covers without boosting saturation', () => {
    const mono = buildPaletteVariants([255, 255, 255], [203, 213, 225]);
    expect(mono).toEqual(WHITE_SILVER_PALETTE);

    const state = resolveInitialLivingCoverState({
      albumArtUrl: null,
      accentPrimary: '#FFFFFF',
      accentSecondary: '#CBD5E1',
    });
    expect(state.ready).toBe(true);
    expect(state.palette).toEqual(WHITE_SILVER_PALETTE);
  });
});

describe('AuroCinemaPage Hide Player (H) shortcut', () => {
  it('triggers on bare H / h keypress outside text inputs', () => {
    expect(isCinemaHidePlayerShortcut({ key: 'h' })).toBe(true);
    expect(isCinemaHidePlayerShortcut({ key: 'H' })).toBe(true);
    expect(isCinemaHidePlayerShortcut({ key: 'h', ctrlKey: true })).toBe(false);
    expect(isCinemaHidePlayerShortcut({ key: 'h', metaKey: true })).toBe(false);
    expect(isCinemaHidePlayerShortcut({ key: 'Escape' })).toBe(false);
  });

  it('ignores H keypress when focus is inside input, textarea, select, or contentEditable', () => {
    expect(
      isCinemaHidePlayerShortcut({
        key: 'h',
        target: { tagName: 'INPUT', isContentEditable: false } as unknown as EventTarget,
      })
    ).toBe(false);
    expect(
      isCinemaHidePlayerShortcut({
        key: 'H',
        target: { tagName: 'TEXTAREA', isContentEditable: false } as unknown as EventTarget,
      })
    ).toBe(false);
    expect(
      isCinemaHidePlayerShortcut({
        key: 'h',
        target: { tagName: 'DIV', isContentEditable: true } as unknown as EventTarget,
      })
    ).toBe(false);
  });
});
