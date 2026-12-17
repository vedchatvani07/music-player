import React, { useEffect, useMemo, useState } from 'react';
import { createPortal } from 'react-dom';
import {
  useListeningStats,
  useAuthStore,
  usePlayerStore,
  WrappedModal,
  ArtistDossierModal,
  computeSonicPersona,
  computeAchievements,
  isTauriEnvironment,
  sqliteGetHistory,
  sqliteGetFavorites,
  sqliteGetPlaylists,
  Track,
  useRouter,
  getAvailableWrappedEditions,
  computeHardcoreStats,
  computeArtistDossier,
  loadPlayTelemetryWithFallback,
  type StatsTimeframe,
  type PlayTelemetryEvent,
} from '@melo/ui';
import {
  Activity,
  ArrowRight,
  Award,
  BarChart3,
  Calendar,
  Check,
  CheckCircle2,
  Clock,
  Copy,
  Disc,
  Flame,
  HardDrive,
  Lock,
  Music2,
  Play,
  Share2,
  SkipForward,
  Sparkles,
  TrendingUp,
  Trophy,
  X,
  Zap,
} from 'lucide-react';
import { motion, AnimatePresence } from 'framer-motion';
import { toast } from 'sonner';

const TIMEFRAME_PILLS: Array<{ id: StatsTimeframe; label: string }> = [
  { id: '7d', label: '7D' },
  { id: '30d', label: '30D' },
  { id: '90d', label: '90D' },
  { id: 'ytd', label: 'YTD' },
  { id: 'all', label: 'ALL TIME' },
];

export function StatsPage() {
  const router = useRouter();
  const { data: serverStats } = useListeningStats();
  const { user } = useAuthStore();
  const { setCurrentTrack } = usePlayerStore();
  const [isWrappedOpen, setIsWrappedOpen] = useState(false);
  const [selectedWrappedKey, setSelectedWrappedKey] = useState<string | undefined>(undefined);
  const [isShareModalOpen, setIsShareModalOpen] = useState(false);
  const [hasCopied, setHasCopied] = useState(false);

  const [activeTab, setActiveTab] = useState<'dna' | 'mastery'>('dna');
  const [badgeFilter, setBadgeFilter] = useState<'all' | 'unlocked' | 'locked'>('all');
  const [timeframe, setTimeframe] = useState<StatsTimeframe>('30d');
  const [leaderSort, setLeaderSort] = useState<'minutes' | 'plays'>('minutes');
  const [songsExpanded, setSongsExpanded] = useState(false);
  const [artistsExpanded, setArtistsExpanded] = useState(false);
  const [hoveredHeatDay, setHoveredHeatDay] = useState<{
    label: string;
    minutes: number;
    plays: number;
  } | null>(null);
  const [dossierArtist, setDossierArtist] = useState<string | null>(null);

  const [telemetryEvents, setTelemetryEvents] = useState<PlayTelemetryEvent[]>([]);
  const [localHistory, setLocalHistory] = useState<Track[]>([]);
  const [localFavorites, setLocalFavorites] = useState<Track[]>([]);
  const [localPlaylists, setLocalPlaylists] = useState<any[]>([]);

  useEffect(() => {
    async function loadLocalData() {
      const tel = await loadPlayTelemetryWithFallback().catch(() => []);
      setTelemetryEvents(tel);
      if (isTauriEnvironment()) {
        try {
          const [hist, favs, pls] = await Promise.all([
            sqliteGetHistory(300),
            sqliteGetFavorites(),
            sqliteGetPlaylists(),
          ]);
          setLocalHistory(hist || []);
          setLocalFavorites(favs || []);
          setLocalPlaylists(pls || []);
        } catch (e) {
          console.debug('Failed to load local sqlite stats data:', e);
        }
      }
    }
    void loadLocalData();
  }, []);

  const cleanUserName = (user?.username || user?.name || 'You').replace(/^@/, '');
  const displayHandle = cleanUserName;

  const activeTracks: Track[] = useMemo(
    () => (localHistory.length > 0 ? localHistory : serverStats?.topTracks || []),
    [localHistory, serverStats]
  );

  const hardcore = useMemo(
    () =>
      computeHardcoreStats({
        telemetryEvents,
        historyTracks: activeTracks,
        favorites: localFavorites,
        playlists: localPlaylists,
        timeframe,
      }),
    [telemetryEvents, activeTracks, localFavorites, localPlaylists, timeframe]
  );

  const personaTimeframe =
    timeframe === '7d' ? 'weekly' : timeframe === '30d' ? 'monthly' : 'lifetime';
  const analysis = useMemo(
    () => computeSonicPersona(activeTracks, personaTimeframe),
    [activeTracks, personaTimeframe]
  );
  const { persona, matchScore } = analysis;

  const { achievements, tier } = useMemo(
    () => computeAchievements(activeTracks, localFavorites, localPlaylists),
    [activeTracks, localFavorites, localPlaylists]
  );

  const filteredAchievements = achievements.filter((item) => {
    if (badgeFilter === 'unlocked') return item.isUnlocked;
    if (badgeFilter === 'locked') return !item.isUnlocked;
    return true;
  });

  const earnedTimestamps = useMemo(() => {
    const out: number[] = [];
    for (const ev of telemetryEvents) {
      if (ev.playedAtMs > 0) out.push(ev.playedAtMs);
    }
    for (const tr of activeTracks) {
      const ts = Number((tr as any).playedAt || (tr as any).played_at || (tr as any).timestamp || 0);
      if (ts > 0) out.push(ts);
    }
    return out;
  }, [telemetryEvents, activeTracks]);

  const wrappedEditions = useMemo(
    () => getAvailableWrappedEditions(earnedTimestamps),
    [earnedTimestamps]
  );

  const wrappedStats = useMemo(
    () => ({
      totalTracks: hardcore.uniqueTracks,
      totalPlays: hardcore.totalStreams,
      totalMinutes: hardcore.totalMinutes,
      totalHours: hardcore.totalHours,
      topTracks: hardcore.topSongsByMinutes.slice(0, 10).map((s) => ({
        ...s.track,
        playCount: s.plays,
        minutesStreamed: s.minutes,
      })),
      topArtists: hardcore.topArtistsByMinutes.slice(0, 10).map((a) => ({
        name: a.name,
        plays: a.plays,
        minutesStreamed: a.minutes,
        thumbnail: a.thumbnail,
      })),
      persona: {
        title: persona.name,
        description: persona.description,
      },
    }),
    [hardcore, persona]
  );

  const activeDossier = useMemo(() => {
    if (!dossierArtist) return null;
    return computeArtistDossier({
      artistName: dossierArtist,
      telemetryEvents,
      historyTracks: activeTracks,
    });
  }, [dossierArtist, telemetryEvents, activeTracks]);

  const handleCopyCard = () => {
    const text = `MELØ Persona: ${persona.name} (${persona.tagline})\nMastery Tier: ${tier.name} (${tier.unlockedCount}/${tier.totalCount} Milestones)\nTime Listened: ${hardcore.totalHours}h (${hardcore.totalStreams} streams)\nTraits: ${persona.dominantTraits.join(', ')}`;
    navigator.clipboard.writeText(text);
    setHasCopied(true);
    toast.success('Sonic card copied to clipboard');
    setTimeout(() => setHasCopied(false), 2000);
  };

  const displayedSongs = (
    leaderSort === 'minutes' ? hardcore.topSongsByMinutes : hardcore.topSongsByPlays
  ).slice(0, songsExpanded ? 50 : 10);

  const displayedArtists = (
    leaderSort === 'minutes' ? hardcore.topArtistsByMinutes : hardcore.topArtistsByPlays
  ).slice(0, artistsExpanded ? 25 : 8);

  const maxHourVal = Math.max(1, ...hardcore.hourlyMinutes);
  const maxDowVal = Math.max(1, ...hardcore.dayOfWeekMinutes.map((d) => d.minutes));
  const maxSongStat = Math.max(
    1,
    ...displayedSongs.map((s) => (leaderSort === 'minutes' ? s.minutes : s.plays))
  );
  const maxArtistStat = Math.max(
    1,
    ...displayedArtists.map((a) => (leaderSort === 'minutes' ? a.minutes : a.plays))
  );

  return (
    <motion.div
      initial={{ opacity: 0, y: 12 }}
      animate={{ opacity: 1, y: 0 }}
      exit={{ opacity: 0 }}
      transition={{ duration: 0.2 }}
      className="p-4 sm:p-8 pb-36 max-w-7xl mx-auto space-y-8 select-none"
    >
      {/* Top Header & Tab Switcher */}
      <div className="flex flex-col md:flex-row md:items-center justify-between gap-4">
        <div>
          <div className="inline-flex items-center gap-1.5 px-3 py-1 rounded-full bg-amber-400/10 border border-amber-400/25 text-amber-300 text-xs font-bold uppercase tracking-wider mb-2">
            <Activity className="w-3.5 h-3.5" />
            <span>Audio Telemetry &amp; Archive</span>
          </div>
          <h1 className="text-3xl sm:text-4xl font-black text-white tracking-tight">
            {displayHandle}&apos;s Listening Insights
          </h1>
          <p className="text-xs sm:text-sm text-zinc-400 mt-1">
            Deep listening telemetry, circadian habits, obsession tracking, and milestones — saved locally.
          </p>
        </div>

        <div className="flex items-center p-1 rounded-2xl bg-zinc-900 border border-white/10 self-start md:self-auto shadow-xl">
          <button
            onClick={() => setActiveTab('dna')}
            className={`flex items-center gap-2 px-4 py-2 rounded-xl text-xs font-bold transition-all cursor-pointer ${
              activeTab === 'dna'
                ? 'bg-amber-400 text-zinc-950 shadow-md font-black'
                : 'text-zinc-400 hover:text-white'
            }`}
          >
            <BarChart3 className="w-3.5 h-3.5" />
            <span>Stats Telemetry</span>
          </button>
          <button
            onClick={() => setActiveTab('mastery')}
            className={`flex items-center gap-2 px-4 py-2 rounded-xl text-xs font-bold transition-all cursor-pointer ${
              activeTab === 'mastery'
                ? 'bg-amber-400 text-zinc-950 shadow-md font-black'
                : 'text-zinc-400 hover:text-white'
            }`}
          >
            <Trophy className="w-3.5 h-3.5" />
            <span>Trophies</span>
            <span
              className={`px-1.5 py-0.5 rounded-full text-[10px] font-mono font-bold tabular-nums ${
                activeTab === 'mastery'
                  ? 'bg-zinc-950 text-amber-300'
                  : 'bg-white/10 text-amber-300'
              }`}
            >
              {tier.unlockedCount}/{tier.totalCount}
            </span>
          </button>
        </div>
      </div>

      {activeTab === 'dna' && (
        <div className="space-y-6">
          {/* Timeframe Bar */}
          <div className="flex flex-wrap items-center justify-between gap-3">
            <span className="text-xs font-bold uppercase tracking-wider text-zinc-400">
              Telemetry Window
            </span>
            <div className="flex items-center p-1 rounded-2xl bg-zinc-900 border border-white/10">
              {TIMEFRAME_PILLS.map((pill) => (
                <button
                  key={pill.id}
                  type="button"
                  onClick={() => setTimeframe(pill.id)}
                  className={`px-3.5 py-1.5 rounded-xl text-xs font-bold transition-all cursor-pointer ${
                    timeframe === pill.id
                      ? 'bg-amber-400 text-zinc-950 shadow-md'
                      : 'text-zinc-400 hover:text-white'
                  }`}
                >
                  {pill.label}
                </button>
              ))}
            </div>
          </div>

          {/* 1. Core Telemetry Strip */}
          <div className="grid grid-cols-2 sm:grid-cols-3 lg:grid-cols-6 gap-3">
            <div className="p-4 rounded-2xl bg-zinc-900/90 border border-white/10 space-y-1">
              <p className="text-[11px] font-semibold text-zinc-400 flex items-center gap-1.5">
                <Clock className="w-3.5 h-3.5 text-amber-400" />
                Listening Time
              </p>
              <p className="text-2xl font-black text-white tabular-nums">
                {hardcore.totalMinutes.toLocaleString()}m
              </p>
              <p className="text-[11px] text-zinc-400 tabular-nums">{hardcore.totalHours} hrs</p>
            </div>

            <div className="p-4 rounded-2xl bg-zinc-900/90 border border-white/10 space-y-1">
              <p className="text-[11px] font-semibold text-zinc-400 flex items-center gap-1.5">
                <Music2 className="w-3.5 h-3.5 text-emerald-400" />
                Total Streams
              </p>
              <p className="text-2xl font-black text-white tabular-nums">
                {hardcore.totalStreams.toLocaleString()}
              </p>
              <p className="text-[11px] text-zinc-400 tabular-nums">
                {hardcore.uniqueTracks} songs · {hardcore.uniqueArtists} artists
              </p>
            </div>

            <div className="p-4 rounded-2xl bg-zinc-900/90 border border-white/10 space-y-1">
              <p className="text-[11px] font-semibold text-zinc-400">Daily Average</p>
              <p className="text-2xl font-black text-white tabular-nums">
                {hardcore.avgDailyMinutes}m
              </p>
              <p className="text-[11px] text-zinc-400 tabular-nums">
                Peak: {hardcore.peakDayMinutes}m
              </p>
            </div>

            <div className="p-4 rounded-2xl bg-zinc-900/90 border border-white/10 space-y-1">
              <p className="text-[11px] font-semibold text-zinc-400 flex items-center gap-1.5">
                <CheckCircle2 className="w-3.5 h-3.5 text-emerald-400" />
                Completion Rate
              </p>
              <p className="text-2xl font-black text-emerald-400 tabular-nums">
                {hardcore.completionRatePct !== null ? `${hardcore.completionRatePct}%` : '—'}
              </p>
              <p className="text-[11px] text-zinc-400 tabular-nums">
                {hardcore.completedCount} full plays
              </p>
            </div>

            <div className="p-4 rounded-2xl bg-zinc-900/90 border border-white/10 space-y-1">
              <p className="text-[11px] font-semibold text-zinc-400 flex items-center gap-1.5">
                <SkipForward className="w-3.5 h-3.5 text-amber-400" />
                Early Skip Rate
              </p>
              <p className="text-2xl font-black text-amber-300 tabular-nums">
                {hardcore.skipRatePct !== null ? `${hardcore.skipRatePct}%` : '—'}
              </p>
              <p className="text-[11px] text-zinc-400 tabular-nums">
                {hardcore.avgTimeToSkipSec !== null
                  ? `Avg skip: ${hardcore.avgTimeToSkipSec}s`
                  : 'No early skips'}
              </p>
            </div>

            <div className="p-4 rounded-2xl bg-zinc-900/90 border border-white/10 space-y-1">
              <p className="text-[11px] font-semibold text-zinc-400">Avg Track Length</p>
              <p className="text-2xl font-black text-white tabular-nums">
                {hardcore.avgSongDurationSec > 0
                  ? `${Math.floor(hardcore.avgSongDurationSec / 60)}:${String(
                      hardcore.avgSongDurationSec % 60
                    ).padStart(2, '0')}`
                  : '—'}
              </p>
              <p className="text-[11px] text-zinc-400">Across streams</p>
            </div>
          </div>

          {/* 2. Persona Spotlight + Wrapped Vault (Earned Only) */}
          <div className="grid grid-cols-1 lg:grid-cols-3 gap-4">
            <div className="lg:col-span-2 p-6 rounded-2xl bg-zinc-900 border border-white/10 flex flex-col justify-between gap-5">
              <div className="space-y-3">
                <div className="flex flex-wrap items-center gap-2">
                  <span className="text-2xl">{persona.badgeEmoji}</span>
                  <span className="text-[10px] font-black uppercase tracking-widest px-2.5 py-0.5 rounded-full bg-amber-400/15 text-amber-300 border border-amber-400/30">
                    {persona.rarity} Persona · {matchScore}% Match
                  </span>
                </div>
                <div>
                  <h2 className="text-2xl sm:text-3xl font-black text-white">{persona.name}</h2>
                  <p className="text-sm text-amber-300/90 italic mt-0.5">
                    &ldquo;{persona.tagline}&rdquo;
                  </p>
                </div>
                <p className="text-xs text-zinc-300 leading-relaxed">{persona.description}</p>
                <div className="flex flex-wrap gap-1.5">
                  {persona.dominantTraits.map((tr) => (
                    <span
                      key={tr}
                      className="px-2.5 py-1 rounded-full text-[11px] font-semibold bg-zinc-950 border border-white/10 text-zinc-200"
                    >
                      {tr}
                    </span>
                  ))}
                </div>
              </div>
              <div className="flex flex-wrap items-center gap-2.5">
                <button
                  type="button"
                  onClick={() => setIsShareModalOpen(true)}
                  className="px-4 py-2 rounded-full bg-white text-zinc-950 font-bold text-xs inline-flex items-center gap-1.5 hover:bg-zinc-200 cursor-pointer"
                >
                  <Share2 className="w-3.5 h-3.5" />
                  <span>Share Sonic Card</span>
                </button>
                <button
                  type="button"
                  onClick={() => {
                    setSelectedWrappedKey(wrappedEditions[0]?.key);
                    setIsWrappedOpen(true);
                  }}
                  className="px-4 py-2 rounded-full bg-amber-400 text-zinc-950 font-bold text-xs inline-flex items-center gap-1.5 hover:brightness-110 cursor-pointer"
                >
                  <Sparkles className="w-3.5 h-3.5" />
                  <span>Preview Live Wrapped</span>
                </button>
              </div>
            </div>

            <div className="p-6 rounded-2xl bg-zinc-900 border border-white/10 space-y-3 flex flex-col justify-between">
              <div>
                <div className="flex items-center justify-between gap-2">
                  <h3 className="text-sm font-bold text-white flex items-center gap-1.5">
                    <Calendar className="w-4 h-4 text-amber-400" />
                    <span>Earned Wrapped Vault</span>
                  </h3>
                  <span className="text-[11px] text-zinc-400 font-semibold tabular-nums">
                    {wrappedEditions.length} earned
                  </span>
                </div>
                <p className="text-xs text-zinc-400 mt-1">
                  Mid-Year editions unlock June 25 &amp; Year-End editions unlock Dec 15 once you cross 5+ plays.
                </p>
              </div>

              {wrappedEditions.length > 0 ? (
                <div className="space-y-2">
                  {wrappedEditions.map((ed) => (
                    <button
                      key={ed.key}
                      type="button"
                      onClick={() => {
                        setSelectedWrappedKey(ed.key);
                        setIsWrappedOpen(true);
                      }}
                      className="w-full p-3 rounded-xl bg-zinc-950 hover:bg-zinc-800 border border-white/10 text-left flex items-center justify-between gap-2 cursor-pointer"
                    >
                      <div className="min-w-0">
                        <p className="text-xs font-bold text-white truncate">{ed.shortLabel}</p>
                        <p className="text-[11px] text-zinc-400 truncate">{ed.label}</p>
                      </div>
                      <ArrowRight className="w-4 h-4 text-amber-400 shrink-0" />
                    </button>
                  ))}
                </div>
              ) : (
                <div className="p-4 rounded-xl bg-zinc-950 border border-dashed border-white/10 text-xs text-zinc-400 space-y-2">
                  <p className="font-semibold text-zinc-200">No archived editions yet</p>
                  <p>
                    Keep listening! Your earned Mid-Year and Year-End editions will lock into your vault as you hit seasonal milestones.
                  </p>
                </div>
              )}
            </div>
          </div>

          {/* 3. Streaks & Interactive 84-Day Listening Heatmap */}
          <div className="p-6 rounded-2xl bg-zinc-900 border border-white/10 space-y-4">
            <div className="flex flex-wrap items-center justify-between gap-3">
              <div>
                <h3 className="text-base font-bold text-white flex items-center gap-2">
                  <Flame className="w-4 h-4 text-amber-400" />
                  <span>Streaks &amp; 84-Day Activity Heatmap</span>
                </h3>
                <p className="text-xs text-zinc-400">
                  {hoveredHeatDay
                    ? `${hoveredHeatDay.label}: ${hoveredHeatDay.minutes} mins · ${hoveredHeatDay.plays} streams`
                    : 'Hover or tap any day block to inspect daily listening output'}
                </p>
              </div>
              <div className="flex flex-wrap items-center gap-3 text-xs tabular-nums">
                <div className="px-3 py-1.5 rounded-xl bg-zinc-950 border border-white/10">
                  <span className="text-zinc-400">Current: </span>
                  <strong className="text-emerald-400">{hardcore.currentStreakDays}d</strong>
                </div>
                <div className="px-3 py-1.5 rounded-xl bg-zinc-950 border border-white/10">
                  <span className="text-zinc-400">Longest: </span>
                  <strong className="text-amber-300">{hardcore.longestStreakDays}d</strong>
                </div>
                <div className="px-3 py-1.5 rounded-xl bg-zinc-950 border border-white/10">
                  <span className="text-zinc-400">Active Days: </span>
                  <strong className="text-white">{hardcore.activeDaysCount}</strong>
                </div>
                <div className="px-3 py-1.5 rounded-xl bg-zinc-950 border border-white/10">
                  <span className="text-zinc-400">Best Day: </span>
                  <strong className="text-white">
                    {hardcore.peakDayLabel} ({hardcore.peakDayMinutes}m)
                  </strong>
                </div>
              </div>
            </div>

            <div className="grid grid-cols-12 sm:grid-cols-[repeat(28,minmax(0,1fr))] gap-1.5">
              {hardcore.heatmapDays.map((day) => {
                const colors = [
                  'bg-zinc-950 border-white/5',
                  'bg-emerald-950 border-emerald-800/40',
                  'bg-emerald-700/70 border-emerald-500/40',
                  'bg-emerald-500 border-emerald-400/50',
                  'bg-amber-400 border-amber-300',
                ];
                return (
                  <button
                    key={day.dateKey}
                    type="button"
                    onMouseEnter={() => setHoveredHeatDay(day)}
                    onClick={() => setHoveredHeatDay(day)}
                    title={`${day.label}: ${day.minutes}m (${day.plays} plays)`}
                    className={`h-4 rounded-[3px] border transition-transform hover:scale-125 cursor-pointer ${
                      colors[day.intensity]
                    }`}
                  />
                );
              })}
            </div>
          </div>

          {/* 4. 24h Circadian Clock + Day of Week + Peak Obsession / Zero-Skip */}
          <div className="grid grid-cols-1 lg:grid-cols-2 gap-4">
            <div className="p-6 rounded-2xl bg-zinc-900 border border-white/10 space-y-5">
              <div className="flex items-center justify-between gap-2">
                <div>
                  <h3 className="text-base font-bold text-white">Circadian Rhythm (24h)</h3>
                  <p className="text-xs text-zinc-400">
                    Peak Window: <strong className="text-white">{hardcore.peakWindowLabel}</strong> ·{' '}
                    Night Owl Share:{' '}
                    <strong className="text-amber-300 tabular-nums">{hardcore.nightOwlPct}%</strong>
                  </p>
                </div>
              </div>

              <div className="h-28 flex items-end gap-1 pt-2">
                {hardcore.hourlyMinutes.map((mins, hr) => {
                  const pct = Math.max(6, Math.round((mins / maxHourVal) * 100));
                  const isNight = hr < 5;
                  return (
                    <div
                      key={hr}
                      title={`${String(hr).padStart(2, '0')}:00 · ${mins}m (${hardcore.hourlyPlays[hr]} plays)`}
                      className="flex-1 flex flex-col items-center gap-1 h-full justify-end"
                    >
                      <div
                        className={`w-full rounded-t-sm transition-all ${
                          mins <= 0
                            ? 'bg-zinc-800/50'
                            : isNight
                            ? 'bg-amber-400'
                            : 'bg-emerald-400'
                        }`}
                        style={{ height: `${mins <= 0 ? 4 : pct}%` }}
                      />
                    </div>
                  );
                })}
              </div>
              <div className="flex justify-between text-[10px] font-mono text-zinc-500">
                <span>00h</span>
                <span>06h</span>
                <span>12h</span>
                <span>18h</span>
                <span>23h</span>
              </div>

              <div className="pt-2 border-t border-white/10 space-y-2">
                <p className="text-xs font-bold text-zinc-300">Day-of-Week Output</p>
                <div className="grid grid-cols-7 gap-2">
                  {hardcore.dayOfWeekMinutes.map((dow) => (
                    <div key={dow.label} className="space-y-1 text-center">
                      <div className="h-12 flex items-end justify-center">
                        <div
                          className="w-full max-w-[22px] rounded-t-md bg-white/80"
                          style={{
                            height: `${dow.minutes > 0 ? Math.max(12, Math.round((dow.minutes / maxDowVal) * 100)) : 6}%`,
                            opacity: dow.minutes > 0 ? 1 : 0.2,
                          }}
                        />
                      </div>
                      <p className="text-[10px] font-bold text-zinc-400">{dow.label}</p>
                    </div>
                  ))}
                </div>
              </div>
            </div>

            {/* Obsession Burst, Zero-Skip Club & Offline Split */}
            <div className="p-6 rounded-2xl bg-zinc-900 border border-white/10 space-y-4">
              <h3 className="text-base font-bold text-white">Focus &amp; Obsession Telemetry</h3>

              {hardcore.obsessionBurst ? (
                <div className="p-4 rounded-xl bg-zinc-950 border border-amber-400/25 flex items-center justify-between gap-3">
                  <div className="min-w-0">
                    <p className="text-[10px] font-black uppercase tracking-wider text-amber-400">
                      Peak 7-Day Obsession Burst
                    </p>
                    <p className="text-sm font-bold text-white truncate mt-0.5">
                      {hardcore.obsessionBurst.track.title}
                    </p>
                    <p className="text-xs text-zinc-400 truncate">
                      {hardcore.obsessionBurst.artistName}
                    </p>
                  </div>
                  <span className="px-3 py-1 rounded-full bg-amber-400/15 text-amber-300 text-xs font-black tabular-nums shrink-0">
                    {hardcore.obsessionBurst.playsInSevenDays}x / 7d
                  </span>
                </div>
              ) : (
                <div className="p-4 rounded-xl bg-zinc-950 border border-white/10 text-xs text-zinc-400">
                  Play tracks repeatedly across the week to surface your 7-day obsession burst.
                </div>
              )}

              <div className="space-y-2">
                <p className="text-xs font-bold text-zinc-300">Zero-Skip Club</p>
                {hardcore.zeroSkipClub.length > 0 ? (
                  <div className="grid grid-cols-1 sm:grid-cols-2 gap-2">
                    {hardcore.zeroSkipClub.slice(0, 4).map((row) => (
                      <button
                        key={row.trackId}
                        type="button"
                        onClick={() => setCurrentTrack(row.track)}
                        className="p-2.5 rounded-xl bg-zinc-950 hover:bg-zinc-800 border border-white/10 text-left flex items-center justify-between gap-2 cursor-pointer"
                      >
                        <div className="min-w-0">
                          <p className="text-xs font-bold text-white truncate">{row.track.title}</p>
                          <p className="text-[10px] text-zinc-400 truncate">{row.track.artist}</p>
                        </div>
                        <span className="text-[11px] font-bold text-emerald-400 tabular-nums shrink-0">
                          {row.plays}x · 0 skip
                        </span>
                      </button>
                    ))}
                  </div>
                ) : (
                  <p className="text-xs text-zinc-500">
                    Play songs 2+ times without skipping to unlock your Zero-Skip Club.
                  </p>
                )}
              </div>

              <div className="grid grid-cols-2 gap-3 pt-2 border-t border-white/10">
                <div className="p-3 rounded-xl bg-zinc-950 border border-white/10 space-y-1">
                  <p className="text-[11px] font-semibold text-zinc-400 flex items-center gap-1.5">
                    <HardDrive className="w-3.5 h-3.5 text-emerald-400" />
                    Offline vs Streamed
                  </p>
                  <p className="text-sm font-black text-white tabular-nums">
                    {hardcore.offlineStats.offlinePct}% Offline · {100 - hardcore.offlineStats.offlinePct}% Streamed
                  </p>
                </div>
                <div className="p-3 rounded-xl bg-zinc-950 border border-white/10 space-y-1">
                  <p className="text-[11px] font-semibold text-zinc-400">HHI Concentration</p>
                  <p className="text-sm font-black text-amber-300 tabular-nums">
                    {hardcore.hhiIndex} · {hardcore.concentrationLabel}
                  </p>
                </div>
              </div>
            </div>
          </div>

          {/* 5. Diversity, Conversion Funnel, Language Matrix & Queue Origin */}
          <div className="grid grid-cols-1 lg:grid-cols-3 gap-4">
            <div className="p-6 rounded-2xl bg-zinc-900 border border-white/10 space-y-4">
              <h3 className="text-sm font-bold text-white">Discovery &amp; Conversion Funnel</h3>
              <div className="grid grid-cols-2 gap-2.5">
                <div className="p-3 rounded-xl bg-zinc-950 border border-white/10">
                  <p className="text-[10px] text-zinc-400 uppercase font-semibold">Diversity Score</p>
                  <p className="text-xl font-black text-emerald-400 tabular-nums">
                    {hardcore.diversityScore}/100
                  </p>
                </div>
                <div className="p-3 rounded-xl bg-zinc-950 border border-white/10">
                  <p className="text-[10px] text-zinc-400 uppercase font-semibold">New vs Replay</p>
                  <p className="text-sm font-black text-white tabular-nums mt-1">
                    {hardcore.newDiscoveryPct}% New · {hardcore.replayPct}% Replay
                  </p>
                </div>
              </div>
              <div className="space-y-2 text-xs">
                <div className="flex items-center justify-between p-2.5 rounded-xl bg-zinc-950 border border-white/5">
                  <span className="text-zinc-300">Unique Played</span>
                  <strong className="text-white tabular-nums">
                    {hardcore.conversionFunnel.playedUnique}
                  </strong>
                </div>
                <div className="flex items-center justify-between p-2.5 rounded-xl bg-zinc-950 border border-white/5">
                  <span className="text-zinc-300">Converted to Liked</span>
                  <strong className="text-amber-300 tabular-nums">
                    {hardcore.conversionFunnel.likedCount}
                  </strong>
                </div>
                <div className="flex items-center justify-between p-2.5 rounded-xl bg-zinc-950 border border-white/5">
                  <span className="text-zinc-300">Added to Playlists</span>
                  <strong className="text-emerald-400 tabular-nums">
                    {hardcore.conversionFunnel.playlistedCount}
                  </strong>
                </div>
              </div>
            </div>

            <div className="p-6 rounded-2xl bg-zinc-900 border border-white/10 space-y-3">
              <h3 className="text-sm font-bold text-white">Language Cohort Matrix</h3>
              {hardcore.languageMatrix.length > 0 ? (
                <div className="space-y-2.5">
                  {hardcore.languageMatrix.map((lang) => (
                    <div key={lang.label} className="space-y-1">
                      <div className="flex items-center justify-between text-xs">
                        <span className="font-semibold text-white">{lang.label}</span>
                        <span className="text-zinc-400 tabular-nums">
                          {lang.plays}x · {lang.percent}%
                        </span>
                      </div>
                      <div className="w-full h-2 rounded-full bg-zinc-950 overflow-hidden">
                        <div
                          className="h-full rounded-full bg-emerald-400"
                          style={{ width: `${lang.percent}%` }}
                        />
                      </div>
                    </div>
                  ))}
                </div>
              ) : (
                <p className="text-xs text-zinc-500">Language breakdown populates as you stream tracks.</p>
              )}
            </div>

            <div className="p-6 rounded-2xl bg-zinc-900 border border-white/10 space-y-3">
              <h3 className="text-sm font-bold text-white">Queue Origin Breakdown</h3>
              {hardcore.originBreakdown.length > 0 ? (
                <div className="space-y-2.5">
                  {hardcore.originBreakdown.slice(0, 6).map((orig) => (
                    <div key={orig.source} className="space-y-1">
                      <div className="flex items-center justify-between text-xs">
                        <span className="font-semibold text-white">{orig.label}</span>
                        <span className="text-zinc-400 tabular-nums">
                          {orig.plays}x · {orig.percent}%
                        </span>
                      </div>
                      <div className="w-full h-2 rounded-full bg-zinc-950 overflow-hidden">
                        <div
                          className="h-full rounded-full bg-amber-400"
                          style={{ width: `${orig.percent}%` }}
                        />
                      </div>
                    </div>
                  ))}
                </div>
              ) : (
                <p className="text-xs text-zinc-500">Origins appear once you start queueing sessions.</p>
              )}
            </div>
          </div>

          {/* 6. Deep Leaderboards (Top 50 Songs + Top 25 Artists) */}
          <div className="space-y-4 pt-2">
            <div className="flex flex-wrap items-center justify-between gap-3">
              <h2 className="text-xl font-black text-white">Deep Leaderboards</h2>
              <div className="inline-flex p-1 rounded-2xl bg-zinc-900 border border-white/10">
                <button
                  type="button"
                  onClick={() => setLeaderSort('minutes')}
                  className={`px-3.5 py-1.5 rounded-xl text-xs font-bold cursor-pointer ${
                    leaderSort === 'minutes' ? 'bg-amber-400 text-zinc-950' : 'text-zinc-400 hover:text-white'
                  }`}
                >
                  By Minutes
                </button>
                <button
                  type="button"
                  onClick={() => setLeaderSort('plays')}
                  className={`px-3.5 py-1.5 rounded-xl text-xs font-bold cursor-pointer ${
                    leaderSort === 'plays' ? 'bg-amber-400 text-zinc-950' : 'text-zinc-400 hover:text-white'
                  }`}
                >
                  By Plays
                </button>
              </div>
            </div>

            <div className="grid grid-cols-1 lg:grid-cols-2 gap-6">
              {/* Top 50 Songs */}
              <div className="p-5 rounded-2xl bg-zinc-900 border border-white/10 space-y-3">
                <div className="flex items-center justify-between">
                  <div className="flex items-center gap-2 text-white font-bold text-base">
                    <TrendingUp className="w-4 h-4 text-amber-400" />
                    <h3>Top Songs ({hardcore.topSongsByMinutes.length})</h3>
                  </div>
                  {hardcore.topSongsByMinutes.length > 10 && (
                    <button
                      type="button"
                      onClick={() => setSongsExpanded((v) => !v)}
                      className="text-xs font-semibold text-amber-300 hover:underline cursor-pointer"
                    >
                      {songsExpanded ? 'Show Top 10' : `Show All ${Math.min(50, hardcore.topSongsByMinutes.length)}`}
                    </button>
                  )}
                </div>

                <div className="space-y-1.5 max-h-[520px] overflow-y-auto pr-1">
                  {displayedSongs.map((row, idx) => {
                    const metric = leaderSort === 'minutes' ? row.minutes : row.plays;
                    const barPct = Math.max(8, Math.round((metric / maxSongStat) * 100));
                    return (
                      <div
                        key={`${row.trackId}-${idx}`}
                        onClick={() => setCurrentTrack(row.track)}
                        className="p-2.5 rounded-xl bg-zinc-950/90 hover:bg-zinc-800/80 border border-white/5 space-y-1.5 cursor-pointer group"
                      >
                        <div className="flex items-center justify-between gap-2">
                          <div className="flex items-center gap-2.5 min-w-0">
                            <span className="text-xs font-black text-zinc-500 w-6 text-center tabular-nums">
                              #{idx + 1}
                            </span>
                            {row.track.albumArt ? (
                              <img
                                src={row.track.albumArt}
                                alt={row.track.title}
                                className="w-9 h-9 rounded-lg object-cover shrink-0"
                              />
                            ) : (
                              <div className="w-9 h-9 rounded-lg bg-zinc-800 shrink-0" />
                            )}
                            <div className="min-w-0">
                              <p className="text-xs font-bold text-white truncate group-hover:text-amber-300">
                                {row.track.title}
                              </p>
                              <p className="text-[11px] text-zinc-400 truncate">{row.track.artist}</p>
                            </div>
                          </div>
                          <div className="flex items-center gap-2 text-xs font-bold tabular-nums shrink-0">
                            <span className="text-emerald-400">{row.minutes}m</span>
                            <span className="text-zinc-400">{row.plays}x</span>
                            <Play className="w-3.5 h-3.5 text-zinc-500 group-hover:text-white fill-current" />
                          </div>
                        </div>
                        <div className="w-full h-1 rounded-full bg-zinc-900 overflow-hidden">
                          <div
                            className="h-full rounded-full bg-amber-400/80"
                            style={{ width: `${barPct}%` }}
                          />
                        </div>
                      </div>
                    );
                  })}
                  {displayedSongs.length === 0 && (
                    <p className="text-xs text-zinc-500 py-8 text-center">
                      No streams recorded in this window yet.
                    </p>
                  )}
                </div>
              </div>

              {/* Top 25 Artists */}
              <div className="p-5 rounded-2xl bg-zinc-900 border border-white/10 space-y-3">
                <div className="flex items-center justify-between">
                  <div className="flex items-center gap-2 text-white font-bold text-base">
                    <Disc className="w-4 h-4 text-emerald-400" />
                    <h3>Top Artists ({hardcore.topArtistsByMinutes.length})</h3>
                  </div>
                  {hardcore.topArtistsByMinutes.length > 8 && (
                    <button
                      type="button"
                      onClick={() => setArtistsExpanded((v) => !v)}
                      className="text-xs font-semibold text-emerald-400 hover:underline cursor-pointer"
                    >
                      {artistsExpanded ? 'Show Top 8' : `Show All ${Math.min(25, hardcore.topArtistsByMinutes.length)}`}
                    </button>
                  )}
                </div>

                <div className="space-y-1.5 max-h-[520px] overflow-y-auto pr-1">
                  {displayedArtists.map((artist, idx) => {
                    const metric = leaderSort === 'minutes' ? artist.minutes : artist.plays;
                    const barPct = Math.max(8, Math.round((metric / maxArtistStat) * 100));
                    return (
                      <button
                        key={`${artist.name}-${idx}`}
                        type="button"
                        onClick={() => setDossierArtist(artist.name)}
                        className="w-full p-2.5 rounded-xl bg-zinc-950/90 hover:bg-zinc-800/80 border border-white/5 text-left space-y-1.5 cursor-pointer group"
                      >
                        <div className="flex items-center justify-between gap-2">
                          <div className="flex items-center gap-2.5 min-w-0">
                            <span className="text-xs font-black text-zinc-500 w-6 text-center tabular-nums">
                              #{idx + 1}
                            </span>
                            {artist.thumbnail ? (
                              <img
                                src={artist.thumbnail}
                                alt={artist.name}
                                className="w-9 h-9 rounded-full object-cover shrink-0"
                              />
                            ) : (
                              <div className="w-9 h-9 rounded-full bg-zinc-800 flex items-center justify-center text-xs font-bold text-white shrink-0">
                                {artist.name.charAt(0)}
                              </div>
                            )}
                            <div className="min-w-0">
                              <p className="text-xs font-bold text-white truncate group-hover:text-emerald-300">
                                {artist.name}
                              </p>
                              <p className="text-[11px] text-zinc-400 tabular-nums">
                                {artist.sharePercent}% share · Click for Artist Dossier
                              </p>
                            </div>
                          </div>
                          <div className="flex items-center gap-2 text-xs font-bold tabular-nums shrink-0">
                            <span className="text-amber-300">{artist.minutes}m</span>
                            <span className="text-zinc-400">{artist.plays}x</span>
                            <ArrowRight className="w-3.5 h-3.5 text-zinc-500 group-hover:text-white" />
                          </div>
                        </div>
                        <div className="w-full h-1 rounded-full bg-zinc-900 overflow-hidden">
                          <div
                            className="h-full rounded-full bg-emerald-400/85"
                            style={{ width: `${barPct}%` }}
                          />
                        </div>
                      </button>
                    );
                  })}
                  {displayedArtists.length === 0 && (
                    <p className="text-xs text-zinc-500 py-8 text-center">
                      No artist stats recorded in this window yet.
                    </p>
                  )}
                </div>
              </div>
            </div>
          </div>
        </div>
      )}

      {/* TAB 2: MUSICAL MASTERY & BADGES SHOWCASE */}
      {activeTab === 'mastery' && (
        <div className="space-y-6">
          <div className="relative overflow-hidden rounded-3xl p-6 sm:p-8 border border-amber-400/20 bg-zinc-900 shadow-2xl">
            <div className="flex flex-col sm:flex-row sm:items-center justify-between gap-6">
              <div className="flex items-center gap-4">
                <div className="w-16 h-16 sm:w-20 sm:h-20 rounded-2xl bg-amber-400/15 border border-amber-400/30 flex items-center justify-center text-4xl sm:text-5xl shrink-0">
                  {tier.badge}
                </div>
                <div>
                  <div className="flex items-center gap-2">
                    <span className="text-[10px] font-black uppercase tracking-widest px-2.5 py-0.5 rounded-full bg-amber-400/20 text-amber-300 border border-amber-400/30">
                      Tier Progress
                    </span>
                    <span className="text-xs text-zinc-400 font-mono tabular-nums">
                      {tier.unlockedCount} / {tier.totalCount} Unlocked
                    </span>
                  </div>
                  <h2 className="text-2xl sm:text-3xl font-black text-white mt-1">{tier.name}</h2>
                  <p className="text-xs text-zinc-300 max-w-xl mt-1 leading-relaxed">
                    Audiophile milestones celebrating deep discovery, long sessions, nocturnal listening, and catalog devotion.
                  </p>
                </div>
              </div>

              <div className="sm:text-right shrink-0 bg-zinc-950 p-4 rounded-2xl border border-white/10 min-w-[180px]">
                <div className="text-xs text-zinc-400 font-semibold">Tier Completion</div>
                <div className="text-3xl font-black text-amber-300 font-mono tabular-nums">
                  {Math.round((tier.unlockedCount / tier.totalCount) * 100)}%
                </div>
                <div className="w-full h-2 rounded-full bg-white/10 mt-2 overflow-hidden">
                  <div
                    className="h-full rounded-full bg-amber-400 transition-all duration-500"
                    style={{ width: `${(tier.unlockedCount / tier.totalCount) * 100}%` }}
                  />
                </div>
              </div>
            </div>
          </div>

          <div className="flex flex-col sm:flex-row sm:items-center justify-between gap-4">
            <div>
              <div className="flex items-center gap-2 text-white font-bold text-xl">
                <Award className="w-5 h-5 text-amber-400" />
                <h3>All Milestones &amp; Badges</h3>
              </div>
              <p className="text-xs text-zinc-400 mt-0.5">
                Every trophy tracks your genuine streaming milestones across your music journey.
              </p>
            </div>

            <div className="flex items-center gap-2 p-1 rounded-2xl bg-zinc-900 border border-white/10 self-start sm:self-auto">
              <button
                onClick={() => setBadgeFilter('all')}
                className={`px-3 py-1.5 rounded-xl text-xs font-bold transition-all cursor-pointer ${
                  badgeFilter === 'all' ? 'bg-amber-400 text-zinc-950 shadow-md' : 'text-zinc-400 hover:text-white'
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
                  badgeFilter === 'locked' ? 'bg-zinc-700 text-white shadow-md' : 'text-zinc-400 hover:text-white'
                }`}
              >
                Locked ({tier.totalCount - tier.unlockedCount})
              </button>
            </div>
          </div>

          <div className="grid grid-cols-1 sm:grid-cols-2 lg:grid-cols-4 gap-4">
            {filteredAchievements.map((item) => (
              <div
                key={item.id}
                className={`relative overflow-hidden p-5 rounded-2xl border transition-all duration-200 flex flex-col justify-between gap-4 ${
                  item.isUnlocked
                    ? 'bg-zinc-900 border-amber-400/25 shadow-xl'
                    : 'bg-zinc-950 border-white/5 opacity-60'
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
                    <p className="text-[11px] font-semibold text-amber-300">{item.subtitle}</p>
                  </div>
                  <p className="text-[11px] text-zinc-400 leading-relaxed">{item.description}</p>
                </div>

                <div className="space-y-1 pt-2 border-t border-white/5">
                  <div className="flex items-center justify-between text-[10px] font-mono text-zinc-400 tabular-nums">
                    <span>{item.isUnlocked ? 'Completed' : 'Progress'}</span>
                    <span>
                      {item.progress} / {item.maxProgress}
                    </span>
                  </div>
                  <div className="w-full h-1.5 rounded-full bg-white/10 overflow-hidden">
                    <div
                      className="h-full rounded-full transition-all duration-500"
                      style={{
                        width: `${(item.progress / item.maxProgress) * 100}%`,
                        backgroundColor: item.isUnlocked ? item.accentColor : '#71717a',
                      }}
                    />
                  </div>
                </div>
              </div>
            ))}
          </div>
        </div>
      )}

      {/* Portaled Shareable Sonic Card Modal */}
      {isShareModalOpen &&
        typeof document !== 'undefined' &&
        createPortal(
          <AnimatePresence>
            <div className="fixed inset-0 z-[9999] flex items-center justify-center p-4 select-none">
              <div
                onClick={() => setIsShareModalOpen(false)}
                className="absolute inset-0 bg-black/80 backdrop-blur-md"
              />
              <div className="relative w-full max-w-lg rounded-3xl p-6 sm:p-8 border border-white/15 shadow-2xl z-10 space-y-6 bg-zinc-900">
                <div className="flex items-center justify-between pb-3 border-b border-white/10">
                  <div className="flex items-center gap-2">
                    <Sparkles className="w-4 h-4 text-amber-400" />
                    <h3 className="text-sm font-bold text-white">Shareable Sonic Card</h3>
                  </div>
                  <button
                    type="button"
                    onClick={() => setIsShareModalOpen(false)}
                    className="p-1 rounded-lg text-zinc-400 hover:text-white cursor-pointer"
                  >
                    <X className="w-4 h-4" />
                  </button>
                </div>

                <div className="p-6 rounded-2xl border border-amber-400/20 bg-zinc-950 text-left space-y-4">
                  <div className="flex items-center justify-between">
                    <div className="flex items-center gap-2">
                      <span className="text-2xl">{persona.badgeEmoji}</span>
                      <span className="text-xs font-black uppercase tracking-widest text-amber-300">
                        MELØ · {timeframe.toUpperCase()}
                      </span>
                    </div>
                    <span className="text-xs font-bold px-2.5 py-0.5 rounded-full bg-white/10 text-white border border-white/15">
                      {tier.name}
                    </span>
                  </div>
                  <div>
                    <h4 className="text-2xl font-black text-white">{persona.name}</h4>
                    <p className="text-xs text-amber-200/90 italic mt-0.5">&ldquo;{persona.tagline}&rdquo;</p>
                  </div>
                  <p className="text-xs text-zinc-300 leading-relaxed">{persona.description}</p>
                  <div className="flex items-center justify-between text-[10px] font-mono text-zinc-400 pt-2 border-t border-white/10">
                    <span>Listener: {displayHandle}</span>
                    <span>
                      {hardcore.totalHours}h · {hardcore.totalStreams} streams
                    </span>
                  </div>
                </div>

                <div className="flex items-center gap-3">
                  <button
                    type="button"
                    onClick={handleCopyCard}
                    className="flex-1 flex items-center justify-center gap-2 py-3 rounded-xl bg-amber-400 text-zinc-950 font-bold text-xs hover:brightness-110 cursor-pointer"
                  >
                    {hasCopied ? <Check className="w-4 h-4" /> : <Copy className="w-4 h-4" />}
                    <span>{hasCopied ? 'Copied!' : 'Copy Sonic Card'}</span>
                  </button>
                  <button
                    type="button"
                    onClick={() => setIsShareModalOpen(false)}
                    className="px-5 py-3 rounded-xl bg-white/10 hover:bg-white/20 text-white font-bold text-xs cursor-pointer"
                  >
                    Done
                  </button>
                </div>
              </div>
            </div>
          </AnimatePresence>,
          document.body
        )}

      <ArtistDossierModal
        isOpen={Boolean(dossierArtist)}
        onClose={() => setDossierArtist(null)}
        dossier={activeDossier}
        onPlayTrack={(track) => setCurrentTrack(track)}
        onOpenArtistPage={(name) => router.push('/artist/' + encodeURIComponent(name))}
      />

      <WrappedModal
        isOpen={isWrappedOpen}
        onClose={() => setIsWrappedOpen(false)}
        stats={wrappedStats}
        userName={cleanUserName}
        initialEditionKey={selectedWrappedKey}
      />
    </motion.div>
  );
}
