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
  Layers,
  Radio,
  Zap,
  Server,
  Key,
  Globe,
  FolderOpen,
} from 'lucide-react';
import { useUIStore, ThemePalette, BackgroundStyle } from '../../store/useUIStore';
import { DEFAULT_EXTERNAL_LOSSLESS_URL } from '../../lib/externalLosslessAddon';
import { useAuthStore } from '../../store/useAuthStore';
import { useCloudSyncStore } from '../../store/useCloudSyncStore';
import { usePlayerStore, AudioProfile } from '../../store/usePlayerStore';
import { useNavigationStore } from '../../store/useNavigationStore';
import { sqliteGetSetting, sqliteSetSetting, isTauriEnvironment } from '../../lib/sqliteBridge';
import { APP_VERSION, checkDesktopForUpdates } from '../../lib/appUpdater';
import { PrivacyPolicyModal } from './PrivacyPolicyModal';
import { formatUsername, formatUsernameLive } from '../../lib/username';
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
    previewColors: ['#38bdf8', '#ec4899', '#a855f7'],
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

export const DESKTOP_TRANSITION_MODE_OPTIONS = [
  { id: 'off', label: 'Off' },
  { id: 'timed', label: 'Fade' },
  { id: 'osmosis', label: 'Osmosis' },
] as const;

/** Reusable Desktop Playback Transitions (Off | Fade | Osmosis) selector card. */
export function PlaybackTransitionsCard() {
  const {
    crossfadeDuration,
    setCrossfadeDuration,
    transitionMode,
    setTransitionMode,
  } = usePlayerStore();

  return (
    <div className="p-3.5 rounded-xl bg-white/5 border border-white/5 space-y-2.5">
      <div className="flex flex-col sm:flex-row sm:items-center justify-between gap-2">
        <div className="space-y-0.5">
          <span className="text-xs font-semibold text-white flex items-center gap-1.5">
            <Sparkles className="w-4 h-4 text-cyan-400" />
            Playback Transitions
          </span>
          <p className="text-[11px] text-zinc-400">
            {transitionMode === 'osmosis'
              ? 'Intelligent Osmosis analyzes tempo & album continuity for seamless fades.'
              : transitionMode === 'timed'
              ? `Fixed ${crossfadeDuration}s smooth overlap crossfade between songs.`
              : 'Clean instant track changes with zero overlap.'}
          </p>
        </div>
        <div className="flex items-center p-0.5 rounded-lg bg-black/40 border border-white/10 shrink-0">
          {DESKTOP_TRANSITION_MODE_OPTIONS.map((opt) => (
            <button
              key={opt.id}
              type="button"
              onClick={() => setTransitionMode(opt.id)}
              className={`px-2.5 py-1 rounded-md text-[11px] font-semibold transition-all cursor-pointer ${
                transitionMode === opt.id
                  ? opt.id === 'osmosis'
                    ? 'bg-cyan-500/25 text-cyan-200 border border-cyan-400/35'
                    : 'bg-white/15 text-white'
                  : 'text-zinc-400 hover:text-white'
              }`}
            >
              {opt.label}
            </button>
          ))}
        </div>
      </div>
      {transitionMode !== 'off' && (
        <div className="flex items-center justify-between pt-1 border-t border-white/5">
          <span className="text-[11px] text-zinc-400">Target Overlap Window</span>
          <div className="flex items-center gap-1.5">
            {[3, 5, 7, 10].map((sec) => (
              <button
                key={sec}
                type="button"
                onClick={() => setCrossfadeDuration(sec)}
                className={`px-2 py-0.5 rounded-md text-[11px] font-semibold transition-all cursor-pointer ${
                  crossfadeDuration === sec
                    ? 'bg-primary/25 text-amber-200 border border-primary/35'
                    : 'bg-white/5 text-zinc-400 hover:text-white'
                }`}
              >
                {sec}s
              </button>
            ))}
          </div>
        </div>
      )}
    </div>
  );
}

export function SettingsModal() {
  const { 
    isSettingsModalOpen, 
    closeSettingsModal,
    themePalette,
    setThemePalette,
    backgroundStyle,
    setBackgroundStyle,
    areAnimationsEnabled,
    setAreAnimationsEnabled,
    sponsorBlockEnabled,
    setSponsorBlockEnabled,
    externalLosslessUrl,
    setExternalLosslessUrl,
    externalLosslessQuality,
    setExternalLosslessQuality,
    flacDownloadPath,
    setFlacDownloadPath,
    idleScreensaverMinutes,
    setIdleScreensaverMinutes,
  } = useUIStore();
  const { user, updateUser } = useAuthStore();
  const {
    isSignedIn: isCloudSignedIn,
    email: cloudEmail,
    syncDirty: cloudDirty,
    lastSyncedAtMs: cloudLastSyncedAtMs,
    quota: cloudQuota,
    isSyncing: isCloudSyncing,
    statusHint: cloudStatusHint,
    openModal: openCloudSyncModal,
    syncNow: syncCloudNow,
    signOut: signOutCloud,
  } = useCloudSyncStore();
  const navigate = useNavigationStore(s => s.navigate);
  const {
    isLoudnessNormalizationEnabled,
    toggleLoudnessNormalization,
    isAutoplayEnabled,
    toggleAutoplay,
    preferredAudioProfile,
    setPreferredAudioProfile,
    strictSourceMode,
    setStrictSourceMode,
  } = usePlayerStore();
  const [closeToTray, setCloseToTray] = useState(false);
  const [isLoading, setIsLoading] = useState(true);

  // Audio Sources Settings
  const [providersStatus, setProvidersStatus] = useState<any>(null);
  const [isSyncingConfig, setIsSyncingConfig] = useState(false);
  const [losslessInput, setLosslessInput] = useState(externalLosslessUrl || '');
  const [isTestingAddon, setIsTestingAddon] = useState(false);
  const [addonTestResult, setAddonTestResult] = useState<{
    ok: boolean;
    name?: string;
    error?: string;
  } | null>(null);
  const [showPrivacyModal, setShowPrivacyModal] = useState(false);
  const [checkingUpdate, setCheckingUpdate] = useState(false);
  const [updateProgressPct, setUpdateProgressPct] = useState<number | null>(null);
  const [updateStatusText, setUpdateStatusText] = useState<string | null>(null);

  useEffect(() => {
    setLosslessInput(externalLosslessUrl || '');
  }, [externalLosslessUrl, isSettingsModalOpen]);

  const handleToggleSponsorBlock = async () => {
    const next = !sponsorBlockEnabled;
    setSponsorBlockEnabled(next);
    try {
      if (isTauriEnvironment()) {
        await sqliteSetSetting('melo_sponsorblock_enabled', String(next));
      }
    } catch {}
    toast.success(
      next ? 'Non-music section skipping enabled' : 'Non-music section skipping disabled'
    );
  };

  const handleSaveLosslessUrl = async (nextVal: string) => {
    const trimmed = nextVal.trim().replace(/\/+$/, '');
    setLosslessInput(trimmed);
    setExternalLosslessUrl(trimmed);
    setAddonTestResult(null);
    try {
      if (isTauriEnvironment()) {
        await sqliteSetSetting('melo_external_lossless_url', trimmed);
      }
    } catch {}
    if (!trimmed) {
      toast.info('External lossless server cleared');
    } else {
      toast.success('External lossless server saved');
    }
  };

  const handleTestLosslessConnection = async () => {
    const trimmed = losslessInput.trim().replace(/\/+$/, '');
    setLosslessInput(trimmed);
    if (!trimmed) {
      await handleSaveLosslessUrl('');
      return;
    }
    setIsTestingAddon(true);
    try {
      const { testExternalLosslessAddon } = await import('../../lib/externalLosslessAddon');
      const res = await testExternalLosslessAddon(trimmed);
      setAddonTestResult(res);
      if (res.ok) {
        setExternalLosslessUrl(trimmed);
        if (isTauriEnvironment()) {
          await sqliteSetSetting('melo_external_lossless_url', trimmed).catch(() => {});
        }
        toast.success(`Connected to ${res.name || 'Lossless Server'}`);
      } else {
        toast.error(res.error || 'Could not reach server');
      }
    } finally {
      setIsTestingAddon(false);
    }
  };

  useEffect(() => {
    async function loadAudioSourceSettings() {
      if (!isTauriEnvironment()) return;
      try {
        const pref = await sqliteGetSetting('preferred_audio_profile');
        if (pref && (pref === 'studio_hd' || pref === 'direct_320k')) {
          setPreferredAudioProfile(pref as AudioProfile);
        } else if (pref === 'lossless_flac') {
          setPreferredAudioProfile('studio_hd');
          await sqliteSetSetting('preferred_audio_profile', 'studio_hd');
        }

        const { invoke } = await import('@tauri-apps/api/core');
        const pStatus = await invoke<any>('get_providers_config_status').catch(() => null);
        if (pStatus) {
          setProvidersStatus(pStatus);
        }
      } catch {}
    }
    if (isSettingsModalOpen) {
      loadAudioSourceSettings();
    }
  }, [isSettingsModalOpen]);

  const handleSyncProvidersConfig = async () => {
    if (!isTauriEnvironment()) {
      toast.error('Desktop only');
      return;
    }
    setIsSyncingConfig(true);
    try {
      const { invoke } = await import('@tauri-apps/api/core');
      const res = await invoke<any>('sync_providers_config', {
        remoteUrl: null,
      });
      if (res) {
        setProvidersStatus(res);
        toast.success(`Music sources updated! (Version ${res.version})`);
      }
    } catch (e: any) {
      toast.info(`Music sources are up to date.`);
    } finally {
      setIsSyncingConfig(false);
    }
  };

  const handleSelectAudioProfile = async (profile: AudioProfile) => {
    setPreferredAudioProfile(profile);
    try {
      if (isTauriEnvironment()) {
        await sqliteSetSetting('preferred_audio_profile', profile);
      }
    } catch {}
    const labels: Record<AudioProfile, string> = {
      studio_hd: 'YouTube Music',
      direct_320k: 'JioSaavn',
    };
    toast.success(`Preferred music source set to ${labels[profile]}`);
  };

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
    toast.success(`Theme palette set to ${name}`);
  };

  const handleToggleAnimations = async (enabled: boolean) => {
    setAreAnimationsEnabled(enabled);
    try {
      if (isTauriEnvironment()) {
        await sqliteSetSetting('melo_animations_enabled', String(enabled));
      }
    } catch {}
    toast.success(
      enabled
        ? '3D Vinyl & Gramophone animations enabled'
        : 'Animations set to classic standard mode'
    );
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
        const clean = formatUsername(un);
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
    const clean = formatUsername(usernameInput).replace(/[^\p{L}\p{N}_.-]/gu, '');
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
      toast.success(`Username updated to ${clean}`);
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
            setCloseToTray(val === 'true');
          } else {
            setCloseToTray(false);
          }
        })
        .catch(() => {
          setCloseToTray(false);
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
          className="w-full max-w-lg max-w-[92vw] max-h-[85vh] flex flex-col overflow-hidden border rounded-3xl liquid-glass-card border-white/15 shadow-2xl bg-zinc-950/90"
          style={{
            WebkitBackdropFilter: 'blur(32px) saturate(140%)',
            backdropFilter: 'blur(32px) saturate(140%)',
          }}
        >
          {/* Header */}
          <div className="shrink-0 flex items-center justify-between px-5 sm:px-6 py-4 sm:py-5 border-b border-white/10">
            <div className="flex items-center gap-2.5">
              <div className="w-8 h-8 rounded-full flex items-center justify-center shrink-0">
                <img src="/logo.png" alt="MELØ" className="w-full h-full object-contain" />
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
          <div className="flex-1 min-h-0 p-5 sm:p-6 space-y-6 overflow-y-auto">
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
                    <input
                      type="text"
                      value={usernameInput}
                      onChange={(e) => setUsernameInput(formatUsernameLive(e.target.value))}
                      placeholder="Your_username"
                      maxLength={30}
                      className="w-full px-3.5 py-2.5 rounded-xl bg-black/40 border border-white/15 text-white text-xs font-medium placeholder-zinc-500 focus:outline-none focus:border-primary/50 focus:ring-1 focus:ring-primary/50 transition-all font-mono"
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
                      Active handle: <strong className="text-amber-300 font-mono">{currentUsername || 'listener'}</strong>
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
                              ? 'bg-white/10 border-white/30 text-white ring-1 ring-white/20'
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

                {/* Enhanced 3D & Gramophone Motion Toggle */}
                <div className="pt-3 border-t border-white/5 flex items-center justify-between gap-4">
                  <div>
                    <p className="text-sm font-semibold text-white">Enhanced 3D & Gramophone Motion</p>
                    <p className="text-xs text-zinc-400 mt-0.5">
                      3D vinyl card lift on hover and record-to-platter drop animation when opening Now Playing.
                    </p>
                  </div>
                  <button
                    type="button"
                    onClick={() => handleToggleAnimations(!areAnimationsEnabled)}
                    className={`px-3.5 py-1.5 rounded-xl text-xs font-bold transition-all cursor-pointer shrink-0 ${
                      areAnimationsEnabled
                        ? 'bg-primary text-zinc-950 shadow-md'
                        : 'bg-white/10 hover:bg-white/20 text-zinc-400'
                    }`}
                  >
                    {areAnimationsEnabled ? 'Enabled' : 'Classic Off'}
                  </button>
                </div>

                {/* Theme Palette Switcher (Only in Ambient Glow mode) */}
                {backgroundStyle === 'ambient' ? (
                <div className="pt-3 border-t border-white/5">
                  <div className="flex items-center justify-between mb-1">
                    <p className="text-sm font-semibold text-white">Color Palette & Accents</p>
                    <span className="text-[10px] text-zinc-400">
                      Syncs accents & theme palette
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
                              ? 'bg-white/10 border-white/30 text-white ring-1 ring-white/20'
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
                ) : (
                  <div className="pt-3 border-t border-white/5">
                    <div className="p-3.5 rounded-xl bg-white/[0.02] border border-white/5 flex items-start gap-2.5 text-zinc-400">
                      <Sparkles className="w-4 h-4 text-zinc-500 shrink-0 mt-0.5" />
                      <div className="text-xs space-y-1">
                        <p className="font-semibold text-zinc-300">Color Themes are exclusive to Ambient Glow</p>
                        <p className="text-[11px] text-zinc-500 leading-relaxed">
                          Minimalist Matte locks MELØ into clean zero-glow monochrome aesthetics. If you want to use different color themes or dynamic Album Chameleon, switch your background mode to{' '}
                          <button
                            type="button"
                            onClick={() => handleSelectBgStyle('ambient')}
                            className="text-zinc-300 hover:text-white underline font-semibold cursor-pointer"
                          >
                            Ambient Glow
                          </button>{' '}
                          above.
                        </p>
                      </div>
                    </div>
                  </div>
                )}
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
                        ? 'bg-white/10 border-white/30 text-white ring-1 ring-white/20'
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
                        ? 'bg-white/10 border-white/30 text-white ring-1 ring-white/20'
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

            {/* Section: Music Sources & Playback Quality */}
            <div className="space-y-3">
              <div className="flex items-center gap-2 text-xs font-bold uppercase tracking-wider text-zinc-300">
                <Radio className="w-4 h-4 text-emerald-400" />
                <span>Music Sources & Playback Quality</span>
              </div>

              <div className="p-4 rounded-2xl bg-white/[0.04] border border-white/10 space-y-4">
                {/* Preferred Music Service */}
                <div>
                  <div className="flex items-center justify-between mb-1">
                    <p className="text-sm font-semibold text-white">Preferred Music Service</p>
                    <span className="text-[10px] font-medium px-2.5 py-0.5 rounded-full bg-emerald-500/10 text-emerald-300 border border-emerald-500/20">
                      {preferredAudioProfile === 'studio_hd' ? 'YouTube Music' : 'JioSaavn'}
                    </span>
                  </div>
                  <p className="text-xs text-zinc-400 mb-2.5">
                    Choose which music service MELØ uses by default when you search and play songs.
                  </p>

                  <div className="grid grid-cols-1 sm:grid-cols-2 gap-3">
                    {/* YouTube Music */}
                    <div
                      onClick={() => handleSelectAudioProfile('studio_hd')}
                      className={`p-3.5 rounded-xl border cursor-pointer transition-all duration-200 flex flex-col justify-between gap-2 ${
                        preferredAudioProfile === 'studio_hd'
                          ? 'bg-emerald-500/15 border-emerald-500/40 text-white ring-1 ring-emerald-500/30'
                          : 'bg-white/5 border-white/5 text-zinc-400 hover:text-white hover:bg-white/10'
                      }`}
                    >
                      <div className="flex items-center justify-between">
                        <span className="text-xs font-bold text-white">YouTube Music</span>
                        {preferredAudioProfile === 'studio_hd' && <Check className="w-4 h-4 text-emerald-400" />}
                      </div>
                      <p className="text-[11px] text-zinc-400 leading-snug">
                        Instant song playback with high-definition audio and the widest selection of global music, covers, and remixes.
                      </p>
                    </div>

                    {/* JioSaavn */}
                    <div
                      onClick={() => handleSelectAudioProfile('direct_320k')}
                      className={`p-3.5 rounded-xl border cursor-pointer transition-all duration-200 flex flex-col justify-between gap-2 ${
                        preferredAudioProfile === 'direct_320k'
                          ? 'bg-emerald-500/15 border-emerald-500/40 text-white ring-1 ring-emerald-500/30'
                          : 'bg-white/5 border-white/5 text-zinc-400 hover:text-white hover:bg-white/10'
                      }`}
                    >
                      <div className="flex items-center justify-between">
                        <span className="text-xs font-bold text-white">JioSaavn</span>
                        {preferredAudioProfile === 'direct_320k' && <Check className="w-4 h-4 text-emerald-400" />}
                      </div>
                      <p className="text-[11px] text-zinc-400 leading-snug">
                        Original CD-quality 320 kbps audio with rich catalog coverage for Indian, Bollywood, and regional tracks.
                      </p>
                    </div>
                  </div>
                </div>

                {/* Keep Selected Source Toggle */}
                <div className="flex items-center justify-between p-3.5 rounded-xl bg-white/5 border border-white/5">
                  <div className="space-y-0.5">
                    <span className="text-xs font-semibold text-white flex items-center gap-1.5">
                      <ShieldCheck className="w-4 h-4 text-emerald-400" />
                      Keep Selected Source
                    </span>
                    <p className="text-[11px] text-zinc-400">
                      Plays exclusively from your preferred service without automatically switching to other platforms.
                    </p>
                  </div>
                  <button
                    type="button"
                    onClick={() => setStrictSourceMode(!strictSourceMode)}
                    className={`px-3 py-1.5 rounded-lg text-xs font-bold transition-all cursor-pointer ${
                      strictSourceMode
                        ? 'bg-emerald-500/20 text-emerald-300 border border-emerald-500/30'
                        : 'bg-white/10 hover:bg-white/20 text-zinc-400'
                    }`}
                  >
                    {strictSourceMode ? 'On' : 'Off'}
                  </button>
                </div>

                {/* Playback Transitions (Intelligent Osmosis) */}
                <PlaybackTransitionsCard />

                {/* Auto-Skip Non-Music Sections (SponsorBlock) */}
                <div className="flex items-center justify-between p-3.5 rounded-xl bg-white/5 border border-white/5">
                  <div className="space-y-0.5 pr-3">
                    <span className="text-xs font-semibold text-white flex items-center gap-1.5">
                      <Zap className="w-4 h-4 text-amber-400" />
                      Skip Non-Music Sections
                    </span>
                    <p className="text-[11px] text-zinc-400">
                      Automatically jumps past spoken intros, outros, and off-topic skits during playback.
                    </p>
                  </div>
                  <button
                    type="button"
                    onClick={handleToggleSponsorBlock}
                    className={`px-3 py-1.5 rounded-lg text-xs font-bold transition-all cursor-pointer shrink-0 ${
                      sponsorBlockEnabled
                        ? 'bg-emerald-500/20 text-emerald-300 border border-emerald-500/30'
                        : 'bg-white/10 hover:bg-white/20 text-zinc-400'
                    }`}
                  >
                    {sponsorBlockEnabled ? 'On' : 'Off'}
                  </button>
                </div>

                {/* External Lossless Server Addon */}
                <div className="p-3.5 rounded-xl bg-white/5 border border-white/5 space-y-2.5">
                  <div className="flex items-center justify-between gap-2">
                    <span className="text-xs font-semibold text-white flex items-center gap-1.5">
                      <Server className="w-4 h-4 text-cyan-400" />
                      External Lossless Server
                    </span>
                    {addonTestResult?.ok ? (
                      <span className="text-[10px] px-2 py-0.5 rounded-full bg-emerald-500/15 text-emerald-300 border border-emerald-500/25 font-medium">
                        Connected · {addonTestResult.name || 'Lossless'}
                      </span>
                    ) : externalLosslessUrl ? (
                      <span className="text-[10px] px-2 py-0.5 rounded-full bg-white/10 text-zinc-300 font-medium">
                        Configured
                      </span>
                    ) : null}
                  </div>
                  <p className="text-[11px] text-zinc-400">
                    Optional personal server address for lossless audio. Leave blank to use built-in sources automatically.
                  </p>
                  <div className="flex flex-col sm:flex-row gap-2">
                    <input
                      type="url"
                      value={losslessInput}
                      onChange={(e) => {
                        setLosslessInput(e.target.value);
                        setAddonTestResult(null);
                      }}
                      onBlur={() => {
                        if (losslessInput.trim() !== externalLosslessUrl) {
                          handleSaveLosslessUrl(losslessInput);
                        }
                      }}
                      placeholder="https://your-music-server.example"
                      className="flex-1 bg-black/40 border border-white/10 focus:border-cyan-400/50 rounded-xl px-3 py-2 text-xs text-white placeholder-zinc-500 outline-none transition-all"
                    />
                    <button
                      type="button"
                      disabled={isTestingAddon}
                      onClick={handleTestLosslessConnection}
                      className="px-3.5 py-2 rounded-xl bg-cyan-500/15 hover:bg-cyan-500/25 border border-cyan-500/30 text-cyan-300 text-xs font-bold transition-all cursor-pointer disabled:opacity-50 shrink-0"
                    >
                      {isTestingAddon ? 'Testing...' : 'Test Connection'}
                    </button>
                    {(losslessInput || externalLosslessUrl) && (
                      <button
                        type="button"
                        onClick={() => {
                          setLosslessInput('');
                          handleSaveLosslessUrl('');
                        }}
                        className="px-3 py-2 rounded-xl bg-white/5 hover:bg-white/10 text-zinc-400 hover:text-white text-xs font-semibold transition-all cursor-pointer shrink-0"
                      >
                        Clear
                      </button>
                    )}
                    {DEFAULT_EXTERNAL_LOSSLESS_URL &&
                      losslessInput.trim().replace(/\/+$/, '') !== DEFAULT_EXTERNAL_LOSSLESS_URL && (
                        <button
                          type="button"
                          onClick={() => handleSaveLosslessUrl(DEFAULT_EXTERNAL_LOSSLESS_URL)}
                          className="px-3 py-2 rounded-xl bg-white/5 hover:bg-white/10 text-cyan-300 hover:text-cyan-200 text-xs font-semibold transition-all cursor-pointer shrink-0"
                        >
                          Reset Default
                        </button>
                      )}
                  </div>
                  {addonTestResult && !addonTestResult.ok && (
                    <p className="text-[11px] text-rose-400">{addonTestResult.error}</p>
                  )}

                  {/* Lossless Server Quality Selector */}
                  <div className="pt-2 border-t border-white/5 flex items-center justify-between gap-3">
                    <div>
                      <span className="text-[11px] font-medium text-white">Audio Quality</span>
                      <p className="text-[10px] text-zinc-400">
                        Choose faster streaming or uncompressed audio when using your server
                      </p>
                    </div>
                    <div className="flex items-center p-0.5 rounded-lg bg-black/40 border border-white/10 shrink-0">
                      <button
                        type="button"
                        onClick={async () => {
                          setExternalLosslessQuality('HIGH');
                          const { clearExternalLosslessCache } = await import('../../lib/externalLosslessAddon');
                          clearExternalLosslessCache();
                        }}
                        className={`px-2.5 py-1 rounded-md text-[11px] font-medium transition-all cursor-pointer ${
                          externalLosslessQuality !== 'LOSSLESS'
                            ? 'bg-cyan-500/25 text-cyan-200 border border-cyan-400/30'
                            : 'text-zinc-400 hover:text-white'
                        }`}
                      >
                        High (Fast)
                      </button>
                      <button
                        type="button"
                        onClick={async () => {
                          setExternalLosslessQuality('LOSSLESS');
                          const { clearExternalLosslessCache } = await import('../../lib/externalLosslessAddon');
                          clearExternalLosslessCache();
                        }}
                        className={`px-2.5 py-1 rounded-md text-[11px] font-medium transition-all cursor-pointer ${
                          externalLosslessQuality === 'LOSSLESS'
                            ? 'bg-cyan-500/25 text-cyan-200 border border-cyan-400/30'
                            : 'text-zinc-400 hover:text-white'
                        }`}
                      >
                        Lossless (FLAC)
                      </button>
                    </div>
                  </div>

                  {/* Custom FLAC Download Folder */}
                  <div className="pt-2 border-t border-white/5 flex flex-col sm:flex-row sm:items-center justify-between gap-2.5">
                    <div className="min-w-0 flex-1">
                      <span className="text-[11px] font-medium text-white flex items-center gap-1.5">
                        <FolderOpen className="w-3.5 h-3.5 text-cyan-300 shrink-0" />
                        Download Folder
                      </span>
                      <p className="text-[10px] text-zinc-400 truncate mt-0.5" title={flacDownloadPath || 'Downloads\\MELØ FLAC'}>
                        {flacDownloadPath || 'Downloads\\MELØ FLAC'}
                      </p>
                    </div>
                    <div className="flex items-center gap-1.5 shrink-0">
                      <button
                        type="button"
                        onClick={async () => {
                          const { pickFlacDownloadFolder } = await import('../../lib/externalLosslessAddon');
                          const picked = await pickFlacDownloadFolder();
                          if (picked) {
                            setFlacDownloadPath(picked);
                            toast.success('FLAC download folder updated');
                          }
                        }}
                        className="px-2.5 py-1.5 rounded-lg bg-white/10 hover:bg-white/15 border border-white/10 text-[11px] font-medium text-white transition-colors cursor-pointer"
                      >
                        Change Folder
                      </button>
                      <button
                        type="button"
                        onClick={async () => {
                          const { openFlacFolder } = await import('../../lib/externalLosslessAddon');
                          await openFlacFolder(flacDownloadPath);
                        }}
                        className="px-2.5 py-1.5 rounded-lg bg-white/5 hover:bg-white/10 border border-white/10 text-[11px] font-medium text-zinc-300 hover:text-white transition-colors cursor-pointer"
                      >
                        Open
                      </button>
                      {flacDownloadPath && (
                        <button
                          type="button"
                          onClick={() => {
                            setFlacDownloadPath(null);
                            toast.info('Reset to default Downloads folder');
                          }}
                          title="Reset to default Downloads folder"
                          className="p-1.5 rounded-lg bg-white/5 hover:bg-white/10 text-zinc-400 hover:text-white transition-colors cursor-pointer"
                        >
                          <X className="w-3 h-3" />
                        </button>
                      )}
                    </div>
                  </div>
                </div>

                {/* Automatic Updates */}
                <div className="pt-3 border-t border-white/5 space-y-2.5">
                  <div className="flex items-center justify-between">
                    <div>
                      <p className="text-xs font-semibold text-white flex items-center gap-1.5">
                        <Globe className="w-3.5 h-3.5 text-blue-400" />
                        Music Service Updates
                      </p>
                      <p className="text-[11px] text-zinc-400 mt-0.5">
                        MELØ keeps streaming connections up to date automatically in the background.
                      </p>
                    </div>
                    {providersStatus && (
                      <span className="text-[10px] px-2 py-0.5 rounded-full bg-blue-500/20 text-blue-300 font-medium">
                        Version {providersStatus.version}
                      </span>
                    )}
                  </div>
                  <div className="flex justify-end">
                    <button
                      type="button"
                      onClick={handleSyncProvidersConfig}
                      disabled={isSyncingConfig}
                      className="px-4 py-2 rounded-xl bg-blue-500/20 hover:bg-blue-500/30 border border-blue-500/40 text-blue-300 text-xs font-bold flex items-center gap-2 transition-all cursor-pointer disabled:opacity-50"
                    >
                      <RefreshCcw className={`w-3.5 h-3.5 ${isSyncingConfig ? 'animate-spin' : ''}`} />
                      <span>{isSyncingConfig ? 'Checking...' : 'Check for Updates'}</span>
                    </button>
                  </div>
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
                  <span className="text-zinc-300 font-medium">Audio DSP & Core</span>
                  <span className="text-[11px] font-bold text-primary flex items-center gap-1">
                    <Check className="w-3 h-3"/>
                    WebAudio DSP + Rust Core (320kbps)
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
                  <span className="text-zinc-300 font-medium">Media Keys</span>
                  <span className="text-[11px] font-bold text-amber-400">Hardware Controls Active</span>
                </div>

                <div className="flex items-center justify-between py-1">
                  <span className="text-zinc-300 font-medium">Library Storage</span>
                  <span className="text-[11px] font-bold text-primary">Instant On-Device Library</span>
                </div>
              </div>
            </div>

            {/* Section 3: Preferences & Reset */}
            <div className="space-y-3">
              <div className="flex items-center gap-2 text-xs font-bold uppercase tracking-wider text-zinc-300">
                <Sparkles className="w-4 h-4 text-purple-400" />
                <span>Preferences</span>
              </div>

              <div className="p-4 rounded-2xl bg-white/[0.04] border border-white/10 space-y-4 text-xs">
                {/* Auto-Idle Cinema Screensaver */}
                <div className="flex flex-col gap-2">
                  <div className="flex items-center justify-between">
                    <span className="text-zinc-300 font-medium">Auto-Idle Cinema Screensaver</span>
                    <span className="text-[10px] text-zinc-400">
                      {idleScreensaverMinutes === 0 ? 'Disabled' : `After ${idleScreensaverMinutes} min`}
                    </span>
                  </div>
                  <p className="text-[10px] text-zinc-400 leading-relaxed">
                    Automatically enter borderless Living Cover Cinema when music plays while idle.
                  </p>
                  <div className="grid grid-cols-3 gap-1.5">
                    {([0, 2, 5] as const).map((mins) => (
                      <button
                        key={mins}
                        type="button"
                        onClick={() => setIdleScreensaverMinutes(mins)}
                        className={`py-1.5 rounded-xl font-semibold text-[11px] border transition-all cursor-pointer ${
                          idleScreensaverMinutes === mins
                            ? 'bg-purple-500/25 border-purple-400/50 text-white'
                            : 'bg-white/[0.03] border-white/10 text-zinc-400 hover:text-zinc-200 hover:bg-white/[0.06]'
                        }`}
                      >
                        {mins === 0 ? 'Off' : `${mins} min`}
                      </button>
                    ))}
                  </div>
                </div>

                <div className="flex flex-col gap-2 pt-3 border-t border-white/10">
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

            {/* Section 4: Cloud Sync */}
            <div className="space-y-3">
              <div className="flex items-center gap-2 text-xs font-bold uppercase tracking-wider text-zinc-300">
                <Cloud className="w-4 h-4 text-cyan-400" />
                <span>Cloud Sync</span>
              </div>

              <div className="p-4 rounded-2xl bg-white/[0.04] border border-white/10 space-y-4 text-xs">
                <div className="flex flex-col gap-2.5">
                  <div className="flex items-center justify-between">
                    <span className="text-zinc-300 font-medium">MELØ Cloud Sync</span>
                    <span
                      className={`text-[10px] font-semibold px-2 py-0.5 rounded-full border ${
                        isCloudSignedIn
                          ? 'text-emerald-300 bg-emerald-500/10 border-emerald-500/20'
                          : 'text-amber-400 bg-amber-500/10 border-amber-500/20'
                      }`}
                    >
                      {isCloudSignedIn ? 'Connected' : 'Optional'}
                    </span>
                  </div>
                  <p className="text-[10px] text-zinc-400 leading-relaxed">
                    {isCloudSignedIn
                      ? `Signed in as ${cloudEmail}${cloudLastSyncedAtMs ? ` · Last synced ${new Date(cloudLastSyncedAtMs).toLocaleTimeString([], { hour: '2-digit', minute: '2-digit' })}` : ''}${cloudDirty ? ' · Unsynced changes' : ''}`
                      : 'Your favorites, followed artists, playlists, music taste, and lyric styles stay saved on this device. Optionally sign in to sync across Desktop and Android.'}
                  </p>
                  {isCloudSignedIn && cloudQuota && (
                    <p className="text-[10px] text-zinc-500">
                      Manual syncs remaining today: {cloudQuota.manualRemaining}/{cloudQuota.manualLimit}
                    </p>
                  )}
                  {cloudStatusHint && (
                    <p className="text-[10px] text-cyan-300/90">{cloudStatusHint}</p>
                  )}
                  <div className="flex flex-wrap items-center gap-2">
                    {isCloudSignedIn && (
                      <button
                        type="button"
                        disabled={isCloudSyncing}
                        onClick={async () => {
                          const r = await syncCloudNow();
                          if (r.ok) toast.success('Library synced across devices');
                          else if (r.error) toast.info(r.error);
                        }}
                        className="flex-1 min-w-[110px] py-2.5 rounded-xl bg-cyan-500/20 hover:bg-cyan-500/30 border border-cyan-400/30 text-cyan-100 font-semibold text-xs flex items-center justify-center gap-2 transition-all cursor-pointer disabled:opacity-50"
                      >
                        <RefreshCcw className={`w-3.5 h-3.5 ${isCloudSyncing ? 'animate-spin' : ''}`} />
                        <span>{isCloudSyncing ? 'Syncing...' : 'Sync Now'}</span>
                      </button>
                    )}
                    <button
                      type="button"
                      onClick={() => {
                        closeSettingsModal();
                        openCloudSyncModal();
                      }}
                      className="flex-1 min-w-[150px] py-2.5 rounded-xl bg-white/10 hover:bg-white/15 border border-white/20 text-white font-semibold text-xs flex items-center justify-center gap-2 transition-all active:scale-[0.98] cursor-pointer shadow-sm"
                    >
                      <Cloud className="w-4 h-4 text-cyan-400" />
                      <span>{isCloudSignedIn ? 'Manage Account & Recovery' : 'Sign In / Create Account'}</span>
                    </button>
                    {isCloudSignedIn && (
                      <button
                        type="button"
                        onClick={async () => {
                          await signOutCloud();
                          toast.success('Signed out of MELØ Cloud Sync');
                        }}
                        className="px-3.5 py-2.5 rounded-xl bg-rose-500/10 hover:bg-rose-500/20 border border-rose-400/25 text-rose-300 font-semibold text-xs transition-all cursor-pointer"
                      >
                        Sign Out
                      </button>
                    )}
                  </div>
                </div>
              </div>
            </div>

            {/* Section 5: Updates, Privacy & About */}
            <div className="space-y-3">
              <div className="flex items-center gap-2 text-xs font-bold uppercase tracking-wider text-zinc-300">
                <Info className="w-4 h-4 text-zinc-300" />
                <span>About MELØ</span>
              </div>

              <div className="p-4 rounded-2xl bg-white/[0.04] border border-white/10 space-y-3 text-xs">
                <div className="flex items-center justify-between">
                  <span className="text-white font-semibold">MELØ v{APP_VERSION}</span>
                  <span className="text-[10px] text-zinc-400">Desktop</span>
                </div>
                {updateStatusText && (
                  <p className="text-[11px] text-cyan-300/90">
                    {updateStatusText}
                    {updateProgressPct !== null ? ` (${updateProgressPct}%)` : ''}
                  </p>
                )}
                <div className="flex flex-wrap items-center gap-2">
                  <button
                    type="button"
                    disabled={checkingUpdate}
                    onClick={async () => {
                      setCheckingUpdate(true);
                      setUpdateStatusText('Checking for updates...');
                      setUpdateProgressPct(null);
                      try {
                        const res = await checkDesktopForUpdates({ manual: true });
                        if (!res.available) {
                          setUpdateStatusText(`You are on the latest version (v${APP_VERSION}).`);
                          toast.success(`MELØ v${APP_VERSION} is up to date`);
                        } else {
                          setUpdateStatusText(`Downloading MELØ v${res.version || ''}...`);
                          await res.install((pct) => {
                            setUpdateProgressPct(pct);
                          });
                        }
                      } catch {
                        setUpdateStatusText('Could not check for updates right now.');
                        toast.error('Could not check for updates right now.');
                      } finally {
                        setCheckingUpdate(false);
                      }
                    }}
                    className="flex-1 min-w-[140px] py-2.5 rounded-xl bg-white/10 hover:bg-white/15 border border-white/15 text-white font-semibold text-xs flex items-center justify-center gap-2 transition-all cursor-pointer disabled:opacity-50"
                  >
                    <RefreshCcw className={`w-3.5 h-3.5 ${checkingUpdate ? 'animate-spin' : ''}`} />
                    <span>{checkingUpdate ? 'Checking...' : 'Check for Updates'}</span>
                  </button>
                  <button
                    type="button"
                    onClick={() => setShowPrivacyModal(true)}
                    className="flex-1 min-w-[140px] py-2.5 rounded-xl bg-white/[0.06] hover:bg-white/12 border border-white/15 text-zinc-200 font-semibold text-xs flex items-center justify-center gap-2 transition-all cursor-pointer"
                  >
                    <ShieldCheck className="w-3.5 h-3.5 text-zinc-300" />
                    <span>Privacy &amp; Terms</span>
                  </button>
                </div>
              </div>
            </div>

            {/* Section 6: Full Exit Application Button */}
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
      <PrivacyPolicyModal
        isOpen={showPrivacyModal}
        isGate={false}
        onClose={() => setShowPrivacyModal(false)}
      />
    </AnimatePresence>
  );
}
