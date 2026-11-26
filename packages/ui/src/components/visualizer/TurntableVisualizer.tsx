'use client';

import React, { useEffect, useRef } from 'react';
import { motion } from 'framer-motion';
import { useUIStore } from '../../store/useUIStore';
import { getCurrentAudioTime, getAudioDuration, getAudioAnalyser } from '../../hooks/useAudioPlayer';
import { Disc3 } from 'lucide-react';

interface TurntableVisualizerProps {
  coverUrl: string;
  isPlaying: boolean;
  trackKey?: string;
}

export function TurntableVisualizer({
  coverUrl,
  isPlaying,
  trackKey = 'turntable-disc',
}: TurntableVisualizerProps) {
  const areAnimationsEnabled = useUIStore((s) => s.areAnimationsEnabled);
  const animKey = areAnimationsEnabled ? `gramophone-${trackKey}` : 'gramophone-static';

  const discRef = useRef<HTMLDivElement>(null);
  const spindleGlowRef = useRef<HTMLDivElement>(null);
  const isPlayingRef = useRef(isPlaying);
  isPlayingRef.current = isPlaying;

  // Real-Time Audio Reactive Frequency Glow on Center Spindle Hub
  useEffect(() => {
    if (!isPlaying) {
      if (spindleGlowRef.current) {
        spindleGlowRef.current.style.boxShadow = 'none';
      }
      return;
    }

    let rafId = 0;
    const analyser = getAudioAnalyser();
    const freqData = analyser ? new Uint8Array(analyser.frequencyBinCount) : null;

    const pulse = () => {
      let bassEnergy = 0;
      if (analyser && freqData) {
        analyser.getByteFrequencyData(freqData);
        let sum = 0;
        for (let i = 0; i < 6; i++) {
          sum += freqData[i];
        }
        bassEnergy = sum / (6 * 255);
      } else {
        bassEnergy = 0.35 + 0.25 * Math.sin(Date.now() / 240);
      }

      if (spindleGlowRef.current) {
        const spread = Math.round(10 + bassEnergy * 26);
        const opacity = (0.28 + bassEnergy * 0.65).toFixed(2);
        spindleGlowRef.current.style.boxShadow = `0 0 ${spread}px ${Math.round(spread * 0.45)}px var(--color-primary, rgba(245, 158, 11, ${opacity}))`;
      }
      rafId = requestAnimationFrame(pulse);
    };

    rafId = requestAnimationFrame(pulse);
    return () => cancelAnimationFrame(rafId);
  }, [isPlaying]);

  // Direct-DOM 60/120fps Motor Inertia Loop (0 React re-renders, 0 CSS keyframe snaps)
  useEffect(() => {
    let rafId = 0;
    let angle = 0;
    let velocity = isPlayingRef.current ? 105 : 0; // degrees per second (33.3 RPM feel)
    const targetSpeed = 105;
    let lastTime = performance.now();

    const tick = (now: number) => {
      if (document.visibilityState === 'hidden') {
        lastTime = now;
        rafId = requestAnimationFrame(tick);
        return;
      }

      const dt = Math.min(0.06, (now - lastTime) / 1000);
      lastTime = now;

      const target = isPlayingRef.current ? targetSpeed : 0;
      // Smooth exponential motor spin-up (rate 5.5) and physical friction spin-down (rate 3.8)
      const accelRate = isPlayingRef.current ? 5.5 : 3.8;
      velocity += (target - velocity) * Math.min(1, dt * accelRate);

      if (velocity > 0.08) {
        angle = (angle + velocity * dt) % 360;
        if (discRef.current) {
          discRef.current.style.transform = `rotate3d(0, 0, 1, ${angle.toFixed(2)}deg)`;
        }
      }

      rafId = requestAnimationFrame(tick);
    };

    rafId = requestAnimationFrame(tick);
    return () => cancelAnimationFrame(rafId);
  }, [animKey]);

  // Compute live tonearm angle from playback progress (14deg outer edge -> 25deg inner groove)
  const [armPlayAngle, setArmPlayAngle] = React.useState(15);
  useEffect(() => {
    if (!isPlaying) return;
    const updateArm = () => {
      const dur = getAudioDuration();
      const cur = getCurrentAudioTime();
      if (dur > 0) {
        const pct = Math.max(0, Math.min(1, cur / dur));
        setArmPlayAngle(14 + pct * 11);
      }
    };
    updateArm();
    const id = setInterval(updateArm, 2000);
    return () => clearInterval(id);
  }, [isPlaying, trackKey]);

  return (
    <div
      key={animKey}
      className="relative w-64 h-60 sm:w-80 sm:h-64 mx-auto flex items-center justify-center select-none pointer-events-none transform-gpu"
    >
      {/* ── STAGE 1: The Physical Album Cover Jacket Sleeve (Left Side) ── */}
      <motion.div
        initial={
          areAnimationsEnabled
            ? { x: -32, y: 0, scale: 0.94, rotate: -3, opacity: 1 }
            : { x: -85, y: 6, scale: 0.78, rotate: -8, opacity: 0.45 }
        }
        animate={
          areAnimationsEnabled
            ? {
                x: [-32, -42, -86],
                y: [0, -2, 6],
                scale: [0.94, 0.95, 0.78],
                rotate: [-3, -5, -8],
                opacity: [1, 1, 0.45],
              }
            : { x: -85, y: 6, scale: 0.78, rotate: -8, opacity: 0.45 }
        }
        transition={
          areAnimationsEnabled
            ? {
                duration: 1.05,
                times: [0, 0.35, 1],
                ease: [0.22, 1, 0.36, 1],
              }
            : { duration: 0 }
        }
        className="absolute w-44 h-44 sm:w-48 sm:h-48 rounded-xl overflow-hidden border border-white/25 shadow-2xl bg-zinc-900 z-10 transform-gpu will-change-transform"
        style={{
          borderLeft: '4px solid rgba(255,255,255,0.28)',
        }}
      >
        {coverUrl ? (
          <img
            src={coverUrl.replace('1200x1200bb', '600x600bb')}
            alt="Album Jacket"
            referrerPolicy="no-referrer"
            className="w-full h-full object-cover"
          />
        ) : (
          <div className="w-full h-full flex items-center justify-center bg-zinc-900">
            <Disc3 className="w-10 h-10 text-zinc-600" />
          </div>
        )}
        <div
          className="absolute inset-0 pointer-events-none"
          style={{
            background:
              'linear-gradient(135deg, rgba(255,255,255,0.18) 0%, transparent 45%, rgba(0,0,0,0.35) 100%)',
          }}
        />
        <div className="absolute right-0 top-1/2 -translate-y-1/2 w-2.5 h-8 rounded-l-full bg-black/85 border-l border-y border-white/20" />
      </motion.div>

      {/* ── STAGE 2: The Turntable Platter Base (Center-Right) ── */}
      <div className="relative w-56 h-56 sm:w-64 sm:h-64 flex items-center justify-center z-20 translate-x-4 sm:translate-x-6">
        {/* Brushed Metal Platter Ring */}
        <div className="absolute w-[88%] h-[88%] rounded-full bg-gradient-to-br from-zinc-700 via-zinc-900 to-black border-4 border-zinc-800 shadow-2xl flex items-center justify-center">
          <div className="w-[94%] h-[94%] rounded-full bg-zinc-950/90 flex items-center justify-center">
            <div className="w-3 h-3 rounded-full bg-amber-400/80 border border-white/40" />
          </div>
        </div>

        {/* ── STAGE 3: The Grooved Vinyl Record (Extracts from Sleeve -> Lands on Platter) ── */}
        <motion.div
          initial={
            areAnimationsEnabled
              ? { x: -120, y: 0, scale: 0.8, rotate: -110 }
              : false
          }
          animate={{ x: 0, y: 0, scale: 1, rotate: 0 }}
          transition={
            areAnimationsEnabled
              ? {
                  delay: 0.14,
                  type: 'spring',
                  stiffness: 135,
                  damping: 19,
                  mass: 0.9,
                }
              : { duration: 0 }
          }
          className="w-[86%] h-[86%] rounded-full relative flex items-center justify-center z-20 transform-gpu will-change-transform"
        >
          {/* Motor Inertia Driven Record Surface */}
          <div
            ref={discRef}
            className="w-full h-full rounded-full relative flex items-center justify-center transform-gpu will-change-transform"
            style={{
              contain: 'paint',
              background:
                'repeating-radial-gradient(circle at 50% 50%, rgba(255,255,255,0.045) 0px, rgba(255,255,255,0.045) 1px, transparent 1px, transparent 4px), radial-gradient(circle at 50% 50%, #1c1917 0%, #0c0a09 100%)',
              boxShadow: '0 12px 30px rgba(0,0,0,0.75)',
              border: '1px solid rgba(255,255,255,0.15)',
            }}
          >
            <div className="absolute inset-0 rounded-full bg-gradient-to-tr from-transparent via-white/10 to-transparent pointer-events-none" />

            {/* Center Vinyl Label (Album Art) */}
            <div className="w-[36%] h-[36%] rounded-full overflow-hidden border-[3px] border-zinc-800 relative flex items-center justify-center bg-zinc-900">
              {coverUrl ? (
                <img
                  src={coverUrl.replace('1200x1200bb', '600x600bb')}
                  alt="Album Art"
                  referrerPolicy="no-referrer"
                  className="w-full h-full object-cover scale-105 select-none pointer-events-none"
                  loading="eager"
                  decoding="async"
                />
              ) : (
                <div className="w-full h-full bg-zinc-800" />
              )}
              {/* Audio Reactive Frequency Spindle Hub */}
              <div 
                ref={spindleGlowRef}
                className="absolute w-3.5 h-3.5 bg-zinc-950 rounded-full border border-white/40 z-10 transition-shadow duration-75" 
              />
            </div>
          </div>
        </motion.div>

        {/* ── STAGE 4: The Tonearm (Parked at -32deg -> Lowers onto Grooves & Tracks Progress) ── */}
        <motion.div
          className="absolute top-[8%] right-[4%] w-[15%] h-[65%] transform-gpu origin-[50%_15%] z-30 will-change-transform"
          initial={areAnimationsEnabled ? { rotate: -32 } : false}
          animate={{ rotate: isPlaying ? armPlayAngle : -32 }}
          transition={
            areAnimationsEnabled
              ? {
                  type: 'spring',
                  stiffness: 60,
                  damping: 15,
                  mass: 0.95,
                  delay: isPlaying ? 0.72 : 0,
                }
              : { duration: 0.2 }
          }
        >
          <div className="absolute top-0 right-0 w-8 h-8 sm:w-10 sm:h-10 bg-[conic-gradient(from_0deg,#3f3f46,#71717a,#27272a,#71717a,#3f3f46)] rounded-full border-[1.5px] border-zinc-400 shadow-lg flex items-center justify-center translate-x-1/4 -translate-y-1/4">
            <div className="w-4 h-4 sm:w-5 sm:h-5 bg-gradient-to-br from-zinc-800 to-black rounded-full border border-zinc-500 flex items-center justify-center">
              <div className="w-1.5 h-1.5 bg-zinc-400 rounded-full" />
            </div>
          </div>
          <div className="absolute top-[10%] right-[30%] w-1.5 sm:w-2 h-[80%] bg-gradient-to-r from-zinc-200 via-zinc-400 to-zinc-500 rounded-full shadow-md transform rotate-[-2deg]" />
          <div className="absolute bottom-[-5%] right-[10%] w-5 h-8 sm:w-6 sm:h-10 bg-gradient-to-b from-zinc-700 to-zinc-900 rounded-t-sm rounded-b-md border-t-2 border-zinc-400 border-x border-b border-zinc-800 shadow-lg transform rotate-[25deg] flex justify-center">
            <div className="absolute bottom-0 w-1 h-2 bg-gradient-to-b from-amber-400 to-transparent translate-y-1 rounded-full" />
          </div>
        </motion.div>
      </div>
    </div>
  );
}
