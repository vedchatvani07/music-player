import React from 'react';
import { LyricStyleId, LyricStyleProps } from '../types';
import { ShipStyle } from './ShipStyle';
import { VisualStyle } from './VisualStyle';
import { CodestyleStyle } from './CodestyleStyle';
import { BranchesStyle } from './BranchesStyle';
import { WebStyle } from './WebStyle';
import { ConstellationStyle } from './ConstellationStyle';
import { NativeDesignStyle } from './NativeDesignStyle';
import { SplitFlapStyle } from './SplitFlapStyle';
import { RedactedStyle } from './RedactedStyle';
import { LiquidMorphStyle } from './LiquidMorphStyle';
import { GlassLensStyle } from './GlassLensStyle';
import { GravityDropStyle } from './GravityDropStyle';
import { StarlightStyle } from './StarlightStyle';
import { InkWaterStyle } from './InkWaterStyle';
import { HyperSpaceStyle } from './HyperSpaceStyle';

export interface LyricStyleDefinition {
  id: LyricStyleId;
  name: string;
  description: string;
  component: React.FC<LyricStyleProps>;
  showIcons?: boolean;
  previewBg: string;
  previewRender: () => React.ReactNode;
}

export const LYRIC_STYLES: LyricStyleDefinition[] = [
  {
    id: 'ship',
    name: 'Ship',
    description: '3D column stage with oceanic tilt and emphatic badge cut-outs',
    component: ShipStyle,
    previewBg: 'radial-gradient(circle at 35% 30%, #1b4d7c 0%, #0d2847 60%, #081a2e 100%)',
    previewRender: () => (
      <div className="flex flex-col items-center justify-center text-[10px] leading-tight text-white/70 select-none">
        <span className="text-white/40 text-[8px]">clock</span>
        <span className="text-white/50 text-[8px]">in</span>
        <span className="text-white/60 text-[9px]">the</span>
        <span className="px-1.5 py-0.5 rounded-[2px] bg-white text-zinc-950 font-bold text-[10px] my-0.5 shadow-sm">
          city
        </span>
        <span className="text-white/70 text-[9px]">slows</span>
        <span className="text-white/50 text-[8px]">down</span>
      </div>
    ),
  },
  {
    id: 'visual',
    name: 'Visual',
    description: 'Inline vector iconography with vibrant editorial word cascade',
    component: VisualStyle,
    previewBg: 'radial-gradient(circle at 45% 40%, #13705d 0%, #0a493c 60%, #062b23 100%)',
    previewRender: () => (
      <div className="flex flex-col items-start gap-0.5 text-white/80 text-[10px] select-none pl-2">
        <div className="flex items-center gap-1">
          <span className="text-[10px] text-emerald-300">▦</span>
          <span>water,</span>
        </div>
        <div className="flex items-center gap-1">
          <span className="text-[10px] text-amber-400">*</span>
          <span>fire</span>
        </div>
        <span className="text-white/60 text-[9px] pl-3">in</span>
        <span className="text-white font-semibold text-[11px] pl-3">the</span>
      </div>
    ),
  },
  {
    id: 'codestyle',
    name: 'Codestyle',
    description: 'Monospace hacker terminal with typing caret and blurred depth history',
    component: CodestyleStyle,
    showIcons: false,
    previewBg: 'radial-gradient(circle at 40% 40%, #212c40 0%, #151d2c 60%, #0c111a 100%)',
    previewRender: () => (
      <div className="flex flex-col items-start font-mono text-[9px] text-white/60 select-none pl-2">
        <span className="text-white/30 blur-[0.6px]">&gt; on the road</span>
        <span className="text-white/50 blur-[0.3px]">&gt; till the [road]</span>
        <div className="flex items-center text-white font-medium text-[10px] mt-0.5">
          <span>run</span>
          <span className="w-1.5 h-3 bg-[#FF2A1F] ml-0.5 animate-pulse shadow-[0_0_6px_#FF2A1F]" />
        </div>
      </div>
    ),
  },
  {
    id: 'codestyle_visual',
    name: 'Codestyle Visual',
    description: 'Monospace syntax highlighted code accompanied by floating glyphs',
    component: CodestyleStyle,
    showIcons: true,
    previewBg: 'radial-gradient(circle at 50% 50%, #521f5f 0%, #34123d 60%, #1c0821 100%)',
    previewRender: () => (
      <div className="flex flex-col items-start font-mono text-[9px] text-white/60 select-none pl-2">
        <span className="text-white/40 blur-[0.4px]">&gt; till the</span>
        <div className="flex items-center gap-1 text-white text-[10px] mt-0.5">
          <span className="text-fuchsia-400 text-[10px]">✦</span>
          <span className="text-cyan-300">//</span>
          <span>morning</span>
          <span className="w-1.5 h-3 bg-[#FF2A1F] ml-0.5 animate-pulse shadow-[0_0_6px_#FF2A1F]" />
        </div>
      </div>
    ),
  },
  {
    id: 'branches',
    name: 'Branches',
    description: 'Organic horizontal bezier vine sprouting lyrical nodes and twigs',
    component: BranchesStyle,
    previewBg: 'radial-gradient(circle at 50% 50%, #155842 0%, #0e3d2d 60%, #08251b 100%)',
    previewRender: () => (
      <div className="relative w-full h-full flex items-center justify-center">
        <svg className="w-4/5 h-10" viewBox="0 0 100 30" fill="none">
          <path d="M 10 15 Q 30 13 50 15 T 90 15" stroke="rgba(255,255,255,0.4)" strokeWidth="1" />
          <path d="M 30 14 L 38 7" stroke="rgba(255,255,255,0.6)" strokeWidth="0.8" />
          <circle cx="38" cy="7" r="1.5" fill="#FFFFFF" />
          <path d="M 50 15 L 58 23" stroke="rgba(255,255,255,0.9)" strokeWidth="1" />
          <circle cx="58" cy="23" r="2" fill="#FFFFFF" />
          <path d="M 70 15 L 76 8" stroke="rgba(255,255,255,0.4)" strokeWidth="0.8" />
          <circle cx="76" cy="8" r="1.2" fill="rgba(255,255,255,0.5)" />
        </svg>
      </div>
    ),
  },
  {
    id: 'web',
    name: 'Web',
    description: 'Stylized geometric spider spinning scalloped radial silk threads',
    component: WebStyle,
    previewBg: 'radial-gradient(circle at 50% 50%, #5f2b12 0%, #401d0c 60%, #261107 100%)',
    previewRender: () => (
      <div className="relative w-full h-full flex items-center justify-center">
        <svg className="w-14 h-14" viewBox="0 0 60 60" fill="none">
          {/* Radial Spokes */}
          <line x1="30" y1="30" x2="10" y2="10" stroke="rgba(255,255,255,0.3)" strokeWidth="0.8" />
          <line x1="30" y1="30" x2="50" y2="10" stroke="rgba(255,255,255,0.3)" strokeWidth="0.8" />
          <line x1="30" y1="30" x2="10" y2="50" stroke="rgba(255,255,255,0.3)" strokeWidth="0.8" />
          <line x1="30" y1="30" x2="50" y2="50" stroke="rgba(255,255,255,0.3)" strokeWidth="0.8" />
          {/* Silk arcs */}
          <path d="M 18 18 Q 30 22 42 18" stroke="rgba(255,255,255,0.35)" strokeWidth="0.8" fill="none" />
          <path d="M 12 30 Q 30 36 48 30" stroke="rgba(255,255,255,0.45)" strokeWidth="0.8" fill="none" />
          {/* Spider center */}
          <ellipse cx="30" cy="30" rx="3" ry="4" fill="#FFFFFF" />
          <circle cx="30" cy="24" r="1.8" fill="#FFFFFF" />
        </svg>
      </div>
    ),
  },
  {
    id: 'constellation',
    name: 'Constellation',
    description: 'Procedural astronomical star chart with radiant diamond sparkles',
    component: ConstellationStyle,
    previewBg: 'radial-gradient(circle at 50% 50%, #242661 0%, #15173c 60%, #0d0e26 100%)',
    previewRender: () => (
      <div className="relative w-full h-full flex items-center justify-center">
        <svg className="w-14 h-14" viewBox="0 0 60 60" fill="none">
          <line x1="16" y1="40" x2="32" y2="24" stroke="rgba(255,255,255,0.5)" strokeWidth="0.8" />
          <line x1="32" y1="24" x2="48" y2="34" stroke="rgba(255,255,255,0.3)" strokeWidth="0.8" />
          <circle cx="16" cy="40" r="1.5" fill="rgba(255,255,255,0.6)" />
          {/* Diamond sparkle at (32, 24) */}
          <path d="M 32 18 L 34 24 L 40 24 L 35 27 L 37 33 L 32 29 L 27 33 L 29 27 L 24 24 L 30 24 Z" fill="#FFFFFF" />
          <circle cx="48" cy="34" r="1.5" fill="rgba(255,255,255,0.4)" />
        </svg>
      </div>
    ),
  },
  {
    id: 'native',
    name: 'Native Design',
    description: 'iOS lock-screen clock with frosted glass and iMessage lyric bubbles',
    component: NativeDesignStyle,
    previewBg: 'radial-gradient(circle at 50% 35%, #163a66 0%, #09182c 65%, #05080f 100%)',
    previewRender: () => (
      <div className="flex flex-col gap-1 w-full px-3 justify-center select-none">
        <span className="text-[8px] font-semibold text-white/70 text-center tabular-nums">09:41</span>
        <div className="self-start px-2 py-0.5 rounded-full bg-white/15 text-[7px] text-white/85">
          Good night
        </div>
        <div className="self-end px-2 py-0.5 rounded-full bg-[#0A84FF] text-[7px] text-white font-medium">
          See you soon
        </div>
      </div>
    ),
  },
  {
    id: 'split_flap',
    name: 'Split-Flap',
    description: 'Mechanical split character tiles flipping to the rhythm of the track',
    component: SplitFlapStyle,
    previewBg: 'radial-gradient(circle at 45% 40%, #4a3519 0%, #24190c 60%, #120c06 100%)',
    previewRender: () => (
      <div className="flex items-center justify-center gap-0.5 select-none font-mono">
        {['M', 'E', 'L', 'Ø'].map((ch, idx) => (
          <div
            key={idx}
            className="relative w-4 h-5 rounded-[3px] bg-[#161410] border border-amber-300/25 flex items-center justify-center text-[9px] font-bold text-amber-50 shadow-sm"
          >
            {ch}
            <span className="absolute inset-x-0 top-1/2 h-[1px] bg-black/80" />
          </div>
        ))}
      </div>
    ),
  },
  {
    id: 'redacted',
    name: 'Redacted',
    description: 'Crisp redacted lines revealing each sung word cleanly as it plays',
    component: RedactedStyle,
    previewBg: 'radial-gradient(circle at 45% 40%, #5c1824 0%, #330d15 60%, #170609 100%)',
    previewRender: () => (
      <div className="flex flex-col items-start gap-1 font-mono text-[8px] px-2 select-none w-full">
        <span className="text-rose-100/90">SHADOWED</span>
        <div className="flex items-center gap-1">
          <span className="text-white font-semibold">NOW</span>
          <span className="w-10 h-2.5 bg-black/75 border border-rose-200/25 inline-block rounded-[2px]" />
        </div>
      </div>
    ),
  },
  {
    id: 'liquid_morph',
    name: 'Liquid Morph',
    description: 'Glossy liquid chrome text melting smoothly across every lyric transition',
    component: LiquidMorphStyle,
    previewBg: 'radial-gradient(circle at 50% 45%, #333947 0%, #161922 60%, #050507 100%)',
    previewRender: () => (
      <div className="flex flex-col items-center justify-center select-none">
        <span
          className="font-extrabold text-[13px] tracking-tight bg-gradient-to-b from-white via-slate-200 to-slate-400 bg-clip-text text-transparent"
          style={{ filter: 'drop-shadow(0 0 8px rgba(255,255,255,0.28))' }}
        >
          liquid
        </span>
        <span className="w-8 h-[2px] rounded-full bg-gradient-to-r from-transparent via-slate-300/70 to-transparent mt-0.5" />
      </div>
    ),
  },
  {
    id: 'glass_lens',
    name: 'Glass Lens',
    description: 'Smooth magnifying glass pill gliding across each sung word',
    component: GlassLensStyle,
    previewBg: 'radial-gradient(circle at 45% 40%, #1e3b70 0%, #112247 60%, #070e21 100%)',
    previewRender: () => (
      <div className="flex items-center justify-center gap-1.5 text-[9px] font-semibold select-none">
        <span className="text-blue-100/40">see</span>
        <span
          className="px-1.5 py-0.5 rounded-md border border-white/30 bg-white/15 text-white scale-110 shadow-sm"
          style={{ textShadow: '-0.6px 0 rgba(255,60,90,0.5), 0.6px 0 rgba(60,210,255,0.5)' }}
        >
          clear
        </span>
        <span className="text-blue-100/40">now</span>
      </div>
    ),
  },
  {
    id: 'gravity_drop',
    name: 'Gravity Drop',
    description: 'Weighted words dropping onto the floor with realistic bounce and fall',
    component: GravityDropStyle,
    previewBg: 'radial-gradient(circle at 50% 45%, #2b325c 0%, #181c36 60%, #0b0d1a 100%)',
    previewRender: () => (
      <div className="flex flex-col items-center justify-center select-none">
        <div className="flex items-baseline gap-1 font-bold text-[10px] text-white">
          <span className="-rotate-3">heavy</span>
          <span className="translate-y-0.5 rotate-2 text-indigo-100/90">drop</span>
        </div>
        <span className="w-12 h-[1.5px] bg-indigo-300/60 shadow-[0_0_8px_rgba(129,140,248,0.65)] mt-1" />
      </div>
    ),
  },
  {
    id: 'starlight',
    name: 'Starlight',
    description: 'Luminous drifting stars swarming together to spell each lyric line',
    component: StarlightStyle,
    previewBg: 'radial-gradient(circle at 45% 40%, #2b246b 0%, #161442 60%, #08071f 100%)',
    previewRender: () => (
      <div className="relative w-full h-full flex items-center justify-center select-none">
        <span
          className="text-[11px] font-bold tracking-tight text-white"
          style={{ textShadow: '0 0 10px rgba(96,165,250,0.75)' }}
        >
          ✦ starlight
        </span>
      </div>
    ),
  },
  {
    id: 'ink_water',
    name: 'Ink in Water',
    description: 'Rich liquid color blooms billowing gently behind mist-revealed words',
    component: InkWaterStyle,
    previewBg: 'radial-gradient(circle at 45% 40%, #4b2363 0%, #2a133b 60%, #14081d 100%)',
    previewRender: () => (
      <div className="flex items-center justify-center gap-1 text-[10px] font-semibold select-none">
        <span className="text-white drop-shadow-[0_0_8px_rgba(167,139,250,0.65)]">ink</span>
        <span className="text-purple-100/60 blur-[0.7px]">water</span>
      </div>
    ),
  },
  {
    id: 'hyperspace',
    name: 'HYPERSPACE',
    description: '3D forward word-tunnel rushing toward you with monochrome accents',
    component: HyperSpaceStyle,
    previewBg: 'radial-gradient(circle at 50% 50%, #31256b 0%, #19123b 60%, #09061a 100%)',
    previewRender: () => (
      <div className="flex flex-col items-center justify-center select-none">
        <span className="text-[7px] text-indigo-200/40 scale-75">beyond</span>
        <span
          className="text-[12px] font-black tracking-tight text-white"
          style={{ textShadow: '0 0 10px rgba(255,255,255,0.6)' }}
        >
          warp ✦
        </span>
      </div>
    ),
  },
];

export function getLyricStyle(id: LyricStyleId): LyricStyleDefinition {
  return LYRIC_STYLES.find((s) => s.id === id) || LYRIC_STYLES[0];
}

export * from './ShipStyle';
export * from './VisualStyle';
export * from './CodestyleStyle';
export * from './BranchesStyle';
export * from './WebStyle';
export * from './ConstellationStyle';
export * from './NativeDesignStyle';
export * from './SplitFlapStyle';
export * from './RedactedStyle';
export * from './LiquidMorphStyle';
export * from './GlassLensStyle';
export * from './GravityDropStyle';
export * from './StarlightStyle';
export * from './InkWaterStyle';
export * from './HyperSpaceStyle';
export * from './constellations';
export * from './spiderManEasterEgg';
