import React, { useEffect, useMemo, useRef } from 'react';
import { getLatestAuroTelemetry } from '../../hooks/useAuroAudioTap';
import { LyricStyleProps, LyricWord } from '../types';
import { useLyricsStyleStore } from '../useLyricsStyleStore';

function getMonochromeKeywordGlyph(word: string): string | null {
  const clean = word.toLowerCase().replace(/[^a-z]/g, '');
  if (!clean) return null;
  if (/^(love|loved|loving|heart|hearts|kiss|kissing)$/.test(clean)) return '♥';
  if (/^(broken|hurt|pain|bleed|tears|cry|crying|lonely)$/.test(clean)) return '💔';
  if (/^(free|freedom|break|escape|open|unlocked|chain|chains)$/.test(clean)) return '🔓';
  if (/^(fire|flame|burn|burning|blaze|hot|heat)$/.test(clean)) return '🔥';
  if (/^(flash|lightning|thunder|electric|shock|energy|power|high|fast)$/.test(clean)) return '⚡';
  if (/^(star|stars|shine|glow|bright|magic|dream|dreams)$/.test(clean)) return '★';
  if (/^(music|song|sing|dance|beat|rhythm|sound|melody)$/.test(clean)) return '🎵';
  if (/^(night|midnight|moon|dark|darkness|shadow|sleep)$/.test(clean)) return '🌙';
  if (/^(run|running|race|rush|fly|flying|speed|chase)$/.test(clean)) return '🏃';
  if (/^(king|queen|crown|royalty|throne|win|winner|gold)$/.test(clean)) return '👑';
  if (/^(diamond|diamonds|ice|crystal|shine|rich|gem)$/.test(clean)) return '💎';
  return null;
}

interface WarpStreak {
  u: number; // radial origin factor across stage
  v: number;
  progress: number;
  speed: number;
  length: number;
  alpha: number;
}

export const HyperSpaceStyle: React.FC<LyricStyleProps> = ({
  timeline,
  activeSnapshot,
  onSeek,
  className,
  trackTitle,
}) => {
  const cinemaFullscreen = useLyricsStyleStore((s) => s.cinemaFullscreen);
  const { activeLineIndex, activeWordIndex, lineProgress, isInstrumental, activeLine } =
    activeSnapshot;

  const canvasRef = useRef<HTMLCanvasElement | null>(null);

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
    if (!displayLine) {
      const fallback = trackTitle || '';
      return fallback
        ? [
            {
              text: fallback,
              cleanText: fallback,
              startMs: 0,
              endMs: 1000,
              isEmphatic: false,
              iconMatch: null,
              wordIndex: 0,
              lineIndex: 0,
              clusterIndex: 0,
            },
          ]
        : [];
    }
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
  }, [displayLine, isInstrumental, trackTitle]);

  const isWordSynced = timeline.mode === 'word_synced';
  const activeIdx = words.length
    ? isWordSynced
      ? Math.max(0, Math.min(words.length - 1, activeWordIndex))
      : Math.max(0, Math.min(words.length - 1, Math.floor(lineProgress * words.length)))
    : 0;

  // Render receding depth queue (up to 3 future words stacked deep + active focal + 1 exiting)
  const tunnelWords = useMemo(() => {
    const start = Math.max(0, activeIdx - 1);
    const end = Math.min(words.length - 1, activeIdx + 3);
    const slice: Array<{ word: LyricWord; idx: number; offset: number }> = [];
    for (let i = start; i <= end; i++) {
      slice.push({ word: words[i], idx: i, offset: i - activeIdx });
    }
    return slice;
  }, [words, activeIdx]);

  // Subtle diagonal warp-speed streaks on transparent canvas
  useEffect(() => {
    const canvas = canvasRef.current;
    if (!canvas) return;
    const ctx = canvas.getContext('2d');
    if (!ctx) return;

    const streaks: WarpStreak[] = Array.from({ length: 28 }, (_, i) => ({
      u: ((i * 37) % 100) / 100 - 0.5,
      v: ((i * 53) % 100) / 100 - 0.5,
      progress: (i * 0.13) % 1,
      speed: 0.35 + (i % 5) * 0.12,
      length: 18 + (i % 4) * 14,
      alpha: 0.08 + (i % 3) * 0.05,
    }));

    let running = true;
    let rafId = 0;
    let prevNow = performance.now();
    let smoothBeat = 0;

    // Normalized diagonal warp direction (upper-right deep -> lower-left camera exit, ~40 deg)
    const dirX = -0.766;
    const dirY = 0.643;

    const render = (now: number) => {
      if (!running) return;
      rafId = requestAnimationFrame(render);

      const dt = Math.min((now - prevNow) / 1000, 0.05);
      prevNow = now;

      const rect = canvas.getBoundingClientRect();
      const dpr = Math.min(2, window.devicePixelRatio || 1);
      const w = Math.max(200, Math.round(rect.width));
      const h = Math.max(120, Math.round(rect.height));

      if (canvas.width !== Math.round(w * dpr) || canvas.height !== Math.round(h * dpr)) {
        canvas.width = Math.round(w * dpr);
        canvas.height = Math.round(h * dpr);
      }

      const telemetry = getLatestAuroTelemetry();
      smoothBeat += ((telemetry.isPlaying ? telemetry.beat : 0) - smoothBeat) * Math.min(1, dt * 14);
      const velocityBoost = 1 + smoothBeat * 0.9;

      ctx.save();
      ctx.setTransform(dpr, 0, 0, dpr, 0, 0);
      ctx.clearRect(0, 0, w, h);

      // Vanishing anchor sits upper-right; rays stream toward lower-left camera plane
      const originX = w * 0.62;
      const originY = h * 0.38;
      const travelDist = Math.max(w, h) * 0.85;

      for (let i = 0; i < streaks.length; i++) {
        const s = streaks[i];
        s.progress += s.speed * velocityBoost * dt;
        if (s.progress > 1) {
          s.progress -= 1;
        }

        const radialAngleOffsetX = s.u * w * 0.55;
        const radialAngleOffsetY = s.v * h * 0.55;
        const headDist = s.progress * travelDist;
        const tailDist = Math.max(0, headDist - s.length * (0.6 + s.progress * 1.6));

        const x1 = originX + radialAngleOffsetX * s.progress + dirX * tailDist;
        const y1 = originY + radialAngleOffsetY * s.progress + dirY * tailDist;
        const x2 = originX + radialAngleOffsetX * s.progress + dirX * headDist;
        const y2 = originY + radialAngleOffsetY * s.progress + dirY * headDist;

        const fade = Math.sin(s.progress * Math.PI);
        ctx.strokeStyle = `rgba(255, 255, 255, ${(s.alpha * fade * (0.85 + smoothBeat * 0.5)).toFixed(3)})`;
        ctx.lineWidth = 0.8 + s.progress * 1.1;
        ctx.lineCap = 'round';
        ctx.beginPath();
        ctx.moveTo(x1, y1);
        ctx.lineTo(x2, y2);
        ctx.stroke();
      }

      ctx.restore();
    };

    rafId = requestAnimationFrame(render);
    return () => {
      running = false;
      cancelAnimationFrame(rafId);
    };
  }, []);

  return (
    <div
      className={`w-full h-full flex items-center justify-center relative overflow-hidden select-none bg-transparent ${
        cinemaFullscreen ? 'px-8 py-8' : 'px-4 py-4'
      } ${className || ''}`}
      style={{ fontFamily: "'Inter', 'SF Pro Display', system-ui, sans-serif" }}
    >
      {/* Subtle diagonal warp-speed streaks canvas */}
      <canvas ref={canvasRef} aria-hidden className="pointer-events-none absolute inset-0 w-full h-full z-0" />

      {/* Slanted 3D Diagonal Word-Tunnel Rig (~40 deg upper-right deep -> lower-left exit) */}
      <div
        onClick={() => displayLine && onSeek?.(displayLine.startMs / 1000)}
        className="relative z-10 w-full h-full flex items-center justify-center cursor-pointer"
        style={{
          perspective: '850px',
          perspectiveOrigin: '54% 46%',
        }}
      >
        <div
          className="relative w-full h-full flex items-center justify-center"
          style={{
            transformStyle: 'preserve-3d',
            transform: 'rotateX(10deg) rotateY(-14deg) rotateZ(-6deg)',
          }}
        >
          {tunnelWords.map(({ word, idx, offset }) => {
            const glyph = offset === 0 ? getMonochromeKeywordGlyph(word.text) : null;

            let tx = 0;
            let ty = 0;
            let tz = 0;
            let scale = 1;
            let opacity = 1;
            let blurPx = 0;

            if (offset < 0) {
              // Heavy directional exit motion blur rushing past camera toward lower-left
              tx = -210;
              ty = 175;
              tz = 340;
              scale = 1.65;
              opacity = 0;
              blurPx = 14;
            } else if (offset === 0) {
              // Active focal word locked near center foreground
              tx = 0;
              ty = 0;
              tz = 0;
              scale = 1;
              opacity = 1;
              blurPx = 0;
            } else if (offset === 1) {
              // Receding step 1 (upper-right, deeper in Z)
              tx = 135;
              ty = -112;
              tz = -240;
              scale = 0.72;
              opacity = 0.44;
              blurPx = 1.6;
            } else if (offset === 2) {
              // Receding step 2
              tx = 255;
              ty = -210;
              tz = -480;
              scale = 0.46;
              opacity = 0.2;
              blurPx = 3.8;
            } else {
              // Receding step 3 vanishing upper-right
              tx = 355;
              ty = -290;
              tz = -720;
              scale = 0.28;
              opacity = 0.09;
              blurPx = 6.5;
            }

            return (
              <div
                key={`hs-${activeLineIndex}-${idx}`}
                className="absolute inset-0 flex items-center justify-center pointer-events-none will-change-transform"
                style={{
                  transform: `translate3d(${tx}px, ${ty}px, ${tz}px) scale(${scale})`,
                  opacity,
                  filter: blurPx > 0 ? `blur(${blurPx}px)` : 'none',
                  transition:
                    offset < 0
                      ? 'transform 260ms cubic-bezier(0.32, 0, 0.85, 0.55), opacity 220ms ease-in, filter 220ms ease-in'
                      : 'transform 340ms cubic-bezier(0.22, 1, 0.36, 1), opacity 280ms ease-out, filter 280ms ease-out',
                }}
              >
                <div className="flex items-center justify-center gap-3 px-6">
                  <span
                    className={`text-center leading-none ${
                      cinemaFullscreen
                        ? 'text-4xl sm:text-6xl md:text-7xl'
                        : 'text-2xl sm:text-4xl'
                    }`}
                    style={{
                      fontWeight: 800,
                      letterSpacing: '-0.03em',
                      color: '#FFFFFF',
                      textShadow:
                        offset === 0
                          ? '0 0 26px rgba(255, 255, 255, 0.42), 0 6px 24px rgba(0, 0, 0, 0.72)'
                          : '0 2px 12px rgba(0, 0, 0, 0.65)',
                    }}
                  >
                    {word.text}
                  </span>
                  {glyph && (
                    <span
                      aria-hidden
                      className={`inline-flex items-center justify-center text-white shrink-0 ${
                        cinemaFullscreen ? 'text-3xl md:text-5xl' : 'text-xl md:text-3xl'
                      }`}
                      style={{
                        filter: 'grayscale(1) contrast(1.4) brightness(1.35)',
                        textShadow: '0 0 18px rgba(255, 255, 255, 0.65)',
                      }}
                    >
                      {glyph}
                    </span>
                  )}
                </div>
              </div>
            );
          })}
        </div>
      </div>
    </div>
  );
};
