import { ThemePalette } from '../store/useUIStore';

export interface PaletteDef {
  id: ThemePalette;
  name: string;
  tagline: string;
  accent: string;
  glow: string;
  isMatte?: boolean;
  isChameleon?: boolean;
}

export type ThemePaletteConfig = PaletteDef;

export const THEME_PALETTES: Record<ThemePalette, PaletteDef> = {
  amber: {
    id: 'amber',
    name: 'Amber Solstice',
    tagline: 'Warm Molten Gold & Deep Obsidian',
    accent: '#f59e0b',
    glow: 'rgba(245, 158, 11, 0.55)',
  },
  cyberpunk: {
    id: 'cyberpunk',
    name: 'Cyberpunk Neon',
    tagline: 'Electric Cyan & High-Voltage Magenta',
    accent: '#06b6d4',
    glow: 'rgba(6, 182, 212, 0.55)',
  },
  tokyo: {
    id: 'tokyo',
    name: 'Tokyo Night',
    tagline: 'Midnight Navy & Glowing Lavender',
    accent: '#a78bfa',
    glow: 'rgba(167, 139, 250, 0.5)',
  },
  nordic: {
    id: 'nordic',
    name: 'Nordic Frost',
    tagline: 'Arctic Ice Cyan & Polar Blue',
    accent: '#38bdf8',
    glow: 'rgba(56, 189, 248, 0.5)',
  },
  emerald: {
    id: 'emerald',
    name: 'Emerald Grove',
    tagline: 'Mystic Jade & Deep Forest Mist',
    accent: '#10b981',
    glow: 'rgba(16, 185, 129, 0.5)',
  },
  oled: {
    id: 'oled',
    name: 'OLED True Black',
    tagline: 'Monochrome Chrome & Zero Backlight',
    accent: '#e5e7eb',
    glow: 'rgba(229, 231, 235, 0.35)',
  },
  chameleon: {
    id: 'chameleon',
    name: 'Album Chameleon',
    tagline: 'Dynamic Song-Reactive Palette',
    accent: '#38bdf8',
    glow: 'rgba(56, 189, 248, 0.5)',
    isChameleon: true,
  },
  minimal: {
    id: 'minimal',
    name: 'Minimalist Clean',
    tagline: 'Zero Glow & Flat Aesthetics',
    accent: '#f4f4f5',
    glow: 'rgba(0, 0, 0, 0)',
    isMatte: true,
  }
};

export function colorToRgba(color: string, alpha: number, fallback?: string): string {
  const defaultFallback = fallback || `rgba(255, 255, 255, ${alpha})`;
  if (!color) return defaultFallback;
  if (color.startsWith('rgba(')) {
    return color.replace(/rgba\(([^,]+),([^,]+),([^,]+),[^)]+\)/, `rgba($1,$2,$3, ${alpha})`);
  }
  if (color.startsWith('rgb(')) {
    return color.replace('rgb(', 'rgba(').replace(')', `, ${alpha})`);
  }
  if (color.startsWith('#')) {
    let hex = color.slice(1);
    if (hex.length === 3) {
      hex = hex.split('').map(c => c + c).join('');
    }
    const num = parseInt(hex, 16);
    if (isNaN(num)) return defaultFallback;
    const r = (num >> 16) & 255;
    const g = (num >> 8) & 255;
    const b = num & 255;
    return `rgba(${r}, ${g}, ${b}, ${alpha})`;
  }
  return color;
}
