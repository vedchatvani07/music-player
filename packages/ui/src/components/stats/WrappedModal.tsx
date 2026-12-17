'use client';

import React, { useEffect, useMemo, useState } from 'react';
import { createPortal } from 'react-dom';
import {
  Award,
  BookmarkPlus,
  ChevronLeft,
  ChevronRight,
  Clock,
  Disc,
  Download,
  Flame,
  Music2,
  Play,
  Share2,
  Sparkles,
  Trophy,
  Volume2,
  VolumeX,
  X,
  Zap,
} from 'lucide-react';
import { AnimatePresence, motion } from 'framer-motion';
import { useQueryClient } from '@tanstack/react-query';
import { toast } from 'sonner';
import { ListeningStats } from '../../hooks/queries';
import { usePlayerStore, Track } from '../../store/usePlayerStore';
import { useOfflineSync } from '../../hooks/useOfflineSync';
import {
  isTauriEnvironment,
  sqliteGetFavorites,
  sqliteGetHistory,
  sqliteGetSetting,
  sqliteSavePlaylist,
  sqliteSetPlaylistTracks,
} from '../../lib/sqliteBridge';
import { loadTasteProfile } from '../../lib/recEngine/tasteStore';
import { formatUsername } from '../../lib/username';
import {
  computeWrappedReport,
  getAvailableWrappedEditions,
  getDefaultLiveWrappedEdition,
  type WrappedEdition,
  type WrappedReport,
} from '../../lib/wrappedEngine';

interface WrappedModalProps {
  isOpen: boolean;
  onClose: () => void;
  stats?: ListeningStats | null;
  userName?: string;
  initialEditionKey?: string;
}

export function WrappedModal({
  isOpen,
  onClose,
  stats,
  userName = 'You',
  initialEditionKey,
}: WrappedModalProps) {
  const [historyTracks, setHistoryTracks] = useState<Track[]>([]);
  const [favoriteTracks, setFavoriteTracks] = useState<Track[]>([]);
  const [previewMuted, setPreviewMuted] = useState(true);
  const [savingPlaylist, setSavingPlaylist] = useState(false);
  const [savedPlaylistId, setSavedPlaylistId] = useState<string | null>(null);

  const totalSlides = 6;
  const queryClient = useQueryClient();
  const { setCurrentTrack, setQueue } = usePlayerStore();
  const { downloadedTracks } = useOfflineSync();
  const downloadedCount = Object.keys(downloadedTracks || {}).length;

  const editions = useMemo(() => {
    const timestamps = historyTracks
      .map((t) => Number((t as any).playedAt || (t as any).played_at || (t as any).timestamp || 0))
      .filter((n) => n > 0);
    const earned = getAvailableWrappedEditions(timestamps);
    return earned.length > 0 ? earned : [getDefaultLiveWrappedEdition()];
  }, [historyTracks]);
  const [selectedEditionKey, setSelectedEditionKey] = useState<string>(
    initialEditionKey || editions[0]?.key || ''
  );

  const [currentSlide, setCurrentSlide] = useState(0);
  const [mounted, setMounted] = useState(false);
  const [resolvedUserName, setResolvedUserName] = useState<string>(userName);

  useEffect(() => {
    setMounted(true);
  }, []);

  useEffect(() => {
    if (initialEditionKey) setSelectedEditionKey(initialEditionKey);
  }, [initialEditionKey]);

  useEffect(() => {
    if (isOpen) {
      setCurrentSlide(0);
      setSavedPlaylistId(null);
    }
  }, [isOpen, selectedEditionKey]);

  useEffect(() => {
    if (userName && userName !== 'You') {
      setResolvedUserName(formatUsername(userName) || 'You');
    } else if (isOpen) {
      sqliteGetSetting('melo_username').then((un) => {
        const stored =
          un || (typeof window !== 'undefined' ? localStorage.getItem('melo_username') : null);
        if (stored) {
          setResolvedUserName(formatUsername(stored) || 'You');
        }
      });
    }
  }, [userName, isOpen]);

  useEffect(() => {
    if (!isOpen) return;
    async function loadWrappedInputs() {
      let hist: Track[] = [];
      let favs: Track[] = [];
      if (isTauriEnvironment()) {
        try {
          const [h, f] = await Promise.all([
            sqliteGetHistory(300),
            sqliteGetFavorites(),
          ]);
          hist = h || [];
          favs = f || [];
        } catch {}
      }
      if (hist.length === 0 && stats?.topTracks && stats.topTracks.length > 0) {
        hist = stats.topTracks as Track[];
      }
      setHistoryTracks(hist);
      setFavoriteTracks(favs);
    }
    void loadWrappedInputs();
  }, [isOpen, stats]);

  const activeEdition: WrappedEdition = useMemo(() => {
    return editions.find((e) => e.key === selectedEditionKey) || editions[0];
  }, [editions, selectedEditionKey]);

  const report: WrappedReport = useMemo(() => {
    const tasteAny = loadTasteProfile() as any;
    const wavelengthRaw =
      typeof window !== 'undefined'
        ? Number(localStorage.getItem('melo_wavelength_sessions_count') || '0')
        : 0;
    const vibes = Array.isArray(tasteAny?.recentMoodTags) ? tasteAny.recentMoodTags : [];
    const langs = Array.isArray(tasteAny?.onboardingLanguages)
      ? tasteAny.onboardingLanguages
      : Array.isArray(tasteAny?.languages)
      ? tasteAny.languages
      : [];

    return computeWrappedReport({
      edition: activeEdition,
      historyTracks,
      favorites: favoriteTracks,
      preferredLanguages: langs,
      vibeTags: vibes,
      wavelengthSessions: Number.isFinite(wavelengthRaw) ? wavelengthRaw : 0,
      downloadedCount,
      isPreviewLive: true,
    });
  }, [activeEdition, historyTracks, favoriteTracks, downloadedCount]);

  const effectiveMinutes =
    report.totalMinutes > 0
      ? report.totalMinutes
      : stats?.totalMinutes || 0;
  const effectiveHours =
    report.totalMinutes > 0
      ? report.totalHours
      : stats?.totalHours || (effectiveMinutes / 60).toFixed(1);

  const topTrack = report.topTracks[0] || (stats?.topTracks?.[0] as any);
  const topArtist = report.topArtists[0] || (stats?.topArtists?.[0] as any);
  const displayUserName = (resolvedUserName || 'You').replace(/^@/, '');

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

  const handleSaveWrappedPlaylist = async () => {
    if (savingPlaylist || report.wrappedPlaylist.length === 0) return;
    setSavingPlaylist(true);
    try {
      const playlistId = `wrapped_${activeEdition.key}`;
      await sqliteSavePlaylist({
        id: playlistId,
        name: activeEdition.playlistTitle,
        description: `Your ${activeEdition.shortLabel} anthems & deep cuts`,
        coverImage: report.wrappedPlaylist[0]?.albumArt || undefined,
      });
      await sqliteSetPlaylistTracks(playlistId, report.wrappedPlaylist);
      setSavedPlaylistId(playlistId);
      queryClient.invalidateQueries({ queryKey: ['playlists'] });
      toast.success(`Saved "${activeEdition.playlistTitle}" to Library`);
    } catch {
      toast.error('Could not save Wrapped playlist');
    } finally {
      setSavingPlaylist(false);
    }
  };

  const handleDownloadCard = () => {
    const canvas = document.createElement('canvas');
    canvas.width = 1080;
    canvas.height = 1920;
    const ctx = canvas.getContext('2d');
    if (!ctx) return;

    const bgGrad = ctx.createLinearGradient(0, 0, 1080, 1920);
    bgGrad.addColorStop(0, '#09090b');
    bgGrad.addColorStop(0.5, '#141418');
    bgGrad.addColorStop(1, '#050507');
    ctx.fillStyle = bgGrad;
    ctx.fillRect(0, 0, 1080, 1920);

    const themeAccent = '#FBBF24';

    const orb1 = ctx.createRadialGradient(250, 400, 40, 250, 400, 520);
    orb1.addColorStop(0, 'rgba(251, 191, 36, 0.20)');
    orb1.addColorStop(1, 'rgba(0,0,0,0)');
    ctx.fillStyle = orb1;
    ctx.beginPath();
    ctx.arc(250, 400, 520, 0, Math.PI * 2);
    ctx.fill();

    const orb2 = ctx.createRadialGradient(840, 1460, 40, 840, 1460, 560);
    orb2.addColorStop(0, 'rgba(52, 211, 153, 0.20)');
    orb2.addColorStop(1, 'rgba(0,0,0,0)');
    ctx.fillStyle = orb2;
    ctx.beginPath();
    ctx.arc(840, 1460, 560, 0, Math.PI * 2);
    ctx.fill();

    ctx.fillStyle = 'rgba(255, 255, 255, 0.06)';
    ctx.strokeStyle = 'rgba(255, 255, 255, 0.2)';
    ctx.lineWidth = 3;
    roundRect(ctx, 90, 200, 900, 1520, 48);
    ctx.fill();
    ctx.stroke();

    ctx.fillStyle = themeAccent;
    ctx.font = 'bold 34px sans-serif';
    ctx.fillText(activeEdition.playlistTitle.toUpperCase(), 160, 310);

    ctx.fillStyle = '#ffffff';
    ctx.font = '900 62px sans-serif';
    ctx.fillText(`${displayUserName.toUpperCase()}'S WRAPPED`, 160, 390);

    ctx.fillStyle = 'rgba(255,255,255,0.6)';
    ctx.font = 'bold 28px sans-serif';
    ctx.fillText('TOTAL LISTENED', 160, 495);
    ctx.fillStyle = '#ffffff';
    ctx.font = '900 76px sans-serif';
    ctx.fillText(`${effectiveMinutes.toLocaleString()} MINS`, 160, 580);
    ctx.fillStyle = 'rgba(255,255,255,0.75)';
    ctx.font = 'bold 30px sans-serif';
    ctx.fillText(`${effectiveHours} hrs • ${report.longestStreakDays}-day longest streak`, 160, 635);

    ctx.fillStyle = 'rgba(255,255,255,0.6)';
    ctx.font = 'bold 28px sans-serif';
    ctx.fillText('#1 TOP ANTHEM', 160, 745);
    ctx.fillStyle = themeAccent;
    ctx.font = 'bold 48px sans-serif';
    ctx.fillText(String(topTrack?.title || 'Your #1 Track').slice(0, 26), 160, 808);
    ctx.fillStyle = 'rgba(255,255,255,0.78)';
    ctx.font = '32px sans-serif';
    ctx.fillText(String(topTrack?.artist || 'MELØ Artist').slice(0, 34), 160, 858);

    ctx.fillStyle = 'rgba(255,255,255,0.6)';
    ctx.font = 'bold 28px sans-serif';
    ctx.fillText('#1 TOP ARTIST', 160, 965);
    ctx.fillStyle = '#38bdf8';
    ctx.font = 'bold 50px sans-serif';
    ctx.fillText(String(topArtist?.name || 'Various Artists').slice(0, 26), 160, 1030);

    ctx.fillStyle = 'rgba(255,255,255,0.6)';
    ctx.font = 'bold 28px sans-serif';
    ctx.fillText('PEAK ERA & OBSESSION', 160, 1135);
    ctx.fillStyle = '#34D399';
    ctx.font = 'bold 34px sans-serif';
    ctx.fillText(
      report.biggestObsession
        ? `${report.biggestObsession.track.title.slice(0, 24)} (${report.biggestObsession.playsInSevenDays}x / 7d)`
        : `${report.ecosystem.topLanguage} • ${report.ecosystem.peakWindow}`,
      160,
      1192
    );

    ctx.fillStyle = 'rgba(255,255,255,0.08)';
    ctx.strokeStyle = themeAccent;
    ctx.lineWidth = 2;
    roundRect(ctx, 160, 1275, 760, 210, 30);
    ctx.fill();
    ctx.stroke();

    ctx.fillStyle = '#ffffff';
    ctx.font = 'bold 42px sans-serif';
    ctx.fillText(`${report.persona.emoji} ${report.persona.title}`, 200, 1355);
    ctx.fillStyle = 'rgba(255,255,255,0.75)';
    ctx.font = '28px sans-serif';
    ctx.fillText(`${report.ecosystem.topLanguage} • Peak: ${report.ecosystem.peakWindow}`, 200, 1418);

    ctx.fillStyle = 'rgba(255,255,255,0.45)';
    ctx.font = 'bold 28px sans-serif';
    ctx.fillText('MELØ MUSIC • PURE AUDIO STORY', 295, 1650);

    const link = document.createElement('a');
    link.download = `MELO_Wrapped_${activeEdition.key}_${displayUserName}.png`;
    link.href = canvas.toDataURL('image/png');
    link.click();
    toast.success('Wrapped story card downloaded');
  };

  return createPortal(
    <AnimatePresence>
      <div className="fixed inset-0 z-[9999] flex items-center justify-center p-3 sm:p-4 select-none overflow-hidden">
        <motion.div
          initial={{ opacity: 0 }}
          animate={{ opacity: 1 }}
          exit={{ opacity: 0 }}
          onClick={onClose}
          className="absolute inset-0 bg-black/90 backdrop-blur-2xl"
        />

        <motion.div
          initial={{ opacity: 0, scale: 0.94, y: 16 }}
          animate={{ opacity: 1, scale: 1, y: 0 }}
          exit={{ opacity: 0, scale: 0.94, y: 16 }}
          transition={{ type: 'spring', stiffness: 400, damping: 32 }}
          className="relative w-full max-w-[420px] h-[min(86vh,700px)] rounded-3xl overflow-hidden shadow-[0_25px_80px_rgba(0,0,0,0.95)] border border-white/15 bg-zinc-950 z-10 flex flex-col justify-between my-auto"
        >
          <div className="absolute -top-24 -left-24 w-80 h-80 rounded-full bg-amber-500/10 blur-[90px] pointer-events-none" />
          <div className="absolute -bottom-24 -right-24 w-80 h-80 rounded-full bg-emerald-500/10 blur-[90px] pointer-events-none" />

          {/* Header & Segment Progress */}
          <div className="relative z-20 pt-4 px-4 space-y-3">
            <div className="flex items-center gap-1.5">
              {Array.from({ length: totalSlides }).map((_, idx) => (
                <button
                  key={idx}
                  type="button"
                  onClick={() => setCurrentSlide(idx)}
                  className="flex-1 h-1.5 rounded-full bg-white/20 overflow-hidden cursor-pointer"
                >
                  <div
                    className={`h-full rounded-full transition-all duration-300 ${
                      idx < currentSlide
                        ? 'w-full bg-white'
                        : idx === currentSlide
                        ? 'w-full bg-primary shadow-[0_0_10px_#f59e0b]'
                        : 'w-0'
                    }`}
                  />
                </button>
              ))}
            </div>

            <div className="flex items-center justify-between gap-2">
              <div className="flex items-center gap-2 min-w-0">
                <div className="p-1 rounded-lg bg-primary/20 text-primary shrink-0">
                  <Sparkles className="w-3.5 h-3.5" />
                </div>
                <select
                  value={activeEdition.key}
                  onChange={(e) => setSelectedEditionKey(e.target.value)}
                  className="bg-white/10 border border-white/15 rounded-full px-2.5 py-1 text-[11px] font-bold text-white focus:outline-none cursor-pointer"
                >
                  {editions.map((ed) => (
                    <option key={ed.key} value={ed.key} className="bg-zinc-900 text-white">
                      {ed.shortLabel}
                    </option>
                  ))}
                </select>
              </div>

              <div className="flex items-center gap-1.5">
                {topTrack && (
                  <button
                    type="button"
                    onClick={() => {
                      const nextMuted = !previewMuted;
                      setPreviewMuted(nextMuted);
                      if (!nextMuted) {
                        setCurrentTrack(topTrack);
                      }
                    }}
                    className="p-1.5 rounded-full bg-white/10 text-white/80 hover:text-white cursor-pointer"
                    title={previewMuted ? 'Play #1 Anthem' : 'Sound active'}
                  >
                    {previewMuted ? <VolumeX className="w-4 h-4" /> : <Volume2 className="w-4 h-4 text-primary" />}
                  </button>
                )}
                <button
                  onClick={onClose}
                  className="p-1.5 rounded-full bg-black/40 text-white/70 hover:text-white hover:bg-black/60 transition-colors cursor-pointer"
                >
                  <X className="w-4 h-4" />
                </button>
              </div>
            </div>
          </div>

          {/* Story Slides */}
          <div className="relative z-10 flex-1 flex items-center justify-center px-6 py-4 text-center overflow-y-auto">
            <AnimatePresence mode="wait">
              {currentSlide === 0 && (
                <motion.div
                  key="slide0"
                  initial={{ opacity: 0, y: 20 }}
                  animate={{ opacity: 1, y: 0 }}
                  exit={{ opacity: 0, y: -20 }}
                  className="flex flex-col items-center space-y-4 w-full"
                >
                  <div className="w-16 h-16 rounded-2xl bg-primary/20 border border-primary/40 flex items-center justify-center text-primary">
                    <Clock className="w-8 h-8" />
                  </div>
                  <span className="text-xs font-bold uppercase tracking-wider text-primary">
                    {activeEdition.label}
                  </span>
                  <h2 className="text-4xl sm:text-5xl font-black text-white tracking-tight">
                    {effectiveMinutes.toLocaleString()}
                    <span className="block text-xl text-zinc-400 font-semibold mt-1">minutes</span>
                  </h2>
                  <p className="text-sm text-zinc-300 max-w-xs">
                    {effectiveHours} hours across {report.totalTracks} songs & {report.totalPlays} plays.
                  </p>
                  <div className="px-4 py-2 rounded-full bg-white/10 border border-white/15 text-xs font-bold text-amber-200 flex items-center gap-1.5">
                    <Flame className="w-3.5 h-3.5 text-amber-400" />
                    <span>Longest Streak: {report.longestStreakDays} day{report.longestStreakDays !== 1 ? 's' : ''}</span>
                  </div>
                </motion.div>
              )}

              {currentSlide === 1 && (
                <motion.div
                  key="slide1"
                  initial={{ opacity: 0, scale: 0.94 }}
                  animate={{ opacity: 1, scale: 1 }}
                  exit={{ opacity: 0, scale: 1.05 }}
                  className="flex flex-col items-center space-y-4 w-full"
                >
                  <span className="text-xs font-bold uppercase tracking-wider text-cyan-300">
                    Top Artists
                  </span>
                  <div className="w-28 h-28 rounded-full overflow-hidden border-2 border-cyan-400/50 shadow-[0_0_32px_rgba(6,182,212,0.35)]">
                    {topArtist?.thumbnail ? (
                      <img src={topArtist.thumbnail} alt={topArtist.name} className="w-full h-full object-cover" />
                    ) : (
                      <div className="w-full h-full bg-cyan-950 flex items-center justify-center">
                        <Disc className="w-10 h-10 text-cyan-300/40" />
                      </div>
                    )}
                  </div>
                  <h2 className="text-2xl font-black text-white">{topArtist?.name || 'Various Artists'}</h2>
                  <div className="w-full space-y-1.5 text-left">
                    {report.topArtists.slice(0, 5).map((a, idx) => (
                      <div
                        key={a.name}
                        className="flex items-center justify-between px-3 py-2 rounded-xl bg-white/[0.06] border border-white/10 text-xs"
                      >
                        <span className="font-bold text-white truncate">
                          #{idx + 1} {a.name}
                        </span>
                        <span className="text-cyan-300 font-semibold shrink-0">
                          {a.minutesStreamed}m · {a.plays}x
                        </span>
                      </div>
                    ))}
                  </div>
                </motion.div>
              )}

              {currentSlide === 2 && (
                <motion.div
                  key="slide2"
                  initial={{ opacity: 0, y: 20 }}
                  animate={{ opacity: 1, y: 0 }}
                  exit={{ opacity: 0, y: -20 }}
                  className="flex flex-col items-center space-y-3.5 w-full"
                >
                  <div className="flex items-center gap-1.5 px-3 py-1 rounded-full bg-amber-500/15 border border-amber-500/30 text-amber-300 text-xs font-bold">
                    <Trophy className="w-3.5 h-3.5 text-amber-400" />
                    <span>#1 Anthem & Top 5</span>
                  </div>
                  <div className="flex items-center gap-3 w-full p-3 rounded-2xl bg-white/[0.07] border border-white/15 text-left">
                    {topTrack?.albumArt ? (
                      <img src={topTrack.albumArt} alt={topTrack.title} className="w-16 h-16 rounded-xl object-cover shrink-0" />
                    ) : (
                      <div className="w-16 h-16 rounded-xl bg-zinc-900 flex items-center justify-center shrink-0">
                        <Music2 className="w-6 h-6 text-white/30" />
                      </div>
                    )}
                    <div className="min-w-0 flex-1">
                      <p className="text-sm font-black text-white truncate">{topTrack?.title || 'Top Anthem'}</p>
                      <p className="text-xs text-zinc-400 truncate">{topTrack?.artist || 'Artist'}</p>
                    </div>
                  </div>
                  <div className="w-full space-y-1 text-left">
                    {report.topTracks.slice(0, 5).map((t, idx) => (
                      <div key={`${t.id}-${idx}`} className="flex items-center justify-between px-3 py-1.5 rounded-xl bg-white/[0.04] text-xs">
                        <span className="text-zinc-200 truncate flex-1">
                          #{idx + 1} <span className="font-semibold text-white">{t.title}</span>
                        </span>
                        <span className="text-zinc-400 shrink-0 ml-2">{t.playCount}x</span>
                      </div>
                    ))}
                  </div>
                  {report.biggestObsession && (
                    <div className="w-full px-3.5 py-2 rounded-xl bg-rose-500/15 border border-rose-400/25 text-left text-xs">
                      <span className="text-rose-300 font-bold">Biggest Obsession: </span>
                      <span className="text-white font-semibold">{report.biggestObsession.track.title}</span>
                      <span className="text-zinc-300"> ({report.biggestObsession.playsInSevenDays}x in 7 days)</span>
                    </div>
                  )}
                </motion.div>
              )}

              {currentSlide === 3 && (
                <motion.div
                  key="slide3"
                  initial={{ opacity: 0, y: 20 }}
                  animate={{ opacity: 1, y: 0 }}
                  exit={{ opacity: 0, y: -20 }}
                  className="flex flex-col items-center space-y-4 w-full"
                >
                  <div className="p-3.5 rounded-2xl bg-primary/20 border border-primary/40">
                    <Flame className="w-9 h-9 text-primary" />
                  </div>
                  <h2 className="text-2xl font-black text-white">
                    {report.persona.emoji} {report.persona.title}
                  </h2>
                  <p className="text-xs text-zinc-300 max-w-xs">{report.persona.description}</p>
                  <div className="grid grid-cols-2 gap-2.5 w-full text-left">
                    <div className="p-3 rounded-xl bg-white/[0.06] border border-white/10">
                      <p className="text-[10px] uppercase text-zinc-400 font-bold">Top Language</p>
                      <p className="text-sm font-bold text-white truncate mt-0.5">{report.ecosystem.topLanguage}</p>
                    </div>
                    <div className="p-3 rounded-xl bg-white/[0.06] border border-white/10">
                      <p className="text-[10px] uppercase text-zinc-400 font-bold">Peak Window</p>
                      <p className="text-sm font-bold text-white truncate mt-0.5">{report.ecosystem.peakWindow}</p>
                    </div>
                    <div className="p-3 rounded-xl bg-white/[0.06] border border-white/10">
                      <p className="text-[10px] uppercase text-zinc-400 font-bold">Offline Share</p>
                      <p className="text-sm font-bold text-white mt-0.5">{report.ecosystem.offlineSharePercent}%</p>
                    </div>
                    {report.ecosystem.wavelengthSessions > 0 && (
                      <div className="p-3 rounded-xl bg-white/[0.06] border border-white/10">
                        <p className="text-[10px] uppercase text-zinc-400 font-bold">Wavelength</p>
                        <p className="text-sm font-bold text-cyan-300 mt-0.5">
                          {report.ecosystem.wavelengthSessions} sessions
                        </p>
                      </div>
                    )}
                  </div>
                </motion.div>
              )}

              {currentSlide === 4 && (
                <motion.div
                  key="slide4"
                  initial={{ opacity: 0, y: 20 }}
                  animate={{ opacity: 1, y: 0 }}
                  exit={{ opacity: 0, y: -20 }}
                  className="flex flex-col items-center space-y-3.5 w-full"
                >
                  <span className="text-xs font-bold uppercase tracking-wider text-emerald-300">
                    Your Wrapped Soundtrack
                  </span>
                  <h2 className="text-xl font-black text-white">{activeEdition.playlistTitle}</h2>
                  <p className="text-xs text-zinc-400">
                    {report.wrappedPlaylist.length} handpicked songs from your listening era
                  </p>
                  <div className="w-full max-h-44 overflow-y-auto space-y-1 text-left">
                    {report.wrappedPlaylist.slice(0, 12).map((tr, i) => (
                      <div key={`${tr.id}-${i}`} className="flex items-center gap-2.5 px-2.5 py-1.5 rounded-xl bg-white/[0.05]">
                        <span className="text-[11px] font-bold text-zinc-500 w-5">{i + 1}</span>
                        <div className="min-w-0 flex-1">
                          <p className="text-xs font-semibold text-white truncate">{tr.title}</p>
                          <p className="text-[10px] text-zinc-400 truncate">{tr.artist}</p>
                        </div>
                      </div>
                    ))}
                  </div>
                  <div className="flex items-center gap-2 w-full pt-1">
                    <button
                      type="button"
                      disabled={report.wrappedPlaylist.length === 0}
                      onClick={() => {
                        setQueue(report.wrappedPlaylist, 0, {
                          type: 'custom',
                          name: activeEdition.playlistTitle,
                        });
                        toast.success(`Playing ${activeEdition.playlistTitle}`);
                      }}
                      className="flex-1 py-2.5 rounded-full bg-white text-black font-bold text-xs flex items-center justify-center gap-1.5 disabled:opacity-40 cursor-pointer"
                    >
                      <Play className="w-3.5 h-3.5 fill-black" />
                      <span>Play All</span>
                    </button>
                    <button
                      type="button"
                      disabled={savingPlaylist || Boolean(savedPlaylistId) || report.wrappedPlaylist.length === 0}
                      onClick={handleSaveWrappedPlaylist}
                      className="flex-1 py-2.5 rounded-full bg-primary text-zinc-950 font-bold text-xs flex items-center justify-center gap-1.5 disabled:opacity-60 cursor-pointer"
                    >
                      <BookmarkPlus className="w-3.5 h-3.5" />
                      <span>{savedPlaylistId ? 'Saved' : savingPlaylist ? 'Saving...' : 'Save to Library'}</span>
                    </button>
                  </div>
                </motion.div>
              )}

              {currentSlide === 5 && (
                <motion.div
                  key="slide5"
                  initial={{ opacity: 0, y: 20 }}
                  animate={{ opacity: 1, y: 0 }}
                  exit={{ opacity: 0, y: -20 }}
                  className="w-full flex flex-col items-center space-y-4"
                >
                  <div className="w-full p-5 rounded-3xl bg-white/[0.07] border border-white/20 text-left space-y-3 shadow-2xl">
                    <div className="flex items-center justify-between border-b border-white/10 pb-2">
                      <span className="text-[10px] font-black uppercase tracking-widest text-amber-200">
                        {activeEdition.playlistTitle}
                      </span>
                      <span className="text-xs font-bold text-white">{displayUserName}</span>
                    </div>
                    <div className="flex items-baseline justify-between">
                      <div>
                        <div className="text-[10px] uppercase font-bold text-zinc-400">Total Listened</div>
                        <div className="text-xl font-black text-white">
                          {effectiveMinutes.toLocaleString()} mins
                        </div>
                      </div>
                      <span className="text-xs font-bold text-amber-300">
                        {report.longestStreakDays}d streak
                      </span>
                    </div>
                    <div className="grid grid-cols-2 gap-2 text-xs">
                      <div>
                        <div className="text-[10px] uppercase font-bold text-zinc-400">#1 Anthem</div>
                        <div className="font-bold text-primary truncate">{topTrack?.title || 'Song'}</div>
                        <div className="text-[10px] text-zinc-400 truncate">{topTrack?.artist || 'Artist'}</div>
                      </div>
                      <div>
                        <div className="text-[10px] uppercase font-bold text-zinc-400">Top Artist</div>
                        <div className="font-bold text-cyan-300 truncate">{topArtist?.name || 'Artist'}</div>
                        <div className="text-[10px] text-zinc-400 truncate">{report.ecosystem.topLanguage}</div>
                      </div>
                    </div>
                    <div className="p-2.5 rounded-xl bg-amber-500/10 border border-amber-500/20 text-[11px] font-semibold text-amber-200 flex items-center gap-1.5">
                      <Zap className="w-3.5 h-3.5 text-amber-300 shrink-0" />
                      <span>{report.persona.title}</span>
                    </div>
                  </div>

                  <div className="w-full flex items-center gap-2 pt-1">
                    <button
                      onClick={handleDownloadCard}
                      className="flex-1 flex items-center justify-center gap-2 px-4 py-3 rounded-2xl bg-white text-black font-bold text-xs hover:bg-zinc-200 transition-all cursor-pointer shadow-lg"
                    >
                      <Download className="w-4 h-4" />
                      <span>Save 9:16 Story Card</span>
                    </button>
                    <button
                      onClick={handleSaveWrappedPlaylist}
                      disabled={savingPlaylist || Boolean(savedPlaylistId)}
                      className="p-3 rounded-2xl bg-white/10 border border-white/15 text-white cursor-pointer"
                      title="Save Wrapped Playlist"
                    >
                      <Award className="w-4 h-4" />
                    </button>
                  </div>
                </motion.div>
              )}
            </AnimatePresence>
          </div>

          <div className="relative z-20 pb-5 px-6 flex items-center justify-between">
            <button
              onClick={prevSlide}
              disabled={currentSlide === 0}
              className="p-2 rounded-full text-zinc-400 hover:text-white disabled:opacity-20 transition-all cursor-pointer"
            >
              <ChevronLeft className="w-5 h-5" />
            </button>
            <span className="text-[11px] font-mono text-zinc-400">
              {currentSlide + 1} / {totalSlides}
            </span>
            <button
              onClick={nextSlide}
              className="p-2 rounded-full text-zinc-400 hover:text-white transition-all cursor-pointer"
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
