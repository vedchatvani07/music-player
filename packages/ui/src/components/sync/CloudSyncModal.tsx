'use client';

import React, { useEffect, useState } from 'react';
import {
  Cloud,
  Check,
  Copy,
  KeyRound,
  Lock,
  LogOut,
  Mail,
  RefreshCw,
  ShieldCheck,
  X,
} from 'lucide-react';
import { toast } from 'sonner';
import { useCloudSyncStore } from '../../store/useCloudSyncStore';

function formatRelativeTime(tsMs: number | null): string {
  if (!tsMs) return 'Never';
  const diffSec = Math.max(0, Math.floor((Date.now() - tsMs) / 1000));
  if (diffSec < 60) return 'Just now';
  const mins = Math.floor(diffSec / 60);
  if (mins < 60) return `${mins}m ago`;
  const hrs = Math.floor(mins / 60);
  if (hrs < 24) return `${hrs}h ago`;
  return new Date(tsMs).toLocaleDateString();
}

export function CloudSyncModal() {
  const {
    isModalOpen,
    closeModal,
    isSignedIn,
    email,
    autoSyncEnabled,
    setAutoSyncEnabled,
    lastSyncedAtMs,
    isSyncing,
    statusHint,
    cooldownUntilMs,
    signIn,
    signUp,
    signOut,
    syncNow,
    sendResetCode,
    verifyResetCode,
    resetViaRecoveryKey,
    changePassword,
  } = useCloudSyncStore();

  const [view, setView] = useState<'signin' | 'signup' | 'forgot' | 'recovery_reveal'>('signin');
  const [forgotTab, setForgotTab] = useState<'otp' | 'key'>('otp');
  const [emailInput, setEmailInput] = useState('');
  const [passwordInput, setPasswordInput] = useState('');
  const [confirmInput, setConfirmInput] = useState('');
  const [otpInput, setOtpInput] = useState('');
  const [recoveryInput, setRecoveryInput] = useState('');
  const [revealedKey, setRevealedKey] = useState('');
  const [copiedKey, setCopiedKey] = useState(false);
  const [otpSent, setOtpSent] = useState(false);
  const [errorText, setErrorText] = useState<string | null>(null);
  const [busy, setBusy] = useState(false);

  const [showChangePassword, setShowChangePassword] = useState(false);
  const [curPw, setCurPw] = useState('');
  const [newPw, setNewPw] = useState('');
  const [cooldownSec, setCooldownSec] = useState(0);

  useEffect(() => {
    if (!isModalOpen) return;
    setErrorText(null);
    const updateCd = () => {
      const rem = Math.max(0, Math.ceil((cooldownUntilMs - Date.now()) / 1000));
      setCooldownSec(rem);
    };
    updateCd();
    if (cooldownUntilMs <= Date.now()) return;
    const t = setInterval(updateCd, 1000);
    return () => clearInterval(t);
  }, [isModalOpen, cooldownUntilMs]);

  if (!isModalOpen) return null;

  const handleSignIn = async (e: React.FormEvent) => {
    e.preventDefault();
    setErrorText(null);
    setBusy(true);
    const res = await signIn(emailInput, passwordInput);
    setBusy(false);
    if (!res.ok) {
      setErrorText(res.error || 'Incorrect email or password.');
      return;
    }
    toast.success('Signed in and synced cleanly.');
    setPasswordInput('');
  };

  const handleSignUp = async (e: React.FormEvent) => {
    e.preventDefault();
    setErrorText(null);
    if (passwordInput.length < 8) {
      setErrorText('Password must be at least 8 characters long.');
      return;
    }
    if (passwordInput !== confirmInput) {
      setErrorText('Passwords do not match.');
      return;
    }
    setBusy(true);
    const res = await signUp(emailInput, passwordInput);
    setBusy(false);
    if (!res.ok) {
      setErrorText(res.error || 'Could not create account.');
      return;
    }
    if (res.recoveryKey) {
      setRevealedKey(res.recoveryKey);
      setView('recovery_reveal');
      setPasswordInput('');
      setConfirmInput('');
    }
  };

  const handleSendOtp = async () => {
    setErrorText(null);
    setBusy(true);
    const res = await sendResetCode(emailInput);
    setBusy(false);
    if (!res.ok) {
      setErrorText(res.error || 'Could not send verification code.');
      return;
    }
    setOtpSent(true);
    toast.info(res.message || 'Check your email for your 6-digit code.');
  };

  const handleOtpReset = async (e: React.FormEvent) => {
    e.preventDefault();
    setErrorText(null);
    setBusy(true);
    const res = await verifyResetCode(emailInput, otpInput, passwordInput);
    setBusy(false);
    if (!res.ok) {
      setErrorText(res.error || 'Invalid or expired code.');
      return;
    }
    toast.success('Password updated and signed in.');
    setOtpInput('');
    setPasswordInput('');
    setView('signin');
  };

  const handleRecoveryReset = async (e: React.FormEvent) => {
    e.preventDefault();
    setErrorText(null);
    setBusy(true);
    const res = await resetViaRecoveryKey(emailInput, recoveryInput, passwordInput);
    setBusy(false);
    if (!res.ok) {
      setErrorText(res.error || 'Incorrect email or Recovery Key.');
      return;
    }
    if (res.recoveryKey) {
      setRevealedKey(res.recoveryKey);
      setView('recovery_reveal');
    }
    setRecoveryInput('');
    setPasswordInput('');
  };

  const handleCopyKey = async () => {
    try {
      await navigator.clipboard.writeText(revealedKey);
      setCopiedKey(true);
      setTimeout(() => setCopiedKey(false), 2000);
    } catch {}
  };

  const handleTrustedPasswordChange = async (e: React.FormEvent) => {
    e.preventDefault();
    setErrorText(null);
    if (newPw.length < 8) {
      setErrorText('New password must be at least 8 characters long.');
      return;
    }
    setBusy(true);
    const res = await changePassword({
      currentPassword: curPw || undefined,
      confirmTrustedSession: !curPw,
      newPassword: newPw,
    });
    setBusy(false);
    if (!res.ok) {
      setErrorText(res.error || 'Could not update password.');
      return;
    }
    toast.success('Password updated cleanly across your account.');
    setCurPw('');
    setNewPw('');
    setShowChangePassword(false);
  };

  return (
    <div
      className="fixed inset-0 z-[10050] flex items-center justify-center bg-black/75 backdrop-blur-md p-4"
      onClick={closeModal}
    >
      <div
        className="w-full max-w-md rounded-3xl bg-zinc-950/95 border border-white/15 shadow-2xl overflow-hidden text-white"
        onClick={(e) => e.stopPropagation()}
      >
        <div className="px-5 py-4 border-b border-white/10 flex items-center justify-between">
          <div className="flex items-center gap-2.5">
            <Cloud className="w-4 h-4 text-cyan-400" />
            <h2 className="text-base font-bold tracking-tight">Cloud Sync</h2>
          </div>
          <button
            type="button"
            onClick={closeModal}
            aria-label="Close Cloud Sync"
            className="p-1.5 rounded-xl text-zinc-400 hover:text-white hover:bg-white/10 cursor-pointer"
          >
            <X className="w-4 h-4" />
          </button>
        </div>

        <div className="p-5 space-y-4 text-xs">
          {view === 'recovery_reveal' && revealedKey ? (
            <div className="space-y-4">
              <div className="p-3.5 rounded-2xl bg-emerald-500/10 border border-emerald-500/25 space-y-2">
                <div className="flex items-center gap-2 font-bold text-emerald-300">
                  <KeyRound className="w-4 h-4" />
                  <span>Save Your Backup Recovery Key</span>
                </div>
                <p className="text-zinc-300 leading-relaxed">
                  Keep this one-time key somewhere safe. You can use it to recover your account even if you forget your password.
                </p>
                <div className="p-3 rounded-xl bg-black/60 border border-white/10 font-mono text-sm text-center tracking-wider text-white select-all">
                  {revealedKey}
                </div>
                <button
                  type="button"
                  onClick={handleCopyKey}
                  className="w-full py-2 rounded-xl bg-white/10 hover:bg-white/15 font-semibold flex items-center justify-center gap-2 cursor-pointer"
                >
                  {copiedKey ? <Check className="w-3.5 h-3.5 text-emerald-400" /> : <Copy className="w-3.5 h-3.5" />}
                  <span>{copiedKey ? 'Copied to Clipboard' : 'Copy Recovery Key'}</span>
                </button>
              </div>
              <button
                type="button"
                onClick={() => {
                  setRevealedKey('');
                  setView('signin');
                }}
                className="w-full py-2.5 rounded-xl bg-white text-black font-bold cursor-pointer"
              >
                I&apos;ve saved my Recovery Key
              </button>
            </div>
          ) : isSignedIn ? (
            <div className="space-y-4">
              <div className="p-3.5 rounded-2xl bg-white/[0.04] border border-white/10 space-y-1.5">
                <div className="flex items-center justify-between">
                  <span className="text-zinc-400">Signed in as</span>
                  <span className="inline-flex items-center gap-1 text-emerald-400 font-semibold">
                    <ShieldCheck className="w-3.5 h-3.5" /> Synced
                  </span>
                </div>
                <p className="text-sm font-semibold text-white truncate">{email}</p>
                <p className="text-[11px] text-zinc-400">
                  Last synced: {formatRelativeTime(lastSyncedAtMs)}
                  {statusHint ? ` · ${statusHint}` : ''}
                </p>
              </div>

              <button
                type="button"
                disabled={isSyncing || cooldownSec > 0}
                onClick={() => void syncNow()}
                className="w-full py-2.5 rounded-xl bg-white text-black font-bold flex items-center justify-center gap-2 disabled:opacity-50 cursor-pointer"
              >
                <RefreshCw className={`w-3.5 h-3.5 ${isSyncing ? 'animate-spin' : ''}`} />
                <span>
                  {isSyncing
                    ? 'Syncing...'
                    : cooldownSec > 0
                    ? `Up to date · ${cooldownSec}s`
                    : 'Sync Now'}
                </span>
              </button>

              <div className="flex items-center justify-between p-3 rounded-2xl bg-white/[0.03] border border-white/10">
                <div>
                  <div className="font-semibold text-white">Auto-sync on open &amp; close</div>
                  <div className="text-[11px] text-zinc-400">
                    Quietly syncs likes, playlists &amp; music taste
                  </div>
                </div>
                <input
                  type="checkbox"
                  checked={autoSyncEnabled}
                  onChange={(e) => setAutoSyncEnabled(e.target.checked)}
                  className="w-4 h-4 accent-white cursor-pointer"
                />
              </div>

              {!showChangePassword ? (
                <button
                  type="button"
                  onClick={() => setShowChangePassword(true)}
                  className="w-full py-2 rounded-xl bg-white/5 hover:bg-white/10 border border-white/10 font-semibold text-zinc-200 cursor-pointer"
                >
                  Change Password
                </button>
              ) : (
                <form onSubmit={handleTrustedPasswordChange} className="space-y-2 p-3 rounded-2xl bg-white/[0.03] border border-white/10">
                  <input
                    type="password"
                    value={curPw}
                    onChange={(e) => setCurPw(e.target.value)}
                    placeholder="Current password (optional on this trusted PC)"
                    className="w-full px-3 py-2 rounded-xl bg-black/50 border border-white/10 text-white"
                  />
                  <input
                    type="password"
                    required
                    value={newPw}
                    onChange={(e) => setNewPw(e.target.value)}
                    placeholder="New password (min 8 characters)"
                    className="w-full px-3 py-2 rounded-xl bg-black/50 border border-white/10 text-white"
                  />
                  {errorText && <p className="text-rose-400">{errorText}</p>}
                  <div className="flex gap-2">
                    <button
                      type="submit"
                      disabled={busy}
                      className="flex-1 py-2 rounded-xl bg-white text-black font-bold cursor-pointer"
                    >
                      Save Password
                    </button>
                    <button
                      type="button"
                      onClick={() => setShowChangePassword(false)}
                      className="px-3 py-2 rounded-xl bg-white/10 text-zinc-300 cursor-pointer"
                    >
                      Cancel
                    </button>
                  </div>
                </form>
              )}

              <button
                type="button"
                onClick={() => void signOut()}
                className="w-full py-2 rounded-xl bg-rose-500/10 hover:bg-rose-500/20 border border-rose-500/20 text-rose-300 font-semibold flex items-center justify-center gap-2 cursor-pointer"
              >
                <LogOut className="w-3.5 h-3.5" />
                <span>Sign Out</span>
              </button>
            </div>
          ) : view === 'forgot' ? (
            <div className="space-y-3">
              <div className="grid grid-cols-2 p-1 rounded-xl bg-zinc-900 border border-white/10">
                <button
                  type="button"
                  onClick={() => {
                    setForgotTab('otp');
                    setErrorText(null);
                  }}
                  className={`py-1.5 rounded-lg font-semibold cursor-pointer ${
                    forgotTab === 'otp' ? 'bg-white text-black' : 'text-zinc-400'
                  }`}
                >
                  Email Code
                </button>
                <button
                  type="button"
                  onClick={() => {
                    setForgotTab('key');
                    setErrorText(null);
                  }}
                  className={`py-1.5 rounded-lg font-semibold cursor-pointer ${
                    forgotTab === 'key' ? 'bg-white text-black' : 'text-zinc-400'
                  }`}
                >
                  Recovery Key
                </button>
              </div>

              {forgotTab === 'otp' ? (
                <form onSubmit={handleOtpReset} className="space-y-2.5">
                  <input
                    type="email"
                    required
                    value={emailInput}
                    onChange={(e) => setEmailInput(e.target.value)}
                    placeholder="Account email"
                    className="w-full px-3 py-2.5 rounded-xl bg-zinc-900 border border-white/10 text-white"
                  />
                  <button
                    type="button"
                    disabled={busy || !emailInput.trim()}
                    onClick={handleSendOtp}
                    className="w-full py-2 rounded-xl bg-white/10 hover:bg-white/15 font-semibold cursor-pointer"
                  >
                    {otpSent ? 'Resend 6-Digit Code' : 'Send 6-Digit Code'}
                  </button>
                  <input
                    type="text"
                    required
                    maxLength={6}
                    value={otpInput}
                    onChange={(e) => setOtpInput(e.target.value)}
                    placeholder="6-digit verification code"
                    className="w-full px-3 py-2.5 rounded-xl bg-zinc-900 border border-white/10 text-white"
                  />
                  <input
                    type="password"
                    required
                    value={passwordInput}
                    onChange={(e) => setPasswordInput(e.target.value)}
                    placeholder="New password (min 8 characters)"
                    className="w-full px-3 py-2.5 rounded-xl bg-zinc-900 border border-white/10 text-white"
                  />
                  {errorText && <p className="text-rose-400">{errorText}</p>}
                  <button
                    type="submit"
                    disabled={busy}
                    className="w-full py-2.5 rounded-xl bg-white text-black font-bold cursor-pointer"
                  >
                    Reset Password
                  </button>
                </form>
              ) : (
                <form onSubmit={handleRecoveryReset} className="space-y-2.5">
                  <input
                    type="email"
                    required
                    value={emailInput}
                    onChange={(e) => setEmailInput(e.target.value)}
                    placeholder="Account email"
                    className="w-full px-3 py-2.5 rounded-xl bg-zinc-900 border border-white/10 text-white"
                  />
                  <input
                    type="text"
                    required
                    value={recoveryInput}
                    onChange={(e) => setRecoveryInput(e.target.value)}
                    placeholder="MELO-XXXX-XXXX-XXXX-XXXX"
                    className="w-full px-3 py-2.5 rounded-xl bg-zinc-900 border border-white/10 font-mono text-white"
                  />
                  <input
                    type="password"
                    required
                    value={passwordInput}
                    onChange={(e) => setPasswordInput(e.target.value)}
                    placeholder="New password (min 8 characters)"
                    className="w-full px-3 py-2.5 rounded-xl bg-zinc-900 border border-white/10 text-white"
                  />
                  {errorText && <p className="text-rose-400">{errorText}</p>}
                  <button
                    type="submit"
                    disabled={busy}
                    className="w-full py-2.5 rounded-xl bg-white text-black font-bold cursor-pointer"
                  >
                    Recover Account
                  </button>
                </form>
              )}

              <button
                type="button"
                onClick={() => setView('signin')}
                className="w-full text-center text-zinc-400 hover:text-white cursor-pointer"
              >
                Back to Sign In
              </button>
            </div>
          ) : (
            <div className="space-y-3">
              <p className="text-zinc-400 leading-relaxed">
                Optional cross-device sync keeps your liked songs, playlists, pinned lyric styles, and music taste aligned across Desktop and Android.
              </p>
              <div className="grid grid-cols-2 p-1 rounded-xl bg-zinc-900 border border-white/10">
                <button
                  type="button"
                  onClick={() => {
                    setView('signin');
                    setErrorText(null);
                  }}
                  className={`py-1.5 rounded-lg font-semibold cursor-pointer ${
                    view === 'signin' ? 'bg-white text-black' : 'text-zinc-400'
                  }`}
                >
                  Sign In
                </button>
                <button
                  type="button"
                  onClick={() => {
                    setView('signup');
                    setErrorText(null);
                  }}
                  className={`py-1.5 rounded-lg font-semibold cursor-pointer ${
                    view === 'signup' ? 'bg-white text-black' : 'text-zinc-400'
                  }`}
                >
                  Create Account
                </button>
              </div>

              <form onSubmit={view === 'signin' ? handleSignIn : handleSignUp} className="space-y-2.5">
                <div className="relative">
                  <Mail className="w-3.5 h-3.5 absolute left-3 top-3 text-zinc-500" />
                  <input
                    type="email"
                    required
                    value={emailInput}
                    onChange={(e) => setEmailInput(e.target.value)}
                    placeholder="Email address"
                    className="w-full pl-9 pr-3 py-2.5 rounded-xl bg-zinc-900 border border-white/10 text-white"
                  />
                </div>
                <div className="relative">
                  <Lock className="w-3.5 h-3.5 absolute left-3 top-3 text-zinc-500" />
                  <input
                    type="password"
                    required
                    value={passwordInput}
                    onChange={(e) => setPasswordInput(e.target.value)}
                    placeholder="Password (min 8 characters)"
                    className="w-full pl-9 pr-3 py-2.5 rounded-xl bg-zinc-900 border border-white/10 text-white"
                  />
                </div>
                {view === 'signup' && (
                  <input
                    type="password"
                    required
                    value={confirmInput}
                    onChange={(e) => setConfirmInput(e.target.value)}
                    placeholder="Confirm password"
                    className="w-full px-3 py-2.5 rounded-xl bg-zinc-900 border border-white/10 text-white"
                  />
                )}
                {errorText && <p className="text-rose-400">{errorText}</p>}
                <button
                  type="submit"
                  disabled={busy}
                  className="w-full py-2.5 rounded-xl bg-white text-black font-bold cursor-pointer"
                >
                  {busy
                    ? 'Please wait...'
                    : view === 'signin'
                    ? 'Sign In & Sync'
                    : 'Create Account'}
                </button>
              </form>

              {view === 'signin' && (
                <button
                  type="button"
                  onClick={() => {
                    setView('forgot');
                    setErrorText(null);
                  }}
                  className="w-full text-center text-zinc-400 hover:text-white cursor-pointer"
                >
                  Forgot Password?
                </button>
              )}
            </div>
          )}
        </div>
      </div>
    </div>
  );
}
