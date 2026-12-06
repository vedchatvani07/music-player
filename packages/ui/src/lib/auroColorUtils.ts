interface Rgb {
  r: number;
  g: number;
  b: number;
}

interface Hsl {
  h: number;
  s: number;
  l: number;
}

function normalizeHex(hex: string | undefined, fallback = '#FFFFFF'): string {
  const raw = (hex || '').trim();
  const match3 = /^#?([0-9a-fA-F]{3})$/.exec(raw);
  if (match3) {
    const [r, g, b] = match3[1].split('');
    return `#${r}${r}${g}${g}${b}${b}`.toUpperCase();
  }
  const match6 = /^#?([0-9a-fA-F]{6})$/.exec(raw);
  if (match6) {
    return `#${match6[1].toUpperCase()}`;
  }
  return fallback;
}

function hexToRgb(hex: string): Rgb {
  const clean = normalizeHex(hex).slice(1);
  return {
    r: parseInt(clean.slice(0, 2), 16),
    g: parseInt(clean.slice(2, 4), 16),
    b: parseInt(clean.slice(4, 6), 16),
  };
}

function rgbToHex(r: number, g: number, b: number): string {
  const clampByte = (v: number) => Math.max(0, Math.min(255, Math.round(v)));
  return (
    '#' +
    [clampByte(r), clampByte(g), clampByte(b)]
      .map((v) => v.toString(16).padStart(2, '0'))
      .join('')
      .toUpperCase()
  );
}

function rgbToHsl({ r, g, b }: Rgb): Hsl {
  const rn = r / 255;
  const gn = g / 255;
  const bn = b / 255;
  const max = Math.max(rn, gn, bn);
  const min = Math.min(rn, gn, bn);
  const l = (max + min) / 2;

  if (max === min) {
    return { h: 0, s: 0, l };
  }

  const d = max - min;
  const s = l > 0.5 ? d / (2 - max - min) : d / (max + min);

  let h = 0;
  switch (max) {
    case rn:
      h = (gn - bn) / d + (gn < bn ? 6 : 0);
      break;
    case gn:
      h = (bn - rn) / d + 2;
      break;
    default:
      h = (rn - gn) / d + 4;
      break;
  }

  return { h: (h / 6) * 360, s, l };
}

function hslToRgb({ h, s, l }: Hsl): Rgb {
  const hue = (((h % 360) + 360) % 360) / 360;
  const sat = Math.max(0, Math.min(1, s));
  const lig = Math.max(0, Math.min(1, l));

  if (sat === 0) {
    const val = lig * 255;
    return { r: val, g: val, b: val };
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

  const q = lig < 0.5 ? lig * (1 + sat) : lig + sat - lig * sat;
  const p = 2 * lig - q;

  return {
    r: hue2rgb(p, q, hue + 1 / 3) * 255,
    g: hue2rgb(p, q, hue) * 255,
    b: hue2rgb(p, q, hue - 1 / 3) * 255,
  };
}

/**
 * Pure runtime AURØ color-pairing resolver.
 * Never alters user custom colors or persisted store state; when an album cover yields
 * near-identical single-tone colors or near-grayscale tones, synthesizes a harmonious
 * contrasting secondary accent so gradients and edge waves stay vibrant.
 */
export function resolveDistinctAuroColors(
  color1Hex: string,
  color2Hex: string,
  isCustomColors: boolean
): [string, string] {
  const c1 = normalizeHex(color1Hex, '#FFFFFF');
  const c2 = normalizeHex(color2Hex, '#A8B3C5');

  if (isCustomColors) {
    return [c1, c2];
  }

  const hsl1 = rgbToHsl(hexToRgb(c1));
  const hsl2 = rgbToHsl(hexToRgb(c2));

  // Monochrome / grayscale cover guard -> crisp white + silver-slate pair
  if (hsl1.s < 0.12 && hsl2.s < 0.12) {
    return ['#FFFFFF', '#A8B3C5'];
  }

  const hueDiffRaw = Math.abs(hsl1.h - hsl2.h);
  const hueDiff = Math.min(hueDiffRaw, 360 - hueDiffRaw);
  const lightnessDiff = Math.abs(hsl1.l - hsl2.l);

  if (hueDiff < 22 && lightnessDiff < 0.18) {
    const shiftedHue = (hsl1.h + 44) % 360;
    const pairedSat = Math.max(0.74, Math.min(0.95, hsl1.s + 0.08));
    const pairedLight = Math.max(0.48, Math.min(0.68, hsl1.l < 0.48 ? hsl1.l + 0.16 : hsl1.l - 0.04));
    const rgb2 = hslToRgb({ h: shiftedHue, s: pairedSat, l: pairedLight });
    return [c1, rgbToHex(rgb2.r, rgb2.g, rgb2.b)];
  }

  return [c1, c2];
}
