import React, { useEffect, useRef } from 'react';
import { LyricStyleProps } from '../types';
import { getLatestAuroTelemetry } from '../../hooks/useAuroAudioTap';

export const ShipStyle: React.FC<LyricStyleProps> = ({
  activeSnapshot,
  className,
}) => {
  const { activeCluster, activeWordIndex, isInstrumental, gapProgress } = activeSnapshot;
  const stageRef = useRef<HTMLDivElement | null>(null);
  const waterCanvasRef = useRef<HTMLCanvasElement | null>(null);
  const bobOffsetRef = useRef<number>(0);

  // 1. Gentle living ocean swell water canvas (Dark obsidian, subtle white/slate crests)
  useEffect(() => {
    let animId: number;
    let isRunning = true;

    const renderWater = (now: number) => {
      if (!isRunning) return;
      animId = requestAnimationFrame(renderWater);

      const canvas = waterCanvasRef.current;
      if (!canvas) return;
      const ctx = canvas.getContext('2d');
      if (!ctx) return;

      const rect = canvas.getBoundingClientRect();
      const dpr = window.devicePixelRatio || 1;
      const w = rect.width;
      const h = rect.height;

      if (canvas.width !== w * dpr || canvas.height !== h * dpr) {
        canvas.width = w * dpr;
        canvas.height = h * dpr;
      }

      ctx.save();
      ctx.scale(dpr, dpr);
      ctx.clearRect(0, 0, w, h);

      const sec = now / 1000;
      const telemetry = getLatestAuroTelemetry();
      const energyMod = 1.0 + (telemetry?.energy || 0) * 0.45;

      // Draw 3 layered translucent ocean swells across lower half
      const waveConfigs = [
        // Back wave
        {
          baseY: h * 0.38,
          amp: 9 * energyMod,
          freq: 0.007,
          speed: 0.65,
          strokeColor: 'rgba(255, 255, 255, 0.08)',
          fillColor: 'rgba(255, 255, 255, 0.02)',
          lineWidth: 1.0,
        },
        // Mid wave
        {
          baseY: h * 0.52,
          amp: 13 * energyMod,
          freq: 0.009,
          speed: -0.9,
          strokeColor: 'rgba(255, 255, 255, 0.12)',
          fillColor: 'rgba(255, 255, 255, 0.035)',
          lineWidth: 1.2,
        },
        // Fore wave (main waterline crest)
        {
          baseY: h * 0.68,
          amp: 16 * energyMod,
          freq: 0.011,
          speed: 1.15,
          strokeColor: 'rgba(255, 255, 255, 0.16)',
          fillColor: 'rgba(255, 255, 255, 0.05)',
          lineWidth: 1.6,
        },
      ];

      waveConfigs.forEach((cfg) => {
        ctx.beginPath();
        ctx.moveTo(0, h);
        ctx.lineTo(0, cfg.baseY);

        for (let x = 0; x <= w; x += 6) {
          const y =
            cfg.baseY +
            Math.sin(x * cfg.freq + sec * cfg.speed) * cfg.amp +
            Math.cos(x * cfg.freq * 0.5 - sec * 0.4) * (cfg.amp * 0.35);
          ctx.lineTo(x, y);
        }

        ctx.lineTo(w, h);
        ctx.closePath();

        ctx.fillStyle = cfg.fillColor;
        ctx.fill();

        ctx.strokeStyle = cfg.strokeColor;
        ctx.lineWidth = cfg.lineWidth;
        ctx.stroke();
      });

      ctx.restore();
    };

    animId = requestAnimationFrame(renderWater);
    return () => {
      isRunning = false;
      cancelAnimationFrame(animId);
    };
  }, []);

  // 2. Cohesive Tilted Ship Deck / Horizon Plane Sway (rotateZ -5deg, pitch 8..14deg, yaw -8..+8deg)
  useEffect(() => {
    let rafId: number;
    let isRunning = true;

    const animateDeck = (now: number) => {
      if (!isRunning) return;
      rafId = requestAnimationFrame(animateDeck);

      if (!stageRef.current) return;
      const sec = now / 1000;
      const telemetry = getLatestAuroTelemetry();

      const yaw = Math.sin(sec * 0.22) * 7.5; // -8..+8 deg
      const pitch = 11 + Math.cos(sec * 0.18) * 3.0; // 8..14 deg ocean swell
      const roll = -5 + Math.sin(sec * 0.14) * 1.5; // -5 deg nominal ship list
      const zSway = Math.sin(sec * 0.26) * 12 + (telemetry?.energy || 0) * 18;

      // Buoyant water bobbing for active words
      bobOffsetRef.current = Math.sin(sec * 1.8) * 5.5;

      stageRef.current.style.transform = `rotateZ(${roll}deg) rotateX(${pitch}deg) rotateY(${yaw}deg) translateZ(${zSway}px)`;
    };

    rafId = requestAnimationFrame(animateDeck);
    return () => {
      isRunning = false;
      cancelAnimationFrame(rafId);
    };
  }, []);

  // Instrumental state
  if (isInstrumental) {
    return (
      <div className={`w-full h-full flex items-center justify-center ${className || ''}`}>
        <div className="flex items-center gap-3">
          {[0, 1, 2].map((idx) => {
            const phase = (gapProgress * 3 - idx + 3) % 3;
            const scale = 0.8 + Math.sin(phase * Math.PI) * 0.4;
            const opacity = 0.3 + Math.sin(phase * Math.PI) * 0.6;
            return (
              <div
                key={idx}
                className="w-3 h-3 rounded-full bg-white transition-all duration-300"
                style={{ transform: `scale(${scale})`, opacity }}
              />
            );
          })}
        </div>
      </div>
    );
  }

  if (!activeCluster || activeCluster.length === 0) {
    return null;
  }

  const bob = bobOffsetRef.current;

  return (
    <div
      className={`relative w-full h-full flex items-center justify-center overflow-hidden select-none ${
        className || ''
      }`}
      style={{ perspective: '1000px' }}
    >
      {/* ── 1. Living Ocean Water Canvas Surface ── */}
      <canvas
        ref={waterCanvasRef}
        className="absolute inset-0 w-full h-full pointer-events-none opacity-85 z-0"
      />

      {/* ── 2. Subtle Ocean Horizon Fog / Mist Gradient ── */}
      <div
        className="absolute inset-0 pointer-events-none z-[1]"
        style={{
          background:
            'linear-gradient(to top, rgba(9, 10, 14, 0.75) 0%, rgba(9, 10, 14, 0.15) 50%, rgba(9, 10, 14, 0.85) 100%)',
        }}
      />

      {/* ── 3. Cohesive Tilted Waterline Stage Container (Clean, Coherent Layout) ── */}
      <div
        ref={stageRef}
        className="relative z-10 flex flex-col items-center justify-center p-6 md:p-10 max-w-4xl transition-transform duration-100 ease-out will-change-transform"
        style={{ transformStyle: 'preserve-3d' }}
      >
        <div className="flex flex-col items-center gap-2.5 md:gap-4 w-full">
          {activeCluster.map((word) => {
            const isCurrent = word.wordIndex === activeWordIndex;
            const isPast = word.wordIndex < activeWordIndex;
            const isFuture = word.wordIndex > activeWordIndex;

            if (isFuture) return null;

            const isConnector = ['in', 'the', 'a', 'an', 'to', 'of', 'and', 'on', 'my', 'for'].includes(
              word.cleanText
            );

            // 3D Parallax: Active foreground (+45px), Past into mist (-90px)
            const zDepth = isCurrent ? 45 : -90;
            const layerOpacity = isCurrent ? 1.0 : 0.22;
            const layerBlur = isPast ? 'blur(2.2px)' : 'none';

            return (
              <div
                key={word.wordIndex}
                className="relative flex flex-col items-center transition-all duration-280 ease-out will-change-transform"
                style={{
                  transform: `translateZ(${zDepth}px) translateY(${
                    isCurrent ? `${bob}px` : '-12px'
                  })`,
                  opacity: layerOpacity,
                  filter: layerBlur,
                }}
              >
                {/* ── Typography on Tilted Waterline ── */}
                {word.isEmphatic ? (
                  /* Signature Crisp Solid White Cut-Out Badge */
                  <div className="relative inline-flex items-center my-1 animate-in zoom-in-95 duration-200">
                    <span className="inline-block px-4 py-1.5 rounded-[2px] bg-white text-[#090A0E] font-bold tracking-tight shadow-2xl text-[clamp(2.2rem,5.2vw,4.2rem)] leading-none">
                      {word.text}
                    </span>
                    <span className="absolute -right-2 top-0 bottom-0 w-[1px] bg-white/40" />
                  </div>
                ) : isConnector ? (
                  /* Elegant Expressive Serif Italic for Connectors */
                  <span className="inline-block font-serif italic text-white/85 tracking-wider text-[clamp(1.3rem,2.8vw,2.1rem)] leading-tight my-0.5">
                    {word.text}
                  </span>
                ) : (
                  /* Bold Clean Geometric Sans-Serif */
                  <span
                    className={`inline-block font-sans font-semibold tracking-tight leading-tight transition-all text-[clamp(2.0rem,4.6vw,3.6rem)] ${
                      isCurrent
                        ? 'text-white drop-shadow-[0_4px_24px_rgba(255,255,255,0.45)]'
                        : 'text-white/70'
                    }`}
                  >
                    {word.text}
                  </span>
                )}

                {/* ── Buoyant Bobbing & Liquid Inverted Reflection ── */}
                {isCurrent && (
                  <div
                    className="pointer-events-none select-none overflow-hidden mt-1 transition-opacity duration-300"
                    style={{
                      transform: 'scaleY(-0.55) translateY(-2px)',
                      opacity: 0.18,
                      filter: 'blur(2.5px)',
                      maskImage: 'linear-gradient(to top, rgba(0,0,0,1) 0%, rgba(0,0,0,0) 80%)',
                      WebkitMaskImage: 'linear-gradient(to top, rgba(0,0,0,1) 0%, rgba(0,0,0,0) 80%)',
                    }}
                  >
                    {word.isEmphatic ? (
                      <span className="inline-block px-4 py-1.5 rounded-[2px] bg-white text-[#090A0E] font-bold text-[clamp(2.2rem,5.2vw,4.2rem)] leading-none">
                        {word.text}
                      </span>
                    ) : isConnector ? (
                      <span className="inline-block font-serif italic text-white text-[clamp(1.3rem,2.8vw,2.1rem)] leading-tight">
                        {word.text}
                      </span>
                    ) : (
                      <span className="inline-block font-sans font-semibold text-white text-[clamp(2.0rem,4.6vw,3.6rem)] leading-tight">
                        {word.text}
                      </span>
                    )}
                  </div>
                )}
              </div>
            );
          })}
        </div>
      </div>
    </div>
  );
};
