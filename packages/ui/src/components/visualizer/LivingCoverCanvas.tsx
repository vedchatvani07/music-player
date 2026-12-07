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
uniform vec3 uColor1;
uniform vec3 uColor2;

float hash21(vec2 p) {
  p = fract(p * vec2(123.34, 456.21));
  p += dot(p, p + 45.32);
  return fract(p.x * p.y);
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

void main() {
  vec2 uv = vUv;
  float safeResY = max(uResolution.y, 1.0);
  vec2 aspectUv = vec2((uv.x - 0.5) * (uResolution.x / safeResY), uv.y - 0.5);

  float inten = clamp(uIntensity, 0.0, 2.0);
  float kenBurns = 1.12 + 0.07 * sin(uMotionTime * 0.16) + uBass * 0.045 * inten;
  vec2 pan = vec2(
    0.028 * sin(uMotionTime * 0.13),
    0.022 * cos(uMotionTime * 0.10)
  );

  // Ambient multi-lobe dominant-color nebula base
  vec2 blobA = aspectUv - vec2(0.32 * sin(uTime * 0.21), 0.26 * cos(uTime * 0.17));
  vec2 blobB = aspectUv + vec2(0.35 * cos(uTime * 0.18), 0.28 * sin(uTime * 0.14));
  float glowA = exp(-dot(blobA, blobA) * (2.6 - uEnergy * 0.7));
  float glowB = exp(-dot(blobB, blobB) * (2.4 - uBass * 0.6));
  vec3 ambient = uColor1 * glowA * (0.48 + 0.35 * uEnergy) + uColor2 * glowB * (0.44 + 0.32 * uBass);

  vec3 texColor = ambient * 0.45;
  if (uHasTexture > 0.5) {
    vec2 sampleUv = computeCoverUv(uv, uResolution, uTexSize, kenBurns, pan);
    // Beat-reactive directional radial blur (5 taps)
    vec2 dir = (sampleUv - 0.5) * (0.008 + uBass * 0.024 * inten);
    vec3 acc = vec3(0.0);
    acc += texture(uTexture, clamp(sampleUv, 0.001, 0.999)).rgb * 0.34;
    acc += texture(uTexture, clamp(sampleUv - dir * 0.45, 0.001, 0.999)).rgb * 0.24;
    acc += texture(uTexture, clamp(sampleUv + dir * 0.45, 0.001, 0.999)).rgb * 0.20;
    acc += texture(uTexture, clamp(sampleUv - dir * 0.95, 0.001, 0.999)).rgb * 0.12;
    acc += texture(uTexture, clamp(sampleUv + dir * 0.95, 0.001, 0.999)).rgb * 0.10;

    // Slight warm saturation boost + subtle chromatic breathing on bass hit
    float chroma = uBass * 0.0045 * inten;
    float rBeat = texture(uTexture, clamp(sampleUv + vec2(chroma, 0.0), 0.001, 0.999)).r;
    float bBeat = texture(uTexture, clamp(sampleUv - vec2(chroma, 0.0), 0.001, 0.999)).b;
    texColor = mix(acc, vec3(rBeat, acc.g, bBeat), 0.35);
  }

  // Blend art with soft atmospheric bloom (keeping art clear but moody for UI/lyrics)
  vec3 color = texColor * 0.56 + ambient * 0.42;
  vec3 bloom = uColor1 * glowA * 0.22 + uColor2 * glowB * 0.20;
  color = 1.0 - (1.0 - clamp(color, 0.0, 1.0)) * (1.0 - bloom * inten);

  // Diagonal cinematic light-streak sweep
  float sweepCoord = aspectUv.x * 0.72 + aspectUv.y * 0.48 - mod(uMotionTime * 0.11, 2.8) + 1.4;
  float streak = exp(-sweepCoord * sweepCoord * 16.0) * (0.09 + uEnergy * 0.14) * inten;
  color += mix(uColor1, vec3(1.0), 0.45) * streak;

  // Drifting subtle atmospheric embers
  float embers = 0.0;
  for (int i = 0; i < 14; i++) {
    float fi = float(i);
    vec2 seed = vec2(fi * 1.37, fi * 2.91);
    float px = (hash21(seed) - 0.5) * 1.9 + 0.08 * sin(uTime * 0.45 + fi);
    float py = fract(hash21(seed + 7.13) + uMotionTime * (0.025 + 0.02 * hash21(seed + 3.1))) - 0.5;
    vec2 d = aspectUv - vec2(px, py);
    float radius = 0.0045 + 0.004 * hash21(seed + 11.7);
    float spark = smoothstep(radius * 2.5, 0.0, length(d));
    embers += spark * (0.28 + 0.45 * uEnergy);
  }
  color += mix(uColor2, vec3(1.0, 0.94, 0.85), 0.5) * embers * 0.45 * inten;

  // OLED Cinema Vignette (deep corners + gentle center darkening for legible lyrics & clock)
  float dist = length(aspectUv * vec2(0.82, 1.0));
  float vignette = 1.0 - smoothstep(0.22, 1.08, dist);
  color *= mix(0.22, 0.78, vignette);
  color *= (1.0 - smoothstep(0.0, 0.55, abs(uv.y - 0.18)) * 0.12);

  // Fine anti-banding monochrome film grain
  float grain = (hash21(uv * uResolution + fract(uTime * 17.3)) - 0.5) * 0.022;
  color = clamp(color + grain, 0.0, 1.0);

  fragColor = vec4(color, 1.0);
}
`;

function hexToRgbNorm(hex?: string, fallback: [number, number, number] = [0.42, 0.28, 0.88]): [number, number, number] {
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

  const colorsRef = useRef<{
    c1: [number, number, number];
    c2: [number, number, number];
    hex1: string;
    hex2: string;
  }>({
    c1: hexToRgbNorm(accentPrimary, [0.45, 0.25, 0.85]),
    c2: hexToRgbNorm(accentSecondary, [0.14, 0.56, 0.88]),
    hex1: accentPrimary || '#7340d9',
    hex2: accentSecondary || '#248fe0',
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

  // Update accent colors whenever track artwork or explicit colors change
  useEffect(() => {
    if (accentPrimary || accentSecondary) {
      colorsRef.current = {
        c1: hexToRgbNorm(accentPrimary, [0.45, 0.25, 0.85]),
        c2: hexToRgbNorm(accentSecondary, [0.14, 0.56, 0.88]),
        hex1: accentPrimary || '#7340d9',
        hex2: accentSecondary || '#248fe0',
      };
      return;
    }
    if (!albumArtUrl) return;
    let cancelled = false;
    extractAlbumColors(albumArtUrl)
      .then(([p, s]) => {
        if (cancelled) return;
        colorsRef.current = {
          c1: hexToRgbNorm(p, [0.45, 0.25, 0.85]),
          c2: hexToRgbNorm(s, [0.14, 0.56, 0.88]),
          hex1: p || '#7340d9',
          hex2: s || '#248fe0',
        };
      })
      .catch(() => {});
    return () => {
      cancelled = true;
    };
  }, [albumArtUrl, accentPrimary, accentSecondary]);

  // Load album art texture safely (with CORS-free Canvas2D fallback if CDN blocks crossOrigin)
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
      const gl = res.gl;
      if (gl && !res.forceFallback2d && res.texture) {
        try {
          gl.bindTexture(gl.TEXTURE_2D, res.texture);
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
      // Retry without crossOrigin so Canvas2D can still render cover smoothly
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

  // Render loop: WebGL2 primary + seamless Canvas2D fallback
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
    let uColor1Loc: WebGLUniformLocation | null = null;
    let uColor2Loc: WebGLUniformLocation | null = null;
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
        uColor1Loc = gl.getUniformLocation(program, 'uColor1');
        uColor2Loc = gl.getUniformLocation(program, 'uColor2');
        uTexLoc = gl.getUniformLocation(program, 'uTexture');

        res.gl = gl;
        res.texture = texture;
        // Upload pending CORS image if it finished before WebGL init
        if (res.fallbackImg && !res.forceFallback2d) {
          try {
            gl.bindTexture(gl.TEXTURE_2D, texture);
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

    // Seed static ember descriptors for Canvas2D fallback
    const embers2d = Array.from({ length: 16 }, (_, idx) => ({
      x: ((idx * 0.6180339) % 1),
      y: ((idx * 0.381966) % 1),
      speed: 0.015 + (idx % 5) * 0.005,
      size: 1.5 + (idx % 3) * 1.1,
      phase: idx * 1.37,
    }));

    const renderFrame = (now: number) => {
      const dt = Math.min(0.064, Math.max(0.001, (now - lastTs) / 1000));
      lastTs = now;
      const t = now * 0.001;

      const { isPlaying: playingNow, intensity: inten } = propsRef.current;
      motionTime += dt * (playingNow ? 1.0 : 0.22);

      // Measure audio bass/energy via AnalyserNode with telemetry fallback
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

      // Exponential smoothing (fast attack, smooth release)
      const bassRate = rawBass > smoothBass ? 0.26 : 0.08;
      const energyRate = rawEnergy > smoothEnergy ? 0.22 : 0.07;
      smoothBass += (rawBass - smoothBass) * bassRate;
      smoothEnergy += (rawEnergy - smoothEnergy) * energyRate;

      const { c1, c2, hex1, hex2 } = colorsRef.current;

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
        if (uColor1Loc) gl.uniform3f(uColor1Loc, c1[0], c1[1], c1[2]);
        if (uColor2Loc) gl.uniform3f(uColor2Loc, c2[0], c2[1], c2[2]);

        gl.drawArrays(gl.TRIANGLES, 0, 6);
      } else {
        // Automatic Canvas2D fallback (works offline/non-CORS/no-WebGL2)
        if (!ctx2d) {
          ctx2d = canvas.getContext('2d');
        }
        if (ctx2d) {
          ctx2d.globalCompositeOperation = 'source-over';
          ctx2d.fillStyle = '#030306';
          ctx2d.fillRect(0, 0, width, height);

          if (res.fallbackImg && res.fallbackImg.complete && res.fallbackImg.naturalWidth > 0) {
            const zoom = 1.12 + 0.07 * Math.sin(motionTime * 0.16) + smoothBass * 0.04 * inten;
            const panX = 0.025 * Math.sin(motionTime * 0.13) * width;
            const panY = 0.02 * Math.cos(motionTime * 0.1) * height;
            const imgW = res.fallbackImg.naturalWidth;
            const imgH = res.fallbackImg.naturalHeight;
            const scale = Math.max(width / imgW, height / imgH) * zoom;
            const drawW = imgW * scale;
            const drawH = imgH * scale;
            const drawX = (width - drawW) * 0.5 + panX;
            const drawY = (height - drawH) * 0.5 + panY;

            ctx2d.save();
            ctx2d.globalAlpha = 0.48;
            ctx2d.filter = `blur(${Math.round(16 + smoothBass * 14)}px) saturate(1.25)`;
            ctx2d.drawImage(res.fallbackImg, drawX, drawY, drawW, drawH);
            ctx2d.restore();
          }

          // Dominant-color radial blooms
          ctx2d.save();
          ctx2d.globalCompositeOperation = 'screen';
          const gx1 = width * (0.35 + 0.18 * Math.sin(t * 0.2));
          const gy1 = height * (0.35 + 0.16 * Math.cos(t * 0.17));
          const rad1 = Math.max(width, height) * (0.55 + smoothEnergy * 0.18);
          const grad1 = ctx2d.createRadialGradient(gx1, gy1, 0, gx1, gy1, rad1);
          grad1.addColorStop(0, `${hex1}55`);
          grad1.addColorStop(1, 'rgba(0,0,0,0)');
          ctx2d.fillStyle = grad1;
          ctx2d.fillRect(0, 0, width, height);

          const gx2 = width * (0.68 - 0.16 * Math.cos(t * 0.16));
          const gy2 = height * (0.65 - 0.14 * Math.sin(t * 0.14));
          const rad2 = Math.max(width, height) * (0.5 + smoothBass * 0.2);
          const grad2 = ctx2d.createRadialGradient(gx2, gy2, 0, gx2, gy2, rad2);
          grad2.addColorStop(0, `${hex2}48`);
          grad2.addColorStop(1, 'rgba(0,0,0,0)');
          ctx2d.fillStyle = grad2;
          ctx2d.fillRect(0, 0, width, height);
          ctx2d.restore();

          // Drifting embers
          ctx2d.save();
          ctx2d.fillStyle = 'rgba(255, 245, 225, 0.35)';
          for (const e of embers2d) {
            const py = ((1 - ((e.y + motionTime * e.speed) % 1)) * height);
            const px = (e.x + 0.03 * Math.sin(t * 0.45 + e.phase)) * width;
            ctx2d.beginPath();
            ctx2d.arc(px, py, e.size * (1 + smoothEnergy * 0.5), 0, Math.PI * 2);
            ctx2d.fill();
          }
          ctx2d.restore();

          // OLED Vignette
          const vig = ctx2d.createRadialGradient(
            width * 0.5,
            height * 0.5,
            Math.min(width, height) * 0.15,
            width * 0.5,
            height * 0.5,
            Math.max(width, height) * 0.75
          );
          vig.addColorStop(0, 'rgba(0,0,0,0.22)');
          vig.addColorStop(1, 'rgba(0,0,0,0.82)');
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
