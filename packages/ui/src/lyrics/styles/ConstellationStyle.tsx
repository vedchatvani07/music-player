import React, { useEffect, useRef } from 'react';
import { LyricStyleProps } from '../types';

export const ConstellationStyle: React.FC<LyricStyleProps> = ({
  timeline,
  activeSnapshot,
  className,
}) => {
  const canvasRef = useRef<HTMLCanvasElement | null>(null);
  const { activeLine, activeWordIndex, wordProgress, isInstrumental } = activeSnapshot;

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

    if (isInstrumental || !activeLine || !activeLine.words || activeLine.words.length === 0) {
      // Subtle celestial stars floating
      for (let i = 0; i < 20; i++) {
        const x = ((i * 137.5) % width);
        const y = ((i * 89.2) % height);
        ctx.fillStyle = 'rgba(255, 255, 255, 0.25)';
        ctx.beginPath();
        ctx.arc(x, y, 1.5, 0, Math.PI * 2);
        ctx.fill();
      }
      ctx.restore();
      return;
    }

    const words = activeLine.words;
    const count = words.length;

    // Generate deterministic constellation star positions across screen
    const stars = words.map((w, idx) => {
      // Distribute in pleasant celestial formation
      const t = (idx + 0.5) / count;
      const angle = t * Math.PI * 1.4 - Math.PI * 0.7; // sweeping arc
      const rx = width * 0.38;
      const ry = height * 0.28;
      const jitterX = Math.sin(idx * 4.3) * 36;
      const jitterY = Math.cos(idx * 3.7) * 44;

      return {
        x: width * 0.5 + Math.sin(angle) * rx + jitterX,
        y: height * 0.48 - Math.cos(angle) * ry * 0.5 + jitterY,
        word: w,
      };
    });

    // 1. Draw Star-to-Star Constellation Lines
    for (let i = 0; i < stars.length - 1; i++) {
      const p1 = stars[i];
      const p2 = stars[i + 1];

      const isCompleted = i < activeWordIndex;
      const isDrawing = i === activeWordIndex;

      let drawProgress = 0;
      if (isCompleted) {
        drawProgress = 1;
      } else if (isDrawing) {
        drawProgress = Math.min(1, Math.max(0, wordProgress));
      }

      // Base faint line
      ctx.strokeStyle = 'rgba(255, 255, 255, 0.15)';
      ctx.lineWidth = 1;
      ctx.beginPath();
      ctx.moveTo(p1.x, p1.y);
      ctx.lineTo(p2.x, p2.y);
      ctx.stroke();

      // Lit animated line
      if (drawProgress > 0) {
        ctx.strokeStyle = 'rgba(255, 255, 255, 0.85)';
        ctx.lineWidth = 1.8;
        ctx.beginPath();
        ctx.moveTo(p1.x, p1.y);
        ctx.lineTo(
          p1.x + (p2.x - p1.x) * drawProgress,
          p1.y + (p2.y - p1.y) * drawProgress
        );
        ctx.stroke();
      }
    }

    // 2. Draw Stars and Labels
    stars.forEach((s, idx) => {
      const isCurrent = idx === activeWordIndex;
      const isPast = idx < activeWordIndex;
      const opacity = isCurrent ? 1.0 : isPast ? 0.6 : 0.25;

      if (isCurrent) {
        // Radiant 4-point Diamond Star Sparkle
        ctx.save();
        ctx.translate(s.x, s.y);

        // Radial halo
        const haloGrad = ctx.createRadialGradient(0, 0, 0, 0, 0, 24);
        haloGrad.addColorStop(0, 'rgba(255, 255, 255, 0.8)');
        haloGrad.addColorStop(0.3, 'rgba(165, 180, 252, 0.4)');
        haloGrad.addColorStop(1, 'rgba(165, 180, 252, 0)');
        ctx.fillStyle = haloGrad;
        ctx.beginPath();
        ctx.arc(0, 0, 24, 0, Math.PI * 2);
        ctx.fill();

        // 4-pointed concave diamond
        ctx.fillStyle = '#FFFFFF';
        ctx.beginPath();
        const rOuter = 9;
        const rInner = 2.5;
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

        // Prominent glowing word label centered above star
        ctx.font = '600 clamp(22px, 4vw, 36px) system-ui, sans-serif';
        ctx.fillStyle = '#FFFFFF';
        ctx.textAlign = 'center';
        ctx.textBaseline = 'bottom';
        ctx.shadowColor = 'rgba(255, 255, 255, 0.5)';
        ctx.shadowBlur = 14;
        ctx.fillText(s.word.text, s.x, s.y - 14);
        ctx.shadowBlur = 0;
      } else {
        // Normal star point
        ctx.fillStyle = `rgba(255, 255, 255, ${opacity})`;
        ctx.beginPath();
        ctx.arc(s.x, s.y, isPast ? 3 : 2, 0, Math.PI * 2);
        ctx.fill();

        // Clean smaller word label
        ctx.font = '400 13px system-ui, sans-serif';
        ctx.fillStyle = `rgba(255, 255, 255, ${opacity * 0.8})`;
        ctx.textAlign = 'center';
        ctx.textBaseline = 'bottom';
        ctx.fillText(s.word.text, s.x, s.y - 8);
      }
    });

    ctx.restore();
  }, [activeSnapshot, isInstrumental, activeLine, activeWordIndex, wordProgress]);

  return (
    <div className={`relative w-full h-full flex items-center justify-center ${className || ''}`}>
      <canvas ref={canvasRef} className="w-full h-full block" />
    </div>
  );
};
