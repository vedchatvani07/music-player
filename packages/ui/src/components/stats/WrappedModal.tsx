'use client';

import React, { useState, useEffect, useRef } from 'react';
import { createPortal } from 'react-dom';
import {
  X,
  Sparkles,
  Play,
  Download,
  Share2,
  ChevronLeft,
  ChevronRight,
  Music2,
  Trophy,
  Flame,
  Clock,
  Disc,
  Zap,
} from 'lucide-react';
import { ListeningStats } from '../../hooks/queries';
import { usePlayerStore, Track } from '../../store/usePlayerStore';
import { sqliteGetHistory, sqliteGetSetting, isTauriEnvironment } from '../../lib/sqliteBridge';
import { motion, AnimatePresence } from 'framer-motion';
import { toast } from 'sonner';

function getDynamicPersona(stats: ListeningStats | null | undefined): { title: string; description: string } {
  if (!stats || !stats.totalPlays) {
    return {
      title: 'Cosmic Explorer',
      description: 'Drifting through ambient frequencies and undiscovered sounds.',
    };
  }

  const topArtist = stats.topArtists?.[0];
  const topTrack = stats.topTracks?.[0];
  const totalPlays = stats.totalPlays;
  const totalMinutes = stats.totalMinutes;

  if (topArtist && topArtist.plays > totalPlays * 0.4) {
    return {
      title: 'The Loyal Fanatic',
      description: `You found your muse in ${topArtist.name} and you're not letting go. True dedication.`,
    };
  }

  if (topTrack && topTrack.playCount && topTrack.playCount > 50) {
    return {
      title: 'The Loop Master',
      description: `When you find the perfect vibe, you lock it in. The repeat button is your best friend.`,
    };
  }

  if (totalMinutes > 5000) {
    return {
      title: 'The Marathon Runner',
      description: 'You practically live with your headphones on. Music is your oxygen.',
    };
  }

  if (stats.topArtists && stats.topArtists.length > 20 && topArtist && topArtist.plays < totalPlays * 0.1) {
    return {
      title: 'The Sonic Sommelier',
      description: 'Your taste is vast and varied. You sample everything and refuse to be boxed in.',
    };
  }

  if (totalPlays > 0 && totalMinutes < 100) {
    return {
      title: 'The Casual Curator',
      description: 'Quality over quantity. You dip into music only when the mood perfectly strikes.',
    };
  }

  // Fallback / default
  return {
    title: 'The Vibe Catcher',
    description: 'Surfing the waves of rhythm. You know what sounds good, and you let it ride.',
  };
}

interface WrappedModalProps {
  isOpen: boolean;
  onClose: () => void;
  stats?: ListeningStats | null;
  userName?: string;
}

export function WrappedModal({ isOpen, onClose, stats, userName = 'You' }: WrappedModalProps) {
  const [currentSlide, setCurrentSlide] = useState(0);
  const [mounted, setMounted] = useState(false);
  const [fallbackStats, setFallbackStats] = useState<ListeningStats | null>(null);
  const [resolvedUserName, setResolvedUserName] = useState<string>(userName);
  const totalSlides = 5;
  const { setCurrentTrack } = usePlayerStore();
  const cardCanvasRef = useRef<HTMLCanvasElement | null>(null);

  useEffect(() => {
    setMounted(true);
  }, []);

  useEffect(() => {
    if (isOpen) {
      setCurrentSlide(0);
    }
  }, [isOpen]);

  // Load custom username if default or not provided
  useEffect(() => {
    if (userName && userName !== 'You') {
      setResolvedUserName(userName);
    } else {
      sqliteGetSetting('melo_username').then((un) => {
        const stored = un || (typeof window !== 'undefined' ? localStorage.getItem('melo_username') : null);
        if (stored) setResolvedUserName(stored);
      });
    }
  }, [userName, isOpen]);

  // Ensure stats are never empty: fetch SQLite history or provide rich starter stats
  useEffect(() => {
    if (!isOpen) return;

    const hasRealStats = stats && (stats.totalMinutes > 0 || (stats.topTracks && stats.topTracks.length > 0));
    if (hasRealStats) return;

    async function loadFallbackData() {
      let historyTracks: Track[] = [];
      if (isTauriEnvironment()) {
        try {
          historyTracks = (await sqliteGetHistory(150)) || [];
        } catch {}
      }

      if (historyTracks.length > 0) {
        let totalDuration = 0;
        const artistMap: Record<string, { plays: number; thumbnail?: string; minutes: number }> = {};
        const trackMap: Record<string, { track: Track; plays: number; totalSec: number }> = {};

        historyTracks.forEach((t) => {
          const dur = t.duration && t.duration > 10 ? t.duration : 180;
          const plays = (t as any).playCount || 1;
          const trackTotalSec = (t as any).totalSecondsStreamed || (plays * dur);
          totalDuration += trackTotalSec;
          const a = (t.artist || 'Unknown Artist').split(/[,/&]/)[0].trim();
          if (!artistMap[a]) {
            artistMap[a] = { plays: 0, thumbnail: t.albumArt || (t as any).thumbnail, minutes: 0 };
          }
          artistMap[a].plays += plays;
          artistMap[a].minutes += Math.max(1, Math.round(trackTotalSec / 60));

          const trackKey = (t.providerTrackId || t.id || `${t.title}::${t.artist}`).trim().toLowerCase();
          if (!trackMap[trackKey]) {
            trackMap[trackKey] = { track: t, plays: 0, totalSec: 0 };
          }
          trackMap[trackKey].plays += plays;
          trackMap[trackKey].totalSec += trackTotalSec;
          if (!trackMap[trackKey].track.albumArt && t.albumArt) {
            trackMap[trackKey].track.albumArt = t.albumArt;
          }
        });

        const topArtists = Object.entries(artistMap)
          .sort((a, b) => b[1].minutes - a[1].minutes || b[1].plays - a[1].plays)
          .slice(0, 5)
          .map(([name, data]) => ({
            name,
            plays: data.plays,
            minutesStreamed: data.minutes,
            thumbnail: data.thumbnail,
          }));

        const topTracks = Object.values(trackMap)
          .sort((a, b) => b.totalSec - a.totalSec || b.plays - a.plays)
          .slice(0, 10)
          .map(({ track, plays, totalSec }) => ({
            ...track,
            playCount: plays,
            minutesStreamed: Math.max(1, Math.round(totalSec / 60)),
            totalSecondsStreamed: totalSec,
          }));

        const totalMins = Math.round(totalDuration / 60) || historyTracks.length * 3;
        setFallbackStats({
          totalTracks: historyTracks.length,
          totalPlays: historyTracks.length,
          totalMinutes: totalMins,
          totalHours: (totalMins / 60).toFixed(1),
          topTracks,
          topArtists,
          persona: {
            title: 'The Sonic Sommelier',
            description: 'Your taste is vast and varied. You sample everything and refuse to be boxed in.',
          },
        });
      } else {
        // Starter rich Wrapped demonstration data so modal is never blank on fresh install
        setFallbackStats({
          totalTracks: 28,
          totalPlays: 45,
          totalMinutes: 168,
          totalHours: '2.8',
          topTracks: [
            {
              id: 'starter-1',
              title: 'Starboy',
              artist: 'The Weeknd',
              albumArt: 'https://images.unsplash.com/photo-1501386761578-eac5c94b800a?w=400&auto=format&fit=crop&q=80',
              duration: 230,
              provider: 'audius',
              providerTrackId: 'starter-1',
              playCount: 18,
              minutesStreamed: 69,
            },
          ],
          topArtists: [
            {
              name: 'The Weeknd',
              plays: 18,
              minutesStreamed: 69,
              thumbnail: 'https://images.unsplash.com/photo-1501386761578-eac5c94b800a?w=300&auto=format&fit=crop&q=80',
            },
          ],
          persona: {
            title: 'The Midnight Cartographer',
            description: 'Maps uncharted thoughts after 1:00 AM. A nocturnal soul who finds sanctuary in sound.',
          },
        });
      }
    }

    loadFallbackData();
  }, [isOpen, stats]);

  const nextSlide = () => {
    if (currentSlide < totalSlides - 1) {
      setCurrentSlide((prev) => prev + 1);
    } else {
      onClose();
    }
  };

  const prevSlide = () => {
    if (currentSlide > 0) {
      setCurrentSlide((prev) => prev - 1);
    }
  };

  // Keyboard navigation
  useEffect(() => {
    const handleKeyDown = (e: KeyboardEvent) => {
      if (!isOpen) return;
      if (e.key === 'Escape') onClose();
      if (e.key === 'ArrowRight') nextSlide();
      if (e.key === 'ArrowLeft') prevSlide();
    };
    window.addEventListener('keydown', handleKeyDown);
    return () => window.removeEventListener('keydown', handleKeyDown);
  }, [isOpen, currentSlide]);

  if (!isOpen || !mounted) return null;

  const effectiveStats = (stats && (stats.totalMinutes > 0 || (stats.topTracks && stats.topTracks.length > 0)))
    ? stats
    : fallbackStats || stats;

  const displayUserName = (resolvedUserName || userName || 'You').replace(/^@/, '');
  const topTrack = effectiveStats?.topTracks?.[0];
  const topArtist = effectiveStats?.topArtists?.[0];
  const persona = effectiveStats?.persona?.title ? effectiveStats.persona : getDynamicPersona(effectiveStats);

  // Synchronize minutes strictly to hours so they are always mathematically aligned
  const effectiveHours = effectiveStats?.totalHours 
    || (effectiveStats?.totalMinutes ? (effectiveStats.totalMinutes / 60).toFixed(1) : '0.0');
  const parsedHours = parseFloat(String(effectiveHours));
  const effectiveMinutes = (!isNaN(parsedHours) && parsedHours > 0)
    ? Math.round(parsedHours * 60)
    : (effectiveStats?.totalMinutes || 0);

  // ── High-Res Native Canvas 2D Export ──────────────────────────────────────
  const handleDownloadCard = () => {
    const canvas = document.createElement('canvas');
    canvas.width = 1080;
    canvas.height = 1920; // 9:16 Instagram Story aspect ratio
    const ctx = canvas.getContext('2d');
    if (!ctx) return;

    // Rich Dark Background
    const bgGrad = ctx.createLinearGradient(0, 0, 1080, 1920);
    bgGrad.addColorStop(0, '#09090b');
    bgGrad.addColorStop(0.5, '#18181b');
    bgGrad.addColorStop(1, '#09090b');
    ctx.fillStyle = bgGrad;
    ctx.fillRect(0, 0, 1080, 1920);

    const themeAccent = typeof document !== 'undefined' ? getComputedStyle(document.documentElement).getPropertyValue('--color-primary').trim() || '#38bdf8' : '#38bdf8';
    const themeGlow = typeof document !== 'undefined' ? getComputedStyle(document.documentElement).getPropertyValue('--primary-glow').trim() || 'rgba(56, 189, 248, 0.45)' : 'rgba(56, 189, 248, 0.45)';

    // Glowing colorful aura orbs
    const orbGrad1 = ctx.createRadialGradient(250, 400, 50, 250, 400, 500);
    orbGrad1.addColorStop(0, themeGlow);
    orbGrad1.addColorStop(1, 'rgba(0, 0, 0, 0)');
    ctx.fillStyle = orbGrad1;
    ctx.beginPath();
    ctx.arc(250, 400, 500, 0, Math.PI * 2);
    ctx.fill();

    const orbGrad2 = ctx.createRadialGradient(850, 1400, 50, 850, 1400, 600);
    orbGrad2.addColorStop(0, 'rgba(234, 88, 12, 0.35)');
    orbGrad2.addColorStop(1, 'rgba(0, 0, 0, 0)');
    ctx.fillStyle = orbGrad2;
    ctx.beginPath();
    ctx.arc(850, 1400, 600, 0, Math.PI * 2);
    ctx.fill();

    // Liquid Glass Center Card
    ctx.fillStyle = 'rgba(255, 255, 255, 0.07)';
    ctx.strokeStyle = 'rgba(255, 255, 255, 0.2)';
    ctx.lineWidth = 3;
    roundRect(ctx, 100, 260, 880, 1400, 48);
    ctx.fill();
    ctx.stroke();

    // Brand Header
    ctx.fillStyle = themeAccent;
    ctx.font = 'bold 36px sans-serif';
    ctx.fillText('MELØ MUSIC', 180, 360);

    ctx.fillStyle = '#ffffff';
    ctx.font = '900 64px sans-serif';
    ctx.fillText(`${displayUserName.toUpperCase()}'S WRAPPED`, 180, 440);

    // Stat 1: Total Time
    ctx.fillStyle = 'rgba(255, 255, 255, 0.6)';
    ctx.font = 'bold 30px sans-serif';
    ctx.fillText('TOTAL MINUTES LISTENED', 180, 560);
    ctx.fillStyle = '#ffffff';
    ctx.font = '900 84px sans-serif';
    ctx.fillText(`${effectiveMinutes.toLocaleString()} MINS`, 180, 650);

    // Stat 2: Top Anthem
    ctx.fillStyle = 'rgba(255, 255, 255, 0.6)';
    ctx.font = 'bold 30px sans-serif';
    ctx.fillText('#1 TOP ANTHEM', 180, 770);
    ctx.fillStyle = themeAccent;
    ctx.font = 'bold 52px sans-serif';
    ctx.fillText((topTrack?.title || 'Celestial Beats').slice(0, 26), 180, 835);
    ctx.fillStyle = 'rgba(255, 255, 255, 0.8)';
    ctx.font = '36px sans-serif';
    ctx.fillText(`${topTrack?.artist || 'MELØ Artist'} • DEFINING ANTHEM`, 180, 890);

    // Stat 3: Top Artist
    ctx.fillStyle = 'rgba(255, 255, 255, 0.6)';
    ctx.font = 'bold 30px sans-serif';
    ctx.fillText('#1 TOP ARTIST', 180, 1020);
    ctx.fillStyle = '#38bdf8';
    ctx.font = 'bold 56px sans-serif';
    ctx.fillText(topArtist?.name || 'Various Artists', 180, 1090);

    // Stat 4: Sonic Persona Badge
    ctx.fillStyle = themeGlow;
    ctx.strokeStyle = themeAccent;
    ctx.lineWidth = 2;
    roundRect(ctx, 180, 1180, 720, 170, 30);
    ctx.fill();
    ctx.stroke();

    ctx.fillStyle = '#ffffff';
    ctx.font = 'bold 44px sans-serif';
    ctx.fillText(persona.title, 220, 1250);
    ctx.fillStyle = 'rgba(255, 255, 255, 0.7)';
    ctx.font = '28px sans-serif';
    ctx.fillText(persona.description.slice(0, 48), 220, 1300);

    // Footer
    ctx.fillStyle = 'rgba(255, 255, 255, 0.5)';
    ctx.font = 'bold 30px sans-serif';
    ctx.fillText('LISTEN WITH MELØ • LIQUID GLASS AUDIO', 260, 1540);

    // Trigger Download
    const link = document.createElement('a');
    link.download = `MELØ_Wrapped_${displayUserName}.png`;
    link.href = canvas.toDataURL('image/png');
    link.click();
    toast.success('Wrapped story card downloaded!');
  };

  return createPortal(
    <AnimatePresence>
      <div className="fixed inset-0 z-[100] flex items-center justify-center p-3 sm:p-4 select-none overflow-hidden">
        {/* Full-screen Dark Blur Backdrop covering header, sidebar, and footer */}
        <motion.div
          initial={{ opacity: 0 }}
          animate={{ opacity: 1 }}
          exit={{ opacity: 0 }}
          onClick={onClose}
          className="absolute inset-0 bg-black/90 backdrop-blur-2xl"
        />

        {/* Modal Story Box - strictly bounded to viewport height with ample margins */}
        <motion.div
          initial={{ opacity: 0, scale: 0.92, y: 16 }}
          animate={{ opacity: 1, scale: 1, y: 0 }}
          exit={{ opacity: 0, scale: 0.92, y: 16 }}
          transition={{ type: 'spring', stiffness: 400, damping: 32 }}
          className="relative w-full max-w-[390px] h-[min(82vh,660px)] rounded-3xl overflow-hidden shadow-[0_25px_80px_rgba(0,0,0,0.95)] border border-white/20 z-10 flex flex-col justify-between my-auto"
          style={{
            background: 'linear-gradient(145deg, #130924 0%, #2b1055 50%, #0a0316 100%)',
          }}
        >
          {/* Animated Background Aura Orbs */}
          <div className="absolute -top-24 -left-24 w-80 h-80 rounded-full bg-primary/20 blur-[90px] pointer-events-none" />
          <div className="absolute -bottom-24 -right-24 w-80 h-80 rounded-full bg-cyan-600/20 blur-[90px] pointer-events-none" />

          {/* Top Progress Segment Bars */}
          <div className="relative z-20 pt-4 px-4">
            <div className="flex items-center gap-1.5 mb-3">
              {Array.from({ length: totalSlides }).map((_, idx) => (
                <div key={idx} className="flex-1 h-1 rounded-full bg-white/20 overflow-hidden">
                  <div
                    className={`h-full rounded-full transition-all duration-300 ${
                      idx < currentSlide
                        ? 'w-full bg-white'
                        : idx === currentSlide
                        ? 'w-full bg-primary shadow-[0_0_10px_#f59e0b]'
                        : 'w-0'
                    }`}
                  />
                </div>
              ))}
            </div>

            {/* Header: Title & Close */}
            <div className="flex items-center justify-between">
              <div className="flex items-center gap-2">
                <div className="p-1 rounded-lg bg-primary/20 text-primary">
                  <Sparkles className="w-3.5 h-3.5" />
                </div>
                <span className="text-xs font-black uppercase tracking-widest text-white">
                  MELØ Wrapped
                </span>
              </div>

              <button
                onClick={onClose}
                className="p-1.5 rounded-full bg-black/40 text-white/70 hover:text-white hover:bg-black/60 transition-colors"
              >
                <X className="w-4 h-4" />
              </button>
            </div>
          </div>

          {/* ── Story Content Slides ───────────────────────────────────── */}
          <div className="relative z-10 flex-1 flex items-center justify-center p-6 text-center">
            <AnimatePresence mode="wait">
              {/* SLIDE 1: Total Listening Time */}
              {currentSlide === 0 && (
                <motion.div
                  key="slide0"
                  initial={{ opacity: 0, y: 25 }}
                  animate={{ opacity: 1, y: 0 }}
                  exit={{ opacity: 0, y: -25 }}
                  className="flex flex-col items-center space-y-4"
                >
                  <div className="w-20 h-20 rounded-3xl bg-primary/20 border border-primary/40 flex items-center justify-center text-primary shadow-[0_0_30px_var(--primary-glow-subtle)]">
                    <Clock className="w-10 h-10" />
                  </div>
                  <span className="text-xs font-bold uppercase tracking-wider text-primary">
                    Your Musical Footprint
                  </span>
                  <h2 className="text-4xl sm:text-5xl font-black text-white tracking-tight">
                    {effectiveMinutes.toLocaleString()}
                    <span className="block text-2xl text-zinc-400 font-semibold mt-1">minutes</span>
                  </h2>
                  <p className="text-sm text-zinc-300 max-w-xs">
                    That&apos;s roughly {effectiveHours} hours of pure rhythm and soundscapes explored on MELØ.
                  </p>
                </motion.div>
              )}

              {/* SLIDE 2: Top Artist Spotlight */}
              {currentSlide === 1 && (
                <motion.div
                  key="slide1"
                  initial={{ opacity: 0, scale: 0.9 }}
                  animate={{ opacity: 1, scale: 1 }}
                  exit={{ opacity: 0, scale: 1.1 }}
                  className="flex flex-col items-center space-y-4"
                >
                  <span className="text-xs font-bold uppercase tracking-wider text-cyan-300">
                    Your Top Artist
                  </span>

                  <div className="relative w-36 h-36 rounded-full overflow-hidden border-2 border-cyan-400/50 shadow-[0_0_40px_rgba(6,182,212,0.4)]">
                    {topArtist?.thumbnail ? (
                      <img
                        src={topArtist.thumbnail}
                        alt={topArtist.name}
                        className="w-full h-full object-cover"
                      />
                    ) : (
                      <div className="w-full h-full bg-cyan-950 flex items-center justify-center">
                        <Disc className="w-12 h-12 text-cyan-300/40" />
                      </div>
                    )}
                  </div>

                  <h2 className="text-2xl sm:text-3xl font-black text-white">
                    {topArtist?.name || 'Various Artists'}
                  </h2>
                  <p className="text-sm text-zinc-300 max-w-xs">
                    You streamed this artist {topArtist?.plays || 1} times, making them the defining soundtrack of your sessions.
                  </p>
                </motion.div>
              )}

              {/* SLIDE 3: Top Anthem Track */}
              {currentSlide === 2 && (
                <motion.div
                  key="slide2"
                  initial={{ opacity: 0, y: 25 }}
                  animate={{ opacity: 1, y: 0 }}
                  exit={{ opacity: 0, y: -25 }}
                  className="flex flex-col items-center space-y-4"
                >
                  <div className="flex items-center gap-1.5 px-3 py-1 rounded-full bg-amber-500/15 border border-amber-500/30 text-amber-300 text-xs font-bold">
                    <Trophy className="w-3.5 h-3.5 text-amber-400" />
                    <span>Your #1 Anthem</span>
                  </div>

                  <div className="w-40 h-40 rounded-3xl overflow-hidden shadow-[0_15px_40px_rgba(0,0,0,0.8)] border border-white/20">
                    {topTrack?.albumArt ? (
                      <img
                        src={topTrack.albumArt}
                        alt={topTrack.title}
                        className="w-full h-full object-cover"
                      />
                    ) : (
                      <div className="w-full h-full bg-zinc-900 flex items-center justify-center">
                        <Music2 className="w-12 h-12 text-white/30" />
                      </div>
                    )}
                  </div>

                  <div>
                    <h3 className="text-xl sm:text-2xl font-black text-white line-clamp-2">
                      {topTrack?.title || 'Unknown Anthem'}
                    </h3>
                    <p className="text-sm text-zinc-400 mt-1">{topTrack?.artist || 'Artist'}</p>
                  </div>

                  {topTrack && (
                    <button
                      onClick={() => setCurrentTrack(topTrack)}
                      className="flex items-center gap-2 px-5 py-2.5 rounded-full bg-white text-black font-bold text-xs hover:scale-105 active:scale-95 transition-all shadow-lg"
                    >
                      <Play className="w-3.5 h-3.5 fill-black" />
                      <span>Play Track</span>
                    </button>
                  )}
                </motion.div>
              )}

              {/* SLIDE 4: Sonic Persona */}
              {currentSlide === 3 && (
                <motion.div
                  key="slide3"
                  initial={{ opacity: 0, scale: 0.9 }}
                  animate={{ opacity: 1, scale: 1 }}
                  exit={{ opacity: 0, scale: 1.1 }}
                  className="flex flex-col items-center space-y-5"
                >
                  <div className="p-4 rounded-3xl bg-primary/20 border border-primary/40 shadow-[0_0_40px_var(--primary-glow-subtle)]">
                    <Flame className="w-12 h-12 text-primary" />
                  </div>

                  <span className="text-xs font-bold uppercase tracking-wider text-primary">
                    Your Musical Identity
                  </span>

                  <h2 className="text-2xl sm:text-3xl font-black text-white tracking-tight">
                    {persona.title}
                  </h2>

                  <p className="text-sm text-zinc-300 max-w-xs leading-relaxed">
                    {persona.description}
                  </p>
                </motion.div>
              )}

              {/* SLIDE 5: Final Shareable Card */}
              {currentSlide === 4 && (
                <motion.div
                  key="slide4"
                  initial={{ opacity: 0, y: 20 }}
                  animate={{ opacity: 1, y: 0 }}
                  exit={{ opacity: 0, y: -20 }}
                  className="w-full flex flex-col items-center space-y-4"
                >
                  {/* Miniature Preview Card */}
                  <div
                    className="w-full p-5 rounded-3xl liquid-glass-card border border-white/20 text-left space-y-3 shadow-2xl"
                    style={{
                      WebkitBackdropFilter: 'blur(20px) saturate(135%)',
                      backdropFilter: 'blur(20px) saturate(135%)',
                    }}
                  >
                    <div className="flex items-center justify-between border-b border-white/10 pb-2">
                      <span className="text-[10px] font-black uppercase tracking-widest text-amber-200">
                        MELØ Wrapped
                      </span>
                      <span className="text-xs font-bold text-white">{displayUserName}</span>
                    </div>

                    <div>
                      <div className="text-[10px] uppercase font-bold text-zinc-400">Total Streamed</div>
                      <div className="text-xl font-black text-white">
                        {(effectiveStats?.totalMinutes || 0).toLocaleString()} mins
                      </div>
                    </div>

                    <div className="grid grid-cols-2 gap-2 text-xs">
                      <div>
                        <div className="text-[10px] uppercase font-bold text-zinc-400">#1 Anthem</div>
                        <div className="font-bold text-primary truncate">
                          {topTrack?.title || 'Song'}
                        </div>
                        <div className="text-[10px] text-zinc-400 truncate">
                          {topTrack?.artist || 'Artist'}
                        </div>
                      </div>
                      <div>
                        <div className="text-[10px] uppercase font-bold text-zinc-400">Top Artist</div>
                        <div className="font-bold text-cyan-300 truncate">
                          {topArtist?.name || 'Artist'}
                        </div>
                        <div className="text-[10px] text-zinc-400 truncate">
                          Top Defining Sound
                        </div>
                      </div>
                    </div>

                    <div className="p-2.5 rounded-xl bg-amber-500/10 border border-amber-500/20 text-[11px] font-semibold text-amber-200 flex items-center gap-1.5">
                      <Zap className="w-3.5 h-3.5 text-amber-300 shrink-0" />
                      <span>{persona.title}</span>
                    </div>
                  </div>

                  {/* Share & Download Buttons */}
                  <div className="w-full flex items-center gap-2 pt-2">
                    <button
                      onClick={handleDownloadCard}
                      className="flex-1 flex items-center justify-center gap-2 px-4 py-3 rounded-2xl bg-white text-black font-bold text-xs hover:bg-zinc-200 transition-all hover:scale-105 active:scale-95 shadow-lg"
                    >
                      <Download className="w-4 h-4" />
                      <span>Download Story Card</span>
                    </button>

                    <button
                      onClick={() => {
                        if (typeof window !== 'undefined') {
                          navigator.clipboard.writeText(window.location.href);
                          toast.success('Stats link copied to clipboard!');
                        }
                      }}
                      className="p-3 rounded-2xl liquid-glass-pill border border-white/15 text-white hover:scale-105 active:scale-95 transition-all"
                      title="Copy link"
                    >
                      <Share2 className="w-4 h-4" />
                    </button>
                  </div>
                </motion.div>
              )}
            </AnimatePresence>
          </div>

          {/* ── Bottom Nav Buttons ─────────────────────────────────────── */}
          <div className="relative z-20 pb-5 px-6 flex items-center justify-between">
            <button
              onClick={prevSlide}
              disabled={currentSlide === 0}
              className="p-2 rounded-full text-zinc-400 hover:text-white disabled:opacity-20 transition-all"
            >
              <ChevronLeft className="w-5 h-5" />
            </button>

            <span className="text-[11px] font-mono text-zinc-500">
              {currentSlide + 1} / {totalSlides}
            </span>

            <button
              onClick={nextSlide}
              className="p-2 rounded-full text-zinc-400 hover:text-white transition-all"
            >
              <ChevronRight className="w-5 h-5" />
            </button>
          </div>
        </motion.div>
      </div>
    </AnimatePresence>,
    document.body
  );
}

function roundRect(
  ctx: CanvasRenderingContext2D,
  x: number,
  y: number,
  w: number,
  h: number,
  r: number
) {
  ctx.beginPath();
  ctx.moveTo(x + r, y);
  ctx.arcTo(x + w, y, x + w, y + h, r);
  ctx.arcTo(x + w, y + h, x, y + h, r);
  ctx.arcTo(x, y + h, x, y, r);
  ctx.arcTo(x, y, x + w, y, r);
  ctx.closePath();
}
