'use client';

import React, { useState, useEffect } from 'react';
import { motion, AnimatePresence } from 'framer-motion';
import { 
  Settings, 
  X, 
  AppWindow, 
  Power, 
  Check, 
  Cloud, 
  Cpu, 
  Volume2, 
  ShieldCheck, 
  Sparkles,
  Info,
  RefreshCcw,
  User,
  Palette,
  Layers
} from 'lucide-react';
import { useUIStore, ThemePalette, BackgroundStyle } from '../../store/useUIStore';
import { useAuthStore } from '../../store/useAuthStore';
import { usePlayerStore } from '../../store/usePlayerStore';
import { useNavigationStore } from '../../store/useNavigationStore';
import { sqliteGetSetting, sqliteSetSetting, isTauriEnvironment } from '../../lib/sqliteBridge';
import { toast } from 'sonner';

const PALETTE_OPTIONS: { id: ThemePalette; name: string; desc: string; previewColors: string[] }[] = [
  {
    id: 'amber',
    name: 'Amber Solstice',
    desc: 'Warm Molten Gold & Deep Obsidian',
    previewColors: ['#f59e0b', '#d97706', '#78350f'],
  },
  {
    id: 'cyberpunk',
    name: 'Cyberpunk Neon',
    desc: 'Electric Cyan & High-Voltage Magenta',
    previewColors: ['#06b6d4', '#ec4899', '#8b5cf6'],
  },
  {
    id: 'tokyo',
    name: 'Tokyo Night',
    desc: 'Midnight Navy & Glowing Lavender',
    previewColors: ['#a78bfa', '#6366f1', '#4338ca'],
  },
  {
    id: 'nordic',
    name: 'Nordic Frost',
    desc: 'Arctic Ice Cyan & Polar Blue',
    previewColors: ['#38bdf8', '#0284c7', '#818cf8'],
  },
  {
    id: 'emerald',
    name: 'Emerald Grove',
    desc: 'Mystic Jade & Deep Forest Mist',
    previewColors: ['#10b981', '#059669', '#064e3b'],
  },
  {
    id: 'oled',
    name: 'OLED True Black',
    desc: 'Monochrome Chrome & Zero Backlight',
    previewColors: ['#e5e7eb', '#9ca3af', '#374151'],
  },
  {
    id: 'chameleon',
    name: 'Album Chameleon',
    desc: 'Dynamic Song-Reactive Palette',
    previewColors: ['#f59e0b', '#ec4899', '#06b6d4'],
  },
];

const BG_STYLE_OPTIONS: { id: BackgroundStyle; title: string; subtitle: string; icon: any }[] = [
  {
    id: 'ambient',
    title: 'Ambient Glow',
    subtitle: 'Soft diffused radial lighting (subtle & light)',
    icon: Sparkles,
  },
  {
    id: 'matte',
    title: 'Minimalist Matte',
    subtitle: 'Pure dark canvas without motion (0% GPU)',
    icon: Layers,
  },
];

export function SettingsModal() {
  const { 
    isSettingsModalOpen, 
    closeSettingsModal,
    themePalette,
    setThemePalette,
    backgroundStyle,
    setBackgroundStyle
  } = useUIStore();
  const { user, updateUser } = useAuthStore();
  const navigate = useNavigationStore(s => s.navigate);
  const { isLoudnessNormalizationEnabled, toggleLoudnessNormalization, isAutoplayEnabled, toggleAutoplay } = usePlayerStore();
  const [closeToTray, setCloseToTray] = useState(true);
  const [isLoading, setIsLoading] = useState(true);

  const handleSelectBgStyle = async (style: BackgroundStyle) => {
    setBackgroundStyle(style);
    try {
      if (isTauriEnvironment()) {
        await sqliteSetSetting('melo_bg_style', style);
      }
    } catch {}
    const label = style === 'ambient' ? 'Ambient Glow' : 'Minimalist Matte';
    toast.success(`Background style set to ${label}!`);
  };

  const handleSelectPalette = async (palette: ThemePalette) => {
    setThemePalette(palette);
    try {
      if (isTauriEnvironment()) {
        await sqliteSetSetting('melo_theme_palette', palette);
      }
    } catch {}
    const name = PALETTE_OPTIONS.find((p) => p.id === palette)?.name || palette;
    toast.success(`Theme palette set to ${name}! ✨`);
  };

  // Custom Username State
  const [usernameInput, setUsernameInput] = useState('');
  const [currentUsername, setCurrentUsername] = useState('');
  const [isSavingUsername, setIsSavingUsername] = useState(false);

  useEffect(() => {
    async function loadUsername() {
      let un = await sqliteGetSetting('melo_username');
      if (!un && typeof window !== 'undefined') {
        un = localStorage.getItem('melo_username');
      }
      if (!un && user?.username) {
        un = user.username;
      }
      if (un) {
        const clean = un.replace(/^@/, '');
        setCurrentUsername(clean);
        setUsernameInput(clean);
      }
    }
    if (isSettingsModalOpen) {
      loadUsername();
    }
  }, [isSettingsModalOpen, user?.username]);

  const handleSaveUsername = async (e?: React.FormEvent) => {
    if (e) e.preventDefault();
    const clean = usernameInput.trim().replace(/^@/, '').toLowerCase().replace(/[^a-z0-9_.-]/g, '');
    if (!clean) {
      toast.error('Please enter a valid username');
      return;
    }
    setIsSavingUsername(true);
    try {
      if (isTauriEnvironment()) {
        await sqliteSetSetting('melo_username', clean);
      }
      if (typeof window !== 'undefined') {
        localStorage.setItem('melo_username', clean);
        window.dispatchEvent(new CustomEvent('melo_username_changed', { detail: clean }));
      }
      updateUser({ username: clean, name: clean });
      setCurrentUsername(clean);
      setUsernameInput(clean);
      toast.success(`Username updated to @${clean}! 🎉`);
    } catch (err) {
      console.error('Failed to update username:', err);
      toast.error('Failed to save username');
    } finally {
      setIsSavingUsername(false);
    }
  };

  useEffect(() => {
    if (isSettingsModalOpen) {
      sqliteGetSetting('close_to_tray')
        .then((val) => {
          if (val !== null) {
            setCloseToTray(val !== 'false');
          } else {
            setCloseToTray(true);
          }
        })
        .catch(() => {
          setCloseToTray(true);
        })
        .finally(() => {
          setIsLoading(false);
        });
    }
  }, [isSettingsModalOpen]);

  const handleToggleCloseToTray = async (enabled: boolean) => {
    setCloseToTray(enabled);
    try {
      await sqliteSetSetting('close_to_tray', enabled ? 'true' : 'false');
      toast.success(
        enabled 
          ? 'Window close will now minimize to the system tray' 
          : 'Window close will now exit MELØ completely'
      );
    } catch (err) {
      console.error('Failed to update close_to_tray setting', err);
      toast.error('Failed to save setting to local database');
    }
  };

  const handleExitApp = async () => {
    if (typeof window !== 'undefined' && ('__TAURI_INTERNALS__' in window || '__TAURI__' in window)) {
      try {
        const { invoke } = await import('@tauri-apps/api/core');
        await invoke('exit_app');
      } catch (err) {
        console.error('Failed to exit app', err);
        window.close();
      }
    } else {
      window.close();
    }
  };

  const handleResetOnboarding = async () => {
    if (typeof window !== 'undefined') {
      localStorage.removeItem('melo_user_preferences');
      localStorage.removeItem('melo_has_completed_onboarding');
    }
    if (isTauriEnvironment()) {
      try {
        await sqliteSetSetting('melo_has_completed_onboarding', 'false');
        await sqliteSetSetting('melo_user_preferences', '');
      } catch {}
    }
    updateUser({ hasCompletedOnboarding: false, preferences: { languages: [], favoriteArtists: [] } });
    closeSettingsModal();
    
    if (typeof window !== 'undefined') {
      window.dispatchEvent(new Event('melo_reset_onboarding'));
    }
    
    navigate('/');
    toast.success('Recommendations reset. Taking you to onboarding!');
  };

  if (!isSettingsModalOpen) return null;

  return (
    <AnimatePresence>
      <div className="fixed inset-0 z-50 flex items-center justify-center p-4 bg-black/65 backdrop-blur-md select-none">
        <motion.div
          initial={{ opacity: 0, scale: 0.95, y: 15 }}
          animate={{ opacity: 1, scale: 1, y: 0 }}
          exit={{ opacity: 0, scale: 0.95, y: 15 }}
          transition={{ duration: 0.2, ease: 'easeOut' }}
          className="w-full max-w-lg overflow-hidden border rounded-3xl liquid-glass-card border-white/15 shadow-2xl bg-zinc-950/90"
          style={{
            WebkitBackdropFilter: 'blur(32px) saturate(140%)',
            backdropFilter: 'blur(32px) saturate(140%)',
          }}
        >
          {/* Header */}
          <div className="flex items-center justify-between px-6 py-5 border-b border-white/10">
            <div className="flex items-center gap-2.5">
              <div className="w-8 h-8 rounded-full flex items-center justify-center shrink-0">
                <img src="/logo.png" alt="MELØ" className="w-full h-full object-contain drop-shadow-[0_0_8px_rgba(245,158,11,0.3)]" />
              </div>
              <div>
                <h3 className="text-base font-bold text-white tracking-tight">MELØ Settings</h3>
                <p className="text-[11px] text-zinc-400">Desktop configuration & audio engine preferences</p>
              </div>
            </div>
            <button
              onClick={closeSettingsModal}
              className="p-1.5 rounded-full text-zinc-400 hover:text-white hover:bg-white/10 transition-colors cursor-pointer"
            >
              <X className="w-4 h-4" />
            </button>
          </div>

          {/* Modal Content */}
          <div className="p-6 space-y-6 max-h-[70vh] overflow-y-auto">
            {/* Section 0: Account & Custom Identity */}
            <div className="space-y-3">
              <div className="flex items-center gap-2 text-xs font-bold uppercase tracking-wider text-zinc-300">
                <User className="w-4 h-4 text-primary" />
                <span>Account & Custom Handle</span>
              </div>

              <div className="p-4 rounded-2xl bg-white/[0.04] border border-white/10 space-y-3">
                <div>
                  <p className="text-sm font-semibold text-white">Your MELØ Username</p>
                  <p className="text-xs text-zinc-400 mt-0.5">
                    This custom handle replaces your Google Drive name across MELØ, Wrapped, and your personal sonic archive.
                  </p>
                </div>

                <form onSubmit={handleSaveUsername} className="space-y-2.5">
                  <div className="relative flex items-center">
                    <span className="absolute left-3.5 text-zinc-400 font-bold text-sm select-none">@</span>
                    <input
                      type="text"
                      value={usernameInput}
                      onChange={(e) => setUsernameInput(e.target.value.replace(/^@/, ''))}
                      placeholder="your_handle"
                      maxLength={30}
                      className="w-full pl-8 pr-28 py-2.5 rounded-xl bg-black/40 border border-white/15 text-white text-xs font-medium placeholder-zinc-500 focus:outline-none focus:border-primary/50 focus:ring-1 focus:ring-primary/50 transition-all font-mono"
                    />
                    <button
                      type="submit"
                      disabled={isSavingUsername || !usernameInput.trim() || usernameInput.trim() === currentUsername}
                      className="absolute right-1.5 px-3 py-1.5 rounded-lg bg-primary hover:bg-amber-300 text-zinc-950 font-bold text-xs disabled:opacity-40 transition-all flex items-center gap-1.5 cursor-pointer shadow-md active:scale-95"
                    >
                      {isSavingUsername ? (
                        <RefreshCcw className="w-3.5 h-3.5 animate-spin" />
                      ) : (
                        <Check className="w-3.5 h-3.5" />
                      )}
                      <span>Save</span>
                    </button>
                  </div>

                  <div className="flex items-center justify-between text-[11px] text-zinc-400 px-0.5">
                    <span>
                      Active handle: <strong className="text-amber-300 font-mono">@{currentUsername || 'listener'}</strong>
                    </span>
                    <span className="text-[10px] text-zinc-500">Alphanumeric & underscores</span>
                  </div>
                </form>
              </div>
            </div>

            {/* Section: Appearance & Visual Themes */}
            <div className="space-y-3">
              <div className="flex items-center gap-2 text-xs font-bold uppercase tracking-wider text-zinc-300">
                <Palette className="w-4 h-4 text-primary" />
                <span>Appearance & Visual Themes</span>
              </div>

              <div className="p-4 rounded-2xl bg-white/[0.04] border border-white/10 space-y-4">
                {/* Background Style Switcher */}
                <div>
                  <div className="flex items-center justify-between mb-1">
                    <p className="text-sm font-semibold text-white">Background Visual Mode</p>
                    <span className="text-[10px] uppercase font-mono px-2 py-0.5 rounded-full bg-white/10 text-primary border border-white/10">
                      {backgroundStyle}
                    </span>
                  </div>
                  <p className="text-xs text-zinc-400 mb-2.5">
                    Customize the fluid stage aesthetics across the entire MELØ workspace.
                  </p>

                  <div className="grid grid-cols-1 sm:grid-cols-3 gap-2">
                    {BG_STYLE_OPTIONS.map((opt) => {
                      const Icon = opt.icon;
                      const isSelected = backgroundStyle === opt.id;
                      return (
                        <div
                          key={opt.id}
                          onClick={() => handleSelectBgStyle(opt.id)}
                          className={`p-3 rounded-xl border cursor-pointer transition-all duration-200 flex flex-col justify-between gap-1.5 ${
                            isSelected
                              ? 'bg-primary/20 border-primary/50 text-white shadow-[0_0_15px_rgba(245,158,11,0.25)]'
                              : 'bg-white/5 border-white/5 text-zinc-400 hover:text-white hover:bg-white/10'
                          }`}
                        >
                          <div className="flex items-center justify-between">
                            <div className="flex items-center gap-1.5">
                              <Icon className={`w-3.5 h-3.5 ${isSelected ? 'text-primary' : 'text-zinc-400'}`} />
                              <span className="text-xs font-bold text-white">{opt.title}</span>
                            </div>
                            {isSelected && <Check className="w-3.5 h-3.5 text-primary" />}
                          </div>
                          <p className="text-[10px] text-zinc-400 leading-snug">
                            {opt.subtitle}
                          </p>
                        </div>
                      );
                    })}
                  </div>
                </div>

                {/* Theme Palette Switcher */}
                <div className="pt-3 border-t border-white/5">
                  <div className="flex items-center justify-between mb-1">
                    <p className="text-sm font-semibold text-white">Color Palette & Accents</p>
                    <span className="text-[10px] text-zinc-400">
                      Syncs accents & glowing fluid aura
                    </span>
                  </div>
                  <p className="text-xs text-zinc-400 mb-2.5">
                    Select a curated color palette or enable dynamic album art reactive mode.
                  </p>

                  <div className="grid grid-cols-1 sm:grid-cols-2 gap-2">
                    {PALETTE_OPTIONS.map((palette) => {
                      const isSelected = themePalette === palette.id;
                      return (
                        <div
                          key={palette.id}
                          onClick={() => handleSelectPalette(palette.id)}
                          className={`p-2.5 rounded-xl border cursor-pointer transition-all duration-200 flex items-center justify-between gap-2.5 ${
                            isSelected
                              ? 'bg-primary/20 border-primary/50 text-white shadow-[0_0_15px_rgba(245,158,11,0.25)]'
                              : 'bg-white/5 border-white/5 text-zinc-400 hover:text-white hover:bg-white/10'
                          }`}
                        >
                          <div className="flex items-center gap-2.5 min-w-0">
                            {/* Color preview dots */}
                            <div className="flex items-center -space-x-1 shrink-0">
                              {palette.previewColors.map((c, i) => (
                                <div
                                  key={i}
                                  className="w-3.5 h-3.5 rounded-full border border-black/50 shadow-sm"
                                  style={{ backgroundColor: c }}
                                />
                              ))}
                            </div>
                            <div className="min-w-0">
                              <p className="text-xs font-bold text-white truncate">{palette.name}</p>
                              <p className="text-[10px] text-zinc-400 truncate">{palette.desc}</p>
                            </div>
                          </div>
                          {isSelected && <Check className="w-4 h-4 text-primary shrink-0" />}
                        </div>
                      );
                    })}
                  </div>
                </div>
              </div>
            </div>

            {/* Section 1: Window Close & Background Playback */}
            <div className="space-y-3">
              <div className="flex items-center gap-2 text-xs font-bold uppercase tracking-wider text-zinc-300">
                <AppWindow className="w-4 h-4 text-primary" />
                <span>Window & System Tray Behavior</span>
              </div>

              <div className="p-4 rounded-2xl bg-white/[0.04] border border-white/10 space-y-3">
                <div>
                  <p className="text-sm font-semibold text-white">When clicking the close button (X)</p>
                  <p className="text-xs text-zinc-400 mt-0.5">
                    Choose whether closing the window keeps audio playing in the background.
                  </p>
                </div>

                <div className="grid grid-cols-1 sm:grid-cols-2 gap-2.5 pt-1">
                  {/* Option 1: Minimize to Tray */}
                  <div
                    onClick={() => handleToggleCloseToTray(true)}
                    className={`p-3 rounded-xl border cursor-pointer transition-all duration-200 flex flex-col justify-between gap-2 ${
                      closeToTray
                        ? 'bg-primary/20 border-primary/50 text-white shadow-[0_0_15px_rgba(245,158,11,0.2)]'
                        : 'bg-white/5 border-white/5 text-zinc-400 hover:text-white hover:bg-white/10'
                    }`}
                  >
                    <div className="flex items-center justify-between">
                      <span className="text-xs font-bold text-white">Minimize to Tray</span>
                      {closeToTray && <Check className="w-4 h-4 text-primary" />}
                    </div>
                    <p className="text-[10px] text-zinc-400 leading-relaxed">
                      Music stays playing in background. Access controls from the taskbar tray.
                    </p>
                  </div>

                  {/* Option 2: Exit Application */}
                  <div
                    onClick={() => handleToggleCloseToTray(false)}
                    className={`p-3 rounded-xl border cursor-pointer transition-all duration-200 flex flex-col justify-between gap-2 ${
                      !closeToTray
                        ? 'bg-primary/20 border-primary/50 text-white shadow-[0_0_15px_rgba(245,158,11,0.2)]'
                        : 'bg-white/5 border-white/5 text-zinc-400 hover:text-white hover:bg-white/10'
                    }`}
                  >
                    <div className="flex items-center justify-between">
                      <span className="text-xs font-bold text-white">Exit Application</span>
                      {!closeToTray && <Check className="w-4 h-4 text-primary" />}
                    </div>
                    <p className="text-[10px] text-zinc-400 leading-relaxed">
                      Completely closes MELØ and terminates all audio playback.
                    </p>
                  </div>
                </div>

                <div className="flex items-start gap-2 pt-2 border-t border-white/5 text-[11px] text-zinc-400">
                  <Info className="w-3.5 h-3.5 text-primary shrink-0 mt-0.5" />
                  <span>
                    Right-clicking the MELØ tray icon in your Windows taskbar allows instant Play/Pause, Skip, Previous, and Full Exit at any time.
                  </span>
                </div>
              </div>
            </div>

            {/* Section 2: Audio Engine Status */}
            <div className="space-y-3">
              <div className="flex items-center gap-2 text-xs font-bold uppercase tracking-wider text-zinc-300">
                <Volume2 className="w-4 h-4 text-cyan-400" />
                <span>Audio Engine & Hardware</span>
              </div>

              <div className="p-4 rounded-2xl bg-white/[0.04] border border-white/10 space-y-2.5 text-xs">
                <div className="flex items-center justify-between py-1 border-b border-white/5">
                  <span className="text-zinc-300 font-medium">Rust Audio Core</span>
                  <span className="text-[11px] font-bold text-amber-400 flex items-center gap-1">
                    <Check className="w-3 h-3" />
                    libmpv Native Dual-Deck
                  </span>
                </div>

                <div className="flex items-center justify-between py-1.5 border-b border-white/5">
                  <div>
                    <span className="text-zinc-300 font-medium">Loudness Normalization (EBU R128)</span>
                    <p className="text-[10px] text-zinc-400">Equalizes quiet & loud tracks to -24 LUFS</p>
                  </div>
                  <button
                    onClick={toggleLoudnessNormalization}
                    className={`px-3 py-1 rounded-lg text-xs font-bold transition-all cursor-pointer ${
                      isLoudnessNormalizationEnabled
                        ? 'bg-emerald-500/20 text-emerald-300 border border-emerald-500/30'
                        : 'bg-white/10 hover:bg-white/20 text-zinc-400'
                    }`}
                  >
                    {isLoudnessNormalizationEnabled ? 'Enabled' : 'Bypassed'}
                  </button>
                </div>

                <div className="flex items-center justify-between py-1.5 border-b border-white/5">
                  <div>
                    <span className="text-zinc-300 font-medium">Auto-DJ Infinite Radio</span>
                    <p className="text-[10px] text-zinc-400">Automatically adds related tracks when queue ends</p>
                  </div>
                  <button
                    onClick={toggleAutoplay}
                    className={`px-3 py-1 rounded-lg text-xs font-bold transition-all cursor-pointer ${
                      isAutoplayEnabled
                        ? 'bg-cyan-500/20 text-cyan-300 border border-cyan-500/30'
                        : 'bg-white/10 hover:bg-white/20 text-zinc-400'
                    }`}
                  >
                    {isAutoplayEnabled ? 'Enabled' : 'Disabled'}
                  </button>
                </div>

                <div className="flex items-center justify-between py-1 border-b border-white/5">
                  <span className="text-zinc-300 font-medium">Media Keys & SMTC</span>
                  <span className="text-[11px] font-bold text-amber-400">Windows 10/11 Active</span>
                </div>

                <div className="flex items-center justify-between py-1">
                  <span className="text-zinc-300 font-medium">Local Database</span>
                  <span className="text-[11px] font-bold text-primary">SQLite (WAL 0ms Reads)</span>
                </div>
              </div>
            </div>

            {/* Section 3: Preferences & Reset */}
            <div className="space-y-3">
              <div className="flex items-center gap-2 text-xs font-bold uppercase tracking-wider text-zinc-300">
                <Sparkles className="w-4 h-4 text-purple-400" />
                <span>Preferences</span>
              </div>

              <div className="p-4 rounded-2xl bg-white/[0.04] border border-white/10 space-y-3 text-xs">
                <div className="flex flex-col gap-2">
                  <div className="flex items-center justify-between">
                    <span className="text-zinc-300 font-medium">Reset Recommendations</span>
                  </div>
                  <p className="text-[10px] text-zinc-400 leading-relaxed mb-1">
                    Want to hear different artists? Reset your initial choices and redo the onboarding setup.
                  </p>
                  <button
                    onClick={handleResetOnboarding}
                    className="w-full py-2.5 rounded-xl bg-purple-500/10 hover:bg-purple-500/20 border border-purple-500/20 text-purple-300 font-bold text-[11px] flex items-center justify-center gap-2 transition-all active:scale-[0.98] cursor-pointer"
                  >
                    <RefreshCcw className="w-3.5 h-3.5" />
                    <span>Redo Onboarding Setup</span>
                  </button>
                </div>
              </div>
            </div>

            {/* Section 4: Full Exit Application Button */}
            <div className="pt-2">
              <button
                onClick={handleExitApp}
                className="w-full py-3 rounded-2xl bg-red-500/10 hover:bg-red-500/20 border border-red-500/20 text-red-400 font-bold text-xs flex items-center justify-center gap-2 transition-all active:scale-[0.99] cursor-pointer"
              >
                <Power className="w-4 h-4" />
                <span>Quit MELØ Completely</span>
              </button>
            </div>
          </div>
        </motion.div>
      </div>
    </AnimatePresence>
  );
}
