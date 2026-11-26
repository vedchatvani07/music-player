/* Hallmark · genre: atmospheric · macrostructure: Centered Workbench · design-system: design.md · designed-as-app */
import React, { useState, useEffect } from 'react';
import { listen, UnlistenFn } from '@tauri-apps/api/event';
import { 
  useAuthStore, 
  useNavigationStore, 
  api, 
  GDriveSyncEngine, 
  openBrowserUrl,
  sqliteStartOAuthListener,
  sqliteGetPlaylists,
  sqliteGetFavorites,
  GuestSyncModal,
  isTauriEnvironment
} from '@melo/ui';
import { ExternalLink, ShieldCheck, RefreshCw, AlertCircle, ArrowRight, User, Sparkles, CheckCircle2, X, ShieldAlert, FileText, ChevronLeft } from 'lucide-react';
import { motion, AnimatePresence } from 'framer-motion';
import { toast } from 'sonner';

export function LoginPage() {
  const { setAuth } = useAuthStore();
  const navigate = useNavigationStore((s) => s.navigate);

  const [googleStep, setGoogleStep] = useState<'initial' | 'awaiting_code'>('initial');
  const [authCode, setAuthCode] = useState('');
  const [isLoading, setIsLoading] = useState(false);
  const [errorMessage, setErrorMessage] = useState<string | null>(null);
  const [listenerActive, setListenerActive] = useState(false);
  const [isSyncModalOpen, setIsSyncModalOpen] = useState(false);
  const [acceptedTerms, setAcceptedTerms] = useState(true);
  const [showLegalModal, setShowLegalModal] = useState<'terms' | 'privacy' | null>(null);

  const handleLoginSuccess = async (token: string, user: any) => {
    if (typeof window !== 'undefined') {
      localStorage.setItem('melo_has_visited', 'true');
    }
    setAuth(token, user);
    
    if (isTauriEnvironment()) {
      try {
        const { sqliteGetHistory } = await import('@melo/ui');
        const p = await sqliteGetPlaylists();
        const f = await sqliteGetFavorites();
        const h = await sqliteGetHistory(10);
        const hasGuestData = (p && p.length > 0) || (f && f.length > 0) || (h && h.length > 0);

        setIsLoading(true);
        if (hasGuestData) {
          setErrorMessage('Syncing your local guest library & listening stats to Google Drive...');
          // Two-way merge: pulls any existing remote cloud data, merges conflict-free with local guest SQLite, and uploads to Drive
          await GDriveSyncEngine.uploadToDrive();
          toast.success('Synced your library & stats to Google Drive!');
        } else {
          setErrorMessage('Restoring backup from Google Drive...');
          await GDriveSyncEngine.downloadFromDrive();
        }
      } catch (e) {
        console.warn('Post-login sync error:', e);
      } finally {
        setIsLoading(false);
        setErrorMessage(null);
      }
    }
    navigate('/');
  };

  useEffect(() => {
    let unlisten: UnlistenFn | undefined;

    if (isTauriEnvironment()) {
      listen<string>('oauth_code_received', async (event) => {
        const code = event.payload;
        if (!code) return;
        
        setIsLoading(true);
        setErrorMessage(null);
        
        try {
          const res = await GDriveSyncEngine.loginWithGoogleCode(code);
          if (res.success && res.user && res.token) {
            await handleLoginSuccess(res.token, res.user);
          } else {
            setErrorMessage(res.error || 'Failed to complete Google Sign-In.');
          }
        } catch (e: any) {
          setErrorMessage(e.message || 'Error processing Google sign in.');
        } finally {
          setIsLoading(false);
          setListenerActive(false);
        }
      }).then(fn => { unlisten = fn; });
    }

    return () => {
      if (unlisten) unlisten();
    };
  }, []);

  const handleStartGoogleAuth = async () => {
    if (!acceptedTerms) {
      toast.error('Please accept the Terms of Service & Privacy Policy to continue.');
      return;
    }
    try {
      setIsLoading(true);
      setErrorMessage(null);
      setGoogleStep('awaiting_code');
      setListenerActive(true);

      // Start background loopback listener to catch Google redirect automatically
      sqliteStartOAuthListener().catch((e) => {
        console.warn('OAuth loopback listener finished or failed:', e);
      });

      const authUrl = await GDriveSyncEngine.getAuthUrl();
      await openBrowserUrl(authUrl);
    } catch (e: any) {
      setErrorMessage(e.message || 'Failed to launch Google Sign-In');
    } finally {
      setIsLoading(false);
    }
  };

  const handleCompleteGoogleLogin = async (e?: React.FormEvent, customCode?: string) => {
    if (e) e.preventDefault();
    if (!acceptedTerms) {
      toast.error('Please accept the Terms of Service & Privacy Policy to continue.');
      return;
    }
    const targetCode = (customCode || authCode).trim();
    if (!targetCode) {
      setErrorMessage('Please paste the authorization code provided by Google.');
      return;
    }

    try {
      setIsLoading(true);
      setErrorMessage(null);
      const res = await GDriveSyncEngine.loginWithGoogleCode(targetCode);

      if (res.success && res.user && res.token) {
        await handleLoginSuccess(res.token, res.user);
      } else {
        setErrorMessage(res.error || 'Failed to complete Google Sign-In.');
      }
    } catch (e: any) {
      setErrorMessage(e.message || 'Error communicating with Google.');
    } finally {
      setIsLoading(false);
    }
  };

  const handleGuestContinue = () => {
    if (!acceptedTerms) {
      toast.error('Please accept the Terms of Service & Privacy Policy to continue.');
      return;
    }
    if (typeof window !== 'undefined') {
      localStorage.setItem('melo_has_visited', 'true');
    }
    setAuth('guest-offline-token', {
      id: 'guest',
      name: 'Melo Listener',
      email: 'guest@melo.local',
      hasCompletedOnboarding: Boolean(typeof window !== 'undefined' && localStorage.getItem('melo_user_preferences')),
    });
    navigate('/');
  };

  return (
    <div className="min-h-full flex items-center justify-center p-4 sm:p-8 select-none">
      <motion.div
        initial={{ opacity: 0, y: 16, scale: 0.96 }}
        animate={{ opacity: 1, y: 0, scale: 1 }}
        transition={{ duration: 0.25 }}
        className="w-full max-w-md bg-zinc-900/95 border border-white/10 border-t-white/20 rounded-3xl p-8 shadow-2xl backdrop-blur-2xl relative overflow-hidden"
      >
        {/* Back to Player Button */}
        <button
          type="button"
          onClick={() => navigate('/')}
          className="absolute top-5 left-5 p-2 rounded-full text-zinc-400 hover:text-white hover:bg-white/10 transition-colors z-20 cursor-pointer"
          title="Return to Music Player"
        >
          <ChevronLeft className="w-5 h-5" />
        </button>

        {/* Brand Header */}
        <div className="flex flex-col items-center text-center mb-8 relative z-10">
          <div className="w-16 h-16 rounded-2xl flex items-center justify-center mb-4">
            <img src="/logo.png" alt="MELØ" className="w-full h-full object-contain drop-shadow-[0_0_20px_var(--primary-glow)]" />
          </div>
          <h1 className="font-heading text-2xl sm:text-3xl font-black text-white tracking-tight">MELØ</h1>
          <p className="font-data text-xs text-zinc-400 mt-1">Listen differently. Serverless & decentralized.</p>
        </div>

        {/* Error Alert */}
        {errorMessage && (
          <div className="mb-6 p-3.5 rounded-2xl bg-red-950/40 border border-red-500/30 text-red-200 text-xs flex items-center gap-2.5">
            <AlertCircle className="w-4 h-4 text-red-400 shrink-0" />
            <span>{errorMessage}</span>
          </div>
        )}

        {/* Google OAuth Login Container */}
        <div className="space-y-4 relative z-10">
          {googleStep === 'initial' ? (
            <div className="space-y-4">
              <button
                type="button"
                onClick={handleStartGoogleAuth}
                disabled={isLoading}
                className="w-full py-3.5 px-4 bg-white hover:bg-zinc-100 text-zinc-900 font-semibold text-sm rounded-2xl shadow-lg flex items-center justify-center gap-3 transition-all active:scale-[0.98] cursor-pointer"
              >
                {/* Official Google G Logo */}
                <svg className="w-5 h-5" viewBox="0 0 24 24">
                  <path
                    fill="#4285F4"
                    d="M22.56 12.25c0-.78-.07-1.53-.2-2.25H12v4.26h5.92c-.26 1.37-1.04 2.53-2.21 3.31v2.77h3.57c2.08-1.92 3.28-4.74 3.28-8.09z"
                  />
                  <path
                    fill="#34A853"
                    d="M12 23c2.97 0 5.46-.98 7.28-2.66l-3.57-2.77c-.98.66-2.23 1.06-3.71 1.06-2.86 0-5.29-1.93-6.16-4.53H2.18v2.84C3.99 20.53 7.7 23 12 23z"
                  />
                  <path
                    fill="#FBBC05"
                    d="M5.84 14.09c-.22-.66-.35-1.36-.35-2.09s.13-1.43.35-2.09V7.06H2.18C1.43 8.55 1 10.22 1 12s.43 3.45 1.18 4.94l2.85-2.22.81-.63z"
                  />
                  <path
                    fill="#EA4335"
                    d="M12 5.38c1.62 0 3.06.56 4.21 1.64l3.15-3.15C17.45 2.09 14.97 1 12 1 7.7 1 3.99 3.47 2.18 7.06l3.66 2.84c.87-2.6 3.3-4.52 6.16-4.52z"
                  />
                </svg>
                <span>Sign in with Google</span>
              </button>

              <p className="font-data text-[11px] text-zinc-400 text-center px-2">
                Automatically syncs your playlists and library to your private Google Drive AppData at zero cost.
              </p>
            </div>
          ) : (
            <form onSubmit={handleCompleteGoogleLogin} className="space-y-4">
              {/* 1-Click Automated Loopback Status Banner */}
              <div className="p-4 rounded-2xl bg-zinc-800/80 border border-amber-500/30 text-xs text-zinc-300 space-y-2 relative overflow-hidden">
                <div className="flex items-center gap-2">
                  <div className="relative flex items-center justify-center">
                    <span className="w-2.5 h-2.5 rounded-full bg-amber-400 animate-ping absolute" />
                    <span className="w-2.5 h-2.5 rounded-full bg-amber-500" />
                  </div>
                  <span className="font-heading font-bold text-white text-sm">Waiting for you to sign in...</span>
                </div>
                <p className="text-[12px] text-zinc-300 leading-relaxed">
                  A browser tab has opened. Just sign in to your Google account there, and you'll be automatically logged in here!
                </p>
              </div>

              <div className="space-y-1.5 pt-1">
                <div className="flex items-center justify-between">
                  <label className="text-[11px] font-medium text-zinc-400">Didn't work automatically?</label>
                  <span className="text-[10px] text-zinc-500">(Manual Sign-In)</span>
                </div>
                <input
                  type="text"
                  placeholder="Paste the URL from your browser here..."
                  value={authCode}
                  onChange={(e) => setAuthCode(e.target.value)}
                  className="w-full px-4 py-2.5 rounded-xl bg-zinc-950/70 border border-white/10 text-white text-xs placeholder-zinc-500 focus:outline-none focus:border-primary font-mono"
                />
              </div>

              <div className="flex gap-2">
                <button
                  type="button"
                  onClick={() => setGoogleStep('initial')}
                  className="py-2.5 px-4 bg-white/10 hover:bg-white/15 text-zinc-300 text-xs font-semibold rounded-xl transition-all cursor-pointer"
                >
                  Back
                </button>
                <button
                  type="submit"
                  disabled={isLoading}
                  className="flex-1 py-2.5 px-4 bg-primary hover:bg-amber-300 text-zinc-950 font-bold text-xs rounded-xl shadow-lg shadow-primary/20 flex items-center justify-center gap-2 transition-all active:scale-95 cursor-pointer disabled:opacity-50"
                >
                  {isLoading ? <RefreshCw className="w-3.5 h-3.5 animate-spin" /> : <ShieldCheck className="w-4 h-4" />}
                  <span>Complete Sign-In</span>
                </button>
              </div>

              <div className="text-center">
                <button
                  type="button"
                  onClick={handleStartGoogleAuth}
                  className="text-[11px] text-blue-400 hover:text-blue-300 transition-colors inline-flex items-center gap-1 cursor-pointer"
                >
                  <ExternalLink className="w-3 h-3" />
                  <span>Reopen Google Sign-In Window</span>
                </button>
              </div>
            </form>
          )}
        </div>

        {/* Terms & Privacy Agreement Tickbox */}
        <div className="mt-4 pt-3 border-t border-white/10 space-y-2.5">
          <label className="flex items-start gap-2.5 cursor-pointer select-none">
            <input
              type="checkbox"
              checked={acceptedTerms}
              onChange={(e) => setAcceptedTerms(e.target.checked)}
              className="mt-0.5 w-4 h-4 rounded border-white/20 bg-zinc-950 text-primary accent-primary focus:ring-0 cursor-pointer shrink-0"
            />
            <span className="text-[11px] text-zinc-300 leading-tight">
              I agree to the{' '}
              <button
                type="button"
                onClick={(e) => { e.preventDefault(); e.stopPropagation(); setShowLegalModal('terms'); }}
                className="text-primary hover:underline font-semibold cursor-pointer inline"
              >
                Terms of Service
              </button>{' '}
              and{' '}
              <button
                type="button"
                onClick={(e) => { e.preventDefault(); e.stopPropagation(); setShowLegalModal('privacy'); }}
                className="text-primary hover:underline font-semibold cursor-pointer inline"
              >
                Privacy Policy
              </button>
            </span>
          </label>

          {/* Corner IP Ban / Anti-Abuse Legal Disclaimer */}
          <div className="p-2.5 rounded-xl bg-zinc-950/70 border border-red-500/20 text-[10px] text-zinc-400 leading-relaxed text-left flex items-start gap-2">
            <ShieldAlert className="w-3.5 h-3.5 text-red-400 shrink-0 mt-0.5" />
            <span>
              <strong className="text-red-300 font-medium">Security Notice: </strong>
              Any automated botting, rate-limit abuse, or server exploitation will result in permanent IP banning and access revocation. By continuing, you agree that developers bear zero liability for enforcement actions.
            </span>
          </div>
        </div>

        {/* Guest / Offline Mode Footer */}
        <div className="mt-4 pt-4 border-t border-white/10 flex items-center justify-between text-xs text-zinc-400">
          <span>Just want to listen?</span>
          <button
            type="button"
            onClick={handleGuestContinue}
            className="text-zinc-200 hover:text-white font-semibold flex items-center gap-1 hover:underline cursor-pointer"
          >
            <span>Continue as Guest</span>
            <ArrowRight className="w-3.5 h-3.5" />
          </button>
        </div>
      </motion.div>

      {/* Terms & Privacy Interactive Modal */}
      <AnimatePresence>
        {showLegalModal && (
          <div className="fixed inset-0 z-50 flex items-center justify-center p-4 bg-black/80 backdrop-blur-md">
            <motion.div
              initial={{ opacity: 0, scale: 0.95 }}
              animate={{ opacity: 1, scale: 1 }}
              exit={{ opacity: 0, scale: 0.95 }}
              className="w-full max-w-xl bg-zinc-900 border border-white/15 rounded-3xl p-6 shadow-2xl space-y-4 max-h-[85vh] flex flex-col"
            >
              <div className="flex items-center justify-between border-b border-white/10 pb-3">
                <div className="flex items-center gap-2">
                  <FileText className="w-5 h-5 text-primary" />
                  <h3 className="font-heading text-lg font-bold text-white">
                    {showLegalModal === 'terms' ? 'Terms of Service' : 'Privacy Policy'}
                  </h3>
                </div>
                <button
                  type="button"
                  onClick={() => setShowLegalModal(null)}
                  className="p-1 rounded-full text-zinc-400 hover:text-white hover:bg-white/10 transition-colors"
                >
                  <X className="w-5 h-5" />
                </button>
              </div>

              <div className="overflow-y-auto pr-2 space-y-4 text-xs text-zinc-300 leading-relaxed font-sans">
                {showLegalModal === 'terms' ? (
                  <>
                    <section className="space-y-1">
                      <h4 className="font-semibold text-white text-sm">1. Acceptance & Fair Use</h4>
                      <p>
                        By installing and using MELØ Music Player, you agree to these Terms. MELØ is designed for personal, non-commercial audio playback and organizational use.
                      </p>
                    </section>
                    <section className="space-y-1">
                      <h4 className="font-semibold text-white text-sm">2. Strict Anti-Abuse &amp; Prohibited Actions</h4>
                      <p>
                        Users are strictly prohibited from launching automated botting tools, scraping backend audio endpoints, flooding API requests, bypassing rate limits, or reverse-engineering server infrastructures.
                      </p>
                    </section>
                    <section className="space-y-1">
                      <h4 className="font-semibold text-white text-sm">3. Permanent IP Banning &amp; Zero Liability Waiver</h4>
                      <p className="p-3 rounded-xl bg-red-950/30 border border-red-500/30 text-red-200">
                        <strong>AUTOMATED ENFORCEMENT NOTICE:</strong> Any detected abuse, denial of service attacks, or malicious server queries will trigger immediate, irreversible IP address banning across all backend nodes. The software and services are provided &quot;as is&quot;, and the developers disclaim all legal liability for IP bans or revoked access resulting from terms violations. By proceeding, you waive any right to bring claims, disputes, or lawsuits against the developers.
                      </p>
                    </section>
                    <section className="space-y-1">
                      <h4 className="font-semibold text-white text-sm">4. Third-Party Music Content</h4>
                      <p>
                        MELØ does not host or claim copyright ownership over external media streams fetched from public web sources (e.g. YouTube, JioSaavn, SoundCloud, Internet Archive).
                      </p>
                    </section>
                  </>
                ) : (
                  <>
                    <section className="space-y-1">
                      <h4 className="font-semibold text-white text-sm">1. Decentralized &amp; Privacy-First Architecture</h4>
                      <p>
                        MELØ does not monetize, sell, or collect telemetry on your music listening habits. Your playback history and playlists remain stored locally on your device via SQLite.
                      </p>
                    </section>
                    <section className="space-y-1">
                      <h4 className="font-semibold text-white text-sm">2. Private Google Drive AppData</h4>
                      <p>
                        When linking Google Drive, MELØ uses the restricted AppData scope (<code className="text-sky-400">drive.appdata</code>) strictly to save encrypted personal backup snapshots. MELØ has zero access to any personal files, documents, or photos in your Drive.
                      </p>
                    </section>
                    <section className="space-y-1">
                      <h4 className="font-semibold text-white text-sm">3. Local Data Control</h4>
                      <p>
                        All cached data and credentials can be completely wiped from your machine at any time through Settings.
                      </p>
                    </section>
                  </>
                )}
              </div>

              <div className="pt-3 border-t border-white/10 flex justify-end">
                <button
                  type="button"
                  onClick={() => {
                    setAcceptedTerms(true);
                    setShowLegalModal(null);
                  }}
                  className="px-5 py-2 rounded-xl bg-primary hover:bg-amber-300 text-zinc-950 font-bold text-xs transition-colors cursor-pointer"
                >
                  I Understand &amp; Agree
                </button>
              </div>
            </motion.div>
          </div>
        )}
      </AnimatePresence>

      <GuestSyncModal
        isOpen={isSyncModalOpen}
        onClose={() => setIsSyncModalOpen(false)}
        onSuccess={() => {
          setIsSyncModalOpen(false);
          navigate('/');
        }}
      />
    </div>
  );
}
