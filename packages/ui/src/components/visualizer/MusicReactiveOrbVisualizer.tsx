'use client';

import React, { useEffect, useRef, useMemo, FC } from 'react';
import { Renderer, Program, Mesh, Triangle, Vec3 } from 'ogl';
import { usePlayerStore, Track } from '../../store/usePlayerStore';
import { useCoverColors } from '../../hooks/useCoverColors';
import { getAudioAnalyser } from '../../hooks/useAudioPlayer';
import { isSpiderManTrack } from '../../lyrics/styles/spiderManEasterEgg';
import { Music2 } from 'lucide-react';

interface MusicReactiveOrbVisualizerProps {
  track?: Track | null;
  isPlaying?: boolean;
  className?: string;
  size?: number; // Size of the center vinyl disc
}

// Convert Hex or RGB string to normalized [r, g, b] floats in range [0, 1]
function hexOrRgbToRgb01(colorStr?: string | null, fallback: [number, number, number] = [0.96, 0.62, 0.04]): [number, number, number] {
  if (!colorStr) return fallback;
  if (colorStr.startsWith('#')) {
    let hex = colorStr.slice(1);
    if (hex.length === 3) hex = hex.split('').map((c) => c + c).join('');
    const num = parseInt(hex, 16);
    if (!isNaN(num)) {
      return [((num >> 16) & 255) / 255, ((num >> 8) & 255) / 255, (num & 255) / 255];
    }
  }
  if (colorStr.startsWith('rgb')) {
    const parts = colorStr.match(/[\d\.]+/g);
    if (parts && parts.length >= 3) {
      return [parseFloat(parts[0]) / 255, parseFloat(parts[1]) / 255, parseFloat(parts[2]) / 255];
    }
  }
  return fallback;
}

export const MusicReactiveOrbVisualizer: FC<MusicReactiveOrbVisualizerProps> = ({
  track,
  isPlaying = true,
  className = '',
  size = 160,
}) => {
  const ctnDom = useRef<HTMLDivElement>(null);
  const programRef = useRef<Program | null>(null);
  const isPlayingRef = useRef(isPlaying);
  isPlayingRef.current = isPlaying;

  const dominantColors = usePlayerStore((s) => s.dominantColors);
  const coverUrl = track?.albumArt || (track as any)?.thumbnail || '';
  const extractedColors = useCoverColors(coverUrl);
  const isSpiderMan = isSpiderManTrack(track?.title, track?.artist, (track as any)?.album);

  const colors = isSpiderMan ? ['#E11D48', '#2563EB'] : dominantColors || extractedColors;

  const [c1, c2, c3] = useMemo(() => {
    const primary = hexOrRgbToRgb01(colors?.[0], [1.0, 1.0, 1.0]);
    const secondary = hexOrRgbToRgb01(colors?.[1], [0.80, 0.84, 0.88]);
    const derivedTertiary: [number, number, number] = [primary[0] * 0.24, primary[1] * 0.24, primary[2] * 0.24];
    const tertiary = hexOrRgbToRgb01((colors as any)?.[2], derivedTertiary);
    return [primary, secondary, tertiary];
  }, [colors]);

  // Sync color changes directly to shader uniforms without re-creating WebGL context
  useEffect(() => {
    if (programRef.current) {
      programRef.current.uniforms.baseColor1.value.set(...c1);
      programRef.current.uniforms.baseColor2.value.set(...c2);
      programRef.current.uniforms.baseColor3.value.set(...c3);
    }
  }, [c1, c2, c3]);

  const vert = /* glsl */ `
    precision highp float;
    attribute vec2 position;
    attribute vec2 uv;
    varying vec2 vUv;
    void main() {
      vUv = uv;
      gl_Position = vec4(position, 0.0, 1.0);
    }
  `;

  const frag = /* glsl */ `
    precision highp float;

    uniform float iTime;
    uniform vec3 iResolution;
    uniform float hue;
    uniform float rot;
    uniform float bassImpact;
    uniform vec3 baseColor1;
    uniform vec3 baseColor2;
    uniform vec3 baseColor3;
    varying vec2 vUv;

    vec3 rgb2yiq(vec3 c) {
      float y = dot(c, vec3(0.299, 0.587, 0.114));
      float i = dot(c, vec3(0.596, -0.274, -0.322));
      float q = dot(c, vec3(0.211, -0.523, 0.312));
      return vec3(y, i, q);
    }

    vec3 yiq2rgb(vec3 c) {
      float r = c.x + 0.956 * c.y + 0.621 * c.z;
      float g = c.x - 0.272 * c.y - 0.647 * c.z;
      float b = c.x - 1.106 * c.y + 1.703 * c.z;
      return vec3(r, g, b);
    }

    vec3 adjustHue(vec3 color, float hueDeg) {
      if (hueDeg == 0.0) return color;
      float hueRad = hueDeg * 3.14159265 / 180.0;
      vec3 yiq = rgb2yiq(color);
      float cosA = cos(hueRad);
      float sinA = sin(hueRad);
      float i = yiq.y * cosA - yiq.z * sinA;
      float q = yiq.y * sinA + yiq.z * cosA;
      yiq.y = i;
      yiq.z = q;
      return yiq2rgb(yiq);
    }

    vec3 hash33(vec3 p3) {
      p3 = fract(p3 * vec3(0.1031, 0.11369, 0.13787));
      p3 += dot(p3, p3.yxz + 19.19);
      return -1.0 + 2.0 * fract(vec3(
        p3.x + p3.y,
        p3.x + p3.z,
        p3.y + p3.z
      ) * p3.zyx);
    }

    float snoise3(vec3 p) {
      const float K1 = 0.333333333;
      const float K2 = 0.166666667;
      vec3 i = floor(p + (p.x + p.y + p.z) * K1);
      vec3 d0 = p - (i - (i.x + i.y + i.z) * K2);
      vec3 e = step(vec3(0.0), d0 - d0.yzx);
      vec3 i1 = e * (1.0 - e.zxy);
      vec3 i2 = 1.0 - e.zxy * (1.0 - e);
      vec3 d1 = d0 - (i1 - K2);
      vec3 d2 = d0 - (i2 - K1);
      vec3 d3 = d0 - 0.5;
      vec4 h = max(0.6 - vec4(
        dot(d0, d0),
        dot(d1, d1),
        dot(d2, d2),
        dot(d3, d3)
      ), 0.0);
      vec4 n = h * h * h * h * vec4(
        dot(d0, hash33(i)),
        dot(d1, hash33(i + i1)),
        dot(d2, hash33(i + i2)),
        dot(d3, hash33(i + 1.0))
      );
      return dot(vec4(31.316), n);
    }

    vec4 extractAlpha(vec3 colorIn) {
      float a = max(max(colorIn.r, colorIn.g), colorIn.b);
      return vec4(colorIn.rgb / (a + 1e-5), a);
    }

    const float innerRadius = 0.55;
    const float noiseScale = 0.65;

    float light1(float intensity, float attenuation, float dist) {
      return intensity / (1.0 + dist * attenuation);
    }

    float light2(float intensity, float attenuation, float dist) {
      return intensity / (1.0 + dist * dist * attenuation);
    }

    vec4 draw(vec2 uv) {
      vec3 color1 = adjustHue(baseColor1, hue);
      vec3 color2 = adjustHue(baseColor2, hue);
      vec3 color3 = adjustHue(baseColor3, hue);

      float ang = atan(uv.y, uv.x);
      float len = length(uv);
      float invLen = len > 0.0 ? 1.0 / len : 0.0;

      // Perfectly stable, continuous spherical light noise (never warps or spikes geometry)
      float n0 = snoise3(vec3(uv * noiseScale, iTime * 0.35)) * 0.5 + 0.5;
      float r0 = mix(mix(innerRadius, 1.0, 0.4), mix(innerRadius, 1.0, 0.6), n0);
      float d0 = distance(uv, (r0 * invLen) * uv);
      float v0 = light1(1.0, 10.0, d0);
      v0 *= smoothstep(r0 * 1.05, r0, len);
      float cl = cos(ang + iTime * 1.8) * 0.5 + 0.5;

      float a = iTime * -1.0;
      vec2 pos = vec2(cos(a), sin(a)) * r0;
      float d = distance(uv, pos);
      float v1 = light2(1.5, 5.0, d);
      v1 *= light1(1.0, 50.0, d0);

      // Subtle, harmonic luminous brilliance on bass kick (geometry remains 100% stable circle)
      float pulse = 1.0 + bassImpact * 0.3;
      v1 *= pulse;

      float v2 = smoothstep(1.0, mix(innerRadius, 1.0, n0 * 0.5), len);
      float v3 = smoothstep(innerRadius, mix(innerRadius, 1.0, 0.5), len);

      vec3 col = mix(color1, color2, cl);
      col = mix(color3, col, v0);
      col = (col + v1) * v2 * v3;
      col = clamp(col, 0.0, 1.0);

      return extractAlpha(col);
    }

    // Normal, stable spherical coordinate mapping (no wavy UV domain distortion)
    vec4 mainImage(vec2 fragCoord) {
      vec2 center = iResolution.xy * 0.5;
      float size = min(iResolution.x, iResolution.y);
      vec2 uv = (fragCoord - center) / size * 2.0;

      float angle = rot;
      float s = sin(angle);
      float c = cos(angle);
      uv = vec2(c * uv.x - s * uv.y, s * uv.x + c * uv.y);

      return draw(uv);
    }

    void main() {
      vec2 fragCoord = vUv * iResolution.xy;
      vec4 col = mainImage(fragCoord);
      gl_FragColor = vec4(col.rgb * col.a, col.a);
    }
  `;

  useEffect(() => {
    const container = ctnDom.current;
    if (!container) return;

    let rendererInstance: Renderer | null = null;
    let glContext: WebGLRenderingContext | WebGL2RenderingContext | null = null;
    let rafId: number;
    let program: Program | null = null;

    try {
      // Fixed 1x DPR: eliminates 4x fill-rate penalty, locking WebGL to silky 60/120fps with zero lag
      rendererInstance = new Renderer({
        alpha: true,
        premultipliedAlpha: false,
        antialias: true,
        dpr: 1,
      });
      glContext = rendererInstance.gl as any;
      if (!glContext) return;
      const canvas = (rendererInstance.gl as any).canvas as HTMLCanvasElement;
      if (!canvas) return;

      glContext.clearColor(0, 0, 0, 0);
      glContext.enable(glContext.BLEND);
      glContext.blendFunc(glContext.SRC_ALPHA, glContext.ONE_MINUS_SRC_ALPHA);

      while (container.firstChild) {
        container.removeChild(container.firstChild);
      }
      container.appendChild(canvas);

      const geometry = new Triangle(glContext as any);
      program = new Program(glContext as any, {
        vertex: vert,
        fragment: frag,
        uniforms: {
          iTime: { value: 0 },
          iResolution: {
            value: new Vec3(
              canvas.width,
              canvas.height,
              canvas.width / canvas.height
            ),
          },
          hue: { value: 0 },
          rot: { value: 0 },
          bassImpact: { value: 0 },
          baseColor1: { value: new Vec3(...c1) },
          baseColor2: { value: new Vec3(...c2) },
          baseColor3: { value: new Vec3(...c3) },
        },
      });
      programRef.current = program;

      const mesh = new Mesh(glContext as any, { geometry, program });

      const resize = () => {
        if (!container || !rendererInstance || !glContext) return;
        const width = container.clientWidth;
        const height = container.clientHeight;

        if (width === 0 || height === 0) return;

        rendererInstance.setSize(width, height);
        canvas.style.width = width + 'px';
        canvas.style.height = height + 'px';

        if (program) {
          program.uniforms.iResolution.value.set(
            canvas.width,
            canvas.height,
            canvas.width / canvas.height
          );
        }
      };
      window.addEventListener('resize', resize);
      resize();

      let lastTime = 0;
      let currentRot = 0;
      const baseRotationSpeed = 0.35;
      const freqData = new Uint8Array(32);
      let smoothBass = 0;
      let smoothMids = 0;

      const update = (t: number) => {
        rafId = requestAnimationFrame(update);
        if (!program) return;

        const dt = Math.min((t - lastTime) * 0.001, 0.1);
        lastTime = t;
        program.uniforms.iTime.value = t * 0.001;

        const isPlayingNow = isPlayingRef.current;
        const analyser = getAudioAnalyser();

        if (analyser && isPlayingNow) {
          analyser.getByteFrequencyData(freqData);

          // Sub-bass & kicks (bins 0..7)
          let bassSum = 0;
          for (let i = 0; i < 8; i++) bassSum += freqData[i];
          const rawBass = bassSum / 8 / 255;

          // Mids (bins 8..20)
          let midsSum = 0;
          for (let i = 8; i < 21; i++) midsSum += freqData[i];
          const rawMids = midsSum / 13 / 255;

          smoothBass += (rawBass - smoothBass) * 0.18;
          smoothMids += (rawMids - smoothMids) * 0.14;

          // Gentle continuous rotation that accelerates smoothly with the track tempo
          const audioRotationSpeed = baseRotationSpeed + smoothMids * 0.6 + smoothBass * 0.3;
          currentRot += dt * audioRotationSpeed;
          program.uniforms.bassImpact.value = smoothBass;
        } else {
          // Stable ambient breathing rotation when paused
          currentRot += dt * baseRotationSpeed * 0.7;
          smoothBass += (0 - smoothBass) * 0.1;
          program.uniforms.bassImpact.value = smoothBass;
        }

        program.uniforms.rot.value = currentRot;

        if (rendererInstance && glContext) {
          glContext.clear(glContext.COLOR_BUFFER_BIT | glContext.DEPTH_BUFFER_BIT);
          rendererInstance.render({ scene: mesh });
        }
      };

      rafId = requestAnimationFrame(update);

      return () => {
        cancelAnimationFrame(rafId);
        window.removeEventListener('resize', resize);
        programRef.current = null;

        if (container && canvas) {
          try {
            if (container.contains(canvas)) {
              container.removeChild(canvas);
            }
          } catch (error) {
            console.warn('Canvas cleanup error:', error);
          }
        }

        if (glContext) {
          glContext.getExtension('WEBGL_lose_context')?.loseContext();
        }
      };
    } catch (error) {
      console.error('Error initializing Music Reactive Orb:', error);
      return () => {
        window.removeEventListener('resize', () => {});
      };
    }
  }, [vert, frag]);

  return (
    <div className={`relative w-full h-full flex items-center justify-center select-none overflow-visible ${className}`}>
      {/* ── 1. The Real-time WebGL Chromatic Orb (Pristine circular sphere, perfectly stable) ── */}
      <div
        ref={ctnDom}
        className="absolute inset-0 pointer-events-none scale-125 sm:scale-135"
        style={{
          contain: 'strict',
          willChange: 'transform',
        }}
      />

      {/* ── 2. Suspended Vinyl Album Disc Floating in Center of the Orb ── */}
      <div
        className="relative z-20 rounded-full overflow-hidden shadow-2xl border-2 border-white/40 transition-transform duration-500 hover:scale-105 group"
        style={{
          width: `${size}px`,
          height: `${size}px`,
          boxShadow: `0 0 50px rgba(0,0,0,0.9), 0 0 35px rgba(${Math.round(c1[0] * 255)}, ${Math.round(c1[1] * 255)}, ${Math.round(c1[2] * 255)}, 0.45)`,
        }}
      >
        <div
          className="w-full h-full rounded-full overflow-hidden animate-spin-slow"
          style={{
            animationPlayState: isPlaying ? 'running' : 'paused',
          }}
        >
          {coverUrl ? (
            <img
              src={coverUrl.replace('1200x1200bb', '600x600bb').replace('100x100bb', '600x600bb')}
              alt={track?.title || 'Album Art'}
              fetchPriority="high"
              className="w-full h-full object-cover select-none pointer-events-none"
            />
          ) : (
            <div className="w-full h-full bg-zinc-900 flex items-center justify-center">
              <Music2 className="w-12 h-12 text-white/40" />
            </div>
          )}
        </div>

        {/* Vinyl Record Grooves Overlay */}
        <div className="absolute inset-0 rounded-full bg-[radial-gradient(circle,transparent_35%,rgba(0,0,0,0.4)_70%,rgba(0,0,0,0.7)_100%)] pointer-events-none ring-1 ring-inset ring-white/25" />

        {/* Vinyl Spindle Center Hole with Album Color Jewel */}
        <div className="absolute top-1/2 left-1/2 -translate-x-1/2 -translate-y-1/2 w-4 h-4 rounded-full bg-black/95 border border-white/50 shadow-inner flex items-center justify-center">
          <div
            className="w-1.5 h-1.5 rounded-full"
            style={{
              backgroundColor: `rgb(${Math.round(c1[0] * 255)}, ${Math.round(c1[1] * 255)}, ${Math.round(c1[2] * 255)})`,
            }}
          />
        </div>
      </div>
    </div>
  );
};
