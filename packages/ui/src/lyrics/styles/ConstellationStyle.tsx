import React, { useEffect, useRef, useState, useMemo } from 'react';
import { LyricStyleProps } from '../types';
import { REAL_CONSTELLATIONS, ConstellationDef } from './constellations';

function fnv1a(str: string): number {
  let hash = 2166136261;
  for (let i = 0; i < str.length; i++) {
    hash ^= str.charCodeAt(i);
    hash = Math.imul(hash, 16777619) >>> 0;
  }
  return hash;
}

interface StarNode {
  x: number;
  y: number;
  word?: { text: string };
  isAnchor: boolean;
}

export const ConstellationStyle: React.FC<LyricStyleProps> = ({
  timeline,
  activeSnapshot,
  trackTitle,
  className,
}) => {
  const canvasRef = useRef<HTMLCanvasElement | null>(null);
  const { activeLine, activeWordIndex, wordProgress, isInstrumental, activeLineIndex } = activeSnapshot;

  const prevConstellationIdRef = useRef<string | null>(null);
  const [activeConstellation, setActiveConstellation] = useState<ConstellationDef | null>(null);

  // Compute active constellation or procedural layout for current line
  const { layoutStars, layoutEdges, currentConstellation } = useMemo(() => {
    if (!activeLine || !activeLine.words || activeLine.words.length === 0) {
      return { layoutStars: null, layoutEdges: [], currentConstellation: null };
    }

    const words = activeLine.words;
    const wordCount = words.length;

    // Track identity seed
    const trackKey = trackTitle || (timeline.lines.length > 0 ? timeline.lines[0].text : 'constellation');
    const lineKey = `${trackKey}:${activeLineIndex >= 0 ? activeLineIndex : activeLine.id || activeLine.text}`;
    const seed = fnv1a(lineKey);

    // Hybrid selection: ~65% real constellation if eligible, ~35% (or <3 or >13 words) procedural
    const isEligible = wordCount >= 3 && wordCount <= 13;
    const isRealConstellation = isEligible && (seed % 100) < 65;

    if (isRealConstellation) {
      // Find candidate constellations where stars.length >= wordCount && stars.length <= wordCount + 3
      let candidates = REAL_CONSTELLATIONS.filter(
        (c) => c.stars.length >= wordCount && c.stars.length <= wordCount + 3
      );

      // Fallback: closest star count >= wordCount if no candidates in range
      if (candidates.length === 0) {
        candidates = [...REAL_CONSTELLATIONS]
          .filter((c) => c.stars.length >= wordCount)
          .sort((a, b) => Math.abs(a.stars.length - wordCount) - Math.abs(b.stars.length - wordCount))
          .slice(0, 3);
      }

      if (candidates.length === 0) {
        candidates = REAL_CONSTELLATIONS;
      }

      // Exclude previous line's constellation to prevent back-to-back repeats
      const filtered = candidates.filter((c) => c.id !== prevConstellationIdRef.current);
      const pool = filtered.length > 0 ? filtered : candidates;

      const chosen = pool[(seed >>> 8) % pool.length];
      prevConstellationIdRef.current = chosen.id;

      return {
        layoutStars: chosen.stars.map((s, idx) => ({
          normX: s.x,
          normY: s.y,
          word: idx < wordCount ? words[idx] : undefined,
          isAnchor: idx >= wordCount,
        })),
        layoutEdges: chosen.edges,
        currentConstellation: chosen,
      };
    }

    // Procedural randomized layout (existing layout logic preserved)
    prevConstellationIdRef.current = null;
    const procEdges: Array<[number, number]> = [];
    for (let i = 0; i < wordCount - 1; i++) {
      procEdges.push([i, i + 1]);
    }

    return {
      layoutStars: words.map((w, idx) => {
        const t = (idx + 0.5) / wordCount;
        const angle = t * Math.PI * 1.4 - Math.PI * 0.7; // sweeping arc
        const jitterX = Math.sin(idx * 4.3 + (seed % 17)) * 0.04;
        const jitterY = Math.cos(idx * 3.7 + (seed % 23)) * 0.05;

        return {
          normX: Math.max(0.15, Math.min(0.85, 0.5 + Math.sin(angle) * 0.35 + jitterX)),
          normY: Math.max(0.18, Math.min(0.82, 0.48 - Math.cos(angle) * 0.16 + jitterY)),
          word: w,
          isAnchor: false,
        };
      }),
      layoutEdges: procEdges,
      currentConstellation: null,
    };
  }, [activeLine, activeLineIndex, trackTitle, timeline]);

  // Sync state for bottom-right observatory label
  useEffect(() => {
    setActiveConstellation(currentConstellation);
  }, [currentConstellation]);

  useEffect(() => {
    const canvas = canvasRef.current;
    if (!canvas) return;
    const ctx = canvas.getContext('2d');
    if (!ctx) return;

    const rect = canvas.getBoundingClientRect();
    const dpr = window.devicePixelRatio || 1;
    const width = rect.width;
    const height = rect.height;

    if (canvas.width !== width * dpr || canvas.height !== height * dpr) {
      canvas.width = width * dpr;
      canvas.height = height * dpr;
    }

    ctx.save();
    ctx.scale(dpr, dpr);
    ctx.clearRect(0, 0, width, height);

    if (isInstrumental || !layoutStars || layoutStars.length === 0) {
      // Subtle background celestial field
      for (let i = 0; i < 24; i++) {
        const x = (i * 137.5) % width;
        const y = (i * 89.2) % height;
        ctx.fillStyle = 'rgba(255, 255, 255, 0.22)';
        ctx.beginPath();
        ctx.arc(x, y, 1.4, 0, Math.PI * 2);
        ctx.fill();
      }
      ctx.restore();
      return;
    }

    // Convert normalized coordinates to canvas pixels
    const stars: StarNode[] = layoutStars.map((s) => ({
      x: s.normX * width,
      y: s.normY * height,
      word: s.word,
      isAnchor: s.isAnchor,
    }));

    // ── 1. Draw Star-to-Star Constellation Edges ────────────────────────────
    layoutEdges.forEach(([fromIdx, toIdx]) => {
      if (fromIdx >= stars.length || toIdx >= stars.length) return;
      const p1 = stars[fromIdx];
      const p2 = stars[toIdx];

      // Base faint line
      ctx.strokeStyle = 'rgba(255, 255, 255, 0.16)';
      ctx.lineWidth = 1.0;
      ctx.beginPath();
      ctx.moveTo(p1.x, p1.y);
      ctx.lineTo(p2.x, p2.y);
      ctx.stroke();

      // Lit animated edge
      let drawProgress = 0;
      const maxIdx = Math.max(fromIdx, toIdx);
      const minIdx = Math.min(fromIdx, toIdx);

      if (maxIdx < activeWordIndex) {
        // Both connected stars already sung -> edge is fully illuminated
        drawProgress = 1.0;
      } else if (maxIdx === activeWordIndex) {
        // Edge leads to the current active word star -> animate with wordProgress
        drawProgress = Math.min(1.0, Math.max(0, wordProgress));
      }

      if (drawProgress > 0) {
        ctx.strokeStyle = 'rgba(255, 255, 255, 0.88)';
        ctx.lineWidth = 1.8;
        ctx.beginPath();
        ctx.moveTo(p1.x, p1.y);
        ctx.lineTo(
          p1.x + (p2.x - p1.x) * drawProgress,
          p1.y + (p2.y - p1.y) * drawProgress
        );
        ctx.stroke();
      }
    });

    // ── 2. Draw Stars and Word Labels ───────────────────────────────────────
    stars.forEach((s, idx) => {
      // Anchor stars (unvoiced extra shape stars)
      if (s.isAnchor || !s.word) {
        ctx.fillStyle = 'rgba(255, 255, 255, 0.38)';
        ctx.beginPath();
        ctx.arc(s.x, s.y, 2.0, 0, Math.PI * 2);
        ctx.fill();

        // Subtle faint halo on anchor stars
        ctx.fillStyle = 'rgba(255, 255, 255, 0.12)';
        ctx.beginPath();
        ctx.arc(s.x, s.y, 5.0, 0, Math.PI * 2);
        ctx.fill();
        return;
      }

      const isCurrent = idx === activeWordIndex;
      const isPast = idx < activeWordIndex;
      const opacity = isCurrent ? 1.0 : isPast ? 0.6 : 0.25;

      if (isCurrent) {
        // Radiant 4-point Diamond Star Sparkle
        ctx.save();
        ctx.translate(s.x, s.y);

        // Radial halo
        const haloGrad = ctx.createRadialGradient(0, 0, 0, 0, 0, 26);
        haloGrad.addColorStop(0, 'rgba(255, 255, 255, 0.85)');
        haloGrad.addColorStop(0.35, 'rgba(165, 180, 252, 0.42)');
        haloGrad.addColorStop(1, 'rgba(165, 180, 252, 0)');
        ctx.fillStyle = haloGrad;
        ctx.beginPath();
        ctx.arc(0, 0, 26, 0, Math.PI * 2);
        ctx.fill();

        // 4-pointed concave diamond
        ctx.fillStyle = '#FFFFFF';
        ctx.beginPath();
        const rOuter = 9.5;
        const rInner = 2.6;
        for (let i = 0; i < 8; i++) {
          const r = i % 2 === 0 ? rOuter : rInner;
          const a = (i * Math.PI) / 4;
          const px = Math.cos(a) * r;
          const py = Math.sin(a) * r;
          if (i === 0) ctx.moveTo(px, py);
          else ctx.lineTo(px, py);
        }
        ctx.closePath();
        ctx.fill();
        ctx.restore();

        // Prominent glowing word label centered above star (with intelligent horizontal edge clamping)
        const activeFontSize = Math.round(Math.max(22, Math.min(36, width * 0.04)));
        ctx.font = `600 ${activeFontSize}px system-ui, -apple-system, sans-serif`;
        ctx.fillStyle = '#FFFFFF';
        ctx.textAlign = 'center';
        ctx.textBaseline = 'bottom';
        ctx.shadowColor = 'rgba(255, 255, 255, 0.6)';
        ctx.shadowBlur = 14;
        const halfActiveW = ctx.measureText(s.word.text).width * 0.5;
        const minSafeX = halfActiveW + 20;
        const maxSafeX = Math.max(minSafeX, width - halfActiveW - 20);
        const clampedX = Math.max(minSafeX, Math.min(maxSafeX, s.x));
        ctx.fillText(s.word.text, clampedX, s.y - 14);
        ctx.shadowBlur = 0;
      } else {
        // Normal star point
        ctx.fillStyle = `rgba(255, 255, 255, ${opacity})`;
        ctx.beginPath();
        ctx.arc(s.x, s.y, isPast ? 3.0 : 2.2, 0, Math.PI * 2);
        ctx.fill();

        // Clean smaller word label with intelligent horizontal edge clamping
        ctx.font = '400 13px system-ui, -apple-system, sans-serif';
        ctx.fillStyle = `rgba(255, 255, 255, ${opacity * 0.85})`;
        ctx.textAlign = 'center';
        ctx.textBaseline = 'bottom';
        const halfW = ctx.measureText(s.word.text).width * 0.5;
        const minSafeX = halfW + 14;
        const maxSafeX = Math.max(minSafeX, width - halfW - 14);
        const clampedX = Math.max(minSafeX, Math.min(maxSafeX, s.x));
        ctx.fillText(s.word.text, clampedX, s.y - 8);
      }
    });

    ctx.restore();
  }, [layoutStars, layoutEdges, activeWordIndex, wordProgress, isInstrumental]);

  return (
    <div className={`relative w-full h-full flex items-center justify-center overflow-hidden ${className || ''}`}>
      <canvas ref={canvasRef} className="w-full h-full block select-none pointer-events-none" />

      {/* Subtle Observatory-Style Star-Chart Label in Bottom-Right */}
      <div
        className={`absolute right-6 bottom-6 pointer-events-none z-10 transition-opacity duration-400 ease-out select-none ${
          activeConstellation ? 'opacity-100' : 'opacity-0'
        }`}
      >
        <span className="font-mono text-[10px] md:text-[11px] uppercase tracking-[0.22em] text-white/35 drop-shadow-sm">
          {activeConstellation ? `✦ ${activeConstellation.name} · ${activeConstellation.subtitle}` : ''}
        </span>
      </div>
    </div>
  );
};
