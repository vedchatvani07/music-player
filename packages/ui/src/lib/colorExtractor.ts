/**
 * Unified smart album-cover color extractor for AURØ Edge Glow, Now Playing,
 * Lyrics backdrop, Progress Bars, and UI theme highlights.
 *
 * Design guarantees:
 * 1. Dark saturated tones (e.g. deep crimson on dark sleeves) are preserved,
 *    even when chromatic accents occupy only 4–10% of the cover area.
 * 2. True grayscale / B&W covers (>85% low-saturation without a cohesive
 *    chromatic cluster) return crisp Pure White + Silver (#FFFFFF / #CBD5E1)
 *    instead of cyan, purple, or pink fallbacks.
 * 3. Uses a Tauri HTTP fetch blob fallback when third-party cover hosts lack CORS
 *    headers so color extraction never silently drops to stale fallbacks.
 */

export const NEUTRAL_FALLBACK_COLORS: [string, string] = ['#FFFFFF', '#CBD5E1'];

function clampByte(v: number): number {
  return Math.max(0, Math.min(255, Math.round(v)));
}

function rgbToHex(r: number, g: number, b: number): string {
  return `#${clampByte(r).toString(16).padStart(2, '0')}${clampByte(g).toString(16).padStart(2, '0')}${clampByte(b).toString(16).padStart(2, '0')}`.toUpperCase();
}

function rgbToHsl(r: number, g: number, b: number): { h: number; s: number; l: number } {
  const rN = r / 255;
  const gN = g / 255;
  const bN = b / 255;
  const max = Math.max(rN, gN, bN);
  const min = Math.min(rN, gN, bN);
  const l = (max + min) / 2;
  if (max === min) return { h: 0, s: 0, l };

  const d = max - min;
  const s = l > 0.5 ? d / (2 - max - min) : d / (max + min);
  let h = 0;
  if (max === rN) {
    h = ((gN - bN) / d + (gN < bN ? 6 : 0)) / 6;
  } else if (max === gN) {
    h = ((bN - rN) / d + 2) / 6;
  } else {
    h = ((rN - gN) / d + 4) / 6;
  }
  return { h: h * 360, s, l };
}

function hslToHex(h: number, s: number, l: number): string {
  const safeH = (((h % 360) + 360) % 360) / 360;
  const safeS = Math.max(0, Math.min(1, s));
  const safeL = Math.max(0, Math.min(1, l));

  if (safeS === 0) {
    const v = Math.round(safeL * 255);
    return rgbToHex(v, v, v);
  }

  const hue2rgb = (p: number, q: number, t: number) => {
    let tt = t;
    if (tt < 0) tt += 1;
    if (tt > 1) tt -= 1;
    if (tt < 1 / 6) return p + (q - p) * 6 * tt;
    if (tt < 1 / 2) return q;
    if (tt < 2 / 3) return p + (q - p) * (2 / 3 - tt) * 6;
    return p;
  };

  const q = safeL < 0.5 ? safeL * (1 + safeS) : safeL + safeS - safeL * safeS;
  const p = 2 * safeL - q;
  return rgbToHex(
    hue2rgb(p, q, safeH + 1 / 3) * 255,
    hue2rgb(p, q, safeH) * 255,
    hue2rgb(p, q, safeH - 1 / 3) * 255
  );
}

/**
 * Ensures extracted chromatic accents stay visible and richly legible on dark OLED surfaces
 * without shifting hue or turning dark reds/blues into teal/white.
 */
function normalizeChromaticHex(r: number, g: number, b: number): string {
  const { h, s, l } = rgbToHsl(r, g, b);
  const boostedS = Math.max(s, 0.72);
  const normalizedL = Math.max(0.38, Math.min(0.64, l < 0.34 ? 0.42 + l * 0.25 : l));
  return hslToHex(h, boostedS, normalizedL);
}

function deriveHarmoniousCompanion(primaryHex: string): string {
  const clean = primaryHex.replace('#', '');
  const r = parseInt(clean.slice(0, 2), 16) || 255;
  const g = parseInt(clean.slice(2, 4), 16) || 255;
  const b = parseInt(clean.slice(4, 6), 16) || 255;
  const { h, s, l } = rgbToHsl(r, g, b);
  if (s < 0.15) return '#CBD5E1';
  // Subtle luminous analogous lift (+12 deg, higher lightness) so monotone red/blue stays true to artwork
  return hslToHex(h + 12, Math.min(1, s * 1.05), Math.min(0.72, l + 0.14));
}

export function extractColorsFromImageData(imgData: Uint8ClampedArray): [string, string] {
  const NUM_BINS = 18; // 20 deg per hue bucket
  interface ColorBin {
    count: number;
    weightedSum: number;
    totalR: number;
    totalG: number;
    totalB: number;
    maxChroma: number;
  }

  const bins: ColorBin[] = Array.from({ length: NUM_BINS }, () => ({
    count: 0,
    weightedSum: 0,
    totalR: 0,
    totalG: 0,
    totalB: 0,
    maxChroma: 0,
  }));

  let validPixels = 0;
  let grayscalePixels = 0;
  let chromaticPixels = 0;

  for (let i = 0; i < imgData.length; i += 4) {
    const r = imgData[i];
    const g = imgData[i + 1];
    const b = imgData[i + 2];
    const a = imgData[i + 3];
    if (a < 128) continue;

    validPixels++;

    const rN = r / 255;
    const gN = g / 255;
    const bN = b / 255;
    const max = Math.max(rN, gN, bN);
    const min = Math.min(rN, gN, bN);
    const d = max - min;
    const hsvSat = max > 0 ? d / max : 0;

    // Neutral grayscale/monochrome classification (includes dark crushed blacks & bright whites)
    if (d < 0.085 || hsvSat < 0.22 || max < 0.055) {
      grayscalePixels++;
      continue;
    }

    chromaticPixels++;

    let h = 0;
    if (max === rN) {
      h = ((gN - bN) / d + (gN < bN ? 6 : 0)) / 6;
    } else if (max === gN) {
      h = ((bN - rN) / d + 2) / 6;
    } else {
      h = ((rN - gN) / d + 4) / 6;
    }

    const binIdx = Math.min(NUM_BINS - 1, Math.floor(h * NUM_BINS));
    const bin = bins[binIdx];
    const pixelWeight = (0.5 + d * 2.2) * (0.6 + hsvSat * 1.6);
    bin.count++;
    bin.weightedSum += pixelWeight;
    bin.totalR += r;
    bin.totalG += g;
    bin.totalB += b;
    if (d > bin.maxChroma) bin.maxChroma = d;
  }

  if (validPixels === 0) return NEUTRAL_FALLBACK_COLORS;

  // Group adjacent bins into smooth 3-bin clusters (~60 deg window) to measure real chromatic mass
  const minClusterCount = Math.max(8, Math.round(validPixels * 0.022));
  const scoredBins = bins
    .map((b, idx) => {
      const prev = bins[(idx - 1 + NUM_BINS) % NUM_BINS];
      const next = bins[(idx + 1) % NUM_BINS];
      const clusterCount = b.count + prev.count * 0.5 + next.count * 0.5;
      const clusterScore = b.weightedSum + prev.weightedSum * 0.45 + next.weightedSum * 0.45;
      return { ...b, idx, clusterCount, score: clusterScore };
    })
    .filter((b) => b.count >= 4 && b.clusterCount >= minClusterCount)
    .sort((a, b) => b.score - a.score);

  const grayscaleRatio = grayscalePixels / validPixels;
  const chromaticRatio = chromaticPixels / validPixels;

  // True B&W / Monochrome check: >85% neutral grayscale and no real cohesive chromatic accent cluster
  if (scoredBins.length === 0 || (grayscaleRatio >= 0.85 && chromaticRatio < 0.035 && scoredBins[0].clusterCount < validPixels * 0.03)) {
    return NEUTRAL_FALLBACK_COLORS;
  }

  const primary = scoredBins[0];
  const color1 = normalizeChromaticHex(
    primary.totalR / primary.count,
    primary.totalG / primary.count,
    primary.totalB / primary.count
  );

  // Secondary distinct cluster (>= ~50 deg away and meaningful presence, never random compression noise)
  const minSecondaryCount = Math.max(minClusterCount, Math.round(primary.count * 0.22));
  const secondary = scoredBins.find((b) => {
    const diff = Math.abs(b.idx - primary.idx);
    const circularDiff = Math.min(diff, NUM_BINS - diff);
    return circularDiff >= 3 && b.count >= minSecondaryCount;
  });

  const color2 = secondary
    ? normalizeChromaticHex(
        secondary.totalR / secondary.count,
        secondary.totalG / secondary.count,
        secondary.totalB / secondary.count
      )
    : deriveHarmoniousCompanion(color1);

  return [color1, color2];
}

function sampleLoadedImage(img: HTMLImageElement): [string, string] | null {
  try {
    const canvas = document.createElement('canvas');
    const SIZE = 64;
    canvas.width = SIZE;
    canvas.height = SIZE;
    const ctx = canvas.getContext('2d', { willReadFrequently: true });
    if (!ctx) return null;

    ctx.drawImage(img, 0, 0, SIZE, SIZE);
    const imgData = ctx.getImageData(0, 0, SIZE, SIZE).data;
    return extractColorsFromImageData(imgData);
  } catch {
    return null;
  }
}

async function fetchImageViaTauri(imageUrl: string): Promise<[string, string] | null> {
  if (typeof window === 'undefined' || !(window as any).__TAURI_INTERNALS__) return null;
  try {
    const { fetch: tauriFetch } = await import('@tauri-apps/plugin-http');
    const res = await tauriFetch(imageUrl, { method: 'GET' });
    if (!res.ok) return null;
    const blob = await res.blob();
    const objectUrl = URL.createObjectURL(blob);

    try {
      return await new Promise<[string, string] | null>((resolve) => {
        const img = new Image();
        const timer = setTimeout(() => resolve(null), 2500);
        img.onload = () => {
          clearTimeout(timer);
          resolve(sampleLoadedImage(img));
        };
        img.onerror = () => {
          clearTimeout(timer);
          resolve(null);
        };
        img.src = objectUrl;
      });
    } finally {
      URL.revokeObjectURL(objectUrl);
    }
  } catch {
    return null;
  }
}

const colorCache = new Map<string, Promise<[string, string]>>();

/**
 * Extracts a unified 2-color palette from any album art URL with memoization
 * and automatic Tauri CORS-bypass fallback.
 */
export function extractAlbumColors(imageUrl?: string | null): Promise<[string, string]> {
  if (!imageUrl) return Promise.resolve(NEUTRAL_FALLBACK_COLORS);

  const cached = colorCache.get(imageUrl);
  if (cached) return cached;

  let cacheable = true;
  const task = new Promise<[string, string]>((resolve) => {
    const img = new Image();
    img.crossOrigin = 'anonymous';
    let settled = false;

    const finish = (colors: [string, string], fromSuccess: boolean) => {
      if (settled) return;
      settled = true;
      if (!fromSuccess) {
        cacheable = false;
        colorCache.delete(imageUrl);
      }
      resolve(colors);
    };

    const timer = setTimeout(() => {
      fetchImageViaTauri(imageUrl).then((tauriColors) => {
        finish(tauriColors || NEUTRAL_FALLBACK_COLORS, Boolean(tauriColors));
      });
    }, 2500);

    img.onload = () => {
      clearTimeout(timer);
      const sampled = sampleLoadedImage(img);
      if (sampled) {
        finish(sampled, true);
      } else {
        // Canvas tainted by CORS: retry through Tauri HTTP blob
        fetchImageViaTauri(imageUrl).then((tauriColors) => {
          finish(tauriColors || NEUTRAL_FALLBACK_COLORS, Boolean(tauriColors));
        });
      }
    };

    img.onerror = () => {
      clearTimeout(timer);
      fetchImageViaTauri(imageUrl).then((tauriColors) => {
        finish(tauriColors || NEUTRAL_FALLBACK_COLORS, Boolean(tauriColors));
      });
    };

    img.src = imageUrl;
  });

  if (cacheable) {
    if (colorCache.size > 150) {
      const firstKey = colorCache.keys().next().value;
      if (firstKey) colorCache.delete(firstKey);
    }
    colorCache.set(imageUrl, task);
  }
  return task;
}
