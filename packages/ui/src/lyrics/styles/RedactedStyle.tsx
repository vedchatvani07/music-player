import React, { useMemo } from 'react';
import { LyricLine, LyricStyleProps } from '../types';
import { useLyricsStyleStore } from '../useLyricsStyleStore';

export const RedactedStyle: React.FC<LyricStyleProps> = ({
  timeline,
  activeSnapshot,
  onSeek,
  className,
  trackTitle,
}) => {
  const cinemaFullscreen = useLyricsStyleStore((s) => s.cinemaFullscreen);
  const { activeLineIndex, activeWordIndex, wordProgress, lineProgress, isInstrumental } =
    activeSnapshot;

  const isWordSynced = timeline.mode === 'word_synced';

  const windowLines = useMemo(() => {
    if (!timeline.lines.length) return [];
    const center = Math.max(0, activeLineIndex);
    const start = Math.max(0, center - 1);
    const end = Math.min(timeline.lines.length, center + 3);
    return timeline.lines.slice(start, end).map((line, i) => ({
      line,
      idx: start + i,
    }));
  }, [timeline.lines, activeLineIndex]);

  const renderLineWords = (line: LyricLine, idx: number) => {
    const isPast = idx < activeLineIndex;
    const isCurrent = idx === activeLineIndex;
    const tokens =
      line.words && line.words.length > 0
        ? line.words.map((w) => w.text)
        : line.text.split(/\s+/).filter(Boolean);

    const floatWordCursor = isWordSynced
      ? activeWordIndex + wordProgress
      : lineProgress * tokens.length;

    return (
      <div className="flex flex-wrap items-baseline gap-x-2 gap-y-1.5">
        {tokens.map((token, wIdx) => {
          let reveal = 0; // 0 = redacted black bar, 1 = completely revealed
          if (isPast) {
            reveal = 1;
          } else if (isCurrent) {
            if (isWordSynced) {
              if (wIdx < activeWordIndex) reveal = 1;
              else if (wIdx === activeWordIndex) reveal = Math.max(0.15, Math.min(1, wordProgress * 1.25));
              else reveal = 0;
            } else {
              const delta = floatWordCursor - wIdx;
              reveal = Math.max(0, Math.min(1, delta * 1.4));
            }
          }

          return (
            <span
              key={`${line.id}-tok-${wIdx}`}
              className="relative inline-block px-0.5 leading-snug"
            >
              <span
                className={
                  isPast
                    ? 'text-white/30'
                    : isCurrent && reveal > 0.1
                      ? 'text-[#F5F5F7]'
                      : 'text-transparent select-none'
                }
              >
                {token}
              </span>

              {/* Solid Censorship Bar that slices left->right cleanly */}
              {reveal < 1 && (
                <span
                  aria-hidden
                  className="pointer-events-none absolute inset-y-[2px] -inset-x-[2px] bg-[#16161B] border border-white/[0.10] rounded-[2px] transition-transform duration-75"
                  style={{
                    transformOrigin: 'right center',
                    transform: `scaleX(${Math.max(0, 1 - reveal)})`,
                  }}
                />
              )}
            </span>
          );
        })}
      </div>
    );
  };

  return (
    <div
      className={`w-full h-full flex flex-col justify-between items-center relative overflow-hidden select-none ${
        cinemaFullscreen ? 'bg-transparent px-8 py-8' : 'bg-transparent px-4 py-4'
      } ${className || ''}`}
      style={{ fontFamily: "'JetBrains Mono', ui-monospace, SFMono-Regular, Menlo, monospace" }}
    >
      {/* Dossier Classification Header */}
      <div className="w-full max-w-[680px] flex items-center justify-between border-b border-white/[0.08] pb-2 text-[10px] tracking-[0.18em] uppercase text-white/40 shrink-0">
        <span>DOC // REDACTED LYRIC STREAM</span>
        <span className="truncate max-w-[220px]">{trackTitle || 'CLASSIFIED'}</span>
      </div>

      {/* Document Body */}
      <div className="w-full max-w-[680px] flex-1 flex flex-col justify-center gap-4 py-3">
        {isInstrumental ? (
          <div className="flex items-center gap-3 text-xs tracking-[0.2em] uppercase text-white/45">
            <span className="inline-block w-16 h-3 bg-[#16161B] border border-white/15" />
            <span>[ AUDIO SECTION UNCLASSIFIED / INSTRUMENTAL ]</span>
          </div>
        ) : (
          windowLines.map(({ line, idx }) => {
            const isPast = idx < activeLineIndex;
            const isCurrent = idx === activeLineIndex;
            return (
              <div
                key={line.id || idx}
                onClick={() => onSeek?.(line.startMs / 1000)}
                className={`flex items-start gap-3 cursor-pointer transition-opacity duration-200 ${
                  isPast ? 'opacity-35 hover:opacity-65' : isCurrent ? 'opacity-100' : 'opacity-75 hover:opacity-90'
                }`}
              >
                <span
                  className="text-[10px] pt-1.5 text-white/30 shrink-0 w-7"
                  style={{ fontVariantNumeric: 'tabular-nums' }}
                >
                  {String(idx + 1).padStart(2, '0')}
                </span>
                <div
                  className={
                    cinemaFullscreen
                      ? isCurrent
                        ? 'text-xl md:text-2xl font-medium'
                        : 'text-base md:text-lg'
                      : isCurrent
                        ? 'text-[15px] font-medium'
                        : 'text-[13px]'
                  }
                >
                  {renderLineWords(line, idx)}
                </div>
              </div>
            );
          })
        )}
      </div>

      {/* Classification Stamp */}
      <div className="w-full max-w-[680px] flex items-center justify-between border-t border-white/[0.06] pt-2 text-[10px] tracking-[0.18em] uppercase text-white/30 shrink-0">
        <span>DECLASSIFICATION: LIVE</span>
        <span style={{ fontVariantNumeric: 'tabular-nums' }}>
          {activeLineIndex >= 0 ? `LN_${String(activeLineIndex + 1).padStart(3, '0')}` : 'STANDBY'}
        </span>
      </div>
    </div>
  );
};
