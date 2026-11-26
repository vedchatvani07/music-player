'use client';

import React, { useRef, useCallback, useId, useEffect } from 'react';
import { getCurrentAudioTime, getAudioDuration } from '../../hooks/useAudioPlayer';

interface ZigzagProgressBarProps {
  onSeek: (time: number) => void;
  isPlaying?: boolean;
  className?: string;
}

function formatTime(seconds: number) {
  if (!seconds || isNaN(seconds) || seconds < 0) return '0:00';
  const mins = Math.floor(seconds / 60);
  const secs = Math.floor(seconds % 60);
  return `${mins}:${secs.toString().padStart(2, '0')}`;
}

// Generates an elegant, refined zigzag waveform SVG path
function generateZigzagPath(width = 1000, height = 20, step = 7, top = 4, bottom = 16) {
  let path = `M 0 ${height / 2}`;
  let x = 0;
  let isTop = true;
  while (x < width) {
    x += step;
    const clampedX = Math.min(x, width);
    const y = isTop ? top : bottom;
    path += ` L ${clampedX} ${y}`;
    isTop = !isTop;
  }
  return path;
}

function getZigzagPoints(width = 1000, height = 20, step = 7, top = 4, bottom = 16): [number, number][] {
  const points: [number, number][] = [[0, height / 2]];
  let x = 0;
  let isTop = true;
  while (x < width) {
    x += step;
    const clampedX = Math.min(x, width);
    const y = isTop ? top : bottom;
    points.push([clampedX, y]);
    isTop = !isTop;
  }
  return points;
}

const STATIC_ZIGZAG_PATH = generateZigzagPath(1000, 20, 7, 4, 16);
const ZIGZAG_POINTS = getZigzagPoints(1000, 20, 7, 4, 16);

// Calculates the exact y percentage on the zigzag path for any progress percentage [0, 100]
function getExactZigzagYPercent(progressPercent: number): number {
  const targetX = Math.max(0, Math.min(1000, (progressPercent / 100) * 1000));
  let low = 0;
  let high = ZIGZAG_POINTS.length - 1;
  while (low <= high) {
    const mid = Math.floor((low + high) / 2);
    if (ZIGZAG_POINTS[mid][0] < targetX) {
      low = mid + 1;
    } else {
      high = mid - 1;
    }
  }
  const p0 = ZIGZAG_POINTS[Math.max(0, high)];
  const p1 = ZIGZAG_POINTS[Math.min(ZIGZAG_POINTS.length - 1, low)];
  if (!p0 || !p1 || p0 === p1 || p1[0] === p0[0]) {
    return p0 ? (p0[1] / 20) * 100 : 50;
  }
  const t = (targetX - p0[0]) / (p1[0] - p0[0]);
  const y = p0[1] + t * (p1[1] - p0[1]);
  return (y / 20) * 100;
}

export const ZigzagProgressBar: React.FC<ZigzagProgressBarProps> = ({
  onSeek,
  isPlaying = false,
  className = '',
}) => {
  const containerRef = useRef<HTMLDivElement>(null);
  const clipRectRef = useRef<SVGRectElement>(null);
  const hoverClipRectRef = useRef<SVGRectElement>(null);
  const beadRef = useRef<HTMLDivElement>(null);
  const hoverTooltipRef = useRef<HTMLDivElement>(null);
  const currentTimeTextRef = useRef<HTMLSpanElement>(null);
  const durationTextRef = useRef<HTMLSpanElement>(null);

  const isDraggingRef = useRef(false);
  const lastSecRef = useRef(-1);
  const lastDurSecRef = useRef(-1);
  const rafRef = useRef<number | null>(null);
  const uniqueId = useId().replace(/:/g, '');

  useEffect(() => {
    let isMounted = true;

    const updateProgress = () => {
      if (!isMounted) return;

      if (!isDraggingRef.current) {
        const current = getCurrentAudioTime();
        const duration = getAudioDuration();
        const pct = duration > 0 ? Math.min(100, Math.max(0, (current / duration) * 100)) : 0;

        if (clipRectRef.current) {
          clipRectRef.current.setAttribute('width', (pct * 10).toFixed(1));
        }

        if (beadRef.current) {
          const yPct = getExactZigzagYPercent(pct);
          beadRef.current.style.left = `${pct}%`;
          beadRef.current.style.top = `${yPct}%`;
        }

        const curSec = Math.floor(current);
        if (curSec !== lastSecRef.current) {
          lastSecRef.current = curSec;
          if (currentTimeTextRef.current) {
            currentTimeTextRef.current.textContent = formatTime(current);
          }
        }

        const durSec = Math.floor(duration);
        if (durSec !== lastDurSecRef.current) {
          lastDurSecRef.current = durSec;
          if (durationTextRef.current) {
            durationTextRef.current.textContent = formatTime(duration);
          }
        }
      }

      rafRef.current = requestAnimationFrame(updateProgress);
    };

    rafRef.current = requestAnimationFrame(updateProgress);

    return () => {
      isMounted = false;
      if (rafRef.current) cancelAnimationFrame(rafRef.current);
    };
  }, []);

  const getProgressFromClientX = (clientX: number) => {
    if (!containerRef.current) return { percent: 0, time: 0, duration: 0 };
    const rect = containerRef.current.getBoundingClientRect();
    if (rect.width <= 0) return { percent: 0, time: 0, duration: 0 };

    const clickX = Math.max(0, Math.min(clientX - rect.left, rect.width));
    const percent = Math.min(100, Math.max(0, (clickX / rect.width) * 100));
    const duration = getAudioDuration();
    const time = duration > 0 ? (percent / 100) * duration : 0;
    return { percent, time, duration };
  };

  const handlePointerDown = (e: React.PointerEvent<HTMLDivElement>) => {
    const duration = getAudioDuration();
    if (duration <= 0) return;

    (e.target as HTMLElement).setPointerCapture?.(e.pointerId);
    isDraggingRef.current = true;

    const { percent, time } = getProgressFromClientX(e.clientX);

    if (clipRectRef.current) {
      clipRectRef.current.setAttribute('width', (percent * 10).toFixed(1));
    }
    if (beadRef.current) {
      beadRef.current.style.left = `${percent}%`;
      beadRef.current.style.top = `${getExactZigzagYPercent(percent)}%`;
      beadRef.current.style.transform = 'translate(-50%, -50%) scale(1.3)';
    }
    if (currentTimeTextRef.current) {
      currentTimeTextRef.current.textContent = formatTime(time);
    }
    onSeek(time);
  };

  const handlePointerMove = (e: React.PointerEvent<HTMLDivElement>) => {
    const { percent, time, duration } = getProgressFromClientX(e.clientX);

    if (isDraggingRef.current) {
      if (clipRectRef.current) {
        clipRectRef.current.setAttribute('width', (percent * 10).toFixed(1));
      }
      if (beadRef.current) {
        beadRef.current.style.left = `${percent}%`;
        beadRef.current.style.top = `${getExactZigzagYPercent(percent)}%`;
      }
      if (currentTimeTextRef.current) {
        currentTimeTextRef.current.textContent = formatTime(time);
      }
      if (duration > 0) {
        onSeek(time);
      }
    } else {
      if (hoverClipRectRef.current) {
        hoverClipRectRef.current.setAttribute('width', (percent * 10).toFixed(1));
      }
      if (hoverTooltipRef.current) {
        hoverTooltipRef.current.style.left = `${percent}%`;
        hoverTooltipRef.current.style.opacity = '1';
        hoverTooltipRef.current.textContent = formatTime(time);
      }
    }
  };

  const handlePointerUp = (e: React.PointerEvent<HTMLDivElement>) => {
    if (isDraggingRef.current) {
      (e.target as HTMLElement).releasePointerCapture?.(e.pointerId);
      isDraggingRef.current = false;

      if (beadRef.current) {
        beadRef.current.style.transform = 'translate(-50%, -50%) scale(1)';
      }
      const { time, duration } = getProgressFromClientX(e.clientX);
      if (duration > 0) {
        onSeek(time);
      }
    }
  };

  const handlePointerLeave = () => {
    if (!isDraggingRef.current) {
      if (hoverClipRectRef.current) {
        hoverClipRectRef.current.setAttribute('width', '0');
      }
      if (hoverTooltipRef.current) {
        hoverTooltipRef.current.style.opacity = '0';
      }
    }
  };

  return (
    <div className={`w-full flex items-center gap-3 select-none ${className}`}>
      {/* Current Time Display */}
      <span
        ref={currentTimeTextRef}
        className="text-[11px] font-mono font-medium text-zinc-400 w-9 text-right tracking-tight shrink-0 select-none"
      >
        0:00
      </span>

      {/* Interactive Zigzag Waveform Track Container */}
      <div
        ref={containerRef}
        onPointerDown={handlePointerDown}
        onPointerMove={handlePointerMove}
        onPointerUp={handlePointerUp}
        onPointerCancel={handlePointerUp}
        onPointerLeave={handlePointerLeave}
        className="relative flex-1 h-6 flex items-center cursor-pointer group py-1 touch-none"
        role="slider"
        aria-label="Seek track"
      >
        {/* SVG Zigzag Waveform */}
        <div className="w-full h-full relative overflow-visible">
          <svg
            viewBox="0 0 1000 20"
            preserveAspectRatio="none"
            className="w-full h-full overflow-visible"
          >
            <defs>
              {/* Studio gradient across progress */}
              <linearGradient id={`zigzag-grad-${uniqueId}`} x1="0%" y1="0%" x2="100%" y2="0%">
                <stop offset="0%" stopColor="var(--color-primary, #ffffff)" />
                <stop offset="100%" stopColor="#ffffff" />
              </linearGradient>

              {/* Progress Clipping Rectangle (direct 60fps GPU attribute updates) */}
              <clipPath id={`zigzag-clip-${uniqueId}`}>
                <rect
                  ref={clipRectRef}
                  x="0"
                  y="0"
                  width="0"
                  height="20"
                />
              </clipPath>

              {/* Hover Position Clipping Rectangle */}
              <clipPath id={`zigzag-hover-clip-${uniqueId}`}>
                <rect
                  ref={hoverClipRectRef}
                  x="0"
                  y="0"
                  width="0"
                  height="20"
                />
              </clipPath>
            </defs>

            {/* 1. Inactive/Background Zigzag Path */}
            <path
              d={STATIC_ZIGZAG_PATH}
              fill="none"
              stroke="rgba(255, 255, 255, 0.14)"
              strokeWidth="2.2"
              strokeLinecap="round"
              strokeLinejoin="round"
              className="group-hover:stroke-white/25 transition-colors duration-200"
            />

            {/* 2. Hover Scrub Ghost Path */}
            <path
              d={STATIC_ZIGZAG_PATH}
              fill="none"
              stroke="rgba(255, 255, 255, 0.4)"
              strokeWidth="2.4"
              strokeLinecap="round"
              strokeLinejoin="round"
              clipPath={`url(#zigzag-hover-clip-${uniqueId})`}
            />

            {/* 3. Active Filled Zigzag Path */}
            <path
              d={STATIC_ZIGZAG_PATH}
              fill="none"
              stroke={`url(#zigzag-grad-${uniqueId})`}
              strokeWidth="2.5"
              strokeLinecap="round"
              strokeLinejoin="round"
              clipPath={`url(#zigzag-clip-${uniqueId})`}
            />
          </svg>

          {/* 4. Sleek Precision Playhead Bead (Accurately rides the zigzag waveform line at 60fps) */}
          <div
            ref={beadRef}
            className="absolute pointer-events-none z-20 will-change-[left,top]"
            style={{
              left: '0%',
              top: '50%',
              transform: 'translate(-50%, -50%) scale(1)',
            }}
          >
            <div className="w-1.5 h-1.5 rotate-45 rounded-[0.5px] bg-white border border-black/30 shadow-sm transition-transform duration-150 group-hover:scale-125" />
          </div>

          {/* 5. Hover Timestamp Tooltip */}
          <div
            ref={hoverTooltipRef}
            className="absolute -top-7 -translate-x-1/2 pointer-events-none px-2 py-0.5 rounded-md bg-zinc-900/95 border border-white/10 text-[10px] font-mono text-zinc-300 shadow-lg backdrop-blur-md z-30 opacity-0 transition-opacity duration-150"
            style={{ left: '0%' }}
          >
            0:00
          </div>
        </div>
      </div>

      {/* Total Duration Display */}
      <span
        ref={durationTextRef}
        className="text-[11px] font-mono font-medium text-zinc-400 w-9 text-left tracking-tight shrink-0 select-none"
      >
        0:00
      </span>
    </div>
  );
};
