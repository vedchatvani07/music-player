import React, { useEffect, useRef, useMemo } from 'react';
import { LyricStyleProps } from '../types';
import { usePlayerStore } from '../../store/usePlayerStore';
import { useAuroStore } from '../../store/useAuroStore';
import { resolveActiveAuroColors, getLatestAuroTelemetry } from '../../hooks/useAuroAudioTap';
import { useCoverColors } from '../../hooks/useCoverColors';
import { getSpiderManEra, SpiderManEra } from './spiderManEasterEgg';

interface WordNode {
  x: number;
  y: number;
  angle: number;
  radius: number;
  spokeIdx: number;
  text: string;
}

interface HalfLeg {
  segments: Array<[number, number]>; // Starting from shoulder/hip joint (x >= 0) to tip
  baseWidth: number;
  tipWidth: number;
}

interface EraEmblemSpec {
  head?: Array<[number, number]>; // Optional separate upper tech plate (used for MCU geometric gap)
  halfBody: Array<[number, number]>; // Right half profile from top tip (x=0) down to bottom tip (x=0)
  legs: HalfLeg[];
  sharpKnees?: boolean;
  dorsalRidge?: boolean;
}

const SPOKE_COUNT = 14;
// Deterministic subtle angular organic variance per spoke (rad)
const SPOKE_JITTER = [
  0.025, -0.032, 0.018, -0.022, 0.036, -0.015, 0.028,
  -0.026, 0.014, -0.035, 0.022, -0.019, 0.031, -0.024,
];
const RING_FRACS = [0.13, 0.25, 0.39, 0.54, 0.71, 0.89];

// Strictly half-profile silhouettes mirrored horizontally across x=0
const ERA_EMBLEMS: Record<SpiderManEra, EraEmblemSpec> = {
  // Default / TASM2: Sleek diamond head, narrow waist, sharp vertical abdomen, sweeping angular legs (preserved exact)
  tasm2: {
    halfBody: [
      [0, -18],
      [4.5, -13],
      [6.2, -7],
      [2.8, -3],
      [7.4, 4],
      [5.5, 16],
      [0, 32],
    ],
    legs: [
      { baseWidth: 2.3, tipWidth: 0.4, segments: [[5.2, -10.5], [13.5, -24], [10.5, -42]] },
      { baseWidth: 2.3, tipWidth: 0.4, segments: [[6.0, -7.5], [22.0, -18], [26.5, -36]] },
      { baseWidth: 2.4, tipWidth: 0.4, segments: [[6.4, -3.5], [25.0, 9], [28.0, 34]] },
      { baseWidth: 2.4, tipWidth: 0.4, segments: [[5.0, 0.5], [17.0, 17], [15.5, 45]] },
    ],
  },

  // Raimi (Tobey Maguire / Spider-Man 2): Broad, muscular diamond torso, arrowhead abdomen + dorsal ridge, wide-flaring aggressive spear legs
  raimi: {
    dorsalRidge: true,
    sharpKnees: true,
    halfBody: [
      [0, -19],
      [7.2, -13.5],
      [11.4, -6.5],
      [5.0, -1.5],
      [10.2, 6.0],
      [6.5, 19.0],
      [0, 39.0],
    ],
    legs: [
      { baseWidth: 3.6, tipWidth: 0.35, segments: [[8.5, -10.5], [21.5, -26.0], [15.5, -45.5]] },
      { baseWidth: 3.5, tipWidth: 0.35, segments: [[10.5, -6.5], [32.0, -17.5], [36.5, -33.0]] },
      { baseWidth: 3.6, tipWidth: 0.35, segments: [[10.0, -2.0], [36.0, 6.0], [31.5, 34.0]] },
      { baseWidth: 3.6, tipWidth: 0.35, segments: [[6.8, 2.5], [25.5, 22.0], [18.5, 47.0]] },
    ],
  },

  // MCU (Tom Holland / Stark Tech Suit): Compact (~75% height) octagonal tech-plates with split seam + uniform 45/90 deg mechanical legs
  mcu: {
    head: [
      [0, -11.5],
      [4.5, -9.5],
      [5.5, -5.0],
      [2.6, -2.4],
      [0, -2.4],
    ],
    halfBody: [
      [0, 0.2],
      [4.8, 1.0],
      [6.6, 5.2],
      [5.0, 11.2],
      [0, 16.5],
    ],
    legs: [
      { baseWidth: 2.3, tipWidth: 2.1, segments: [[4.4, -7.2], [11.5, -14.3], [11.5, -22.0]] },
      { baseWidth: 2.3, tipWidth: 2.1, segments: [[5.2, -4.5], [16.5, -4.5], [20.5, -12.5]] },
      { baseWidth: 2.3, tipWidth: 2.1, segments: [[5.8, 2.2], [17.0, 2.2], [20.5, 11.0]] },
      { baseWidth: 2.3, tipWidth: 2.1, segments: [[4.6, 6.2], [12.0, 13.6], [12.0, 22.5]] },
    ],
  },

  // Spider-Verse (Miles Morales): Edgy, jagged street-art stencil core + whip-sharp spiking spray legs
  spiderverse: {
    sharpKnees: true,
    halfBody: [
      [0, -20.5],
      [3.8, -14.5],
      [8.2, -8.5],
      [2.2, -2.0],
      [8.8, 5.5],
      [3.5, 18.0],
      [0, 34.0],
    ],
    legs: [
      { baseWidth: 2.9, tipWidth: 0.25, segments: [[6.4, -10.5], [15.5, -28.0], [11.0, -47.0]] },
      { baseWidth: 2.8, tipWidth: 0.25, segments: [[7.5, -7.0], [28.0, -22.5], [39.5, -39.0]] },
      { baseWidth: 2.9, tipWidth: 0.25, segments: [[7.0, -2.5], [32.0, 8.0], [39.0, 31.0]] },
      { baseWidth: 2.9, tipWidth: 0.25, segments: [[4.5, 1.5], [21.5, 22.5], [15.0, 49.0]] },
    ],
  },
};

function drawTaperedSegment(
  ctx: CanvasRenderingContext2D,
  x1: number,
  y1: number,
  x2: number,
  y2: number,
  w1: number,
  w2: number
) {
  const dx = x2 - x1;
  const dy = y2 - y1;
  const len = Math.hypot(dx, dy);
  if (len < 0.001) return;
  const nx = -dy / len;
  const ny = dx / len;

  ctx.beginPath();
  ctx.moveTo(x1 + nx * w1 * 0.5, y1 + ny * w1 * 0.5);
  ctx.lineTo(x2 + nx * w2 * 0.5, y2 + ny * w2 * 0.5);
  ctx.lineTo(x2 - nx * w2 * 0.5, y2 - ny * w2 * 0.5);
  ctx.lineTo(x1 - nx * w1 * 0.5, y1 - ny * w1 * 0.5);
  ctx.closePath();
  ctx.fill();
}

function drawSymmetricPolygon(
  ctx: CanvasRenderingContext2D,
  rightPts: Array<[number, number]>,
  fillStyle: string | CanvasGradient,
  strokeHighlight: string | null,
  outlineWidth: number
) {
  ctx.fillStyle = fillStyle;
  ctx.beginPath();
  ctx.moveTo(rightPts[0][0], rightPts[0][1]);
  for (let i = 1; i < rightPts.length; i++) {
    ctx.lineTo(rightPts[i][0], rightPts[i][1]);
  }
  for (let i = rightPts.length - 1; i >= 0; i--) {
    if (i === rightPts.length - 1 && rightPts[i][0] === 0) continue;
    if (i === 0 && rightPts[i][0] === 0) continue;
    ctx.lineTo(-rightPts[i][0], rightPts[i][1]);
  }
  ctx.closePath();
  ctx.fill();

  if (strokeHighlight) {
    ctx.strokeStyle = strokeHighlight;
    ctx.lineWidth = outlineWidth;
    ctx.lineJoin = 'miter';
    ctx.stroke();
  }
}

function drawMirroredSpiderEmblem(
  ctx: CanvasRenderingContext2D,
  era: SpiderManEra,
  scale: number,
  fillStyle: string | CanvasGradient,
  strokeHighlight: string | null,
  outlineWidthOverride?: number
) {
  const spec = ERA_EMBLEMS[era];
  const outlineWidth = (outlineWidthOverride ?? 0.7) / Math.max(0.5, scale);

  ctx.save();
  ctx.scale(scale, scale);

  // Optional separate head plate (MCU stark-suit geometric gap)
  if (spec.head) {
    drawSymmetricPolygon(ctx, spec.head, fillStyle, strokeHighlight, outlineWidth);
  }

  // 1. Symmetric center torso polygon (right profile + mirrored left profile = zero seam)
  drawSymmetricPolygon(ctx, spec.halfBody, fillStyle, strokeHighlight, outlineWidth);

  // Optional crisp metallic center ridge (Raimi dorsal ridge)
  if (spec.dorsalRidge) {
    ctx.save();
    ctx.strokeStyle = 'rgba(255, 255, 255, 0.52)';
    ctx.lineWidth = 0.85 / Math.max(0.5, scale);
    ctx.beginPath();
    ctx.moveTo(0, -17.5);
    ctx.lineTo(0, 36.5);
    ctx.stroke();
    ctx.restore();
  }

  // 2. Strictly horizontally mirrored legs (left side = exact ctx.scale(-1, 1) copy of right side)
  const renderHalfLegs = () => {
    for (const leg of spec.legs) {
      const segs = leg.segments;
      const midW = (leg.baseWidth + leg.tipWidth) * 0.52;
      ctx.fillStyle = fillStyle;
      drawTaperedSegment(ctx, segs[0][0], segs[0][1], segs[1][0], segs[1][1], leg.baseWidth, midW);
      drawTaperedSegment(ctx, segs[1][0], segs[1][1], segs[2][0], segs[2][1], midW, leg.tipWidth);

      if (strokeHighlight && outlineWidthOverride && outlineWidthOverride > 1.0) {
        ctx.save();
        ctx.strokeStyle = strokeHighlight;
        ctx.lineWidth = outlineWidth;
        ctx.lineJoin = 'miter';
        ctx.beginPath();
        ctx.moveTo(segs[0][0], segs[0][1]);
        ctx.lineTo(segs[1][0], segs[1][1]);
        ctx.lineTo(segs[2][0], segs[2][1]);
        ctx.stroke();
        ctx.restore();
      }

      if (spec.sharpKnees) {
        ctx.beginPath();
        ctx.arc(segs[1][0], segs[1][1], midW * 0.44, 0, Math.PI * 2);
        ctx.fill();
      } else {
        ctx.beginPath();
        ctx.arc(segs[1][0], segs[1][1], midW * 0.48, 0, Math.PI * 2);
        ctx.fill();
      }
    }
  };

  renderHalfLegs();
  ctx.save();
  ctx.scale(-1, 1);
  renderHalfLegs();
  ctx.restore();

  ctx.restore();
}

function hexToRgbTuple(hex: string): [number, number, number] {
  const clean = (hex || '#FFFFFF').replace('#', '');
  if (clean.length === 3) {
    return [
      parseInt(clean[0] + clean[0], 16) || 255,
      parseInt(clean[1] + clean[1], 16) || 255,
      parseInt(clean[2] + clean[2], 16) || 255,
    ];
  }
  return [
    parseInt(clean.slice(0, 2), 16) || 255,
    parseInt(clean.slice(2, 4), 16) || 255,
    parseInt(clean.slice(4, 6), 16) || 255,
  ];
}

export const WebStyle: React.FC<LyricStyleProps> = ({
  activeSnapshot,
  trackTitle,
  trackArtist,
  trackAlbum,
  spiderManEra: propSpiderManEra,
  className,
}) => {
  const canvasRef = useRef<HTMLCanvasElement | null>(null);
  const playerTrack = usePlayerStore((s) => s.currentTrack);
  const auroState = useAuroStore();

  const effectiveTitle = trackTitle ?? playerTrack?.title;
  const effectiveArtist = trackArtist ?? playerTrack?.artist;
  const effectiveAlbum = trackAlbum ?? (playerTrack as any)?.album;
  const coverUrl = playerTrack?.albumArt || (playerTrack as any)?.thumbnail || '';
  const coverColors = useCoverColors(coverUrl);

  const detectedEra = useMemo<SpiderManEra | null>(
    () =>
      propSpiderManEra !== undefined
        ? propSpiderManEra
        : getSpiderManEra(effectiveTitle, effectiveArtist, effectiveAlbum),
    [propSpiderManEra, effectiveTitle, effectiveArtist, effectiveAlbum]
  );

  const isSpiderMan = detectedEra !== null;
  const spiderEra: SpiderManEra = detectedEra || 'tasm2';

  const activePalette = useMemo<[string, string]>(() => {
    if (isSpiderMan) return ['#E11D48', '#2563EB'];
    if (auroState.colorMode === 'custom') {
      return [auroState.customColor1, auroState.customColor2];
    }
    if (coverColors && coverColors[0]) {
      return coverColors;
    }
    return resolveActiveAuroColors(auroState, playerTrack);
  }, [isSpiderMan, auroState, coverColors, playerTrack]);

  // Keep reactive props in refs so 60-144Hz canvas RAF loop never restarts on wordProgress updates
  const snapshotRef = useRef(activeSnapshot);
  snapshotRef.current = activeSnapshot;

  const isSpiderManRef = useRef(isSpiderMan);
  isSpiderManRef.current = isSpiderMan;

  const eraRef = useRef<SpiderManEra>(spiderEra);
  eraRef.current = spiderEra;

  const paletteRef = useRef<[string, string]>(activePalette);
  paletteRef.current = activePalette;

  const prevLineIdRef = useRef<string | null>(null);
  const prevWordIndexRef = useRef<number>(-1);
  const fadeAlphaRef = useRef<number>(1.0);
  const pulseTravelRef = useRef<number>(1.0); // 0 -> 1 shot from center hub to active word node
  const vibrationAmpRef = useRef<number>(0);
  const spiderManBlendRef = useRef<number>(isSpiderMan ? 1 : 0);
  const glitchBurstRef = useRef<{ nextAt: number; until: number; shiftX: number }>({
    nextAt: 2.4,
    until: 0,
    shiftX: 0,
  });
  const lastTimeRef = useRef<number>(performance.now());

  useEffect(() => {
    let animId = 0;

    const render = (now: number) => {
      animId = requestAnimationFrame(render);
      const dt = Math.min(0.08, Math.max(0.001, (now - lastTimeRef.current) / 1000));
      lastTimeRef.current = now;

      const canvas = canvasRef.current;
      if (!canvas) return;
      const ctx = canvas.getContext('2d');
      if (!ctx) return;

      const dpr = Math.min(window.devicePixelRatio || 1, 2);
      const width = canvas.clientWidth;
      const height = canvas.clientHeight;
      if (width === 0 || height === 0) return;

      if (canvas.width !== Math.round(width * dpr) || canvas.height !== Math.round(height * dpr)) {
        canvas.width = Math.round(width * dpr);
        canvas.height = Math.round(height * dpr);
      }

      ctx.save();
      ctx.scale(dpr, dpr);

      const snapshot = snapshotRef.current;
      const { activeLine, activeWordIndex, wordProgress, isInstrumental } = snapshot;
      const spiderActive = isSpiderManRef.current;
      const era = eraRef.current;
      const [accentHex1, accentHex2] = paletteRef.current;
      const [r1, g1, b1] = hexToRgbTuple(accentHex1);
      const [r2, g2, b2] = hexToRgbTuple(accentHex2);

      // Smooth Spider-Man mood blend & audio telemetry
      spiderManBlendRef.current += ((spiderActive ? 1 : 0) - spiderManBlendRef.current) * Math.min(1, dt * 4);
      const smBlend = spiderManBlendRef.current;
      const telemetry = getLatestAuroTelemetry();
      const tSec = now / 1000;

      // Line transition fade-in
      const currentLineId = activeLine ? `${activeLine.startMs}-${activeLine.text}` : null;
      if (currentLineId !== prevLineIdRef.current) {
        prevLineIdRef.current = currentLineId;
        prevWordIndexRef.current = -1;
        fadeAlphaRef.current = 0;
      }
      fadeAlphaRef.current = Math.min(1, fadeAlphaRef.current + dt * 5.2);

      // Active word change -> fire silk light pulse from hub + brief spoke vibration
      if (activeWordIndex !== prevWordIndexRef.current && activeWordIndex >= 0) {
        prevWordIndexRef.current = activeWordIndex;
        pulseTravelRef.current = 0;
        vibrationAmpRef.current = 1.0;
      }
      pulseTravelRef.current = Math.min(1, pulseTravelRef.current + dt * 4.0);
      vibrationAmpRef.current = Math.max(0, vibrationAmpRef.current - dt * 2.3);

      const cx = width / 2;
      const cy = height / 2;
      const maxR = Math.hypot(cx, cy) * 1.05;
      const minDim = Math.min(width, height);

      // 1. Pitch-Black OLED Backdrop + Moody Center Hub Radial Vignette
      ctx.fillStyle = '#000000';
      ctx.fillRect(0, 0, width, height);

      const vigRadius = minDim * 0.56;
      const bgVig = ctx.createRadialGradient(cx, cy, 4, cx, cy, vigRadius);
      if (smBlend > 0.05) {
        const pulseGlow = 0.16 + telemetry.bass * 0.07 + telemetry.beat * 0.05;
        bgVig.addColorStop(0, `rgba(225, 29, 72, ${(pulseGlow * smBlend).toFixed(3)})`);
        bgVig.addColorStop(0.38, `rgba(153, 27, 27, ${(0.12 * smBlend).toFixed(3)})`);
        bgVig.addColorStop(1, 'rgba(0, 0, 0, 0)');
      } else {
        bgVig.addColorStop(0, `rgba(${r1}, ${g1}, ${b1}, 0.065)`);
        bgVig.addColorStop(0.45, `rgba(${r2}, ${g2}, ${b2}, 0.025)`);
        bgVig.addColorStop(1, 'rgba(0, 0, 0, 0)');
      }
      ctx.fillStyle = bgVig;
      ctx.fillRect(0, 0, width, height);

      // 2. Build 14 Organic Anchor Spokes
      const spokes: Array<{ angle: number; ux: number; uy: number }> = [];
      for (let i = 0; i < SPOKE_COUNT; i++) {
        const angle = (i / SPOKE_COUNT) * Math.PI * 2 - Math.PI / 2 + SPOKE_JITTER[i];
        spokes.push({ angle, ux: Math.cos(angle), uy: Math.sin(angle) });
      }

      // Compute Lyric Intersection Nodes on Mid/Outer Spiral Rings
      const words = activeLine?.words || [];
      const wordNodes: WordNode[] = [];
      let activeNode: WordNode | null = null;

      if (words.length > 0 && !isInstrumental) {
        const usableInnerR = Math.max(82, minDim * 0.18);
        const usableOuterR = Math.max(usableInnerR + 40, minDim * 0.40);

        for (let i = 0; i < words.length; i++) {
          const frac = (i + 0.5) / words.length;
          const spokeFloat = frac * SPOKE_COUNT;
          const spokeIdx = Math.floor(spokeFloat) % SPOKE_COUNT;
          const spoke = spokes[spokeIdx];

          // Pick a real spiral ring index so nodes visually sit on actual web intersections
          const ringChoice = i % 2 === 0 ? 4 : 3; // 0.71 or 0.54 of ring spread
          const baseRadius =
            usableInnerR +
            ((RING_FRACS[ringChoice] - 0.13) / 0.76) * (usableOuterR - usableInnerR);
          const radius = Math.min(Math.max(baseRadius, usableInnerR), Math.min(width, height) * 0.43);

          const node: WordNode = {
            x: cx + spoke.ux * radius,
            y: cy + spoke.uy * radius,
            angle: spoke.angle,
            radius,
            spokeIdx,
            text: words[i].text,
          };
          wordNodes.push(node);
          if (i === activeWordIndex) activeNode = node;
        }
      }

      // Precompute Spider-Verse Dimensional Glitch Burst timing (ONLY spiderverse + Spider-Man track)
      let spiderVerseGlitchX = 0;
      let spiderVerseGlitchY = 0;
      let showSpiderVerseGlitch = false;
      if (era === 'spiderverse' && spiderActive) {
        if (tSec >= glitchBurstRef.current.nextAt || (telemetry.beat > 0.56 && tSec > glitchBurstRef.current.until + 0.55)) {
          glitchBurstRef.current.until = tSec + 0.125;
          glitchBurstRef.current.nextAt = tSec + 1.85 + ((Math.sin(tSec * 19.3) + 1) * 0.55); // 1.85s - 2.95s
          const dir = Math.sin(tSec * 97.1) >= 0 ? 1 : -1;
          glitchBurstRef.current.shiftX = dir * (5.2 + Math.abs(Math.sin(tSec * 41)) * 2.6);
        }
        if (tSec <= glitchBurstRef.current.until) {
          showSpiderVerseGlitch = true;
          const oscillation = Math.sin(tSec * 120) >= 0 ? 1 : -0.7;
          spiderVerseGlitchX = glitchBurstRef.current.shiftX * oscillation;
          spiderVerseGlitchY = Math.cos(tSec * 85) * 1.5;
        }
      }

      // 3. Draw Radial Anchor Spokes (Hairline Silver-Grey fading smoothly into black edges)
      const spokeInnerR = Math.max(24, minDim * 0.045);
      for (let i = 0; i < SPOKE_COUNT; i++) {
        const sp = spokes[i];
        const isActiveSpoke = activeNode !== null && activeNode.spokeIdx === i;
        const isGlitchSpoke = showSpiderVerseGlitch && (i === 1 || i === 6 || i === 10);
        const vibOffset =
          isActiveSpoke && vibrationAmpRef.current > 0.01
            ? Math.sin(tSec * 52) * vibrationAmpRef.current * 2.2
            : 0;

        const perpX = -sp.uy;
        const perpY = sp.ux;
        const sx = cx + sp.ux * spokeInnerR;
        const sy = cy + sp.uy * spokeInnerR;
        const ex = cx + sp.ux * maxR;
        const ey = cy + sp.uy * maxR;
        const midX = cx + sp.ux * (minDim * 0.34) + perpX * vibOffset;
        const midY = cy + sp.uy * (minDim * 0.34) + perpY * vibOffset;

        const spokeGrad = ctx.createLinearGradient(sx, sy, ex, ey);
        if (isGlitchSpoke) {
          const glitchColor = i % 2 === 0 ? '6, 182, 212' : '225, 29, 72';
          spokeGrad.addColorStop(0, `rgba(${glitchColor}, 0.85)`);
          spokeGrad.addColorStop(0.5, `rgba(${glitchColor}, 0.42)`);
          spokeGrad.addColorStop(1, `rgba(${glitchColor}, 0)`);
        } else if (isActiveSpoke) {
          spokeGrad.addColorStop(0, smBlend > 0.5 ? 'rgba(225, 29, 72, 0.55)' : `rgba(${r1}, ${g1}, ${b1}, 0.52)`);
          spokeGrad.addColorStop(0.55, 'rgba(203, 213, 225, 0.28)');
          spokeGrad.addColorStop(1, 'rgba(203, 213, 225, 0)');
        } else {
          spokeGrad.addColorStop(0, 'rgba(203, 213, 225, 0.24)');
          spokeGrad.addColorStop(0.55, 'rgba(148, 163, 184, 0.14)');
          spokeGrad.addColorStop(1, 'rgba(148, 163, 184, 0)');
        }

        ctx.beginPath();
        ctx.moveTo(sx, sy);
        ctx.quadraticCurveTo(midX, midY, ex, ey);
        ctx.strokeStyle = spokeGrad;
        ctx.lineWidth = isGlitchSpoke ? 1.35 : isActiveSpoke ? 1.0 : 0.72;
        ctx.stroke();
      }

      // 4. Draw Concentric Catenary-Sagged Spiral Web Rings
      const ringBaseR = minDim * 0.53;
      for (let rIdx = 0; rIdx < RING_FRACS.length; rIdx++) {
        const ringR = RING_FRACS[rIdx] * ringBaseR;
        const outerFade = 1 - rIdx / (RING_FRACS.length + 0.8);
        const alpha = 0.08 + outerFade * 0.17;

        ctx.beginPath();
        for (let i = 0; i < SPOKE_COUNT; i++) {
          const s1 = spokes[i];
          const s2 = spokes[(i + 1) % SPOKE_COUNT];
          const p1x = cx + s1.ux * ringR;
          const p1y = cy + s1.uy * ringR;
          const p2x = cx + s2.ux * ringR;
          const p2y = cy + s2.uy * ringR;

          // Subtle angle bisecting with deterministic inward sag (catenary silk tension)
          let midAngle = (s1.angle + s2.angle) * 0.5;
          if (s2.angle < s1.angle) midAngle += Math.PI;
          const cellSag = 0.84 + ((i * 7 + rIdx * 3) % 5) * 0.012;
          const ctrlR = ringR * cellSag;
          const ctrlX = cx + Math.cos(midAngle) * ctrlR;
          const ctrlY = cy + Math.sin(midAngle) * ctrlR;

          if (i === 0) ctx.moveTo(p1x, p1y);
          ctx.quadraticCurveTo(ctrlX, ctrlY, p2x, p2y);
        }
        ctx.closePath();
        ctx.strokeStyle = `rgba(203, 213, 225, ${alpha.toFixed(3)})`;
        ctx.lineWidth = rIdx <= 1 ? 0.65 : 0.82;
        ctx.stroke();
      }

      // 5. Fast Thin Silk Light Pulse Shooting from Center Hub to Active Word Intersection
      if (activeNode) {
        const tPulse = pulseTravelRef.current;
        const headDist = Math.max(spokeInnerR, activeNode.radius * tPulse);
        const tailDist = Math.max(spokeInnerR, headDist - 64);
        const ux = Math.cos(activeNode.angle);
        const uy = Math.sin(activeNode.angle);

        const hx = cx + ux * headDist;
        const hy = cy + uy * headDist;
        const tx = cx + ux * tailDist;
        const ty = cy + uy * tailDist;

        const beamGrad = ctx.createLinearGradient(tx, ty, hx, hy);
        const pulseRgb = smBlend > 0.5 ? '225, 29, 72' : `${r1}, ${g1}, ${b1}`;
        const coreRgb = smBlend > 0.5 ? '96, 165, 250' : `${r2}, ${g2}, ${b2}`;
        beamGrad.addColorStop(0, `rgba(${pulseRgb}, 0)`);
        beamGrad.addColorStop(0.65, `rgba(${pulseRgb}, 0.85)`);
        beamGrad.addColorStop(1, `rgba(${coreRgb}, 1)`);

        ctx.save();
        ctx.beginPath();
        ctx.moveTo(tx, ty);
        ctx.lineTo(hx, hy);
        ctx.strokeStyle = beamGrad;
        ctx.lineWidth = 1.65;
        ctx.shadowColor = `rgba(${pulseRgb}, 0.85)`;
        ctx.shadowBlur = 10;
        ctx.stroke();

        // Tiny bright silk photon head
        ctx.beginPath();
        ctx.arc(hx, hy, 2.2, 0, Math.PI * 2);
        ctx.fillStyle = '#FFFFFF';
        ctx.fill();
        ctx.restore();
      }

      // 6. Static Horizontally-Mirrored Era Spider Emblem at Center Hub
      const emblemScale = Math.max(0.78, Math.min(1.22, minDim / 560));

      ctx.save();
      ctx.translate(cx + spiderVerseGlitchX, cy + spiderVerseGlitchY);

      if (era === 'spiderverse' && spiderActive) {
        // Bold Miles Morales graffiti stencil: subtle cyan chromatic echo + obsidian core + bold crimson spray outline
        ctx.save();
        ctx.globalAlpha = showSpiderVerseGlitch ? 0.72 : 0.42;
        ctx.translate(showSpiderVerseGlitch ? 4.0 : 2.2, showSpiderVerseGlitch ? -1.0 : 0.6);
        drawMirroredSpiderEmblem(ctx, 'spiderverse', emblemScale, '#06B6D4', null);
        ctx.restore();

        if (showSpiderVerseGlitch) {
          ctx.save();
          ctx.globalAlpha = 0.7;
          ctx.translate(-4.0, 1.0);
          drawMirroredSpiderEmblem(ctx, 'spiderverse', emblemScale, '#E11D48', null);
          ctx.restore();
        }

        const milesCore = ctx.createLinearGradient(-32 * emblemScale, -36 * emblemScale, 32 * emblemScale, 40 * emblemScale);
        milesCore.addColorStop(0, '#1F2937');
        milesCore.addColorStop(0.5, '#111827');
        milesCore.addColorStop(1, '#030712');

        ctx.shadowColor = `rgba(225, 29, 72, ${(0.55 + telemetry.bass * 0.4).toFixed(2)})`;
        ctx.shadowBlur = 16 + telemetry.bass * 18;
        drawMirroredSpiderEmblem(ctx, 'spiderverse', emblemScale, milesCore, '#E11D48', 1.9);

        // Brief dimensional horizontal scanline / slice flash across center hub during burst
        if (showSpiderVerseGlitch) {
          ctx.save();
          ctx.fillStyle = 'rgba(6, 182, 212, 0.75)';
          ctx.fillRect(-52 * emblemScale, -12 * emblemScale, 104 * emblemScale, 2);
          ctx.fillStyle = 'rgba(225, 29, 72, 0.8)';
          ctx.fillRect(-44 * emblemScale, 9 * emblemScale, 88 * emblemScale, 2.5);
          ctx.restore();
        }
      } else if (era === 'raimi') {
        // Tobey Maguire / Raimi 2: Brushed gunmetal-silver gradient + crimson bass rim pulse
        ctx.shadowColor = `rgba(225, 29, 72, ${(0.45 + telemetry.bass * 0.45 + telemetry.beat * 0.35).toFixed(2)})`;
        ctx.shadowBlur = 15 + telemetry.bass * 20;

        const raimiMetal = ctx.createLinearGradient(-34 * emblemScale, -40 * emblemScale, 34 * emblemScale, 42 * emblemScale);
        raimiMetal.addColorStop(0, '#64748B');
        raimiMetal.addColorStop(0.28, '#CBD5E1');
        raimiMetal.addColorStop(0.5, '#E2E8F0');
        raimiMetal.addColorStop(0.76, '#94A3B8');
        raimiMetal.addColorStop(1, '#475569');
        drawMirroredSpiderEmblem(ctx, 'raimi', emblemScale, raimiMetal, 'rgba(255, 255, 255, 0.45)');
      } else if (era === 'mcu') {
        // Tom Holland / Stark Tech: Platinum-silver precision finish + crimson/cobalt tech rim glow
        ctx.shadowColor = telemetry.beat > 0.45 ? 'rgba(37, 99, 235, 0.8)' : `rgba(225, 29, 72, ${(0.4 + telemetry.bass * 0.42).toFixed(2)})`;
        ctx.shadowBlur = 14 + telemetry.bass * 16;

        const mcuMetal = ctx.createLinearGradient(-24 * emblemScale, -26 * emblemScale, 24 * emblemScale, 28 * emblemScale);
        mcuMetal.addColorStop(0, '#CBD5E1');
        mcuMetal.addColorStop(0.45, '#F8FAFC');
        mcuMetal.addColorStop(0.7, '#E2E8F0');
        mcuMetal.addColorStop(1, '#94A3B8');
        drawMirroredSpiderEmblem(ctx, 'mcu', emblemScale, mcuMetal, 'rgba(255, 255, 255, 0.55)');
      } else {
        // Existing TASM 2 emblem (preserved for TASM 2 tracks and normal non-Easter-egg Web tracks)
        if (smBlend > 0.25) {
          ctx.shadowColor = `rgba(225, 29, 72, ${(0.45 + telemetry.bass * 0.42 + telemetry.beat * 0.35).toFixed(2)})`;
          ctx.shadowBlur = 14 + telemetry.bass * 18;
        } else {
          ctx.shadowColor = `rgba(${r1}, ${g1}, ${b1}, ${(0.18 + telemetry.bass * 0.24).toFixed(2)})`;
          ctx.shadowBlur = 10 + telemetry.bass * 10;
        }

        const metalGrad = ctx.createLinearGradient(-32 * emblemScale, -36 * emblemScale, 32 * emblemScale, 40 * emblemScale);
        metalGrad.addColorStop(0, '#94A3B8');
        metalGrad.addColorStop(0.28, '#E2E8F0');
        metalGrad.addColorStop(0.5, '#F8FAFC');
        metalGrad.addColorStop(0.75, '#CBD5E1');
        metalGrad.addColorStop(1, '#64748B');
        drawMirroredSpiderEmblem(ctx, 'tasm2', emblemScale, metalGrad, 'rgba(255, 255, 255, 0.42)');
      }
      ctx.restore();

      // 7. Web Intersection Lyric Words with Preserved Horizontal + Vertical Boundary Clamping
      ctx.save();
      ctx.globalAlpha = fadeAlphaRef.current;

      wordNodes.forEach((node, idx) => {
        const isCurrent = idx === activeWordIndex;
        const isPast = idx < activeWordIndex;
        const isFuture = idx > activeWordIndex;

        // Subtle silk intersection knot bead
        ctx.beginPath();
        if (isCurrent) {
          const glowRgb = smBlend > 0.5 ? '225, 29, 72' : `${r1}, ${g1}, ${b1}`;
          ctx.fillStyle = smBlend > 0.5 ? '#FF4D6D' : accentHex1;
          ctx.shadowColor = `rgba(${glowRgb}, 0.9)`;
          ctx.shadowBlur = 12;
          ctx.arc(node.x, node.y, 3.6, 0, Math.PI * 2);
        } else if (isPast) {
          ctx.shadowBlur = 0;
          ctx.fillStyle = 'rgba(226, 232, 240, 0.55)';
          ctx.arc(node.x, node.y, 2.0, 0, Math.PI * 2);
        } else {
          ctx.shadowBlur = 0;
          ctx.fillStyle = 'rgba(203, 213, 225, 0.25)';
          ctx.arc(node.x, node.y, 1.4, 0, Math.PI * 2);
        }
        ctx.fill();
        ctx.shadowBlur = 0;

        // Clamped word text
        ctx.save();
        ctx.textAlign = 'center';
        ctx.textBaseline = 'middle';

        const labelDist = isCurrent ? 24 : 18;
        const rawLx = node.x + Math.cos(node.angle) * labelDist;
        const rawLy = node.y + Math.sin(node.angle) * labelDist;
        const ly = Math.max(28, Math.min(height - 28, rawLy));

        const clampLabelX = (fontStr: string, safeInset: number) => {
          ctx.font = fontStr;
          const halfW = ctx.measureText(node.text).width * 0.5;
          const minSafeX = halfW + safeInset;
          const maxSafeX = Math.max(minSafeX, width - halfW - safeInset);
          return Math.max(minSafeX, Math.min(maxSafeX, rawLx));
        };

        if (isCurrent) {
          const popScale = 1.0 + Math.sin(Math.min(1, wordProgress) * Math.PI) * 0.28;
          const fontSize = Math.round(22 * popScale);
          const lxBase = clampLabelX(`700 ${fontSize}px system-ui, -apple-system, sans-serif`, 24);
          const lx = era === 'spiderverse' && spiderActive && showSpiderVerseGlitch ? lxBase + spiderVerseGlitchX * 0.85 : lxBase;

          if (era === 'spiderverse' && spiderActive) {
            // Bold Chromatic Aberration RGB Split behind crisp white foreground text
            const splitOffset = showSpiderVerseGlitch ? 5.0 : 3.4;
            ctx.shadowBlur = 0;
            ctx.fillStyle = 'rgba(225, 29, 72, 0.92)';
            ctx.fillText(node.text, lx - splitOffset, ly + 0.5);

            ctx.fillStyle = 'rgba(6, 182, 212, 0.92)';
            ctx.fillText(node.text, lx + splitOffset, ly - 0.5);

            ctx.shadowColor = 'rgba(255, 255, 255, 0.65)';
            ctx.shadowBlur = 10;
            ctx.fillStyle = '#FFFFFF';
            ctx.fillText(node.text, lx, ly);
          } else if (smBlend > 0.5) {
            ctx.shadowColor = 'rgba(225, 29, 72, 0.85)';
            ctx.shadowBlur = 16;
            const textGrad = ctx.createLinearGradient(lx - 26, ly - 10, lx + 26, ly + 10);
            textGrad.addColorStop(0, '#FF4D6D');
            textGrad.addColorStop(1, '#60A5FA');
            ctx.fillStyle = textGrad;
            ctx.fillText(node.text, lx, ly);

            ctx.shadowColor = 'rgba(37, 99, 235, 0.7)';
            ctx.shadowBlur = 8;
            ctx.fillText(node.text, lx, ly);
          } else {
            ctx.shadowColor = `rgba(${r1}, ${g1}, ${b1}, 0.85)`;
            ctx.shadowBlur = 16;
            ctx.fillStyle = '#FFFFFF';
            ctx.fillText(node.text, lx, ly);

            ctx.shadowBlur = 0;
            ctx.fillText(node.text, lx, ly);
          }
        } else if (isPast) {
          const lx = clampLabelX('500 13px system-ui, -apple-system, sans-serif', 14);
          ctx.fillStyle = 'rgba(241, 245, 249, 0.52)';
          ctx.fillText(node.text, lx, ly);
        } else if (isFuture) {
          const lx = clampLabelX('400 12px system-ui, -apple-system, sans-serif', 14);
          ctx.fillStyle = 'rgba(203, 213, 225, 0.26)';
          ctx.fillText(node.text, lx, ly);
        }

        ctx.restore();
      });

      ctx.restore();
      ctx.restore();
    };

    animId = requestAnimationFrame(render);
    return () => cancelAnimationFrame(animId);
  }, []);

  return (
    <canvas
      ref={canvasRef}
      className={`w-full h-full block bg-black ${className || ''}`}
      aria-label="Kinetic Organic Web Lyrics Canvas"
    />
  );
};
