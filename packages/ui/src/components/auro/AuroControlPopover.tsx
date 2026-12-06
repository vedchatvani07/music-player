import React, { useState, useRef, useEffect, useCallback } from 'react';
import {
  Sparkles,
  Monitor,
  AppWindow,
  ArrowLeftRight,
  Check,
  Tv,
} from 'lucide-react';
import { useAuroStore, AuroScope, AuroColorMode, normalizeAuroStyle } from '../../store/useAuroStore';
import { usePlayerStore } from '../../store/usePlayerStore';
import { pushAuroFrameToOverlay, resolveActiveAuroColors } from '../../hooks/useAuroAudioTap';

const COLOR_PRESETS = [
  { name: 'Sunset', c1: '#ff5e62', c2: '#ff9966' },
  { name: 'Neon', c1: '#ff007f', c2: '#00f0ff' },
  { name: 'Aurora', c1: '#00f2fe', c2: '#4facfe' },
  { name: 'Ocean', c1: '#2b5876', c2: '#4e4376' },
  { name: 'Ember', c1: '#f12711', c2: '#f5af19' },
];

function hexToHsv(hex: string): { h: number; s: number; v: number } {
  let c = hex.replace('#', '');
  if (c.length === 3) c = c.split('').map((x) => x + x).join('');
  const num = parseInt(c, 16);
  if (isNaN(num)) return { h: 330, s: 0.7, v: 1.0 };
  const r = ((num >> 16) & 255) / 255;
  const g = ((num >> 8) & 255) / 255;
  const b = (num & 255) / 255;
  const max = Math.max(r, g, b);
  const min = Math.min(r, g, b);
  const d = max - min;
  let h = 0;
  const s = max === 0 ? 0 : d / max;
  const v = max;
  if (d !== 0) {
    if (max === r) h = ((g - b) / d + (g < b ? 6 : 0)) * 60;
    else if (max === g) h = ((b - r) / d + 2) * 60;
    else h = ((r - g) / d + 4) * 60;
  }
  return { h, s, v };
}

function hsvToHex(h: number, s: number, v: number): string {
  const safeH = Number.isFinite(h) ? ((h % 360) + 360) % 360 : 0;
  const safeS = Number.isFinite(s) ? Math.max(0, Math.min(1, s)) : 0;
  const safeV = Number.isFinite(v) ? Math.max(0, Math.min(1, v)) : 0;
  const f = (n: number) => {
    const k = (n + safeH / 60) % 6;
    return safeV - safeV * safeS * Math.max(Math.min(k, 4 - k, 1), 0);
  };
  const r = Math.max(0, Math.min(255, Math.round(f(5) * 255)));
  const g = Math.max(0, Math.min(255, Math.round(f(3) * 255)));
  const b = Math.max(0, Math.min(255, Math.round(f(1) * 255)));
  return `#${((1 << 24) + (r << 16) + (g << 8) + b).toString(16).slice(1).toUpperCase()}`;
}

export const AuroControlPopover: React.FC = () => {
  const [isOpen, setIsOpen] = useState(false);
  const [activeSwatch, setActiveSwatch] = useState<1 | 2>(1);
  const popoverRef = useRef<HTMLDivElement | null>(null);

  const {
    enabled,
    scope,
    style,
    colorMode,
    customColor1,
    customColor2,
    albumColor1,
    albumColor2,
    thickness,
    brightness,
    reactivity,
    setEnabled,
    toggleEnabled,
    setScope,
    setStyle,
    setColorMode,
    setCustomColor1,
    setCustomColor2,
    swapCustomColors,
    setThickness,
    setBrightness,
    setReactivity,
  } = useAuroStore();

  const currentTrack = usePlayerStore((s) => s.currentTrack);
  const [activeColor1, activeColor2] = resolveActiveAuroColors(
    { colorMode, albumColor1, albumColor2, customColor1, customColor2 },
    currentTrack
  );

  const currentColor = activeSwatch === 1 ? customColor1 : customColor2;
  const setCurrentColor = activeSwatch === 1 ? setCustomColor1 : setCustomColor2;

  // Keep HSV in local state per active interaction so dragging to achromatic corners
  // (white s=0,v=1 or black v=0) never round-trips through R===G===B and resets hue to 0 (red).
  const [hsv, setHsv] = useState<{ h: number; s: number; v: number }>(() => hexToHsv(currentColor));
  const lastEmittedHexRef = useRef<{ 1: string; 2: string }>({
    1: customColor1.toUpperCase(),
    2: customColor2.toUpperCase(),
  });
  const lastSyncedSwatchRef = useRef<1 | 2>(activeSwatch);
  const latestHsvRef = useRef(hsv);
  latestHsvRef.current = hsv;

  // Sync external prop changes (swatch toggle, swap, presets, typed hex) without self-feedback loops
  useEffect(() => {
    const normalized = (currentColor || '').trim().toUpperCase();
    const swatchChanged = lastSyncedSwatchRef.current !== activeSwatch;
    lastSyncedSwatchRef.current = activeSwatch;

    if (!swatchChanged && normalized === lastEmittedHexRef.current[activeSwatch]) {
      return;
    }

    if (!/^#[0-9A-F]{3}(?:[0-9A-F]{3})?$/.test(normalized)) {
      return;
    }

    const parsed = hexToHsv(normalized);
    setHsv((prev) => ({
      // Preserve current hue when incoming hex is achromatic (max === min or max === 0)
      h: parsed.s <= 0.005 || parsed.v <= 0.005 ? prev.h : parsed.h,
      s: parsed.s,
      v: parsed.v,
    }));
    lastEmittedHexRef.current[activeSwatch] = normalized;
  }, [currentColor, activeSwatch]);

  // Throttle Tauri IPC frame pushes to animation frame cadence during continuous drag
  const pushRafRef = useRef<number | null>(null);
  const scheduleOverlayPush = useCallback(() => {
    if (pushRafRef.current !== null) return;
    pushRafRef.current = requestAnimationFrame(() => {
      pushRafRef.current = null;
      pushAuroFrameToOverlay();
    });
  }, []);

  useEffect(() => {
    return () => {
      if (pushRafRef.current !== null) {
        cancelAnimationFrame(pushRafRef.current);
      }
    };
  }, []);

  // Close popover when clicking outside
  useEffect(() => {
    const handleClickOutside = (e: MouseEvent) => {
      if (popoverRef.current && !popoverRef.current.contains(e.target as Node)) {
        setIsOpen(false);
      }
    };
    if (isOpen) {
      document.addEventListener('mousedown', handleClickOutside);
    }
    return () => {
      document.removeEventListener('mousedown', handleClickOutside);
    };
  }, [isOpen]);

  // 2D Saturation x Value Pad interaction
  const padRef = useRef<HTMLDivElement | null>(null);
  const isDraggingPad = useRef(false);

  const updatePadFromClient = useCallback(
    (clientX: number, clientY: number) => {
      const pad = padRef.current;
      if (!pad || !Number.isFinite(clientX) || !Number.isFinite(clientY)) return;
      const rect = pad.getBoundingClientRect();
      if (rect.width <= 0 || rect.height <= 0) return;
      const s = Math.max(0, Math.min(1, (clientX - rect.left) / rect.width));
      const y = Math.max(0, Math.min(1, (clientY - rect.top) / rect.height));
      const v = Math.max(0, Math.min(1, 1 - y));
      const activeHue = latestHsvRef.current.h;
      const nextHsv = { h: activeHue, s, v };
      latestHsvRef.current = nextHsv;
      setHsv(nextHsv);

      const newHex = hsvToHex(activeHue, s, v).toUpperCase();
      lastEmittedHexRef.current[activeSwatch] = newHex;
      setCurrentColor(newHex);
      scheduleOverlayPush();
    },
    [activeSwatch, setCurrentColor, scheduleOverlayPush]
  );

  const handlePadPointerDown = (e: React.PointerEvent<HTMLDivElement>) => {
    e.preventDefault();
    isDraggingPad.current = true;
    try {
      e.currentTarget.setPointerCapture(e.pointerId);
    } catch {}
    updatePadFromClient(e.clientX, e.clientY);
  };

  const handlePadPointerMove = (e: React.PointerEvent<HTMLDivElement>) => {
    if (isDraggingPad.current) {
      updatePadFromClient(e.clientX, e.clientY);
    }
  };

  const handlePadPointerUp = (e: React.PointerEvent<HTMLDivElement>) => {
    if (isDraggingPad.current) {
      isDraggingPad.current = false;
      scheduleOverlayPush();
    }
    try {
      e.currentTarget.releasePointerCapture(e.pointerId);
    } catch {}
  };

  // 1D Rainbow Hue Slider interaction
  const hueRef = useRef<HTMLDivElement | null>(null);
  const isDraggingHue = useRef(false);

  const updateHueFromClient = useCallback(
    (clientX: number) => {
      const hueBar = hueRef.current;
      if (!hueBar || !Number.isFinite(clientX)) return;
      const rect = hueBar.getBoundingClientRect();
      if (rect.width <= 0) return;
      const t = Math.max(0, Math.min(1, (clientX - rect.left) / rect.width));
      const newHue = Math.min(359, Math.max(0, Math.round(t * 359)));
      const nextHsv = { h: newHue, s: latestHsvRef.current.s, v: latestHsvRef.current.v };
      latestHsvRef.current = nextHsv;
      setHsv(nextHsv);

      const newHex = hsvToHex(newHue, nextHsv.s, nextHsv.v).toUpperCase();
      lastEmittedHexRef.current[activeSwatch] = newHex;
      setCurrentColor(newHex);
      scheduleOverlayPush();
    },
    [activeSwatch, setCurrentColor, scheduleOverlayPush]
  );

  const handleHuePointerDown = (e: React.PointerEvent<HTMLDivElement>) => {
    e.preventDefault();
    isDraggingHue.current = true;
    try {
      e.currentTarget.setPointerCapture(e.pointerId);
    } catch {}
    updateHueFromClient(e.clientX);
  };

  const handleHuePointerMove = (e: React.PointerEvent<HTMLDivElement>) => {
    if (isDraggingHue.current) {
      updateHueFromClient(e.clientX);
    }
  };

  const handleHuePointerUp = (e: React.PointerEvent<HTMLDivElement>) => {
    if (isDraggingHue.current) {
      isDraggingHue.current = false;
      scheduleOverlayPush();
    }
    try {
      e.currentTarget.releasePointerCapture(e.pointerId);
    } catch {}
  };

  // Global pointerup/pointermove safety net so dragging outside the popover/window never freezes
  useEffect(() => {
    const onGlobalMove = (e: PointerEvent) => {
      if (isDraggingPad.current) {
        updatePadFromClient(e.clientX, e.clientY);
      } else if (isDraggingHue.current) {
        updateHueFromClient(e.clientX);
      }
    };
    const onGlobalUp = () => {
      if (isDraggingPad.current || isDraggingHue.current) {
        isDraggingPad.current = false;
        isDraggingHue.current = false;
        scheduleOverlayPush();
      }
    };
    window.addEventListener('pointermove', onGlobalMove);
    window.addEventListener('pointerup', onGlobalUp);
    window.addEventListener('pointercancel', onGlobalUp);
    return () => {
      window.removeEventListener('pointermove', onGlobalMove);
      window.removeEventListener('pointerup', onGlobalUp);
      window.removeEventListener('pointercancel', onGlobalUp);
    };
  }, [updatePadFromClient, updateHueFromClient, scheduleOverlayPush]);

  return (
    <div className="relative" ref={popoverRef}>
      {/* Header Pill Button: Matches Listen Together Pill */}
      <button
        type="button"
        onClick={() => setIsOpen(!isOpen)}
        title="AURØ Ambient Edge Glow (Ctrl+Shift+L)"
        className={`flex items-center gap-1.5 px-3 py-1.5 rounded-full text-xs font-semibold border transition-all active:scale-95 cursor-pointer shadow-sm ${
          enabled
            ? 'bg-white/10 text-white border-white/25 shadow-[0_0_12px_rgba(255,255,255,0.15)]'
            : 'bg-white/5 hover:bg-white/10 text-zinc-300 hover:text-white border-white/10'
        }`}
      >
        {/* Subtle dual-color glowing dot */}
        <span
          className={`w-2 h-2 rounded-full transition-all duration-300 ${
            enabled ? 'shadow-sm animate-pulse' : 'bg-zinc-500'
          }`}
          style={
            enabled
              ? {
                  background: `linear-gradient(135deg, ${activeColor1}, ${activeColor2})`,
                  boxShadow: `0 0 8px ${activeColor1}, 0 0 4px ${activeColor2}`,
                }
              : undefined
          }
        />
        <span>AURØ</span>
      </button>

      {/* Popover Card */}
      {isOpen && (
        <div
          className="absolute right-0 mt-2 w-84 rounded-2xl liquid-glass-dropdown p-4 z-50 shadow-2xl border border-white/15 animate-in fade-in zoom-in-95 duration-150 text-white select-none backdrop-blur-2xl bg-zinc-950/90"
          style={{
            boxShadow: enabled
              ? `0 20px 40px -15px rgba(0,0,0,0.8), 0 0 25px -5px ${activeColor1}33`
              : '0 20px 40px -15px rgba(0,0,0,0.8)',
          }}
        >
          {/* Header */}
          <div className="flex items-center justify-between pb-3 border-b border-white/10">
            <div className="flex items-center gap-2">
              <Sparkles className="w-4 h-4 text-cyan-400" />
              <span className="font-bold text-sm tracking-wide">AURØ Edge Lighting</span>
              <span className="text-[10px] px-1.5 py-0.5 rounded-md bg-white/10 text-white/60 font-mono">
                Ctrl+Shift+L
              </span>
            </div>

            {/* Master Toggle */}
            <button
              type="button"
              onClick={toggleEnabled}
              className={`relative inline-flex h-5 w-9 shrink-0 cursor-pointer rounded-full border-2 border-transparent transition-colors duration-200 ease-in-out focus:outline-none ${
                enabled ? 'bg-white' : 'bg-white/20'
              }`}
            >
              <span
                className={`pointer-events-none inline-block h-4 w-4 transform rounded-full bg-zinc-950 shadow-lg ring-0 transition duration-200 ease-in-out ${
                  enabled ? 'translate-x-4' : 'translate-x-0'
                }`}
              />
            </button>
          </div>

          <div className="pt-3 space-y-3.5">
            {/* Display Area */}
            <div>
              <label className="text-[11px] font-semibold text-white/60 uppercase tracking-wider block mb-1.5">
                Display Area
              </label>
              <div className="grid grid-cols-2 gap-1.5 p-1 bg-white/5 rounded-xl border border-white/5">
                <button
                  type="button"
                  onClick={() => setScope('screen')}
                  className={`flex items-center justify-center gap-1.5 py-1.5 px-2 rounded-lg text-xs font-medium transition-all ${
                    scope === 'screen'
                      ? 'bg-white/15 text-white shadow-sm font-semibold'
                      : 'text-white/60 hover:text-white hover:bg-white/5'
                  }`}
                >
                  <Monitor className="w-3.5 h-3.5" />
                  <span>Whole Screen</span>
                </button>
                <button
                  type="button"
                  onClick={() => setScope('window')}
                  className={`flex items-center justify-center gap-1.5 py-1.5 px-2 rounded-lg text-xs font-medium transition-all ${
                    scope === 'window'
                      ? 'bg-white/15 text-white shadow-sm font-semibold'
                      : 'text-white/60 hover:text-white hover:bg-white/5'
                  }`}
                >
                  <AppWindow className="w-3.5 h-3.5" />
                  <span>App Window</span>
                </button>
              </div>
            </div>

            {/* Lighting Style */}
            <div>
              <label className="text-[11px] font-semibold text-white/60 uppercase tracking-wider block mb-1.5">
                Style
              </label>
              <div className="grid grid-cols-2 gap-1 p-1 bg-white/5 rounded-xl border border-white/5">
                {(
                  [
                    { id: 'cadence', label: 'Cadence' },
                    { id: 'liquid-edge', label: 'Liquid Edge' },
                    { id: 'smooth_flow', label: 'Smooth Flow' },
                    { id: 'calm', label: 'Calm' },
                  ] as const
                ).map((s) => {
                  const isSelected = normalizeAuroStyle(style) === s.id;
                  return (
                    <button
                      key={s.id}
                      type="button"
                      onClick={() => {
                        setStyle(s.id);
                        pushAuroFrameToOverlay();
                      }}
                      className={`py-1.5 px-1.5 rounded-lg text-xs font-medium text-center transition-all ${
                        isSelected
                          ? 'bg-white/15 text-white shadow-sm font-semibold'
                          : 'text-white/60 hover:text-white hover:bg-white/5'
                      }`}
                    >
                      {s.label}
                    </button>
                  );
                })}
              </div>
            </div>

            {/* Colors */}
            <div>
              <div className="flex items-center justify-between mb-1.5">
                <label className="text-[11px] font-semibold text-white/60 uppercase tracking-wider">
                  Colors
                </label>
                <div className="flex items-center gap-1 bg-white/5 p-0.5 rounded-lg border border-white/5">
                  <button
                    type="button"
                    onClick={() => {
                      setColorMode('album');
                      pushAuroFrameToOverlay();
                    }}
                    className={`text-[10px] px-2 py-0.5 rounded-md font-medium transition-all ${
                      colorMode === 'album'
                        ? 'bg-white/20 text-white font-semibold'
                        : 'text-white/50 hover:text-white'
                    }`}
                  >
                    Match Album
                  </button>
                  <button
                    type="button"
                    onClick={() => {
                      setColorMode('custom');
                      pushAuroFrameToOverlay();
                    }}
                    className={`text-[10px] px-2 py-0.5 rounded-md font-medium transition-all ${
                      colorMode === 'custom'
                        ? 'bg-white/20 text-white font-semibold'
                        : 'text-white/50 hover:text-white'
                    }`}
                  >
                    Custom
                  </button>
                </div>
              </div>

              {colorMode === 'custom' ? (
                <div className="space-y-2.5 pt-1">
                  {/* Color 1 & Color 2 Selectable Swatches + Swap */}
                  <div className="flex items-center justify-between gap-2 p-1.5 bg-white/5 rounded-xl border border-white/5">
                    {/* Swatch 1 */}
                    <button
                      type="button"
                      onClick={() => setActiveSwatch(1)}
                      className={`flex items-center gap-2 flex-1 p-1.5 rounded-lg transition-all text-left ${
                        activeSwatch === 1
                          ? 'bg-white/15 border border-white/20 shadow-sm'
                          : 'hover:bg-white/5 border border-transparent'
                      }`}
                    >
                      <div
                        className="w-5 h-5 rounded-md shadow-sm border border-white/20 shrink-0"
                        style={{ backgroundColor: customColor1 }}
                      />
                      <div className="flex flex-col min-w-0">
                        <span className="text-[9px] text-white/50 leading-tight">Color 1</span>
                        <span className="text-[11px] font-mono font-semibold truncate">
                          {customColor1.toUpperCase()}
                        </span>
                      </div>
                    </button>

                    {/* Swap Button */}
                    <button
                      type="button"
                      onClick={() => {
                        swapCustomColors();
                        pushAuroFrameToOverlay();
                      }}
                      title="Swap Color 1 and Color 2"
                      className="p-1.5 rounded-lg bg-white/10 hover:bg-white/20 text-white/70 hover:text-white transition-all active:scale-90 shrink-0"
                    >
                      <ArrowLeftRight className="w-3.5 h-3.5" />
                    </button>

                    {/* Swatch 2 */}
                    <button
                      type="button"
                      onClick={() => setActiveSwatch(2)}
                      className={`flex items-center gap-2 flex-1 p-1.5 rounded-lg transition-all text-left ${
                        activeSwatch === 2
                          ? 'bg-white/15 border border-white/20 shadow-sm'
                          : 'hover:bg-white/5 border border-transparent'
                      }`}
                    >
                      <div
                        className="w-5 h-5 rounded-md shadow-sm border border-white/20 shrink-0"
                        style={{ backgroundColor: customColor2 }}
                      />
                      <div className="flex flex-col min-w-0">
                        <span className="text-[9px] text-white/50 leading-tight">Color 2</span>
                        <span className="text-[11px] font-mono font-semibold truncate">
                          {customColor2.toUpperCase()}
                        </span>
                      </div>
                    </button>
                  </div>

                  {/* Paint-Style 2D Saturation × Brightness Square */}
                  <div
                    ref={padRef}
                    onPointerDown={handlePadPointerDown}
                    onPointerMove={handlePadPointerMove}
                    onPointerUp={handlePadPointerUp}
                    onPointerCancel={handlePadPointerUp}
                    className="relative w-full h-28 rounded-xl cursor-crosshair overflow-hidden touch-none select-none shadow-inner border border-white/15"
                    style={{
                      backgroundColor: `hsl(${hsv.h}, 100%, 50%)`,
                    }}
                  >
                    {/* Saturation gradient (white -> transparent) */}
                    <div
                      className="absolute inset-0 pointer-events-none"
                      style={{
                        background: 'linear-gradient(to right, #FFFFFF, transparent)',
                      }}
                    />
                    {/* Value/Brightness gradient (transparent -> black) */}
                    <div
                      className="absolute inset-0 pointer-events-none"
                      style={{
                        background: 'linear-gradient(to top, #000000, transparent)',
                      }}
                    />
                    {/* Draggable Circle Handle */}
                    <div
                      className="absolute w-4 h-4 rounded-full border-2 border-white shadow-[0_0_4px_rgba(0,0,0,0.8)] pointer-events-none -translate-x-1/2 -translate-y-1/2"
                      style={{
                        left: `${hsv.s * 100}%`,
                        top: `${(1 - hsv.v) * 100}%`,
                        backgroundColor: currentColor,
                      }}
                    />
                  </div>

                  {/* Rainbow Full-Spectrum Hue Slider Bar */}
                  <div
                    ref={hueRef}
                    onPointerDown={handleHuePointerDown}
                    onPointerMove={handleHuePointerMove}
                    onPointerUp={handleHuePointerUp}
                    onPointerCancel={handleHuePointerUp}
                    className="relative w-full h-3 rounded-full cursor-pointer touch-none select-none shadow-inner border border-white/15"
                    style={{
                      background:
                        'linear-gradient(to right, #ff0000 0%, #ffff00 17%, #00ff00 33%, #00ffff 50%, #0000ff 67%, #ff00ff 83%, #ff0000 100%)',
                    }}
                  >
                    {/* Draggable Hue Thumb */}
                    <div
                      className="absolute top-1/2 w-4 h-4 rounded-full bg-white border border-black/30 shadow-md pointer-events-none -translate-x-1/2 -translate-y-1/2"
                      style={{
                        left: `${(hsv.h / 360) * 100}%`,
                      }}
                    />
                  </div>

                  {/* Hex Input & Presets */}
                  <div className="flex items-center gap-2 pt-0.5">
                    <span className="text-[10px] text-white/50 font-medium">Hex:</span>
                    <input
                      type="text"
                      maxLength={7}
                      value={currentColor}
                      onChange={(e) => {
                        const val = e.target.value;
                        setCurrentColor(val);
                        if (/^#[0-9A-F]{6}$/i.test(val)) {
                          pushAuroFrameToOverlay();
                        }
                      }}
                      className="w-24 px-2 py-1 rounded-lg bg-white/10 border border-white/15 text-xs font-mono text-white focus:outline-none focus:border-white/40"
                    />

                    {/* Presets Grid */}
                    <div className="flex items-center gap-1.5 ml-auto">
                      {COLOR_PRESETS.map((p) => (
                        <button
                          key={p.name}
                          type="button"
                          onClick={() => {
                            setCustomColor1(p.c1);
                            setCustomColor2(p.c2);
                            pushAuroFrameToOverlay();
                          }}
                          className="w-5 h-5 rounded-md border border-white/20 transition-all hover:scale-110 active:scale-95 shadow-sm"
                          style={{
                            background: `linear-gradient(135deg, ${p.c1}, ${p.c2})`,
                          }}
                          title={p.name}
                        />
                      ))}
                    </div>
                  </div>
                </div>
              ) : (
                /* Album Art Colors Preview */
                <div className="flex items-center justify-between p-2.5 bg-white/5 rounded-xl border border-white/5">
                  <div className="flex items-center gap-2">
                    <div
                      className="w-5 h-5 rounded-full border border-white/20 shadow-sm"
                      style={{ backgroundColor: albumColor1 }}
                    />
                    <div
                      className="w-5 h-5 rounded-full border border-white/20 shadow-sm"
                      style={{ backgroundColor: albumColor2 }}
                    />
                    <span className="text-xs text-white/70">Matched to current album art</span>
                  </div>
                  <div
                    className="w-16 h-3 rounded-full opacity-80"
                    style={{
                      background: `linear-gradient(90deg, ${albumColor1}, ${albumColor2})`,
                    }}
                  />
                </div>
              )}
            </div>

            {/* Sliders: Glow Size & Brightness */}
            <div className="space-y-3 pt-1 border-t border-white/10">
              <div>
                <div className="flex justify-between text-xs mb-1">
                  <span className="text-white/60">Glow Size</span>
                  <span className="font-mono text-white/80">{Math.round(thickness * 100)}%</span>
                </div>
                <input
                  type="range"
                  min="0.2"
                  max="1.0"
                  step="0.05"
                  value={thickness}
                  onChange={(e) => {
                    setThickness(parseFloat(e.target.value));
                    pushAuroFrameToOverlay();
                  }}
                  className="w-full h-1.5 bg-white/15 rounded-lg appearance-none cursor-pointer accent-white"
                />
              </div>

              <div>
                <div className="flex justify-between text-xs mb-1">
                  <span className="text-white/60">Brightness</span>
                  <span className="font-mono text-white/80">{Math.round(brightness * 100)}%</span>
                </div>
                <input
                  type="range"
                  min="0.2"
                  max="1.0"
                  step="0.05"
                  value={brightness}
                  onChange={(e) => {
                    setBrightness(parseFloat(e.target.value));
                    pushAuroFrameToOverlay();
                  }}
                  className="w-full h-1.5 bg-white/15 rounded-lg appearance-none cursor-pointer accent-white"
                />
              </div>

              <div>
                <div className="flex justify-between text-xs mb-1">
                  <span className="text-white/60">Reactivity</span>
                  <span className="font-mono text-white/80">{Math.round(reactivity)}%</span>
                </div>
                <input
                  type="range"
                  min="0"
                  max="100"
                  step="5"
                  value={reactivity}
                  onChange={(e) => {
                    setReactivity(parseFloat(e.target.value));
                    pushAuroFrameToOverlay();
                  }}
                  className="w-full h-1.5 bg-white/15 rounded-lg appearance-none cursor-pointer accent-white"
                />
              </div>
            </div>
          </div>
        </div>
      )}
    </div>
  );
};
