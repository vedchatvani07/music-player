import React from 'react';
import type { LyricLine } from './types';
import type { LyricAlignment } from '../types/lyrics';

export function karaokeAlignClasses(align?: LyricAlignment): {
  self: string;
  text: string;
} {
  if (align === 'left') return { self: 'self-start', text: 'text-left' };
  if (align === 'right') return { self: 'self-end', text: 'text-right' };
  return { self: 'self-center', text: 'text-center' };
}

/**
 * Monochrome karaoke sweep renderer. Uses glued word groups (words never split
 * mid-word) and a clipped white overlay for smooth Apple Music-style fill.
 */
export const KaraokeLineContent: React.FC<{
  line: LyricLine;
  isActive: boolean;
  currentMs: number;
}> = ({ line, isActive, currentMs }) => {
  const words = line.words;
  if (!isActive || !words || words.length === 0) {
    return <span className="whitespace-pre-wrap">{line.text}</span>;
  }
  return (
    <span className="inline-flex flex-wrap justify-center gap-x-[0.28em] gap-y-0.5">
      {words.map((w, i) => {
        const dur = Math.max(1, w.endMs - w.startMs);
        let progress = (currentMs - w.startMs) / dur;
        if (currentMs <= w.startMs) progress = 0;
        if (progress > 1) progress = 1;
        if (progress < 0) progress = 0;
        const pct = Math.round(progress * 100);
        return (
          <span key={`${i}-${w.text}`} className="relative inline-block whitespace-nowrap">
            <span className="text-white/30">{w.text}</span>
            <span
              className="pointer-events-none absolute inset-y-0 left-0 overflow-hidden text-white will-change-[width]"
              style={{ width: `${pct}%` }}
              aria-hidden="true"
            >
              <span className="inline-block whitespace-nowrap">{w.text}</span>
            </span>
          </span>
        );
      })}
    </span>
  );
};

/**
 * Stacked, subtly smaller and lower-opacity monochrome backing-vocal sub-lines.
 */
export const BackingVocals: React.FC<{
  lines?: string[];
  align?: LyricAlignment;
  className?: string;
}> = ({ lines, align = 'center', className = '' }) => {
  if (!lines || lines.length === 0) return null;
  const { text } = karaokeAlignClasses(align);
  return (
    <div className={`flex flex-col gap-0.5 ${text} ${className}`}>
      {lines.map((sub, i) => (
        <span
          key={`${i}-${sub}`}
          className="block text-[0.6em] font-semibold leading-snug tracking-tight text-white/50"
        >
          {sub}
        </span>
      ))}
    </div>
  );
};

/**
 * Calm pulsing monochrome gap dots synced to remaining time until next vocal.
 */
export const InstrumentalGapDots: React.FC<{
  progress?: number | null;
  active?: boolean;
  compact?: boolean;
  className?: string;
}> = ({ progress = null, active = false, compact = false, className = '' }) => {
  const dots = [0, 1, 2];
  return (
    <div
      className={`flex items-center justify-center gap-2 select-none ${compact ? 'py-1.5' : 'py-3'} ${className}`}
      aria-label="Instrumental break"
      data-instrumental-gap="true"
    >
      {dots.map((i) => {
        const fill =
          progress === null
            ? 0.4
            : Math.max(0, Math.min(1, progress * 3 - i));
        return (
          <span
            key={i}
            className={`w-1.5 h-1.5 rounded-full ${active ? 'melo-gap-dot-pulse' : ''}`}
            style={{
              backgroundColor: 'rgba(255,255,255,0.85)',
              opacity: 0.16 + fill * 0.68,
              animationDelay: `${i * 180}ms`,
            }}
          />
        );
      })}
    </div>
  );
};
