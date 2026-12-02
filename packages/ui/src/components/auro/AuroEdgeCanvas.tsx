import React, { useEffect, useRef } from 'react';
import { useAuroStore, AuroStyle } from '../../store/useAuroStore';
import { usePlayerStore } from '../../store/usePlayerStore';
import { getLatestAuroTelemetry, resolveActiveAuroColors } from '../../hooks/useAuroAudioTap';

export interface AuroFrameData {
  bass: number;
  mid: number;
  high?: number;
  energy: number;
  beat: number;
  highBeat?: number;
  high_beat?: number;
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
  colorMix: number; // 0 = Primary (bass/kick), 1 = Secondary (highs/snare)
  thicknessBoost: number;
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
uniform vec3 u_color1;
uniform vec3 u_color2;
uniform float u_thickness;
uniform float u_brightness;
uniform float u_reactivity;
uniform float u_bass;
uniform float u_mid;
uniform float u_energy;
uniform float u_beat;
uniform int u_style; // 0: music_sync, 1: smooth_flow, 2: calm
uniform float u_opacity; // 0.0 to 1.0
uniform vec4 u_ribbonA[12]; // (pos, length, dir, colorMix)
uniform vec4 u_ribbonB[12]; // (intensity, thicknessBoost, unused, unused)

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

  // Quick early reject outside maximum possible perimeter glow zone
  float r = clamp(u_reactivity, 0.0, 1.0);
  float hardMaxReach = (u_style == 0 ? 145.0 : 90.0) * u_thickness;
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

  if (u_style == 0) {
    // ── MUSIC SYNC: Beat-Triggered Traveling Perimeter Ribbons (True Zero Baseline) ──
    float reactiveGain = mix(0.35, 1.45, r);
    float lightAccum = 0.0;
    float weightSum = 0.0;
    vec3 colorAccum = vec3(0.0);
    float ribbonThickMax = 0.0;

    for (int i = 0; i < 12; i++) {
      float rInt = u_ribbonB[i].x;
      if (rInt <= 0.002) continue;

      float rPos = u_ribbonA[i].x;
      float rLen = max(0.015, u_ribbonA[i].y);
      float rDir = u_ribbonA[i].z;
      float rMix = u_ribbonA[i].w;
      float rThick = u_ribbonB[i].y;

      // Signed perimeter travel distance behind ribbon head + tiny leading tip nose
      float signedDelta = mod((rPos - p) * rDir + 1.0, 1.0);
      float noseDelta = 1.0 - signedDelta;

      float shape = 0.0;
      if (signedDelta <= rLen) {
        float normTail = signedDelta / rLen;
        // Bright crisp head + smooth comet fadeout along tail
        shape = exp(-normTail * 3.1) * (1.0 - smoothstep(0.65, 1.0, normTail));
      } else if (noseDelta < 0.010) {
        shape = exp(-noseDelta * 360.0) * 0.9;
      }

      if (shape > 0.002) {
        float contribution = shape * rInt;
        lightAccum += contribution;
        ribbonThickMax = max(ribbonThickMax, shape * rInt * rThick);
        vec3 rColor = mix(u_color1, u_color2, rMix);
        colorAccum += rColor * contribution;
        weightSum += contribution;
      }
    }

    if (lightAccum <= 0.002) {
      fragColor = vec4(0.0);
      return;
    }

    vec3 ribbonColor = colorAccum / max(weightSum, 0.0001);
    float ribbonIntensity = 1.0 - exp(-lightAccum * 1.15);

    float maxReach = (18.0 + (ribbonThickMax * 64.0 + u_bass * 18.0 + u_beat * 16.0) * reactiveGain) * u_thickness;
    if (dist > maxReach) {
      fragColor = vec4(0.0);
      return;
    }

    float coreWidth = 2.0 + (ribbonThickMax * 3.4 + u_beat * 1.4) * reactiveGain;
    float coreGlow = exp(-dist / coreWidth);

    float normDist = dist / max(maxReach, 1.0);
    float haloGlow = exp(-normDist * 3.2) * (1.0 - smoothstep(0.62, 1.0, normDist));

    float totalGlow = coreGlow * 1.45 + haloGlow * 0.85;
    float finalAlpha = clamp(totalGlow * ribbonIntensity * (0.75 + 0.55 * reactiveGain) * u_brightness * u_opacity, 0.0, 1.0);

    if (finalAlpha < 0.002) {
      fragColor = vec4(0.0);
      return;
    }

    fragColor = vec4(ribbonColor * finalAlpha, finalAlpha);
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
      intensity: 0,
      peak: 1,
      age: 0,
      ttl: 1,
    }));

  // Smoothed visual, audio, & ribbon physics state for 60-165Hz render loop
  const stateRef = useRef({
    bass: 0,
    mid: 0,
    high: 0,
    energy: 0,
    beat: 0,
    highBeat: 0,
    prevBassBeat: 0,
    prevHighBeat: 0,
    bassCooldown: 0,
    highCooldown: 0,
    patternStep: 0,
    highPatternStep: 0,
    silenceTime: 0,
    opacity: 0,
    c1: [1.0, 1.0, 1.0] as [number, number, number],
    c2: [0.8, 0.84, 0.88] as [number, number, number],
    targetC1: [1.0, 1.0, 1.0] as [number, number, number],
    targetC2: [0.8, 0.84, 0.88] as [number, number, number],
    ribbons: createEmptyRibbons(),
    ribbonCursor: 0,
    ribbonDataA: new Float32Array(MAX_RIBBONS * 4),
    ribbonDataB: new Float32Array(MAX_RIBBONS * 4),
    lastTime: performance.now(),
  });

  useEffect(() => {
    const canvas = canvasRef.current;
    if (!canvas) return;

    const spawnRibbon = (params: {
      pos: number;
      dir: number;
      speed: number;
      length: number;
      colorMix: number;
      thicknessBoost: number;
      peak: number;
      ttl: number;
    }) => {
      const s = stateRef.current;
      // Prefer an inactive slot; otherwise recycle oldest cursor slot
      let slot = s.ribbons.find((r) => !r.active);
      if (!slot) {
        slot = s.ribbons[s.ribbonCursor % MAX_RIBBONS];
        s.ribbonCursor = (s.ribbonCursor + 1) % MAX_RIBBONS;
      }
      slot.active = true;
      slot.pos = ((params.pos % 1) + 1) % 1;
      slot.dir = params.dir >= 0 ? 1 : -1;
      slot.speed = params.speed;
      slot.length = params.length;
      slot.colorMix = params.colorMix;
      slot.thicknessBoost = params.thicknessBoost;
      slot.peak = params.peak;
      slot.intensity = params.peak;
      slot.age = 0;
      slot.ttl = params.ttl;
    };

    const tickMusicSyncRibbons = (
      dt: number,
      width: number,
      height: number,
      styleName: AuroStyle,
      isEnabled: boolean,
      isPlaying: boolean,
      rawBass: number,
      rawHigh: number,
      rawEnergy: number,
      rawBeat: number,
      rawHighBeat: number,
      reactivity: number
    ) => {
      const s = stateRef.current;
      const W = Math.max(1, width);
      const H = Math.max(1, height);
      const L = 2 * (W + H);
      const topCenter = (0.5 * W) / L;
      const topRight = W / L;
      const bottomRight = (W + H) / L;
      const bottomCenter = (1.5 * W + H) / L;
      const bottomLeft = (2 * W + H) / L;

      s.bassCooldown = Math.max(0, s.bassCooldown - dt);
      s.highCooldown = Math.max(0, s.highCooldown - dt);

      const audioActiveLevel = isPlaying
        ? Math.max(rawBass, rawHigh, rawEnergy, rawBeat, rawHighBeat)
        : 0;
      const isTrulySilent = !isEnabled || !isPlaying || audioActiveLevel < 0.015;

      if (isTrulySilent) {
        s.silenceTime += dt;
      } else {
        s.silenceTime = 0;
      }

      if (styleName === 'music_sync' && !isTrulySilent) {
        // Sensitivity & speed scale with reactivity slider (0..1)
        const bassTrigger = 0.22 - reactivity * 0.10; // 0.22 calm -> 0.12 punchy
        const highTrigger = 0.18 - reactivity * 0.09; // 0.18 calm -> 0.09 snappy
        const beatDelta = rawBeat - s.prevBassBeat;
        const highDelta = rawHighBeat - s.prevHighBeat;

        // 1. Symmetrical Primary Color Ribbons on Bass / Kick Transients
        const shouldSpawnBass =
          s.bassCooldown <= 0 &&
          ((beatDelta > 0.09 && rawBeat > bassTrigger * 0.85) ||
            (rawBeat > bassTrigger + 0.10 && rawBass > 0.16));

        if (shouldSpawnBass) {
          const baseSpeed = 0.34 + reactivity * 0.56 + rawEnergy * 0.28;
          const arcLen = 0.12 + reactivity * 0.13 + Math.min(0.06, rawBass * 0.08);
          const thick = 0.95 + reactivity * 0.50;
          const peak = Math.min(1.25, 0.72 + rawBeat * 0.50);
          const ttl = Math.max(0.55, 1.05 - reactivity * 0.28);

          const step = s.patternStep % 4;
          s.patternStep++;
          if (step === 0) {
            // Burst symmetrically from Bottom-Center racing up both sides toward Top
            spawnRibbon({ pos: bottomCenter, dir: 1, speed: baseSpeed, length: arcLen, colorMix: 0, thicknessBoost: thick, peak, ttl });
            spawnRibbon({ pos: bottomCenter, dir: -1, speed: baseSpeed, length: arcLen, colorMix: 0, thicknessBoost: thick, peak, ttl });
          } else if (step === 1) {
            // Launch from Opposite Diagonal Corners (Top-Left & Bottom-Right)
            spawnRibbon({ pos: 0.0, dir: 1, speed: baseSpeed, length: arcLen, colorMix: 0, thicknessBoost: thick, peak, ttl });
            spawnRibbon({ pos: bottomRight, dir: 1, speed: baseSpeed, length: arcLen, colorMix: 0, thicknessBoost: thick, peak, ttl });
          } else if (step === 2) {
            // Split symmetrically from Top-Center outward
            spawnRibbon({ pos: topCenter, dir: 1, speed: baseSpeed, length: arcLen, colorMix: 0, thicknessBoost: thick, peak, ttl });
            spawnRibbon({ pos: topCenter, dir: -1, speed: baseSpeed, length: arcLen, colorMix: 0, thicknessBoost: thick, peak, ttl });
          } else {
            // Launch from Opposite Anti-Diagonal Corners (Top-Right & Bottom-Left)
            spawnRibbon({ pos: topRight, dir: -1, speed: baseSpeed, length: arcLen, colorMix: 0, thicknessBoost: thick, peak, ttl });
            spawnRibbon({ pos: bottomLeft, dir: -1, speed: baseSpeed, length: arcLen, colorMix: 0, thicknessBoost: thick, peak, ttl });
          }

          // Shorter cooldown during dense drops / higher reactivity for chorus overlap
          const chorusDensity = rawEnergy > 0.26 ? 0.08 : 0.0;
          s.bassCooldown = Math.max(0.15, 0.34 - reactivity * 0.14 - chorusDensity);
        }

        // 2. Symmetrical Faster Secondary Streaks on Snares / Highs / Vocal Swells
        const shouldSpawnHigh =
          s.highCooldown <= 0 &&
          ((highDelta > 0.05 && rawHighBeat > highTrigger * 0.85) ||
            (rawHigh > 0.24 && reactivity > 0.25));

        if (shouldSpawnHigh) {
          const fastSpeed = 0.50 + reactivity * 0.72 + rawHigh * 0.35;
          const sleekLen = 0.065 + reactivity * 0.07;
          const thinBoost = 0.58 + reactivity * 0.28;
          const peak = Math.min(1.15, 0.62 + rawHighBeat * 0.55 + rawHigh * 0.35);
          const ttl = Math.max(0.42, 0.82 - reactivity * 0.24);

          const hStep = s.highPatternStep % 2;
          s.highPatternStep++;
          if (hStep === 0) {
            // Mirror Top-Center split
            spawnRibbon({ pos: topCenter, dir: 1, speed: fastSpeed, length: sleekLen, colorMix: 1, thicknessBoost: thinBoost, peak, ttl });
            spawnRibbon({ pos: topCenter, dir: -1, speed: fastSpeed, length: sleekLen, colorMix: 1, thicknessBoost: thinBoost, peak, ttl });
          } else {
            // Mirror Top-Right / Bottom-Left racing pair
            spawnRibbon({ pos: topRight, dir: 1, speed: fastSpeed, length: sleekLen, colorMix: 1, thicknessBoost: thinBoost, peak, ttl });
            spawnRibbon({ pos: bottomLeft, dir: 1, speed: fastSpeed, length: sleekLen, colorMix: 1, thicknessBoost: thinBoost, peak, ttl });
          }

          s.highCooldown = Math.max(0.14, 0.30 - reactivity * 0.12 - (rawHigh > 0.25 ? 0.05 : 0));
        }
      }

      s.prevBassBeat = rawBeat;
      s.prevHighBeat = rawHighBeat;

      // Advance active ribbons & decay sharply to pitch black on silence
      let activeCount = 0;
      const decayMult = isTrulySilent ? 2.4 : 1.0;

      for (let i = 0; i < MAX_RIBBONS; i++) {
        const rb = s.ribbons[i];
        if (!rb.active) {
          s.ribbonDataB[i * 4] = 0;
          continue;
        }
        rb.age += dt * decayMult;
        if (rb.age >= rb.ttl) {
          rb.active = false;
          rb.intensity = 0;
          s.ribbonDataB[i * 4] = 0;
          continue;
        }
        rb.pos = ((rb.pos + rb.dir * rb.speed * dt) % 1 + 1) % 1;
        const progress = rb.age / rb.ttl;
        // Immediate full-intensity burst fading smoothly down cleanly to 0
        rb.intensity = rb.peak * Math.pow(1 - progress, 1.55);

        s.ribbonDataA[i * 4] = rb.pos;
        s.ribbonDataA[i * 4 + 1] = rb.length;
        s.ribbonDataA[i * 4 + 2] = rb.dir;
        s.ribbonDataA[i * 4 + 3] = rb.colorMix;

        s.ribbonDataB[i * 4] = rb.intensity;
        s.ribbonDataB[i * 4 + 1] = rb.thicknessBoost;
        activeCount++;
      }

      return { activeCount, isTrulySilent };
    };

    // True transparent WebGL2 Context with premultiplied alpha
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
      // 2D Canvas Fallback: draws Smooth Flow / Calm full border OR Music Sync traveling arcs
      const ctx2d = canvas.getContext('2d');
      const render2d = (now: number) => {
        if (!isRunning) return;
        rafId = requestAnimationFrame(render2d);
        if (!ctx2d) return;

        const dt = Math.min((now - stateRef.current.lastTime) / 1000, 0.1);
        stateRef.current.lastTime = now;

        const store = useAuroStore.getState();
        const frame = externalFrameRef.current;
        const telemetry = getLatestAuroTelemetry();
        const isEnabled = frame ? true : store.enabled;
        const styleName: AuroStyle = (frame?.style as AuroStyle) || store.style;

        const isPlaying = frame ? Boolean(frame.isPlaying ?? frame.is_playing) : telemetry.isPlaying;
        const rawBass = frame ? frame.bass : telemetry.bass;
        const rawHigh = frame ? (frame.high ?? 0) : telemetry.high;
        const rawEnergy = frame ? frame.energy : telemetry.energy;
        const rawBeat = frame ? frame.beat : telemetry.beat;
        const rawHighBeat = frame ? (frame.highBeat ?? frame.high_beat ?? 0) : telemetry.highBeat;
        const reactivity = Math.max(0, Math.min(1, frame?.reactivity !== undefined ? frame.reactivity : store.reactivity / 100));

        const { activeCount } = tickMusicSyncRibbons(
          dt,
          canvas.width,
          canvas.height,
          styleName,
          isEnabled,
          isPlaying,
          rawBass,
          rawHigh,
          rawEnergy,
          rawBeat,
          rawHighBeat,
          reactivity
        );

        const targetOpacity = isEnabled
          ? styleName === 'music_sync'
            ? (activeCount > 0 ? 1.0 : 0.0)
            : 1.0
          : 0.0;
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
        if (styleName === 'music_sync') {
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
            ctx2d.strokeStyle = rb.colorMix > 0.5 ? hex2 : hex1;
            ctx2d.lineWidth = Math.max(3, 14 * thickness * rb.thicknessBoost);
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

    // Compile WebGL2 Shader Program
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

    // Full-screen quad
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
    const uC1Loc = gl.getUniformLocation(program, 'u_color1');
    const uC2Loc = gl.getUniformLocation(program, 'u_color2');
    const uThickLoc = gl.getUniformLocation(program, 'u_thickness');
    const uBrightLoc = gl.getUniformLocation(program, 'u_brightness');
    const uReactivityLoc = gl.getUniformLocation(program, 'u_reactivity');
    const uBassLoc = gl.getUniformLocation(program, 'u_bass');
    const uMidLoc = gl.getUniformLocation(program, 'u_mid');
    const uEnergyLoc = gl.getUniformLocation(program, 'u_energy');
    const uBeatLoc = gl.getUniformLocation(program, 'u_beat');
    const uStyleLoc = gl.getUniformLocation(program, 'u_style');
    const uOpacityLoc = gl.getUniformLocation(program, 'u_opacity');
    const uRibbonALoc = gl.getUniformLocation(program, 'u_ribbonA[0]');
    const uRibbonBLoc = gl.getUniformLocation(program, 'u_ribbonB[0]');

    // Premultiplied alpha blend state
    gl.enable(gl.BLEND);
    gl.blendFunc(gl.ONE, gl.ONE_MINUS_SRC_ALPHA);

    const startTime = performance.now();

    const render = (now: number) => {
      if (!isRunning) return;
      rafId = requestAnimationFrame(render);

      const dt = Math.min((now - stateRef.current.lastTime) / 1000, 0.1);
      stateRef.current.lastTime = now;

      const store = useAuroStore.getState();
      const frame = externalFrameRef.current;
      const localTelemetry = getLatestAuroTelemetry();
      const isEnabled = frame ? true : store.enabled;

      const styleName: AuroStyle = (frame?.style as AuroStyle) || store.style;
      const isPlaying = frame ? Boolean(frame.isPlaying ?? frame.is_playing) : localTelemetry.isPlaying;
      const rawBass = frame ? frame.bass : localTelemetry.bass;
      const rawMid = frame ? frame.mid : localTelemetry.mid;
      const rawHigh = frame ? (frame.high ?? 0) : localTelemetry.high;
      const rawEnergy = frame ? frame.energy : localTelemetry.energy;
      const rawBeat = frame ? frame.beat : localTelemetry.beat;
      const rawHighBeat = frame ? (frame.highBeat ?? frame.high_beat ?? 0) : localTelemetry.highBeat;
      const reactivity = Math.max(0, Math.min(1, frame?.reactivity !== undefined ? frame.reactivity : store.reactivity / 100));

      const { activeCount, isTrulySilent } = tickMusicSyncRibbons(
        dt,
        canvas.width,
        canvas.height,
        styleName,
        isEnabled,
        isPlaying,
        rawBass,
        rawHigh,
        rawEnergy,
        rawBeat,
        rawHighBeat,
        reactivity
      );

      // Zero-Baseline on silence for Music Sync; unchanged continuous glow for Smooth Flow / Calm
      let targetOpacity = 0.0;
      if (isEnabled) {
        if (styleName === 'music_sync') {
          targetOpacity = activeCount > 0 || !isTrulySilent ? 1.0 : 0.0;
        } else {
          targetOpacity = 1.0;
        }
      }

      const opacityRate = targetOpacity > stateRef.current.opacity ? 14.0 : (styleName === 'music_sync' ? 5.5 : 2.5);
      stateRef.current.opacity += (targetOpacity - stateRef.current.opacity) * Math.min(1.0, dt * opacityRate);

      // Zero-Idle Optimization: Clear canvas to true 0.0 alpha when off or quiet in Music Sync
      if (stateRef.current.opacity <= 0.001 || (styleName === 'music_sync' && activeCount === 0 && isTrulySilent)) {
        gl.clearColor(0.0, 0.0, 0.0, 0.0);
        gl.clear(gl.COLOR_BUFFER_BIT);
        return;
      }

      // Asymmetric attack / decay envelope
      const attackLerp = (curr: number, next: number, atkRate: number, relRate: number) => {
        const rate = next > curr ? atkRate : relRate;
        return curr + (next - curr) * Math.min(1.0, dt * rate);
      };
      stateRef.current.bass = attackLerp(stateRef.current.bass, rawBass, 30.0, 10.0);
      stateRef.current.mid = attackLerp(stateRef.current.mid, rawMid, 24.0, 9.0);
      stateRef.current.energy = attackLerp(stateRef.current.energy, rawEnergy, 22.0, 8.0);
      stateRef.current.beat = attackLerp(stateRef.current.beat, rawBeat, 38.0, 12.0);

      // Color crossfade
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

      const styleInt = styleName === 'music_sync' ? 0 : styleName === 'smooth_flow' ? 1 : 2;
      const thickness = frame ? frame.thickness : store.thickness;
      const brightness = frame ? frame.brightness : store.brightness;

      gl.useProgram(program);
      gl.uniform2f(uResLoc, canvas.width, canvas.height);
      gl.uniform1f(uTimeLoc, (now - startTime) / 1000);
      gl.uniform3fv(uC1Loc, stateRef.current.c1);
      gl.uniform3fv(uC2Loc, stateRef.current.c2);
      gl.uniform1f(uThickLoc, thickness);
      gl.uniform1f(uBrightLoc, brightness);
      gl.uniform1f(uReactivityLoc, reactivity);
      gl.uniform1f(uBassLoc, stateRef.current.bass);
      gl.uniform1f(uMidLoc, stateRef.current.mid);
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
