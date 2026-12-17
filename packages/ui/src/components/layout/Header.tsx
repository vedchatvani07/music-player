'use client';

import { useState, useRef, useEffect } from 'react';
import { useRouter } from '../../shims/navigation';
import { User as UserIcon, LogOut, Sparkles, ChevronLeft, ChevronRight, Settings, Radio, EyeOff } from 'lucide-react';
import { useAuthStore } from '../../store/useAuthStore';
import { useUIStore } from '../../store/useUIStore';
import { usePlayerStore } from '../../store/usePlayerStore';
import { useLyricsStyleStore } from '../../lyrics/useLyricsStyleStore';
import { useListenTogetherStore } from '../../store/useListenTogetherStore';
import { AuroControlPopover } from '../auro/AuroControlPopover';
import { formatUsername } from '../../lib/username';
import { toast } from 'sonner';

export function Header() {
  const { user, logout } = useAuthStore();
  const { openSettingsModal, isPrivateSession, togglePrivateSession } = useUIStore();
  const currentTrack = usePlayerStore((s) => s.currentTrack);
  const { cinemaFullscreen, setCinemaFullscreen } = useLyricsStyleStore();
  const { openModal: openListenTogetherModal, isInRoom, roomCode, members } = useListenTogetherStore();

  const router = useRouter();
  const [isOpen, setIsOpen] = useState(false);
  const menuRef = useRef<HTMLDivElement>(null);

  const [avatarError, setAvatarError] = useState(false);
  useEffect(() => {
    setAvatarError(false);
  }, [user?.avatarUrl]);

  useEffect(() => {
    function handleClickOutside(e: MouseEvent) {
      if (menuRef.current && !menuRef.current.contains(e.target as Node)) {
        setIsOpen(false);
      }
    }
    document.addEventListener('mousedown', handleClickOutside);
    return () => document.removeEventListener('mousedown', handleClickOutside);
  }, []);

  const handleLogout = () => {
    logout();
    router.push('/login');
  };

  const rawName = formatUsername(user?.username || user?.name) || 'Account';
  const displayHandle = rawName;
  const initial = rawName.charAt(0).toUpperCase() || 'U';

  return (
    <header
      className="h-16 flex items-center justify-between px-4 sm:px-8 bg-zinc-950/40 border-b border-white/10 sticky top-0 z-50 transform-gpu will-change-transform select-none"
      style={{
        WebkitBackdropFilter: 'blur(28px) saturate(135%)',
        backdropFilter: 'blur(28px) saturate(135%)',
      }}
    >
      <div className="flex items-center gap-2">
        <button
          onClick={() => router.back()}
          className="w-8 h-8 rounded-full bg-white/5 hover:bg-white/10 border border-white/10 flex items-center justify-center text-white/80 hover:text-white transition-all active:scale-95 cursor-pointer shadow-sm"
          title="Back"
        >
          <ChevronLeft className="w-4 h-4" />
        </button>
        <button
          onClick={() => router.forward()}
          className="w-8 h-8 rounded-full bg-white/5 hover:bg-white/10 border border-white/10 flex items-center justify-center text-white/80 hover:text-white transition-all active:scale-95 cursor-pointer shadow-sm"
          title="Forward"
        >
          <ChevronRight className="w-4 h-4" />
        </button>
      </div>

      <div className="flex items-center gap-2.5 ml-4">
        {isPrivateSession && (
          <button
            type="button"
            onClick={() => {
              const next = togglePrivateSession();
              toast(next ? 'Private Session on — history & taste paused' : 'Private Session off');
            }}
            className="flex items-center gap-1.5 px-3 py-1.5 rounded-full text-xs font-semibold bg-zinc-900/90 border border-amber-400/35 text-zinc-100 hover:bg-zinc-800 transition-all active:scale-95 cursor-pointer"
            title="Private Session active — tap to resume normal history & recommendations"
          >
            <EyeOff className="w-3.5 h-3.5 text-amber-400" />
            <span className="w-1.5 h-1.5 rounded-full bg-amber-400" />
            <span className="hidden md:inline">Private Session</span>
          </button>
        )}

        {/* Listen Together Quick Pill */}
        <button
          onClick={openListenTogetherModal}
          className={`flex items-center gap-1.5 px-3 py-1.5 rounded-full text-xs font-semibold border transition-all active:scale-95 cursor-pointer ${
            isInRoom
              ? 'bg-amber-500/20 text-amber-300 border-amber-500/30 shadow-sm'
              : 'bg-white/5 hover:bg-white/10 text-zinc-300 border-white/10 hover:text-white'
          }`}
          title={
            isInRoom
              ? `Wavelength Room: ${roomCode} (${members.length || 1} listening)`
              : 'Wavelength (Live Sync)'
          }
        >
          <Radio className={`w-3.5 h-3.5 ${isInRoom ? 'animate-pulse text-amber-400' : 'text-zinc-400'}`} />
          <span className="hidden md:inline">
            {isInRoom ? `Wavelength · ${roomCode}` : 'Wavelength'}
          </span>
        </button>

        {/* AURØ Ambient Lighting Popover */}
        <AuroControlPopover />

        {/* Hardware-Grade AURØ Cinema Button */}
        <button
          type="button"
          disabled={!currentTrack}
          onClick={() => {
            if (currentTrack) setCinemaFullscreen(!cinemaFullscreen);
          }}
          title={currentTrack ? 'Open AURØ Cinema Mode' : 'Play a track to enter Cinema Mode'}
          className={`flex items-center gap-1.5 px-3 py-1.5 rounded-full text-xs font-medium tracking-wide border transition-all active:scale-95 shadow-[inset_0_1px_0_rgba(255,255,255,0.08)] ${
            !currentTrack
              ? 'bg-white/[0.04] border-white/[0.10] text-zinc-200 opacity-45 cursor-not-allowed'
              : cinemaFullscreen
                ? 'bg-white text-black border-white cursor-pointer'
                : 'bg-white/[0.04] hover:bg-white/[0.08] border-white/[0.10] hover:border-white/[0.22] text-zinc-200 hover:text-white cursor-pointer'
          }`}
        >
          <svg
            width={14}
            height={14}
            viewBox="0 0 24 24"
            fill="none"
            stroke="currentColor"
            strokeWidth={1.75}
            strokeLinecap="round"
            strokeLinejoin="round"
            aria-hidden="true"
            className="shrink-0"
          >
            <rect x="2" y="5" width="20" height="14" rx="2.5" />
            <path d="M8 21h8" />
          </svg>
          <span>Cinema</span>
        </button>

        {/* Quick Settings Icon Button */}
        <button
          onClick={openSettingsModal}
          className="w-8 h-8 rounded-full bg-white/5 hover:bg-white/10 border border-white/10 flex items-center justify-center text-white/80 hover:text-white transition-all active:scale-95 cursor-pointer shadow-sm"
          title="App Settings"
        >
          <Settings className="w-4 h-4" />
        </button>


        <div className="relative" ref={menuRef}>
          <button
            onClick={() => setIsOpen(!isOpen)}
            className="liquid-glass-pill flex items-center gap-2.5 px-3 py-1.5 hover:scale-105 active:scale-95 text-xs text-white"
          >
            {user?.avatarUrl && !avatarError ? (
              <img
                src={user.avatarUrl}
                alt={displayHandle}
                referrerPolicy="no-referrer"
                crossOrigin="anonymous"
                loading="eager"
                onError={() => setAvatarError(true)}
                className="w-7 h-7 rounded-full object-cover border border-white/20 shadow-sm shrink-0"
              />
            ) : (
              <div className="w-7 h-7 rounded-full bg-zinc-800 border border-white/20 flex items-center justify-center font-bold text-white text-xs shadow-sm shrink-0">
                {initial}
              </div>
            )}
            <span className="hidden sm:inline font-medium max-w-[120px] truncate">
              {displayHandle}
            </span>
          </button>

          {isOpen && (
            <div
              className="absolute right-0 mt-2 w-56 rounded-2xl liquid-glass-dropdown py-2 z-50 animate-in fade-in zoom-in-95 duration-150"
              style={{
                WebkitBackdropFilter: 'blur(28px) saturate(135%)',
                backdropFilter: 'blur(28px) saturate(135%)',
              }}
            >
              <div className="px-4 py-2.5 border-b border-white/5">
                <p className="text-xs font-bold text-white truncate">
                  {displayHandle}
                </p>
                <p className="text-[11px] text-zinc-400 truncate mt-0.5">
                  {user?.email || ''}
                </p>
                <div className="mt-2 flex items-center gap-1.5 text-[10px] text-primary font-semibold uppercase tracking-wider">
                  <img src="/logo.png" alt="MELØ" className="w-3.5 h-3.5 object-contain" />
                  <span>MELØ High Fidelity</span>
                </div>
              </div>

              <div className="p-1 space-y-0.5">
                <button
                  onClick={() => {
                    const next = togglePrivateSession();
                    setIsOpen(false);
                    toast(next ? 'Private Session on — history & taste paused' : 'Private Session off');
                  }}
                  className="w-full flex items-center justify-between gap-2.5 px-3 py-2 rounded-xl text-xs font-semibold text-zinc-300 hover:text-white hover:bg-white/10 transition-colors text-left active:scale-95 cursor-pointer"
                >
                  <span className="flex items-center gap-2.5">
                    <EyeOff className={`w-4 h-4 ${isPrivateSession ? 'text-amber-400' : 'text-zinc-400'}`} />
                    <span>Private Session</span>
                  </span>
                  <span className={`text-[10px] font-bold uppercase ${isPrivateSession ? 'text-amber-400' : 'text-zinc-500'}`}>
                    {isPrivateSession ? 'On' : 'Off'}
                  </span>
                </button>

                <button
                  onClick={() => {
                    setIsOpen(false);
                    openSettingsModal();
                  }}
                  className="w-full flex items-center gap-2.5 px-3 py-2 rounded-xl text-xs font-semibold text-zinc-300 hover:text-white hover:bg-white/10 transition-colors text-left active:scale-95 cursor-pointer"
                >
                  <Settings className="w-4 h-4 text-primary" />
                  <span>App Settings</span>
                </button>

                {user && user.id !== 'guest' ? (
                  <button
                    onClick={handleLogout}
                    className="w-full flex items-center gap-2.5 px-3 py-2 rounded-xl text-xs font-semibold text-red-400 hover:text-red-300 hover:bg-red-500/10 transition-colors text-left active:scale-95 cursor-pointer"
                  >
                    <LogOut className="w-4 h-4" />
                    <span>Log Out</span>
                  </button>
                ) : (
                  <button
                    onClick={() => {
                      setIsOpen(false);
                      router.push('/login');
                    }}
                    className="w-full flex items-center gap-2.5 px-3 py-2 rounded-xl text-xs font-semibold text-white hover:bg-white/10 transition-colors text-left active:scale-95 cursor-pointer"
                  >
                    <svg className="w-4 h-4 shrink-0" viewBox="0 0 24 24">
                      <path fill="#4285F4" d="M22.56 12.25c0-.78-.07-1.53-.2-2.25H12v4.26h5.92c-.26 1.37-1.04 2.53-2.21 3.31v2.77h3.57c2.08-1.92 3.28-4.74 3.28-8.09z" />
                      <path fill="#34A853" d="M12 23c2.97 0 5.46-.98 7.28-2.66l-3.57-2.77c-.98.66-2.23 1.06-3.71 1.06-2.86 0-5.29-1.93-6.16-4.53H2.18v2.84C3.99 20.53 7.7 23 12 23z" />
                      <path fill="#FBBC05" d="M5.84 14.09c-.22-.66-.35-1.36-.35-2.09s.13-1.43.35-2.09V7.06H2.18C1.43 8.55 1 10.22 1 12s.43 3.45 1.18 4.94l2.85-2.22.81-.63z" />
                      <path fill="#EA4335" d="M12 5.38c1.62 0 3.06.56 4.21 1.64l3.15-3.15C17.45 2.09 14.97 1 12 1 7.7 1 3.99 3.47 2.18 7.06l3.66 2.84c.87-2.6 3.3-4.52 6.16-4.52z" />
                    </svg>
                    <span>Sign In with Google</span>
                  </button>
                )}
              </div>
            </div>
          )}
        </div>
      </div>
    </header>
  );
}
