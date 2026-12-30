import React, { useEffect, useRef } from 'react';
import { getAudioAnalyser } from '../../hooks/useAudioPlayer';
import { getLatestAuroTelemetry } from '../../hooks/useAuroAudioTap';
import { extractAlbumColors } from '../../lib/colorExtractor';

const SETTINGS = {
  blurBase: 11,
  artBaseOpacity: 0.45,
  blurBlobs: 90,
  speed: 1.0,
  glowIntensity: 0.85,
  vignetteStrength: 0.8,
  pocketCount: 3,
  pocketOpacityMax: 0.88,
  pocketGrainOpacity: 0.14,
  globalGrainOpacity: 0.035,
  fadeMin: 1.8,
  fadeMax: 2.8,
  sweepIntervalMin: 5.0,
  sweepIntervalMax: 9.0,
};

export interface LivingCoverCanvasProps {
  albumArtUrl?: string | null;
  isPlaying: boolean;
  intensity?: number;
  accentPrimary?: string;
  accentSecondary?: string;
  className?: string;
}

type RgbVec = [number, number, number];

interface Palette5 {
  accent: RgbVec;
  c1: RgbVec;
  c2: RgbVec;
  c3: RgbVec;
  c4: RgbVec;
  c5: RgbVec;
}

interface DustParticle {
  x: number;
  y: number;
  vx: number;
  vy: number;
  radius: number;
  alpha: number;
}

interface DustStreak {
  x: number;
  y: number;
  vx: number;
  vy: number;
  length: number;
  age: number;
  duration: number;
}

type PocketPhase = 'fadeIn' | 'hold' | 'fadeOut' | 'rest';

interface RevealPocketState {
  phase: PocketPhase;
  elapsed: number;
  fadeInDur: number;
  holdDur: number;
  fadeOutDur: number;
  restDur: number;
  peakOpacity: number;
  px: number;
  py: number;
  driftTime: number;
  driftPhaseX: number;
  driftPhaseY: number;
  driftAmpX: number;
  driftAmpY: number;
}

export const NEUTRAL_DARK_PALETTE: Palette5 = {
  accent: [10, 10, 12],
  c1: [0, 0, 0],
  c2: [10, 10, 12],
  c3: [0, 0, 0],
  c4: [10, 10, 12],
  c5: [0, 0, 0],
};

export const WHITE_SILVER_PALETTE: Palette5 = {
  accent: [248, 250, 252],
  c1: [160, 168, 180],
  c2: [226, 232, 240],
  c3: [248, 250, 252],
  c4: [196, 203, 214],
  c5: [255, 255, 255],
};

const extractedPalette5Cache = new Map<string, Palette5>();

export function seedLivingCoverPaletteCache(url: string, palette: Palette5): void {
  if (!url) return;
  if (extractedPalette5Cache.size > 150) {
    const firstKey = extractedPalette5Cache.keys().next().value;
    if (firstKey) extractedPalette5Cache.delete(firstKey);
  }
  extractedPalette5Cache.set(url, clonePalette(palette));
}

export function clearLivingCoverPaletteCacheForTest(): void {
  extractedPalette5Cache.clear();
}

function isNeutralWhiteSilverPair(primary?: string, secondary?: string): boolean {
  const p = (primary || '').trim().toUpperCase();
  const s = (secondary || '').trim().toUpperCase();
  return p === '#FFFFFF' && (!s || s === '#CBD5E1');
}

// Generated once with mid-gray-centered noise (128 ± 70, alpha 255) for color-neutral overlay blend
function createNeutralGrainTileDataUrl(): string {
  if (typeof document === 'undefined') return '';
  try {
    const c = document.createElement('canvas');
    c.width = 256;
    c.height = 256;
    const ctx = c.getContext('2d');
    if (!ctx) return '';
    const imgData = ctx.createImageData(256, 256);
    const data = imgData.data;
    for (let i = 0; i < data.length; i += 4) {
      const v = Math.max(0, Math.min(255, Math.round(128 + (Math.random() * 2 - 1) * 70)));
      data[i] = v;
      data[i + 1] = v;
      data[i + 2] = v;
      data[i + 3] = 255;
    }
    ctx.putImageData(imgData, 0, 0);
    return c.toDataURL('image/png');
  } catch {
    return '';
  }
}

function rgbToHsl(r: number, g: number, b: number): [number, number, number] {
  const rn = r / 255;
  const gn = g / 255;
  const bn = b / 255;
  const max = Math.max(rn, gn, bn);
  const min = Math.min(rn, gn, bn);
  const l = (max + min) * 0.5;
  if (max === min) return [0, 0, l];
  const d = max - min;
  const s = l > 0.5 ? d / (2 - max - min) : d / (max + min);
  let h = 0;
  if (max === rn) h = (gn - bn) / d + (gn < bn ? 6 : 0);
  else if (max === gn) h = (bn - rn) / d + 2;
  else h = (rn - gn) / d + 4;
  return [h / 6, s, l];
}

function hslToRgb255(h: number, s: number, l: number): RgbVec {
  const hue = ((h % 1) + 1) % 1;
  const sat = Math.max(0, Math.min(1, s));
  const lum = Math.max(0, Math.min(1, l));
  if (sat === 0) {
    const v = Math.round(lum * 255);
    return [v, v, v];
  }
  const q = lum < 0.5 ? lum * (1 + sat) : lum + sat - lum * sat;
  const p = 2 * lum - q;
  const h2r = (t: number) => {
    const tt = ((t % 1) + 1) % 1;
    if (tt < 1 / 6) return p + (q - p) * 6 * tt;
    if (tt < 0.5) return q;
    if (tt < 2 / 3) return p + (q - p) * (2 / 3 - tt) * 6;
    return p;
  };
  return [
    Math.round(h2r(hue + 1 / 3) * 255),
    Math.round(h2r(hue) * 255),
    Math.round(h2r(hue - 1 / 3) * 255),
  ];
}

function hexToRgb255(hex?: string, fallback: RgbVec = [10, 10, 12]): RgbVec {
  if (!hex) return fallback;
  const cleaned = hex.trim().replace('#', '');
  if (cleaned.length === 3) {
    const r = parseInt(cleaned[0] + cleaned[0], 16);
    const g = parseInt(cleaned[1] + cleaned[1], 16);
    const b = parseInt(cleaned[2] + cleaned[2], 16);
    if (!Number.isNaN(r) && !Number.isNaN(g) && !Number.isNaN(b)) return [r, g, b];
  }
  if (cleaned.length >= 6) {
    const r = parseInt(cleaned.slice(0, 2), 16);
    const g = parseInt(cleaned.slice(2, 4), 16);
    const b = parseInt(cleaned.slice(4, 6), 16);
    if (!Number.isNaN(r) && !Number.isNaN(g) && !Number.isNaN(b)) return [r, g, b];
  }
  const rgbMatch = hex.match(/rgba?\((\d+),\s*(\d+),\s*(\d+)/i);
  if (rgbMatch) {
    return [
      Math.min(255, Math.max(0, Number(rgbMatch[1]))),
      Math.min(255, Math.max(0, Number(rgbMatch[2]))),
      Math.min(255, Math.max(0, Number(rgbMatch[3]))),
    ];
  }
  return fallback;
}

function rgbChroma(rgb: RgbVec): number {
  return (Math.max(rgb[0], rgb[1], rgb[2]) - Math.min(rgb[0], rgb[1], rgb[2])) / 255;
}

export function buildPaletteVariants(base: RgbVec, secondary?: RgbVec): Palette5 {
  const baseChroma = rgbChroma(base);
  const secChroma = secondary ? rgbChroma(secondary) : 0;
  if (baseChroma < 0.14 && (!secondary || secChroma < 0.14)) {
    return clonePalette(WHITE_SILVER_PALETTE);
  }

  const [h, s, l] = rgbToHsl(base[0], base[1], base[2]);
  const secHsl = secondary ? rgbToHsl(secondary[0], secondary[1], secondary[2]) : null;
  const effectiveSecChromatic = Boolean(secHsl && secChroma >= 0.14);

  const [h2, s2, l2] = effectiveSecChromatic && secHsl
    ? [secHsl[0], Math.max(0.32, secHsl[1]), secHsl[2]]
    : [(h + 0.08) % 1, Math.max(0.45, s), Math.min(0.58, Math.max(0.28, l))];
  const accent = hslToRgb255(h, Math.max(0.55, s), Math.min(0.62, Math.max(0.36, l)));
  return {
    accent,
    c1: hslToRgb255(h, Math.max(0.45, s), Math.max(0.20, l * 0.65)),
    c2: hslToRgb255(h2, Math.max(0.45, s2), Math.max(0.26, l2 * 0.85)),
    c3: hslToRgb255(h, Math.max(0.50, s), Math.min(0.56, l * 1.1)),
    c4: hslToRgb255((h + 0.92) % 1, Math.max(0.42, s * 0.9), Math.max(0.22, l * 0.72)),
    c5: hslToRgb255(h, Math.max(0.50, s * 0.95), Math.min(0.72, l * 1.32)),
  };
}

export function resolveInitialLivingCoverState(params: {
  albumArtUrl?: string | null;
  accentPrimary?: string;
  accentSecondary?: string;
}): { palette: Palette5; ready: boolean } {
  const { albumArtUrl, accentPrimary, accentSecondary } = params;
  if (albumArtUrl) {
    const cached = extractedPalette5Cache.get(albumArtUrl);
    if (cached) {
      return { palette: clonePalette(cached), ready: true };
    }
  }

  if (accentPrimary || accentSecondary) {
    if (albumArtUrl && isNeutralWhiteSilverPair(accentPrimary, accentSecondary)) {
      return { palette: clonePalette(NEUTRAL_DARK_PALETTE), ready: false };
    }
    const base = hexToRgb255(accentPrimary, NEUTRAL_DARK_PALETTE.accent);
    const sec = accentSecondary ? hexToRgb255(accentSecondary, NEUTRAL_DARK_PALETTE.c2) : undefined;
    return { palette: buildPaletteVariants(base, sec), ready: true };
  }

  return { palette: clonePalette(NEUTRAL_DARK_PALETTE), ready: false };
}

function extractPalette40x40(img: HTMLImageElement): Palette5 | null {
  try {
    const size = 40;
    const canvas = document.createElement('canvas');
    canvas.width = size;
    canvas.height = size;
    const ctx = canvas.getContext('2d', { willReadFrequently: true });
    if (!ctx) return null;
    ctx.drawImage(img, 0, 0, size, size);
    const data = ctx.getImageData(0, 0, size, size).data;

    const BUCKETS = 12;
    const counts = new Float32Array(BUCKETS);
    const satSums = new Float32Array(BUCKETS);
    const rSums = new Float32Array(BUCKETS);
    const gSums = new Float32Array(BUCKETS);
    const bSums = new Float32Array(BUCKETS);

    let validPixels = 0;
    let chromaticPixels = 0;

    for (let i = 0; i < data.length; i += 4) {
      if (data[i + 3] < 128) continue;
      const r = data[i];
      const g = data[i + 1];
      const b = data[i + 2];
      const [h, s, l] = rgbToHsl(r, g, b);
      if (l < 0.08 || l > 0.94) continue;
      validPixels += 1;
      if (s < 0.14) continue;
      chromaticPixels += 1;

      const bucket = Math.min(BUCKETS - 1, Math.floor(h * BUCKETS));
      counts[bucket] += 1;
      satSums[bucket] += s;
      rSums[bucket] += r;
      gSums[bucket] += g;
      bSums[bucket] += b;
    }

    if (validPixels > 0 && chromaticPixels / validPixels < 0.08) {
      return clonePalette(WHITE_SILVER_PALETTE);
    }

    const scored: { color: RgbVec; score: number; sat: number; lum: number }[] = [];
    for (let b = 0; b < BUCKETS; b++) {
      if (counts[b] <= 0) continue;
      const avgSat = satSums[b] / counts[b];
      const avgColor: RgbVec = [
        Math.round(rSums[b] / counts[b]),
        Math.round(gSums[b] / counts[b]),
        Math.round(bSums[b] / counts[b]),
      ];
      const [, sat, lum] = rgbToHsl(avgColor[0], avgColor[1], avgColor[2]);
      scored.push({
        color: avgColor,
        score: counts[b] * avgSat,
        sat,
        lum,
      });
    }

    if (scored.length === 0) return null;

    scored.sort((a, b) => b.score - a.score);
    const top5 = scored.slice(0, 5);

    let accentEntry = top5[0];
    let bestAccentMetric = -1;
    for (const item of top5) {
      const metric = item.sat * 0.65 + item.lum * 0.35;
      if (metric > bestAccentMetric) {
        bestAccentMetric = metric;
        accentEntry = item;
      }
    }

    const sortedByBrightness = top5
      .map((item) => item.color)
      .sort((a, b) => rgbToHsl(a[0], a[1], a[2])[2] - rgbToHsl(b[0], b[1], b[2])[2]);

    const [ah, as, al] = rgbToHsl(accentEntry.color[0], accentEntry.color[1], accentEntry.color[2]);
    const variantPool: RgbVec[] = [
      hslToRgb255(ah, Math.min(0.95, as * 1.1), Math.max(0.18, al * 0.55)),
      hslToRgb255(ah, Math.min(0.95, as * 1.05), Math.min(0.76, al * 1.35)),
      hslToRgb255((ah + 0.08) % 1, Math.min(0.9, as), Math.max(0.24, al * 0.72)),
      hslToRgb255((ah + 0.92) % 1, Math.min(0.9, as), Math.min(0.68, al * 1.18)),
      accentEntry.color,
    ];
    let vIdx = 0;
    while (sortedByBrightness.length < 5) {
      sortedByBrightness.push(variantPool[vIdx % variantPool.length]);
      vIdx += 1;
    }

    return {
      accent: accentEntry.color,
      c1: sortedByBrightness[0],
      c2: sortedByBrightness[1],
      c3: sortedByBrightness[2],
      c4: sortedByBrightness[3],
      c5: sortedByBrightness[4],
    };
  } catch {
    return null;
  }
}

function rgbCss(rgb: RgbVec): string {
  return `rgb(${Math.round(rgb[0])}, ${Math.round(rgb[1])}, ${Math.round(rgb[2])})`;
}

function clonePalette(p: Palette5): Palette5 {
  return {
    accent: [...p.accent] as RgbVec,
    c1: [...p.c1] as RgbVec,
    c2: [...p.c2] as RgbVec,
    c3: [...p.c3] as RgbVec,
    c4: [...p.c4] as RgbVec,
    c5: [...p.c5] as RgbVec,
  };
}

function lerpRgb(from: RgbVec, to: RgbVec, t: number): RgbVec {
  return [
    from[0] + (to[0] - from[0]) * t,
    from[1] + (to[1] - from[1]) * t,
    from[2] + (to[2] - from[2]) * t,
  ];
}

function easeInOutSmooth(p: number): number {
  const c = Math.max(0, Math.min(1, p));
  return c * c * (3 - 2 * c);
}

const MIN_POCKET_DISTANCE = 28;

function pickRandomFocusPocket(
  p: RevealPocketState,
  allPockets: RevealPocketState[] = [],
  selfIndex: number = -1
) {
  const fadeSpan = Math.max(0.1, SETTINGS.fadeMax - SETTINGS.fadeMin);
  const activePeers = allPockets.filter(
    (other, idx) => idx !== selfIndex && other.phase !== 'rest'
  );

  let bestX = 15 + Math.random() * 70; // 15%..85% X
  let bestY = 15 + Math.random() * 65; // 15%..80% Y
  let bestMinDist = -1;

  for (let attempt = 0; attempt < 16; attempt++) {
    const cx = 15 + Math.random() * 70;
    const cy = 15 + Math.random() * 65;
    if (activePeers.length === 0) {
      bestX = cx;
      bestY = cy;
      break;
    }
    let minDist = Infinity;
    for (const peer of activePeers) {
      const dist = Math.hypot(cx - peer.px, cy - peer.py);
      if (dist < minDist) minDist = dist;
    }
    if (minDist >= MIN_POCKET_DISTANCE) {
      bestX = cx;
      bestY = cy;
      break;
    }
    if (minDist > bestMinDist) {
      bestMinDist = minDist;
      bestX = cx;
      bestY = cy;
    }
  }

  p.px = bestX;
  p.py = bestY;
  p.driftTime = 0;
  p.driftPhaseX = Math.random() * Math.PI * 2;
  p.driftPhaseY = Math.random() * Math.PI * 2;
  p.driftAmpX = 1.6 + Math.random() * 1.4;
  p.driftAmpY = 1.2 + Math.random() * 1.2;
  p.fadeInDur = SETTINGS.fadeMin + Math.random() * fadeSpan;
  p.holdDur = 1.4 + Math.random() * 1.5;
  p.fadeOutDur = SETTINGS.fadeMin + Math.random() * fadeSpan;
  p.restDur = 0.7 + Math.random() * 1.5;
  p.peakOpacity = Math.min(
    SETTINGS.pocketOpacityMax,
    0.65 + Math.random() * Math.max(0.05, SETTINGS.pocketOpacityMax - 0.65)
  );
}

function applyFocusVars(wrapEl: HTMLDivElement | null, rimEl: HTMLDivElement | null, px: number, py: number) {
  const pxVal = `${px.toFixed(1)}%`;
  const pyVal = `${py.toFixed(1)}%`;
  if (wrapEl) {
    wrapEl.style.setProperty('--px', pxVal);
    wrapEl.style.setProperty('--py', pyVal);
  }
  if (rimEl) {
    rimEl.style.setProperty('--px', pxVal);
    rimEl.style.setProperty('--py', pyVal);
  }
}

export const LivingCoverCanvas: React.FC<LivingCoverCanvasProps> = ({
  albumArtUrl,
  isPlaying,
  intensity = 1.0,
  accentPrimary,
  accentSecondary,
  className = '',
}) => {
  const rootRef = useRef<HTMLDivElement | null>(null);
  const artARef = useRef<HTMLDivElement | null>(null);
  const artBRef = useRef<HTMLDivElement | null>(null);
  const blobRefs = useRef<(HTMLDivElement | null)[]>([]);
  const baseGrainRef = useRef<HTMLDivElement | null>(null);
  const pocketRimRefs = useRef<(HTMLDivElement | null)[]>([]);
  const pocketRefs = useRef<(HTMLDivElement | null)[]>([]);
  const pocketArtRefs = useRef<(HTMLDivElement | null)[]>([]);
  const pocketGrainRefs = useRef<(HTMLDivElement | null)[]>([]);
  const pocketSweepRefs = useRef<(HTMLDivElement | null)[]>([]);
  const lightLeakRef = useRef<HTMLDivElement | null>(null);
  const dustCanvasRef = useRef<HTMLCanvasElement | null>(null);

  const propsRef = useRef({ isPlaying, intensity, hasArt: Boolean(albumArtUrl) });
  propsRef.current = { isPlaying, intensity, hasArt: Boolean(albumArtUrl) };

  const activeLayerRef = useRef<'A' | 'B'>('A');
  const blobsContainerRef = useRef<HTMLDivElement | null>(null);
  const initialState = resolveInitialLivingCoverState({
    albumArtUrl,
    accentPrimary,
    accentSecondary,
  });
  const blobsReadyRef = useRef<boolean>(initialState.ready);
  const paletteAnimRef = useRef<{
    from: Palette5;
    current: Palette5;
    target: Palette5;
    progress: number;
    corsExtracted: boolean;
  }>({
    from: clonePalette(initialState.palette),
    current: clonePalette(initialState.palette),
    target: clonePalette(initialState.palette),
    progress: 1,
    corsExtracted: Boolean(albumArtUrl && initialState.ready),
  });

  const applyPaletteToDom = (p: Palette5) => {
    const root = rootRef.current;
    if (!root) return;
    root.style.setProperty('--accent', rgbCss(p.accent));
    root.style.setProperty('--c1', rgbCss(p.c1));
    root.style.setProperty('--c2', rgbCss(p.c2));
    root.style.setProperty('--c3', rgbCss(p.c3));
    root.style.setProperty('--c4', rgbCss(p.c4));
    root.style.setProperty('--c5', rgbCss(p.c5));
  };

  const commitExtractedPalette = (next: Palette5, cacheUrl?: string | null) => {
    if (cacheUrl) {
      seedLivingCoverPaletteCache(cacheUrl, next);
    }
    const st = paletteAnimRef.current;
    if (!blobsReadyRef.current) {
      blobsReadyRef.current = true;
      st.from = clonePalette(next);
      st.current = clonePalette(next);
      st.target = clonePalette(next);
      st.progress = 1;
      applyPaletteToDom(next);
      if (blobsContainerRef.current) {
        blobsContainerRef.current.style.opacity = String(SETTINGS.glowIntensity);
      }
      return;
    }
    st.from = clonePalette(st.current);
    st.target = clonePalette(next);
    st.progress = 0;
  };

  // Generate mid-gray neutral 256x256 tile ONCE on mount
  useEffect(() => {
    const grainUrl = createNeutralGrainTileDataUrl();
    if (!grainUrl) return;
    const bg = `url("${grainUrl}")`;
    if (baseGrainRef.current) {
      baseGrainRef.current.style.backgroundImage = bg;
    }
    for (const el of pocketGrainRefs.current) {
      if (el) el.style.backgroundImage = bg;
    }
  }, []);

  // Sync palette synchronously from cache or explicit non-neutral accents, then extract asynchronously
  useEffect(() => {
    const resolved = resolveInitialLivingCoverState({
      albumArtUrl,
      accentPrimary,
      accentSecondary,
    });
    paletteAnimRef.current.corsExtracted = false;

    if (resolved.ready) {
      commitExtractedPalette(resolved.palette);
    } else if (!blobsReadyRef.current && blobsContainerRef.current) {
      blobsContainerRef.current.style.opacity = '0';
      applyPaletteToDom(NEUTRAL_DARK_PALETTE);
    }

    if (!albumArtUrl) {
      return;
    }

    let cancelled = false;
    extractAlbumColors(albumArtUrl)
      .then(([pHex, sHex]) => {
        if (cancelled || paletteAnimRef.current.corsExtracted) return;
        const base = hexToRgb255(pHex, WHITE_SILVER_PALETTE.accent);
        const sec = sHex ? hexToRgb255(sHex, WHITE_SILVER_PALETTE.c2) : undefined;
        commitExtractedPalette(buildPaletteVariants(base, sec), albumArtUrl);
      })
      .catch(() => {});

    return () => {
      cancelled = true;
    };
  }, [albumArtUrl, accentPrimary, accentSecondary]);

  // Decode album art once for unified .art-base A/B pair + pixel-aligned sharp pocket layers + 40x40 palette
  useEffect(() => {
    const elA = artARef.current;
    const elB = artBRef.current;
    if (!elA || !elB) return;

    if (!albumArtUrl) {
      elA.style.opacity = '0';
      elB.style.opacity = '0';
      for (const pArt of pocketArtRefs.current) {
        if (pArt) pArt.style.backgroundImage = '';
      }
      return;
    }

    let cancelled = false;

    const corsImg = new Image();
    corsImg.crossOrigin = 'anonymous';
    corsImg.decoding = 'async';
    corsImg.onload = () => {
      if (cancelled) return;
      const extracted = extractPalette40x40(corsImg);
      if (extracted) {
        paletteAnimRef.current.corsExtracted = true;
        commitExtractedPalette(extracted, albumArtUrl);
      }
    };
    corsImg.src = albumArtUrl;

    const displayImg = new Image();
    displayImg.decoding = 'async';
    displayImg.onload = async () => {
      try {
        if (typeof displayImg.decode === 'function') {
          await displayImg.decode();
        }
      } catch {}
      if (cancelled) return;

      const cssBg = `url("${albumArtUrl.replace(/"/g, '\\"')}")`;
      for (const pArt of pocketArtRefs.current) {
        if (pArt) pArt.style.backgroundImage = cssBg;
      }

      const showInA = activeLayerRef.current !== 'A';
      const incoming = showInA ? elA : elB;
      const outgoing = showInA ? elB : elA;

      incoming.style.backgroundImage = cssBg;
      void incoming.offsetWidth;
      incoming.style.opacity = String(SETTINGS.artBaseOpacity);
      outgoing.style.opacity = '0';
      activeLayerRef.current = showInA ? 'A' : 'B';
    };
    displayImg.src = albumArtUrl;

    return () => {
      cancelled = true;
    };
  }, [albumArtUrl]);

  // Unified rAF loop driving single shared transform across .art-base + pixel-aligned focus pockets
  useEffect(() => {
    const root = rootRef.current;
    const dustCanvas = dustCanvasRef.current;
    if (!root || !dustCanvas) return;

    const dustCtx = dustCanvas.getContext('2d');

    let viewportW = root.clientWidth || window.innerWidth || 1280;
    let viewportH = root.clientHeight || window.innerHeight || 720;

    const motionMq =
      typeof window !== 'undefined' && typeof window.matchMedia === 'function'
        ? window.matchMedia('(prefers-reduced-motion: reduce)')
        : null;
    let reducedMotion = Boolean(motionMq?.matches);

    const syncDustSize = () => {
      const dpr = Math.min(window.devicePixelRatio || 1, 2);
      viewportW = root.clientWidth || window.innerWidth || 1280;
      viewportH = root.clientHeight || window.innerHeight || 720;
      const targetW = Math.max(2, Math.floor(viewportW * dpr));
      const targetH = Math.max(2, Math.floor(viewportH * dpr));
      if (dustCanvas.width !== targetW || dustCanvas.height !== targetH) {
        dustCanvas.width = targetW;
        dustCanvas.height = targetH;
      }
      if (dustCtx) {
        dustCtx.setTransform(dpr, 0, 0, dpr, 0, 0);
      }
    };
    syncDustSize();
    window.addEventListener('resize', syncDustSize);
    const ro = typeof ResizeObserver !== 'undefined' ? new ResizeObserver(syncDustSize) : null;
    ro?.observe(root);

    const particles: DustParticle[] = Array.from({ length: 60 }, () => {
      const speed = 5 + Math.random() * 20;
      const angle = -Math.PI * (0.16 + Math.random() * 0.22);
      return {
        x: Math.random() * viewportW,
        y: Math.random() * viewportH,
        vx: Math.cos(angle) * speed,
        vy: Math.sin(angle) * speed,
        radius: 0.5 + Math.random() * 1.5,
        alpha: 0.15 + Math.random() * 0.45,
      };
    });

    const streaks: DustStreak[] = [];
    let nextStreakIn = 1.5 + Math.random() * 3.0;

    const pockets: RevealPocketState[] = [];
    for (let idx = 0; idx < SETTINGS.pocketCount; idx++) {
      const p: RevealPocketState = {
        phase: idx === 0 ? 'fadeIn' : 'rest',
        elapsed: 0,
        fadeInDur: SETTINGS.fadeMin,
        holdDur: 1.8,
        fadeOutDur: SETTINGS.fadeMin,
        restDur: idx === 1 ? 1.1 : idx === 2 ? 2.4 : 1.0,
        peakOpacity: SETTINGS.pocketOpacityMax,
        px: 50,
        py: 45,
        driftTime: 0,
        driftPhaseX: 0,
        driftPhaseY: 0,
        driftAmpX: 2.0,
        driftAmpY: 1.6,
      };
      pickRandomFocusPocket(p, pockets, idx);
      if (idx === 0) p.elapsed = p.fadeInDur * 0.4;
      if (idx === 1) p.restDur = 1.1;
      if (idx === 2) p.restDur = 2.4;
      pockets.push(p);
      applyFocusVars(pocketRefs.current[idx], pocketRimRefs.current[idx], p.px, p.py);
    }

    const leakSpan = Math.max(0.5, SETTINGS.sweepIntervalMax - SETTINGS.sweepIntervalMin);
    const leakState = {
      active: false,
      age: 0,
      duration: 1.6,
      nextIn: SETTINGS.sweepIntervalMin + Math.random() * leakSpan,
      cooldown: 0,
    };

    const blobSpecs = [
      { sizeVw: 60, cxRatio: 0.28, cyRatio: 0.38, axVw: 22, ayVw: 18, fx: 0.11, fy: 0.09, phaseX: Math.random() * Math.PI * 2, phaseY: Math.random() * Math.PI * 2, fs: 0.14, phaseS: Math.random() * Math.PI * 2 },
      { sizeVw: 50, cxRatio: 0.72, cyRatio: 0.34, axVw: 26, ayVw: 20, fx: 0.15, fy: 0.12, phaseX: Math.random() * Math.PI * 2, phaseY: Math.random() * Math.PI * 2, fs: 0.19, phaseS: Math.random() * Math.PI * 2 },
      { sizeVw: 45, cxRatio: 0.35, cyRatio: 0.68, axVw: 28, ayVw: 22, fx: 0.18, fy: 0.14, phaseX: Math.random() * Math.PI * 2, phaseY: Math.random() * Math.PI * 2, fs: 0.24, phaseS: Math.random() * Math.PI * 2 },
      { sizeVw: 35, cxRatio: 0.68, cyRatio: 0.66, axVw: 18, ayVw: 25, fx: 0.21, fy: 0.17, phaseX: Math.random() * Math.PI * 2, phaseY: Math.random() * Math.PI * 2, fs: 0.28, phaseS: Math.random() * Math.PI * 2 },
    ];

    let freqBuf: Uint8Array<ArrayBuffer> | null = null;
    let smoothBass = 0;
    let smoothEnergy = 0;
    let grainJumpTimer = 0;
    let motionTime = 0;
    let lastTs = performance.now();
    let rafId = 0;

    const applyPaletteCssVars = (p: Palette5) => {
      root.style.setProperty('--accent', rgbCss(p.accent));
      root.style.setProperty('--c1', rgbCss(p.c1));
      root.style.setProperty('--c2', rgbCss(p.c2));
      root.style.setProperty('--c3', rgbCss(p.c3));
      root.style.setProperty('--c4', rgbCss(p.c4));
      root.style.setProperty('--c5', rgbCss(p.c5));
    };
    applyPaletteCssVars(paletteAnimRef.current.current);

    const onVisibilityChange = () => {
      lastTs = performance.now();
    };
    const onReducedMotionChange = (ev: MediaQueryListEvent) => {
      reducedMotion = ev.matches;
    };
    document.addEventListener('visibilitychange', onVisibilityChange);
    motionMq?.addEventListener?.('change', onReducedMotionChange);

    const tick = (now: number) => {
      rafId = requestAnimationFrame(tick);
      // Pause heavy shader work while the Queue panel is open
      if (typeof document !== 'undefined' && document.documentElement.dataset.queuePanel === 'open') return;

      if (typeof document !== 'undefined' && document.hidden) {
        lastTs = now;
        return;
      }

      const dt = Math.min(0.064, Math.max(0.001, (now - lastTs) / 1000));
      lastTs = now;

      const { isPlaying: playingNow, intensity: inten, hasArt } = propsRef.current;

      const palAnim = paletteAnimRef.current;
      if (palAnim.progress < 1) {
        palAnim.progress = Math.min(1, palAnim.progress + dt / 1.2);
        const k = palAnim.progress;
        palAnim.current = {
          accent: lerpRgb(palAnim.from.accent, palAnim.target.accent, k),
          c1: lerpRgb(palAnim.from.c1, palAnim.target.c1, k),
          c2: lerpRgb(palAnim.from.c2, palAnim.target.c2, k),
          c3: lerpRgb(palAnim.from.c3, palAnim.target.c3, k),
          c4: lerpRgb(palAnim.from.c4, palAnim.target.c4, k),
          c5: lerpRgb(palAnim.from.c5, palAnim.target.c5, k),
        };
        applyPaletteCssVars(palAnim.current);
      }

      // Prefers-reduced-motion: single static gentle focus window with motion paused
      if (reducedMotion) {
        const staticTr = 'scale(1.03)';
        if (artARef.current) artARef.current.style.transform = staticTr;
        if (artBRef.current) artBRef.current.style.transform = staticTr;
        if (lightLeakRef.current) lightLeakRef.current.style.opacity = '0';
        if (dustCtx) dustCtx.clearRect(0, 0, viewportW, viewportH);

        for (let i = 0; i < pockets.length; i++) {
          const wrapEl = pocketRefs.current[i];
          const rimEl = pocketRimRefs.current[i];
          const artEl = pocketArtRefs.current[i];
          const sweepEl = pocketSweepRefs.current[i];
          if (!wrapEl) continue;

          if (i === 0 && hasArt) {
            applyFocusVars(wrapEl, rimEl, 50, 45);
            wrapEl.style.opacity = '0.55';
            if (rimEl) rimEl.style.opacity = (0.55 * 0.32).toFixed(3);
            if (artEl) artEl.style.transform = staticTr;
            if (sweepEl) sweepEl.style.opacity = '0';
          } else {
            wrapEl.style.opacity = '0';
            if (rimEl) rimEl.style.opacity = '0';
          }
        }
        return;
      }

      // Heavily damped Web Audio bass & energy feed (lerp 0.13)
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
      if (playingNow && telemetry.isPlaying) {
        if (rawBass < 0.02) {
          rawBass = Math.max(rawBass, telemetry.bass * 0.85 + telemetry.beat * 0.35);
        }
        if (rawEnergy < 0.02) {
          rawEnergy = Math.max(rawEnergy, telemetry.energy);
        }
      }
      const intenFactor = Math.max(0.2, inten);
      const effectiveRawBass = playingNow ? Math.min(1, rawBass * intenFactor) : 0;
      const effectiveRawEnergy = playingNow ? Math.min(1, rawEnergy * intenFactor) : 0;
      smoothBass += (effectiveRawBass - smoothBass) * 0.13;
      smoothEnergy += (effectiveRawEnergy - smoothEnergy) * 0.13;

      // Energy-driven flow speed (clamped calmly when paused)
      const flowDt = dt * SETTINGS.speed * (playingNow ? 0.65 + smoothEnergy * 1.15 : 0.25);
      const lifeDt = dt * SETTINGS.speed * (playingNow ? 1.0 : 0.25);
      motionTime += flowDt;

      // Single unified full-screen cover transform shared across .art-base AND all 3 focus pockets
      const artTx = Math.sin(motionTime * 0.05) * 1.4;
      const artTy = Math.cos(motionTime * 0.04) * 1.2;
      const artRot = Math.sin(motionTime * 0.03) * 0.8;
      const artScale = 1.03 + Math.sin(motionTime * 0.07) * 0.02 + smoothBass * 0.025;
      const sharedArtTransform = `translate3d(${artTx.toFixed(3)}%, ${artTy.toFixed(3)}%, 0) rotate(${artRot.toFixed(3)}deg) scale(${artScale.toFixed(4)})`;

      if (artARef.current) artARef.current.style.transform = sharedArtTransform;
      if (artBRef.current) artBRef.current.style.transform = sharedArtTransform;

      // LAYER 2: Blobs 1..5 driven by motionTime
      const vw = (viewportW || 1280) / 100;
      const blob1El = blobRefs.current[0];
      if (blob1El) {
        const b1Size = 55 * vw;
        const b1Cx = viewportW * 0.5 - b1Size * 0.5;
        const b1Cy = viewportH * 0.30 - b1Size * 0.5;
        const b1X = b1Cx + Math.sin(motionTime * 0.14) * (5 * vw);
        const b1Y = b1Cy + Math.cos(motionTime * 0.11) * (3.5 * vw);
        const b1PulseOpacity = 0.85 + 0.15 * Math.sin(motionTime * 0.9);
        const b1Scale = 1 + smoothBass * 0.25;
        const b1Opacity = Math.min(1, b1PulseOpacity * (0.7 + smoothBass * 0.3));
        blob1El.style.transform = `translate3d(${b1X.toFixed(1)}px, ${b1Y.toFixed(1)}px, 0) scale(${b1Scale.toFixed(3)})`;
        blob1El.style.opacity = b1Opacity.toFixed(3);
      }

      for (let i = 0; i < blobSpecs.length; i++) {
        const el = blobRefs.current[i + 1];
        if (!el) continue;
        const spec = blobSpecs[i];
        const sizePx = spec.sizeVw * vw;
        const cx = viewportW * spec.cxRatio - sizePx * 0.5;
        const cy = viewportH * spec.cyRatio - sizePx * 0.5;
        const x = cx + spec.axVw * vw * Math.sin(motionTime * spec.fx + spec.phaseX);
        const y = cy + spec.ayVw * vw * Math.cos(motionTime * spec.fy + spec.phaseY);
        const sc = 1.0 + 0.15 * Math.sin(motionTime * spec.fs + spec.phaseS);
        el.style.transform = `translate3d(${x.toFixed(1)}px, ${y.toFixed(1)}px, 0) scale(${sc.toFixed(3)})`;
      }

      // Zero-redraw shimmer jump cadence (~90ms)
      grainJumpTimer += dt;
      const shouldJumpGrain = grainJumpTimer >= 0.09;
      if (shouldJumpGrain) grainJumpTimer = 0;

      // Pixel-Aligned Focus/Unblur Pockets + Beat-Reactive Sibling Accent Rim Sheens
      for (let i = 0; i < pockets.length; i++) {
        const p = pockets[i];
        const wrapEl = pocketRefs.current[i];
        const rimEl = pocketRimRefs.current[i];
        const artEl = pocketArtRefs.current[i];
        const grainEl = pocketGrainRefs.current[i];
        const sweepEl = pocketSweepRefs.current[i];
        if (!wrapEl) continue;

        if (!hasArt) {
          wrapEl.style.opacity = '0';
          if (rimEl) rimEl.style.opacity = '0';
          continue;
        }

        if (artEl) {
          artEl.style.transform = sharedArtTransform;
        }

        p.elapsed += lifeDt;
        let baseOpacity = 0;
        let cycleProgress = 0;

        if (p.phase === 'fadeIn') {
          const prog = Math.min(1, p.elapsed / p.fadeInDur);
          baseOpacity = easeInOutSmooth(prog) * p.peakOpacity;
          cycleProgress = prog * 0.35;
          p.driftTime += lifeDt;
          if (prog >= 1) {
            p.phase = 'hold';
            p.elapsed = 0;
          }
        } else if (p.phase === 'hold') {
          const prog = Math.min(1, p.elapsed / p.holdDur);
          baseOpacity = p.peakOpacity;
          cycleProgress = 0.35 + prog * 0.35;
          p.driftTime += lifeDt;
          if (prog >= 1) {
            p.phase = 'fadeOut';
            p.elapsed = 0;
          }
        } else if (p.phase === 'fadeOut') {
          const prog = Math.min(1, p.elapsed / p.fadeOutDur);
          baseOpacity = (1 - easeInOutSmooth(prog)) * p.peakOpacity;
          cycleProgress = 0.70 + prog * 0.30;
          p.driftTime += lifeDt;
          if (prog >= 1) {
            p.phase = 'rest';
            p.elapsed = 0;
            baseOpacity = 0;
          }
        } else {
          baseOpacity = 0;
          const anyOtherVisible = pockets.some(
            (other, idx) => idx !== i && other.phase !== 'rest'
          );
          if (p.elapsed >= p.restDur || !anyOtherVisible) {
            // Re-seed random non-clumping position ONLY while opacity === 0
            pickRandomFocusPocket(p, pockets, i);
            applyFocusVars(wrapEl, rimEl, p.px, p.py);
            p.phase = 'fadeIn';
            p.elapsed = 0;
          }
        }

        if (p.phase !== 'rest') {
          const driftDx =
            (Math.sin(p.driftTime * 0.65 + p.driftPhaseX) - Math.sin(p.driftPhaseX)) *
            p.driftAmpX;
          const driftDy =
            (Math.sin(p.driftTime * 0.52 + p.driftPhaseY) - Math.sin(p.driftPhaseY)) *
            p.driftAmpY;
          const renderPx = Math.max(10, Math.min(90, p.px + driftDx));
          const renderPy = Math.max(10, Math.min(86, p.py + driftDy));
          applyFocusVars(wrapEl, rimEl, renderPx, renderPy);
        }

        const modPocketOpacity = Math.min(1, baseOpacity * (0.9 + smoothBass * 0.22));
        const modRimOpacity = Math.min(1, baseOpacity * (0.32 + smoothBass * 0.25));

        wrapEl.style.opacity = modPocketOpacity.toFixed(3);
        if (rimEl) {
          rimEl.style.opacity = modRimOpacity.toFixed(3);
        }

        if (modPocketOpacity > 0.004) {
          if (grainEl && shouldJumpGrain) {
            const gx = (Math.random() * 2 - 1) * 14;
            const gy = (Math.random() * 2 - 1) * 14;
            grainEl.style.transform = `translate3d(${gx.toFixed(1)}px, ${gy.toFixed(1)}px, 0)`;
          }
          if (sweepEl) {
            sweepEl.style.opacity = '1';
            const sweepPct = -35 + cycleProgress * 70;
            sweepEl.style.transform = `translate3d(${sweepPct.toFixed(2)}%, ${(sweepPct * 0.5).toFixed(2)}%, 0)`;
          }
        }
      }

      // Drop-Triggered & Timed Pre-Blurred Liquid Light-Leak Sweep (3.5s cooldown)
      const leakEl = lightLeakRef.current;
      if (leakEl) {
        leakState.cooldown = Math.max(0, leakState.cooldown - lifeDt);
        if (!leakState.active) {
          leakState.nextIn -= lifeDt;
          const bassDropTrigger =
            playingNow &&
            effectiveRawBass - smoothBass > 0.18 &&
            effectiveRawBass > 0.55 &&
            leakState.cooldown <= 0;
          if (leakState.nextIn <= 0 || bassDropTrigger) {
            leakState.active = true;
            leakState.age = 0;
            leakState.nextIn = SETTINGS.sweepIntervalMin + Math.random() * leakSpan;
            leakState.cooldown = 3.5;
          }
        }

        if (leakState.active) {
          leakState.age += lifeDt;
          const k = leakState.age / leakState.duration;
          if (k >= 1) {
            leakState.active = false;
            leakEl.style.opacity = '0';
          } else {
            const leakOpacity = Math.sin(k * Math.PI) * 0.32;
            const leakShift = -45 + k * 90;
            leakEl.style.opacity = leakOpacity.toFixed(3);
            leakEl.style.transform = `translate3d(${leakShift.toFixed(2)}%, 0, 0)`;
          }
        }
      }

      // LAYER 5: 60 drifting dust particles & occasional diagonal streaks
      if (dustCtx) {
        dustCtx.clearRect(0, 0, viewportW, viewportH);

        for (const p of particles) {
          p.x += p.vx * dt * SETTINGS.speed;
          p.y += p.vy * dt * SETTINGS.speed;
          if (p.x > viewportW + 4) p.x = -4;
          if (p.x < -4) p.x = viewportW + 4;
          if (p.y < -4) p.y = viewportH + 4;
          if (p.y > viewportH + 4) p.y = -4;

          dustCtx.fillStyle = `rgba(255, 255, 255, ${p.alpha.toFixed(2)})`;
          dustCtx.beginPath();
          dustCtx.arc(p.x, p.y, p.radius, 0, Math.PI * 2);
          dustCtx.fill();
        }

        nextStreakIn -= dt * SETTINGS.speed;
        if (nextStreakIn <= 0 && streaks.length < 3) {
          nextStreakIn = 2.8 + Math.random() * 4.0;
          const ang = -Math.PI * (0.18 + Math.random() * 0.16);
          const spd = 280 + Math.random() * 50;
          streaks.push({
            x: Math.random() * viewportW * 0.8,
            y: viewportH * (0.25 + Math.random() * 0.7),
            vx: Math.cos(ang) * spd,
            vy: Math.sin(ang) * spd,
            length: 20 + Math.random() * 40,
            age: 0,
            duration: 0.6,
          });
        }

        for (let i = streaks.length - 1; i >= 0; i--) {
          const s = streaks[i];
          s.age += dt * SETTINGS.speed;
          if (s.age >= s.duration) {
            streaks.splice(i, 1);
            continue;
          }
          s.x += s.vx * dt * SETTINGS.speed;
          s.y += s.vy * dt * SETTINGS.speed;

          const norm = s.age / s.duration;
          const fade = Math.sin(norm * Math.PI);
          const dirLen = Math.hypot(s.vx, s.vy) || 1;
          const tx = (s.vx / dirLen) * s.length;
          const ty = (s.vy / dirLen) * s.length;

          const grad = dustCtx.createLinearGradient(s.x - tx, s.y - ty, s.x, s.y);
          grad.addColorStop(0, 'rgba(255, 255, 255, 0)');
          grad.addColorStop(1, `rgba(255, 255, 255, ${(0.45 * fade).toFixed(3)})`);

          dustCtx.strokeStyle = grad;
          dustCtx.lineWidth = 1.1;
          dustCtx.beginPath();
          dustCtx.moveTo(s.x - tx, s.y - ty);
          dustCtx.lineTo(s.x, s.y);
          dustCtx.stroke();
        }
      }
    };

    rafId = requestAnimationFrame(tick);

    return () => {
      cancelAnimationFrame(rafId);
      ro?.disconnect();
      window.removeEventListener('resize', syncDustSize);
      document.removeEventListener('visibilitychange', onVisibilityChange);
      motionMq?.removeEventListener?.('change', onReducedMotionChange);
    };
  }, []);

  return (
    <div
      ref={rootRef}
      className={className}
      style={{
        position: 'absolute',
        inset: 0,
        overflow: 'hidden',
        background: '#000000',
        pointerEvents: 'none',
        ['--accent' as any]: rgbCss(initialState.palette.accent),
        ['--c1' as any]: rgbCss(initialState.palette.c1),
        ['--c2' as any]: rgbCss(initialState.palette.c2),
        ['--c3' as any]: rgbCss(initialState.palette.c3),
        ['--c4' as any]: rgbCss(initialState.palette.c4),
        ['--c5' as any]: rgbCss(initialState.palette.c5),
      }}
      aria-hidden="true"
    >
      {/* LAYER 1: Unified Full-Screen Cover .art-base A/B Crossfade Pair (Zero side cutoffs) */}
      <div
        ref={artARef}
        className="art-base"
        style={{
          position: 'absolute',
          inset: 0,
          backgroundSize: 'cover',
          backgroundRepeat: 'no-repeat',
          backgroundPosition: 'center 38%',
          willChange: 'transform, opacity',
          filter: `blur(${SETTINGS.blurBase}px) saturate(1.4) brightness(0.55)`,
          opacity: 0,
          transition: 'opacity 1.2s ease',
        }}
      />
      <div
        ref={artBRef}
        className="art-base"
        style={{
          position: 'absolute',
          inset: 0,
          backgroundSize: 'cover',
          backgroundRepeat: 'no-repeat',
          backgroundPosition: 'center 38%',
          willChange: 'transform, opacity',
          filter: `blur(${SETTINGS.blurBase}px) saturate(1.4) brightness(0.55)`,
          opacity: 0,
          transition: 'opacity 1.2s ease',
        }}
      />

      {/* LAYER 2: .blobs (Color-Tracked Screen Glow; blur on container only) */}
      <div
        ref={blobsContainerRef}
        className="blobs"
        style={{
          position: 'absolute',
          inset: 0,
          filter: `blur(${Math.min(140, SETTINGS.blurBlobs)}px)`,
          mixBlendMode: 'screen',
          opacity: initialState.ready ? SETTINGS.glowIntensity : 0,
          transition: 'opacity 600ms ease',
          pointerEvents: 'none',
        }}
      >
        <div
          ref={(el) => {
            blobRefs.current[0] = el;
          }}
          style={{
            position: 'absolute',
            top: 0,
            left: 0,
            width: '55vw',
            height: '55vw',
            borderRadius: '50%',
            background: 'radial-gradient(circle, var(--accent) 0%, transparent 70%)',
            willChange: 'transform, opacity',
          }}
        />
        {[
          { idx: 1, size: '60vw', colorVar: '--c2' },
          { idx: 2, size: '50vw', colorVar: '--c3' },
          { idx: 3, size: '45vw', colorVar: '--c4' },
          { idx: 4, size: '35vw', colorVar: '--c5' },
        ].map((b) => (
          <div
            key={b.idx}
            ref={(el) => {
              blobRefs.current[b.idx] = el;
            }}
            style={{
              position: 'absolute',
              top: 0,
              left: 0,
              width: b.size,
              height: b.size,
              borderRadius: '50%',
              background: `radial-gradient(circle, var(${b.colorVar}) 0%, transparent 70%)`,
              willChange: 'transform',
            }}
          />
        ))}
      </div>

      {/* LAYER 3: .color-grade */}
      <div
        className="color-grade"
        style={{ position: 'absolute', inset: 0, pointerEvents: 'none' }}
      >
        <div
          style={{
            position: 'absolute',
            inset: 0,
            background:
              'linear-gradient(180deg, rgba(0,40,50,0.35) 0%, rgba(0,0,0,0) 40%, rgba(0,0,0,0.5) 100%)',
            mixBlendMode: 'soft-light',
          }}
        />
        <div
          style={{
            position: 'absolute',
            inset: 0,
            background: 'rgba(255,80,20,0.08)',
            mixBlendMode: 'overlay',
          }}
        />
      </div>

      {/* LAYER 4: Global neutral mid-gray 1:1 repeating grain tile */}
      <div
        ref={baseGrainRef}
        className="grain"
        style={{
          position: 'absolute',
          inset: 0,
          backgroundRepeat: 'repeat',
          backgroundSize: '256px 256px',
          opacity: SETTINGS.globalGrainOpacity,
          mixBlendMode: 'overlay',
          pointerEvents: 'none',
        }}
      />

      {/* LAYER 4b: 3 Pixel-Aligned Focus/Unblur Pockets + Sibling Accent Rim Sheens */}
      {Array.from({ length: SETTINGS.pocketCount }, (_, idx) => (
        <React.Fragment key={`pocket-pair-${idx}`}>
          {/* Sibling Accent Rim Sheen positioned at same (--px, --py), unmasked */}
          <div
            ref={(el) => {
              pocketRimRefs.current[idx] = el;
            }}
            style={{
              position: 'absolute',
              inset: 0,
              pointerEvents: 'none',
              ['--px' as any]: '50%',
              ['--py' as any]: '45%',
              background:
                'radial-gradient(circle at var(--px) var(--py), var(--accent) 0%, transparent 36%)',
              mixBlendMode: 'screen',
              opacity: 0,
              willChange: 'opacity',
            }}
          />

          {/* Fullscreen Pixel-Aligned Focus/Unblur Window */}
          <div
            ref={(el) => {
              pocketRefs.current[idx] = el;
            }}
            style={{
              position: 'absolute',
              inset: 0,
              overflow: 'hidden',
              pointerEvents: 'none',
              opacity: 0,
              willChange: 'opacity',
              ['--px' as any]: '50%',
              ['--py' as any]: '45%',
              maskImage:
                'radial-gradient(circle at var(--px) var(--py), rgba(0,0,0,1) 0%, rgba(0,0,0,0.65) 16%, rgba(0,0,0,0) 34%)',
              WebkitMaskImage:
                'radial-gradient(circle at var(--px) var(--py), rgba(0,0,0,1) 0%, rgba(0,0,0,0.65) 16%, rgba(0,0,0,0) 34%)',
              maskSize: '100% 100%',
              WebkitMaskSize: '100% 100%',
              maskPosition: 'center',
              WebkitMaskPosition: 'center',
              maskRepeat: 'no-repeat',
              WebkitMaskRepeat: 'no-repeat',
            }}
          >
            {/* 1. Sharp full-screen artwork sharing exact same transform & 38% anchor as .art-base */}
            <div
              ref={(el) => {
                pocketArtRefs.current[idx] = el;
              }}
              style={{
                position: 'absolute',
                inset: 0,
                backgroundSize: 'cover',
                backgroundRepeat: 'no-repeat',
                backgroundPosition: 'center 38%',
                filter: 'blur(0px) contrast(1.18) saturate(1.25) brightness(0.95)',
                willChange: 'transform',
              }}
            />
            {/* 2. 120%-sized neutral mid-gray repeating grain jumping by ~90ms transform */}
            <div
              ref={(el) => {
                pocketGrainRefs.current[idx] = el;
              }}
              style={{
                position: 'absolute',
                top: '-10%',
                left: '-10%',
                width: '120%',
                height: '120%',
                backgroundRepeat: 'repeat',
                backgroundSize: '256px 256px',
                mixBlendMode: 'overlay',
                opacity: SETTINGS.pocketGrainOpacity,
                willChange: 'transform',
              }}
            />
            {/* 3. Diagonal specular highlight sweep strictly inside focus mask */}
            <div
              ref={(el) => {
                pocketSweepRefs.current[idx] = el;
              }}
              style={{
                position: 'absolute',
                top: '-40%',
                left: '-40%',
                width: '180%',
                height: '180%',
                background:
                  'linear-gradient(125deg, transparent 25%, rgba(255,255,255,0.22) 50%, transparent 75%)',
                mixBlendMode: 'screen',
                willChange: 'transform',
              }}
            />
          </div>
        </React.Fragment>
      ))}

      {/* LAYER 4c: Pre-Blurred Liquid Light-Leak Sweep */}
      <div
        ref={lightLeakRef}
        style={{
          position: 'absolute',
          inset: '-10%',
          mixBlendMode: 'screen',
          background:
            'linear-gradient(118deg, transparent 10%, rgba(255,255,255,0.04) 26%, var(--accent) 44%, rgba(255,238,218,0.52) 50%, var(--accent) 56%, rgba(255,255,255,0.04) 74%, transparent 90%)',
          opacity: 0,
          willChange: 'transform, opacity',
          pointerEvents: 'none',
        }}
      />

      {/* LAYER 5: .dust */}
      <canvas
        ref={dustCanvasRef}
        className="dust"
        style={{
          position: 'absolute',
          inset: 0,
          width: '100%',
          height: '100%',
          mixBlendMode: 'screen',
          pointerEvents: 'none',
        }}
      />

      {/* LAYER 6: .vignette */}
      <div
        className="vignette"
        style={{
          position: 'absolute',
          inset: 0,
          background: `linear-gradient(0deg, rgba(0,0,0,0.7) 0%, rgba(0,0,0,0) 35%), radial-gradient(ellipse at 50% 40%, rgba(0,0,0,0) 35%, rgba(0,0,0,${SETTINGS.vignetteStrength}) 100%)`,
          pointerEvents: 'none',
        }}
      />
    </div>
  );
};
