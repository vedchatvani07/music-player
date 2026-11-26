'use client';

import React, { useEffect, useRef } from 'react';
import { getAudioAnalyser } from '../../hooks/useAudioPlayer';
import { usePlayerStore } from '../../store/usePlayerStore';
import { colorToRgba } from '../../lib/themePalettes';

/** Helper to add alpha to rgb(r, g, b) strings */
export function addAlpha(rgbStr: string, alpha: number) {
  if (rgbStr.startsWith('rgb(')) {
    return rgbStr.replace('rgb(', 'rgba(').replace(')', `, ${alpha})`);
  }
  return rgbStr;
}

interface AudioVisualizerCanvasProps {
  mode: 'waves' | 'bars' | 'radial';
  isPlaying?: boolean;
  className?: string;
  centerRadiusRatio?: number;
}

export function AudioVisualizerCanvas({
  mode,
  isPlaying = true,
  className = '',
  centerRadiusRatio,
}: AudioVisualizerCanvasProps) {
  const canvasRef = useRef<HTMLCanvasElement | null>(null);
  const animFrameId = useRef<number | null>(null);
  const phaseRef = useRef<number>(0);
  const peaksRef = useRef<number[]>([]);
  const { dominantColors } = usePlayerStore();

  // Keep colorsRef always synchronized with Zustand so the RAF render loop never stales
  const colorsRef = useRef(dominantColors);
  useEffect(() => {
    colorsRef.current = dominantColors;
  }, [dominantColors]);

  const ratioRef = useRef(centerRadiusRatio);
  useEffect(() => {
    ratioRef.current = centerRadiusRatio;
  }, [centerRadiusRatio]);

  const isPlayingRef = useRef(isPlaying);
  useEffect(() => {
    isPlayingRef.current = isPlaying;
  }, [isPlaying]);

  useEffect(() => {
    const canvas = canvasRef.current;
    if (!canvas) return;
    const ctx = canvas.getContext('2d');
    if (!ctx) return;

    let width = (canvas.width = canvas.offsetWidth * window.devicePixelRatio || 800);
    let height = (canvas.height = canvas.offsetHeight * window.devicePixelRatio || 400);

    const handleResize = () => {
      if (!canvas) return;
      width = canvas.width = canvas.offsetWidth * window.devicePixelRatio || 800;
      height = canvas.height = canvas.offsetHeight * window.devicePixelRatio || 400;
    };
    window.addEventListener('resize', handleResize);

    const bufferLength = 128;
    const freqData = new Uint8Array(bufferLength);
    const timeData = new Uint8Array(bufferLength);

    const render = () => {
      animFrameId.current = requestAnimationFrame(render);
      const analyser = getAudioAnalyser();
      const activeIsPlaying = isPlayingRef.current;

      if (analyser && activeIsPlaying) {
        analyser.getByteFrequencyData(freqData);
        analyser.getByteTimeDomainData(timeData);
      } else {
        // Ambient harmonic breathing wave so visualizers stay mesmerizingly alive even when idle
        const t = phaseRef.current;
        for (let i = 0; i < bufferLength; i++) {
          const harmonic = Math.sin(t * 1.8 + i * 0.18) * 0.5 + 0.5;
          const decay = Math.max(0, 1 - i / (bufferLength * 0.75));
          freqData[i] = Math.round(harmonic * 85 * decay);
          timeData[i] = Math.round(128 + Math.sin(t * 2 + i * 0.12) * 22);
        }
      }

      ctx.clearRect(0, 0, width, height);
      phaseRef.current += 0.02;

      // Calculate bass power for reactive glow
      let bassSum = 0;
      for (let i = 0; i < 12; i++) {
        bassSum += freqData[i];
      }
      const bassAvg = bassSum / 12 / 255; // 0 to 1

      // Read current live colors (guaranteed fresh on every single frame)
      const liveColors = colorsRef.current || usePlayerStore.getState().dominantColors;

      if (mode === 'waves') {
        renderAuroraWaves(ctx, width, height, timeData, freqData, phaseRef.current, bassAvg, liveColors, activeIsPlaying);
      } else if (mode === 'bars') {
        renderGlassBars(ctx, width, height, freqData, peaksRef, bassAvg, liveColors, activeIsPlaying);
      } else if (mode === 'radial') {
        renderRadialPulse(ctx, width, height, freqData, bassAvg, phaseRef.current, liveColors, ratioRef.current, activeIsPlaying);
      }
    };

    render();

    return () => {
      if (animFrameId.current) cancelAnimationFrame(animFrameId.current);
      window.removeEventListener('resize', handleResize);
    };
  }, [mode]);

  return (
    <canvas
      ref={canvasRef}
      className={`w-full h-full block ${className}`}
      style={{ display: 'block' }}
    />
  );
}

/** 1. Aurora Sine Waves */
function renderAuroraWaves(
  ctx: CanvasRenderingContext2D,
  width: number,
  height: number,
  timeData: Uint8Array,
  freqData: Uint8Array,
  phase: number,
  bass: number,
  colors: [string, string] | null,
  isPlaying: boolean
) {
  const midY = height * 0.55;
  const c1 = colors ? addAlpha(colors[0], 0.5) : 'rgba(240, 245, 255, 0.4)';
  const c2 = colors ? addAlpha(colors[0], 0.02) : 'rgba(240, 245, 255, 0.01)';
  const c3 = colors ? addAlpha(colors[1], 0.45) : 'rgba(200, 225, 255, 0.35)';
  const c4 = colors ? addAlpha(colors[1], 0.02) : 'rgba(200, 225, 255, 0.01)';
  const c5 = colors ? addAlpha(colors[0], 0.35) : 'rgba(180, 210, 255, 0.25)';
  const c6 = colors ? addAlpha(colors[0], 0.01) : 'rgba(180, 210, 255, 0.01)';

  const layers = [
    {
      color1: c1,
      color2: c2,
      speed: 1.0,
      amp: (height * 0.22) * (0.5 + bass * 0.8),
      freqMult: 1.0,
    },
    {
      color1: c3,
      color2: c4,
      speed: 1.3,
      amp: (height * 0.18) * (0.4 + bass * 0.7),
      freqMult: 1.4,
    },
    {
      color1: c5,
      color2: c6,
      speed: 0.8,
      amp: (height * 0.15) * (0.3 + bass * 0.6),
      freqMult: 0.8,
    },
  ];

  ctx.globalCompositeOperation = 'screen';

  layers.forEach((layer) => {
    ctx.beginPath();
    ctx.moveTo(0, height);

    const step = width / (timeData.length - 1);

    for (let i = 0; i < timeData.length; i++) {
      const x = i * step;
      const normalizedTime = (timeData[i] - 128) / 128; // -1 to 1
      const normalizedFreq = (freqData[i] || 0) / 255;
      const audioActivity = Math.max(normalizedFreq, isPlaying ? 0.2 : 0.08);

      const sine = Math.sin(phase * layer.speed + (i / timeData.length) * Math.PI * 3 * layer.freqMult);
      const displacement = (normalizedTime * 0.6 + sine * 0.4) * layer.amp * (0.4 + audioActivity * 0.6);
      const y = midY + displacement;

      if (i === 0) {
        ctx.lineTo(x, y);
      } else {
        const prevX = (i - 1) * step;
        const prevTime = (timeData[i - 1] - 128) / 128;
        const prevFreq = (freqData[i - 1] || 0) / 255;
        const prevAudio = Math.max(prevFreq, isPlaying ? 0.2 : 0.08);
        const prevSine = Math.sin(phase * layer.speed + ((i - 1) / timeData.length) * Math.PI * 3 * layer.freqMult);
        const prevY = midY + (prevTime * 0.6 + prevSine * 0.4) * layer.amp * (0.4 + prevAudio * 0.6);

        const cx = (prevX + x) / 2;
        const cy = (prevY + y) / 2;
        ctx.quadraticCurveTo(prevX, prevY, cx, cy);
      }
    }

    ctx.lineTo(width, height);
    ctx.closePath();

    const grad = ctx.createLinearGradient(0, midY - layer.amp, 0, height);
    grad.addColorStop(0, layer.color1);
    grad.addColorStop(1, layer.color2);

    ctx.fillStyle = grad;
    ctx.fill();

    // Luminous top stroke
    ctx.lineWidth = 2.5 * window.devicePixelRatio;
    ctx.strokeStyle = layer.color1.replace(/0\.\d+\)/, '0.85)');
    ctx.stroke();
  });

  ctx.globalCompositeOperation = 'source-over';
}

/** 2. Glass Spectrum Bars */
function renderGlassBars(
  ctx: CanvasRenderingContext2D,
  width: number,
  height: number,
  freqData: Uint8Array,
  peaksRef: React.MutableRefObject<number[]>,
  bass: number,
  colors: [string, string] | null,
  isPlaying: boolean
) {
  const barCount = 48;
  const spacing = 4 * window.devicePixelRatio;
  const totalSpacing = spacing * (barCount - 1);
  const barWidth = Math.max(3, (width - totalSpacing - 40 * window.devicePixelRatio) / barCount);
  const startX = (width - (barCount * barWidth + totalSpacing)) / 2;
  const baseY = height * 0.68;
  const maxHeight = height * 0.45;

  if (peaksRef.current.length !== barCount) {
    peaksRef.current = new Array(barCount).fill(0);
  }

  for (let i = 0; i < barCount; i++) {
    // Distribute logarithmic-like indices
    const dataIdx = Math.floor(Math.pow(i / barCount, 1.4) * (freqData.length - 1));
    const audioVal = (freqData[dataIdx] || 0) / 255;
    const idleVal = (Math.sin(i * 0.25 + (peaksRef.current[i] || 0) * 0.1) * 0.5 + 0.5) * 0.08;
    const val = Math.max(audioVal, isPlaying ? idleVal : idleVal * 0.5);
    const barHeight = Math.max(4 * window.devicePixelRatio, val * maxHeight);

    const x = startX + i * (barWidth + spacing);
    const y = baseY - barHeight;

    // Peak decay
    if (barHeight > peaksRef.current[i]) {
      peaksRef.current[i] = barHeight;
    } else {
      peaksRef.current[i] = Math.max(0, peaksRef.current[i] - 1.2 * window.devicePixelRatio);
    }
    const peakY = baseY - peaksRef.current[i];

    // Pillar gradient
    const grad = ctx.createLinearGradient(x, y, x, baseY);
    grad.addColorStop(0, colors ? addAlpha(colors[1], 0.95) : 'rgba(255, 255, 255, 0.95)');
    grad.addColorStop(0.5, colors ? addAlpha(colors[0], 0.9) : 'rgba(210, 230, 255, 0.85)');
    grad.addColorStop(1, colors ? addAlpha(colors[0], 0.15) : 'rgba(210, 230, 255, 0.15)');

    ctx.fillStyle = grad;
    roundRect(ctx, x, y, barWidth, barHeight, barWidth / 2);
    ctx.fill();

    // Floating peak cap
    ctx.fillStyle = '#ffffff';
    roundRect(ctx, x, peakY - 3 * window.devicePixelRatio, barWidth, 2.5 * window.devicePixelRatio, 1);
    ctx.fill();

    // Mirrored glassy reflection beneath
    const reflHeight = barHeight * 0.35;
    const reflGrad = ctx.createLinearGradient(x, baseY, x, baseY + reflHeight);
    reflGrad.addColorStop(0, colors ? addAlpha(colors[0], 0.25) : 'rgba(255, 255, 255, 0.2)');
    reflGrad.addColorStop(1, colors ? addAlpha(colors[0], 0.0) : 'rgba(255, 255, 255, 0.0)');

    ctx.fillStyle = reflGrad;
    roundRect(ctx, x, baseY + 2 * window.devicePixelRatio, barWidth, reflHeight, barWidth / 2);
    ctx.fill();
  }
}

/** 3. Cosmic Vinyl Pulse */
function renderRadialPulse(
  ctx: CanvasRenderingContext2D,
  width: number,
  height: number,
  freqData: Uint8Array,
  bass: number,
  phase: number,
  colors: [string, string] | null,
  centerRadiusRatio?: number,
  isPlaying?: boolean
) {
  const centerX = width / 2;
  const centerY = height / 2;
  const minDim = Math.min(width, height);
  // Default ratio: 0.28 for seamless alignment with centered vinyl disc
  const ratio = centerRadiusRatio ?? 0.28;
  const baseRadius = minDim * ratio * (1 + bass * 0.12);
  const spokeCount = 72;

  // Resolve dynamic theme colors (album art for chameleon, theme colors for other themes)
  const themeAccent = typeof document !== 'undefined' ? getComputedStyle(document.documentElement).getPropertyValue('--color-primary').trim() || '#38bdf8' : '#38bdf8';
  const themeGlow = typeof document !== 'undefined' ? getComputedStyle(document.documentElement).getPropertyValue('--primary-glow').trim() || 'rgba(56, 189, 248, 0.5)' : 'rgba(56, 189, 248, 0.5)';
  const c1 = colors ? colors[0] : themeAccent;
  const c2 = colors ? colors[1] : themeGlow;

  // Luminous cosmic shockwaves (reacts to bass and breathes rhythmically)
  const waveIntensity = bass > 0.3 ? bass : (Math.sin(phase * 2) * 0.5 + 0.5) * 0.35;
  const shock1 = baseRadius * (1.08 + Math.sin(phase * 3) * 0.14);
  const shock2 = baseRadius * (1.25 + Math.cos(phase * 2) * 0.18);

  ctx.beginPath();
  ctx.arc(centerX, centerY, shock1, 0, Math.PI * 2);
  ctx.lineWidth = 2 * window.devicePixelRatio;
  ctx.strokeStyle = colorToRgba(c1, Math.max(0.08, 0.45 * waveIntensity));
  ctx.stroke();

  ctx.beginPath();
  ctx.arc(centerX, centerY, shock2, 0, Math.PI * 2);
  ctx.lineWidth = 1.5 * window.devicePixelRatio;
  ctx.strokeStyle = colorToRgba(c2, Math.max(0.04, 0.3 * waveIntensity));
  ctx.stroke();

  // Cosmic Nebula Ambient Glow behind vinyl
  const nebulaGrad = ctx.createRadialGradient(
    centerX,
    centerY,
    baseRadius * 0.3,
    centerX,
    centerY,
    baseRadius * 1.5
  );
  nebulaGrad.addColorStop(0, colorToRgba(c1, 0.4));
  nebulaGrad.addColorStop(0.5, colorToRgba(c2, 0.2));
  nebulaGrad.addColorStop(1, 'rgba(0, 0, 0, 0)');

  ctx.fillStyle = nebulaGrad;
  ctx.beginPath();
  ctx.arc(centerX, centerY, baseRadius * 1.5, 0, Math.PI * 2);
  ctx.fill();

  // Radial frequency spikes with vivid gradients and rounded caps
  for (let i = 0; i < spokeCount; i++) {
    const angle = (i / spokeCount) * Math.PI * 2 + phase * 0.18;
    const dataIdx = Math.floor((i / spokeCount) * (freqData.length / 2));
    const audioVal = (freqData[dataIdx] || 0) / 255;
    const idlePulse = (Math.sin(phase * 2.8 + i * 0.32) * 0.5 + 0.5) * 0.35;
    const activeVal = isPlaying ? Math.max(audioVal, idlePulse) : idlePulse;
    const spokeLen = Math.max(8 * window.devicePixelRatio, minDim * 0.24 * activeVal);

    const x1 = centerX + Math.cos(angle) * baseRadius;
    const y1 = centerY + Math.sin(angle) * baseRadius;
    const x2 = centerX + Math.cos(angle) * (baseRadius + spokeLen);
    const y2 = centerY + Math.sin(angle) * (baseRadius + spokeLen);

    const spikeGrad = ctx.createLinearGradient(x1, y1, x2, y2);
    spikeGrad.addColorStop(0, colorToRgba(c1, 0.95));
    spikeGrad.addColorStop(0.65, colorToRgba(c2, 0.9));
    spikeGrad.addColorStop(1, 'rgba(255, 255, 255, 0.98)');

    ctx.beginPath();
    ctx.moveTo(x1, y1);
    ctx.lineTo(x2, y2);
    ctx.strokeStyle = spikeGrad;
    ctx.lineWidth = 2.8 * window.devicePixelRatio;
    ctx.lineCap = 'round';
    ctx.stroke();
  }
}

/** Helper to draw rounded rectangle on canvas */
function roundRect(
  ctx: CanvasRenderingContext2D,
  x: number,
  y: number,
  w: number,
  h: number,
  r: number
) {
  if (w < 2 * r) r = w / 2;
  if (h < 2 * r) r = h / 2;
  ctx.beginPath();
  ctx.moveTo(x + r, y);
  ctx.arcTo(x + w, y, x + w, y + h, r);
  ctx.arcTo(x + w, y + h, x, y + h, r);
  ctx.arcTo(x, y + h, x, y, r);
  ctx.arcTo(x, y, x + w, y, r);
  ctx.closePath();
}
