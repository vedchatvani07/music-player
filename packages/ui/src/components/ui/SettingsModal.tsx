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
  Globe
} from 'lucide-react';
import { useUIStore, ThemePalette, BackgroundStyle } from '../../store/useUIStore';
import { useAuthStore } from '../../store/useAuthStore';
import { usePlayerStore, AudioProfile } from '../../store/usePlayerStore';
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

export function SettingsModal() {
  const { 
    isSettingsModalOpen, 
    closeSettingsModal,
    themePalette,
    setThemePalette,
    backgroundStyle,
    setBackgroundStyle,
    areAnimationsEnabled,
    setAreAnimationsEnabled
  } = useUIStore();
  const { user, updateUser } = useAuthStore();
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
  const [closeToTray, setCloseToTray] = useState(true);
  const [isLoading, setIsLoading] = useState(true);

  // Audio Sources & Modular Provider Settings
  const [youtubeCookiesPath, setYoutubeCookiesPath] = useState('');
  const [remoteConfigUrl, setRemoteConfigUrl] = useState('');
  const [providersStatus, setProvidersStatus] = useState<any>(null);
  const [isSyncingConfig, setIsSyncingConfig] = useState(false);
  const [qobuzToken, setQobuzToken] = useState('');
  const [qobuzApiUrl, setQobuzApiUrl] = useState('');
  const [hifiApiUrl, setHifiApiUrl] = useState('');
  const [deezerArl, setDeezerArl] = useState('');
  const [personalServerType, setPersonalServerType] = useState<'subsonic' | 'jellyfin'>('subsonic');
  const [personalServerUrl, setPersonalServerUrl] = useState('');
  const [personalServerUser, setPersonalServerUser] = useState('');
  const [personalServerPass, setPersonalServerPass] = useState('');

  const [isTestingLossless, setIsTestingLossless] = useState(false);
  const [isTestingDeezer, setIsTestingDeezer] = useState(false);
  const [isTestingPersonal, setIsTestingPersonal] = useState(false);
  const [isSavingSources, setIsSavingSources] = useState(false);

  useEffect(() => {
    async function loadAudioSourceSettings() {
      if (!isTauriEnvironment()) return;
      try {
        const pref = await sqliteGetSetting('preferred_audio_profile');
        if (pref && (pref === 'studio_hd' || pref === 'direct_320k' || pref === 'lossless_flac')) {
          setPreferredAudioProfile(pref as AudioProfile);
        }
        const ytCookies = await sqliteGetSetting('youtube_cookies_path');
        if (ytCookies) setYoutubeCookiesPath(ytCookies);
        const qToken = await sqliteGetSetting('lossless_qobuz_token');
        if (qToken) setQobuzToken(qToken);
        const qApi = await sqliteGetSetting('lossless_qobuz_api_url');
        if (qApi) setQobuzApiUrl(qApi);
        const hApi = await sqliteGetSetting('lossless_hifi_api_url');
        if (hApi) setHifiApiUrl(hApi);
        const dArl = await sqliteGetSetting('deezer_arl_cookie');
        if (dArl) setDeezerArl(dArl);
        const sType = await sqliteGetSetting('personal_server_type');
        if (sType === 'subsonic' || sType === 'jellyfin') setPersonalServerType(sType);
        const sUrl = await sqliteGetSetting('personal_server_url');
        if (sUrl) setPersonalServerUrl(sUrl);
        const sUser = await sqliteGetSetting('personal_server_user');
        if (sUser) setPersonalServerUser(sUser);
        const sPass = await sqliteGetSetting('personal_server_pass');
        if (sPass) setPersonalServerPass(sPass);

        const { invoke } = await import('@tauri-apps/api/core');
        const pStatus = await invoke<any>('get_providers_config_status').catch(() => null);
        if (pStatus) {
          setProvidersStatus(pStatus);
          if (pStatus.remoteUrl) setRemoteConfigUrl(pStatus.remoteUrl);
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
        remoteUrl: remoteConfigUrl.trim() || null,
      });
      if (res) {
        setProvidersStatus(res);
        toast.success(`Providers manifest updated to v${res.version}! Active client: ${res.activeYouTubeClients?.[0] || 'IOS'}`);
      }
    } catch (e: any) {
      toast.error(`Failed to sync providers config: ${e?.message || e}`);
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
      studio_hd: 'Studio HD (InnerTube Fast-Path)',
      direct_320k: 'Direct 320k (JioSaavn AAC)',
      lossless_flac: 'Hi-Fi Lossless (16/24-bit FLAC)',
    };
    toast.success(`Default audio profile set to ${labels[profile]}!`);
  };

  const handleSaveAudioSourceCredentials = async () => {
    setIsSavingSources(true);
    try {
      if (isTauriEnvironment()) {
        await sqliteSetSetting('youtube_cookies_path', youtubeCookiesPath.trim());
        await sqliteSetSetting('lossless_qobuz_token', qobuzToken.trim());
        await sqliteSetSetting('lossless_qobuz_api_url', qobuzApiUrl.trim());
        await sqliteSetSetting('lossless_hifi_api_url', hifiApiUrl.trim());
        await sqliteSetSetting('deezer_arl_cookie', deezerArl.trim());
        await sqliteSetSetting('personal_server_type', personalServerType);
        await sqliteSetSetting('personal_server_url', personalServerUrl.trim());
        await sqliteSetSetting('personal_server_user', personalServerUser.trim());
        await sqliteSetSetting('personal_server_pass', personalServerPass.trim());
      }
      toast.success('Audio sources & credentials saved successfully!');
    } catch (e: any) {
      toast.error(`Failed to save audio credentials: ${e?.message || e}`);
    } finally {
      setIsSavingSources(false);
    }
  };

  const handleTestLossless = async () => {
    if (!isTauriEnvironment()) {
      toast.error('Testing providers is supported on Desktop only');
      return;
    }
    setIsTestingLossless(true);
    try {
      const { invoke } = await import('@tauri-apps/api/core');
      const res = await invoke<any>('test_lossless_provider', {
        qobuzToken: qobuzToken.trim() || null,
        qobuzApiUrl: qobuzApiUrl.trim() || null,
        hifiApiUrl: hifiApiUrl.trim() || null,
      });
      if (res && res.success) {
        toast.success(`Lossless Connection: ${res.message || 'Connected to Hi-Fi endpoint'}`);
      } else {
        toast.error(`Lossless Test: ${res?.message || 'Failed to connect'}`);
      }
    } catch (e: any) {
      toast.error(`Lossless Test failed: ${e?.message || e}`);
    } finally {
      setIsTestingLossless(false);
    }
  };

  const handleTestDeezer = async () => {
    if (!deezerArl.trim()) {
      toast.error('Please enter an ARL cookie');
      return;
    }
    if (!isTauriEnvironment()) {
      toast.error('Desktop only');
      return;
    }
    setIsTestingDeezer(true);
    try {
      const { invoke } = await import('@tauri-apps/api/core');
      const res = await invoke<any>('test_deezer_arl', { arl: deezerArl.trim() });
      if (res && res.valid) {
        toast.success(`Deezer Verified: ${res.user_name || 'User'} (${res.plan || 'Plan'}) - HiFi: ${res.is_hifi ? 'Yes (FLAC 1411k)' : 'No (128k)'}`);
      } else {
        toast.error(`Deezer Verification failed: ${res?.message || 'Invalid ARL'}`);
      }
    } catch (e: any) {
      toast.error(`Deezer test error: ${e?.message || e}`);
    } finally {
      setIsTestingDeezer(false);
    }
  };

  const handleTestPersonalServer = async () => {
    if (!personalServerUrl.trim()) {
      toast.error('Please enter server URL');
      return;
    }
    if (!isTauriEnvironment()) {
      toast.error('Desktop only');
      return;
    }
    setIsTestingPersonal(true);
    try {
      const { invoke } = await import('@tauri-apps/api/core');
      const res = await invoke<any>('test_personal_server', {
        serverType: personalServerType,
        url: personalServerUrl.trim(),
        username: personalServerUser.trim() || null,
        passwordOrToken: personalServerPass.trim() || null,
      });
      if (res && res.success) {
        toast.success(`Server Connected: ${res.server_name || personalServerType} (${res.track_count ? `${res.track_count} tracks` : 'Connected'})`);
      } else {
        toast.error(`Server Connection failed: ${res?.message || 'Unreachable'}`);
      }
    } catch (e: any) {
      toast.error(`Server test error: ${e?.message || e}`);
    } finally {
      setIsTestingPersonal(false);
    }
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
    toast.success(`Theme palette set to ${name}! ✨`);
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
        ? '3D Vinyl & Gramophone animations enabled ✨'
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
      toast.success(`Username updated to ${clean}! 🎉`);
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
                    <input
                      type="text"
                      value={usernameInput}
                      onChange={(e) => setUsernameInput(e.target.value.replace(/^@/, ''))}
                      placeholder="your_username"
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

            {/* Section: Audio Sources & Quality Profiles */}
            <div className="space-y-3">
              <div className="flex items-center gap-2 text-xs font-bold uppercase tracking-wider text-zinc-300">
                <Radio className="w-4 h-4 text-emerald-400" />
                <span>Audio Sources & Quality Profiles</span>
              </div>

              <div className="p-4 rounded-2xl bg-white/[0.04] border border-white/10 space-y-4">
                {/* Preferred Audio Quality Tier */}
                <div>
                  <div className="flex items-center justify-between mb-1">
                    <p className="text-sm font-semibold text-white">Default Audio Stream Priority</p>
                    <span className="text-[10px] font-mono px-2 py-0.5 rounded-full bg-emerald-500/10 text-emerald-300 border border-emerald-500/20">
                      {preferredAudioProfile === 'studio_hd' ? 'Studio HD (Default)' : preferredAudioProfile === 'direct_320k' ? 'Direct 320k' : 'Hi-Fi FLAC'}
                    </span>
                  </div>
                  <p className="text-xs text-zinc-400 mb-2.5">
                    Choose which audio pipeline resolves first when songs are selected.
                  </p>

                  <div className="grid grid-cols-1 sm:grid-cols-3 gap-2">
                    {/* Studio HD */}
                    <div
                      onClick={() => handleSelectAudioProfile('studio_hd')}
                      className={`p-3 rounded-xl border cursor-pointer transition-all duration-200 flex flex-col justify-between gap-1.5 ${
                        preferredAudioProfile === 'studio_hd'
                          ? 'bg-emerald-500/15 border-emerald-500/40 text-white ring-1 ring-emerald-500/30'
                          : 'bg-white/5 border-white/5 text-zinc-400 hover:text-white hover:bg-white/10'
                      }`}
                    >
                      <div className="flex items-center justify-between">
                        <span className="text-xs font-bold text-white">Studio HD</span>
                        {preferredAudioProfile === 'studio_hd' && <Check className="w-3.5 h-3.5 text-emerald-400" />}
                      </div>
                      <p className="text-[10px] text-zinc-400 leading-snug">
                        YouTube InnerTube ~0.3s fast-path with instant JioSaavn failover.
                      </p>
                    </div>

                    {/* Direct 320k */}
                    <div
                      onClick={() => handleSelectAudioProfile('direct_320k')}
                      className={`p-3 rounded-xl border cursor-pointer transition-all duration-200 flex flex-col justify-between gap-1.5 ${
                        preferredAudioProfile === 'direct_320k'
                          ? 'bg-emerald-500/15 border-emerald-500/40 text-white ring-1 ring-emerald-500/30'
                          : 'bg-white/5 border-white/5 text-zinc-400 hover:text-white hover:bg-white/10'
                      }`}
                    >
                      <div className="flex items-center justify-between">
                        <span className="text-xs font-bold text-white">Direct 320k</span>
                        {preferredAudioProfile === 'direct_320k' && <Check className="w-3.5 h-3.5 text-emerald-400" />}
                      </div>
                      <p className="text-[10px] text-zinc-400 leading-snug">
                        Direct 320kbps AAC via JioSaavn DES with zero compression.
                      </p>
                    </div>

                    {/* Hi-Fi Lossless */}
                    <div
                      onClick={() => handleSelectAudioProfile('lossless_flac')}
                      className={`p-3 rounded-xl border cursor-pointer transition-all duration-200 flex flex-col justify-between gap-1.5 ${
                        preferredAudioProfile === 'lossless_flac'
                          ? 'bg-emerald-500/15 border-emerald-500/40 text-white ring-1 ring-emerald-500/30'
                          : 'bg-white/5 border-white/5 text-zinc-400 hover:text-white hover:bg-white/10'
                      }`}
                    >
                      <div className="flex items-center justify-between">
                        <span className="text-xs font-bold text-white">Lossless Hi-Fi</span>
                        {preferredAudioProfile === 'lossless_flac' && <Check className="w-3.5 h-3.5 text-emerald-400" />}
                      </div>
                      <p className="text-[10px] text-zinc-400 leading-snug">
                        16/24-bit Studio FLAC from Qobuz, Tidal, or personal server.
                      </p>
                    </div>
                  </div>
                </div>

                {/* Strict Source Mode Toggle */}
                <div className="flex items-center justify-between p-3 rounded-xl bg-white/5 border border-white/5">
                  <div className="space-y-0.5">
                    <span className="text-xs font-semibold text-white flex items-center gap-1.5">
                      <ShieldCheck className="w-3.5 h-3.5 text-emerald-400" />
                      Strict Source Mode
                    </span>
                    <p className="text-[10px] text-zinc-400">
                      Stay strictly on your selected source profile without silent failover.
                    </p>
                  </div>
                  <button
                    type="button"
                    onClick={() => setStrictSourceMode(!strictSourceMode)}
                    className={`px-3 py-1 rounded-lg text-xs font-bold transition-all cursor-pointer ${
                      strictSourceMode
                        ? 'bg-emerald-500/20 text-emerald-300 border border-emerald-500/30'
                        : 'bg-white/10 hover:bg-white/20 text-zinc-400'
                    }`}
                  >
                    {strictSourceMode ? 'Active (Strict)' : 'Failover Allowed'}
                  </button>
                </div>

                {/* Dynamic Remote Providers Manifest (providers.json) */}
                <div className="pt-3 border-t border-white/5 space-y-2">
                  <div className="flex items-center justify-between">
                    <p className="text-xs font-semibold text-white flex items-center gap-1.5">
                      <Globe className="w-3.5 h-3.5 text-blue-400" />
                      Remote Source Auto-Update (providers.json)
                    </p>
                    {providersStatus && (
                      <span className="text-[10px] px-2 py-0.5 rounded-full bg-blue-500/20 text-blue-300 font-mono">
                        v{providersStatus.version} • {providersStatus.activeYouTubeClients?.[0] || 'IOS'} #1
                      </span>
                    )}
                  </div>
                  <p className="text-[10px] text-zinc-400">
                    Active InnerTube Ladder: <span className="text-zinc-200 font-mono">{providersStatus?.activeYouTubeClients?.join(' → ') || 'IOS → VISIONOS → TVHTML5 → ANDROID_VR'}</span>
                  </p>
                  <div className="flex gap-2">
                    <input
                      type="text"
                      value={remoteConfigUrl}
                      onChange={(e) => setRemoteConfigUrl(e.target.value)}
                      placeholder="Remote providers.json URL (e.g. raw GitHub URL)"
                      className="flex-1 px-3 py-2 rounded-xl bg-black/40 border border-white/10 text-white text-xs font-mono placeholder-zinc-500 focus:outline-none focus:border-blue-500/50"
                    />
                    <button
                      type="button"
                      onClick={handleSyncProvidersConfig}
                      disabled={isSyncingConfig}
                      className="px-3 py-2 rounded-xl bg-blue-500/20 hover:bg-blue-500/30 border border-blue-500/40 text-blue-300 text-xs font-bold flex items-center gap-1.5 transition-all cursor-pointer disabled:opacity-50"
                    >
                      {isSyncingConfig ? <RefreshCcw className="w-3.5 h-3.5 animate-spin" /> : <RefreshCcw className="w-3.5 h-3.5" />}
                      <span>Sync Now</span>
                    </button>
                  </div>
                </div>

                {/* YouTube Cookies Path */}
                <div className="pt-3 border-t border-white/5 space-y-1.5">
                  <div className="flex items-center justify-between">
                    <p className="text-xs font-semibold text-white">YouTube Cookies File / Header (Optional)</p>
                    <span className="text-[10px] text-zinc-500">Bypasses age & rate limits</span>
                  </div>
                  <input
                    type="text"
                    value={youtubeCookiesPath}
                    onChange={(e) => setYoutubeCookiesPath(e.target.value)}
                    placeholder="C:\path\to\cookies.txt or raw cookie header"
                    className="w-full px-3 py-2 rounded-xl bg-black/40 border border-white/10 text-white text-xs font-mono placeholder-zinc-500 focus:outline-none focus:border-emerald-500/50"
                  />
                </div>

                {/* Lossless FLAC Tier (Qobuz / Hi-Fi API) */}
                <div className="pt-3 border-t border-white/5 space-y-2">
                  <div className="flex items-center justify-between">
                    <p className="text-xs font-semibold text-white flex items-center gap-1.5">
                      <Sparkles className="w-3 h-3 text-cyan-400" />
                      Lossless FLAC Streamer Endpoint
                    </p>
                    <button
                      type="button"
                      onClick={handleTestLossless}
                      disabled={isTestingLossless}
                      className="px-2.5 py-1 rounded-lg bg-cyan-500/10 hover:bg-cyan-500/20 text-cyan-300 text-[10px] font-bold border border-cyan-500/20 transition-all cursor-pointer"
                    >
                      {isTestingLossless ? 'Testing...' : 'Test Hi-Fi Connection'}
                    </button>
                  </div>
                  <div className="grid grid-cols-1 sm:grid-cols-2 gap-2">
                    <input
                      type="text"
                      value={hifiApiUrl}
                      onChange={(e) => setHifiApiUrl(e.target.value)}
                      placeholder="Hi-Fi / Tidal API Endpoint URL"
                      className="w-full px-3 py-2 rounded-xl bg-black/40 border border-white/10 text-white text-xs font-mono placeholder-zinc-500 focus:outline-none focus:border-cyan-500/50"
                    />
                    <input
                      type="password"
                      value={qobuzToken}
                      onChange={(e) => setQobuzToken(e.target.value)}
                      placeholder="Qobuz User Auth Token"
                      className="w-full px-3 py-2 rounded-xl bg-black/40 border border-white/10 text-white text-xs font-mono placeholder-zinc-500 focus:outline-none focus:border-cyan-500/50"
                    />
                  </div>
                </div>

                {/* Deezer HiFi (ARL Cookie) */}
                <div className="pt-3 border-t border-white/5 space-y-2">
                  <div className="flex items-center justify-between">
                    <p className="text-xs font-semibold text-white flex items-center gap-1.5">
                      <Key className="w-3 h-3 text-amber-400" />
                      Deezer HiFi (ARL Cookie)
                    </p>
                    <button
                      type="button"
                      onClick={handleTestDeezer}
                      disabled={isTestingDeezer}
                      className="px-2.5 py-1 rounded-lg bg-amber-500/10 hover:bg-amber-500/20 text-amber-300 text-[10px] font-bold border border-amber-500/20 transition-all cursor-pointer"
                    >
                      {isTestingDeezer ? 'Testing...' : 'Verify ARL'}
                    </button>
                  </div>
                  <input
                    type="password"
                    value={deezerArl}
                    onChange={(e) => setDeezerArl(e.target.value)}
                    placeholder="Enter Deezer arl cookie (192-char hex string)"
                    className="w-full px-3 py-2 rounded-xl bg-black/40 border border-white/10 text-white text-xs font-mono placeholder-zinc-500 focus:outline-none focus:border-amber-500/50"
                  />
                </div>

                {/* Personal Server (Navidrome / Subsonic / Jellyfin) */}
                <div className="pt-3 border-t border-white/5 space-y-2">
                  <div className="flex items-center justify-between">
                    <p className="text-xs font-semibold text-white flex items-center gap-1.5">
                      <Server className="w-3 h-3 text-purple-400" />
                      Personal Hi-Fi Server (Navidrome / Jellyfin)
                    </p>
                    <button
                      type="button"
                      onClick={handleTestPersonalServer}
                      disabled={isTestingPersonal}
                      className="px-2.5 py-1 rounded-lg bg-purple-500/10 hover:bg-purple-500/20 text-purple-300 text-[10px] font-bold border border-purple-500/20 transition-all cursor-pointer"
                    >
                      {isTestingPersonal ? 'Testing...' : 'Test Server'}
                    </button>
                  </div>
                  <div className="grid grid-cols-1 sm:grid-cols-3 gap-2">
                    <select
                      value={personalServerType}
                      onChange={(e) => setPersonalServerType(e.target.value as any)}
                      className="px-3 py-2 rounded-xl bg-black/40 border border-white/10 text-white text-xs font-medium focus:outline-none"
                    >
                      <option value="subsonic">Subsonic / Navidrome</option>
                      <option value="jellyfin">Jellyfin</option>
                    </select>
                    <input
                      type="text"
                      value={personalServerUrl}
                      onChange={(e) => setPersonalServerUrl(e.target.value)}
                      placeholder="https://music.myserver.com"
                      className="sm:col-span-2 px-3 py-2 rounded-xl bg-black/40 border border-white/10 text-white text-xs font-mono placeholder-zinc-500 focus:outline-none"
                    />
                  </div>
                  <div className="grid grid-cols-1 sm:grid-cols-2 gap-2">
                    <input
                      type="text"
                      value={personalServerUser}
                      onChange={(e) => setPersonalServerUser(e.target.value)}
                      placeholder="Username"
                      className="px-3 py-2 rounded-xl bg-black/40 border border-white/10 text-white text-xs placeholder-zinc-500 focus:outline-none"
                    />
                    <input
                      type="password"
                      value={personalServerPass}
                      onChange={(e) => setPersonalServerPass(e.target.value)}
                      placeholder="Password or API Token"
                      className="px-3 py-2 rounded-xl bg-black/40 border border-white/10 text-white text-xs font-mono placeholder-zinc-500 focus:outline-none"
                    />
                  </div>
                </div>

                {/* Save All Audio Source Credentials Button */}
                <div className="pt-2">
                  <button
                    type="button"
                    onClick={handleSaveAudioSourceCredentials}
                    disabled={isSavingSources}
                    className="w-full py-2.5 rounded-xl bg-emerald-500/20 hover:bg-emerald-500/30 border border-emerald-500/40 text-emerald-300 font-bold text-xs flex items-center justify-center gap-2 transition-all cursor-pointer"
                  >
                    {isSavingSources ? <RefreshCcw className="w-3.5 h-3.5 animate-spin" /> : <Check className="w-3.5 h-3.5" />}
                    <span>Save All Audio Source Settings</span>
                  </button>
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

            {/* Section 4: Cloud Backup & Google Sync (Optional) */}
            <div className="space-y-3">
              <div className="flex items-center gap-2 text-xs font-bold uppercase tracking-wider text-zinc-300">
                <Cloud className="w-4 h-4 text-cyan-400" />
                <span>Cloud Backup & Google Sync</span>
              </div>

              <div className="p-4 rounded-2xl bg-white/[0.04] border border-white/10 space-y-3 text-xs">
                <div className="flex flex-col gap-2">
                  <div className="flex items-center justify-between">
                    <span className="text-zinc-300 font-medium">Google Drive Multi-Device Sync</span>
                    <span className="text-[10px] text-amber-400 font-semibold px-2 py-0.5 rounded-full bg-amber-500/10 border border-amber-500/20">
                      Optional
                    </span>
                  </div>
                  <p className="text-[10px] text-zinc-400 leading-relaxed mb-1">
                    Your music library and playlists are automatically saved on this PC via SQLite. You can optionally sign in with Google to sync across multiple machines.
                  </p>
                  <button
                    onClick={() => {
                      closeSettingsModal();
                      navigate('/login');
                    }}
                    className="w-full py-2.5 rounded-xl bg-white/10 hover:bg-white/15 border border-white/20 text-white font-semibold text-xs flex items-center justify-center gap-2.5 transition-all active:scale-[0.98] cursor-pointer shadow-sm"
                  >
                    <svg className="w-4 h-4 shrink-0" viewBox="0 0 24 24">
                      <path fill="#4285F4" d="M22.56 12.25c0-.78-.07-1.53-.2-2.25H12v4.26h5.92c-.26 1.37-1.04 2.53-2.21 3.31v2.77h3.57c2.08-1.92 3.28-4.74 3.28-8.09z" />
                      <path fill="#34A853" d="M12 23c2.97 0 5.46-.98 7.28-2.66l-3.57-2.77c-.98.66-2.23 1.06-3.71 1.06-2.86 0-5.29-1.93-6.16-4.53H2.18v2.84C3.99 20.53 7.7 23 12 23z" />
                      <path fill="#FBBC05" d="M5.84 14.09c-.22-.66-.35-1.36-.35-2.09s.13-1.43.35-2.09V7.06H2.18C1.43 8.55 1 10.22 1 12s.43 3.45 1.18 4.94l2.85-2.22.81-.63z" />
                      <path fill="#EA4335" d="M12 5.38c1.62 0 3.06.56 4.21 1.64l3.15-3.15C17.45 2.09 14.97 1 12 1 7.7 1 3.99 3.47 2.18 7.06l3.66 2.84c.87-2.6 3.3-4.52 6.16-4.52z" />
                    </svg>
                    <span>{user && user.id !== 'guest' ? 'Manage Google Account & Sync' : 'Sign In with Google Account'}</span>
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
