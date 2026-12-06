import React, { useEffect, useMemo, useRef, useState } from 'react';
import { getLatestAuroTelemetry } from '../../hooks/useAuroAudioTap';
import { LyricStyleProps } from '../types';
import { useLyricsStyleStore } from '../useLyricsStyleStore';

const FLAP_ALPHABET = 'ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-!?';

function splitIntoBoardLines(text: string, maxCharsPerRow: number): string[] {
  const words = text.trim().toUpperCase().split(/\s+/).filter(Boolean);
  if (words.length === 0) return [' '];

  const rows: string[] = [];
  let current = '';
  for (const w of words) {
    if (!current) {
      current = w.slice(0, maxCharsPerRow);
    } else if (current.length + 1 + w.length <= maxCharsPerRow) {
      current += ' ' + w;
    } else {
      rows.push(current);
      current = w.slice(0, maxCharsPerRow);
    }
  }
  if (current) rows.push(current);
  return rows.slice(0, 3);
}

export const SplitFlapStyle: React.FC<LyricStyleProps> = ({
  timeline,
  activeSnapshot,
  onSeek,
  className,
  trackTitle,
}) => {
  const cinemaFullscreen = useLyricsStyleStore((s) => s.cinemaFullscreen);
  const { activeLineIndex, isInstrumental, activeLine } = activeSnapshot;

  const [flipStep, setFlipStep] = useState(4);
  const rafRef = useRef<number>(0);

  const targetText = useMemo(() => {
    if (isInstrumental) return 'INSTRUMENTAL INTERLUDE';
    return activeLine?.text || trackTitle || 'READY';
  }, [isInstrumental, activeLine?.text, trackTitle]);

  useEffect(() => {
    setFlipStep(0);
    const tempoFactor = Math.max(0.55, Math.min(2.2, getLatestAuroTelemetry().tempoFactor || 0.85));
    const stepMs = Math.round(78 / Math.sqrt(tempoFactor));
    const start = performance.now();

    const tick = (now: number) => {
      const elapsed = now - start;
      const step = Math.min(4, Math.floor(elapsed / stepMs));
      setFlipStep(step);
      if (step < 4) {
        rafRef.current = requestAnimationFrame(tick);
      }
    };

    rafRef.current = requestAnimationFrame(tick);
    return () => cancelAnimationFrame(rafRef.current);
  }, [activeLineIndex, targetText]);

  const rows = useMemo(
    () => splitIntoBoardLines(targetText, cinemaFullscreen ? 20 : 15),
    [targetText, cinemaFullscreen]
  );

  const getDisplayedChar = (targetChar: string, rowIdx: number, colIdx: number) => {
    if (targetChar === ' ' || flipStep >= 4) return targetChar;
    const seed = (activeLineIndex * 31 + rowIdx * 17 + colIdx * 13 + flipStep * 7) & 0x7fffffff;
    return FLAP_ALPHABET[seed % FLAP_ALPHABET.length];
  };

  const lineNum = String(Math.max(1, activeLineIndex + 1)).padStart(2, '0');
  const totalNum = String(Math.max(1, timeline.lines.length)).padStart(2, '0');

  return (
    <div
      className={`w-full h-full flex flex-col justify-between items-center relative overflow-hidden select-none ${
        cinemaFullscreen ? 'bg-transparent px-8 py-8' : 'bg-transparent px-4 py-4'
      } ${className || ''}`}
      style={{ fontFamily: "'JetBrains Mono', ui-monospace, SFMono-Regular, Menlo, monospace" }}
    >
      {/* Top Departure Header */}
      <div className="w-full max-w-[780px] flex items-center justify-between border-b border-white/[0.08] pb-2.5 text-[10px] tracking-[0.22em] uppercase text-white/45 shrink-0">
        <div className="flex items-center gap-2">
          <span className="inline-block w-1.5 h-1.5 rounded-sm bg-amber-400/90" />
          <span>SOLARI // TRACK BOARD</span>
        </div>
        <div style={{ fontVariantNumeric: 'tabular-nums' }}>
          GATE {lineNum}/{totalNum}
        </div>
      </div>

      {/* Center Mechanical Character Tiles (Solo Active Line) */}
      <div
        onClick={() => activeLine && onSeek?.(activeLine.startMs / 1000)}
        className="w-full max-w-[780px] flex-1 flex flex-col items-center justify-center gap-2.5 py-4 cursor-pointer"
      >
        {rows.map((rowStr, rIdx) => (
          <div key={`row-${rIdx}`} className="flex flex-wrap justify-center gap-1.5">
            {rowStr.split('').map((ch, cIdx) => {
              const displayCh = getDisplayedChar(ch, rIdx, cIdx);
              const isSpace = ch === ' ';
              const isFlipping = !isSpace && flipStep < 4;

              if (isSpace) {
                return (
                  <div
                    key={`sp-${rIdx}-${cIdx}`}
                    className={cinemaFullscreen ? 'w-3.5 h-12' : 'w-2 h-8'}
                  />
                );
              }

              return (
                <div
                  key={`tile-${rIdx}-${cIdx}`}
                  className={`relative flex items-center justify-center rounded-[5px] bg-[#111115] border border-white/[0.08] shadow-[inset_0_1px_0_rgba(255,255,255,0.06),0_2px_6px_rgba(0,0,0,0.65)] transition-transform duration-75 ${
                    cinemaFullscreen
                      ? 'w-[30px] h-[46px] text-[24px]'
                      : 'w-[20px] h-[32px] text-[15px]'
                  }`}
                  style={{
                    transform: isFlipping ? 'perspective(220px) rotateX(-16deg)' : 'none',
                  }}
                >
                  {/* Top & Bottom Hinge Shadow Split */}
                  <span className="font-bold text-[#F5F5F7] leading-none">{displayCh}</span>
                  <span className="pointer-events-none absolute left-0 right-0 top-1/2 h-[1.5px] -translate-y-1/2 bg-black/85 border-b border-white/[0.06]" />
                  <span className="pointer-events-none absolute left-0.5 top-1/2 w-[2px] h-[4px] -translate-y-1/2 bg-white/15 rounded-xs" />
                  <span className="pointer-events-none absolute right-0.5 top-1/2 w-[2px] h-[4px] -translate-y-1/2 bg-white/15 rounded-xs" />
                </div>
              );
            })}
          </div>
        ))}
      </div>

      <div className="w-full max-w-[780px] h-4 shrink-0" />
    </div>
  );
};
