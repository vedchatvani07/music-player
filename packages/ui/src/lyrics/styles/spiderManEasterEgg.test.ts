import { describe, it, expect } from 'vitest';
import { getSpiderManEra, isSpiderManTrack } from './spiderManEasterEgg';

describe('spiderManEasterEgg', () => {
  it('matches Tom Holland MCU tracks including Oh Yeah? by Steve Lacy and Loser by Tame Impala', () => {
    expect(getSpiderManEra('Oh Yeah?', 'Steve Lacy')).toBe('mcu');
    expect(isSpiderManTrack('Oh Yeah?', 'Steve Lacy')).toBe(true);

    expect(getSpiderManEra('Loser', 'Tame Impala')).toBe('mcu');
    expect(isSpiderManTrack('Loser', 'Tame Impala')).toBe(true);

    expect(getSpiderManEra('Left Hand Free', 'alt-J')).toBe('mcu');
  });

  it('preserves Tobey Raimi tracks and avoids false positives', () => {
    expect(getSpiderManEra('Hero', 'Chad Kroeger')).toBe('raimi');
    expect(getSpiderManEra('Vindicated', 'Dashboard Confessional')).toBe('raimi');
    expect(getSpiderManEra('Loser', 'Beck')).toBeNull();
    expect(getSpiderManEra('Oh Yeah?', 'Yello')).toBeNull();
  });
});
