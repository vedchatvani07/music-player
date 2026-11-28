import React, { useEffect, useState, useRef } from 'react';
import { extractAlbumColors, getLatestAuroTelemetry } from '../hooks/useAuroAudioTap';

interface LyricsMeshBackdropProps {
  coverUrl?: string;
  albumArt?: string;
  className?: string;
  children?: React.ReactNode;
}

// Pre-render a tiny 160x160 monochrome film-grain tile once at module startup
let cachedGrainDataUrl = '';

function getOrCreateGrainTile(): string {
  if (cachedGrainDataUrl || typeof document === 'undefined') return cachedGrainDataUrl;
  try {
    const canvas = document.createElement('canvas');
    canvas.width = 160;
    canvas.height = 160;
    const ctx = canvas.getContext('2d');
    if (!ctx) return '';

    const imgData = ctx.createImageData(160, 160);
    const data = imgData.data;

    for (let i = 0; i < data.length; i += 4) {
      const val = Math.floor(Math.random() * 255);
      data[i] = val;
      data[i + 1] = val;
      data[i + 2] = val;
      data[i + 3] = Math.floor(Math.random() * 32); // subtle alpha
    }

    ctx.putImageData(imgData, 0, 0);
    cachedGrainDataUrl = canvas.toDataURL('image/png');
  } catch {}
  return cachedGrainDataUrl;
}

export const LyricsMeshBackdrop: React.FC<LyricsMeshBackdropProps> = ({
  coverUrl,
  albumArt,
  className,
  children,
}) => {
  const effectiveCover = coverUrl || albumArt;
  const [colors, setColors] = useState<[string, string]>(['#1e1b4b', '#0f766e']);
  const grainTile = getOrCreateGrainTile();

  const blob1Ref = useRef<HTMLDivElement | null>(null);
  const blob2Ref = useRef<HTMLDivElement | null>(null);
  const blob3Ref = useRef<HTMLDivElement | null>(null);

  // Extract vibrant album colors once per coverUrl change with smooth crossfade
  useEffect(() => {
    if (!effectiveCover) return;
    let isMounted = true;
    extractAlbumColors(effectiveCover).then(([c1, c2]) => {
      if (isMounted && c1 && c2) {
        setColors([c1, c2]);
      }
    });
    return () => {
      isMounted = false;
    };
  }, [coverUrl]);

  // Subtle organic drift + audio energy breathing (ZERO React re-renders)
  useEffect(() => {
    let rafId: number;
    let isRunning = true;

    const animate = (now: number) => {
      if (!isRunning) return;
      rafId = requestAnimationFrame(animate);

      const sec = now / 1000;
      const telemetry = getLatestAuroTelemetry();
      const energyPulse = 1.0 + telemetry.energy * 0.15;

      if (blob1Ref.current) {
        const x1 = Math.sin(sec * 0.12) * 45;
        const y1 = Math.cos(sec * 0.14) * 35;
        blob1Ref.current.style.transform = `translate3d(${x1}px, ${y1}px, 0) scale(${energyPulse})`;
      }

      if (blob2Ref.current) {
        const x2 = Math.cos(sec * 0.10) * 50;
        const y2 = Math.sin(sec * 0.13) * 40;
        blob2Ref.current.style.transform = `translate3d(${x2}px, ${y2}px, 0) scale(${1.0 + telemetry.bass * 0.18})`;
      }

      if (blob3Ref.current) {
        const x3 = Math.sin(sec * 0.08) * 30;
        const y3 = Math.cos(sec * 0.09) * 25;
        blob3Ref.current.style.transform = `translate3d(${x3}px, ${y3}px, 0)`;
      }
    };

    rafId = requestAnimationFrame(animate);
    return () => {
      isRunning = false;
      cancelAnimationFrame(rafId);
    };
  }, []);

  const isAbsolute = (className || '').includes('absolute');

  return (
    <div
      className={`w-full h-full overflow-hidden select-none bg-[#07090E] ${
        isAbsolute ? '' : 'relative'
      } ${className || ''}`}
    >
      {/* 1. Deep Obsidian Base & Asymmetric Corner Blooms */}
      <div className="absolute inset-0 pointer-events-none overflow-hidden">
        {/* Blob 1: Vibrant Primary Bloom (Top-Right) */}
        <div
          ref={blob1Ref}
          className="absolute -top-24 -right-24 w-[750px] h-[750px] rounded-full blur-[140px] opacity-45 transition-colors duration-1000 will-change-transform"
          style={{
            background: `radial-gradient(circle, ${colors[0]} 0%, transparent 70%)`,
          }}
        />

        {/* Blob 2: Deep Secondary Bloom (Bottom-Left / Bottom-Right) */}
        <div
          ref={blob2Ref}
          className="absolute -bottom-32 -left-20 w-[850px] h-[850px] rounded-full blur-[160px] opacity-40 transition-colors duration-1000 will-change-transform"
          style={{
            background: `radial-gradient(circle, ${colors[1]} 0%, transparent 72%)`,
          }}
        />

        {/* Blob 3: Ambient Center Accent */}
        <div
          ref={blob3Ref}
          className="absolute top-1/3 left-1/4 w-[600px] h-[600px] rounded-full blur-[180px] opacity-25 transition-colors duration-1000 will-change-transform"
          style={{
            background: `radial-gradient(circle, ${colors[0]} 0%, transparent 68%)`,
          }}
        />
      </div>

      {/* 2. Pre-Rendered Tactile Film Grain Tile Overlay */}
      {grainTile && (
        <div
          className="absolute inset-0 pointer-events-none opacity-[0.065] mix-blend-overlay"
          style={{
            backgroundImage: `url(${grainTile})`,
            backgroundRepeat: 'repeat',
          }}
        />
      )}

      {/* 3. Readability Edge Vignette */}
      <div
        className="absolute inset-0 pointer-events-none"
        style={{
          background:
            'radial-gradient(circle at center, transparent 45%, rgba(7, 9, 14, 0.65) 92%, rgba(7, 9, 14, 0.95) 100%)',
        }}
      />

      {/* Foreground Content Host */}
      {children ? <div className="relative z-10 w-full h-full flex flex-col">{children}</div> : null}
    </div>
  );
};
