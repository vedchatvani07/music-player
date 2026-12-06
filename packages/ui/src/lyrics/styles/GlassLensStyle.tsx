import React, { useEffect, useLayoutEffect, useMemo, useRef, useState } from 'react';
import { LyricStyleProps, LyricWord } from '../types';
import { useLyricsStyleStore } from '../useLyricsStyleStore';

interface LensBox {
  x: number;
  y: number;
  w: number;
  h: number;
}

export const GlassLensStyle: React.FC<LyricStyleProps> = ({
  timeline,
  activeSnapshot,
  onSeek,
  className,
  trackTitle,
}) => {
  const cinemaFullscreen = useLyricsStyleStore((s) => s.cinemaFullscreen);
  const { activeLineIndex, activeWordIndex, wordProgress, lineProgress, isInstrumental, activeLine } =
    activeSnapshot;

  const stageRef = useRef<HTMLDivElement | null>(null);
  const wordRefs = useRef<Array<HTMLSpanElement | null>>([]);
  const targetLensRef = useRef<LensBox>({ x: 0, y: 0, w: 72, h: 38 });
  const currentLensRef = useRef<LensBox>({ x: 0, y: 0, w: 72, h: 38 });

  const [lensBox, setLensBox] = useState<LensBox>({ x: 0, y: 0, w: 72, h: 38 });
  const [stageSize, setStageSize] = useState<{ w: number; h: number }>({ w: 0, h: 0 });

  const displayLine = activeLine || timeline.lines[0] || null;
  const words: LyricWord[] = useMemo(() => {
    if (isInstrumental) {
      return [
        {
          text: 'Instrumental',
          cleanText: 'Instrumental',
          startMs: 0,
          endMs: 1000,
          isEmphatic: false,
          iconMatch: null,
          wordIndex: 0,
          lineIndex: 0,
          clusterIndex: 0,
        },
      ];
    }
    if (!displayLine) return [];
    if (displayLine.words && displayLine.words.length > 0) return displayLine.words;
    return displayLine.text
      .split(/\s+/)
      .filter(Boolean)
      .map((text, idx) => ({
        text,
        cleanText: text,
        startMs: displayLine.startMs,
        endMs: displayLine.endMs,
        isEmphatic: false,
        iconMatch: null,
        wordIndex: idx,
        lineIndex: 0,
        clusterIndex: 0,
      }));
  }, [displayLine, isInstrumental]);

  const isWordSynced = timeline.mode === 'word_synced';
  const activeIdx = words.length
    ? isWordSynced
      ? Math.max(0, Math.min(words.length - 1, activeWordIndex))
      : Math.max(0, Math.min(words.length - 1, Math.floor(lineProgress * words.length)))
    : 0;

  // Measure target bounding pill for the currently sung word
  useLayoutEffect(() => {
    const stageEl = stageRef.current;
    if (!stageEl) return;

    const sw = stageEl.offsetWidth;
    const sh = stageEl.offsetHeight;
    setStageSize((prev) => (prev.w === sw && prev.h === sh ? prev : { w: sw, h: sh }));

    const activeEl = wordRefs.current[activeIdx];
    if (!activeEl) return;

    const padX = cinemaFullscreen ? 14 : 10;
    const padY = cinemaFullscreen ? 8 : 5;

    let tx = activeEl.offsetLeft - padX;
    let ty = activeEl.offsetTop - padY;
    let tw = activeEl.offsetWidth + padX * 2;
    const th = activeEl.offsetHeight + padY * 2;

    // Micro-glide toward the next word on the same line row as progress approaches completion
    const nextEl = wordRefs.current[activeIdx + 1];
    const progressInWord = isWordSynced
      ? wordProgress
      : Math.max(0, Math.min(1, lineProgress * words.length - activeIdx));

    if (nextEl && Math.abs(nextEl.offsetTop - activeEl.offsetTop) < 8 && progressInWord > 0.65) {
      const blend = (progressInWord - 0.65) / 0.35;
      const nx = nextEl.offsetLeft - padX;
      const nw = nextEl.offsetWidth + padX * 2;
      tx = tx + (nx - tx) * blend * 0.45;
      tw = tw + (nw - tw) * blend * 0.45;
    }

    targetLensRef.current = { x: tx, y: ty, w: tw, h: th };
  }, [activeIdx, wordProgress, lineProgress, words, cinemaFullscreen, isWordSynced]);

  // Smooth 60fps physical lens glide
  useEffect(() => {
    let running = true;
    let rafId = 0;

    const step = () => {
      if (!running) return;
      rafId = requestAnimationFrame(step);

      const cur = currentLensRef.current;
      const tgt = targetLensRef.current;
      const lerp = 0.22;

      const nx = cur.x + (tgt.x - cur.x) * lerp;
      const ny = cur.y + (tgt.y - cur.y) * lerp;
      const nw = cur.w + (tgt.w - cur.w) * lerp;
      const nh = cur.h + (tgt.h - cur.h) * lerp;

      if (
        Math.abs(nx - cur.x) > 0.1 ||
        Math.abs(ny - cur.y) > 0.1 ||
        Math.abs(nw - cur.w) > 0.1 ||
        Math.abs(nh - cur.h) > 0.1
      ) {
        currentLensRef.current = { x: nx, y: ny, w: nw, h: nh };
        setLensBox({ x: nx, y: ny, w: nw, h: nh });
      }
    };

    rafId = requestAnimationFrame(step);
    return () => {
      running = false;
      cancelAnimationFrame(rafId);
    };
  }, []);

  const typographyClass = cinemaFullscreen
    ? 'text-2xl md:text-4xl font-semibold tracking-tight leading-relaxed'
    : 'text-lg md:text-2xl font-semibold tracking-tight leading-relaxed';

  const lensCenterX = lensBox.x + lensBox.w * 0.5;
  const lensCenterY = lensBox.y + lensBox.h * 0.5;

  return (
    <div
      className={`w-full h-full flex flex-col justify-between items-center relative overflow-hidden select-none ${
        cinemaFullscreen ? 'bg-transparent px-8 py-8' : 'bg-transparent px-4 py-4'
      } ${className || ''}`}
      style={{ fontFamily: "'Inter', 'SF Pro Display', system-ui, sans-serif" }}
    >
      {/* Clean Track Header */}
      <div className="w-full max-w-[780px] flex items-center justify-center text-[11px] font-medium tracking-wide text-white/35 shrink-0">
        {trackTitle ? <span className="truncate max-w-[260px]">{trackTitle}</span> : null}
      </div>

      {/* Center Stage (Strict Solo Active Line) */}
      <div className="w-full max-w-[820px] flex-1 flex flex-col items-center justify-center">
        {/* Dual-Layer Aligned Refraction Stage */}
        <div
          ref={stageRef}
          onClick={() => displayLine && onSeek?.(displayLine.startMs / 1000)}
          className="relative inline-flex flex-wrap items-center justify-center gap-x-[0.34em] gap-y-2 max-w-full px-3 py-2 cursor-pointer"
        >
          {/* Layer 1: Matte Base Typography */}
          {words.map((w, idx) => (
            <span
              key={`base-${displayLine?.id || 'i'}-${idx}`}
              ref={(el) => {
                wordRefs.current[idx] = el;
              }}
              className={`${typographyClass} text-white/[0.42] select-none`}
            >
              {w.text}
            </span>
          ))}

          {/* Layer 2: Moving Sleek Magnifying Glass Pill/Bar */}
          {words.length > 0 && stageSize.w > 0 && (
            <div
              aria-hidden
              className="pointer-events-none absolute overflow-hidden rounded-[14px]"
              style={{
                left: `${lensBox.x}px`,
                top: `${lensBox.y}px`,
                width: `${lensBox.w}px`,
                height: `${lensBox.h}px`,
                backdropFilter: 'blur(2px)',
                WebkitBackdropFilter: 'blur(2px)',
                border: '1px solid rgba(255, 255, 255, 0.22)',
                background:
                  'linear-gradient(180deg, rgba(255,255,255,0.13) 0%, rgba(255,255,255,0.03) 50%, rgba(255,255,255,0.07) 100%)',
                boxShadow:
                  'inset 0 1px 0 rgba(255,255,255,0.32), 0 6px 20px rgba(0,0,0,0.45)',
              }}
            >
              {/* Aligned Refracted 1.18x Text Layer */}
              <div
                className="absolute inline-flex flex-wrap items-center justify-center gap-x-[0.34em] gap-y-2 px-3 py-2"
                style={{
                  left: `${-lensBox.x}px`,
                  top: `${-lensBox.y}px`,
                  width: `${stageSize.w}px`,
                  height: `${stageSize.h}px`,
                  transformOrigin: `${lensCenterX}px ${lensCenterY}px`,
                  transform: 'scale(1.18)',
                }}
              >
                {words.map((w, idx) => (
                  <span
                    key={`lens-${displayLine?.id || 'i'}-${idx}`}
                    className={`${typographyClass} text-white`}
                    style={{
                      textShadow:
                        '-0.75px 0 rgba(255,60,90,0.45), 0.75px 0 rgba(60,210,255,0.45)',
                    }}
                  >
                    {w.text}
                  </span>
                ))}
              </div>
            </div>
          )}
        </div>
      </div>

      <div className="w-full max-w-[780px] h-4 shrink-0" />
    </div>
  );
};
