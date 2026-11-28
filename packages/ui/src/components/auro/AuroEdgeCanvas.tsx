import React, { useEffect, useRef } from 'react';
import { useAuroStore, AuroStyle } from '../../store/useAuroStore';
import { getLatestAuroTelemetry } from '../../hooks/useAuroAudioTap';

export interface AuroFrameData {
  bass: number;
  mid: number;
  energy: number;
  beat: number;
  isPlaying: boolean;
  color1: string;
  color2: string;
  style: string;
  thickness: number;
  brightness: number;
}

interface AuroEdgeCanvasProps {
  className?: string;
  externalFrame?: AuroFrameData;
}

function hexToRgb(hex: string): [number, number, number] {
  const clean = hex.replace('#', '');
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
uniform float u_bass;
uniform float u_mid;
uniform float u_energy;
uniform float u_beat;
uniform int u_style; // 0: music_sync, 1: smooth_flow, 2: calm
uniform float u_opacity; // 0.0 to 1.0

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

  // Maximum bloom reach in physical pixels based on user's thickness slider
  float maxReach = (u_style == 0
    ? (32.0 + u_bass * 48.0 + u_beat * 32.0)
    : (u_style == 1 ? 52.0 : 28.0)) * u_thickness;

  // Immediate pure transparent zero-cutoff past the glow zone (center 85-92% of screen is exact 0 alpha)
  if (dist > maxReach) {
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
    // Top Edge (travels left to right)
    p = coord.x / L;
  } else if (normX >= normY && normX >= (1.0 - normY)) {
    // Right Edge (travels top to bottom)
    p = (W + (H - coord.y)) / L;
  } else if (normY <= normX && normY <= (1.0 - normX)) {
    // Bottom Edge (travels right to left)
    p = (W + H + (W - coord.x)) / L;
  } else {
    // Left Edge (travels bottom to top)
    p = (2.0 * W + H + coord.y) / L;
  }

  // Clockwise continuous loop phase
  float speed = u_style == 0
    ? (0.35 + u_energy * 0.50 + u_bass * 0.35)
    : (u_style == 1 ? 0.38 : 0.15);
  float flowPhase = fract(u_time * speed);

  // Smooth periodic wave blending Color 1 and Color 2 around the rectangular perimeter
  float wave = sin(TWO_PI * (p - flowPhase));
  float shimmer = sin(TWO_PI * 2.0 * (p + flowPhase * 0.5)) * 0.18;
  float blend = clamp((wave + shimmer + 1.0) * 0.5, 0.0, 1.0);
  vec3 color = mix(u_color1, u_color2, blend);

  // Two-Layer Lumn Glow Profile:
  // 1. Crisp Luminous Core Rim: bright neon line hugging the outer rectangle (~3-5px)
  float coreWidth = 2.5 + (u_style == 0 ? (u_bass * 2.5 + u_beat * 2.0) : 1.0);
  float coreGlow = exp(-dist / coreWidth);

  // 2. Soft Inward Halo Bloom: smooth exponential decay with clean zero windowing
  float normDist = dist / max(maxReach, 1.0);
  float haloGlow = exp(-normDist * 3.4) * (1.0 - smoothstep(0.65, 1.0, normDist));

  float totalGlow = coreGlow * 1.4 + haloGlow * 0.75;
  float pulse = u_style == 0
    ? (0.85 + u_bass * 0.45 + u_beat * 0.35)
    : (u_style == 1 ? (0.92 + sin(u_time * 1.8) * 0.08) : 0.88);

  float finalAlpha = clamp(totalGlow * u_brightness * pulse * u_opacity, 0.0, 1.0);

  // Strict cut for invisible background pixels (zero dark haze or tint)
  if (finalAlpha < 0.002) {
    fragColor = vec4(0.0);
    return;
  }

  // Premultiplied alpha output (CRITICAL for Windows WebView2 per-pixel transparency)
  fragColor = vec4(color * finalAlpha, finalAlpha);
}
`;

export const AuroEdgeCanvas: React.FC<AuroEdgeCanvasProps> = ({ className, externalFrame }) => {
  const canvasRef = useRef<HTMLCanvasElement | null>(null);

  // Smoothed visual & audio parameters for 60-165Hz render loop
  const stateRef = useRef({
    bass: 0,
    mid: 0,
    energy: 0,
    beat: 0,
    opacity: 0,
    c1: [1.0, 0.3, 0.6] as [number, number, number],
    c2: [0.3, 0.5, 1.0] as [number, number, number],
    targetC1: [1.0, 0.3, 0.6] as [number, number, number],
    targetC2: [0.3, 0.5, 1.0] as [number, number, number],
    style: 0,
    thickness: 0.55,
    brightness: 0.75,
    lastTime: performance.now(),
  });

  useEffect(() => {
    const canvas = canvasRef.current;
    if (!canvas) return;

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
      // 2D Canvas Fallback: strokes a matching glowing rounded-rectangle perimeter
      const ctx2d = canvas.getContext('2d');
      const render2d = (now: number) => {
        if (!isRunning) return;
        rafId = requestAnimationFrame(render2d);
        if (!ctx2d) return;

        const dt = Math.min((now - stateRef.current.lastTime) / 1000, 0.1);
        stateRef.current.lastTime = now;

        const store = useAuroStore.getState();
        const telemetry = externalFrame || getLatestAuroTelemetry();
        const isEnabled = externalFrame ? true : store.enabled;
        const targetOpacity = isEnabled && (telemetry.isPlaying || store.style !== 'music_sync') ? 1.0 : 0.0;
        stateRef.current.opacity += (targetOpacity - stateRef.current.opacity) * Math.min(1.0, dt * 3.0);

        ctx2d.clearRect(0, 0, canvas.width, canvas.height);
        if (stateRef.current.opacity <= 0.001) return;

        const w = canvas.width;
        const h = canvas.height;
        const hex1 = externalFrame
          ? externalFrame.color1
          : store.colorMode === 'album' ? store.albumColor1 : store.customColor1;
        const hex2 = externalFrame
          ? externalFrame.color2
          : store.colorMode === 'album' ? store.albumColor2 : store.customColor2;

        ctx2d.save();
        ctx2d.globalAlpha = stateRef.current.opacity * (externalFrame ? externalFrame.brightness : store.brightness);

        // Soft halo stroke
        const grad = ctx2d.createLinearGradient(0, 0, w, h);
        grad.addColorStop(0, hex1);
        grad.addColorStop(1, hex2);
        ctx2d.strokeStyle = grad;
        ctx2d.lineWidth = 18 * (externalFrame ? externalFrame.thickness : store.thickness);
        ctx2d.beginPath();
        if (ctx2d.roundRect) {
          ctx2d.roundRect(4, 4, w - 8, h - 8, 14);
        } else {
          ctx2d.rect(4, 4, w - 8, h - 8);
        }
        ctx2d.stroke();

        // Crisp inner core rim
        ctx2d.lineWidth = 3.5;
        ctx2d.globalAlpha = stateRef.current.opacity;
        ctx2d.stroke();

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
    const uBassLoc = gl.getUniformLocation(program, 'u_bass');
    const uMidLoc = gl.getUniformLocation(program, 'u_mid');
    const uEnergyLoc = gl.getUniformLocation(program, 'u_energy');
    const uBeatLoc = gl.getUniformLocation(program, 'u_beat');
    const uStyleLoc = gl.getUniformLocation(program, 'u_style');
    const uOpacityLoc = gl.getUniformLocation(program, 'u_opacity');

    // Premultiplied alpha blend state
    gl.enable(gl.BLEND);
    gl.blendFunc(gl.ONE, gl.ONE_MINUS_SRC_ALPHA);

    let startTime = performance.now();

    const render = (now: number) => {
      if (!isRunning) return;
      rafId = requestAnimationFrame(render);

      const dt = Math.min((now - stateRef.current.lastTime) / 1000, 0.1);
      stateRef.current.lastTime = now;

      // Extract telemetry & configuration
      const store = useAuroStore.getState();
      const telemetry = externalFrame || getLatestAuroTelemetry();
      const isEnabled = externalFrame ? true : store.enabled;

      // Opacity fade: fade in to 1.0 when active, hold gentle 0.38 resting glow when paused, fade out when disabled
      const styleName: AuroStyle = (externalFrame?.style as AuroStyle) || store.style;
      const shouldFullGlow = isEnabled && (telemetry.isPlaying || styleName !== 'music_sync');
      const targetOpacity = isEnabled ? (shouldFullGlow ? 1.0 : 0.38) : 0.0;
      stateRef.current.opacity += (targetOpacity - stateRef.current.opacity) * Math.min(1.0, dt * 2.5);

      // Zero-Idle Optimization: If opacity is ~0, clear canvas to true 0.0 alpha and skip fragment execution
      if (stateRef.current.opacity <= 0.001) {
        gl.clearColor(0.0, 0.0, 0.0, 0.0);
        gl.clear(gl.COLOR_BUFFER_BIT);
        return;
      }

      // Smoothly interpolate audio levels
      stateRef.current.bass += (telemetry.bass - stateRef.current.bass) * Math.min(1.0, dt * 10.0);
      stateRef.current.mid += (telemetry.mid - stateRef.current.mid) * Math.min(1.0, dt * 10.0);
      stateRef.current.energy += (telemetry.energy - stateRef.current.energy) * Math.min(1.0, dt * 8.0);
      stateRef.current.beat += (telemetry.beat - stateRef.current.beat) * Math.min(1.0, dt * 12.0);

      // Color crossfade over ~1.5s
      const hex1 = externalFrame
        ? externalFrame.color1
        : store.colorMode === 'album' ? store.albumColor1 : store.customColor1;
      const hex2 = externalFrame
        ? externalFrame.color2
        : store.colorMode === 'album' ? store.albumColor2 : store.customColor2;

      stateRef.current.targetC1 = hexToRgb(hex1);
      stateRef.current.targetC2 = hexToRgb(hex2);

      const colorLerpRate = Math.min(1.0, dt * 2.0);
      for (let i = 0; i < 3; i++) {
        stateRef.current.c1[i] += (stateRef.current.targetC1[i] - stateRef.current.c1[i]) * colorLerpRate;
        stateRef.current.c2[i] += (stateRef.current.targetC2[i] - stateRef.current.c2[i]) * colorLerpRate;
      }

      const styleInt = styleName === 'music_sync' ? 0 : styleName === 'smooth_flow' ? 1 : 2;
      const thickness = externalFrame ? externalFrame.thickness : store.thickness;
      const brightness = externalFrame ? externalFrame.brightness : store.brightness;

      gl.useProgram(program);
      gl.uniform2f(uResLoc, canvas.width, canvas.height);
      gl.uniform1f(uTimeLoc, (now - startTime) / 1000);
      gl.uniform3fv(uC1Loc, stateRef.current.c1);
      gl.uniform3fv(uC2Loc, stateRef.current.c2);
      gl.uniform1f(uThickLoc, thickness);
      gl.uniform1f(uBrightLoc, brightness);
      gl.uniform1f(uBassLoc, stateRef.current.bass);
      gl.uniform1f(uMidLoc, stateRef.current.mid);
      gl.uniform1f(uEnergyLoc, stateRef.current.energy);
      gl.uniform1f(uBeatLoc, stateRef.current.beat);
      gl.uniform1i(uStyleLoc, styleInt);
      gl.uniform1f(uOpacityLoc, stateRef.current.opacity);

      // Clear every frame with 100% zero-alpha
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
  }, [externalFrame]);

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
