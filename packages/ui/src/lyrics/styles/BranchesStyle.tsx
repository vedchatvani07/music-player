import React, { useEffect, useRef } from 'react';
import { LyricStyleProps } from '../types';

export const BranchesStyle: React.FC<LyricStyleProps> = ({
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

    let animId: number;

    const render = () => {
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
        // Subtle floating ambient vine during instrumental
        ctx.strokeStyle = 'rgba(255, 255, 255, 0.2)';
        ctx.lineWidth = 1.5;
        ctx.beginPath();
        ctx.moveTo(width * 0.2, height * 0.5);
        ctx.bezierCurveTo(
          width * 0.4,
          height * 0.48,
          width * 0.6,
          height * 0.52,
          width * 0.8,
          height * 0.5
        );
        ctx.stroke();
        ctx.restore();
        return;
      }

      const words = activeLine.words;
      const count = words.length;
      const startX = width * 0.12;
      const endX = width * 0.88;
      const stemY = height * 0.52;

      // Overall line progress
      const currentOverallProgress = Math.min(
        1,
        Math.max(0, (activeWordIndex + wordProgress) / Math.max(1, count))
      );
      const activeHeadX = startX + (endX - startX) * currentOverallProgress;

      // 1. Draw Main Horizontal Vine Stem
      ctx.strokeStyle = 'rgba(255, 255, 255, 0.25)';
      ctx.lineWidth = 1.5;
      ctx.beginPath();
      ctx.moveTo(startX, stemY);
      ctx.bezierCurveTo(
        startX + (endX - startX) * 0.33,
        stemY - 8,
        startX + (endX - startX) * 0.66,
        stemY + 8,
        endX,
        stemY
      );
      ctx.stroke();

      // 2. Draw Lit Section of Vine Stem
      ctx.strokeStyle = 'rgba(255, 255, 255, 0.85)';
      ctx.lineWidth = 2.0;
      ctx.beginPath();
      ctx.moveTo(startX, stemY);
      const litMidX = startX + (activeHeadX - startX) * 0.5;
      ctx.quadraticCurveTo(litMidX, stemY - 4, activeHeadX, stemY);
      ctx.stroke();

      // 3. Draw Word Twigs and Leaf Nodes
      words.forEach((w, idx) => {
        const t = (idx + 0.5) / count;
        const rootX = startX + (endX - startX) * t;
        const isAbove = idx % 2 === 0;
        const twigLength = 48 + ((idx * 27) % 40); // 48..88px
        const targetY = isAbove ? stemY - twigLength : stemY + twigLength;
        const targetX = rootX + (isAbove ? 18 : -18);

        const isPast = idx < activeWordIndex;
        const isCurrent = idx === activeWordIndex;
        const opacity = isCurrent ? 1.0 : isPast ? 0.45 : 0.2;

        // Draw Twig
        ctx.strokeStyle = isCurrent ? 'rgba(255, 255, 255, 0.95)' : `rgba(255, 255, 255, ${opacity * 0.7})`;
        ctx.lineWidth = isCurrent ? 2 : 1.2;
        ctx.beginPath();
        ctx.moveTo(rootX, stemY);
        ctx.quadraticCurveTo(rootX + (targetX - rootX) * 0.2, stemY, targetX, targetY);
        ctx.stroke();

        // Node circle
        ctx.fillStyle = isCurrent ? '#FFFFFF' : `rgba(255, 255, 255, ${opacity})`;
        ctx.beginPath();
        ctx.arc(targetX, targetY, isCurrent ? 4.5 : 2.5, 0, Math.PI * 2);
        ctx.fill();

        if (isCurrent) {
          // Glow halo around active node
          ctx.fillStyle = 'rgba(255, 255, 255, 0.25)';
          ctx.beginPath();
          ctx.arc(targetX, targetY, 9, 0, Math.PI * 2);
          ctx.fill();
        }

        // Word Label
        ctx.font = isCurrent
          ? '600 19px system-ui, -apple-system, BlinkMacSystemFont, "Segoe UI", sans-serif'
          : '400 14px system-ui, -apple-system, BlinkMacSystemFont, "Segoe UI", sans-serif';
        ctx.fillStyle = isCurrent ? '#FFFFFF' : `rgba(255, 255, 255, ${opacity})`;
        ctx.textAlign = 'center';
        ctx.textBaseline = isAbove ? 'bottom' : 'top';

        const labelY = isAbove ? targetY - 6 : targetY + 6;
        ctx.fillText(w.text, targetX, labelY);
      });

      ctx.restore();
    };

    render();
  }, [activeSnapshot, isInstrumental, activeLine, activeWordIndex, wordProgress]);

  return (
    <div className={`relative w-full h-full flex items-center justify-center ${className || ''}`}>
      <canvas ref={canvasRef} className="w-full h-full block" />
    </div>
  );
};
