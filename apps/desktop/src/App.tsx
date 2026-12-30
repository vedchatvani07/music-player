/* Hallmark · genre: atmospheric · macrostructure: Workbench · design-system: design.md · designed-as-app */
import React, { Component, ReactNode, useEffect, useState } from "react";
import {
  MainLayout,
  Providers,
  PrivacyPolicyModal,
  UnheardTunerModal,
  hasAcceptedMeloPolicy,
  checkDesktopForUpdates,
  useNavigationStore,
  useAuthStore,
  useLocalMusicStore,
  api,
  sqliteGetSetting,
  AuroOverlayApp,
} from "@melo/ui";
import { HomePage } from "./pages/HomePage";
import { DigPage } from "./pages/DigPage";
import { SearchPage } from "./pages/SearchPage";
import { LibraryPage } from "./pages/LibraryPage";
import { DownloadedPage } from "./pages/DownloadedPage";
import { HistoryPage } from "./pages/HistoryPage";
import { FavoritesPage } from "./pages/FavoritesPage";
import { StatsPage } from "./pages/StatsPage";
import { ArtistPage } from "./pages/ArtistPage";
import { AlbumPage } from "./pages/AlbumPage";
import { SectionPage } from "./pages/SectionPage";
import { PlaylistDetailPage } from "./pages/PlaylistDetailPage";
import { NowPlayingPage } from "./pages/NowPlayingPage";
import { LyricsPage } from "./pages/LyricsPage";
import { LoginPage } from "./pages/LoginPage";
import { AnimatePresence, motion } from "framer-motion";
import { Toaster, toast } from "sonner";
import "./App.css";

class AppErrorBoundary extends Component<
  { children: ReactNode; resetKey?: string },
  { hasError: boolean }
> {
  constructor(props: { children: ReactNode; resetKey?: string }) {
    super(props);
    this.state = { hasError: false };
  }

  static getDerivedStateFromError() {
    return { hasError: true };
  }

  componentDidUpdate(prevProps: { resetKey?: string }) {
    if (this.state.hasError && prevProps.resetKey !== this.props.resetKey) {
      this.setState({ hasError: false });
    }
  }

  render() {
    if (this.state.hasError) {
      return (
        <div className="h-screen w-full bg-[#09090D] text-white flex flex-col items-center justify-center p-6 text-center select-none">
          <div className="max-w-sm space-y-4">
            <h2 className="text-lg font-bold tracking-tight">Something didn’t load right</h2>
            <p className="text-xs text-zinc-400">
              Click below to restore the player without losing your queue.
            </p>
            <button
              type="button"
              onClick={() => this.setState({ hasError: false })}
              className="px-5 py-2 rounded-full bg-white text-zinc-950 font-semibold text-xs hover:bg-zinc-200 transition-colors cursor-pointer"
            >
              Restore View
            </button>
          </div>
        </div>
      );
    }
    return this.props.children;
  }
}

function AppRouter() {
  const currentPath = useNavigationStore((s) => s.currentPath);
  const cleanPath = currentPath.split("?")[0];

  const renderPage = () => {
    if (cleanPath.startsWith("/login")) {
      return <LoginPage />;
    }
    if (cleanPath === "/" || cleanPath === "" || cleanPath === "/index.html") {
      return <HomePage />;
    }
    if (cleanPath.startsWith("/dig")) {
      return <DigPage />;
    }
    if (cleanPath.startsWith("/search")) {
      return <SearchPage />;
    }
    if (cleanPath.startsWith("/library/downloaded")) {
      return <DownloadedPage />;
    }
    if (cleanPath.startsWith("/library/") && cleanPath !== "/library") {
      return <PlaylistDetailPage />;
    }
    if (cleanPath.startsWith("/library")) {
      return <LibraryPage />;
    }
    if (cleanPath.startsWith("/history")) {
      return <HistoryPage />;
    }
    if (cleanPath.startsWith("/favorites")) {
      return <FavoritesPage />;
    }
    if (cleanPath.startsWith("/stats")) {
      return <StatsPage />;
    }
    if (cleanPath.startsWith("/artist")) {
      return <ArtistPage />;
    }
    if (cleanPath.startsWith("/album")) {
      return <AlbumPage />;
    }
    if (cleanPath.startsWith("/section")) {
      return <SectionPage />;
    }
    if (cleanPath.startsWith("/playlist")) {
      return <PlaylistDetailPage />;
    }
    if (cleanPath.startsWith("/lyrics")) {
      return <LyricsPage />;
    }
    if (cleanPath.startsWith("/now-playing")) {
      return <NowPlayingPage />;
    }
    return <HomePage />;
  };


  return (
    <AnimatePresence mode="wait">
      <motion.div
        key={cleanPath}
        initial={cleanPath.startsWith('/now-playing') ? { opacity: 0 } : { opacity: 0, y: 8 }}
        animate={{ opacity: 1, y: 0 }}
        exit={cleanPath.startsWith('/now-playing') ? { opacity: 0 } : { opacity: 0, y: -8 }}
        transition={{ duration: 0.16, ease: "easeOut" }}
        className="w-full h-full"
      >
        {renderPage()}
      </motion.div>
    </AnimatePresence>
  );
}

function App() {
  // Dedicated Lightweight AURØ Overlay Window Route
  const isAuroOverlay =
    typeof window !== 'undefined' &&
    (window.location.search.includes('overlay=auro') ||
      window.location.hash.includes('overlay=auro') ||
      window.location.href.includes('overlay=auro'));
  if (isAuroOverlay) {
    return <AuroOverlayApp />;
  }

  const { token, user, setAuth, updateUser } = useAuthStore();
  const navigate = useNavigationStore((s) => s.navigate);
  const [policyAccepted, setPolicyAccepted] = useState<boolean>(() => hasAcceptedMeloPolicy());

  useEffect(() => {
    if (!policyAccepted) return;
    const timer = setTimeout(() => {
      checkDesktopForUpdates({ manual: false })
        .then((handle) => {
          if (!handle.available) return;
          toast.info(`MELØ v${handle.version || 'update'} is ready`, {
            duration: 12000,
            action: {
              label: 'Update Now',
              onClick: () => {
                const id = toast.loading('Downloading update...');
                handle
                  .install((pct) => {
                    if (pct !== null) {
                      toast.loading(`Downloading update... ${pct}%`, { id });
                    }
                  })
                  .catch(() => {
                    toast.error('Could not install update right now.', { id });
                  });
              },
            },
          });
        })
        .catch(() => {});
    }, 3500);
    return () => clearTimeout(timer);
  }, [policyAccepted]);

  useEffect(() => {
    // Check if user has an existing saved session
    const hasVisited = typeof window !== 'undefined' ? localStorage.getItem('melo_has_visited') : null;
    const savedUsername = typeof window !== 'undefined' ? localStorage.getItem('melo_username') : null;
    
    // If user explicitly navigated to /login, let them view the login / sync screen
    const currentNavPath = useNavigationStore.getState().currentPath;
    if (currentNavPath.startsWith('/login')) {
      return;
    }

    if (!token && !user) {
      // First-time or returning users: launch directly into Local / Guest Mode!
      // Zero barriers, zero Google OAuth restrictions, instant playback out of the box.
      if (typeof window !== 'undefined' && !hasVisited) {
        localStorage.setItem('melo_has_visited', 'true');
      }
      setAuth('offline-guest-token', {
        id: 'guest',
        name: savedUsername || 'Melo Listener',
        username: savedUsername || undefined,
        email: 'guest@melo.local',
        hasCompletedOnboarding: Boolean(
          typeof window !== 'undefined' && (
            localStorage.getItem('melo_user_preferences') || 
            localStorage.getItem('melo_has_completed_onboarding') === 'true'
          )
        ),
      });
    }

    useLocalMusicStore.getState().loadInitialLocalMusic();
  }, [token, user, setAuth, navigate]);

  // Synchronize stored custom username whenever available or changed
  useEffect(() => {
    sqliteGetSetting('melo_username').then((un) => {
      const stored = un || (typeof window !== 'undefined' ? localStorage.getItem('melo_username') : null);
      if (stored && user && user.username !== stored) {
        updateUser({ username: stored, name: stored });
      }
    });

    const handleUsernameChanged = (e: any) => {
      const newUn = e.detail;
      if (newUn) {
        updateUser({ username: newUn, name: newUn });
      }
    };
    window.addEventListener('melo_username_changed', handleUsernameChanged);
    return () => window.removeEventListener('melo_username_changed', handleUsernameChanged);
  }, [user, updateUser]);

  const currentPath = useNavigationStore((s) => s.currentPath);

  return (
    <Providers>
      {!policyAccepted ? (
        <PrivacyPolicyModal
          isOpen
          isGate
          onAccept={() => setPolicyAccepted(true)}
        />
      ) : (
        <AppErrorBoundary resetKey={currentPath}>
          <MainLayout>
            <AppRouter />
          </MainLayout>
          <UnheardTunerModal />
        </AppErrorBoundary>
      )}
      <Toaster 
        theme="dark" 
        position="top-center"
        duration={2400}
        toastOptions={{
          className: '!bg-zinc-950/95 !border !border-white/15 !text-white !shadow-[0_20px_50px_rgba(0,0,0,0.9),inset_0_1px_1px_rgba(255,255,255,0.22)] !backdrop-blur-3xl !rounded-full !px-5 !py-2.5 !text-xs !font-semibold tracking-tight',
        }}
      />
    </Providers>
  );
}

export default App;
