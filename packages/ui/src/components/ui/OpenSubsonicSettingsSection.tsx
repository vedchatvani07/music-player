import React, { useEffect, useState } from 'react';
import { Check, RefreshCcw, Server } from 'lucide-react';
import { toast } from 'sonner';
import { useOpenSubsonicStore } from '../../store/useOpenSubsonicStore';

export const OpenSubsonicSettingsSection: React.FC = () => {
  const {
    enabled,
    primaryUrl,
    alternateUrl,
    username,
    password,
    preferRawDownloads,
    connectionStatus,
    connectionMessage,
    activeHostUrl,
    albums,
    tracks,
    setConfig,
    updateUrlsLive,
    setEnabled,
    setPreferRawDownloads,
    disconnect,
    testConnection,
  } = useOpenSubsonicStore();

  const [primaryInput, setPrimaryInput] = useState(primaryUrl);
  const [alternateInput, setAlternateInput] = useState(alternateUrl);
  const [usernameInput, setUsernameInput] = useState(username);
  const [passwordInput, setPasswordInput] = useState(password);

  useEffect(() => {
    setPrimaryInput(primaryUrl);
    setAlternateInput(alternateUrl);
    setUsernameInput(username);
    setPasswordInput(password);
  }, [primaryUrl, alternateUrl, username, password]);

  const handleSave = async () => {
    const trimmedPrimary = primaryInput.trim();
    const trimmedAlt = alternateInput.trim();
    const trimmedUser = usernameInput.trim();

    if (!trimmedPrimary || !trimmedUser || !passwordInput) {
      toast.error('Enter primary URL, username, and password.');
      return;
    }

    // If already configured with matching username/password, update URLs live without clearing index/session
    if (username && password && trimmedUser === username && passwordInput === password) {
      updateUrlsLive({ primaryUrl: trimmedPrimary, alternateUrl: trimmedAlt });
      setEnabled(true);
    } else {
      setConfig({
        enabled: true,
        primaryUrl: trimmedPrimary,
        alternateUrl: trimmedAlt,
        username: trimmedUser,
        password: passwordInput,
      });
    }

    const ping = await testConnection();
    if (ping.ok) {
      toast.success('OpenSubsonic server connected');
    } else {
      toast.error(ping.error || 'Could not reach OpenSubsonic server');
    }
  };

  return (
    <div className="p-3.5 rounded-xl bg-white/5 border border-white/10 space-y-3">
      <div className="flex items-start justify-between gap-2">
        <div className="flex items-start gap-2">
          <Server className="w-4 h-4 text-zinc-300 mt-0.5 shrink-0" />
          <div>
            <span className="text-zinc-100 font-semibold block">Personal Server (OpenSubsonic)</span>
            <p className="text-[11px] text-zinc-400 leading-relaxed mt-0.5">
              Connect Navidrome, Gonic, or Airsonic. Edit LAN or Tailscale URLs anytime without logging out.
            </p>
          </div>
        </div>
        <button
          type="button"
          onClick={() => setEnabled(!enabled)}
          title={enabled ? 'Disable personal server' : 'Enable personal server'}
          className={`w-9 h-5 rounded-full p-0.5 transition-colors cursor-pointer shrink-0 ${
            enabled ? 'bg-zinc-200' : 'bg-zinc-700'
          }`}
        >
          <div
            className={`w-4 h-4 rounded-full bg-zinc-950 transition-transform ${
              enabled ? 'translate-x-4' : 'translate-x-0'
            }`}
          />
        </button>
      </div>

      <div className="grid grid-cols-1 sm:grid-cols-2 gap-2">
        <div className="space-y-1">
          <label className="text-[10px] text-zinc-400 font-medium">Primary Server URL</label>
          <input
            type="url"
            value={primaryInput}
            onChange={(e) => setPrimaryInput(e.target.value)}
            placeholder="https://music.example.com"
            className="w-full bg-zinc-950/70 border border-white/10 rounded-lg px-2.5 py-1.5 text-[11px] text-zinc-100 placeholder:text-zinc-500 focus:outline-none focus:border-white/30"
          />
        </div>
        <div className="space-y-1">
          <label className="text-[10px] text-zinc-400 font-medium">Alternate / LAN URL (Optional)</label>
          <input
            type="url"
            value={alternateInput}
            onChange={(e) => setAlternateInput(e.target.value)}
            placeholder="http://192.168.1.50:4533"
            className="w-full bg-zinc-950/70 border border-white/10 rounded-lg px-2.5 py-1.5 text-[11px] text-zinc-100 placeholder:text-zinc-500 focus:outline-none focus:border-white/30"
          />
        </div>
        <div className="space-y-1">
          <label className="text-[10px] text-zinc-400 font-medium">Username</label>
          <input
            type="text"
            value={usernameInput}
            onChange={(e) => setUsernameInput(e.target.value)}
            placeholder="username"
            className="w-full bg-zinc-950/70 border border-white/10 rounded-lg px-2.5 py-1.5 text-[11px] text-zinc-100 placeholder:text-zinc-500 focus:outline-none focus:border-white/30"
          />
        </div>
        <div className="space-y-1">
          <label className="text-[10px] text-zinc-400 font-medium">Password</label>
          <input
            type="password"
            value={passwordInput}
            onChange={(e) => setPasswordInput(e.target.value)}
            placeholder="••••••••"
            className="w-full bg-zinc-950/70 border border-white/10 rounded-lg px-2.5 py-1.5 text-[11px] text-zinc-100 placeholder:text-zinc-500 focus:outline-none focus:border-white/30"
          />
        </div>
      </div>

      {/* Raw Download Guard */}
      <div className="flex items-center justify-between gap-2 pt-1">
        <div>
          <span className="text-zinc-200 font-medium block text-[11px]">Raw Download Guard</span>
          <span className="text-[10px] text-zinc-400">
            Requests original untranscoded files (format=raw) when downloading.
          </span>
        </div>
        <button
          type="button"
          onClick={() => setPreferRawDownloads(!preferRawDownloads)}
          className={`w-8 h-4 rounded-full p-0.5 transition-colors cursor-pointer shrink-0 ${
            preferRawDownloads ? 'bg-zinc-200' : 'bg-zinc-700'
          }`}
        >
          <div
            className={`w-3 h-3 rounded-full bg-zinc-950 transition-transform ${
              preferRawDownloads ? 'translate-x-4' : 'translate-x-0'
            }`}
          />
        </button>
      </div>

      {/* Status + Actions */}
      <div className="flex flex-wrap items-center justify-between gap-2 pt-2 border-t border-white/10">
        <div className="text-[10px] text-zinc-400 min-w-0 truncate">
          {connectionStatus === 'connected' ? (
            <span className="inline-flex items-center gap-1 text-zinc-200 font-medium">
              <Check className="w-3 h-3" />
              <span>
                Connected {activeHostUrl ? `· ${activeHostUrl}` : ''} ({albums.length} albums, {tracks.length} tracks)
              </span>
            </span>
          ) : connectionMessage ? (
            <span>{connectionMessage}</span>
          ) : (
            <span>Uses secure salted token authentication</span>
          )}
        </div>
        <div className="flex items-center gap-2 shrink-0">
          {(primaryUrl || username) && (
            <button
              type="button"
              onClick={() => {
                disconnect();
                toast.info('Personal server disconnected');
              }}
              className="px-2.5 py-1.5 rounded-lg bg-white/5 hover:bg-white/10 border border-white/10 text-[11px] text-zinc-300 cursor-pointer"
            >
              Disconnect
            </button>
          )}
          <button
            type="button"
            onClick={() => void handleSave()}
            disabled={connectionStatus === 'checking'}
            className="px-3 py-1.5 rounded-lg bg-white/10 hover:bg-white/15 border border-white/15 text-[11px] font-semibold text-white inline-flex items-center gap-1.5 transition-colors disabled:opacity-50 cursor-pointer"
          >
            <RefreshCcw className={`w-3 h-3 ${connectionStatus === 'checking' ? 'animate-spin' : ''}`} />
            <span>{connectionStatus === 'checking' ? 'Checking...' : 'Save & Test'}</span>
          </button>
        </div>
      </div>
    </div>
  );
};
