import React, { useEffect, useId, useRef, useState } from 'react';
import { getLatestAuroTelemetry } from '../../hooks/useAuroAudioTap';
import { LyricStyleProps } from '../types';
import { useLyricsStyleStore } from '../useLyricsStyleStore';

export const LiquidMorphStyle: React.FC<LyricStyleProps> = ({
  timeline,
  activeSnapshot,
  onSeek,
  className,
  trackTitle,
}) => {
  const cinemaFullscreen = useLyricsStyleStore((s) => s.cinemaFullscreen);
  const { isInstrumental, activeLine } = activeSnapshot;

  const filterRawId = useId().replace(/:/g, '');
  const mercuryFilterId = `melo-molten-chrome-${filterRawId}`;

  const textBoxRef = useRef<HTMLDivElement | null>(null);
  const blurRef = useRef<SVGFEGaussianBlurElement | null>(null);
  const turbRef = useRef<SVGFETurbulenceElement | null>(null);
  const dispRef = useRef<SVGFEDisplacementMapElement | null>(null);

  const morphEnvelopeRef = useRef<{ startTime: number; active: boolean }>({
    startTime: 0,
    active: false,
  });

  const targetText = isInstrumental
    ? 'Instrumental'
    : activeLine?.text || timeline.lines[0]?.text || trackTitle || '';

  const [displayed, setDisplayed] = useState<{
    text: string;
    startMs: number;
    key: number;
    phase: 'visible' | 'melting_out' | 'snapping_in';
  }>({
    text: targetText,
    startMs: activeLine?.startMs || 0,
    key: 0,
    phase: 'visible',
  });

  const latestRef = useRef({ text: targetText, startMs: activeLine?.startMs || 0 });
  latestRef.current = { text: targetText, startMs: activeLine?.startMs || 0 };

  // True gooey metaball melt (~420ms) between solo lyric lines
  useEffect(() => {
    setDisplayed((prev) => {
      if (prev.text === targetText) return prev;
      morphEnvelopeRef.current = { startTime: performance.now(), active: true };
      if (!prev.text) {
        return {
          text: targetText,
          startMs: activeLine?.startMs || 0,
          key: prev.key + 1,
          phase: 'snapping_in',
        };
      }
      return { ...prev, phase: 'melting_out' };
    });

    const swapTimer = setTimeout(() => {
      const latest = latestRef.current;
      setDisplayed((prev) => {
        if (prev.text === latest.text && prev.phase === 'visible') return prev;
        return {
          text: latest.text,
          startMs: latest.startMs,
          key: prev.key + 1,
          phase: 'snapping_in',
        };
      });
    }, 190);

    const settleTimer = setTimeout(() => {
      setDisplayed((prev) => ({ ...prev, phase: 'visible' }));
    }, 430);

    return () => {
      clearTimeout(swapTimer);
      clearTimeout(settleTimer);
    };
  }, [targetText, activeLine?.startMs]);

  // Continuous 60fps molten mercury ripple + bass-reactive displacement + 420ms melt curve
  useEffect(() => {
    let running = true;
    let rafId = 0;
    const prevNow = { v: performance.now() };
    let smoothBeat = 0;
    let smoothBass = 0;
    let fluidClock = 0;

    const tick = (now: number) => {
      if (!running) return;
      rafId = requestAnimationFrame(tick);

      const dt = Math.min((now - prevNow.v) / 1000, 0.05);
      prevNow.v = now;
      fluidClock += dt;

      const telemetry = getLatestAuroTelemetry();
      const beatTarget = telemetry.isPlaying ? telemetry.beat : 0;
      const bassTarget = telemetry.isPlaying ? telemetry.bass : 0;

      smoothBeat += (beatTarget - smoothBeat) * Math.min(1, dt * 12);
      smoothBass += (bassTarget - smoothBass) * Math.min(1, dt * 10);

      // Gently undulate turbulence frequency at 60fps so mercury surface shimmers continuously
      const freqX = 0.011 + Math.sin(fluidClock * 1.15) * 0.0035;
      const freqY = 0.036 + Math.cos(fluidClock * 0.85) * 0.012;
      if (turbRef.current) {
        turbRef.current.setAttribute(
          'baseFrequency',
          `${freqX.toFixed(4)} ${freqY.toFixed(4)}`
        );
      }

      // Compute 420ms gooey melt envelope (blur + displacement swell on line switch)
      let morphBell = 0;
      if (morphEnvelopeRef.current.active) {
        const elapsed = now - morphEnvelopeRef.current.startTime;
        const duration = 420;
        if (elapsed >= duration) {
          morphEnvelopeRef.current.active = false;
          morphBell = 0;
        } else {
          const p = Math.max(0, Math.min(1, elapsed / duration));
          const s = Math.sin(p * Math.PI);
          morphBell = s * s;
        }
      }

      const blurVal = morphBell * 10.2;
      if (blurRef.current) {
        blurRef.current.setAttribute('stdDeviation', blurVal.toFixed(2));
      }

      // Keep subtle organic liquid-surface displacement active even at rest (~2.6px)
      const dispScale = 2.6 + smoothBass * 3.8 + smoothBeat * 2.2 + morphBell * 14.0;
      if (dispRef.current) {
        dispRef.current.setAttribute('scale', dispScale.toFixed(2));
      }

      if (textBoxRef.current) {
        const subtleScale =
          1 + smoothBeat * 0.035 + smoothBass * 0.022 + Math.sin(fluidClock * 1.7) * 0.008;
        const gentleLift = Math.sin(fluidClock * 1.25) * 2.4 - smoothBass * 2.8;
        textBoxRef.current.style.transform = `translate3d(0px, ${gentleLift.toFixed(
          2
        )}px, 0px) scale(${subtleScale.toFixed(4)})`;
      }
    };

    rafId = requestAnimationFrame(tick);
    return () => {
      running = false;
      cancelAnimationFrame(rafId);
    };
  }, []);

  const lyricPhaseStyle: React.CSSProperties =
    displayed.phase === 'melting_out'
      ? {
          opacity: 0,
          transform: 'scale(1.14, 0.82)',
          transition: 'opacity 185ms ease-in, transform 190ms cubic-bezier(0.4, 0, 0.8, 0.6)',
        }
      : {
          opacity: 1,
          transform: 'scale(1, 1)',
          transition:
            'opacity 220ms cubic-bezier(0.22, 1, 0.36, 1), transform 240ms cubic-bezier(0.22, 1, 0.36, 1)',
        };

  const typographySize = cinemaFullscreen
    ? 'text-3xl md:text-5xl'
    : 'text-xl md:text-3xl';

  const chromeSweepStyle: React.CSSProperties = {
    backgroundImage:
      'linear-gradient(108deg, #94A3B8 0%, #E2E8F0 20%, #FFFFFF 38%, #CBD5E1 54%, #64748B 68%, #F8FAFC 84%, #94A3B8 100%)',
    backgroundSize: '240% 100%',
    animation: 'meloMoltenChromeSweep 5.5s ease-in-out infinite',
    WebkitBackgroundClip: 'text',
    backgroundClip: 'text',
    WebkitTextFillColor: 'transparent',
    filter: 'drop-shadow(0 6px 20px rgba(0, 0, 0, 0.55))',
  };

  return (
    <div
      className={`w-full h-full flex items-center justify-center relative overflow-hidden select-none bg-transparent ${
        cinemaFullscreen ? 'px-8 py-8' : 'px-4 py-4'
      } ${className || ''}`}
      style={{ fontFamily: "'Inter', 'SF Pro Display', system-ui, sans-serif" }}
    >
      <style>{`
        @keyframes meloMoltenChromeSweep {
          0% { background-position: 0% 50%; }
          50% { background-position: 100% 50%; }
          100% { background-position: 0% 50%; }
        }
      `}</style>

      {/* Inline SVG Molten Chrome (Gooey Metaball + Living Surface Turbulence) */}
      <svg className="absolute w-0 h-0 pointer-events-none" aria-hidden>
        <defs>
          <filter
            id={mercuryFilterId}
            x="-22%"
            y="-45%"
            width="144%"
            height="190%"
            colorInterpolationFilters="sRGB"
          >
            <feGaussianBlur ref={blurRef} in="SourceGraphic" stdDeviation="0" result="blur" />
            <feColorMatrix
              in="blur"
              mode="matrix"
              values="1 0 0 0 0  0 1 0 0 0  0 0 1 0 0  0 0 0 20 -8"
              result="goo"
            />
            <feComposite in="SourceGraphic" in2="goo" operator="atop" result="composited" />
            <feTurbulence
              ref={turbRef}
              type="fractalNoise"
              baseFrequency="0.0110 0.0360"
              numOctaves="2"
              seed="3"
              result="rippleNoise"
            />
            <feDisplacementMap
              ref={dispRef}
              in="composited"
              in2="rippleNoise"
              scale="2.6"
              xChannelSelector="R"
              yChannelSelector="G"
            />
          </filter>
        </defs>
      </svg>

      {/* Solo-Line Living Liquid-Mercury Stage */}
      <div
        className="relative z-10 w-full max-w-[840px] flex items-center justify-center px-4 py-8"
        style={{ filter: `url(#${mercuryFilterId})` }}
      >
        <div
          ref={textBoxRef}
          className="will-change-transform flex flex-col items-center justify-center"
        >
          <div
            key={displayed.key}
            onClick={() => displayed.startMs >= 0 && onSeek?.(displayed.startMs / 1000)}
            className="flex flex-col items-center cursor-pointer"
            style={lyricPhaseStyle}
          >
            <span
              className={`inline-block text-center font-extrabold tracking-tight leading-tight px-4 pt-2 pb-0.5 ${typographySize}`}
              style={chromeSweepStyle}
            >
              {displayed.text}
            </span>

            {/* Subtle Molten Silver Baseline Reflection */}
            <span
              aria-hidden
              className={`pointer-events-none inline-block text-center font-extrabold tracking-tight leading-tight px-4 ${typographySize}`}
              style={{
                ...chromeSweepStyle,
                filter: 'blur(1.8px)',
                opacity: 0.22,
                transform: 'scaleY(-0.5) translateY(8px)',
                maskImage: 'linear-gradient(to top, rgba(0,0,0,0.9) 0%, transparent 78%)',
                WebkitMaskImage:
                  'linear-gradient(to top, rgba(0,0,0,0.9) 0%, transparent 78%)',
              }}
            >
              {displayed.text}
            </span>
          </div>
        </div>
      </div>
    </div>
  );
};
