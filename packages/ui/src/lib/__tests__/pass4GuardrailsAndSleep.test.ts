import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import {
  DEFAULT_SYSTEM_POWER_STATE,
  SOLSTICE_LOW_BATTERY_THRESHOLD,
  clearCachedSystemPowerState,
  evaluateSolsticeGuardrail,
  evaluateSolsticeGuardrailSync,
  getCachedSystemPowerState,
  solsticeRequiresNetworkBytes,
} from '../solsticeGuardrails';
import {
  isSolsticeTelemetryFresh,
  resolveSolsticeProgressMixNotch,
  resolveSolsticeQueueMixBridge,
} from '../solsticeMixTelemetry';
import {
  SLEEP_FADE_WINDOW_MS,
  SLEEP_TIMER_PRESETS,
  computeSleepFadeMultiplier,
  formatSleepTimerPill,
  registerSleepTimerAudioHooks,
  resetSleepTimerAudioHooks,
  shouldSuppressTransitionForSleep,
  useSleepTimerStore,
} from '../../store/useSleepTimerStore';
import { useSolsticeStore, type SolsticeMixTelemetry } from '../../store/useSolsticeStore';
import { usePlayerStore, type Track } from '../../store/usePlayerStore';

const track = (id: string, extra: Partial<Track> = {}): Track => ({
  provider: 'youtube',
  providerTrackId: id,
  id,
  title: `Track ${id}`,
  artist: 'Artist',
  duration: 240,
  ...extra,
});

const telemetry: SolsticeMixTelemetry = {
  trackAId: 'a1',
  trackBId: 'b2',
  generation: 4,
  mode: 'beatLock',
  triggerPositionMs: 120_000,
  overlapDurationSec: 8,
  compactBadgeLabel: 'BeatLock 8s',
};

describe('Pass 4 Solstice guardrails', () => {
  beforeEach(() => clearCachedSystemPowerState());

  it('allows full Solstice when healthy, charging, or on metered policy=always', () => {
    expect(
      evaluateSolsticeGuardrail({
        isCharging: true,
        batteryPercent: 80,
        powerSaverActive: false,
        isMeteredNetwork: true,
        policy: 'always',
        requiresNetworkBytes: true,
      })
    ).toEqual({ allow: true, reason: null });
  });

  it('steps down for Battery Saver even while plugged in', () => {
    expect(
      evaluateSolsticeGuardrail({
        isCharging: true,
        batteryPercent: 100,
        powerSaverActive: true,
        isMeteredNetwork: false,
        policy: 'always',
        requiresNetworkBytes: false,
      })
    ).toEqual({ allow: false, reason: 'BATTERY_SAVER' });
  });

  it('steps down for low battery below threshold only when not charging', () => {
    const low = SOLSTICE_LOW_BATTERY_THRESHOLD - 1;
    expect(
      evaluateSolsticeGuardrail({
        isCharging: false,
        batteryPercent: low,
        powerSaverActive: false,
        isMeteredNetwork: false,
        policy: 'always',
        requiresNetworkBytes: false,
      })
    ).toEqual({ allow: false, reason: 'LOW_BATTERY' });
    expect(
      evaluateSolsticeGuardrail({
        isCharging: true,
        batteryPercent: low,
        powerSaverActive: false,
        isMeteredNetwork: false,
        policy: 'always',
        requiresNetworkBytes: false,
      })
    ).toEqual({ allow: true, reason: null });
  });

  it('enforces METERED_DATA_WIFI_ONLY only when network bytes are required (0-byte local exception)', () => {
    expect(
      evaluateSolsticeGuardrail({
        isCharging: false,
        batteryPercent: 80,
        powerSaverActive: false,
        isMeteredNetwork: true,
        policy: 'wifi_only',
        requiresNetworkBytes: true,
      })
    ).toEqual({ allow: false, reason: 'METERED_DATA_WIFI_ONLY' });
    expect(
      evaluateSolsticeGuardrail({
        isCharging: false,
        batteryPercent: 80,
        powerSaverActive: false,
        isMeteredNetwork: true,
        policy: 'wifi_only',
        requiresNetworkBytes: false,
      })
    ).toEqual({ allow: true, reason: null });
  });

  it('detects local/cached track pairs for the 0-byte exception', () => {
    const localA = track('la', { provider: 'local' });
    const localB = track('lb', { provider: 'local_flac' });
    const cachedB = track('cb', { streamUrl: 'blob:https://melo.local/123' });
    const remote = track('r1');
    expect(solsticeRequiresNetworkBytes(localA, localB)).toBe(false);
    expect(solsticeRequiresNetworkBytes(localA, cachedB)).toBe(false);
    expect(solsticeRequiresNetworkBytes(localA, remote)).toBe(true);
    expect(solsticeRequiresNetworkBytes(remote, localB)).toBe(true);
  });

  it('caches system power state within TTL and returns safe defaults outside Tauri', async () => {
    const first = await getCachedSystemPowerState({ nowMs: 1000 });
    expect(first).toEqual(DEFAULT_SYSTEM_POWER_STATE);
    const second = await getCachedSystemPowerState({ nowMs: 2000 });
    expect(second).toBe(first);
    expect(
      evaluateSolsticeGuardrailSync({
        policy: 'always',
        requiresNetworkBytes: true,
        powerSaverActive: false,
        isCharging: true,
        batteryPercent: 90,
        isMeteredNetwork: false,
      })
    ).toEqual({ allow: true, reason: null });
  });
});

describe('Pass 4 Solstice mix telemetry UI helpers', () => {
  it('returns a notch for the active outgoing track and clamps fraction to 0.05–0.98', () => {
    const current = track('a1', { duration: 300 });
    expect(resolveSolsticeProgressMixNotch(telemetry, current, 300)?.fraction).toBeCloseTo(0.4, 5);
    expect(resolveSolsticeProgressMixNotch(telemetry, current, 300)?.tooltipLabel).toBe('BeatLock 8s');
    expect(
      resolveSolsticeProgressMixNotch({ ...telemetry, triggerPositionMs: 100 }, current, 300)?.fraction
    ).toBe(0.05);
    expect(
      resolveSolsticeProgressMixNotch({ ...telemetry, triggerPositionMs: 299_900 }, current, 300)
        ?.fraction
    ).toBe(0.98);
  });

  it('returns null for mismatched tracks, invalid durations, or missing telemetry', () => {
    expect(resolveSolsticeProgressMixNotch(telemetry, track('other'), 300)).toBeNull();
    expect(resolveSolsticeProgressMixNotch(telemetry, track('a1'), 0)).toBeNull();
    expect(resolveSolsticeProgressMixNotch(null, track('a1'), 300)).toBeNull();
  });

  it('places the bridge pill strictly between matching current and next tracks only', () => {
    const current = track('a1');
    const next = track('b2');
    expect(resolveSolsticeQueueMixBridge(telemetry, current, next)?.label).toBe('BeatLock 8s');
    expect(resolveSolsticeQueueMixBridge(telemetry, current, track('b3'))).toBeNull();
    expect(resolveSolsticeQueueMixBridge(telemetry, track('a2'), next)).toBeNull();
    expect(resolveSolsticeQueueMixBridge(telemetry, current, null)).toBeNull();
  });

  it('checks telemetry freshness against track boundary and generation', () => {
    expect(isSolsticeTelemetryFresh(telemetry, { trackAId: 'a1', trackBId: 'b2', generation: 4 })).toBe(true);
    expect(isSolsticeTelemetryFresh(telemetry, { generation: 5 })).toBe(false);
    expect(isSolsticeTelemetryFresh(null, { generation: 4 })).toBe(false);
  });
});

describe('Pass 4 transition-aware Sleep Timer', () => {
  const applyMasterAttenuation = vi.fn();
  const cancelSolsticeAndStandbyDeck = vi.fn();

  beforeEach(() => {
    vi.useFakeTimers();
    vi.setSystemTime(new Date('2026-12-22T00:00:00.000Z'));
    applyMasterAttenuation.mockClear();
    cancelSolsticeAndStandbyDeck.mockClear();
    registerSleepTimerAudioHooks({ applyMasterAttenuation, cancelSolsticeAndStandbyDeck });
    useSleepTimerStore.getState().cancelTimer();
    useSolsticeStore.getState().clearSolsticeState();
    usePlayerStore.setState({ isPlaying: true });
  });

  afterEach(() => {
    useSleepTimerStore.getState().cancelTimer();
    resetSleepTimerAudioHooks();
    vi.useRealTimers();
  });

  it('exposes presets 15/30/45/60 and computes the final 25s fade multiplier', () => {
    expect([...SLEEP_TIMER_PRESETS]).toEqual([15, 30, 45, 60]);
    expect(computeSleepFadeMultiplier(25_000)).toBe(1);
    expect(computeSleepFadeMultiplier(12_500)).toBe(0.5);
    expect(computeSleepFadeMultiplier(1_000)).toBeCloseTo(1000 / SLEEP_FADE_WINDOW_MS, 5);
    expect(computeSleepFadeMultiplier(0)).toBe(0);
    expect(computeSleepFadeMultiplier(-50)).toBe(0);
  });

  it('suppresses transitions for End of Track always and for imminent timed expiry only', () => {
    expect(
      shouldSuppressTransitionForSleep({ isActive: true, mode: 'endOfTrack', remainingMs: 200_000 }, 200_000, 8000)
    ).toBe(true);
    expect(
      shouldSuppressTransitionForSleep({ isActive: false, mode: 'off', remainingMs: 0 }, 200_000, 8000)
    ).toBe(false);
    expect(
      shouldSuppressTransitionForSleep({ isActive: true, mode: 'timed', remainingMs: 250_000 }, 200_000, 8000)
    ).toBe(false);
    expect(
      shouldSuppressTransitionForSleep({ isActive: true, mode: 'timed', remainingMs: 205_000 }, 200_000, 8000)
    ).toBe(true);
    expect(
      shouldSuppressTransitionForSleep({ isActive: true, mode: 'timed', remainingMs: 9_000 }, 0, 8000)
    ).toBe(true);
  });

  it('ticks timed fade 1→0, pauses and resets at expiry, and clears Solstice telemetry', () => {
    const store = useSleepTimerStore.getState();
    store.startTimed(1);
    const start = Date.now();
    expect(useSleepTimerStore.getState().endsAtMs).toBe(start + 60_000);

    useSleepTimerStore.getState().tick(start + 40_000);
    expect(useSleepTimerStore.getState().remainingMs).toBe(20_000);
    expect(useSleepTimerStore.getState().fadeMultiplier).toBeCloseTo(0.8, 5);
    expect(useSleepTimerStore.getState().isFadingOut).toBe(true);
    expect(applyMasterAttenuation).toHaveBeenCalled();

    useSolsticeStore.getState().setActiveSolsticeMixTelemetry(telemetry);
    useSleepTimerStore.getState().tick(start + 60_001);
    expect(useSleepTimerStore.getState().isActive).toBe(false);
    expect(useSleepTimerStore.getState().mode).toBe('off');
    expect(useSleepTimerStore.getState().fadeMultiplier).toBe(1);
    expect(useSolsticeStore.getState().activeSolsticeMixTelemetry).toBeNull();
    expect(usePlayerStore.getState().isPlaying).toBe(false);
  });

  it('restores full volume and extends fade window on +5m', () => {
    const store = useSleepTimerStore.getState();
    store.startTimed(1);
    const start = Date.now();
    useSleepTimerStore.getState().tick(start + 40_000);
    expect(useSleepTimerStore.getState().fadeMultiplier).toBeLessThan(1);

    useSleepTimerStore.getState().extendFiveMinutes();
    expect(useSleepTimerStore.getState().isActive).toBe(true);
    expect(useSleepTimerStore.getState().mode).toBe('timed');
    expect(useSleepTimerStore.getState().remainingMs).toBeGreaterThan(300_000);
    expect(useSleepTimerStore.getState().fadeMultiplier).toBe(1);
    expect(useSleepTimerStore.getState().isFadingOut).toBe(false);
  });

  it('cancels and restores attenuation immediately', () => {
    const store = useSleepTimerStore.getState();
    store.startTimed(1);
    useSleepTimerStore.getState().tick(Date.now() + 40_000);
    useSleepTimerStore.getState().restoreAttenuationNow();
    expect(useSleepTimerStore.getState().fadeMultiplier).toBe(1);
    expect(useSleepTimerStore.getState().isActive).toBe(true);

    useSleepTimerStore.getState().tick(Date.now() + 45_000);
    expect(useSleepTimerStore.getState().fadeMultiplier).toBeLessThan(1);
    useSleepTimerStore.getState().cancelTimer();
    expect(useSleepTimerStore.getState().isActive).toBe(false);
    expect(useSleepTimerStore.getState().mode).toBe('off');
    expect(useSleepTimerStore.getState().fadeMultiplier).toBe(1);
  });

  it('End of Track immediately cancels Solstice/standby deck, clears telemetry, and formats the pill', () => {
    useSolsticeStore.getState().setActiveSolsticeMixTelemetry(telemetry);
    useSleepTimerStore.getState().startEndOfTrack(180);
    expect(cancelSolsticeAndStandbyDeck).toHaveBeenCalledWith('sleep_end_of_track');
    expect(useSolsticeStore.getState().activeSolsticeMixTelemetry).toBeNull();
    expect(useSleepTimerStore.getState().mode).toBe('endOfTrack');
    expect(useSleepTimerStore.getState().fadeMultiplier).toBe(1);
    expect(
      formatSleepTimerPill({ isActive: true, mode: 'endOfTrack', remainingMs: 180_000 })
    ).toBe('End of Track');
    expect(formatSleepTimerPill({ isActive: true, mode: 'timed', remainingMs: 65_000 })).toBe('1:05');
    expect(formatSleepTimerPill({ isActive: false, mode: 'off', remainingMs: 0 })).toBeNull();
  });
});
