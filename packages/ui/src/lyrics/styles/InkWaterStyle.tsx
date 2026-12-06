import React, { useEffect, useMemo, useRef } from 'react';
import { resolveActiveAuroColors } from '../../hooks/useAuroAudioTap';
import { useAuroStore } from '../../store/useAuroStore';
import { usePlayerStore } from '../../store/usePlayerStore';
import { LyricStyleProps } from '../types';
import { useLyricsStyleStore } from '../useLyricsStyleStore';

interface InkPuff {
  x: number;
  y: number;
  vx: number;
  vy: number;
  radius: number;
  maxRadius: number;
  alpha: number;
  color: string;
  driftPhase: number;
}

function getSaturation(hex: string): number {
  const clean = hex.replace('#', '');
  if (clean.length !== 6) return 0;
  const r = parseInt(clean.slice(0, 2), 16) / 255;
  const g = parseInt(clean.slice(2, 4), 16) / 255;
  const b = parseInt(clean.slice(4, 6), 16) / 255;
  const max = Math.max(r, g, b);
  const min = Math.min(r, g, b);
  if (max === min) return 0;
  const l = (max + min) / 2;
  const d = max - min;
  return l > 0.5 ? d / (2 - max - min) : d / (max + min);
}

function resolveLushInkPalette(): [string, string] {
  const [raw1, raw2] = resolveActiveAuroColors(
    useAuroStore.getState(),
    usePlayerStore.getState().currentTrack
  );
  // Lush moody violet-indigo & deep teal fallback whenever cover art is monochrome/grayscale
  if (getSaturation(raw1) < 0.16 && getSaturation(raw2) < 0.16) {
    return ['#6366F1', '#0EA5E9'];
  }
  return [raw1, raw2];
}

function hexToRgba(hex: string, alpha: number): string {
  const clean = hex.replace('#', '');
  if (clean.length !== 6) return `rgba(99, 102, 241, ${alpha})`;
  const r = parseInt(clean.slice(0, 2), 16);
  const g = parseInt(clean.slice(2, 4), 16);
  const b = parseInt(clean.slice(4, 6), 16);
  return `rgba(${r}, ${g}, ${b}, ${alpha})`;
}

export const InkWaterStyle: React.FC<LyricStyleProps> = ({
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
  const wordRefs = useRef<Array<HTMLSpanElement | null>>([]);
  const puffsRef = useRef<InkPuff[]>([]);
  const lastSpawnCursorRef = useRef<string>('');

  const displayLine = activeLine || timeline.lines[0] || null;
  const words = useMemo(() => {
    if (isInstrumental) return ['Instrumental'];
    if (!displayLine) return [trackTitle || ''];
    return displayLine.words && displayLine.words.length > 0
      ? displayLine.words.map((w) => w.text)
      : displayLine.text.split(/\s+/).filter(Boolean);
  }, [displayLine, isInstrumental, trackTitle]);

  const isWordSynced = timeline.mode === 'word_synced';
  const activeCursor = words.length
    ? isWordSynced
      ? Math.max(0, Math.min(words.length - 1, activeWordIndex))
      : Math.max(0, Math.min(words.length - 1, Math.floor(lineProgress * words.length)))
    : 0;

  // Spawn rich colored fluid ink/smoke blooms whenever a word reveals
  useEffect(() => {
    const tokenKey = `${activeLineIndex}:${activeCursor}`;
    if (tokenKey === lastSpawnCursorRef.current) return;
    lastSpawnCursorRef.current = tokenKey;

    const canvas = canvasRef.current;
    const wordEl = wordRefs.current[activeCursor];
    if (!canvas) return;

    const cRect = canvas.getBoundingClientRect();
    let sx = cRect.width * 0.5;
    let sy = cRect.height * 0.5;
    if (wordEl) {
      const wRect = wordEl.getBoundingClientRect();
      sx = wRect.left - cRect.left + wRect.width * 0.5;
      sy = wRect.top - cRect.top + wRect.height * 0.5;
    }

    const [c1, c2] = resolveLushInkPalette();

    for (let i = 0; i < 4; i++) {
      const angle = Math.random() * Math.PI * 2;
      const speed = 10 + Math.random() * 22;
      puffsRef.current.push({
        x: sx + (Math.random() - 0.5) * 18,
        y: sy + (Math.random() - 0.5) * 12,
        vx: Math.cos(angle) * speed,
        vy: Math.sin(angle) * speed - 7,
        radius: 16 + Math.random() * 16,
        maxRadius: 96 + Math.random() * 76,
        alpha: 0.34 + Math.random() * 0.16,
        color: i % 2 === 0 ? c1 : c2,
        driftPhase: Math.random() * Math.PI * 2,
      });
    }
    if (puffsRef.current.length > 52) {
      puffsRef.current.splice(0, puffsRef.current.length - 52);
    }
  }, [activeLineIndex, activeCursor]);

  useEffect(() => {
    const canvas = canvasRef.current;
    if (!canvas) return;
    const ctx = canvas.getContext('2d');
    if (!ctx) return;

    let running = true;
    let rafId = 0;
    let prevNow = performance.now();
    let t = 0;

    const tick = (now: number) => {
      if (!running) return;
      rafId = requestAnimationFrame(tick);

      const dt = Math.min((now - prevNow) / 1000, 0.05);
      prevNow = now;
      t += dt;

      const rect = canvas.getBoundingClientRect();
      const dpr = Math.min(2, window.devicePixelRatio || 1);
      const w = Math.max(120, Math.round(rect.width));
      const h = Math.max(80, Math.round(rect.height));

      if (canvas.width !== Math.round(w * dpr) || canvas.height !== Math.round(h * dpr)) {
        canvas.width = Math.round(w * dpr);
        canvas.height = Math.round(h * dpr);
      }

      ctx.save();
      ctx.setTransform(dpr, 0, 0, dpr, 0, 0);
      ctx.clearRect(0, 0, w, h);

      const puffs = puffsRef.current;
      for (let i = puffs.length - 1; i >= 0; i--) {
        const p = puffs[i];
        p.x += (p.vx + Math.sin(t * 1.4 + p.driftPhase) * 11) * dt;
        p.y += (p.vy - 5) * dt;
        p.vx *= 0.985;
        p.vy *= 0.985;
        p.radius += (p.maxRadius - p.radius) * Math.min(1, dt * 1.4);
        p.alpha -= dt * 0.09;

        if (p.alpha <= 0.006) {
          puffs.splice(i, 1);
          continue;
        }

        const grad = ctx.createRadialGradient(p.x, p.y, 2, p.x, p.y, p.radius);
        grad.addColorStop(0, hexToRgba(p.color, p.alpha));
        grad.addColorStop(0.5, hexToRgba(p.color, p.alpha * 0.48));
        grad.addColorStop(1, hexToRgba(p.color, 0));

        ctx.fillStyle = grad;
        ctx.beginPath();
        ctx.arc(p.x, p.y, p.radius, 0, Math.PI * 2);
        ctx.fill();
      }

      ctx.restore();
    };

    rafId = requestAnimationFrame(tick);
    return () => {
      running = false;
      cancelAnimationFrame(rafId);
    };
  }, []);

  return (
    <div
      className={`w-full h-full flex items-center justify-center relative overflow-hidden select-none ${
        cinemaFullscreen ? 'bg-transparent px-8 py-8' : 'bg-transparent px-4 py-4'
      } ${className || ''}`}
      style={{ fontFamily: "'Inter', 'SF Pro Display', system-ui, sans-serif" }}
    >
      {/* Fluid Colored Ink / Smoke Bloom Canvas */}
      <canvas
        ref={canvasRef}
        aria-hidden
        className="pointer-events-none absolute inset-0 w-full h-full z-0"
      />

      {/* Solo-Line Staggered Mist Reveal */}
      <div
        key={`ink-${activeLineIndex}`}
        onClick={() => displayLine && onSeek?.(displayLine.startMs / 1000)}
        className="relative z-10 w-full max-w-[820px] flex flex-wrap items-center justify-center gap-x-[0.34em] gap-y-2 px-4 cursor-pointer"
      >
        {words.map((word, idx) => {
          const isRevealed = idx <= activeCursor;
          const isCurrent = idx === activeCursor;

          return (
            <span
              key={`ink-w-${activeLineIndex}-${idx}`}
              ref={(el) => {
                wordRefs.current[idx] = el;
              }}
              className={`inline-block font-semibold tracking-tight leading-snug transition-all duration-500 ease-out ${
                cinemaFullscreen ? 'text-3xl md:text-5xl' : 'text-xl md:text-3xl'
              }`}
              style={{
                color: isCurrent ? '#FFFFFF' : isRevealed ? 'rgba(255,255,255,0.92)' : 'rgba(255,255,255,0.34)',
                filter: isRevealed ? 'blur(0px)' : 'blur(10px)',
                transform: isRevealed ? 'scale(1)' : 'scale(1.08)',
                opacity: isRevealed ? 1 : 0.35,
                textShadow: '0 2px 18px rgba(0, 0, 0, 0.65)',
              }}
            >
              {word}
            </span>
          );
        })}
      </div>
    </div>
  );
};
