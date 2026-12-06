import React, { useEffect, useRef } from 'react';
import { getLatestAuroTelemetry } from '../../hooks/useAuroAudioTap';
import { LyricStyleProps } from '../types';
import { useLyricsStyleStore } from '../useLyricsStyleStore';

interface CosmicStar {
  x: number;
  y: number;
  z: number;
  vx: number;
  vy: number;
  tx: number;
  ty: number;
  hasTarget: boolean;
  size: number;
  phase: number;
  colorIdx: number; // 0: silver-white #FFFFFF, 1: sapphire #60A5FA, 2: violet #A78BFA, 3: cyan #38BDF8
}

const TOTAL_STARS = 2500;
const LETTER_STAR_CAP = 2300;

const STAR_COLORS: Array<[number, number, number]> = [
  [255, 255, 255],
  [96, 165, 250],
  [167, 139, 250],
  [56, 189, 248],
];

function createStarSprite(rgb: [number, number, number], crisp: boolean): HTMLCanvasElement {
  const size = crisp ? 16 : 24;
  const c = document.createElement('canvas');
  c.width = size;
  c.height = size;
  const ctx = c.getContext('2d');
  if (ctx) {
    const cx = size * 0.5;
    const grad = ctx.createRadialGradient(cx, cx, 0.35, cx, cx, cx);
    grad.addColorStop(0, 'rgba(255, 255, 255, 1)');
    grad.addColorStop(crisp ? 0.34 : 0.25, `rgba(${rgb[0]}, ${rgb[1]}, ${rgb[2]}, 0.92)`);
    grad.addColorStop(0.68, `rgba(${rgb[0]}, ${rgb[1]}, ${rgb[2]}, 0.22)`);
    grad.addColorStop(1, `rgba(${rgb[0]}, ${rgb[1]}, ${rgb[2]}, 0)`);
    ctx.fillStyle = grad;
    ctx.fillRect(0, 0, size, size);
  }
  return c;
}

function assignStarTargets(
  list: CosmicStar[],
  coords: Array<[number, number]>,
  cx: number,
  cy: number,
  disperse: boolean
) {
  const cap = Math.min(LETTER_STAR_CAP, list.length);
  for (let i = 0; i < list.length; i++) {
    const p = list[i];
    if (disperse) {
      const angle = Math.atan2(p.y - cy, p.x - cx) + (Math.random() - 0.5) * 0.95;
      const burst = 75 + Math.random() * 115;
      p.vx += Math.cos(angle) * burst;
      p.vy += Math.sin(angle) * burst;
    }

    if (i < cap && coords.length > 0) {
      const c = coords[Math.floor((i / cap) * coords.length)];
      // Sub-pixel jitter prevents grid aliasing while keeping letter edges crisp
      p.tx = c[0] + (Math.random() - 0.5) * 0.9;
      p.ty = c[1] + (Math.random() - 0.5) * 0.9;
      p.hasTarget = true;
    } else {
      p.hasTarget = false;
    }
  }
}

export const StarlightStyle: React.FC<LyricStyleProps> = ({
  timeline,
  activeSnapshot,
  onSeek,
  className,
  trackTitle,
}) => {
  const cinemaFullscreen = useLyricsStyleStore((s) => s.cinemaFullscreen);
  const { activeLineIndex, isInstrumental, activeLine } = activeSnapshot;

  const canvasRef = useRef<HTMLCanvasElement | null>(null);
  const offscreenRef = useRef<HTMLCanvasElement | null>(null);
  const particlesRef = useRef<CosmicStar[]>([]);
  const stageBoundsRef = useRef({ w: 720, h: 360 });
  const lineTransitionAtRef = useRef<number>(performance.now());

  const displayLine = activeLine || timeline.lines[0] || null;
  const targetText = isInstrumental
    ? 'Instrumental'
    : displayLine?.text || trackTitle || '';

  const textRef = useRef(targetText);
  textRef.current = targetText;

  const sampleTextTargets = (w: number, h: number, text: string): Array<[number, number]> => {
    if (!offscreenRef.current) {
      offscreenRef.current = document.createElement('canvas');
    }
    const off = offscreenRef.current;
    const octx = off.getContext('2d', { willReadFrequently: true });
    if (!octx) return [];

    off.width = w;
    off.height = h;
    octx.clearRect(0, 0, w, h);
    octx.fillStyle = '#FFFFFF';
    octx.textAlign = 'center';
    octx.textBaseline = 'middle';

    const clean = (text || 'MELØ').trim();
    const words = clean.split(/\s+/).filter(Boolean);
    const fontSize = Math.max(28, Math.min(cinemaFullscreen ? 62 : 42, Math.floor(w / 11)));
    octx.font = `900 ${fontSize}px "Inter", "SF Pro Display", system-ui, sans-serif`;

    const maxRowWidth = w * 0.84;
    const rows: string[] = [];
    let cur = '';
    for (const word of words) {
      const cand = cur ? `${cur} ${word}` : word;
      if (!cur || octx.measureText(cand).width <= maxRowWidth) {
        cur = cand;
      } else {
        rows.push(cur);
        cur = word;
      }
    }
    if (cur) rows.push(cur);
    const shown = rows.slice(0, 3);
    const lineH = fontSize * 1.18;
    const startY = h * 0.5 - ((shown.length - 1) * lineH) * 0.5;

    shown.forEach((row, i) => {
      octx.fillText(row, w * 0.5, startY + i * lineH, maxRowWidth);
    });

    const data = octx.getImageData(0, 0, w, h).data;
    const coords: Array<[number, number]> = [];
    const stride = w > 720 ? 3 : 2;
    for (let py = 0; py < h; py += stride) {
      for (let px = 0; px < w; px += stride) {
        if (data[(py * w + px) * 4 + 3] > 110) {
          coords.push([px, py]);
        }
      }
    }
    return coords;
  };

  useEffect(() => {
    const { w, h } = stageBoundsRef.current;
    const list = particlesRef.current;
    if (w <= 0 || h <= 0 || list.length === 0) return;
    lineTransitionAtRef.current = performance.now();
    const coords = sampleTextTargets(w, h, textRef.current);
    assignStarTargets(list, coords, w * 0.5, h * 0.5, true);
  }, [activeLineIndex, targetText, cinemaFullscreen]);

  useEffect(() => {
    const canvas = canvasRef.current;
    if (!canvas) return;
    const ctx = canvas.getContext('2d');
    if (!ctx) return;

    const crispSprites = STAR_COLORS.map((rgb) => createStarSprite(rgb, true));
    const ambientSprites = STAR_COLORS.map((rgb) => createStarSprite(rgb, false));

    const initW = Math.max(280, canvas.clientWidth || 720);
    const initH = Math.max(180, canvas.clientHeight || 360);
    stageBoundsRef.current = { w: initW, h: initH };

    if (particlesRef.current.length === 0) {
      const initList: CosmicStar[] = [];
      for (let i = 0; i < TOTAL_STARS; i++) {
        // Majority silver-white stars with sapphire, violet, and aurora cyan accents
        const r = i % 16;
        const colorIdx = r === 1 || r === 9 ? 1 : r === 4 ? 2 : r === 12 ? 3 : 0;
        initList.push({
          x: Math.random() * initW,
          y: Math.random() * initH,
          z: 0.35 + Math.random() * 0.65,
          vx: (Math.random() - 0.5) * 32,
          vy: (Math.random() - 0.5) * 32,
          tx: initW * 0.5,
          ty: initH * 0.5,
          hasTarget: false,
          size: i < LETTER_STAR_CAP ? 2.4 + Math.random() * 2.4 : 2.0 + Math.random() * 3.0,
          phase: Math.random() * Math.PI * 2,
          colorIdx,
        });
      }
      particlesRef.current = initList;

      const coords = sampleTextTargets(initW, initH, textRef.current);
      assignStarTargets(initList, coords, initW * 0.5, initH * 0.5, false);
    }

    let running = true;
    let rafId = 0;
    let prevNow = performance.now();
    let t = 0;
    let smoothBeat = 0;

    const render = (now: number) => {
      if (!running) return;
      rafId = requestAnimationFrame(render);

      const dt = Math.min((now - prevNow) / 1000, 0.05);
      prevNow = now;
      t += dt;

      const rect = canvas.getBoundingClientRect();
      const dpr = Math.min(2, window.devicePixelRatio || 1);
      const w = Math.max(200, Math.round(rect.width));
      const h = Math.max(120, Math.round(rect.height));

      if (canvas.width !== Math.round(w * dpr) || canvas.height !== Math.round(h * dpr)) {
        canvas.width = Math.round(w * dpr);
        canvas.height = Math.round(h * dpr);
        stageBoundsRef.current = { w, h };
        const coords = sampleTextTargets(w, h, textRef.current);
        assignStarTargets(particlesRef.current, coords, w * 0.5, h * 0.5, false);
      }

      const telemetry = getLatestAuroTelemetry();
      smoothBeat += ((telemetry.isPlaying ? telemetry.beat : 0) - smoothBeat) * Math.min(1, dt * 16);

      const transitionAgeMs = now - lineTransitionAtRef.current;
      // Snappy ~180-240ms convergence: brief outward burst followed by tight damped spring pull
      const springStiffness = transitionAgeMs < 35 ? 110 : 340;
      const arrivalDamping = Math.pow(0.0018, dt);
      const settleAssist = transitionAgeMs > 75 ? Math.min(1, dt * 18) : 0;

      const list = particlesRef.current;
      for (let i = 0; i < list.length; i++) {
        const p = list[i];
        if (p.hasTarget) {
          const dx = p.tx - p.x;
          const dy = p.ty - p.y;
          p.vx = (p.vx + dx * springStiffness * dt) * arrivalDamping;
          p.vy = (p.vy + dy * springStiffness * dt) * arrivalDamping;
          p.x += p.vx * dt + dx * settleAssist;
          p.y += p.vy * dt + dy * settleAssist;
        } else {
          p.vx += Math.sin(t * 0.7 + p.phase) * 9 * dt;
          p.vy += Math.cos(t * 0.55 + p.phase) * 9 * dt;
          p.vx *= 0.985;
          p.vy *= 0.985;
          p.x += p.vx * dt;
          p.y += p.vy * dt;
        }

        if (!p.hasTarget) {
          if (p.x < 0) p.x += w;
          if (p.x > w) p.x -= w;
          if (p.y < 0) p.y += h;
          if (p.y > h) p.y -= h;
        }
      }

      ctx.save();
      ctx.setTransform(dpr, 0, 0, dpr, 0, 0);
      ctx.clearRect(0, 0, w, h);

      ctx.globalCompositeOperation = 'lighter';
      for (let i = 0; i < list.length; i++) {
        const p = list[i];
        const twinkle = 0.65 + 0.35 * Math.sin(t * 3.6 + p.phase);
        const alpha = p.hasTarget
          ? Math.min(1, 0.72 + twinkle * 0.24 + smoothBeat * 0.2)
          : 0.18 + twinkle * 0.28 * p.z;
        const drawSize = p.size * (p.hasTarget ? 1 + smoothBeat * 0.28 : p.z * 0.95);
        const sprite = p.hasTarget ? crispSprites[p.colorIdx] : ambientSprites[p.colorIdx];

        ctx.globalAlpha = alpha;
        ctx.drawImage(sprite, p.x - drawSize * 0.5, p.y - drawSize * 0.5, drawSize, drawSize);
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
      <div
        role="button"
        tabIndex={0}
        aria-label={targetText}
        onClick={() => displayLine && onSeek?.(displayLine.startMs / 1000)}
        onKeyDown={(e) => {
          if ((e.key === 'Enter' || e.key === ' ') && displayLine) {
            onSeek?.(displayLine.startMs / 1000);
          }
        }}
        className="relative w-full max-w-[880px] h-full flex items-center justify-center cursor-pointer"
      >
        {/* Pure particle-formed lyrics: stars themselves render every letter */}
        <canvas ref={canvasRef} className="absolute inset-0 w-full h-full pointer-events-none" />
      </div>
    </div>
  );
};
