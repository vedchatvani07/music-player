import React, { useEffect, useRef } from 'react';
import { getAudioAnalyser } from '../../hooks/useAudioPlayer';
import { getLatestAuroTelemetry } from '../../hooks/useAuroAudioTap';
import { extractAlbumColors } from '../../lib/colorExtractor';

export interface LivingCoverCanvasProps {
  albumArtUrl?: string | null;
  isPlaying: boolean;
  intensity?: number;
  accentPrimary?: string;
  accentSecondary?: string;
  className?: string;
}

type RgbVec = [number, number, number];

const VERTEX_SHADER_SOURCE = `#version 300 es
precision highp float;
in vec2 aPosition;
out vec2 vUv;
void main() {
  vUv = aPosition * 0.5 + 0.5;
  gl_Position = vec4(aPosition, 0.0, 1.0);
}
`;

const FRAGMENT_SHADER_SOURCE = `#version 300 es
precision highp float;

in vec2 vUv;
out vec4 fragColor;

uniform sampler2D uTexture;
uniform float uHasTexture;
uniform vec2 uResolution;
uniform vec2 uTexSize;
uniform float uTime;
uniform float uMotionTime;
uniform float uBass;
uniform float uEnergy;
uniform float uIntensity;
uniform vec3 uColorPrimary;
uniform vec3 uColorAccent;
uniform vec3 uColorDeep;

float hash21(vec2 p) {
  p = fract(p * vec2(123.34, 456.21));
  p += dot(p, p + 45.32);
  return fract(p.x * p.y);
}

// 2D Simplex-like smooth value noise + 3-octave FBM
float valueNoise(vec2 p) {
  vec2 i = floor(p);
  vec2 f = fract(p);
  vec2 u = f * f * (3.0 - 2.0 * f);
  float a = hash21(i);
  float b = hash21(i + vec2(1.0, 0.0));
  float c = hash21(i + vec2(0.0, 1.0));
  float d = hash21(i + vec2(1.0, 1.0));
  return mix(mix(a, b, u.x), mix(c, d, u.x), u.y);
}

float fbm(vec2 p) {
  float value = 0.0;
  float amp = 0.52;
  mat2 rot = mat2(0.80, -0.60, 0.60, 0.80);
  for (int i = 0; i < 3; i++) {
    value += amp * valueNoise(p);
    p = rot * p * 2.02 + vec2(17.1, 31.7);
    amp *= 0.5;
  }
  return value;
}

vec2 computeCoverUv(vec2 uv, vec2 res, vec2 tex, float zoom, vec2 pan) {
  vec2 centered = uv - 0.5;
  float resAspect = res.x / max(res.y, 1.0);
  float texAspect = tex.x / max(tex.y, 1.0);
  vec2 aspectScale = vec2(1.0);
  if (resAspect > texAspect) {
    aspectScale.y = texAspect / resAspect;
  } else {
    aspectScale.x = resAspect / texAspect;
  }
  return (centered * aspectScale) / max(zoom, 0.01) + 0.5 + pan;
}

vec3 sampleBlurredCover(vec2 sampleUv, float blurRadius) {
  vec3 c = texture(uTexture, clamp(sampleUv, 0.002, 0.998)).rgb * 0.28;
  float angleStep = 1.04719755; // 60 deg
  for (int i = 0; i < 6; i++) {
    float a = float(i) * angleStep;
    vec2 offset = vec2(cos(a), sin(a)) * blurRadius;
    c += texture(uTexture, clamp(sampleUv + offset, 0.002, 0.998)).rgb * 0.12;
  }
  return c;
}

vec3 acesFilmic(vec3 x) {
  const float a = 2.51;
  const float b = 0.03;
  const float c = 2.43;
  const float d = 0.59;
  const float e = 0.14;
  return clamp((x * (a * x + b)) / (x * (c * x + d) + e), 0.0, 1.0);
}

void main() {
  vec2 uv = vUv;
  float safeResY = max(uResolution.y, 1.0);
  vec2 aspectUv = vec2((uv.x - 0.5) * (uResolution.x / safeResY), uv.y - 0.5);
  float inten = clamp(uIntensity, 0.0, 2.0);

  // 1. Deep Obsidian Base + shadow tint
  vec3 baseObsidian = vec3(0.015, 0.015, 0.022);
  float baseFlow = fbm(aspectUv * 1.45 + vec2(uMotionTime * 0.035, -uMotionTime * 0.028));
  vec3 scene = baseObsidian + uColorDeep * (0.28 + 0.36 * baseFlow);

  // 2. Organic Random-Zone Reveal Masks (4 orbiting soft metaball fields + FBM domain warp)
  vec2 warp = vec2(
    fbm(aspectUv * 1.8 + vec2(uMotionTime * 0.06, 0.0)),
    fbm(aspectUv * 1.8 + vec2(4.2, -uMotionTime * 0.055))
  ) - 0.5;
  vec2 warpedUv = aspectUv + warp * 0.28;

  vec2 z1 = vec2(0.42 * sin(uMotionTime * 0.17 + 0.4), 0.24 * cos(uMotionTime * 0.13));
  vec2 z2 = vec2(0.46 * cos(uMotionTime * 0.14 + 2.1), -0.25 * sin(uMotionTime * 0.16 + 1.0));
  vec2 z3 = vec2(-0.36 * sin(uMotionTime * 0.11 + 4.3), 0.27 * sin(uMotionTime * 0.19 + 0.7));
  vec2 z4 = vec2(0.28 * cos(uMotionTime * 0.12 + 5.2), 0.21 * cos(uMotionTime * 0.15 + 3.1));

  float field1 = exp(-dot(warpedUv - z1, warpedUv - z1) * (3.1 - uEnergy * 0.65));
  float field2 = exp(-dot(warpedUv - z2, warpedUv - z2) * (3.3 - uBass * 0.70));
  float field3 = exp(-dot(warpedUv - z3, warpedUv - z3) * 3.6);
  float field4 = exp(-dot(warpedUv - z4, warpedUv - z4) * 3.8);

  float combinedField = field1 * 0.85 + field2 * 0.85 + field3 * 0.65 + field4 * 0.55;
  float revealMask = smoothstep(0.24, 0.92, combinedField + (baseFlow - 0.45) * 0.22);

  // 3. Selective Artwork Emergence ONLY inside drifting reveal pockets
  if (uHasTexture > 0.5) {
    float zoom = 1.18 + 0.07 * sin(uMotionTime * 0.14) + uBass * 0.045 * inten;
    vec2 pan = vec2(0.032 * sin(uMotionTime * 0.11), 0.025 * cos(uMotionTime * 0.09));
    vec2 sampleUv = computeCoverUv(uv, uResolution, uTexSize, zoom, pan);

    float blurAmt = mix(0.024, 0.011, revealMask) + uBass * 0.008 * inten;
    vec3 artSample = sampleBlurredCover(sampleUv, blurAmt);

    // Rich tint harmony so emerged cover zones feel volumetric and silky
    vec3 artTinted = mix(artSample, artSample * mix(uColorPrimary, vec3(1.0), 0.52), 0.30);
    scene = mix(scene, artTinted * (0.72 + 0.34 * uEnergy), revealMask * 0.78);
  }

  // 4. Glossy Luminous Sheen ("Shiny Fading") tinted by Primary & Accent hues
  float primaryAura = (field1 * 0.9 + field3 * 0.55) * (0.42 + 0.48 * uEnergy) * inten;
  float accentAura = (field2 * 0.9 + field4 * 0.55) * (0.38 + 0.46 * uBass) * inten;
  scene += uColorPrimary * primaryAura * 0.68;
  scene += uColorAccent * accentAura * 0.62;

  // Dual slow-sweeping volumetric specular sheen washes
  float sweepA = aspectUv.x * 0.68 + aspectUv.y * 0.46 - mod(uMotionTime * 0.085, 3.2) + 1.6;
  float sheenA = exp(-sweepA * sweepA * 9.5) * (0.14 + 0.16 * uEnergy) * (0.35 + 0.65 * revealMask) * inten;

  float sweepB = -aspectUv.x * 0.54 + aspectUv.y * 0.62 - mod(uMotionTime * 0.062 + 1.1, 3.4) + 1.7;
  float sheenB = exp(-sweepB * sweepB * 11.0) * (0.11 + 0.14 * uBass) * inten;

  scene += mix(uColorPrimary, vec3(1.0), 0.25) * sheenA;
  scene += mix(uColorAccent, vec3(1.0), 0.22) * sheenB;

  // 5. ACES Filmic Tone Mapping for glossy luminosity without white clipping
  scene = acesFilmic(scene * 1.18);

  // 6. Strong smooth cinematic edge vignette preserving lyric & chrome readability
  float vigDist = length(aspectUv * vec2(0.76, 0.96));
  float vignette = 1.0 - smoothstep(0.18, 1.06, vigDist);
  scene *= mix(0.24, 0.92, vignette);

  // Ultra-fine monochrome film grain (~0.015) strictly for anti-banding
  float grain = (hash21(uv * uResolution + fract(uTime * 19.7)) - 0.5) * 0.015;
  scene = clamp(scene + grain, 0.0, 1.0);

  fragColor = vec4(scene, 1.0);
}
`;

function rgbToHsl(r: number, g: number, b: number): [number, number, number] {
  const max = Math.max(r, g, b);
  const min = Math.min(r, g, b);
  const l = (max + min) * 0.5;
  if (max === min) return [0, 0, l];
  const d = max - min;
  const s = l > 0.5 ? d / (2 - max - min) : d / (max + min);
  let h = 0;
  if (max === r) h = (g - b) / d + (g < b ? 6 : 0);
  else if (max === g) h = (b - r) / d + 2;
  else h = (r - g) / d + 4;
  return [h / 6, s, l];
}

function hslToRgb(h: number, s: number, l: number): RgbVec {
  const hue = ((h % 1) + 1) % 1;
  const sat = Math.max(0, Math.min(1, s));
  const lum = Math.max(0, Math.min(1, l));
  if (sat === 0) return [lum, lum, lum];
  const q = lum < 0.5 ? lum * (1 + sat) : lum + sat - lum * sat;
  const p = 2 * lum - q;
  const hue2rgb = (t: number) => {
    const tt = ((t % 1) + 1) % 1;
    if (tt < 1 / 6) return p + (q - p) * 6 * tt;
    if (tt < 0.5) return q;
    if (tt < 2 / 3) return p + (q - p) * (2 / 3 - tt) * 6;
    return p;
  };
  return [hue2rgb(hue + 1 / 3), hue2rgb(hue), hue2rgb(hue - 1 / 3)];
}

function boostAndBalanceRgb(rgb: RgbVec, satScale = 1.2, minLum = 0.28, maxLum = 0.58): RgbVec {
  const [h, s, l] = rgbToHsl(rgb[0], rgb[1], rgb[2]);
  const boostedS = Math.min(0.98, Math.max(0.42, s * satScale));
  const balancedL = Math.max(minLum, Math.min(maxLum, l));
  return hslToRgb(h, boostedS, balancedL);
}

function deriveDeepTint(rgb: RgbVec): RgbVec {
  const [h, s] = rgbToHsl(rgb[0], rgb[1], rgb[2]);
  return hslToRgb(h, Math.min(0.95, Math.max(0.45, s * 1.25)), 0.14);
}

function rgbVecToHex(rgb: RgbVec): string {
  const toHex = (v: number) =>
    Math.max(0, Math.min(255, Math.round(v * 255)))
      .toString(16)
      .padStart(2, '0');
  return `#${toHex(rgb[0])}${toHex(rgb[1])}${toHex(rgb[2])}`;
}

function hexToRgbNorm(hex?: string, fallback: RgbVec = [0.68, 0.16, 0.24]): RgbVec {
  if (!hex) return fallback;
  const normalized = hex.trim().replace('#', '');
  if (normalized.length === 3) {
    const r = parseInt(normalized[0] + normalized[0], 16) / 255;
    const g = parseInt(normalized[1] + normalized[1], 16) / 255;
    const b = parseInt(normalized[2] + normalized[2], 16) / 255;
    if (!Number.isNaN(r) && !Number.isNaN(g) && !Number.isNaN(b)) return [r, g, b];
  }
  if (normalized.length >= 6) {
    const r = parseInt(normalized.slice(0, 2), 16) / 255;
    const g = parseInt(normalized.slice(2, 4), 16) / 255;
    const b = parseInt(normalized.slice(4, 6), 16) / 255;
    if (!Number.isNaN(r) && !Number.isNaN(g) && !Number.isNaN(b)) return [r, g, b];
  }
  const rgbMatch = hex.match(/rgba?\((\d+),\s*(\d+),\s*(\d+)/i);
  if (rgbMatch) {
    return [
      Math.min(1, Number(rgbMatch[1]) / 255),
      Math.min(1, Number(rgbMatch[2]) / 255),
      Math.min(1, Number(rgbMatch[3]) / 255),
    ];
  }
  return fallback;
}

/**
 * Extracts 3 vibrant, non-muddy colors ([primary, accent, deep]) directly from an HTMLImageElement.
 * Returns null if pixel read fails (e.g., CORS taint).
 */
export function extractLivingPaletteFromImage(
  img: HTMLImageElement
): { primary: RgbVec; accent: RgbVec; deep: RgbVec } | null {
  try {
    const size = 48;
    const canvas = document.createElement('canvas');
    canvas.width = size;
    canvas.height = size;
    const ctx = canvas.getContext('2d', { willReadFrequently: true });
    if (!ctx) return null;
    ctx.drawImage(img, 0, 0, size, size);
    const pixels = ctx.getImageData(0, 0, size, size).data;

    const BINS = 24;
    const binWeight = new Float32Array(BINS);
    const binR = new Float32Array(BINS);
    const binG = new Float32Array(BINS);
    const binB = new Float32Array(BINS);

    for (let i = 0; i < pixels.length; i += 4) {
      if (pixels[i + 3] < 128) continue;
      const r = pixels[i] / 255;
      const g = pixels[i + 1] / 255;
      const b = pixels[i + 2] / 255;
      const [h, s, l] = rgbToHsl(r, g, b);

      // Reject washed-out beige/whites, flat greys, dark crush, and low-chroma browns
      if (s < 0.22 || l < 0.08 || l > 0.88) continue;
      // Gently penalize dull beige/tan mid-luminance hues
      const lumBalance = 1.0 - Math.abs(l - 0.48) * 1.35;
      if (lumBalance <= 0.1) continue;

      const weight = Math.pow(s, 1.35) * lumBalance;
      const bin = Math.min(BINS - 1, Math.floor(h * BINS));
      binWeight[bin] += weight;
      binR[bin] += r * weight;
      binG[bin] += g * weight;
      binB[bin] += b * weight;
    }

    let bestBin = -1;
    let bestScore = 0;
    for (let b = 0; b < BINS; b++) {
      if (binWeight[b] > bestScore) {
        bestScore = binWeight[b];
        bestBin = b;
      }
    }

    if (bestBin === -1 || bestScore <= 0) {
      return null;
    }

    const rawPrimary: RgbVec = [
      binR[bestBin] / binWeight[bestBin],
      binG[bestBin] / binWeight[bestBin],
      binB[bestBin] / binWeight[bestBin],
    ];
    const primary = boostAndBalanceRgb(rawPrimary, 1.22, 0.30, 0.56);

    // Find secondary contrasting hue bin at least ~52 deg apart on color wheel
    let accentBin = -1;
    let accentScore = 0;
    for (let b = 0; b < BINS; b++) {
      const dist = Math.min(Math.abs(b - bestBin), BINS - Math.abs(b - bestBin));
      if (dist >= 4 && binWeight[b] > accentScore) {
        accentScore = binWeight[b];
        accentBin = b;
      }
    }

    let accent: RgbVec;
    if (accentBin !== -1 && accentScore > bestScore * 0.08) {
      const rawAccent: RgbVec = [
        binR[accentBin] / binWeight[accentBin],
        binG[accentBin] / binWeight[accentBin],
        binB[accentBin] / binWeight[accentBin],
      ];
      accent = boostAndBalanceRgb(rawAccent, 1.24, 0.34, 0.60);
    } else {
      const [h, s, l] = rgbToHsl(primary[0], primary[1], primary[2]);
      accent = hslToRgb(h + 0.16, Math.min(0.95, s * 1.15), Math.min(0.62, l + 0.08));
    }

    const deep = deriveDeepTint(primary);
    return { primary, accent, deep };
  } catch {
    return null;
  }
}

function compileShader(gl: WebGL2RenderingContext, type: number, source: string): WebGLShader | null {
  const shader = gl.createShader(type);
  if (!shader) return null;
  gl.shaderSource(shader, source);
  gl.compileShader(shader);
  if (!gl.getShaderParameter(shader, gl.COMPILE_STATUS)) {
    gl.deleteShader(shader);
    return null;
  }
  return shader;
}

export const LivingCoverCanvas: React.FC<LivingCoverCanvasProps> = ({
  albumArtUrl,
  isPlaying,
  intensity = 1.0,
  accentPrimary,
  accentSecondary,
  className = '',
}) => {
  const canvasRef = useRef<HTMLCanvasElement | null>(null);
  const propsRef = useRef({ isPlaying, intensity });
  propsRef.current = { isPlaying, intensity };

  // Target palette updated on track load; current palette smoothly lerps (~1.2s) inside render loop
  const paletteStateRef = useRef<{
    targetPrimary: RgbVec;
    targetAccent: RgbVec;
    targetDeep: RgbVec;
    curPrimary: RgbVec;
    curAccent: RgbVec;
    curDeep: RgbVec;
  }>({
    targetPrimary: boostAndBalanceRgb(hexToRgbNorm(accentPrimary, [0.76, 0.15, 0.25]), 1.18),
    targetAccent: boostAndBalanceRgb(hexToRgbNorm(accentSecondary, [0.16, 0.56, 0.92]), 1.2),
    targetDeep: deriveDeepTint(hexToRgbNorm(accentPrimary, [0.76, 0.15, 0.25])),
    curPrimary: boostAndBalanceRgb(hexToRgbNorm(accentPrimary, [0.76, 0.15, 0.25]), 1.18),
    curAccent: boostAndBalanceRgb(hexToRgbNorm(accentSecondary, [0.16, 0.56, 0.92]), 1.2),
    curDeep: deriveDeepTint(hexToRgbNorm(accentPrimary, [0.76, 0.15, 0.25])),
  });

  const glResourceRef = useRef<{
    gl: WebGL2RenderingContext | null;
    texture: WebGLTexture | null;
    hasTexture: boolean;
    texSize: [number, number];
    forceFallback2d: boolean;
    fallbackImg: HTMLImageElement | null;
  }>({
    gl: null,
    texture: null,
    hasTexture: false,
    texSize: [1, 1],
    forceFallback2d: false,
    fallbackImg: null,
  });

  const applyTargetPalette = (primary: RgbVec, accent: RgbVec, deep?: RgbVec) => {
    paletteStateRef.current.targetPrimary = primary;
    paletteStateRef.current.targetAccent = accent;
    paletteStateRef.current.targetDeep = deep || deriveDeepTint(primary);
  };

  // Fallback color update from props / colorExtractor when offscreen pixel read is unavailable
  useEffect(() => {
    if (accentPrimary || accentSecondary) {
      const p = boostAndBalanceRgb(hexToRgbNorm(accentPrimary, [0.76, 0.15, 0.25]), 1.18);
      const a = boostAndBalanceRgb(hexToRgbNorm(accentSecondary, [0.16, 0.56, 0.92]), 1.2);
      applyTargetPalette(p, a, deriveDeepTint(p));
    }
    if (!albumArtUrl) return;
    let cancelled = false;
    extractAlbumColors(albumArtUrl)
      .then(([pHex, sHex]) => {
        if (cancelled || accentPrimary || accentSecondary) return;
        const p = boostAndBalanceRgb(hexToRgbNorm(pHex, [0.76, 0.15, 0.25]), 1.18);
        const a = boostAndBalanceRgb(hexToRgbNorm(sHex, [0.16, 0.56, 0.92]), 1.2);
        applyTargetPalette(p, a, deriveDeepTint(p));
      })
      .catch(() => {});
    return () => {
      cancelled = true;
    };
  }, [albumArtUrl, accentPrimary, accentSecondary]);

  // Load album art texture safely with UNPACK_FLIP_Y_WEBGL=true (and non-CORS Canvas2D fallback)
  useEffect(() => {
    const res = glResourceRef.current;
    if (!albumArtUrl) {
      res.hasTexture = false;
      res.fallbackImg = null;
      return;
    }

    let cancelled = false;
    const corsImg = new Image();
    corsImg.crossOrigin = 'anonymous';
    corsImg.decoding = 'async';

    corsImg.onload = () => {
      if (cancelled) return;
      res.fallbackImg = corsImg;
      res.texSize = [Math.max(1, corsImg.naturalWidth || 1), Math.max(1, corsImg.naturalHeight || 1)];

      const rich = extractLivingPaletteFromImage(corsImg);
      if (rich) {
        applyTargetPalette(rich.primary, rich.accent, rich.deep);
      }

      const gl = res.gl;
      if (gl && !res.forceFallback2d && res.texture) {
        try {
          gl.bindTexture(gl.TEXTURE_2D, res.texture);
          gl.pixelStorei(gl.UNPACK_FLIP_Y_WEBGL, true);
          gl.texImage2D(gl.TEXTURE_2D, 0, gl.RGBA, gl.RGBA, gl.UNSIGNED_BYTE, corsImg);
          gl.generateMipmap(gl.TEXTURE_2D);
          res.hasTexture = true;
          return;
        } catch {
          res.forceFallback2d = true;
        }
      }
      res.hasTexture = true;
    };

    corsImg.onerror = () => {
      if (cancelled) return;
      const rawImg = new Image();
      rawImg.decoding = 'async';
      rawImg.onload = () => {
        if (cancelled) return;
        res.forceFallback2d = true;
        res.fallbackImg = rawImg;
        res.texSize = [Math.max(1, rawImg.naturalWidth || 1), Math.max(1, rawImg.naturalHeight || 1)];
        res.hasTexture = true;
      };
      rawImg.onerror = () => {
        if (cancelled) return;
        res.hasTexture = false;
        res.fallbackImg = null;
      };
      rawImg.src = albumArtUrl;
    };

    corsImg.src = albumArtUrl;

    return () => {
      cancelled = true;
    };
  }, [albumArtUrl]);

  // Render loop: WebGL2 primary + seamless Canvas2D fallback (zero bokeh dots)
  useEffect(() => {
    const canvas = canvasRef.current;
    if (!canvas) return;

    const res = glResourceRef.current;
    let gl: WebGL2RenderingContext | null = null;
    let program: WebGLProgram | null = null;
    let vao: WebGLVertexArrayObject | null = null;
    let vbo: WebGLBuffer | null = null;
    let texture: WebGLTexture | null = null;
    let ctx2d: CanvasRenderingContext2D | null = null;

    try {
      gl = canvas.getContext('webgl2', {
        alpha: false,
        antialias: false,
        powerPreference: 'low-power',
      });
    } catch {
      gl = null;
    }

    let uTimeLoc: WebGLUniformLocation | null = null;
    let uMotionTimeLoc: WebGLUniformLocation | null = null;
    let uResLoc: WebGLUniformLocation | null = null;
    let uTexSizeLoc: WebGLUniformLocation | null = null;
    let uHasTexLoc: WebGLUniformLocation | null = null;
    let uBassLoc: WebGLUniformLocation | null = null;
    let uEnergyLoc: WebGLUniformLocation | null = null;
    let uIntensityLoc: WebGLUniformLocation | null = null;
    let uColorPrimaryLoc: WebGLUniformLocation | null = null;
    let uColorAccentLoc: WebGLUniformLocation | null = null;
    let uColorDeepLoc: WebGLUniformLocation | null = null;
    let uTexLoc: WebGLUniformLocation | null = null;

    if (gl) {
      const vs = compileShader(gl, gl.VERTEX_SHADER, VERTEX_SHADER_SOURCE);
      const fs = compileShader(gl, gl.FRAGMENT_SHADER, FRAGMENT_SHADER_SOURCE);
      if (vs && fs) {
        program = gl.createProgram();
        if (program) {
          gl.attachShader(program, vs);
          gl.attachShader(program, fs);
          gl.linkProgram(program);
          if (!gl.getProgramParameter(program, gl.LINK_STATUS)) {
            gl.deleteProgram(program);
            program = null;
          }
        }
      }
      if (vs) gl.deleteShader(vs);
      if (fs) gl.deleteShader(fs);

      if (program) {
        vao = gl.createVertexArray();
        vbo = gl.createBuffer();
        gl.bindVertexArray(vao);
        gl.bindBuffer(gl.ARRAY_BUFFER, vbo);
        gl.bufferData(
          gl.ARRAY_BUFFER,
          new Float32Array([-1, -1, 1, -1, -1, 1, -1, 1, 1, -1, 1, 1]),
          gl.STATIC_DRAW
        );
        const posLoc = gl.getAttribLocation(program, 'aPosition');
        gl.enableVertexAttribArray(posLoc);
        gl.vertexAttribPointer(posLoc, 2, gl.FLOAT, false, 0, 0);

        texture = gl.createTexture();
        gl.bindTexture(gl.TEXTURE_2D, texture);
        gl.pixelStorei(gl.UNPACK_FLIP_Y_WEBGL, true);
        gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_S, gl.CLAMP_TO_EDGE);
        gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_T, gl.CLAMP_TO_EDGE);
        gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER, gl.LINEAR_MIPMAP_LINEAR);
        gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MAG_FILTER, gl.LINEAR);
        gl.texImage2D(
          gl.TEXTURE_2D,
          0,
          gl.RGBA,
          1,
          1,
          0,
          gl.RGBA,
          gl.UNSIGNED_BYTE,
          new Uint8Array([0, 0, 0, 255])
        );

        uTimeLoc = gl.getUniformLocation(program, 'uTime');
        uMotionTimeLoc = gl.getUniformLocation(program, 'uMotionTime');
        uResLoc = gl.getUniformLocation(program, 'uResolution');
        uTexSizeLoc = gl.getUniformLocation(program, 'uTexSize');
        uHasTexLoc = gl.getUniformLocation(program, 'uHasTexture');
        uBassLoc = gl.getUniformLocation(program, 'uBass');
        uEnergyLoc = gl.getUniformLocation(program, 'uEnergy');
        uIntensityLoc = gl.getUniformLocation(program, 'uIntensity');
        uColorPrimaryLoc = gl.getUniformLocation(program, 'uColorPrimary');
        uColorAccentLoc = gl.getUniformLocation(program, 'uColorAccent');
        uColorDeepLoc = gl.getUniformLocation(program, 'uColorDeep');
        uTexLoc = gl.getUniformLocation(program, 'uTexture');

        res.gl = gl;
        res.texture = texture;
        if (res.fallbackImg && !res.forceFallback2d) {
          try {
            gl.bindTexture(gl.TEXTURE_2D, texture);
            gl.pixelStorei(gl.UNPACK_FLIP_Y_WEBGL, true);
            gl.texImage2D(gl.TEXTURE_2D, 0, gl.RGBA, gl.RGBA, gl.UNSIGNED_BYTE, res.fallbackImg);
            gl.generateMipmap(gl.TEXTURE_2D);
            res.hasTexture = true;
          } catch {
            res.forceFallback2d = true;
          }
        }
      } else {
        gl = null;
      }
    }

    if (!gl) {
      res.forceFallback2d = true;
    }

    let width = 1280;
    let height = 720;
    const syncSize = () => {
      const rect = canvas.getBoundingClientRect();
      const dpr = Math.min(window.devicePixelRatio || 1, 1.5);
      const nextW = Math.max(2, Math.floor((rect.width || window.innerWidth) * dpr));
      const nextH = Math.max(2, Math.floor((rect.height || window.innerHeight) * dpr));
      if (canvas.width !== nextW || canvas.height !== nextH) {
        canvas.width = nextW;
        canvas.height = nextH;
      }
      width = nextW;
      height = nextH;
    };
    syncSize();
    const ro = typeof ResizeObserver !== 'undefined' ? new ResizeObserver(syncSize) : null;
    ro?.observe(canvas);
    window.addEventListener('resize', syncSize);

    let freqBuf: Uint8Array<ArrayBuffer> | null = null;
    let smoothBass = 0;
    let smoothEnergy = 0;
    let motionTime = 0;
    let lastTs = performance.now();
    let rafId = 0;

    const lerpVec = (cur: RgbVec, tgt: RgbVec, alpha: number) => {
      cur[0] += (tgt[0] - cur[0]) * alpha;
      cur[1] += (tgt[1] - cur[1]) * alpha;
      cur[2] += (tgt[2] - cur[2]) * alpha;
    };

    const renderFrame = (now: number) => {
      const dt = Math.min(0.064, Math.max(0.001, (now - lastTs) / 1000));
      lastTs = now;
      const t = now * 0.001;

      const { isPlaying: playingNow, intensity: inten } = propsRef.current;
      motionTime += dt * (playingNow ? 1.0 : 0.22);

      // Smooth ~1.2s palette interpolation between track transitions
      const lerpAlpha = Math.min(1, 1 - Math.exp(-dt / 0.38));
      const pal = paletteStateRef.current;
      lerpVec(pal.curPrimary, pal.targetPrimary, lerpAlpha);
      lerpVec(pal.curAccent, pal.targetAccent, lerpAlpha);
      lerpVec(pal.curDeep, pal.targetDeep, lerpAlpha);

      let rawBass = 0;
      let rawEnergy = 0;
      const analyser = getAudioAnalyser();
      if (analyser && playingNow) {
        if (!freqBuf || freqBuf.length !== analyser.frequencyBinCount) {
          freqBuf = new Uint8Array(new ArrayBuffer(analyser.frequencyBinCount));
        }
        analyser.getByteFrequencyData(freqBuf);
        const bassBins = Math.min(8, freqBuf.length);
        let bassSum = 0;
        for (let i = 0; i < bassBins; i++) bassSum += freqBuf[i];
        rawBass = bassBins > 0 ? bassSum / (bassBins * 255) : 0;

        const totalBins = Math.min(64, freqBuf.length);
        let energySum = 0;
        for (let i = 0; i < totalBins; i++) energySum += freqBuf[i];
        rawEnergy = totalBins > 0 ? energySum / (totalBins * 255) : 0;
      }

      const telemetry = getLatestAuroTelemetry();
      if (telemetry.isPlaying && rawEnergy < 0.02) {
        rawBass = Math.max(rawBass, telemetry.bass * 0.85 + telemetry.beat * 0.35);
        rawEnergy = Math.max(rawEnergy, telemetry.energy);
      }

      const bassRate = rawBass > smoothBass ? 0.22 : 0.07;
      const energyRate = rawEnergy > smoothEnergy ? 0.18 : 0.06;
      smoothBass += (rawBass - smoothBass) * bassRate;
      smoothEnergy += (rawEnergy - smoothEnergy) * energyRate;

      if (gl && program && !res.forceFallback2d) {
        gl.viewport(0, 0, width, height);
        gl.useProgram(program);
        gl.bindVertexArray(vao);
        gl.activeTexture(gl.TEXTURE0);
        gl.bindTexture(gl.TEXTURE_2D, texture);

        if (uTexLoc) gl.uniform1i(uTexLoc, 0);
        if (uTimeLoc) gl.uniform1f(uTimeLoc, t);
        if (uMotionTimeLoc) gl.uniform1f(uMotionTimeLoc, motionTime);
        if (uResLoc) gl.uniform2f(uResLoc, width, height);
        if (uTexSizeLoc) gl.uniform2f(uTexSizeLoc, res.texSize[0], res.texSize[1]);
        if (uHasTexLoc) gl.uniform1f(uHasTexLoc, res.hasTexture ? 1.0 : 0.0);
        if (uBassLoc) gl.uniform1f(uBassLoc, smoothBass);
        if (uEnergyLoc) gl.uniform1f(uEnergyLoc, smoothEnergy);
        if (uIntensityLoc) gl.uniform1f(uIntensityLoc, inten);
        if (uColorPrimaryLoc) {
          gl.uniform3f(uColorPrimaryLoc, pal.curPrimary[0], pal.curPrimary[1], pal.curPrimary[2]);
        }
        if (uColorAccentLoc) {
          gl.uniform3f(uColorAccentLoc, pal.curAccent[0], pal.curAccent[1], pal.curAccent[2]);
        }
        if (uColorDeepLoc) {
          gl.uniform3f(uColorDeepLoc, pal.curDeep[0], pal.curDeep[1], pal.curDeep[2]);
        }

        gl.drawArrays(gl.TRIANGLES, 0, 6);
      } else {
        // Mirrored Canvas2D fallback: Deep obsidian base + masked random-zone cover reveal + glossy sheen (zero bokeh dots)
        if (!ctx2d) {
          ctx2d = canvas.getContext('2d');
        }
        if (ctx2d) {
          ctx2d.globalCompositeOperation = 'source-over';
          ctx2d.fillStyle = '#040406';
          ctx2d.fillRect(0, 0, width, height);

          const primaryHex = rgbVecToHex(pal.curPrimary);
          const accentHex = rgbVecToHex(pal.curAccent);
          const deepHex = rgbVecToHex(pal.curDeep);

          // Deep shadow wash
          ctx2d.save();
          ctx2d.globalAlpha = 0.45;
          ctx2d.fillStyle = deepHex;
          ctx2d.fillRect(0, 0, width, height);
          ctx2d.restore();

          // Selective blurred artwork pockets (clipped to orbiting elliptical reveal zones, right-side up)
          if (res.fallbackImg && res.fallbackImg.complete && res.fallbackImg.naturalWidth > 0) {
            const zoom = 1.18 + 0.07 * Math.sin(motionTime * 0.14) + smoothBass * 0.04 * inten;
            const panX = 0.03 * Math.sin(motionTime * 0.11) * width;
            const panY = 0.024 * Math.cos(motionTime * 0.09) * height;
            const imgW = res.fallbackImg.naturalWidth;
            const imgH = res.fallbackImg.naturalHeight;
            const scale = Math.max(width / imgW, height / imgH) * zoom;
            const drawW = imgW * scale;
            const drawH = imgH * scale;
            const drawX = (width - drawW) * 0.5 + panX;
            const drawY = (height - drawH) * 0.5 + panY;

            const pocketPositions = [
              [
                width * (0.5 + 0.28 * Math.sin(motionTime * 0.17 + 0.4)),
                height * (0.5 + 0.22 * Math.cos(motionTime * 0.13)),
                Math.max(width, height) * 0.34,
              ],
              [
                width * (0.5 + 0.30 * Math.cos(motionTime * 0.14 + 2.1)),
                height * (0.5 - 0.22 * Math.sin(motionTime * 0.16 + 1.0)),
                Math.max(width, height) * 0.31,
              ],
            ];

            for (const [cx, cy, rad] of pocketPositions) {
              ctx2d.save();
              ctx2d.beginPath();
              ctx2d.arc(cx, cy, rad, 0, Math.PI * 2);
              ctx2d.clip();
              ctx2d.globalAlpha = 0.44 + smoothEnergy * 0.2;
              ctx2d.filter = `blur(${Math.round(22 + smoothBass * 10)}px) saturate(1.25)`;
              ctx2d.drawImage(res.fallbackImg, drawX, drawY, drawW, drawH);
              ctx2d.restore();
            }
          }

          // Glossy luminous color-tracked pockets
          ctx2d.save();
          ctx2d.globalCompositeOperation = 'screen';
          const px1 = width * (0.5 + 0.28 * Math.sin(motionTime * 0.17 + 0.4));
          const py1 = height * (0.5 + 0.22 * Math.cos(motionTime * 0.13));
          const r1 = Math.max(width, height) * (0.52 + smoothEnergy * 0.16);
          const g1 = ctx2d.createRadialGradient(px1, py1, 0, px1, py1, r1);
          g1.addColorStop(0, `${primaryHex}7a`);
          g1.addColorStop(0.5, `${primaryHex}28`);
          g1.addColorStop(1, 'rgba(0,0,0,0)');
          ctx2d.fillStyle = g1;
          ctx2d.fillRect(0, 0, width, height);

          const px2 = width * (0.5 + 0.30 * Math.cos(motionTime * 0.14 + 2.1));
          const py2 = height * (0.5 - 0.22 * Math.sin(motionTime * 0.16 + 1.0));
          const r2 = Math.max(width, height) * (0.48 + smoothBass * 0.18);
          const g2 = ctx2d.createRadialGradient(px2, py2, 0, px2, py2, r2);
          g2.addColorStop(0, `${accentHex}70`);
          g2.addColorStop(0.5, `${accentHex}24`);
          g2.addColorStop(1, 'rgba(0,0,0,0)');
          ctx2d.fillStyle = g2;
          ctx2d.fillRect(0, 0, width, height);
          ctx2d.restore();

          // Cinematic edge vignette
          const vig = ctx2d.createRadialGradient(
            width * 0.5,
            height * 0.5,
            Math.min(width, height) * 0.12,
            width * 0.5,
            height * 0.5,
            Math.max(width, height) * 0.72
          );
          vig.addColorStop(0, 'rgba(4,4,6,0.18)');
          vig.addColorStop(1, 'rgba(4,4,6,0.88)');
          ctx2d.fillStyle = vig;
          ctx2d.fillRect(0, 0, width, height);
        }
      }

      rafId = requestAnimationFrame(renderFrame);
    };

    rafId = requestAnimationFrame(renderFrame);

    return () => {
      cancelAnimationFrame(rafId);
      ro?.disconnect();
      window.removeEventListener('resize', syncSize);
      res.gl = null;
      res.texture = null;
      if (gl) {
        if (texture) gl.deleteTexture(texture);
        if (vbo) gl.deleteBuffer(vbo);
        if (vao) gl.deleteVertexArray(vao);
        if (program) gl.deleteProgram(program);
      }
    };
  }, []);

  return (
    <div className={`relative w-full h-full overflow-hidden bg-black ${className}`}>
      <canvas
        ref={canvasRef}
        className="w-full h-full block pointer-events-none"
        aria-hidden="true"
      />
    </div>
  );
};
