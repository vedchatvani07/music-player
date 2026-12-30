import React, { useEffect, useRef } from 'react';
import { useAuroStore, normalizeAuroStyle, CanonicalAuroStyle } from '../../store/useAuroStore';
import { usePlayerStore } from '../../store/usePlayerStore';
import { getLatestAuroTelemetry, resolveActiveAuroColors } from '../../hooks/useAuroAudioTap';

export interface AuroFrameData {
  bass: number;
  mid: number;
  vocalFlux?: number;
  vocal_flux?: number;
  high?: number;
  energy: number;
  beat: number;
  highBeat?: number;
  high_beat?: number;
  tempoFactor?: number;
  tempo_factor?: number;
  isPlaying?: boolean;
  is_playing?: boolean;
  color1: string;
  color2: string;
  style: string;
  thickness: number;
  brightness: number;
  reactivity?: number;
}

interface AuroEdgeCanvasProps {
  className?: string;
  externalFrame?: AuroFrameData;
}

interface EdgeRibbon {
  active: boolean;
  pos: number;
  length: number;
  dir: number;
  speed: number;
  colorMix: number; // 0 = Primary, 1 = Secondary
  thicknessBoost: number;
  heroBlend: number; // >0 = Color 1 luminous head/core melting into Color 2 trailing tail
  bloomSpread: number;
  intensity: number;
  peak: number;
  age: number;
  ttl: number;
}

const MAX_RIBBONS = 12;

function hexToRgb(hex: string): [number, number, number] {
  const clean = (hex || '#FFFFFF').replace('#', '');
  if (clean.length === 3) {
    const r = parseInt(clean[0] + clean[0], 16) / 255;
    const g = parseInt(clean[1] + clean[1], 16) / 255;
    const b = parseInt(clean[2] + clean[2], 16) / 255;
    return [r, g, b];
  }
  const r = parseInt(clean.substring(0, 2), 16) / 255 || 0;
  const g = parseInt(clean.substring(2, 4), 16) / 255 || 0;
  const b = parseInt(clean.substring(4, 6), 16) / 255 || 0;
  return [r, g, b];
}

const VS_SOURCE = `#version 300 es
in vec2 a_position;
void main() {
  gl_Position = vec4(a_position, 0.0, 1.0);
}
`;

const FS_SOURCE = `#version 300 es
precision highp float;
out vec4 fragColor;

uniform vec2 u_resolution;
uniform float u_time;
uniform float u_liquidPhase;
uniform vec3 u_color1;
uniform vec3 u_color2;
uniform float u_thickness;
uniform float u_brightness;
uniform float u_reactivity;
uniform float u_bass;
uniform float u_mid;
uniform float u_vocalFlux;
uniform float u_energy;
uniform float u_beat;
uniform int u_style; // 0: cadence (music_sync), 1: smooth_flow, 2: calm, 3: liquid-edge
uniform float u_opacity; // 0.0 to 1.0
uniform vec4 u_ribbonA[12]; // (pos, length, dir, colorMix)
uniform vec4 u_ribbonB[12]; // (intensity, thicknessBoost, heroBlend, bloomSpread)

const float TWO_PI = 6.283185307179586;
const float CORNER_RADIUS = 14.0;

void main() {
  vec2 coord = gl_FragCoord.xy;
  vec2 res = u_resolution;

  // Exact inward distance from screen edges with aspect-corrected 14px rounded corners
  vec2 dEdges = min(coord, res - coord);
  vec2 center = 0.5 * res;
  vec2 pCorner = abs(coord - center) - (center - vec2(CORNER_RADIUS));
  float cornerDist = length(max(pCorner, vec2(0.0)));
  float dist = (pCorner.x > 0.0 && pCorner.y > 0.0)
    ? max(0.0, CORNER_RADIUS - cornerDist)
    : min(dEdges.x, dEdges.y);

  // Early reject outside active bezel reach
  float r = clamp(u_reactivity, 0.0, 1.0);
  float hardMaxReach = (u_style == 0 ? 175.0 : (u_style == 3 ? 42.0 : 90.0)) * u_thickness;
  if (dist > hardMaxReach) {
    fragColor = vec4(0.0);
    return;
  }

  // Uniform physical-speed perimeter parameterization p in [0, 1] clockwise
  float W = res.x;
  float H = res.y;
  float L = 2.0 * (W + H);
  float normX = coord.x / W;
  float normY = coord.y / H;
  float p = 0.0;

  if (normY >= normX && normY >= (1.0 - normX)) {
    p = coord.x / L; // Top edge (left -> right)
  } else if (normX >= normY && normX >= (1.0 - normY)) {
    p = (W + (H - coord.y)) / L; // Right edge (top -> bottom)
  } else if (normY <= normX && normY <= (1.0 - normX)) {
    p = (W + H + (W - coord.x)) / L; // Bottom edge (right -> left)
  } else {
    p = (2.0 * W + H + coord.y) / L; // Left edge (bottom -> top)
  }

  // ── CADENCE (u_style == 0): 45/45/10 Randomized Perimeter Ribbons & Beat Drops ──
  if (u_style == 0) {
    float reactiveGain = mix(0.35, 1.48, r);
    vec3 rgbAccum = vec3(0.0);
    float alphaAccum = 0.0;

    for (int i = 0; i < 12; i++) {
      float rInt = u_ribbonB[i].x;
      if (rInt <= 0.002) continue;

      float rPos = u_ribbonA[i].x;
      float rLen = max(0.015, u_ribbonA[i].y);
      float rDir = u_ribbonA[i].z;
      float rMix = u_ribbonA[i].w;
      float rThick = u_ribbonB[i].y;
      float rHero = u_ribbonB[i].z;
      float rSpread = u_ribbonB[i].w;

      float signedDelta = mod((rPos - p) * rDir + 1.0, 1.0);
      float noseDelta = 1.0 - signedDelta;

      float normTail = 0.0;
      float shape = 0.0;
      if (signedDelta <= rLen) {
        normTail = signedDelta / rLen;
        shape = exp(-normTail * 2.85) * (1.0 - smoothstep(0.62, 1.0, normTail));
      } else if (noseDelta < 0.009) {
        shape = exp(-noseDelta * 390.0) * 0.92;
      }

      if (shape <= 0.002) continue;

      float rStrength = shape * rInt;
      float rMaxReach = (14.0 + (rStrength * 64.0 * rSpread + u_bass * 12.0 + u_beat * 10.0) * reactiveGain) * u_thickness;
      if (dist > rMaxReach) continue;

      float rCoreWidth = 1.35 + (rStrength * rThick * 2.9 + u_beat * 0.8) * reactiveGain;
      float rCoreGlow = exp(-dist / max(rCoreWidth, 0.5));

      float rNormDist = dist / max(rMaxReach, 1.0);
      float rHaloGlow = exp(-rNormDist * (3.35 - 0.65 * clamp(rSpread - 0.7, 0.0, 0.8))) * (1.0 - smoothstep(0.60, 1.0, rNormDist));

      float rLight = (rCoreGlow * (1.42 + 0.25 * rThick) + rHaloGlow * (0.82 * rSpread)) * rStrength;
      float rAlpha = rLight * (0.76 + 0.54 * reactiveGain) * u_brightness * u_opacity;
      if (rAlpha <= 0.001) continue;

      vec3 rColor = rHero > 0.01
        ? mix(u_color1, u_color2, clamp(max(normTail * 1.1, rNormDist * 0.78), 0.0, 1.0) * rHero)
        : mix(u_color1, u_color2, rMix);

      rgbAccum += rColor * rAlpha;
      alphaAccum += rAlpha;
    }

    if (alphaAccum <= 0.002) {
      fragColor = vec4(0.0);
      return;
    }

    float compressedAlpha = clamp(1.0 - exp(-alphaAccum * 1.12), 0.0, 1.0);
    float scale = compressedAlpha / max(alphaAccum, 0.0001);
    fragColor = vec4(clamp(rgbAccum * scale, 0.0, 1.0), compressedAlpha);
    return;
  }

  // ── LIQUID EDGE (u_style == 3): Half-Perimeter Wavy Sweeping Arc + Razor Rim ──
  if (u_style == 3) {
    float peakEnergy = clamp(max(u_beat, max(u_vocalFlux * 0.95, u_bass * 0.65)) * mix(0.45, 1.38, r), 0.0, 1.0);

    // Sweeping arc covering ~44% - 54% of the perimeter with smooth raised-cosine head & tail taper
    float arcCenter = fract(u_liquidPhase);
    float signedDiff = fract(p - arcCenter + 0.5) - 0.5;
    float dArc = abs(signedDiff);
    float halfSpan = mix(0.22, 0.27, clamp(peakEnergy * 0.65 + u_energy * 0.35, 0.0, 1.0));
    float tNorm = clamp(dArc / halfSpan, 0.0, 1.0);
    float arcMask = tNorm < 1.0 ? pow(0.5 + 0.5 * cos(tNorm * 3.14159265), 1.1) : 0.0;

    if (arcMask <= 0.002) {
      fragColor = vec4(0.0);
      return;
    }

    // Flowing mixed gradient along the arc (Color 1 -> iridescent mid-tone -> Color 2)
    float wavePhase = u_liquidPhase * TWO_PI;
    float alongArc = clamp(signedDiff / max(halfSpan, 0.001) * 0.5 + 0.5, 0.0, 1.0);
    float fluidShift = 0.14 * sin(p * 18.0 - wavePhase * 2.1);
    float colorGrad = clamp(alongArc + fluidShift, 0.0, 1.0);
    vec3 midTone = clamp(mix(u_color1, u_color2, 0.5) * 1.14, 0.0, 1.0);
    vec3 segmentColor = colorGrad < 0.5
      ? mix(u_color1, midTone, colorGrad * 2.0)
      : mix(midTone, u_color2, (colorGrad - 0.5) * 2.0);

    // Localized organic fluid wave displacement (~2px quiet -> ~9-14px on beats/vocals)
    float waveAmp = mix(2.0, 13.5, clamp(peakEnergy * 0.72 + u_bass * 0.35, 0.0, 1.0)) * mix(0.35, 1.05, r) * clamp(u_thickness, 0.55, 1.15);
    float ripple = 0.55 * sin(p * 26.0 - wavePhase * 2.4) + 0.45 * sin(p * 43.0 + wavePhase * 1.7);
    float waveOffset = arcMask * (0.5 + 0.5 * ripple) * waveAmp;
    float dWave = abs(dist - waveOffset);

    float baseIntensity = (0.38 + peakEnergy * 0.62) * arcMask;

    // Layer A: Razor-sharp 1.5px - 2.2px core rim pushing white-hot on peaks
    float coreWidth = mix(1.55, 2.20, peakEnergy) * clamp(0.75 + u_thickness * 0.30, 0.65, 1.12);
    float coreFalloff = exp(-dWave / coreWidth);
    vec3 coreColor = mix(segmentColor, vec3(1.0), clamp(peakEnergy * 0.65, 0.0, 0.68));

    // Layer B: Tight controlled inner halo (6px - 11px max, zero wide fog)
    float haloMax = (6.0 + peakEnergy * 5.0 * mix(0.35, 1.0, r)) * clamp(u_thickness, 0.55, 1.12);
    float haloFalloff = dWave <= haloMax
      ? exp(-dWave / max(haloMax * 0.55, 3.0)) * (1.0 - smoothstep(haloMax * 0.65, haloMax, dWave))
      : 0.0;
    float troughFill = dist < waveOffset ? 0.24 * arcMask * (1.0 - dist / max(waveOffset, 0.001)) : 0.0;

    vec3 litRgb = coreColor * coreFalloff * (1.32 * baseIntensity)
                + segmentColor * (haloFalloff * 0.68 + troughFill * 0.45) * baseIntensity;
    float litAlpha = clamp((coreFalloff * 1.18 + haloFalloff * 0.56 + troughFill * 0.32) * baseIntensity * u_brightness * u_opacity, 0.0, 1.0);

    if (litAlpha < 0.002) {
      fragColor = vec4(0.0);
      return;
    }

    fragColor = vec4(clamp(litRgb * u_brightness * u_opacity, 0.0, 1.0), litAlpha);
    return;
  }

  // ── SMOOTH FLOW (u_style == 1) & CALM (u_style == 2): Preserved Exact Moods ──
  float maxReach = (u_style == 1
    ? (48.0 * mix(1.0, 0.85, r) + (u_bass * 24.0 + u_beat * 16.0) * r * 0.65)
    : (28.0 + u_energy * 10.0 * r * 0.3)) * u_thickness;

  if (dist > maxReach) {
    fragColor = vec4(0.0);
    return;
  }

  float speed = u_style == 1 ? (0.36 + u_energy * 0.25 * r) : 0.15;
  float flowPhase = fract(u_time * speed);

  float wave = sin(TWO_PI * (p - flowPhase));
  float shimmer = sin(TWO_PI * 2.0 * (p + flowPhase * 0.5)) * 0.18;
  float blend = clamp((wave + shimmer + 1.0) * 0.5, 0.0, 1.0);
  vec3 color = mix(u_color1, u_color2, blend);

  float coreWidth = mix(2.8, 1.75, r) + (1.0 + u_bass * 1.4 * r);
  float coreGlow = exp(-dist / coreWidth);

  float normDist = dist / max(maxReach, 1.0);
  float haloGlow = exp(-normDist * 3.4) * (1.0 - smoothstep(0.65, 1.0, normDist));

  float totalGlow = coreGlow * (1.35 + u_beat * 0.35 * r) + haloGlow * 0.78;
  float pulse = u_style == 1 ? (0.90 + sin(u_time * 1.8) * 0.08 + u_beat * 0.22 * r) : (0.88 + u_energy * 0.12 * r);

  float finalAlpha = clamp(totalGlow * u_brightness * pulse * u_opacity, 0.0, 1.0);

  if (finalAlpha < 0.002) {
    fragColor = vec4(0.0);
    return;
  }

  fragColor = vec4(color * finalAlpha, finalAlpha);
}
`;

export const AuroEdgeCanvas: React.FC<AuroEdgeCanvasProps> = ({ className, externalFrame }) => {
  const canvasRef = useRef<HTMLCanvasElement | null>(null);
  const externalFrameRef = useRef<AuroFrameData | undefined>(externalFrame);
  externalFrameRef.current = externalFrame;

  const createEmptyRibbons = (): EdgeRibbon[] =>
    Array.from({ length: MAX_RIBBONS }, () => ({
      active: false,
      pos: 0,
      length: 0.12,
      dir: 1,
      speed: 0.45,
      colorMix: 0,
      thicknessBoost: 1,
      heroBlend: 0,
      bloomSpread: 1,
      intensity: 0,
      peak: 1,
      age: 0,
      ttl: 1,
    }));

  const stateRef = useRef({
    bass: 0,
    mid: 0,
    vocalFlux: 0,
    energy: 0,
    beat: 0,
    tempo: 0.85,
    liquidPhase: 0,
    prevBassBeat: 0,
    prevHighBeat: 0,
    bassCooldown: 0,
    highCooldown: 0,
    vocalCooldown: 0,
    dropCooldown: 0,
    lastBassHitTime: 0,
    lastHighHitTime: 0,
    lastAnchor: 0.25,
    lastChoreography: -1,
    // Randomized 45/45/10 bag + strict streak guard state
    lastColorChoice: -1 as -1 | 0 | 1,
    colorStreakCount: 0,
    opacity: 0,
    c1: [1.0, 1.0, 1.0] as [number, number, number],
    c2: [0.8, 0.84, 0.88] as [number, number, number],
    targetC1: [1.0, 1.0, 1.0] as [number, number, number],
    targetC2: [0.8, 0.84, 0.88] as [number, number, number],
    ribbons: createEmptyRibbons(),
    cursor: 0,
    ribbonDataA: new Float32Array(MAX_RIBBONS * 4),
    ribbonDataB: new Float32Array(MAX_RIBBONS * 4),
    lastTime: performance.now(),
  });

  useEffect(() => {
    const canvas = canvasRef.current;
    if (!canvas) return;

    const perimeterDistance = (a: number, b: number) => {
      const d = Math.abs((((a % 1) + 1) % 1) - (((b % 1) + 1) % 1));
      return Math.min(d, 1 - d);
    };

    const pickPerimeterAnchor = (prevAnchor: number): number => {
      for (let attempt = 0; attempt < 10; attempt++) {
        const cand = Math.random();
        if (perimeterDistance(cand, prevAnchor) >= 0.14) {
          return cand;
        }
      }
      return (prevAnchor + 0.37) % 1.0;
    };

    // Randomized 45% Color 1 / 45% Color 2 / 10% Blended Hero bag with strict 2-streak guard
    const drawRibbonColor = (forceHero = false): { colorMix: number; heroBlend: number } => {
      const s = stateRef.current;
      if (forceHero) {
        s.lastColorChoice = s.lastColorChoice === 0 ? 1 : 0;
        s.colorStreakCount = 1;
        return { colorMix: 0, heroBlend: 1.0 };
      }

      if (s.colorStreakCount >= 2 && s.lastColorChoice !== -1) {
        const forced: 0 | 1 = s.lastColorChoice === 0 ? 1 : 0;
        s.lastColorChoice = forced;
        s.colorStreakCount = 1;
        return { colorMix: forced, heroBlend: 0 };
      }

      const roll = Math.random();
      if (roll < 0.45) {
        if (s.lastColorChoice === 0) s.colorStreakCount++;
        else {
          s.lastColorChoice = 0;
          s.colorStreakCount = 1;
        }
        return { colorMix: 0, heroBlend: 0 };
      }
      if (roll < 0.90) {
        if (s.lastColorChoice === 1) s.colorStreakCount++;
        else {
          s.lastColorChoice = 1;
          s.colorStreakCount = 1;
        }
        return { colorMix: 1, heroBlend: 0 };
      }

      // 10% Blended Hero: Color 1 luminous head/core melting into Color 2 tail
      s.colorStreakCount = 1;
      return { colorMix: 0, heroBlend: 1.0 };
    };

    const spawnRibbon = (params: {
      pos: number;
      dir: number;
      speed: number;
      length: number;
      colorMix: number;
      thicknessBoost: number;
      heroBlend: number;
      bloomSpread: number;
      peak: number;
      ttl: number;
    }) => {
      const s = stateRef.current;
      let slot = s.ribbons.find((r) => !r.active);
      if (!slot) {
        slot = s.ribbons[s.cursor % MAX_RIBBONS];
        s.cursor = (s.cursor + 1) % MAX_RIBBONS;
      }

      slot.active = true;
      slot.pos = ((params.pos % 1) + 1) % 1;
      slot.dir = params.dir >= 0 ? 1 : -1;
      slot.speed = params.speed;
      slot.length = params.length;
      slot.colorMix = params.colorMix;
      slot.thicknessBoost = params.thicknessBoost;
      slot.heroBlend = params.heroBlend;
      slot.bloomSpread = params.bloomSpread;
      slot.peak = params.peak;
      slot.intensity = params.peak;
      slot.age = 0;
      slot.ttl = params.ttl;
    };

    const tickAdaptivePhysics = (
      now: number,
      dt: number,
      width: number,
      height: number,
      styleName: CanonicalAuroStyle,
      isEnabled: boolean,
      isPlaying: boolean,
      rawBass: number,
      rawVocalFlux: number,
      rawHigh: number,
      rawEnergy: number,
      rawBeat: number,
      rawHighBeat: number,
      rawTempoFactor: number,
      reactivity: number
    ) => {
      const s = stateRef.current;
      const W = Math.max(1, width);
      const H = Math.max(1, height);
      const L = 2 * (W + H);
      const topRight = W / L;
      const rightCenter = (W + 0.5 * H) / L;
      const bottomRight = (W + H) / L;
      const bottomLeft = (2 * W + H) / L;
      const leftCenter = (2 * W + 1.5 * H) / L;

      s.bassCooldown = Math.max(0, s.bassCooldown - dt);
      s.highCooldown = Math.max(0, s.highCooldown - dt);
      s.vocalCooldown = Math.max(0, s.vocalCooldown - dt);
      s.dropCooldown = Math.max(0, s.dropCooldown - dt);

      // Asymmetric physics inertia follows upstream tempoFactor (0.85..4.2) cleanly
      const clampedTempo = Math.max(0.85, Math.min(4.2, rawTempoFactor || 0.85));
      const tempoRate = clampedTempo > s.tempo ? 12.0 : 2.8;
      s.tempo += (clampedTempo - s.tempo) * Math.min(1, dt * tempoRate);
      const tempoNorm = Math.max(0, Math.min(1, (s.tempo - 0.85) / (4.0 - 0.85)));

      // Velocity & arc-length curves driven by rolling vocal/drum cadence tempo + reactivity
      const tempoSpeedMult = 0.65 + tempoNorm * 3.55; // Fluid glide at 0.85 -> fast phonk/rap whip at 4.2
      const reactSpeedMult = 0.58 + reactivity * 0.72;

      const audioActiveLevel = isPlaying
        ? Math.max(rawBass, rawHigh, rawVocalFlux, rawEnergy, rawBeat, rawHighBeat)
        : 0;
      const isTrulySilent = !isEnabled || !isPlaying || audioActiveLevel < 0.015;

      // Advance Liquid Edge continuous wave phase cleanly using cadence speed
      if (styleName === 'liquid-edge' && isEnabled && isPlaying) {
        const liquidStep = (0.075 + tempoNorm * 0.24) * (0.65 + reactivity * 0.68) * dt;
        s.liquidPhase = (s.liquidPhase + liquidStep) % 1000.0;
      }

      if (styleName === 'cadence' && !isTrulySilent) {
        const bassTrigger = 0.21 - reactivity * 0.10;
        const highTrigger = 0.17 - reactivity * 0.09;
        const vocalTrigger = 0.24 - reactivity * 0.11;
        const beatDelta = rawBeat - s.prevBassBeat;
        const highDelta = rawHighBeat - s.prevHighBeat;

        const shouldSpawnBass =
          s.bassCooldown <= 0 &&
          ((beatDelta > 0.08 && rawBeat > bassTrigger * 0.85) ||
            (rawBeat > bassTrigger + 0.09 && rawBass > 0.14));

        const shouldSpawnHigh =
          s.highCooldown <= 0 &&
          ((highDelta > 0.045 && rawHighBeat > highTrigger * 0.85) ||
            (rawHigh > 0.22 && reactivity > 0.22));

        const shouldSpawnVocal =
          !shouldSpawnBass &&
          !shouldSpawnHigh &&
          s.vocalCooldown <= 0 &&
          rawVocalFlux > vocalTrigger;

        if (shouldSpawnBass) s.lastBassHitTime = now;
        if (shouldSpawnHigh) s.lastHighHitTime = now;

        // Verse-to-Drop dynamic brightness restraint (~58% in sparse verses -> 100% on chorus/drop peaks)
        const dropEnergyMix = Math.max(0, Math.min(1, (rawEnergy - 0.10) / 0.24));
        const versePeakMult = 0.58 + 0.42 * dropEnergyMix;

        // Physical shape tied to frequency (Bass = thick/wide bloom; Vocal/Treble = sleek/crisp)
        const bassSpeed = 0.145 * tempoSpeedMult * reactSpeedMult * (0.9 + rawBass * 0.3);
        const bassLen = (0.24 - tempoNorm * 0.145) + reactivity * 0.045;
        const bassThick = 1.24 + reactivity * 0.55;
        const bassSpread = 1.32 + reactivity * 0.35;
        const bassPeak = Math.min(1.25, (0.76 + rawBeat * 0.48 + rawBass * 0.18) * versePeakMult);
        const bassTtl = Math.max(0.55, (1.28 - tempoNorm * 0.50) - reactivity * 0.12);

        const streakSpeed = 0.195 * tempoSpeedMult * reactSpeedMult * (0.95 + Math.max(rawHigh, rawVocalFlux) * 0.38);
        const streakLen = (0.14 - tempoNorm * 0.085) + reactivity * 0.03;
        const streakThick = 0.46 + reactivity * 0.24;
        const streakSpread = 0.65 + reactivity * 0.18;
        const streakPeak = Math.min(1.18, (0.68 + Math.max(rawHighBeat, rawVocalFlux) * 0.50) * versePeakMult);
        const streakTtl = Math.max(0.38, (0.85 - tempoNorm * 0.34) - reactivity * 0.10);

        const isDualTransient =
          shouldSpawnBass && (shouldSpawnHigh || now - s.lastHighHitTime <= 95);
        const isChorusDrop =
          s.dropCooldown <= 0 &&
          (isDualTransient || (shouldSpawnBass && (rawBeat > 0.44 || rawEnergy > 0.28)));

        let dropHandledStandard = false;

        // ── BEAT-DROP & CHORUS CHOREOGRAPHIES (Max Peak + Full Perimeter Wrap) ─
        if (isChorusDrop) {
          let choreo = Math.floor(Math.random() * 3);
          if (choreo === s.lastChoreography) {
            choreo = (choreo + 1) % 3;
          }
          s.lastChoreography = choreo;

          if (choreo === 0) {
            // 1. Opposite-Corner Chase: Hero Ribbons racing around bezel from opposite corners
            const useMainDiag = Math.random() < 0.5;
            const cA = useMainDiag ? 0.0 : topRight;
            const cB = useMainDiag ? bottomRight : bottomLeft;
            const chaseDir = Math.random() < 0.5 ? 1 : -1;
            const hero = drawRibbonColor(true);
            spawnRibbon({ pos: cA, dir: chaseDir, speed: bassSpeed * 1.15, length: bassLen * 1.05, ...hero, thicknessBoost: bassThick, bloomSpread: bassSpread, peak: Math.max(bassPeak, 0.96), ttl: bassTtl });
            spawnRibbon({ pos: cB, dir: chaseDir, speed: bassSpeed * 1.15, length: bassLen * 1.05, ...hero, thicknessBoost: bassThick, bloomSpread: bassSpread, peak: Math.max(bassPeak, 0.96), ttl: bassTtl });
          } else if (choreo === 1) {
            // 2. Side-Split Surge: Left & Right midpoints split up & down wrapping top & bottom
            const pairA = drawRibbonColor(isDualTransient);
            const pairB = drawRibbonColor(false);
            spawnRibbon({ pos: leftCenter, dir: 1, speed: bassSpeed, length: bassLen, ...pairA, thicknessBoost: bassThick, bloomSpread: bassSpread, peak: Math.max(bassPeak, 0.94), ttl: bassTtl });
            spawnRibbon({ pos: leftCenter, dir: -1, speed: bassSpeed, length: bassLen, ...pairA, thicknessBoost: bassThick, bloomSpread: bassSpread, peak: Math.max(bassPeak, 0.94), ttl: bassTtl });
            spawnRibbon({ pos: rightCenter, dir: 1, speed: streakSpeed, length: streakLen, ...pairB, thicknessBoost: streakThick, bloomSpread: streakSpread, peak: Math.max(streakPeak, 0.92), ttl: streakTtl });
            spawnRibbon({ pos: rightCenter, dir: -1, speed: streakSpeed, length: streakLen, ...pairB, thicknessBoost: streakThick, bloomSpread: streakSpread, peak: Math.max(streakPeak, 0.92), ttl: streakTtl });
          } else {
            // 3. 4-Corner Burst: All 4 corners flare shooting inward punchy ribbons
            const pairA = drawRibbonColor(isDualTransient);
            const pairB = drawRibbonColor(false);
            spawnRibbon({ pos: 0.0, dir: 1, speed: bassSpeed * 1.08, length: bassLen * 0.8, ...pairA, thicknessBoost: bassThick, bloomSpread: bassSpread, peak: Math.max(bassPeak, 0.94), ttl: bassTtl * 0.88 });
            spawnRibbon({ pos: bottomRight, dir: 1, speed: bassSpeed * 1.08, length: bassLen * 0.8, ...pairA, thicknessBoost: bassThick, bloomSpread: bassSpread, peak: Math.max(bassPeak, 0.94), ttl: bassTtl * 0.88 });
            spawnRibbon({ pos: topRight, dir: -1, speed: streakSpeed * 1.08, length: streakLen * 0.9, ...pairB, thicknessBoost: streakThick, bloomSpread: streakSpread, peak: Math.max(streakPeak, 0.90), ttl: streakTtl * 0.9 });
            spawnRibbon({ pos: bottomLeft, dir: -1, speed: streakSpeed * 1.08, length: streakLen * 0.9, ...pairB, thicknessBoost: streakThick, bloomSpread: streakSpread, peak: Math.max(streakPeak, 0.90), ttl: streakTtl * 0.9 });
          }

          dropHandledStandard = true;
          s.dropCooldown = Math.max(0.28, 0.56 - tempoNorm * 0.14 - reactivity * 0.12);
          s.bassCooldown = Math.max(0.14, 0.28 - tempoNorm * 0.07 - reactivity * 0.08);
          s.highCooldown = Math.max(0.13, 0.24 - tempoNorm * 0.06 - reactivity * 0.07);
        }

        // ── STANDARD TRANSIENTS: 45/45/10 Color Bag + Opposite-Side Mirror ────
        if (shouldSpawnBass && !dropHandledStandard) {
          const anchorA = pickPerimeterAnchor(s.lastAnchor);
          const anchorB = (anchorA + 0.5) % 1.0;
          s.lastAnchor = anchorA;

          const dirA = Math.random() < 0.5 ? 1 : -1;
          const dirB = Math.random() < 0.5 ? dirA : -dirA;
          const color = drawRibbonColor(isDualTransient);

          spawnRibbon({ pos: anchorA, dir: dirA, speed: bassSpeed, length: bassLen, ...color, thicknessBoost: bassThick, bloomSpread: bassSpread, peak: bassPeak, ttl: bassTtl });
          spawnRibbon({ pos: anchorB, dir: dirB, speed: bassSpeed, length: bassLen, ...color, thicknessBoost: bassThick, bloomSpread: bassSpread, peak: bassPeak, ttl: bassTtl });

          s.bassCooldown = Math.max(0.14, 0.34 - tempoNorm * 0.09 - reactivity * 0.10);
        }

        if ((shouldSpawnHigh || shouldSpawnVocal) && !dropHandledStandard) {
          const anchorA = pickPerimeterAnchor(s.lastAnchor);
          const anchorB = (anchorA + 0.5) % 1.0;
          s.lastAnchor = anchorA;

          const dirA = Math.random() < 0.5 ? 1 : -1;
          const dirB = Math.random() < 0.5 ? dirA : -dirA;
          const color = drawRibbonColor(false);

          spawnRibbon({ pos: anchorA, dir: dirA, speed: streakSpeed, length: streakLen, ...color, thicknessBoost: streakThick, bloomSpread: streakSpread, peak: streakPeak, ttl: streakTtl });
          spawnRibbon({ pos: anchorB, dir: dirB, speed: streakSpeed, length: streakLen, ...color, thicknessBoost: streakThick, bloomSpread: streakSpread, peak: streakPeak, ttl: streakTtl });

          if (shouldSpawnHigh) {
            s.highCooldown = Math.max(0.13, 0.28 - tempoNorm * 0.07 - reactivity * 0.08);
          } else {
            s.vocalCooldown = Math.max(0.10, 0.22 - tempoNorm * 0.06 - reactivity * 0.06);
          }
        }
      }

      s.prevBassBeat = rawBeat;
      s.prevHighBeat = rawHighBeat;

      // Advance active Cadence ribbons & drop sharply to true pitch black on silence
      let activeCount = 0;
      const decayMult = isTrulySilent ? 2.6 : 1.0;

      for (let i = 0; i < MAX_RIBBONS; i++) {
        const rb = s.ribbons[i];
        if (!rb.active) {
          s.ribbonDataB[i * 4] = 0;
          continue;
        }
        rb.age += dt * decayMult;
        if (rb.age >= rb.ttl || styleName !== 'cadence') {
          rb.active = false;
          rb.intensity = 0;
          s.ribbonDataB[i * 4] = 0;
          continue;
        }
        rb.pos = ((rb.pos + rb.dir * rb.speed * dt) % 1 + 1) % 1;
        const progress = rb.age / rb.ttl;
        const decayPower = rb.thicknessBoost < 0.9 ? 1.8 : 1.35;
        rb.intensity = rb.peak * Math.pow(1 - progress, decayPower);

        s.ribbonDataA[i * 4] = rb.pos;
        s.ribbonDataA[i * 4 + 1] = rb.length;
        s.ribbonDataA[i * 4 + 2] = rb.dir;
        s.ribbonDataA[i * 4 + 3] = rb.colorMix;

        s.ribbonDataB[i * 4] = rb.intensity;
        s.ribbonDataB[i * 4 + 1] = rb.thicknessBoost;
        s.ribbonDataB[i * 4 + 2] = rb.heroBlend;
        s.ribbonDataB[i * 4 + 3] = rb.bloomSpread;
        activeCount++;
      }

      return { activeCount, isTrulySilent };
    };

    const gl = canvas.getContext('webgl2', {
      alpha: true,
      premultipliedAlpha: true,
      antialias: true,
      depth: false,
      stencil: false,
      powerPreference: 'low-power',
    });

    let isRunning = true;
    let rafId: number;

    const resize = () => {
      if (!canvas) return;
      const dpr = window.devicePixelRatio || 1;
      const w = Math.round(canvas.clientWidth * dpr);
      const h = Math.round(canvas.clientHeight * dpr);
      if (canvas.width !== w || canvas.height !== h) {
        canvas.width = w;
        canvas.height = h;
        if (gl) gl.viewport(0, 0, w, h);
      }
    };

    window.addEventListener('resize', resize);
    resize();

    if (!gl) {
      // 2D Canvas Fallback supporting Cadence ribbons, Liquid Edge layered razor rim, & Smooth Flow / Calm
      const ctx2d = canvas.getContext('2d');
      const render2d = (now: number) => {
        if (!isRunning) return;
        rafId = requestAnimationFrame(render2d);
        if (typeof document !== 'undefined' && document.documentElement.dataset.queuePanel === 'open') return;
        if (!ctx2d) return;

        const dt = Math.min((now - stateRef.current.lastTime) / 1000, 0.1);
        stateRef.current.lastTime = now;

        const store = useAuroStore.getState();
        const frame = externalFrameRef.current;
        const telemetry = getLatestAuroTelemetry();
        const isEnabled = frame ? true : store.enabled;
        const styleName = normalizeAuroStyle(frame?.style || store.style);

        const isPlaying = frame ? Boolean(frame.isPlaying ?? frame.is_playing) : telemetry.isPlaying;
        const rawBass = frame ? frame.bass : telemetry.bass;
        const rawVocalFlux = frame ? (frame.vocalFlux ?? frame.vocal_flux ?? 0) : telemetry.vocalFlux;
        const rawHigh = frame ? (frame.high ?? 0) : telemetry.high;
        const rawEnergy = frame ? frame.energy : telemetry.energy;
        const rawBeat = frame ? frame.beat : telemetry.beat;
        const rawHighBeat = frame ? (frame.highBeat ?? frame.high_beat ?? 0) : telemetry.highBeat;
        const rawTempoFactor = frame ? (frame.tempoFactor ?? frame.tempo_factor ?? 0.85) : telemetry.tempoFactor;
        const reactivity = Math.max(0, Math.min(1, frame?.reactivity !== undefined ? frame.reactivity : store.reactivity / 100));

        const { activeCount, isTrulySilent } = tickAdaptivePhysics(
          now,
          dt,
          canvas.width,
          canvas.height,
          styleName,
          isEnabled,
          isPlaying,
          rawBass,
          rawVocalFlux,
          rawHigh,
          rawEnergy,
          rawBeat,
          rawHighBeat,
          rawTempoFactor,
          reactivity
        );

        let targetOpacity = 0.0;
        if (isEnabled) {
          if (styleName === 'cadence') {
            targetOpacity = activeCount > 0 || !isTrulySilent ? 1.0 : 0.0;
          } else if (styleName === 'liquid-edge') {
            targetOpacity = isPlaying && !isTrulySilent ? 1.0 : 0.0;
          } else {
            targetOpacity = 1.0;
          }
        }
        const fadeSpeed = targetOpacity > stateRef.current.opacity ? 12.0 : 4.5;
        stateRef.current.opacity += (targetOpacity - stateRef.current.opacity) * Math.min(1.0, dt * fadeSpeed);

        ctx2d.clearRect(0, 0, canvas.width, canvas.height);
        if (stateRef.current.opacity <= 0.001) return;

        const w = canvas.width;
        const h = canvas.height;
        const [resolved1, resolved2] = resolveActiveAuroColors(store, usePlayerStore.getState().currentTrack);
        const hex1 = frame ? frame.color1 : resolved1;
        const hex2 = frame ? frame.color2 : resolved2;
        const brightness = frame ? frame.brightness : store.brightness;
        const thickness = frame ? frame.thickness : store.thickness;

        ctx2d.save();
        if (styleName === 'cadence') {
          const perim = 2 * (w + h);
          const pointOnPerim = (pFrac: number): [number, number] => {
            const d = (((pFrac % 1) + 1) % 1) * perim;
            if (d <= w) return [d, 3];
            if (d <= w + h) return [w - 3, d - w];
            if (d <= 2 * w + h) return [w - (d - (w + h)), h - 3];
            return [3, h - (d - (2 * w + h))];
          };

          for (const rb of stateRef.current.ribbons) {
            if (!rb.active || rb.intensity <= 0.01) continue;
            const [hx, hy] = pointOnPerim(rb.pos);
            const [tx, ty] = pointOnPerim(rb.pos - rb.dir * rb.length);
            if (rb.heroBlend > 0.01) {
              const hGrad = ctx2d.createLinearGradient(hx, hy, tx, ty);
              hGrad.addColorStop(0, hex1);
              hGrad.addColorStop(1, hex2);
              ctx2d.strokeStyle = hGrad;
            } else {
              ctx2d.strokeStyle = rb.colorMix > 0.5 ? hex2 : hex1;
            }
            ctx2d.lineWidth = Math.max(2.5, 14 * thickness * rb.thicknessBoost);
            ctx2d.lineCap = 'round';
            ctx2d.globalAlpha = Math.min(1, rb.intensity * brightness * stateRef.current.opacity);
            ctx2d.beginPath();
            const steps = 10;
            for (let k = 0; k <= steps; k++) {
              const pSample = rb.pos - rb.dir * rb.length * (k / steps);
              const [px, py] = pointOnPerim(pSample);
              if (k === 0) ctx2d.moveTo(px, py);
              else ctx2d.lineTo(px, py);
            }
            ctx2d.stroke();
          }
        } else if (styleName === 'liquid-edge') {
          // Sweeping half-perimeter (~44-54%) wavy gradient arc + tight halo + white-hot 2px rim
          const peak = Math.min(1, Math.max(rawBeat, rawVocalFlux * 0.95) * (0.45 + reactivity * 0.9));
          const perim = 2 * (w + h);
          const arcCenter = ((stateRef.current.liquidPhase % 1) + 1) % 1;
          const halfSpan = 0.22 + 0.05 * Math.min(1, peak * 0.65 + rawEnergy * 0.35);
          const waveAmp = (2.0 + 11.5 * Math.min(1, peak * 0.72 + rawBass * 0.35)) * (0.35 + reactivity * 0.7) * Math.max(0.55, Math.min(1.15, thickness));
          const wavePhase = stateRef.current.liquidPhase * Math.PI * 2;

          const pointWithInwardWave = (pFrac: number, inwardOffset: number): [number, number] => {
            const pNorm = ((pFrac % 1) + 1) % 1;
            const d = pNorm * perim;
            if (d <= w) return [d, 2 + inwardOffset];
            if (d <= w + h) return [w - 2 - inwardOffset, d - w];
            if (d <= 2 * w + h) return [w - (d - (w + h)), h - 2 - inwardOffset];
            return [2 + inwardOffset, h - (d - (2 * w + h))];
          };

          const segments = 44;
          for (let idx = 0; idx < segments; idx++) {
            const u0 = -1 + (2 * idx) / segments;
            const u1 = -1 + (2 * (idx + 1)) / segments;
            const uMid = (u0 + u1) * 0.5;
            const p0 = arcCenter + u0 * halfSpan;
            const p1 = arcCenter + u1 * halfSpan;
            const pMid = arcCenter + uMid * halfSpan;

            const arcMask = Math.pow(0.5 + 0.5 * Math.cos(Math.abs(uMid) * Math.PI), 1.1);
            if (arcMask <= 0.02) continue;

            const ripple = 0.55 * Math.sin(pMid * 26.0 - wavePhase * 2.4) + 0.45 * Math.sin(pMid * 43.0 + wavePhase * 1.7);
            const offset = arcMask * (0.5 + 0.5 * ripple) * waveAmp;
            const [x0, y0] = pointWithInwardWave(p0, offset);
            const [x1, y1] = pointWithInwardWave(p1, offset);

            const colorT = (uMid + 1) * 0.5;
            const segStroke = colorT < 0.38 ? hex1 : colorT > 0.62 ? hex2 : (() => {
              const g = ctx2d.createLinearGradient(x0, y0, x1, y1);
              g.addColorStop(0, hex1);
              g.addColorStop(1, hex2);
              return g;
            })();

            ctx2d.beginPath();
            ctx2d.moveTo(x0, y0);
            ctx2d.lineTo(x1, y1);
            ctx2d.lineCap = 'round';
            ctx2d.strokeStyle = segStroke;
            ctx2d.lineWidth = (6 + peak * 5) * thickness;
            ctx2d.globalAlpha = stateRef.current.opacity * brightness * arcMask * (0.28 + peak * 0.34);
            ctx2d.stroke();

            ctx2d.strokeStyle = peak > 0.48 ? '#FFFFFF' : segStroke;
            ctx2d.lineWidth = 2.0;
            ctx2d.globalAlpha = stateRef.current.opacity * brightness * arcMask * (0.48 + peak * 0.52);
            ctx2d.stroke();
          }
        } else {
          ctx2d.globalAlpha = stateRef.current.opacity * brightness;
          const grad = ctx2d.createLinearGradient(0, 0, w, h);
          grad.addColorStop(0, hex1);
          grad.addColorStop(1, hex2);
          ctx2d.strokeStyle = grad;
          ctx2d.lineWidth = 18 * thickness;
          ctx2d.beginPath();
          if (ctx2d.roundRect) {
            ctx2d.roundRect(4, 4, w - 8, h - 8, 14);
          } else {
            ctx2d.rect(4, 4, w - 8, h - 8);
          }
          ctx2d.stroke();
          ctx2d.lineWidth = 3.5;
          ctx2d.globalAlpha = stateRef.current.opacity;
          ctx2d.stroke();
        }
        ctx2d.restore();
      };

      rafId = requestAnimationFrame(render2d);
      return () => {
        isRunning = false;
        cancelAnimationFrame(rafId);
        window.removeEventListener('resize', resize);
      };
    }

    const createShader = (type: number, src: string) => {
      const shader = gl.createShader(type);
      if (!shader) return null;
      gl.shaderSource(shader, src);
      gl.compileShader(shader);
      if (!gl.getShaderParameter(shader, gl.COMPILE_STATUS)) {
        console.error('Shader compile error:', gl.getShaderInfoLog(shader));
        gl.deleteShader(shader);
        return null;
      }
      return shader;
    };

    const vs = createShader(gl.VERTEX_SHADER, VS_SOURCE);
    const fs = createShader(gl.FRAGMENT_SHADER, FS_SOURCE);
    if (!vs || !fs) return;

    const program = gl.createProgram();
    if (!program) return;
    gl.attachShader(program, vs);
    gl.attachShader(program, fs);
    gl.linkProgram(program);

    if (!gl.getProgramParameter(program, gl.LINK_STATUS)) {
      console.error('Program link error:', gl.getProgramInfoLog(program));
      return;
    }

    gl.useProgram(program);

    const quadBuffer = gl.createBuffer();
    gl.bindBuffer(gl.ARRAY_BUFFER, quadBuffer);
    gl.bufferData(
      gl.ARRAY_BUFFER,
      new Float32Array([-1, -1, 1, -1, -1, 1, -1, 1, 1, -1, 1, 1]),
      gl.STATIC_DRAW
    );

    const posAttr = gl.getAttribLocation(program, 'a_position');
    gl.enableVertexAttribArray(posAttr);
    gl.vertexAttribPointer(posAttr, 2, gl.FLOAT, false, 0, 0);

    // Uniform locations
    const uResLoc = gl.getUniformLocation(program, 'u_resolution');
    const uTimeLoc = gl.getUniformLocation(program, 'u_time');
    const uLiquidPhaseLoc = gl.getUniformLocation(program, 'u_liquidPhase');
    const uC1Loc = gl.getUniformLocation(program, 'u_color1');
    const uC2Loc = gl.getUniformLocation(program, 'u_color2');
    const uThickLoc = gl.getUniformLocation(program, 'u_thickness');
    const uBrightLoc = gl.getUniformLocation(program, 'u_brightness');
    const uReactivityLoc = gl.getUniformLocation(program, 'u_reactivity');
    const uBassLoc = gl.getUniformLocation(program, 'u_bass');
    const uMidLoc = gl.getUniformLocation(program, 'u_mid');
    const uVocalFluxLoc = gl.getUniformLocation(program, 'u_vocalFlux');
    const uEnergyLoc = gl.getUniformLocation(program, 'u_energy');
    const uBeatLoc = gl.getUniformLocation(program, 'u_beat');
    const uStyleLoc = gl.getUniformLocation(program, 'u_style');
    const uOpacityLoc = gl.getUniformLocation(program, 'u_opacity');
    const uRibbonALoc = gl.getUniformLocation(program, 'u_ribbonA[0]');
    const uRibbonBLoc = gl.getUniformLocation(program, 'u_ribbonB[0]');

    gl.enable(gl.BLEND);
    gl.blendFunc(gl.ONE, gl.ONE_MINUS_SRC_ALPHA);

    const startTime = performance.now();

    const render = (now: number) => {
      if (!isRunning) return;
      rafId = requestAnimationFrame(render);
      if (typeof document !== 'undefined' && document.documentElement.dataset.queuePanel === 'open') {
        stateRef.current.lastTime = now;
        return;
      }

      const dt = Math.min((now - stateRef.current.lastTime) / 1000, 0.1);
      stateRef.current.lastTime = now;

      const store = useAuroStore.getState();
      const frame = externalFrameRef.current;
      const localTelemetry = getLatestAuroTelemetry();
      const isEnabled = frame ? true : store.enabled;

      const styleName = normalizeAuroStyle(frame?.style || store.style);
      const isPlaying = frame ? Boolean(frame.isPlaying ?? frame.is_playing) : localTelemetry.isPlaying;
      const rawBass = frame ? frame.bass : localTelemetry.bass;
      const rawMid = frame ? frame.mid : localTelemetry.mid;
      const rawVocalFlux = frame ? (frame.vocalFlux ?? frame.vocal_flux ?? 0) : localTelemetry.vocalFlux;
      const rawHigh = frame ? (frame.high ?? 0) : localTelemetry.high;
      const rawEnergy = frame ? frame.energy : localTelemetry.energy;
      const rawBeat = frame ? frame.beat : localTelemetry.beat;
      const rawHighBeat = frame ? (frame.highBeat ?? frame.high_beat ?? 0) : localTelemetry.highBeat;
      const rawTempoFactor = frame ? (frame.tempoFactor ?? frame.tempo_factor ?? 0.85) : localTelemetry.tempoFactor;
      const reactivity = Math.max(0, Math.min(1, frame?.reactivity !== undefined ? frame.reactivity : store.reactivity / 100));

      const { activeCount, isTrulySilent } = tickAdaptivePhysics(
        now,
        dt,
        canvas.width,
        canvas.height,
        styleName,
        isEnabled,
        isPlaying,
        rawBass,
        rawVocalFlux,
        rawHigh,
        rawEnergy,
        rawBeat,
        rawHighBeat,
        rawTempoFactor,
        reactivity
      );

      // Zero-Baseline on silence for Cadence & Liquid Edge; unchanged continuous glow for Smooth Flow / Calm
      let targetOpacity = 0.0;
      if (isEnabled) {
        if (styleName === 'cadence') {
          targetOpacity = activeCount > 0 || !isTrulySilent ? 1.0 : 0.0;
        } else if (styleName === 'liquid-edge') {
          targetOpacity = isPlaying && !isTrulySilent ? 1.0 : 0.0;
        } else {
          targetOpacity = 1.0;
        }
      }

      const opacityRate =
        targetOpacity > stateRef.current.opacity
          ? 14.0
          : styleName === 'cadence' || styleName === 'liquid-edge'
            ? 5.0
            : 2.5;
      stateRef.current.opacity += (targetOpacity - stateRef.current.opacity) * Math.min(1.0, dt * opacityRate);

      // Zero-Idle Optimization: Clear canvas to true 0.0 alpha when silent/off
      if (stateRef.current.opacity <= 0.001 || (styleName === 'cadence' && activeCount === 0 && isTrulySilent)) {
        gl.clearColor(0.0, 0.0, 0.0, 0.0);
        gl.clear(gl.COLOR_BUFFER_BIT);
        return;
      }

      const attackLerp = (curr: number, next: number, atkRate: number, relRate: number) => {
        const rate = next > curr ? atkRate : relRate;
        return curr + (next - curr) * Math.min(1.0, dt * rate);
      };
      stateRef.current.bass = attackLerp(stateRef.current.bass, rawBass, 30.0, 10.0);
      stateRef.current.mid = attackLerp(stateRef.current.mid, rawMid, 24.0, 9.0);
      stateRef.current.vocalFlux = attackLerp(stateRef.current.vocalFlux, rawVocalFlux, 34.0, 14.0);
      stateRef.current.energy = attackLerp(stateRef.current.energy, rawEnergy, 22.0, 8.0);
      stateRef.current.beat = attackLerp(stateRef.current.beat, rawBeat, 38.0, 12.0);

      const [resolved1, resolved2] = resolveActiveAuroColors(store, usePlayerStore.getState().currentTrack);
      const hex1 = frame ? frame.color1 : resolved1;
      const hex2 = frame ? frame.color2 : resolved2;

      stateRef.current.targetC1 = hexToRgb(hex1);
      stateRef.current.targetC2 = hexToRgb(hex2);

      const colorLerpRate = Math.min(1.0, dt * 2.5);
      for (let i = 0; i < 3; i++) {
        stateRef.current.c1[i] += (stateRef.current.targetC1[i] - stateRef.current.c1[i]) * colorLerpRate;
        stateRef.current.c2[i] += (stateRef.current.targetC2[i] - stateRef.current.c2[i]) * colorLerpRate;
      }

      const styleInt =
        styleName === 'cadence'
          ? 0
          : styleName === 'smooth_flow'
            ? 1
            : styleName === 'calm'
              ? 2
              : 3;
      const thickness = frame ? frame.thickness : store.thickness;
      const brightness = frame ? frame.brightness : store.brightness;

      gl.useProgram(program);
      gl.uniform2f(uResLoc, canvas.width, canvas.height);
      gl.uniform1f(uTimeLoc, (now - startTime) / 1000);
      gl.uniform1f(uLiquidPhaseLoc, stateRef.current.liquidPhase);
      gl.uniform3fv(uC1Loc, stateRef.current.c1);
      gl.uniform3fv(uC2Loc, stateRef.current.c2);
      gl.uniform1f(uThickLoc, thickness);
      gl.uniform1f(uBrightLoc, brightness);
      gl.uniform1f(uReactivityLoc, reactivity);
      gl.uniform1f(uBassLoc, stateRef.current.bass);
      gl.uniform1f(uMidLoc, stateRef.current.mid);
      gl.uniform1f(uVocalFluxLoc, stateRef.current.vocalFlux);
      gl.uniform1f(uEnergyLoc, stateRef.current.energy);
      gl.uniform1f(uBeatLoc, stateRef.current.beat);
      gl.uniform1i(uStyleLoc, styleInt);
      gl.uniform1f(uOpacityLoc, stateRef.current.opacity);
      if (uRibbonALoc) gl.uniform4fv(uRibbonALoc, stateRef.current.ribbonDataA);
      if (uRibbonBLoc) gl.uniform4fv(uRibbonBLoc, stateRef.current.ribbonDataB);

      gl.clearColor(0.0, 0.0, 0.0, 0.0);
      gl.clear(gl.COLOR_BUFFER_BIT);
      gl.drawArrays(gl.TRIANGLES, 0, 6);
    };

    rafId = requestAnimationFrame(render);

    return () => {
      isRunning = false;
      cancelAnimationFrame(rafId);
      window.removeEventListener('resize', resize);
      if (quadBuffer) gl.deleteBuffer(quadBuffer);
      if (program) gl.deleteProgram(program);
      if (vs) gl.deleteShader(vs);
      if (fs) gl.deleteShader(fs);
    };
  }, []);

  return (
    <canvas
      ref={canvasRef}
      style={{
        background: 'transparent',
        pointerEvents: 'none',
        display: 'block',
        width: '100%',
        height: '100%',
      }}
      className={`pointer-events-none block ${className || 'absolute inset-0 w-full h-full'}`}
    />
  );
};
