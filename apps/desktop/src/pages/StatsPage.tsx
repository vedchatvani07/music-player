import React, { useState, useEffect, useRef } from 'react';
import { 
  useListeningStats, 
  useAuthStore, 
  usePlayerStore, 
  WrappedModal,
  computeSonicPersona,
  computeAchievements,
  Achievement,
  PlayerTier,
  isTauriEnvironment,
  sqliteGetHistory,
  sqliteGetFavorites,
  sqliteGetPlaylists,
  Track,
  useRouter
} from '@melo/ui';
import { 
  Sparkles, 
  Play, 
  Clock, 
  Music2, 
  Trophy, 
  Flame, 
  BarChart3, 
  Disc, 
  ArrowRight, 
  TrendingUp,
  Share2,
  Calendar,
  Zap,
  Award,
  CheckCircle2,
  Lock,
  Layers,
  Download,
  Copy,
  Check,
  X
} from 'lucide-react';
import { motion, AnimatePresence } from 'framer-motion';
import { toast } from 'sonner';

export function StatsPage() {
  const router = useRouter();
  const { data: serverStats, isLoading: isServerLoading } = useListeningStats();
  const { user } = useAuthStore();
  const { setCurrentTrack } = usePlayerStore();
  const [isWrappedOpen, setIsWrappedOpen] = useState(false);
  const [isShareModalOpen, setIsShareModalOpen] = useState(false);
  const [hasCopied, setHasCopied] = useState(false);

  // View Tab: 'dna' (Sonic Identity, Key Metrics, Top Tracks & Artists) vs 'mastery' (Trophy Room & Milestones)
  const [activeTab, setActiveTab] = useState<'dna' | 'mastery'>('dna');
  const [badgeFilter, setBadgeFilter] = useState<'all' | 'unlocked' | 'locked'>('all');

  // Timeframe Cadence: Weekly Pulse (Default) vs Monthly Morph vs Lifetime DNA
  const [timeframe, setTimeframe] = useState<'weekly' | 'monthly' | 'lifetime'>('weekly');

  // Local tracks loaded from SQLite / server
  const [localHistory, setLocalHistory] = useState<Track[]>([]);
  const [localFavorites, setLocalFavorites] = useState<Track[]>([]);
  const [localPlaylists, setLocalPlaylists] = useState<any[]>([]);

  useEffect(() => {
    async function loadLocalData() {
      if (isTauriEnvironment()) {
        try {
          const [hist, favs, pls] = await Promise.all([
            sqliteGetHistory(150),
            sqliteGetFavorites(),
            sqliteGetPlaylists()
          ]);
          setLocalHistory(hist || []);
          setLocalFavorites(favs || []);
          setLocalPlaylists(pls || []);
        } catch (e) {
          console.debug('Failed to load local sqlite stats data:', e);
        }
      }
    }
    loadLocalData();
  }, []);

  const cleanUserName = (user?.username || user?.name || 'You').replace(/^@/, '');
  const displayHandle = cleanUserName;

  // Active track pool: prioritize local SQLite history, fallback to server top tracks
  const activeTracks: Track[] = localHistory.length > 0 
    ? localHistory 
    : (serverStats?.topTracks || []);

  // Filter tracks based on timeframe (using timestamp if present; otherwise include full history)
  const now = Date.now();
  const ONE_DAY = 24 * 60 * 60 * 1000;
  const filteredTracks = activeTracks.filter((t) => {
    const playedAt = (t as any).playedAt || (t as any).played_at || (t as any).timestamp;
    if (playedAt && typeof playedAt === 'number') {
      if (timeframe === 'weekly') return now - playedAt <= 7 * ONE_DAY;
      if (timeframe === 'monthly') return now - playedAt <= 30 * ONE_DAY;
    }
    return true; // Lifetime or fallback to full listening pool
  });

  // 1. Compute Sonic Persona
  const analysis = computeSonicPersona(filteredTracks, timeframe);
  const { persona, matchScore, stats } = analysis;

  // 2. Compute Achievements & Mastery Tier
  const { achievements, tier } = computeAchievements(activeTracks, localFavorites, localPlaylists);

  const filteredAchievements = achievements.filter((item) => {
    if (badgeFilter === 'unlocked') return item.isUnlocked;
    if (badgeFilter === 'locked') return !item.isUnlocked;
    return true;
  });

  // Fallback stats metrics
  const totalHours = serverStats?.totalHours 
    || (stats.totalMinutes > 0 ? (stats.totalMinutes / 60).toFixed(1) : '0.0');
  const totalTracks = serverStats?.totalTracks || activeTracks.length || 0;
  const totalPlays = serverStats?.totalPlays || activeTracks.length || 0;

  // Mathematically synchronize total minutes strictly with total hours
  const parsedHours = parseFloat(String(totalHours));
  const totalMinutes = (!isNaN(parsedHours) && parsedHours > 0)
    ? Math.round(parsedHours * 60)
    : (stats.totalMinutes || Math.max(1, activeTracks.length * 3));

  // 3. Compute Top 5 Artists with Profile Pictures and Listening Share Bars ranked strictly by streamed minutes
  const top5Artists = React.useMemo(() => {
    const artistMap: Record<string, { plays: number; durationSec: number; thumbnail: string }> = {};

    activeTracks.forEach((t) => {
      const rawArtist = (t.artist || 'Unknown Artist').trim();
      const primaryArtist = rawArtist.split(/[,/&]/)[0].trim() || rawArtist;
      if (!artistMap[primaryArtist]) {
        artistMap[primaryArtist] = {
          plays: 0,
          durationSec: 0,
          thumbnail: t.albumArt || (t as any).thumbnail || '',
        };
      }
      const p = (t as any).playCount || 1;
      const dur = t.duration || 180;
      const sec = (t as any).totalSecondsStreamed || (p * dur);
      artistMap[primaryArtist].plays += p;
      artistMap[primaryArtist].durationSec += sec;
      if (!artistMap[primaryArtist].thumbnail && (t.albumArt || (t as any).thumbnail)) {
        artistMap[primaryArtist].thumbnail = t.albumArt || (t as any).thumbnail || '';
      }
    });

    if (serverStats?.topArtists) {
      serverStats.topArtists.forEach((sa) => {
        const name = sa.name.trim();
        if (!artistMap[name]) {
          artistMap[name] = {
            plays: sa.plays || 1,
            durationSec: (sa.minutesStreamed || sa.plays * 3) * 60,
            thumbnail: sa.thumbnail || '',
          };
        } else {
          artistMap[name].plays = Math.max(artistMap[name].plays, sa.plays);
          artistMap[name].durationSec = Math.max(artistMap[name].durationSec, (sa.minutesStreamed || 0) * 60);
          if (!artistMap[name].thumbnail && sa.thumbnail) {
            artistMap[name].thumbnail = sa.thumbnail;
          }
        }
      });
    }

    let list = Object.entries(artistMap).map(([name, data]) => ({
      name,
      plays: data.plays,
      minutesStreamed: Math.round(data.durationSec / 60),
      thumbnail: data.thumbnail,
    }));

    // Rank strictly descending by minutesStreamed, then play count
    list.sort((a, b) => {
      if (b.minutesStreamed !== a.minutesStreamed) {
        return b.minutesStreamed - a.minutesStreamed;
      }
      return b.plays - a.plays;
    });

    const top5 = list.slice(0, 5);
    const maxMinutes = Math.max(...top5.map((a) => a.minutesStreamed), 1);

    return top5.map((a) => ({
      ...a,
      percentage: Math.max(14, Math.round((a.minutesStreamed / maxMinutes) * 100)),
    }));
  }, [activeTracks, serverStats, user]);

  // 3b. Compute Top Streamed Tracks ranked strictly by total minutes streamed & cumulative play count
  const topStreamedTracks = React.useMemo(() => {
    const trackMap: Record<
      string,
      {
        track: Track;
        plays: number;
        durationSec: number;
        totalSeconds: number;
        minutesStreamed: number;
      }
    > = {};

    // Group active/filtered tracks by unique identifier
    const trackPool = (filteredTracks && filteredTracks.length > 0) ? filteredTracks : activeTracks;

    trackPool.forEach((t) => {
      const key = (t.providerTrackId || t.id || `${t.title}::${t.artist}`).trim().toLowerCase();
      const dur = t.duration && t.duration > 10 ? t.duration : 180;
      const plays = (t as any).playCount || 1;
      const totalSec = (t as any).totalSecondsStreamed || (plays * dur);

      if (!trackMap[key]) {
        trackMap[key] = {
          track: t,
          plays,
          durationSec: dur,
          totalSeconds: totalSec,
          minutesStreamed: Math.max(1, Math.round(totalSec / 60)),
        };
      } else {
        trackMap[key].plays += plays;
        trackMap[key].totalSeconds += totalSec;
        trackMap[key].minutesStreamed = Math.max(1, Math.round(trackMap[key].totalSeconds / 60));
        if (!trackMap[key].track.albumArt && t.albumArt) {
          trackMap[key].track = { ...trackMap[key].track, albumArt: t.albumArt };
        }
        if (!trackMap[key].track.streamUrl && (t.streamUrl || (t as any).url)) {
          trackMap[key].track = { ...trackMap[key].track, streamUrl: t.streamUrl || (t as any).url };
        }
      }
    });

    // Also incorporate server stats top tracks if available
    if (serverStats?.topTracks && (timeframe === 'lifetime' || Object.keys(trackMap).length < 5)) {
      serverStats.topTracks.forEach((st) => {
        const key = (st.providerTrackId || st.id || `${st.title}::${st.artist}`).trim().toLowerCase();
        const dur = st.duration && st.duration > 10 ? st.duration : 180;
        const plays = st.playCount || 1;
        const totalSec = (st as any).totalSecondsStreamed || (st.minutesStreamed ? st.minutesStreamed * 60 : plays * dur);

        if (!trackMap[key]) {
          trackMap[key] = {
            track: st,
            plays,
            durationSec: dur,
            totalSeconds: totalSec,
            minutesStreamed: Math.max(1, Math.round(totalSec / 60)),
          };
        } else {
          trackMap[key].plays = Math.max(trackMap[key].plays, plays);
          trackMap[key].totalSeconds = Math.max(trackMap[key].totalSeconds, totalSec);
          trackMap[key].minutesStreamed = Math.max(1, Math.round(trackMap[key].totalSeconds / 60));
          if (!trackMap[key].track.albumArt && st.albumArt) {
            trackMap[key].track = { ...trackMap[key].track, albumArt: st.albumArt };
          }
        }
      });
    }

    // Rank strictly descending by minutes streamed, then seconds, then plays
    const sorted = Object.values(trackMap).sort((a, b) => {
      if (b.minutesStreamed !== a.minutesStreamed) {
        return b.minutesStreamed - a.minutesStreamed;
      }
      if (b.totalSeconds !== a.totalSeconds) {
        return b.totalSeconds - a.totalSeconds;
      }
      return b.plays - a.plays;
    });

    return sorted.map((item) => ({
      ...item.track,
      playCount: item.plays,
      minutesStreamed: item.minutesStreamed,
      totalSecondsStreamed: item.totalSeconds,
    }));
  }, [filteredTracks, activeTracks, serverStats, timeframe]);

  // 4. Wrapped Stats Object ensuring non-empty Wrapped experience
  const wrappedStats = React.useMemo(() => ({
    totalTracks,
    totalPlays,
    totalMinutes,
    totalHours: String(totalHours),
    topTracks: topStreamedTracks.map((t) => ({
      ...t,
      playCount: t.playCount || 1,
      minutesStreamed: t.minutesStreamed || Math.min(totalMinutes || 57, Math.round((t.duration || 180) / 60)),
    })),
    topArtists: top5Artists.map((a) => ({
      name: a.name,
      plays: a.plays,
      minutesStreamed: a.minutesStreamed,
      thumbnail: a.thumbnail,
    })),
    persona: {
      title: persona.name,
      description: persona.description,
    },
  }), [totalTracks, totalPlays, totalMinutes, totalHours, topStreamedTracks, top5Artists, persona]);

  const handleCopyCard = () => {
    const text = `MELØ Persona: ${persona.name} (${persona.tagline})\nMastery Tier: ${tier.name} (${tier.unlockedCount}/${tier.totalCount} Milestones)\nTraits: ${persona.dominantTraits.join(', ')}\n${persona.signatureQuote}`;
    navigator.clipboard.writeText(text);
    setHasCopied(true);
    toast.success('Persona card copied to clipboard');
    setTimeout(() => setHasCopied(false), 2000);
  };

  return (
    <motion.div 
      initial={{ opacity: 0, y: 15 }} 
      animate={{ opacity: 1, y: 0 }} 
      exit={{ opacity: 0 }} 
      transition={{ duration: 0.25 }}
      className="p-4 sm:p-8 pb-36 max-w-7xl mx-auto space-y-8 select-none"
    >
      {/* ── Top Header & Primary Tab Switcher ──────────────────────────── */}
      <div className="flex flex-col md:flex-row md:items-center justify-between gap-4">
        <div>
          <div className="inline-flex items-center gap-1.5 px-3 py-1 rounded-full bg-primary/10 border border-primary/20 text-primary text-xs font-bold uppercase tracking-wider mb-2">
            <Zap className="w-3.5 h-3.5" />
            <span>Sonic Identity & Mastery</span>
          </div>
          <h1 className="text-3xl sm:text-4xl font-black text-white tracking-tight">
            {displayHandle}&apos;s Sonic Archive
          </h1>
          <p className="text-xs sm:text-sm text-zinc-400 mt-1">
            Track your sonic personas, unlock listening milestones, and view your musical evolution.
          </p>
        </div>

        {/* View Switcher: Sonic DNA & Stats vs Mastery & Badges */}
        <div className="flex items-center p-1 rounded-2xl bg-zinc-900 border border-white/10 self-start md:self-auto shadow-xl">
          <button
            onClick={() => setActiveTab('dna')}
            className={`flex items-center gap-2 px-4 py-2 rounded-xl text-xs font-bold transition-all cursor-pointer ${
              activeTab === 'dna'
                ? 'bg-primary text-zinc-950 shadow-md font-black'
                : 'text-zinc-400 hover:text-white'
            }`}
          >
            <Sparkles className="w-3.5 h-3.5" />
            <span>Sonic DNA & Stats</span>
          </button>
          <button
            onClick={() => setActiveTab('mastery')}
            className={`flex items-center gap-2 px-4 py-2 rounded-xl text-xs font-bold transition-all cursor-pointer ${
              activeTab === 'mastery'
                ? 'bg-primary text-zinc-950 shadow-md font-black'
                : 'text-zinc-400 hover:text-white'
            }`}
          >
            <Trophy className="w-3.5 h-3.5 text-amber-400" />
            <span>Mastery & Badges</span>
            <span className={`px-1.5 py-0.5 rounded-full text-[10px] font-mono font-bold ${
              activeTab === 'mastery' ? 'bg-zinc-950 text-amber-300' : 'bg-white/10 text-amber-300'
            }`}>
              {tier.unlockedCount}/{tier.totalCount}
            </span>
          </button>
        </div>
      </div>

      {/* ── TAB 1: SONIC DNA & LISTENING BREAKDOWN (UNCLUTTERED) ─────────── */}
      {activeTab === 'dna' && (
        <motion.div
          key="tab-dna"
          initial={{ opacity: 0, y: 12 }}
          animate={{ opacity: 1, y: 0 }}
          exit={{ opacity: 0 }}
          transition={{ duration: 0.2 }}
          className="space-y-8"
        >
          {/* Cadence Selector Banner */}
          <div className="flex items-center justify-between">
            <span className="text-xs font-bold uppercase tracking-wider text-zinc-400">
              Identity Cadence
            </span>
            <div className="flex items-center p-1 rounded-2xl bg-zinc-900 border border-white/10">
              <button
                onClick={() => setTimeframe('weekly')}
                className={`px-3 sm:px-4 py-1.5 rounded-xl text-xs font-bold transition-all cursor-pointer ${
                  timeframe === 'weekly'
                    ? 'bg-primary text-zinc-950 shadow-md'
                    : 'text-zinc-400 hover:text-white'
                }`}
              >
                Weekly Pulse
              </button>
              <button
                onClick={() => setTimeframe('monthly')}
                className={`px-3 sm:px-4 py-1.5 rounded-xl text-xs font-bold transition-all cursor-pointer ${
                  timeframe === 'monthly'
                    ? 'bg-primary text-zinc-950 shadow-md'
                    : 'text-zinc-400 hover:text-white'
                }`}
              >
                Monthly Morph
              </button>
              <button
                onClick={() => setTimeframe('lifetime')}
                className={`px-3 sm:px-4 py-1.5 rounded-xl text-xs font-bold transition-all cursor-pointer ${
                  timeframe === 'lifetime'
                    ? 'bg-primary text-zinc-950 shadow-md'
                    : 'text-zinc-400 hover:text-white'
                }`}
              >
                Lifetime DNA
              </button>
            </div>
          </div>

          {/* Sonic Persona Spotlight Card */}
          <div className={`relative overflow-hidden rounded-3xl p-6 sm:p-10 border border-white/15 shadow-2xl bg-gradient-to-br ${persona.auraGradient} backdrop-blur-2xl transition-all duration-500`}>
            <div className="absolute top-0 right-0 w-96 h-96 rounded-full bg-white/5 blur-[120px] pointer-events-none" />

            <div className="relative z-10 flex flex-col lg:flex-row items-start lg:items-center justify-between gap-8">
              <div className="max-w-2xl space-y-4">
                <div className="flex items-center gap-2">
                  <span className="text-3xl sm:text-4xl">{persona.badgeEmoji}</span>
                  <span className={`text-[10px] font-black uppercase tracking-widest px-3 py-1 rounded-full border ${
                    persona.rarity === 'Legendary'
                      ? 'bg-amber-500/20 text-amber-300 border-amber-500/30'
                      : persona.rarity === 'Epic'
                      ? 'bg-purple-500/20 text-purple-300 border-purple-500/30'
                      : 'bg-cyan-500/20 text-cyan-300 border-cyan-500/30'
                  }`}>
                    {persona.rarity} Persona • {matchScore}% Match
                  </span>
                  <span className="text-xs text-zinc-400">
                    {timeframe === 'weekly' ? 'Sunday Pulse' : timeframe === 'monthly' ? 'Past 30 Days' : 'All-Time'}
                  </span>
                </div>

                <div>
                  <h2 className="text-3xl sm:text-5xl font-black text-white tracking-tight leading-tight">
                    {persona.name}
                  </h2>
                  <p className="text-base sm:text-lg font-medium text-amber-200/90 mt-1 italic">
                    &ldquo;{persona.tagline}&rdquo;
                  </p>
                </div>

                <p className="text-xs sm:text-sm text-zinc-300 leading-relaxed">
                  {persona.description}
                </p>

                {/* Dominant Traits */}
                <div className="flex flex-wrap items-center gap-2 pt-1">
                  {persona.dominantTraits.map((trait, idx) => (
                    <span
                      key={idx}
                      className="inline-flex items-center gap-1.5 px-3 py-1 rounded-full text-xs font-semibold bg-white/10 text-white border border-white/10 backdrop-blur-md"
                    >
                      <Check className="w-3 h-3 text-emerald-400" />
                      <span>{trait}</span>
                    </span>
                  ))}
                </div>

                <p className="text-xs text-zinc-400 italic pt-2">
                  {persona.signatureQuote}
                </p>
              </div>

              {/* Action Hub */}
              <div className="flex flex-col sm:flex-row lg:flex-col gap-3 w-full lg:w-auto shrink-0">
                <button
                  onClick={() => setIsShareModalOpen(true)}
                  className="flex items-center justify-center gap-2 px-6 py-3.5 rounded-full bg-white text-zinc-950 font-bold text-xs hover:bg-zinc-100 transition-all hover:scale-105 active:scale-95 cursor-pointer shadow-lg"
                >
                  <Share2 className="w-4 h-4 text-primary" />
                  <span>Share Persona Card</span>
                </button>

                <button
                  onClick={() => setIsWrappedOpen(true)}
                  className="flex items-center justify-center gap-2 px-6 py-3.5 rounded-full bg-primary hover:bg-amber-300 text-zinc-950 font-bold text-xs shadow-xl shadow-primary/25 hover:scale-105 active:scale-95 transition-all cursor-pointer"
                >
                  <Sparkles className="w-4 h-4 fill-current" />
                  <span>Launch MELØ Wrapped</span>
                  <ArrowRight className="w-4 h-4" />
                </button>
              </div>
            </div>
          </div>

          {/* Key Metrics Grid */}
          <div className="grid grid-cols-2 md:grid-cols-4 gap-4">
            <div className="p-5 rounded-2xl bg-zinc-900/60 border border-white/10 space-y-1">
              <div className="flex items-center gap-2 text-zinc-400 text-xs font-semibold">
                <Clock className="w-4 h-4 text-cyan-400" />
                <span>Total Hours</span>
              </div>
              <p className="text-2xl sm:text-3xl font-black text-white">{totalHours}</p>
            </div>

            <div className="p-5 rounded-2xl bg-zinc-900/60 border border-white/10 space-y-1">
              <div className="flex items-center gap-2 text-zinc-400 text-xs font-semibold">
                <Music2 className="w-4 h-4 text-primary" />
                <span>Tracks Streamed</span>
              </div>
              <p className="text-2xl sm:text-3xl font-black text-white">{totalTracks}</p>
            </div>

            <div className="p-5 rounded-2xl bg-zinc-900/60 border border-white/10 space-y-1">
              <div className="flex items-center gap-2 text-zinc-400 text-xs font-semibold">
                <Flame className="w-4 h-4 text-amber-400" />
                <span>Total Plays</span>
              </div>
              <p className="text-2xl sm:text-3xl font-black text-white">{totalPlays}</p>
            </div>

            <div
              onClick={() => setActiveTab('mastery')}
              className="p-5 rounded-2xl bg-zinc-900/60 hover:bg-zinc-800/80 border border-white/10 hover:border-amber-500/30 transition-all cursor-pointer group space-y-1"
              title="Click to view all milestones and trophies"
            >
              <div className="flex items-center justify-between text-zinc-400 text-xs font-semibold">
                <div className="flex items-center gap-2">
                  <Trophy className="w-4 h-4 text-amber-400" />
                  <span>Mastery Tier</span>
                </div>
                <ArrowRight className="w-3.5 h-3.5 text-zinc-500 group-hover:text-amber-400 transition-colors" />
              </div>
              <p className="text-lg sm:text-xl font-bold text-amber-300 truncate">
                {tier.badge} {tier.name}
              </p>
            </div>
          </div>

          {/* ── Top Tracks and Top Artists Split ──────────────────────────── */}
          <div className="grid grid-cols-1 lg:grid-cols-2 gap-8 pt-4">
            {/* Top Tracks */}
            <div className="space-y-4">
              <div className="flex items-center justify-between">
                <div className="flex items-center gap-2 text-white font-bold text-lg">
                  <TrendingUp className="w-5 h-5 text-primary" />
                  <h3>Your Top Tracks</h3>
                </div>
                <span className="text-[11px] font-semibold text-zinc-400 uppercase tracking-wider">
                  Streamed Minutes
                </span>
              </div>

              <div className="space-y-2">
                {topStreamedTracks.length > 0 ? (
                  topStreamedTracks.slice(0, 5).map((track, idx) => {
                    const rankBadge = [
                      'bg-gradient-to-br from-amber-400 to-amber-600 text-zinc-950 font-black shadow-[0_0_10px_rgba(245,158,11,0.4)]',
                      'bg-gradient-to-br from-zinc-200 to-zinc-400 text-zinc-950 font-black shadow-[0_0_8px_rgba(212,212,216,0.3)]',
                      'bg-gradient-to-br from-amber-700 to-amber-900 text-amber-100 font-black shadow-[0_0_8px_rgba(180,83,9,0.3)]',
                      'bg-zinc-800 text-zinc-400 font-bold border border-white/10',
                      'bg-zinc-800 text-zinc-400 font-bold border border-white/10',
                    ][idx] || 'bg-zinc-800 text-zinc-400 font-bold';

                    return (
                      <div
                        key={idx}
                        onClick={() => setCurrentTrack(track)}
                        className="flex items-center justify-between p-3 rounded-2xl bg-zinc-900/60 hover:bg-zinc-800/80 border border-white/5 hover:border-white/15 transition-all cursor-pointer group"
                      >
                        <div className="flex items-center gap-3 truncate min-w-0">
                          <span className={`w-6 h-6 rounded-full flex items-center justify-center text-xs shrink-0 ${rankBadge}`}>
                            {idx + 1}
                          </span>
                          <img
                            src={track.albumArt || (track as any).thumbnail || ''}
                            alt={track.title}
                            className="w-10 h-10 rounded-xl object-cover shrink-0 shadow-md group-hover:scale-105 transition-transform"
                            onError={(e) => {
                              (e.currentTarget as HTMLImageElement).src = 'https://images.unsplash.com/photo-1511671782779-c97d3d27a1d4?w=100&auto=format&fit=crop&q=80';
                            }}
                          />
                          <div className="truncate min-w-0">
                            <p className="text-sm font-semibold text-white truncate group-hover:text-primary transition-colors">
                              {track.title}
                            </p>
                            <div className="flex items-center gap-1.5 text-xs text-zinc-400 truncate">
                              <span
                                onClick={(e) => {
                                  e.stopPropagation();
                                  router.push('/artist/' + encodeURIComponent(track.artist));
                                }}
                                className="hover:text-primary hover:underline transition-colors cursor-pointer truncate"
                                title={`Visit ${track.artist}'s page`}
                              >
                                {track.artist}
                              </span>
                              <span className="text-zinc-600">•</span>
                              <span className="text-[11px] text-zinc-400 font-mono shrink-0">
                                {track.minutesStreamed} min{track.minutesStreamed !== 1 ? 's' : ''}
                              </span>
                            </div>
                          </div>
                        </div>

                        <div className="flex items-center gap-2 shrink-0 ml-2">
                          <span className="text-[10px] font-mono font-bold text-primary/90 bg-primary/10 border border-primary/20 px-2 py-0.5 rounded-full shrink-0">
                            {track.minutesStreamed}m
                          </span>
                          <div className="w-8 h-8 rounded-full flex items-center justify-center bg-white/10 group-hover:bg-primary group-hover:text-zinc-950 transition-all opacity-0 group-hover:opacity-100">
                            <Play className="w-4 h-4 fill-current ml-0.5" />
                          </div>
                        </div>
                      </div>
                    );
                  })
                ) : (
                  <p className="text-xs text-zinc-500 p-4">No top tracks recorded yet.</p>
                )}
              </div>
            </div>

            {/* Top 5 Artists with Profile Pictures & Visual Progress Bars */}
            <div className="space-y-4">
              <div className="flex items-center justify-between">
                <div className="flex items-center gap-2 text-white font-bold text-lg">
                  <Disc className="w-5 h-5 text-cyan-400" />
                  <h3>Your Top 5 Artists</h3>
                </div>
                <span className="text-[11px] font-semibold text-zinc-400 uppercase tracking-wider">
                  Listening Share
                </span>
              </div>

              <div className="space-y-2.5">
                {top5Artists.map((artist, idx) => {
                  const rankStyles = [
                    {
                      badge: 'bg-gradient-to-br from-amber-400 to-amber-600 text-zinc-950 font-black shadow-[0_0_12px_rgba(245,158,11,0.5)]',
                      barGradient: 'from-amber-500 via-yellow-400 to-amber-300',
                      barGlow: 'shadow-[0_0_10px_rgba(245,158,11,0.4)]',
                      textColor: 'text-amber-300',
                    },
                    {
                      badge: 'bg-gradient-to-br from-zinc-200 to-zinc-400 text-zinc-950 font-black shadow-[0_0_10px_rgba(212,212,216,0.3)]',
                      barGradient: 'from-cyan-400 to-blue-500',
                      barGlow: 'shadow-[0_0_10px_rgba(56,189,248,0.3)]',
                      textColor: 'text-cyan-300',
                    },
                    {
                      badge: 'bg-gradient-to-br from-amber-700 to-amber-900 text-amber-100 font-black shadow-[0_0_10px_rgba(180,83,9,0.3)]',
                      barGradient: 'from-purple-500 to-pink-500',
                      barGlow: 'shadow-[0_0_10px_rgba(168,85,247,0.3)]',
                      textColor: 'text-purple-300',
                    },
                    {
                      badge: 'bg-zinc-800 text-zinc-300 font-bold border border-white/10',
                      barGradient: 'from-emerald-400 to-teal-500',
                      barGlow: 'shadow-[0_0_10px_rgba(52,211,153,0.3)]',
                      textColor: 'text-emerald-300',
                    },
                    {
                      badge: 'bg-zinc-800 text-zinc-300 font-bold border border-white/10',
                      barGradient: 'from-rose-500 to-orange-400',
                      barGlow: 'shadow-[0_0_10px_rgba(244,63,94,0.3)]',
                      textColor: 'text-rose-300',
                    }
                  ][idx] || {
                    badge: 'bg-zinc-800 text-zinc-300 border border-white/10',
                    barGradient: 'from-primary to-accent',
                    barGlow: '',
                    textColor: 'text-zinc-300',
                  };

                  return (
                    <div
                      key={idx}
                      onClick={() => router.push('/artist/' + encodeURIComponent(artist.name))}
                      className="p-3 sm:p-3.5 rounded-2xl bg-zinc-900/70 hover:bg-zinc-800/80 border border-white/10 hover:border-white/20 transition-all space-y-2 group cursor-pointer"
                      title={`Visit ${artist.name}'s page`}
                    >
                      <div className="flex items-center justify-between gap-3">
                        <div className="flex items-center gap-3 min-w-0">
                          {/* Rank Badge */}
                          <div className={`w-6 h-6 rounded-full flex items-center justify-center text-xs shrink-0 ${rankStyles.badge}`}>
                            #{idx + 1}
                          </div>

                          {/* Artist Profile Picture */}
                          <div className="relative w-10 h-10 rounded-full overflow-hidden border-2 border-white/15 shadow-md shrink-0 bg-zinc-800 group-hover:border-primary/60 transition-colors">
                            {artist.thumbnail ? (
                              <img
                                src={artist.thumbnail}
                                alt={artist.name}
                                className="w-full h-full object-cover group-hover:scale-110 transition-transform duration-300"
                                onError={(e) => {
                                  (e.currentTarget as HTMLImageElement).src = 'https://images.unsplash.com/photo-1511671782779-c97d3d27a1d4?w=300&auto=format&fit=crop&q=80';
                                }}
                              />
                            ) : (
                              <div className="w-full h-full flex items-center justify-center bg-gradient-to-br from-zinc-800 to-zinc-900 text-white font-bold text-xs">
                                {artist.name.charAt(0)}
                              </div>
                            )}
                          </div>

                          {/* Artist Info */}
                          <div className="min-w-0 truncate">
                            <p className="text-sm font-bold text-white truncate group-hover:text-primary transition-colors flex items-center gap-1.5">
                              <span className="truncate">{artist.name}</span>
                              <ArrowRight className="w-3.5 h-3.5 opacity-0 -translate-x-1 group-hover:opacity-100 group-hover:translate-x-0 transition-all text-primary shrink-0" />
                            </p>
                            <p className="text-[11px] text-zinc-400 truncate">
                              {artist.plays} stream{artist.plays !== 1 ? 's' : ''} • {artist.minutesStreamed} mins
                            </p>
                          </div>
                        </div>

                        {/* Percentage Share */}
                        <div className="text-right shrink-0">
                          <span className={`text-xs font-black font-mono ${rankStyles.textColor}`}>
                            {artist.percentage}%
                          </span>
                        </div>
                      </div>

                      {/* Horizontal Visual Listening Progress Bar */}
                      <div className="w-full h-2 rounded-full bg-white/5 border border-white/5 overflow-hidden">
                        <motion.div
                          initial={{ width: 0 }}
                          animate={{ width: `${artist.percentage}%` }}
                          transition={{ duration: 0.7, delay: idx * 0.08, ease: 'easeOut' }}
                          className={`h-full rounded-full bg-gradient-to-r ${rankStyles.barGradient} ${rankStyles.barGlow}`}
                        />
                      </div>
                    </div>
                  );
                })}
              </div>
            </div>
          </div>
        </motion.div>
      )}

      {/* ── TAB 2: MUSICAL MASTERY & BADGES SHOWCASE ─────────────────────── */}
      {activeTab === 'mastery' && (
        <motion.div
          key="tab-mastery"
          initial={{ opacity: 0, y: 12 }}
          animate={{ opacity: 1, y: 0 }}
          exit={{ opacity: 0 }}
          transition={{ duration: 0.2 }}
          className="space-y-6"
        >
          {/* Mastery Tier Showcase Hero Banner */}
          <div className="relative overflow-hidden rounded-3xl p-6 sm:p-8 border border-primary/20 bg-gradient-to-br from-primary/10 via-zinc-900/90 to-zinc-950 shadow-2xl backdrop-blur-xl">
            <div className="flex flex-col sm:flex-row sm:items-center justify-between gap-6">
              <div className="flex items-center gap-4">
                <div className="w-16 h-16 sm:w-20 sm:h-20 rounded-2xl bg-primary/20 border border-primary/30 flex items-center justify-center text-4xl sm:text-5xl shadow-[0_0_25px_var(--primary-glow-subtle)] shrink-0">
                  {tier.badge}
                </div>
                <div>
                  <div className="flex items-center gap-2">
                    <span className="text-[10px] font-black uppercase tracking-widest px-2.5 py-0.5 rounded-full bg-primary/20 text-primary border border-primary/30">
                      Tier Progress
                    </span>
                    <span className="text-xs text-zinc-400 font-mono">
                      {tier.unlockedCount} / {tier.totalCount} Unlocked
                    </span>
                  </div>
                  <h2 className="text-2xl sm:text-3xl font-black text-white mt-1">
                    {tier.name}
                  </h2>
                  <p className="text-xs text-zinc-300 max-w-xl mt-1 leading-relaxed">
                    Audiophile milestones celebrating deep discovery, long sessions, nocturnal listening, and catalog devotion.
                  </p>
                </div>
              </div>

              {/* Progress Stats Box */}
              <div className="sm:text-right shrink-0 bg-zinc-950/60 p-4 rounded-2xl border border-white/10 min-w-[180px]">
                <div className="text-xs text-zinc-400 font-semibold">Tier Completion</div>
                <div className="text-3xl font-black text-amber-300 font-mono">
                  {Math.round((tier.unlockedCount / tier.totalCount) * 100)}%
                </div>
                <div className="w-full h-2 rounded-full bg-white/10 mt-2 overflow-hidden">
                  <div 
                    className="h-full rounded-full bg-gradient-to-r from-amber-500 to-yellow-300 transition-all duration-500"
                    style={{ width: `${(tier.unlockedCount / tier.totalCount) * 100}%` }}
                  />
                </div>
              </div>
            </div>
          </div>

          {/* Filter Bar */}
          <div className="flex flex-col sm:flex-row sm:items-center justify-between gap-4">
            <div>
              <div className="flex items-center gap-2 text-white font-bold text-xl">
                <Award className="w-5 h-5 text-amber-400" />
                <h3>All Milestones & Badges</h3>
              </div>
              <p className="text-xs text-zinc-400 mt-0.5">
                Every trophy tracks your genuine streaming milestones across your music journey.
              </p>
            </div>

            <div className="flex items-center gap-2 p-1 rounded-2xl bg-zinc-900 border border-white/10 self-start sm:self-auto">
              <button
                onClick={() => setBadgeFilter('all')}
                className={`px-3 py-1.5 rounded-xl text-xs font-bold transition-all cursor-pointer ${
                  badgeFilter === 'all'
                    ? 'bg-primary text-zinc-950 shadow-md'
                    : 'text-zinc-400 hover:text-white'
                }`}
              >
                All ({achievements.length})
              </button>
              <button
                onClick={() => setBadgeFilter('unlocked')}
                className={`px-3 py-1.5 rounded-xl text-xs font-bold transition-all cursor-pointer ${
                  badgeFilter === 'unlocked'
                    ? 'bg-emerald-400 text-zinc-950 shadow-md'
                    : 'text-zinc-400 hover:text-white'
                }`}
              >
                Unlocked ({tier.unlockedCount})
              </button>
              <button
                onClick={() => setBadgeFilter('locked')}
                className={`px-3 py-1.5 rounded-xl text-xs font-bold transition-all cursor-pointer ${
                  badgeFilter === 'locked'
                    ? 'bg-zinc-700 text-white shadow-md'
                    : 'text-zinc-400 hover:text-white'
                }`}
              >
                Locked ({tier.totalCount - tier.unlockedCount})
              </button>
            </div>
          </div>

          {/* Badges Grid */}
          <div className="grid grid-cols-1 sm:grid-cols-2 lg:grid-cols-4 gap-4">
            {filteredAchievements.map((item) => (
              <div
                key={item.id}
                className={`relative overflow-hidden p-5 rounded-2xl border transition-all duration-200 flex flex-col justify-between gap-4 ${
                  item.isUnlocked
                    ? 'bg-zinc-900/90 border-amber-500/20 shadow-xl hover:border-amber-500/40'
                    : 'bg-zinc-950/60 border-white/5 opacity-60 hover:opacity-80'
                }`}
              >
                <div className="space-y-2">
                  <div className="flex items-center justify-between">
                    <span className="text-2xl">{item.icon}</span>
                    <div className="flex items-center gap-1.5">
                      <span className="text-[10px] font-bold uppercase tracking-wider text-zinc-400">
                        {item.rarity}
                      </span>
                      {item.isUnlocked ? (
                        <CheckCircle2 className="w-4 h-4 text-emerald-400" />
                      ) : (
                        <Lock className="w-3.5 h-3.5 text-zinc-500" />
                      )}
                    </div>
                  </div>

                  <div>
                    <h4 className="text-sm font-bold text-white tracking-tight">{item.title}</h4>
                    <p className="text-[11px] font-semibold text-primary">{item.subtitle}</p>
                  </div>

                  <p className="text-[11px] text-zinc-400 leading-relaxed">
                    {item.description}
                  </p>
                </div>

                {/* Progress Bar */}
                <div className="space-y-1 pt-2 border-t border-white/5">
                  <div className="flex items-center justify-between text-[10px] font-mono text-zinc-400">
                    <span>{item.isUnlocked ? 'Completed' : 'Progress'}</span>
                    <span>{item.progress} / {item.maxProgress}</span>
                  </div>
                  <div className="w-full h-1.5 rounded-full bg-white/10 overflow-hidden">
                    <div
                      className="h-full rounded-full transition-all duration-500"
                      style={{
                        width: `${(item.progress / item.maxProgress) * 100}%`,
                        backgroundColor: item.isUnlocked ? item.accentColor : '#71717a'
                      }}
                    />
                  </div>
                </div>
              </div>
            ))}
          </div>

          {filteredAchievements.length === 0 && (
            <div className="text-center py-12 rounded-2xl bg-zinc-900/40 border border-white/5">
              <Trophy className="w-8 h-8 text-zinc-600 mx-auto mb-2" />
              <p className="text-sm text-zinc-400">No badges found in this category.</p>
            </div>
          )}
        </motion.div>
      )}

      {/* ── Shareable Persona Card Modal ─────────────────────────────────── */}
      <AnimatePresence>
        {isShareModalOpen && (
          <div className="fixed inset-0 z-50 flex items-center justify-center p-4 select-none">
            <motion.div
              initial={{ opacity: 0 }}
              animate={{ opacity: 1 }}
              exit={{ opacity: 0 }}
              onClick={() => setIsShareModalOpen(false)}
              className="absolute inset-0 bg-black/75 backdrop-blur-md"
            />

            <motion.div
              initial={{ opacity: 0, scale: 0.94, y: 15 }}
              animate={{ opacity: 1, scale: 1, y: 0 }}
              exit={{ opacity: 0, scale: 0.94, y: 15 }}
              className="relative w-full max-w-lg rounded-3xl p-6 sm:p-8 border border-white/20 shadow-2xl z-10 space-y-6 overflow-hidden bg-zinc-950"
            >
              <div className="flex items-center justify-between pb-3 border-b border-white/10">
                <div className="flex items-center gap-2">
                  <Sparkles className="w-4 h-4 text-primary" />
                  <h3 className="text-sm font-bold text-white">Your Shareable Sonic Card</h3>
                </div>
                <button
                  onClick={() => setIsShareModalOpen(false)}
                  className="p-1 rounded-lg text-zinc-400 hover:text-white"
                >
                  <X className="w-4 h-4" />
                </button>
              </div>

              {/* The Visual Physical Cassette/Card */}
              <div className={`relative p-6 sm:p-8 rounded-2xl border border-white/20 bg-gradient-to-br ${persona.auraGradient} shadow-2xl text-left space-y-5 overflow-hidden`}>
                <div className="flex items-center justify-between">
                  <div className="flex items-center gap-2">
                    <span className="text-2xl">{persona.badgeEmoji}</span>
                    <span className="text-xs font-black uppercase tracking-widest text-amber-300">
                      MELØ • {timeframe.toUpperCase()}
                    </span>
                  </div>
                  <span className="text-xs font-bold px-2.5 py-0.5 rounded-full bg-white/10 text-white border border-white/15">
                    {tier.name}
                  </span>
                </div>

                <div>
                  <h4 className="text-2xl sm:text-3xl font-black text-white tracking-tight">{persona.name}</h4>
                  <p className="text-xs text-amber-200/90 font-medium italic mt-0.5">&ldquo;{persona.tagline}&rdquo;</p>
                </div>

                <div className="p-3 rounded-xl bg-black/40 border border-white/10 space-y-1.5 text-xs">
                  <p className="text-zinc-300 leading-relaxed text-[11px]">{persona.description}</p>
                  <div className="flex flex-wrap gap-1.5 pt-1">
                    {persona.dominantTraits.map((t, i) => (
                      <span key={i} className="text-[10px] px-2 py-0.5 rounded-md bg-white/10 text-zinc-200 font-medium">
                        {t}
                      </span>
                    ))}
                  </div>
                </div>

                <div className="flex items-center justify-between text-[10px] font-mono text-zinc-400 pt-2 border-t border-white/10">
                  <span>Listener: {displayHandle}</span>
                  <span>Audio DNA • 2026</span>
                </div>
              </div>

              {/* Actions */}
              <div className="flex items-center gap-3">
                <button
                  onClick={handleCopyCard}
                  className="flex-1 flex items-center justify-center gap-2 py-3 rounded-xl bg-primary text-zinc-950 font-bold text-xs hover:bg-amber-300 transition-all cursor-pointer"
                >
                  {hasCopied ? <Check className="w-4 h-4" /> : <Copy className="w-4 h-4" />}
                  <span>{hasCopied ? 'Copied Text!' : 'Copy Sonic Card'}</span>
                </button>
                <button
                  onClick={() => {
                    handleCopyCard();
                    setIsShareModalOpen(false);
                  }}
                  className="px-5 py-3 rounded-xl bg-white/10 hover:bg-white/20 text-white font-bold text-xs transition-all cursor-pointer"
                >
                  Done
                </button>
              </div>
            </motion.div>
          </div>
        )}
      </AnimatePresence>

      <WrappedModal 
        isOpen={isWrappedOpen} 
        onClose={() => setIsWrappedOpen(false)} 
        stats={wrappedStats} 
        userName={cleanUserName} 
      />
    </motion.div>
  );
}
