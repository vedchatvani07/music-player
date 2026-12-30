'use client';

import React, { useEffect, useRef } from 'react';
import { Moon, Plus } from 'lucide-react';
import {
  useSleepTimerStore,
  SLEEP_TIMER_PRESETS,
  formatSleepTimerPill,
} from '../../store/useSleepTimerStore';

/**
 * Monochrome Sleep Timer control with a calm popover:
 * presets (15m / 30m / 45m / 60m / End of Track), plus +5m and Off when armed.
 */
export function SleepTimerControl({ compact = false }: { compact?: boolean }) {
  const isActive = useSleepTimerStore((s) => s.isActive);
  const mode = useSleepTimerStore((s) => s.mode);
  const remainingMs = useSleepTimerStore((s) => s.remainingMs);
  const isPopoverOpen = useSleepTimerStore((s) => s.isPopoverOpen);
  const togglePopover = useSleepTimerStore((s) => s.togglePopover);
  const setPopoverOpen = useSleepTimerStore((s) => s.setPopoverOpen);
  const startTimed = useSleepTimerStore((s) => s.startTimed);
  const startEndOfTrack = useSleepTimerStore((s) => s.startEndOfTrack);
  const extendFiveMinutes = useSleepTimerStore((s) => s.extendFiveMinutes);
  const cancelTimer = useSleepTimerStore((s) => s.cancelTimer);
  const rootRef = useRef<HTMLDivElement>(null);

  useEffect(() => {
    if (!isPopoverOpen || typeof document === 'undefined') return;
    const onDocClick = (e: MouseEvent) => {
      if (rootRef.current && !rootRef.current.contains(e.target as Node)) {
        setPopoverOpen(false);
      }
    };
    const onKey = (e: KeyboardEvent) => {
      if (e.key === 'Escape') setPopoverOpen(false);
    };
    document.addEventListener('mousedown', onDocClick);
    document.addEventListener('keydown', onKey);
    return () => {
      document.removeEventListener('mousedown', onDocClick);
      document.removeEventListener('keydown', onKey);
    };
  }, [isPopoverOpen, setPopoverOpen]);

  const pill = formatSleepTimerPill({ isActive, mode, remainingMs });

  return (
    <div className="relative" ref={rootRef}>
      <button
        type="button"
        data-testid="sleep-timer-button"
        onClick={(e) => {
          e.stopPropagation();
          togglePopover();
        }}
        className={`flex items-center gap-1.5 rounded-full border transition-colors cursor-pointer ${
          compact ? 'px-2 py-0.5 text-[10px]' : 'px-2.5 py-1 text-[11px]'
        } ${
          isActive
            ? 'bg-white/10 text-white border-white/25'
            : 'bg-white/[0.04] text-zinc-400 border-white/10 hover:text-white hover:bg-white/[0.08]'
        }`}
        title="Sleep Timer"
        aria-label="Sleep Timer"
      >
        <Moon className="w-3.5 h-3.5" />
        {pill && (
          <span
            data-testid="sleep-timer-pill"
            className="font-mono tabular-nums font-semibold tracking-tight"
          >
            {pill}
          </span>
        )}
      </button>

      {isPopoverOpen && (
        <div
          data-testid="sleep-timer-popover"
          onClick={(e) => e.stopPropagation()}
          className="absolute bottom-full right-0 mb-2 w-52 p-2 rounded-xl bg-zinc-950/95 border border-white/15 shadow-2xl backdrop-blur-xl z-50 space-y-1.5"
        >
          <div className="px-1.5 pt-0.5 pb-1 text-[10px] font-semibold uppercase tracking-wider text-zinc-500">
            Sleep Timer
          </div>
          <div className="grid grid-cols-2 gap-1">
            {SLEEP_TIMER_PRESETS.map((mins) => (
              <button
                key={mins}
                type="button"
                onClick={() => startTimed(mins)}
                className={`px-2 py-1.5 rounded-lg text-[11px] font-semibold border transition-colors cursor-pointer ${
                  isActive && mode === 'timed' && Math.abs(remainingMs / 60000 - mins) < 0.05
                    ? 'bg-white/15 text-white border-white/20'
                    : 'bg-white/[0.03] text-zinc-300 border-white/5 hover:bg-white/[0.08] hover:text-white'
                }`}
              >
                {mins}m
              </button>
            ))}
          </div>
          <button
            type="button"
            onClick={() => startEndOfTrack()}
            className={`w-full px-2 py-1.5 rounded-lg text-[11px] font-semibold border transition-colors cursor-pointer ${
              isActive && mode === 'endOfTrack'
                ? 'bg-white/15 text-white border-white/20'
                : 'bg-white/[0.03] text-zinc-300 border-white/5 hover:bg-white/[0.08] hover:text-white'
            }`}
          >
            End of Track
          </button>

          {isActive && (
            <div className="pt-1.5 border-t border-white/10 flex items-center gap-1">
              <button
                type="button"
                onClick={() => extendFiveMinutes()}
                className="flex-1 flex items-center justify-center gap-1 px-2 py-1.5 rounded-lg text-[11px] font-semibold bg-white/[0.05] text-zinc-200 hover:bg-white/[0.1] border border-white/10 transition-colors cursor-pointer"
              >
                <Plus className="w-3 h-3" /> 5m
              </button>
              <button
                type="button"
                onClick={() => cancelTimer()}
                className="flex-1 px-2 py-1.5 rounded-lg text-[11px] font-semibold bg-white/[0.05] text-zinc-300 hover:bg-white/[0.1] hover:text-white border border-white/10 transition-colors cursor-pointer"
              >
                Off
              </button>
            </div>
          )}
        </div>
      )}
    </div>
  );
}
