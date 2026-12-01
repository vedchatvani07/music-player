import React from 'react';
import { LyricStyleId, LyricStyleProps } from '../types';
import { ShipStyle } from './ShipStyle';
import { FisheyeStyle } from './FisheyeStyle';
import { VisualStyle } from './VisualStyle';
import { CodestyleStyle } from './CodestyleStyle';
import { BranchesStyle } from './BranchesStyle';
import { WebStyle } from './WebStyle';
import { ConstellationStyle } from './ConstellationStyle';
import { NativeDesignStyle } from './NativeDesignStyle';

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
    id: 'fisheye',
    name: 'Fisheye',
    description: '3-tier curved barrel lens with focal word bulge and 3D depth',
    component: FisheyeStyle,
    showIcons: false,
    previewBg: 'radial-gradient(circle at 50% 50%, #8c1859 0%, #5e113e 60%, #350824 100%)',
    previewRender: () => (
      <div className="flex flex-col items-center justify-center text-center select-none">
        <span className="text-white/50 text-[9px]">till</span>
        <span className="text-white font-bold text-[17px] leading-tight my-0.5 tracking-wide">the</span>
        <span className="text-fuchsia-200/70 italic text-[10px]">morning</span>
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
          <span className="text-[10px]">🔥</span>
          <span>fire</span>
        </div>
        <span className="text-white/60 text-[9px] pl-3">in</span>
        <span className="text-white font-semibold text-[11px] pl-3">the</span>
      </div>
    ),
  },
  {
    id: 'fisheye_visual',
    name: 'Fisheye Visual',
    description: 'Curved focal barrel lens enhanced with dynamic floating icons',
    component: FisheyeStyle,
    showIcons: true,
    previewBg: 'radial-gradient(circle at 50% 50%, #9a2253 0%, #6e183c 50%, #b24d43 100%)',
    previewRender: () => (
      <div className="flex flex-col items-center justify-center text-center select-none">
        <div className="flex items-center gap-1 text-[9px] text-white/70">
          <span>the</span>
          <span>moon 🌙</span>
        </div>
        <span className="text-white font-bold text-[16px] leading-tight my-0.5">can 🥫</span>
        <span className="text-white/60 text-[9px]">wait</span>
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
          <span className="text-fuchsia-400 text-[10px]">✨</span>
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
    description: 'Familiar messaging dialogue thread with typing animations',
    component: NativeDesignStyle,
    previewBg: 'radial-gradient(circle at 50% 50%, #144b87 0%, #0e325c 60%, #071c35 100%)',
    previewRender: () => (
      <div className="flex flex-col gap-1 w-full px-3 justify-center select-none">
        <div className="self-start px-2 py-0.5 rounded-md rounded-bl-none bg-zinc-800/80 text-[7px] text-white/80">
          Good night
        </div>
        <div className="self-end px-2 py-0.5 rounded-md rounded-br-none bg-[#1A84FF] text-[7px] text-white font-medium">
          See you tomorrow
        </div>
      </div>
    ),
  },
];

export function getLyricStyle(id: LyricStyleId): LyricStyleDefinition {
  return LYRIC_STYLES.find((s) => s.id === id) || LYRIC_STYLES[0];
}

export * from './ShipStyle';
export * from './FisheyeStyle';
export * from './VisualStyle';
export * from './CodestyleStyle';
export * from './BranchesStyle';
export * from './WebStyle';
export * from './ConstellationStyle';
export * from './NativeDesignStyle';
export * from './constellations';
export * from './spiderManEasterEgg';
