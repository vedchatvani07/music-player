import { create } from 'zustand';
import { usePlayerStore } from './usePlayerStore';
import { useSolsticeStore } from './useSolsticeStore';

export type SleepTimerMode = 'off' | 'timed' | 'endOfTrack';

export const SLEEP_FADE_WINDOW_MS = 25000;
export const SLEEP_TIMER_PRESETS = [15, 30, 45, 60] as const;
const TICK_INTERVAL_MS = 250;

export interface SleepTimerAudioHooks {
  cancelSolsticeAndStandbyDeck?: (reason?: string) => void;
  applyMasterAttenuation?: () => void;
}

let audioHooks: SleepTimerAudioHooks = {};
let tickHandle: ReturnType<typeof setInterval> | null = null;

export function registerSleepTimerAudioHooks(hooks: SleepTimerAudioHooks): void {
  audioHooks = { ...audioHooks, ...hooks };
}

export function resetSleepTimerAudioHooks(): void {
  audioHooks = {};
}

function stopTicker(): void {
  if (tickHandle) {
    clearInterval(tickHandle);
    tickHandle = null;
  }
}

function applyAttenuationHook(): void {
  try {
    audioHooks.applyMasterAttenuation?.();
  } catch {}
}

export function computeSleepFadeMultiplier(remainingMs: number): number {
  if (!Number.isFinite(remainingMs)) return 1;
  if (remainingMs >= SLEEP_FADE_WINDOW_MS) return 1;
  if (remainingMs <= 0) return 0;
  return Math.max(0, Math.min(1, remainingMs / SLEEP_FADE_WINDOW_MS));
}

/**
 * Transition-aware anti-wake rule:
 * - End of Track ALWAYS suppresses Solstice/crossfade transitions right away.
 * - Timed timers suppress when they would expire before or during the planned overlap.
 */
export function shouldSuppressTransitionForSleep(
  timer: { isActive: boolean; mode: SleepTimerMode; remainingMs: number },
  remainingTrackMs: number,
  overlapMs: number
): boolean {
  if (!timer.isActive) return false;
  if (timer.mode === 'endOfTrack') return true;
  if (timer.mode === 'timed') {
    return timer.remainingMs <= Math.max(0, remainingTrackMs) + Math.max(0, overlapMs) + 1500;
  }
  return false;
}

export function formatSleepTimerPill(
  timer: { isActive: boolean; mode: SleepTimerMode; remainingMs: number }
): string | null {
  if (!timer.isActive) return null;
  if (timer.mode === 'endOfTrack') return 'End of Track';
  const totalSec = Math.max(0, Math.ceil(timer.remainingMs / 1000));
  const mins = Math.floor(totalSec / 60);
  const secs = totalSec % 60;
  return `${mins}:${secs.toString().padStart(2, '0')}`;
}

interface SleepTimerState {
  isActive: boolean;
  mode: SleepTimerMode;
  endsAtMs: number | null;
  remainingMs: number;
  remainingSeconds: number;
  totalSeconds: number;
  fadeMultiplier: number;
  isFadingOut: boolean;
  isPopoverOpen: boolean;
  isModalOpen: boolean;

  startTimer: (minutes: number, fadeSec?: number) => void;
  startTimed: (minutes: number) => void;
  startEndOfTrack: (remainingSec?: number) => void;
  startEndOfSongTimer: (remainingSec?: number) => void;
  addTime: (minutes: number) => void;
  extendFiveMinutes: () => void;
  cancelTimer: () => void;
  restoreAttenuationNow: () => void;
  tick: (nowMs?: number) => void;
  setPopoverOpen: (open: boolean) => void;
  togglePopover: () => void;
  setIsModalOpen: (open: boolean) => void;
  toggleModal: () => void;
}

function beginTicker(): void {
  stopTicker();
  tickHandle = setInterval(() => {
    useSleepTimerStore.getState().tick();
  }, TICK_INTERVAL_MS);
}

export const useSleepTimerStore = create<SleepTimerState>((set, get) => {
  const finishTimedExpiry = () => {
    stopTicker();
    set({
      isActive: false,
      mode: 'off',
      endsAtMs: null,
      remainingMs: 0,
      remainingSeconds: 0,
      totalSeconds: 0,
      fadeMultiplier: 1,
      isFadingOut: false,
    });
    try {
      useSolsticeStore.getState().setActiveSolsticeMixTelemetry(null);
    } catch {}
    usePlayerStore.getState().setIsPlaying(false);
    applyAttenuationHook();
  };

  return {
    isActive: false,
    mode: 'off',
    endsAtMs: null,
    remainingMs: 0,
    remainingSeconds: 0,
    totalSeconds: 0,
    fadeMultiplier: 1,
    isFadingOut: false,
    isPopoverOpen: false,
    isModalOpen: false,

    startTimed: (minutes: number) => {
      const safeMinutes = Math.max(0.1, Number(minutes) || 0);
      const totalMs = Math.max(1000, Math.round(safeMinutes * 60_000));
      const now = Date.now();
      set({
        isActive: true,
        mode: 'timed',
        endsAtMs: now + totalMs,
        remainingMs: totalMs,
        remainingSeconds: Math.ceil(totalMs / 1000),
        totalSeconds: Math.ceil(totalMs / 1000),
        fadeMultiplier: computeSleepFadeMultiplier(totalMs),
        isFadingOut: totalMs < SLEEP_FADE_WINDOW_MS,
        isPopoverOpen: false,
        isModalOpen: false,
      });
      beginTicker();
      get().tick(now);
    },

    startTimer: (minutes: number, _fadeSec?: number) => {
      get().startTimed(minutes);
    },

    startEndOfTrack: (remainingSec?: number) => {
      stopTicker();
      const remMs = Math.max(0, Math.round((Number(remainingSec) || 0) * 1000));
      set({
        isActive: true,
        mode: 'endOfTrack',
        endsAtMs: null,
        remainingMs: remMs,
        remainingSeconds: Math.ceil(remMs / 1000),
        totalSeconds: Math.ceil(remMs / 1000),
        fadeMultiplier: 1,
        isFadingOut: false,
        isPopoverOpen: false,
        isModalOpen: false,
      });
      // Immediately cancel Solstice planning/handoff and clear mix telemetry so
      // the progress notch and queue bridge pill disappear right away.
      try {
        useSolsticeStore.getState().setActiveSolsticeMixTelemetry(null);
      } catch {}
      try {
        audioHooks.cancelSolsticeAndStandbyDeck?.('sleep_end_of_track');
      } catch {}
      applyAttenuationHook();
    },

    startEndOfSongTimer: (remainingSec?: number) => {
      get().startEndOfTrack(remainingSec);
    },

    addTime: (minutes: number) => {
      const extraMs = Math.max(0, Math.round((Number(minutes) || 0) * 60_000));
      const state = get();
      if (state.isActive && state.mode === 'timed' && state.endsAtMs !== null) {
        const newEndsAt = state.endsAtMs + extraMs;
        const newRemaining = Math.max(0, newEndsAt - Date.now());
        set({
          endsAtMs: newEndsAt,
          remainingMs: newRemaining,
          remainingSeconds: Math.ceil(newRemaining / 1000),
          totalSeconds: Math.ceil((state.totalSeconds || 0) + extraMs / 1000),
          fadeMultiplier: 1,
          isFadingOut: false,
        });
        if (!tickHandle) beginTicker();
        applyAttenuationHook();
        return;
      }
      // From End of Track or Off: convert to a timed +5m session.
      if (state.isActive && state.mode === 'endOfTrack') {
        get().startTimed(Math.max(1, extraMs / 60_000));
        return;
      }
      get().startTimed(Math.max(1, extraMs / 60_000));
    },

    extendFiveMinutes: () => {
      get().addTime(5);
    },

    cancelTimer: () => {
      stopTicker();
      set({
        isActive: false,
        mode: 'off',
        endsAtMs: null,
        remainingMs: 0,
        remainingSeconds: 0,
        totalSeconds: 0,
        fadeMultiplier: 1,
        isFadingOut: false,
        isPopoverOpen: false,
        isModalOpen: false,
      });
      applyAttenuationHook();
    },

    restoreAttenuationNow: () => {
      if (get().fadeMultiplier === 1 && !get().isFadingOut) return;
      set({ fadeMultiplier: 1, isFadingOut: false });
      applyAttenuationHook();
    },

    tick: (nowMs?: number) => {
      const state = get();
      if (!state.isActive) {
        stopTicker();
        return;
      }
      const now = nowMs ?? Date.now();
      if (state.mode === 'timed') {
        if (state.endsAtMs === null) {
          finishTimedExpiry();
          return;
        }
        const remaining = state.endsAtMs - now;
        if (remaining <= 0) {
          finishTimedExpiry();
          return;
        }
        const fadeMultiplier = computeSleepFadeMultiplier(remaining);
        set({
          remainingMs: remaining,
          remainingSeconds: Math.ceil(remaining / 1000),
          fadeMultiplier,
          isFadingOut: fadeMultiplier < 1,
        });
        applyAttenuationHook();
        return;
      }
      if (state.mode === 'endOfTrack') {
        const remaining = Math.max(0, state.remainingMs - TICK_INTERVAL_MS);
        if (remaining !== state.remainingMs) {
          set({ remainingMs: remaining, remainingSeconds: Math.ceil(remaining / 1000) });
        }
      }
    },

    setPopoverOpen: (open) => set({ isPopoverOpen: Boolean(open) }),
    togglePopover: () => set((state) => ({ isPopoverOpen: !state.isPopoverOpen })),
    setIsModalOpen: (open) => set({ isModalOpen: Boolean(open) }),
    toggleModal: () => set((state) => ({ isModalOpen: !state.isModalOpen })),
  };
});
