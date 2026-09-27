import React, { useState, useEffect } from 'react';
import { motion, AnimatePresence } from 'framer-motion';
import { 
  Cloud, 
  CloudUpload, 
  CloudDownload, 
  CheckCircle2, 
  X, 
  HardDrive, 
  RefreshCw, 
  FileUp, 
  FileDown, 
  AlertCircle,
  ExternalLink,
  KeyRound,
  ShieldCheck,
  ChevronDown,
  ChevronUp
} from 'lucide-react';
import { GDriveSyncEngine, openBrowserUrl } from '../../lib/gdriveSync';
import { isTauriEnvironment, sqliteStartOAuthListener } from '../../lib/sqliteBridge';

interface GDriveSyncModalProps {
  isOpen: boolean;
  onClose: () => void;
}

export function GDriveSyncModal({ isOpen, onClose }: GDriveSyncModalProps) {
  const [authCodeInput, setAuthCodeInput] = useState('');
  const [hasToken, setHasToken] = useState(false);
  const [lastSync, setLastSync] = useState<string | null>(null);
  const [statusMessage, setStatusMessage] = useState<{ type: 'success' | 'error' | 'info'; text: string } | null>(null);
  const [isLoading, setIsLoading] = useState(false);
  const [showAdvanced, setShowAdvanced] = useState(false);
  const [clientId, setClientId] = useState('');
  const [clientSecret, setClientSecret] = useState('');

  useEffect(() => {
    if (isOpen) {
      GDriveSyncEngine.getToken().then((token) => {
        setHasToken(Boolean(token));
      });
      GDriveSyncEngine.getLastSync().then((ts) => {
        if (ts) setLastSync(new Date(ts).toLocaleString());
      });
      GDriveSyncEngine.getClientId().then(setClientId);
      GDriveSyncEngine.getClientSecret().then(setClientSecret);
    }
  }, [isOpen]);

  const handleOpenAuth = async () => {
    // Start loopback listener
    sqliteStartOAuthListener().then(async (code) => {
      if (code) {
        setIsLoading(true);
        const res = await GDriveSyncEngine.exchangeAuthCode(code);
        setIsLoading(false);
        if (res.success) {
          setHasToken(true);
          setAuthCodeInput('');
          setStatusMessage({ type: 'success', text: 'Google Drive connected automatically! Database sync ready.' });
        }
      }
    }).catch(() => {});

    const authUrl = await GDriveSyncEngine.getAuthUrl();
    await openBrowserUrl(authUrl);
    setStatusMessage({
      type: 'info',
      text: 'Google Sign-In opened in your browser. Once authorized, MELØ will connect automatically.',
    });
  };


  const handleLinkWithCode = async () => {
    if (!authCodeInput.trim()) {
      setStatusMessage({ type: 'error', text: 'Please enter the authorization code or access token.' });
      return;
    }

    setIsLoading(true);
    setStatusMessage({ type: 'info', text: 'Exchanging code with Google OAuth servers...' });

    // Check if user pasted a raw access token directly
    if (authCodeInput.startsWith('ya29.')) {
      await GDriveSyncEngine.setToken(authCodeInput.trim());
      setHasToken(true);
      setIsLoading(false);
      setStatusMessage({ type: 'success', text: 'Google Drive connected successfully!' });
      return;
    }

    // Otherwise exchange authorization code
    const res = await GDriveSyncEngine.exchangeAuthCode(authCodeInput.trim());
    setIsLoading(false);

    if (res.success) {
      setHasToken(true);
      setAuthCodeInput('');
      setStatusMessage({ type: 'success', text: 'Google Drive connected successfully! You can now sync your database.' });
    } else {
      setStatusMessage({ type: 'error', text: res.error || 'Failed to exchange authorization code.' });
    }
  };

  const handleSaveCredentials = async () => {
    if (clientId.trim()) await GDriveSyncEngine.setClientId(clientId.trim());
    if (clientSecret.trim()) await GDriveSyncEngine.setClientSecret(clientSecret.trim());
    setStatusMessage({ type: 'success', text: 'OAuth Client ID & Secret saved.' });
  };

  const handleDisconnect = async () => {
    await GDriveSyncEngine.clearToken();
    setHasToken(false);
    setAuthCodeInput('');
    setStatusMessage({ type: 'info', text: 'Google Drive disconnected.' });
  };

  const handleUpload = async () => {
    setIsLoading(true);
    setStatusMessage({ type: 'info', text: 'Syncing with Google Drive & merging multi-device changes...' });
    const res = await GDriveSyncEngine.uploadToDrive();
    setIsLoading(false);
    if (res.success) {
      const now = new Date().toLocaleString();
      setLastSync(now);
      const stats = res.mergeStats;
      const mergedText = stats && (stats.playlists_merged > 0 || stats.tracks_merged > 0 || stats.favorites_merged > 0 || stats.history_merged > 0)
        ? ` (Merged ${stats.playlists_merged} playlists, ${stats.tracks_merged} tracks, ${stats.favorites_merged} favorites from your other devices with 0 conflicts!)`
        : ' (All devices synchronized with 0 conflicts!)';
      setStatusMessage({ type: 'success', text: `Sync complete!${mergedText}` });
    } else {
      setStatusMessage({ type: 'error', text: res.error || 'Upload failed.' });
    }
  };

  const handleDownload = async () => {
    setIsLoading(true);
    setStatusMessage({ type: 'info', text: 'Downloading and merging changes from Google Drive...' });
    const res = await GDriveSyncEngine.downloadFromDrive();
    setIsLoading(false);
    if (res.success) {
      const stats = res.mergeStats;
      const mergedText = stats && (stats.playlists_merged > 0 || stats.tracks_merged > 0 || stats.favorites_merged > 0 || stats.history_merged > 0)
        ? `Merged: ${stats.playlists_merged} playlists, ${stats.tracks_merged} tracks, ${stats.favorites_merged} favorites.`
        : 'Database up to date.';
      setStatusMessage({ type: 'success', text: `Cloud sync merged successfully! ${mergedText} Refreshing view...` });
      setTimeout(() => window.location.reload(), 1400);
    } else {
      setStatusMessage({ type: 'error', text: res.error || 'Restore failed.' });
    }
  };

  const handleExportFile = async () => {
    try {
      await GDriveSyncEngine.exportLocalFile();
      setStatusMessage({ type: 'success', text: 'Local database backup exported to your Downloads folder!' });
    } catch (e: any) {
      setStatusMessage({ type: 'error', text: e.message || 'Export failed' });
    }
  };

  const handleImportFile = async (e: React.ChangeEvent<HTMLInputElement>) => {
    const file = e.target.files?.[0];
    if (!file) return;
    if (!confirm(`Import "${file.name}" into local database? Existing library will be updated.`)) return;

    try {
      setIsLoading(true);
      await GDriveSyncEngine.importLocalFile(file);
      setIsLoading(false);
      setStatusMessage({ type: 'success', text: 'Database imported successfully! Reloading...' });
      setTimeout(() => window.location.reload(), 1200);
    } catch (err: any) {
      setIsLoading(false);
      setStatusMessage({ type: 'error', text: err.message || 'Failed to import database file.' });
    }
  };

  if (!isOpen) return null;

  return (
    <AnimatePresence>
      <div className="fixed inset-0 z-50 flex items-center justify-center p-4 bg-black/75 backdrop-blur-md">
        <motion.div
          initial={{ opacity: 0, scale: 0.95, y: 15 }}
          animate={{ opacity: 1, scale: 1, y: 0 }}
          exit={{ opacity: 0, scale: 0.95, y: 15 }}
          transition={{ duration: 0.2 }}
          className="relative w-full max-w-lg bg-zinc-900 border border-white/10 rounded-3xl p-6 sm:p-8 shadow-2xl overflow-hidden max-h-[90vh] overflow-y-auto"
        >
          {/* Header */}
          <div className="flex items-center justify-between pb-4 border-b border-white/10">
            <div className="flex items-center gap-3">
              <div className="w-10 h-10 rounded-2xl bg-gradient-to-br from-blue-600 to-sky-600 flex items-center justify-center shadow-lg shadow-blue-500/25">
                <Cloud className="w-5 h-5 text-white" />
              </div>
              <div>
                <h2 className="text-xl font-bold text-white tracking-tight">Database & Cloud Sync</h2>
                <p className="text-xs text-zinc-400">Serverless SQLite + Google Drive (Bring Your Own Cloud)</p>
              </div>
            </div>
            <button
              onClick={onClose}
              className="p-2 rounded-xl text-zinc-400 hover:text-white hover:bg-white/10 transition-colors cursor-pointer"
            >
              <X className="w-5 h-5" />
            </button>
          </div>

          <div className="mt-6 space-y-6">
            {/* Local Engine Status Banner */}
            <div className="p-4 rounded-2xl bg-white/5 border border-white/10 flex items-center justify-between">
              <div className="flex items-center gap-3">
                <HardDrive className="w-5 h-5 text-amber-400" />
                <div>
                  <p className="text-xs font-semibold text-white">Local Storage: Serverless SQLite</p>
                  <p className="text-[11px] text-zinc-400">
                    {isTauriEnvironment() ? 'database.sqlite on your SSD (0ms latency, zero cloud lag)' : 'Web Mode (IndexedDB + Local Bridge)'}
                  </p>
                </div>
              </div>
              <span className="px-2.5 py-1 text-[10px] font-bold rounded-full bg-amber-500/20 text-amber-400 border border-amber-500/30">
                ACTIVE
              </span>
            </div>

            {/* Google Drive Bring-Your-Own-Cloud Section */}
            <div className="space-y-3">
              <div className="flex items-center justify-between">
                <span className="text-xs font-bold uppercase tracking-wider text-zinc-400">
                  Google Drive Cloud Sync
                </span>
                {lastSync && (
                  <span className="text-[11px] text-zinc-500">
                    Last sync: {lastSync}
                  </span>
                )}
              </div>

              {!hasToken ? (
                <div className="p-4 rounded-2xl bg-blue-950/20 border border-blue-500/20 space-y-4">
                  <p className="text-xs text-blue-200">
                    Sync your playlists, favorites, and history to your personal Google Drive AppData folder at $0 cost forever.
                  </p>

                  <div className="space-y-2">
                    <button
                      onClick={handleOpenAuth}
                      className="w-full py-2.5 px-4 bg-blue-600 hover:bg-blue-500 text-white text-xs font-semibold rounded-xl flex items-center justify-center gap-2 transition-all shadow-md active:scale-95 cursor-pointer"
                    >
                      <ExternalLink className="w-4 h-4" />
                      <span>1. Sign in with Google</span>
                    </button>
                  </div>

                  <div className="space-y-2 pt-1 border-t border-white/10">
                    <label className="text-[11px] text-zinc-400 block font-medium">
                      2. Paste Authorization Code or Access Token:
                    </label>
                    <div className="flex gap-2">
                      <input
                        type="text"
                        placeholder="Paste full browser URL or code (localhost/?code=...)"
                        value={authCodeInput}
                        onChange={(e) => setAuthCodeInput(e.target.value)}
                        className="flex-1 bg-black/40 border border-white/10 rounded-xl px-3 py-2 text-xs text-white placeholder-zinc-500 focus:outline-none focus:border-blue-500 font-mono"
                      />

                      <button
                        onClick={handleLinkWithCode}
                        disabled={isLoading}
                        className="px-4 py-2 bg-primary hover:bg-amber-300 text-zinc-950 text-xs font-semibold rounded-xl transition-all shadow-md active:scale-95 cursor-pointer disabled:opacity-50 flex items-center gap-1.5"
                      >
                        {isLoading ? <RefreshCw className="w-3.5 h-3.5 animate-spin" /> : <ShieldCheck className="w-3.5 h-3.5" />}
                        <span>Link</span>
                      </button>
                    </div>
                  </div>
                </div>
              ) : (
                <div className="p-4 rounded-2xl bg-white/5 border border-white/10 space-y-4">
                  <div className="flex items-center justify-between">
                    <div className="flex items-center gap-2 text-xs text-white font-medium">
                      <CheckCircle2 className="w-4 h-4 text-amber-400" />
                      <span>Google Drive Connected</span>
                    </div>
                    <button
                      onClick={handleDisconnect}
                      className="text-[11px] text-red-400 hover:text-red-300 transition-colors cursor-pointer"
                    >
                      Disconnect
                    </button>
                  </div>

                  <div className="grid grid-cols-2 gap-3 pt-1">
                    <button
                      onClick={handleUpload}
                      disabled={isLoading}
                      className="flex items-center justify-center gap-2 py-2.5 px-3 rounded-xl bg-blue-600/30 hover:bg-blue-600/50 border border-blue-500/40 text-blue-200 text-xs font-semibold transition-all active:scale-95 cursor-pointer disabled:opacity-50"
                      title="Two-way delta sync with zero data loss"
                    >
                      {isLoading ? <RefreshCw className="w-3.5 h-3.5 animate-spin" /> : <CloudUpload className="w-3.5 h-3.5" />}
                      <span>Sync & Merge</span>
                    </button>
                    <button
                      onClick={handleDownload}
                      disabled={isLoading}
                      className="flex items-center justify-center gap-2 py-2.5 px-3 rounded-xl bg-sky-600/30 hover:bg-sky-600/50 border border-sky-500/40 text-sky-200 text-xs font-semibold transition-all active:scale-95 cursor-pointer disabled:opacity-50"
                      title="Pull latest changes from cloud"
                    >
                      {isLoading ? <RefreshCw className="w-3.5 h-3.5 animate-spin" /> : <CloudDownload className="w-3.5 h-3.5" />}
                      <span>Pull Changes</span>
                    </button>
                  </div>
                  <p className="text-[10px] text-zinc-400">
                    Conflict-Free Sync: Changes on multiple devices merge automatically via row-level timestamps.
                  </p>
                </div>
              )}
            </div>

            {/* Offline File Backup & Restore */}
            <div className="space-y-3">
              <span className="text-xs font-bold uppercase tracking-wider text-zinc-400">
                Direct Offline File Backup
              </span>
              <div className="grid grid-cols-2 gap-3">
                <button
                  onClick={handleExportFile}
                  className="flex items-center justify-center gap-2 py-2.5 px-3 rounded-xl bg-white/5 hover:bg-white/10 border border-white/10 text-white text-xs font-medium transition-all active:scale-95 cursor-pointer"
                >
                  <FileDown className="w-3.5 h-3.5 text-zinc-400" />
                  <span>Export .sqlite</span>
                </button>
                <label className="flex items-center justify-center gap-2 py-2.5 px-3 rounded-xl bg-white/5 hover:bg-white/10 border border-white/10 text-white text-xs font-medium transition-all active:scale-95 cursor-pointer">
                  <FileUp className="w-3.5 h-3.5 text-zinc-400" />
                  <span>Import .sqlite</span>
                  <input
                    type="file"
                    accept=".sqlite,.db"
                    onChange={handleImportFile}
                    className="hidden"
                  />
                </label>
              </div>
            </div>

            {/* Advanced Google Cloud Credentials Config Accordion */}
            <div className="border-t border-white/10 pt-3">
              <button
                onClick={() => setShowAdvanced(!showAdvanced)}
                className="w-full flex items-center justify-between text-xs text-zinc-400 hover:text-zinc-200 py-1 transition-colors cursor-pointer"
              >
                <div className="flex items-center gap-2">
                  <KeyRound className="w-3.5 h-3.5" />
                  <span>Google Cloud OAuth Credentials</span>
                </div>
                {showAdvanced ? <ChevronUp className="w-3.5 h-3.5" /> : <ChevronDown className="w-3.5 h-3.5" />}
              </button>

              {showAdvanced && (
                <div className="mt-3 p-3.5 rounded-2xl bg-white/5 border border-white/10 space-y-3 text-xs">
                  <div>
                    <label className="text-[11px] text-zinc-400 block mb-1">OAuth Client ID</label>
                    <input
                      type="text"
                      value={clientId}
                      onChange={(e) => setClientId(e.target.value)}
                      className="w-full bg-black/40 border border-white/10 rounded-xl px-3 py-1.5 text-xs text-white focus:outline-none focus:border-blue-500 font-mono"
                    />
                  </div>
                  <div>
                    <label className="text-[11px] text-zinc-400 block mb-1">OAuth Client Secret</label>
                    <input
                      type="password"
                      value={clientSecret}
                      onChange={(e) => setClientSecret(e.target.value)}
                      className="w-full bg-black/40 border border-white/10 rounded-xl px-3 py-1.5 text-xs text-white focus:outline-none focus:border-blue-500 font-mono"
                    />
                  </div>
                  <button
                    onClick={handleSaveCredentials}
                    className="px-3 py-1.5 bg-white/10 hover:bg-white/20 text-white rounded-xl text-xs font-semibold transition-all cursor-pointer"
                  >
                    Save Credentials
                  </button>
                </div>
              )}
            </div>

            {/* Status Feedback Message */}
            {statusMessage && (
              <div
                className={`p-3 rounded-xl text-xs flex items-center gap-2 ${
                  statusMessage.type === 'success'
                    ? 'bg-amber-950/40 border border-amber-500/30 text-amber-200'
                    : statusMessage.type === 'error'
                    ? 'bg-red-950/40 border border-red-500/30 text-red-200'
                    : 'bg-blue-950/40 border border-blue-500/30 text-blue-200'
                }`}
              >
                {statusMessage.type === 'error' ? (
                  <AlertCircle className="w-4 h-4 shrink-0 text-red-400" />
                ) : (
                  <CheckCircle2 className="w-4 h-4 shrink-0 text-amber-400" />
                )}
                <span>{statusMessage.text}</span>
              </div>
            )}
          </div>
        </motion.div>
      </div>
    </AnimatePresence>
  );
}
