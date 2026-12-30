import { describe, it, expect } from 'vitest';
import { shouldApplyFloatingPlayerBarClearance } from '../MainLayout';

describe('MainLayout floating PlayerBar bottom clearance', () => {
  it('omits bottom clearance on Now Playing and login routes', () => {
    expect(shouldApplyFloatingPlayerBarClearance('/now-playing')).toBe(false);
    expect(shouldApplyFloatingPlayerBarClearance('/now-playing/')).toBe(false);
    expect(shouldApplyFloatingPlayerBarClearance('/now-playing?tab=lyrics')).toBe(false);
    expect(shouldApplyFloatingPlayerBarClearance('/dig')).toBe(false);
    expect(shouldApplyFloatingPlayerBarClearance('/dig/')).toBe(false);
    expect(shouldApplyFloatingPlayerBarClearance('/login')).toBe(false);
    expect(shouldApplyFloatingPlayerBarClearance('/login?next=/')).toBe(false);
  });

  it('applies bottom clearance on scrollable routes where PlayerBar floats', () => {
    expect(shouldApplyFloatingPlayerBarClearance('/')).toBe(true);
    expect(shouldApplyFloatingPlayerBarClearance('/search')).toBe(true);
    expect(shouldApplyFloatingPlayerBarClearance('/library')).toBe(true);
    expect(shouldApplyFloatingPlayerBarClearance('/history')).toBe(true);
    expect(shouldApplyFloatingPlayerBarClearance('/stats')).toBe(true);
    expect(shouldApplyFloatingPlayerBarClearance('/album/abc')).toBe(true);
    expect(shouldApplyFloatingPlayerBarClearance('/playlist/xyz')).toBe(true);
  });
});
