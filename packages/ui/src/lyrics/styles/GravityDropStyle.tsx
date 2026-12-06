import React, { useEffect, useMemo, useRef, useState } from 'react';
import { resolveActiveAuroColors } from '../../hooks/useAuroAudioTap';
import { useAuroStore } from '../../store/useAuroStore';
import { usePlayerStore } from '../../store/usePlayerStore';
import { LyricStyleProps } from '../types';
import { useLyricsStyleStore } from '../useLyricsStyleStore';

interface PhysicsWordBody {
  id: string;
  text: string;
  y: number;
  vy: number;
  angle: number;
  angularVel: number;
  delayMs: number;
  hasFloor: boolean;
  settled: boolean;
}

interface ExitingWordLine {
  id: string;
  bodies: PhysicsWordBody[];
}

export const GravityDropStyle: React.FC<LyricStyleProps> = ({
  timeline,
  activeSnapshot,
  onSeek,
  className,
  trackTitle,
}) => {
  const cinemaFullscreen = useLyricsStyleStore((s) => s.cinemaFullscreen);
  const { activeLineIndex, activeWordIndex, lineProgress, isInstrumental, activeLine } =
    activeSnapshot;

  const displayLine = activeLine || timeline.lines[0] || null;
  const activeWords = useMemo(() => {
    if (isInstrumental) return ['Instrumental'];
    if (!displayLine) return trackTitle ? [trackTitle] : [];
    return displayLine.words && displayLine.words.length > 0
      ? displayLine.words.map((w) => w.text)
      : displayLine.text.split(/\s+/).filter(Boolean);
  }, [displayLine, isInstrumental, trackTitle]);

  const activeBodiesRef = useRef<PhysicsWordBody[]>([]);
  const activeSpanRefs = useRef<Array<HTMLSpanElement | null>>([]);
  const exitingLinesRef = useRef<ExitingWordLine[]>([]);
  const exitingSpanRefs = useRef<Map<string, HTMLSpanElement | null>>(new Map());
  const floorGlowRef = useRef<HTMLDivElement | null>(null);
  const impactGlowValRef = useRef<number>(0);
  const spawnTimeRef = useRef<number>(performance.now());
  const prevLineKeyRef = useRef<string>('');

  const [renderVersion, setRenderVersion] = useState(0);
  const [exitingSnapshots, setExitingSnapshots] = useState<ExitingWordLine[]>([]);

  const lineKey = `${activeLineIndex}:${displayLine?.id || activeWords.join('_')}`;

  useEffect(() => {
    if (lineKey === prevLineKeyRef.current) return;

    if (activeBodiesRef.current.length > 0) {
      const fallingBodies = activeBodiesRef.current.map((b, idx) => ({
        ...b,
        hasFloor: false,
        settled: false,
        vy: Math.max(40, b.vy + 80 + idx * 14),
        angularVel: (idx % 2 === 0 ? 1 : -1) * (20 + (idx % 4) * 5),
      }));
      const exitBatch: ExitingWordLine = {
        id: `exit-${Date.now()}-${Math.random().toString(36).slice(2, 6)}`,
        bodies: fallingBodies,
      };
      exitingLinesRef.current = [...exitingLinesRef.current, exitBatch];
      setExitingSnapshots([...exitingLinesRef.current]);
    }

    prevLineKeyRef.current = lineKey;
    spawnTimeRef.current = performance.now();

    const spawnOffsetBase = cinemaFullscreen ? -155 : -122;
    activeBodiesRef.current = activeWords.map((word, idx) => ({
      id: `act-${lineKey}-${idx}`,
      text: word,
      y: spawnOffsetBase - (idx % 3) * 18,
      vy: 0,
      angle: (idx % 2 === 0 ? -1 : 1) * (4.5 + (idx % 3) * 1.5),
      angularVel: 0,
      delayMs: idx * 45,
      hasFloor: true,
      settled: false,
    }));
    activeSpanRefs.current = new Array(activeWords.length).fill(null);
    setRenderVersion((v) => v + 1);
  }, [lineKey, activeWords, cinemaFullscreen]);

  // Locked 60fps 2D rigid-body simulation + subtle floor impact flash
  useEffect(() => {
    let running = true;
    let rafId = 0;
    let prevNow = performance.now();
    const GRAVITY = 2400;
    const RESTITUTION = 0.38;

    const tick = (now: number) => {
      if (!running) return;
      rafId = requestAnimationFrame(tick);

      const dt = Math.min((now - prevNow) / 1000, 0.045);
      prevNow = now;
      const elapsedMs = now - spawnTimeRef.current;

      impactGlowValRef.current = Math.max(0, impactGlowValRef.current - dt * 3.4);

      const activeList = activeBodiesRef.current;
      for (let i = 0; i < activeList.length; i++) {
        const b = activeList[i];
        const span = activeSpanRefs.current[i];

        if (elapsedMs < b.delayMs) {
          if (span) {
            span.style.transform = `translate3d(0px, ${b.y.toFixed(1)}px, 0) rotate(${b.angle.toFixed(2)}deg)`;
            span.style.opacity = '0';
          }
          continue;
        }

        if (!b.settled) {
          b.vy += GRAVITY * dt;
          b.y += b.vy * dt;

          if (b.hasFloor && b.y >= 0) {
            b.y = 0;
            if (b.vy > 85) {
              impactGlowValRef.current = Math.min(1, impactGlowValRef.current + Math.min(0.75, b.vy / 720));
              b.vy = -b.vy * RESTITUTION;
              b.angle *= 0.42;
            } else {
              b.vy = 0;
              b.angle = 0;
              b.settled = true;
            }
          } else if (b.y < 0) {
            b.angle += (0 - b.angle) * Math.min(1, dt * 6);
          }
        }

        if (span) {
          span.style.opacity = '1';
          span.style.transform = `translate3d(0px, ${b.y.toFixed(1)}px, 0) rotate(${b.angle.toFixed(2)}deg)`;
        }
      }

      if (floorGlowRef.current) {
        const [accentHex] = resolveActiveAuroColors(
          useAuroStore.getState(),
          usePlayerStore.getState().currentTrack
        );
        const flash = impactGlowValRef.current;
        floorGlowRef.current.style.opacity = (0.14 + flash * 0.86).toFixed(2);
        floorGlowRef.current.style.background = `linear-gradient(90deg, transparent 0%, ${accentHex} 50%, transparent 100%)`;
        floorGlowRef.current.style.boxShadow = flash > 0.05 ? `0 0 ${Math.round(12 + flash * 16)}px ${accentHex}` : 'none';
      }

      if (exitingLinesRef.current.length > 0) {
        let removedAny = false;
        const maxBottomY = cinemaFullscreen ? 280 : 210;
        const kept: ExitingWordLine[] = [];

        for (const batch of exitingLinesRef.current) {
          let allExited = true;
          for (const b of batch.bodies) {
            b.vy += GRAVITY * dt;
            b.y += b.vy * dt;
            b.angle += b.angularVel * dt;

            if (b.y < maxBottomY) {
              allExited = false;
            }
            const span = exitingSpanRefs.current.get(b.id);
            if (span) {
              const fade = Math.max(0, 1 - Math.max(0, b.y) / maxBottomY);
              span.style.opacity = fade.toFixed(2);
              span.style.transform = `translate3d(0px, ${b.y.toFixed(1)}px, 0) rotate(${b.angle.toFixed(2)}deg)`;
            }
          }
          if (allExited) {
            removedAny = true;
            for (const b of batch.bodies) {
              exitingSpanRefs.current.delete(b.id);
            }
          } else {
            kept.push(batch);
          }
        }

        if (removedAny) {
          exitingLinesRef.current = kept;
          setExitingSnapshots(kept);
        }
      }
    };

    rafId = requestAnimationFrame(tick);
    return () => {
      running = false;
      cancelAnimationFrame(rafId);
    };
  }, [cinemaFullscreen]);

  const isWordSynced = timeline.mode === 'word_synced';
  const activeWordCursor = activeWords.length
    ? isWordSynced
      ? Math.max(0, Math.min(activeWords.length - 1, activeWordIndex))
      : Math.max(0, Math.min(activeWords.length - 1, Math.floor(lineProgress * activeWords.length)))
    : 0;

  return (
    <div
      className={`w-full h-full flex items-center justify-center relative overflow-hidden select-none ${
        cinemaFullscreen ? 'bg-transparent px-8 py-8' : 'bg-transparent px-4 py-4'
      } ${className || ''}`}
      style={{ fontFamily: "'Inter', 'SF Pro Display', system-ui, sans-serif" }}
    >
      {/* Solo-Line Gravity Stage with Top & Bottom Fade Mask */}
      <div
        className="relative w-full max-w-[820px] h-full flex flex-col items-center justify-center overflow-hidden"
        style={{
          maskImage: 'linear-gradient(to bottom, transparent 0%, black 14%, black 80%, transparent 100%)',
          WebkitMaskImage:
            'linear-gradient(to bottom, transparent 0%, black 14%, black 80%, transparent 100%)',
        }}
      >
        {/* Floor-Dropped Exiting Words */}
        {exitingSnapshots.map((batch) => (
          <div
            key={batch.id}
            className="pointer-events-none absolute inset-x-4 flex flex-wrap items-center justify-center gap-x-[0.34em] gap-y-2"
          >
            {batch.bodies.map((b) => (
              <span
                key={b.id}
                ref={(el) => {
                  if (el) exitingSpanRefs.current.set(b.id, el);
                  else exitingSpanRefs.current.delete(b.id);
                }}
                className={`inline-block font-bold tracking-tight text-white/80 will-change-transform ${
                  cinemaFullscreen ? 'text-3xl md:text-5xl' : 'text-xl md:text-3xl'
                }`}
              >
                {b.text}
              </span>
            ))}
          </div>
        ))}

        {/* Active Dropping Words */}
        <div
          key={renderVersion}
          onClick={() => displayLine && onSeek?.(displayLine.startMs / 1000)}
          className="relative z-10 flex flex-wrap items-center justify-center gap-x-[0.34em] gap-y-2 px-4 cursor-pointer"
        >
          {activeBodiesRef.current.map((b, idx) => {
            const isPastOrCurrent = idx <= activeWordCursor;
            const isActiveWord = idx === activeWordCursor;
            return (
              <span
                key={b.id}
                ref={(el) => {
                  activeSpanRefs.current[idx] = el;
                }}
                className={`inline-block font-bold tracking-tight will-change-transform transition-colors duration-150 ${
                  cinemaFullscreen ? 'text-3xl md:text-5xl' : 'text-xl md:text-3xl'
                } ${
                  isActiveWord
                    ? 'text-white'
                    : isPastOrCurrent
                      ? 'text-white/90'
                      : 'text-white/55'
                }`}
              >
                {b.text}
              </span>
            );
          })}
        </div>

        {/* Baseline Floor Impact Glow Bar */}
        <div
          ref={floorGlowRef}
          aria-hidden
          className="w-56 h-[1.5px] rounded-full mt-4 transition-opacity duration-75"
          style={{ opacity: 0.14 }}
        />
      </div>
    </div>
  );
};
