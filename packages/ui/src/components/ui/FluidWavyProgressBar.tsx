'use client';

import React, { useRef, useEffect, useState, useCallback, useMemo } from 'react';
import { getCurrentAudioTime, getAudioDuration, useAudioPlayer } from '../../hooks/useAudioPlayer';
import { usePlayerStore } from '../../store/usePlayerStore';
import { useUIStore } from '../../store/useUIStore';
import { useCoverColors } from '../../hooks/useCoverColors';
import { THEME_PALETTES } from '../../lib/themePalettes';
import { isSpiderManTrack } from '../../lyrics/styles/spiderManEasterEgg';
import { useSolsticeStore } from '../../store/useSolsticeStore';
import { resolveSolsticeProgressMixNotch } from '../../lib/solsticeMixTelemetry';

interface FluidWavyProgressBarProps {
  onSeek?: (time: number) => void;
  isPlaying?: boolean;
  className?: string;
  showTimeLabels?: boolean;
  height?: number; // Canvas height in CSS px (default 36)
  compact?: boolean; // For tighter layouts (e.g. bottom PlayerBar)
  adaptiveColors?: [string, string] | null; // Optional external cover colors override
  lyrics?: Array<{ text: string; start: number; end: number }>;
}

function formatTime(seconds?: number): string {
  if (!seconds || isNaN(seconds) || !isFinite(seconds) || seconds < 0) return '0:00';
  const mins = Math.floor(seconds / 60);
  const secs = Math.floor(seconds % 60);
  return `${mins}:${secs.toString().padStart(2, '0')}`;
}

function toRgba(colorStr: string, alpha: number): string {
  if (!colorStr) return `rgba(255, 255, 255, ${alpha})`;
  if (colorStr.startsWith('rgb(')) {
    return colorStr.replace('rgb(', 'rgba(').replace(')', `, ${alpha})`);
  }
  if (colorStr.startsWith('rgba(')) {
    return colorStr.replace(/[\d.]+\)$/, `${alpha})`);
  }
  if (colorStr.startsWith('#')) {
    let hex = colorStr.slice(1);
    if (hex.length === 3) hex = hex.split('').map((c) => c + c).join('');
    const num = parseInt(hex, 16);
    const r = (num >> 16) & 255;
    const g = (num >> 8) & 255;
    const b = num & 255;
    return `rgba(${r}, ${g}, ${b}, ${alpha})`;
  }
  return colorStr;
}

export const FluidWavyProgressBar: React.FC<FluidWavyProgressBarProps> = ({
  onSeek,
  isPlaying = false,
  className = '',
  showTimeLabels = true,
  height = 36,
  compact = false,
  adaptiveColors,
  lyrics,
}) => {
  const { seek: defaultSeek } = useAudioPlayer();
  const seekFn = onSeek || defaultSeek;

  const canvasRef = useRef<HTMLCanvasElement>(null);
  const containerRef = useRef<HTMLDivElement>(null);
  const currentTimeTextRef = useRef<HTMLSpanElement>(null);
  const durationTextRef = useRef<HTMLSpanElement>(null);
  const hoverTooltipRef = useRef<HTMLDivElement>(null);
  const widthRef = useRef<number>(300);

  const isDraggingRef = useRef(false);
  const dragFractionRef = useRef<number | null>(null);
  const isHoveredRef = useRef(false);
  const hoverFractionRef = useRef<number | null>(null);

  // Track & Artwork Adaptive Color Engine
  const currentTrack = usePlayerStore((s) => s.currentTrack);
  const activeSolsticeMixTelemetry = useSolsticeStore((s) => s.activeSolsticeMixTelemetry);
  const solsticeNotch = useMemo(
    () => resolveSolsticeProgressMixNotch(activeSolsticeMixTelemetry, currentTrack, currentTrack?.duration || 0),
    [activeSolsticeMixTelemetry, currentTrack]
  );
  const autoExtractedColors = useCoverColors(currentTrack?.albumArt);
  const activePaletteId = useUIStore((s) => s.themePalette);
  const fallbackPalette = THEME_PALETTES[activePaletteId] || THEME_PALETTES.amber;

  // Resolve active primary and secondary colors (Spider-Man Easter Egg > Track Art Adaptive > Theme Palette)
  const isSpiderMan = isSpiderManTrack(
    currentTrack?.title,
    currentTrack?.artist,
    (currentTrack as any)?.album
  );

  const [effectivePrimary, effectiveSecondary, effectiveGlow] = useMemo(() => {
    if (isSpiderMan) {
      return ['#E11D48', '#2563EB', 'rgba(225, 29, 72, 0.6)'];
    }
    const artColors = adaptiveColors || autoExtractedColors;
    if (artColors && artColors[0]) {
      const prim = artColors[0];
      const sec = artColors[1] || prim;
      const glow = toRgba(prim, 0.55);
      return [prim, sec, glow];
    }
    if (fallbackPalette.isChameleon) {
      return ['#FFFFFF', '#CBD5E1', 'rgba(255, 255, 255, 0.45)'];
    }
    const prim = fallbackPalette.accent || '#FFFFFF';
    const sec = fallbackPalette.accent || '#CBD5E1';
    const glow = fallbackPalette.glow || 'rgba(255, 255, 255, 0.45)';
    return [prim, sec, glow];
  }, [isSpiderMan, adaptiveColors, autoExtractedColors, fallbackPalette]);

  // Smooth animation states (preserved across frames without triggering React re-renders)
  const animRef = useRef({
    phase1: 0,
    phase2: 0,
    phase3: 0,
    currentAmpMult: 1.0, // Dampens to ~0.05 on drag/hover for micro-precision scrubbing
    targetAmpMult: 1.0,
    lastTime: performance.now(),
    lastCurSec: -1,
    lastDurSec: -1,
    rafId: 0,
  });

  // Pointer & Scrubbing Handlers
  const getFractionFromEvent = useCallback((clientX: number): number => {
    if (!canvasRef.current) return 0;
    const rect = canvasRef.current.getBoundingClientRect();
    if (rect.width <= 0) return 0;
    return Math.max(0, Math.min(1, (clientX - rect.left) / rect.width));
  }, []);

  const handlePointerDown = (e: React.PointerEvent<HTMLCanvasElement>) => {
    const isLiveRadio = Boolean((currentTrack as any)?.isLiveRadio || currentTrack?.provider === 'radio');
    if (isLiveRadio) return;

    const duration = getAudioDuration();
    if (duration <= 0) return;

    (e.target as HTMLElement).setPointerCapture?.(e.pointerId);
    isDraggingRef.current = true;
    animRef.current.targetAmpMult = 0.05; // Immediate seek dampening to sleek flat line

    const frac = getFractionFromEvent(e.clientX);
    dragFractionRef.current = frac;
    const targetTime = frac * duration;
    const targetSec = Math.floor(targetTime);
    const durSec = Math.floor(duration);

    if (currentTimeTextRef.current) {
      currentTimeTextRef.current.textContent = formatTime(targetSec);
    }
    if (durationTextRef.current) {
      const remainingSec = Math.max(0, durSec - targetSec);
      durationTextRef.current.textContent = durSec > 0 ? `-${formatTime(remainingSec)}` : '--:--';
    }
    seekFn(targetTime);
  };

  const handlePointerMove = (e: React.PointerEvent<HTMLCanvasElement>) => {
    const frac = getFractionFromEvent(e.clientX);
    const duration = getAudioDuration();

    if (isDraggingRef.current) {
      dragFractionRef.current = frac;
      const targetTime = frac * duration;
      const targetSec = Math.floor(targetTime);
      const durSec = Math.floor(duration);

      if (currentTimeTextRef.current) {
        currentTimeTextRef.current.textContent = formatTime(targetSec);
      }
      if (durationTextRef.current) {
        const remainingSec = Math.max(0, durSec - targetSec);
        durationTextRef.current.textContent = durSec > 0 ? `-${formatTime(remainingSec)}` : '--:--';
      }
      if (duration > 0) {
        seekFn(targetTime);
      }
    } else {
      isHoveredRef.current = true;
      hoverFractionRef.current = frac;
      animRef.current.targetAmpMult = 0.35; // Soft dampening on hover
      if (hoverTooltipRef.current && duration > 0) {
        const hoverTime = frac * duration;
        const timeStr = formatTime(hoverTime);
        let label = timeStr;
        if (lyrics && lyrics.length > 0) {
          const matchedLine = lyrics.find((l) => hoverTime >= l.start && hoverTime < l.end);
          if (matchedLine?.text) {
            const snippet = matchedLine.text.length > 34 ? `${matchedLine.text.slice(0, 34)}…` : matchedLine.text;
            label = `${timeStr}  •  "${snippet}"`;
          }
        }
        hoverTooltipRef.current.style.left = `${Math.max(12, Math.min(88, frac * 100))}%`;
        hoverTooltipRef.current.style.opacity = '1';
        hoverTooltipRef.current.textContent = label;
      }
    }
  };

  const handlePointerUp = (e: React.PointerEvent<HTMLCanvasElement>) => {
    if (isDraggingRef.current) {
      (e.target as HTMLElement).releasePointerCapture?.(e.pointerId);
      isDraggingRef.current = false;
      dragFractionRef.current = null;
      animRef.current.targetAmpMult = isHoveredRef.current ? 0.35 : 1.0;

      const frac = getFractionFromEvent(e.clientX);
      const duration = getAudioDuration();
      if (duration > 0) {
        seekFn(frac * duration);
      }
    }
  };

  const handlePointerLeave = () => {
    isHoveredRef.current = false;
    hoverFractionRef.current = null;
    if (!isDraggingRef.current) {
      animRef.current.targetAmpMult = 1.0;
    }
    if (hoverTooltipRef.current) {
      hoverTooltipRef.current.style.opacity = '0';
    }
  };

  useEffect(() => {
    const canvas = canvasRef.current;
    if (!canvas) return;
    widthRef.current = canvas.clientWidth || 300;
    const ro = new ResizeObserver((entries) => {
      for (const entry of entries) {
        if (entry.contentRect.width > 0) {
          widthRef.current = entry.contentRect.width;
        }
      }
    });
    ro.observe(canvas);
    return () => ro.disconnect();
  }, []);

  // High-performance 60fps Canvas Render Loop
  useEffect(() => {
    let isRunning = true;

    const render = (now: number) => {
      if (!isRunning) return;

      const canvas = canvasRef.current;
      if (!canvas) {
        animRef.current.rafId = requestAnimationFrame(render);
        return;
      }

      const ctx = canvas.getContext('2d', { alpha: true });
      if (!ctx) {
        animRef.current.rafId = requestAnimationFrame(render);
        return;
      }

      if (document.visibilityState === 'hidden') {
        animRef.current.rafId = requestAnimationFrame(render);
        return;
      }

      const anim = animRef.current;
      if (!isPlaying && !isDraggingRef.current && !isHoveredRef.current) {
        if (now - anim.lastTime < 250 && Math.abs(anim.targetAmpMult - anim.currentAmpMult) < 0.01) {
          anim.rafId = requestAnimationFrame(render);
          return;
        }
      }

      const dpr = window.devicePixelRatio || 1;
      const width = widthRef.current || canvas.clientWidth || 300;
      const h = height;

      // Handle high-DPI canvas resizing
      const targetW = Math.round(width * dpr);
      const targetH = Math.round(h * dpr);
      if (canvas.width !== targetW || canvas.height !== targetH) {
        canvas.width = targetW;
        canvas.height = targetH;
      }

      ctx.save();
      ctx.scale(dpr, dpr);
      ctx.clearRect(0, 0, width, h);

      // Delta time & Phase animation
      const dt = Math.min(0.1, (now - anim.lastTime) / 1000);
      anim.lastTime = now;

      if (isPlaying) {
        anim.phase1 += dt * 2.6; // ~2.4s period
        anim.phase2 += dt * 3.5; // ~1.8s period
        anim.phase3 += dt * 4.8; // ~1.3s period
      }

      // Smooth dampening interpolation: exponential decay towards target
      anim.currentAmpMult += (anim.targetAmpMult - anim.currentAmpMult) * Math.min(1, dt * 14);

      // Fetch live audio position
      const duration = getAudioDuration();
      const current = getCurrentAudioTime();
      let shownFraction = 0;

      if (isDraggingRef.current && dragFractionRef.current !== null) {
        shownFraction = dragFractionRef.current;
      } else if (duration > 0) {
        shownFraction = Math.min(1, Math.max(0, current / duration));
      }

      // ── Synchronized Time Displays: Left counts UP, Right counts DOWN ────────
      const shownSec = Math.floor(shownFraction * (duration > 0 ? duration : 0));
      const durSec = Math.floor(duration);

      const isLiveRadio = Boolean((currentTrack as any)?.isLiveRadio || currentTrack?.provider === 'radio');

      if (isLiveRadio) {
        if (currentTimeTextRef.current && currentTimeTextRef.current.textContent !== 'LIVE') {
          currentTimeTextRef.current.textContent = 'LIVE';
        }
        if (durationTextRef.current && durationTextRef.current.textContent !== 'RADIO') {
          durationTextRef.current.textContent = 'RADIO';
        }
      } else if (shownSec !== anim.lastCurSec || durSec !== anim.lastDurSec) {
        anim.lastCurSec = shownSec;
        anim.lastDurSec = durSec;

        // Left Label: Elapsed Seconds Increasing Continuously
        if (currentTimeTextRef.current) {
          currentTimeTextRef.current.textContent = formatTime(shownSec);
        }

        // Right Label: Remaining Seconds Decreasing Continuously (Countdown)
        if (durationTextRef.current) {
          const remainingSec = Math.max(0, durSec - shownSec);
          durationTextRef.current.textContent = durSec > 0 ? `-${formatTime(remainingSec)}` : '--:--';
        }
      }

      // Dimensions & Baseline
      const centerY = h / 2;
      const baseTrackThickness = compact ? 3.5 : 4.5;
      const thumbX = Math.max(0, Math.min(width, shownFraction * width));
      const activeWidth = Math.max(1, thumbX);

      // ── 1. Inactive Background Track (Glass capsule) ────────────────────────
      ctx.beginPath();
      ctx.lineCap = 'round';
      ctx.lineWidth = baseTrackThickness;
      ctx.strokeStyle = 'rgba(255, 255, 255, 0.12)';
      ctx.moveTo(baseTrackThickness / 2, centerY);
      ctx.lineTo(width - baseTrackThickness / 2, centerY);
      ctx.stroke();

      // ── 2. Hover Scrub Ghost Bar ───────────────────────────────────────────
      if (isHoveredRef.current && hoverFractionRef.current !== null && !isDraggingRef.current) {
        const hoverX = hoverFractionRef.current * width;
        ctx.beginPath();
        ctx.lineCap = 'round';
        ctx.lineWidth = baseTrackThickness + 1;
        ctx.strokeStyle = 'rgba(255, 255, 255, 0.22)';
        ctx.moveTo(baseTrackThickness / 2, centerY);
        ctx.lineTo(hoverX, centerY);
        ctx.stroke();
      }

      // ── 3. Active 3-Layer Track Art Adaptive Fluid Waves ───────────────────
      if (thumbX > 0) {
        ctx.save();

        // Clip strictly to active region up to thumb position
        ctx.beginPath();
        ctx.rect(0, 0, thumbX, h);
        ctx.clip();

        const ampMult = anim.currentAmpMult;
        const baseAmp1 = (compact ? 5.5 : 7.5) * ampMult;
        const baseAmp2 = (compact ? 4.0 : 5.5) * ampMult;
        const baseAmp3 = (compact ? 2.5 : 3.8) * ampMult;

        const waveLen1 = compact ? 90 : 130;
        const waveLen2 = compact ? 70 : 100;
        const waveLen3 = compact ? 50 : 75;

        // Helper to draw an undulating wave layer
        const drawWaveLayer = (
          wavelength: number,
          amplitude: number,
          phase: number,
          strokeStyle: string | CanvasGradient,
          lineWidth: number
        ) => {
          if (amplitude < 0.1) {
            // When completely dampened, draw clean straight line
            ctx.beginPath();
            ctx.lineCap = 'round';
            ctx.lineWidth = lineWidth;
            ctx.strokeStyle = strokeStyle;
            ctx.moveTo(0, centerY);
            ctx.lineTo(thumbX, centerY);
            ctx.stroke();
            return;
          }

          ctx.beginPath();
          ctx.lineCap = 'round';
          ctx.lineJoin = 'round';
          ctx.lineWidth = lineWidth;
          ctx.strokeStyle = strokeStyle;

          const invWavelength = (Math.PI * 2) / wavelength;
          const transitionZone = Math.min(35, thumbX * 0.4);

          ctx.moveTo(0, centerY);

          // Step by 2px for buttery 60fps rendering
          for (let x = 0; x <= thumbX; x += 2) {
            // Smooth dampening envelope near edges
            let envelope = 1.0;
            if (transitionZone > 0) {
              if (x < transitionZone) {
                const t = x / transitionZone;
                envelope = t * t * (3 - 2 * t);
              } else if (thumbX - x < transitionZone) {
                const t = (thumbX - x) / transitionZone;
                envelope = t * t * (3 - 2 * t);
              }
            }

            const angle = x * invWavelength - phase;
            const y = centerY - Math.sin(angle) * amplitude * envelope;
            ctx.lineTo(x, y);
          }

          ctx.lineTo(thumbX, centerY);
          ctx.stroke();
        };

        // Layer 1: Ambient wave (Track Art glow tint)
        const grad1 = ctx.createLinearGradient(0, 0, activeWidth, 0);
        grad1.addColorStop(0, 'rgba(255, 255, 255, 0.25)');
        grad1.addColorStop(1, toRgba(effectivePrimary, 0.35));
        drawWaveLayer(waveLen1, baseAmp1, anim.phase1, grad1, 1.2);

        // Layer 2: Harmonic wave (Secondary track art color)
        const grad2 = ctx.createLinearGradient(0, 0, activeWidth, 0);
        grad2.addColorStop(0, 'rgba(255, 255, 255, 0.55)');
        grad2.addColorStop(1, effectiveSecondary);
        drawWaveLayer(waveLen2, baseAmp2, anim.phase2, grad2, 1.6);

        // Layer 3: Vibrant foreground wave (Lead liquid track art contour)
        const grad3 = ctx.createLinearGradient(0, 0, activeWidth, 0);
        grad3.addColorStop(0, '#ffffff');
        grad3.addColorStop(0.7, effectivePrimary);
        grad3.addColorStop(1, effectivePrimary);
        drawWaveLayer(waveLen3, baseAmp3, anim.phase3, grad3, 2.4);

        // 4. Center Core Track (Solid baseline glow)
        const coreGrad = ctx.createLinearGradient(0, 0, activeWidth, 0);
        coreGrad.addColorStop(0, 'rgba(255, 255, 255, 0.85)');
        coreGrad.addColorStop(1, effectivePrimary);
        ctx.beginPath();
        ctx.lineCap = 'round';
        ctx.lineWidth = baseTrackThickness;
        ctx.strokeStyle = coreGrad;
        ctx.moveTo(baseTrackThickness / 2, centerY);
        ctx.lineTo(thumbX, centerY);
        ctx.stroke();

        ctx.restore();
      }

      // ── 4. Glowing Playhead Thumb Bead ─────────────────────────────────────
      if (duration > 0 || isDraggingRef.current) {
        const thumbRadius = (compact ? 5.5 : 7.0) * (isDraggingRef.current ? 1.25 : 1.0);

        // Soft outer ambient halo
        ctx.beginPath();
        ctx.arc(thumbX, centerY, thumbRadius + (compact ? 4 : 6), 0, Math.PI * 2);
        ctx.fillStyle = effectiveGlow;
        ctx.fill();

        // Inner solid core with crisp border
        ctx.beginPath();
        ctx.arc(thumbX, centerY, thumbRadius, 0, Math.PI * 2);
        ctx.fillStyle = '#ffffff';
        ctx.fill();

        ctx.lineWidth = 1.5;
        ctx.strokeStyle = effectivePrimary;
        ctx.stroke();
      }

      ctx.restore();

      animRef.current.rafId = requestAnimationFrame(render);
    };

    animRef.current.rafId = requestAnimationFrame(render);

    return () => {
      isRunning = false;
      cancelAnimationFrame(animRef.current.rafId);
    };
  }, [isPlaying, height, compact, effectivePrimary, effectiveSecondary, effectiveGlow]);

  return (
    <div
      ref={containerRef}
      className={`w-full flex items-center gap-2.5 sm:gap-3 select-none ${className}`}
    >
      {/* Current Time Label: Elapsed Seconds (Counts UP Continuously) */}
      {showTimeLabels && (
        <span
          ref={currentTimeTextRef}
          className="text-[11px] font-mono font-medium text-zinc-400 w-9 text-right tracking-tight shrink-0 select-none tabular-nums"
        >
          0:00
        </span>
      )}

      {/* Fluid Canvas Scrubber Container */}
      <div className="relative flex-1 h-full flex items-center cursor-pointer group py-1 touch-none">
        <canvas
          ref={canvasRef}
          onPointerDown={handlePointerDown}
          onPointerMove={handlePointerMove}
          onPointerUp={handlePointerUp}
          onPointerCancel={handlePointerUp}
          onPointerLeave={handlePointerLeave}
          style={{ height: `${height}px`, width: '100%' }}
          className="w-full block touch-none cursor-pointer select-none"
          role="slider"
          aria-label="Seek track position"
        />

        {/* Solstice mix telemetry notch (monochrome) */}
        {solsticeNotch && (
          <div
            data-testid="solstice-mix-notch"
            title={solsticeNotch.tooltipLabel}
            className="absolute top-0 bottom-0 -translate-x-1/2 z-20 pointer-events-auto flex flex-col items-center justify-center group/notch"
            style={{ left: `${solsticeNotch.leftPercent}%` }}
          >
            <span className="w-[2px] h-2/3 rounded-full bg-white/85 shadow-[0_0_6px_rgba(255,255,255,0.65)]" />
            <span className="absolute -top-1 px-1.5 py-0.5 rounded bg-zinc-900/95 border border-white/15 text-[9px] font-semibold text-zinc-100 opacity-0 group-hover/notch:opacity-100 transition-opacity whitespace-nowrap pointer-events-none">
              {solsticeNotch.tooltipLabel}
            </span>
          </div>
        )}

        {/* Hover Time Tooltip */}
        <div
          ref={hoverTooltipRef}
          className="absolute -top-7 -translate-x-1/2 pointer-events-none px-2 py-0.5 rounded-md bg-zinc-900/95 border border-white/10 text-[10px] font-mono text-zinc-200 shadow-xl backdrop-blur-md z-30 opacity-0 transition-opacity duration-150 tabular-nums whitespace-nowrap max-w-[280px] truncate"
          style={{ left: '0%' }}
        >
          0:00
        </div>
      </div>

      {/* Remaining Duration Label: Countdown (Decreases Continuously) */}
      {showTimeLabels && (
        <span
          ref={durationTextRef}
          className="text-[11px] font-mono font-medium text-zinc-400 w-10 text-left tracking-tight shrink-0 select-none tabular-nums"
        >
          0:00
        </span>
      )}
    </div>
  );
};
