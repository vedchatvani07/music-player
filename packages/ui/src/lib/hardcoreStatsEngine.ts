import { getTrackId, type Track } from '../store/usePlayerStore';
import { isPrivateSessionActive } from './privateSession';
import { classifyRadioCohort, type RadioCohort } from './recEngine/radioCohort';
import { isTauriEnvironment, sqliteGetSetting, sqliteSetSetting } from './sqliteBridge';
import { capitalizeLanguageLabel } from './wrappedEngine';

export type StatsTimeframe = '7d' | '30d' | '90d' | 'ytd' | 'all';
export type PlayOriginSource =
  | 'home'
  | 'search'
  | 'playlist'
  | 'radio'
  | 'wavelength'
  | 'library'
  | 'other';

export interface PlayTelemetryEvent {
  id: string;
  trackId: string;
  title: string;
  artist: string;
  album?: string;
  albumArt?: string;
  provider?: string;
  durationSec: number;
  playedMs: number;
  trackDurationMs: number;
  wasSkipped: boolean;
  playSource: PlayOriginSource;
  isOffline: boolean;
  playedAtMs: number;
}

export const PLAY_TELEMETRY_STORAGE_KEY = 'melo_play_telemetry_v1';
const MAX_TELEMETRY_EVENTS = 4000;

let _lastSqliteFlushMs = 0;

export function inferPlayOriginSource(queueSource?: { type?: string; name?: string } | null): PlayOriginSource {
  const t = (queueSource?.type || '').toLowerCase();
  const n = (queueSource?.name || '').toLowerCase();
  if (t === 'radio' || n.includes('radio')) return 'radio';
  if (t === 'wavelength' || n.includes('wavelength')) return 'wavelength';
  if (n.includes('search')) return 'search';
  if (
    n.includes('fresh finds') ||
    n.includes('top picks') ||
    n.includes('daily mix') ||
    n.includes('similar') ||
    n.includes('mood mix') ||
    n.includes('rediscover') ||
    n.includes('heavy rotation') ||
    n.includes('new release') ||
    n.includes('recently played')
  ) {
    return 'home';
  }
  if (n.includes('liked') || n.includes('download') || n.includes('local') || n.includes('library')) {
    return 'library';
  }
  if (t === 'custom' || n.includes('playlist')) return 'playlist';
  return 'other';
}

export function readSyncPlayTelemetry(): PlayTelemetryEvent[] {
  if (typeof window === 'undefined' || !window.localStorage) return [];
  try {
    const raw = window.localStorage.getItem(PLAY_TELEMETRY_STORAGE_KEY);
    const parsed = raw ? JSON.parse(raw) : [];
    return Array.isArray(parsed) ? parsed : [];
  } catch {
    return [];
  }
}

export async function loadPlayTelemetryWithFallback(): Promise<PlayTelemetryEvent[]> {
  let local = readSyncPlayTelemetry();
  if (local.length === 0 && isTauriEnvironment()) {
    try {
      const raw = await sqliteGetSetting(PLAY_TELEMETRY_STORAGE_KEY);
      if (raw) {
        const parsed = JSON.parse(raw);
        if (Array.isArray(parsed)) {
          local = parsed;
          if (typeof window !== 'undefined' && window.localStorage) {
            window.localStorage.setItem(PLAY_TELEMETRY_STORAGE_KEY, raw);
          }
        }
      }
    } catch {}
  }
  return local;
}

export function recordLocalPlayTelemetry(
  event: Omit<PlayTelemetryEvent, 'id' | 'playedAtMs'> & { playedAtMs?: number }
): void {
  if (isPrivateSessionActive()) return;
  if (!event.trackId || !event.title) return;

  const playedAtMs = event.playedAtMs ?? Date.now();
  const entry: PlayTelemetryEvent = {
    ...event,
    id: `${playedAtMs}_${event.trackId}_${Math.random().toString(36).slice(2, 6)}`,
    playedAtMs,
    playedMs: Math.max(0, Math.round(event.playedMs || 0)),
    trackDurationMs: Math.max(0, Math.round(event.trackDurationMs || 0)),
  };

  if (typeof window !== 'undefined' && window.localStorage) {
    try {
      const current = readSyncPlayTelemetry();
      const next = [entry, ...current].slice(0, MAX_TELEMETRY_EVENTS);
      const serialized = JSON.stringify(next);
      window.localStorage.setItem(PLAY_TELEMETRY_STORAGE_KEY, serialized);

      if (isTauriEnvironment() && Date.now() - _lastSqliteFlushMs > 5000) {
        _lastSqliteFlushMs = Date.now();
        sqliteSetSetting(PLAY_TELEMETRY_STORAGE_KEY, serialized).catch(() => {});
      }
    } catch {}
  }
}

export interface HeatmapDay {
  dateKey: string;
  label: string;
  minutes: number;
  plays: number;
  intensity: 0 | 1 | 2 | 3 | 4;
}

export interface HardcoreSongRow {
  trackId: string;
  track: Track;
  plays: number;
  minutes: number;
  seconds: number;
  skips: number;
  completions: number;
}

export interface HardcoreArtistRow {
  name: string;
  plays: number;
  minutes: number;
  seconds: number;
  skips: number;
  completions: number;
  completionRatePct: number;
  skipRatePct: number;
  thumbnail: string;
  sharePercent: number;
}

export interface ArtistDossierStats {
  name: string;
  thumbnail: string;
  totalMinutes: number;
  totalPlays: number;
  completionRatePct: number | null;
  skipRatePct: number | null;
  firstHeardAtMs: number | null;
  lastHeardAtMs: number | null;
  topTracks: HardcoreSongRow[];
}

export interface HardcoreStatsReport {
  timeframe: StatsTimeframe;
  totalMinutes: number;
  totalHours: string;
  totalStreams: number;
  uniqueTracks: number;
  uniqueArtists: number;
  avgDailyMinutes: number;
  avgSongDurationSec: number;
  completionRatePct: number | null;
  skipRatePct: number | null;
  avgTimeToSkipSec: number | null;
  completedCount: number;
  earlySkipCount: number;
  telemetryEventCount: number;
  currentStreakDays: number;
  longestStreakDays: number;
  activeDaysCount: number;
  peakDayLabel: string;
  peakDayMinutes: number;
  heatmapDays: HeatmapDay[];
  hourlyMinutes: number[];
  hourlyPlays: number[];
  nightOwlPct: number;
  dayOfWeekMinutes: Array<{ label: string; minutes: number; plays: number }>;
  peakWindowLabel: 'Late Night' | 'Morning' | 'Afternoon' | 'Evening';
  zeroSkipClub: HardcoreSongRow[];
  obsessionBurst: {
    track: Track;
    playsInSevenDays: number;
    artistName: string;
  } | null;
  hhiIndex: number;
  concentrationLabel: 'Hyper-Focused' | 'Balanced' | 'Explorer';
  diversityScore: number;
  newDiscoveryPct: number;
  replayPct: number;
  conversionFunnel: {
    playedUnique: number;
    likedCount: number;
    playlistedCount: number;
  };
  languageMatrix: Array<{ label: string; plays: number; percent: number }>;
  offlineStats: {
    offlinePlays: number;
    streamedPlays: number;
    offlinePct: number;
  };
  originBreakdown: Array<{ source: PlayOriginSource; label: string; plays: number; percent: number }>;
  topSongsByMinutes: HardcoreSongRow[];
  topSongsByPlays: HardcoreSongRow[];
  topArtistsByMinutes: HardcoreArtistRow[];
  topArtistsByPlays: HardcoreArtistRow[];
}

const COHORT_DISPLAY: Partial<Record<RadioCohort, string>> = {
  hindi_bollywood: 'Hindi',
  punjabi: 'Punjabi',
  english_western: 'English',
  regional_indian: 'Regional Indian',
  kpop: 'K-Pop',
  latin: 'Latin',
  instrumental: 'Instrumental',
};

const ORIGIN_LABELS: Record<PlayOriginSource, string> = {
  home: 'Home Shelves',
  search: 'Search',
  playlist: 'Playlists',
  radio: 'Radio Mix',
  wavelength: 'Wavelength',
  library: 'Library',
  other: 'Direct / Other',
};

function getTimeframeStartMs(timeframe: StatsTimeframe, nowMs: number): number {
  const ONE_DAY = 86_400_000;
  if (timeframe === '7d') return nowMs - 7 * ONE_DAY;
  if (timeframe === '30d') return nowMs - 30 * ONE_DAY;
  if (timeframe === '90d') return nowMs - 90 * ONE_DAY;
  if (timeframe === 'ytd') {
    const d = new Date(nowMs);
    return new Date(d.getFullYear(), 0, 1, 0, 0, 0, 0).getTime();
  }
  return 0;
}

function localDayKey(ms: number): string {
  const d = new Date(ms);
  const y = d.getFullYear();
  const m = String(d.getMonth() + 1).padStart(2, '0');
  const day = String(d.getDate()).padStart(2, '0');
  return `${y}-${m}-${day}`;
}

function normalizeSyntheticFromHistory(historyTracks: Track[]): PlayTelemetryEvent[] {
  const out: PlayTelemetryEvent[] = [];
  for (const tr of historyTracks) {
    const tid = getTrackId(tr) || `${tr.title}::${tr.artist}`;
    const plays = Math.max(1, Number((tr as any).playCount) || 1);
    const durSec = tr.duration && tr.duration > 10 ? Math.round(tr.duration) : 185;
    const baseTs = Number((tr as any).playedAt || (tr as any).played_at || (tr as any).timestamp || 0);
    if (baseTs <= 0) continue;
    for (let i = 0; i < Math.min(plays, 25); i += 1) {
      out.push({
        id: `hist_${tid}_${baseTs}_${i}`,
        trackId: tid,
        title: tr.title || 'Track',
        artist: tr.artist || 'Unknown Artist',
        album: tr.album,
        albumArt: tr.albumArt,
        provider: tr.provider,
        durationSec: durSec,
        // Legacy baseline: playedMs = 0 signals unknown completion/skip telemetry
        playedMs: 0,
        trackDurationMs: durSec * 1000,
        wasSkipped: false,
        playSource: 'other',
        isOffline: Boolean((tr as any).isOffline || (tr as any).isLocalFlac),
        playedAtMs: baseTs - i * 3_600_000,
      });
    }
  }
  return out;
}

export function mergeTelemetryAndHistory(
  telemetryEvents: PlayTelemetryEvent[],
  historyTracks: Track[]
): PlayTelemetryEvent[] {
  const seenIds = new Set<string>();
  const combined: PlayTelemetryEvent[] = [];

  for (const ev of telemetryEvents) {
    if (!ev || !ev.trackId) continue;
    const dedupeKey = `${ev.trackId}::${Math.floor(ev.playedAtMs / 10000)}`;
    if (!seenIds.has(dedupeKey)) {
      seenIds.add(dedupeKey);
      combined.push(ev);
    }
  }

  for (const legacy of normalizeSyntheticFromHistory(historyTracks)) {
    const dedupeKey = `${legacy.trackId}::${Math.floor(legacy.playedAtMs / 60000)}`;
    // Only backfill legacy row if no telemetry recorded close in time
    const hasRecentTel = combined.some(
      (c) =>
        c.trackId.toLowerCase() === legacy.trackId.toLowerCase() &&
        Math.abs(c.playedAtMs - legacy.playedAtMs) < 120_000
    );
    if (!hasRecentTel && !seenIds.has(dedupeKey)) {
      seenIds.add(dedupeKey);
      combined.push(legacy);
    }
  }

  return combined.sort((a, b) => b.playedAtMs - a.playedAtMs);
}

export function computeHardcoreStats(params: {
  telemetryEvents: PlayTelemetryEvent[];
  historyTracks: Track[];
  favorites?: Track[];
  playlists?: Array<{ tracks?: Track[] }>;
  timeframe: StatsTimeframe;
  nowMs?: number;
}): HardcoreStatsReport {
  const nowMs = params.nowMs ?? Date.now();
  const startMs = getTimeframeStartMs(params.timeframe, nowMs);
  const allEvents = mergeTelemetryAndHistory(params.telemetryEvents, params.historyTracks);
  const scoped = startMs > 0 ? allEvents.filter((e) => e.playedAtMs >= startMs) : allEvents;

  const songMap = new Map<string, HardcoreSongRow>();
  const artistMap = new Map<
    string,
    {
      name: string;
      plays: number;
      seconds: number;
      skips: number;
      completions: number;
      telSamples: number;
      thumbnail: string;
    }
  >();

  const dayMap = new Map<string, { minutes: number; plays: number }>();
  const hourlyMinutes = new Array<number>(24).fill(0);
  const hourlyPlays = new Array<number>(24).fill(0);
  const dowArr = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'].map((label) => ({
    label,
    minutes: 0,
    plays: 0,
  }));

  const originCounts = new Map<PlayOriginSource, number>();
  const langCounts = new Map<string, number>();

  let totalSec = 0;
  let totalStreams = 0;
  let songDurSum = 0;
  let songDurCount = 0;
  let telemetryEventCount = 0;
  let completedCount = 0;
  let earlySkipCount = 0;
  let skipTimeSumSec = 0;
  let offlinePlays = 0;
  let streamedPlays = 0;

  const timestampsByTrack = new Map<string, { track: Track; timestamps: number[]; artist: string }>();
  const seenBeforeStart = new Set<string>();
  if (startMs > 0) {
    for (const ev of allEvents) {
      if (ev.playedAtMs < startMs) seenBeforeStart.add(ev.trackId.toLowerCase());
    }
  }
  const trackFirstPlayMap = new Map<string, number>();
  let discoveryPlays = 0;
  let replayPlays = 0;

  const chronological = [...scoped].sort((a, b) => a.playedAtMs - b.playedAtMs);

  for (const ev of chronological) {
    const tid = ev.trackId.toLowerCase();
    const listenSec =
      ev.playedMs > 0
        ? Math.max(1, Math.min(ev.durationSec || 600, Math.round(ev.playedMs / 1000)))
        : Math.max(30, ev.durationSec || 185);
    totalSec += listenSec;
    totalStreams += 1;

    if (ev.durationSec > 10) {
      songDurSum += ev.durationSec;
      songDurCount += 1;
    }

    const hasTelemetry = ev.playedMs > 0;
    const isCompleted =
      hasTelemetry &&
      !ev.wasSkipped &&
      (ev.trackDurationMs > 0 ? ev.playedMs >= ev.trackDurationMs * 0.8 : listenSec >= 60);
    const isEarlySkip =
      hasTelemetry &&
      ev.wasSkipped &&
      listenSec < 25;

    if (hasTelemetry) {
      telemetryEventCount += 1;
      if (isCompleted) completedCount += 1;
      if (isEarlySkip) {
        earlySkipCount += 1;
        skipTimeSumSec += listenSec;
      }
    }

    if (ev.isOffline) offlinePlays += 1;
    else streamedPlays += 1;

    originCounts.set(ev.playSource, (originCounts.get(ev.playSource) || 0) + 1);

    const syntheticTrack: Track = {
      id: ev.trackId,
      providerTrackId: ev.trackId,
      title: ev.title,
      artist: ev.artist,
      album: ev.album,
      albumArt: ev.albumArt,
      duration: ev.durationSec,
      provider: (ev.provider as any) || 'youtube',
    };

    const cohort = classifyRadioCohort(syntheticTrack);
    const lang = COHORT_DISPLAY[cohort] || 'English';
    langCounts.set(capitalizeLanguageLabel(lang), (langCounts.get(capitalizeLanguageLabel(lang)) || 0) + 1);

    // Track discovery vs replay
    const alreadyHeard = seenBeforeStart.has(tid) || trackFirstPlayMap.has(tid);
    if (alreadyHeard) replayPlays += 1;
    else {
      discoveryPlays += 1;
      trackFirstPlayMap.set(tid, ev.playedAtMs);
    }

    // Song leaderboard aggregation
    const prevSong = songMap.get(tid);
    if (!prevSong) {
      songMap.set(tid, {
        trackId: ev.trackId,
        track: syntheticTrack,
        plays: 1,
        seconds: listenSec,
        minutes: Math.max(1, Math.round(listenSec / 60)),
        skips: isEarlySkip ? 1 : 0,
        completions: isCompleted ? 1 : 0,
      });
    } else {
      prevSong.plays += 1;
      prevSong.seconds += listenSec;
      prevSong.minutes = Math.max(1, Math.round(prevSong.seconds / 60));
      if (isEarlySkip) prevSong.skips += 1;
      if (isCompleted) prevSong.completions += 1;
      if (!prevSong.track.albumArt && ev.albumArt) {
        prevSong.track = { ...prevSong.track, albumArt: ev.albumArt };
      }
    }

    // Artist leaderboard aggregation
    const primaryArtist = (ev.artist || 'Unknown Artist').split(/[,/&]/)[0]?.trim() || 'Unknown Artist';
    const artKey = primaryArtist.toLowerCase();
    const prevArt = artistMap.get(artKey) || {
      name: primaryArtist,
      plays: 0,
      seconds: 0,
      skips: 0,
      completions: 0,
      telSamples: 0,
      thumbnail: ev.albumArt || '',
    };
    prevArt.plays += 1;
    prevArt.seconds += listenSec;
    if (hasTelemetry) {
      prevArt.telSamples += 1;
      if (isCompleted) prevArt.completions += 1;
      if (isEarlySkip) prevArt.skips += 1;
    }
    if (!prevArt.thumbnail && ev.albumArt) prevArt.thumbnail = ev.albumArt;
    artistMap.set(artKey, prevArt);

    // Day heatmap + Circadian + DOW
    const d = new Date(ev.playedAtMs);
    const dk = localDayKey(ev.playedAtMs);
    const dayEntry = dayMap.get(dk) || { minutes: 0, plays: 0 };
    dayEntry.minutes += listenSec / 60;
    dayEntry.plays += 1;
    dayMap.set(dk, dayEntry);

    const h = d.getHours();
    hourlyMinutes[h] += listenSec / 60;
    hourlyPlays[h] += 1;

    const jsDow = d.getDay(); // 0=Sun..6=Sat -> Mon=0..Sun=6
    const dowIdx = jsDow === 0 ? 6 : jsDow - 1;
    dowArr[dowIdx].minutes += listenSec / 60;
    dowArr[dowIdx].plays += 1;

    // 7-day burst tracking
    const tsBucket = timestampsByTrack.get(tid) || {
      track: syntheticTrack,
      timestamps: [],
      artist: primaryArtist,
    };
    tsBucket.timestamps.push(ev.playedAtMs);
    timestampsByTrack.set(tid, tsBucket);
  }

  // 84-day Heatmap Matrix (trailing 12 weeks from nowMs)
  const heatmapDays: HeatmapDay[] = [];
  const rawHeatmapMins: number[] = [];
  for (let i = 83; i >= 0; i -= 1) {
    const dayMs = nowMs - i * 86_400_000;
    const dk = localDayKey(dayMs);
    const statsForDay = dayMap.get(dk);
    const mins = statsForDay ? Math.round(statsForDay.minutes) : 0;
    rawHeatmapMins.push(mins);
    const d = new Date(dayMs);
    heatmapDays.push({
      dateKey: dk,
      label: d.toLocaleDateString(undefined, { month: 'short', day: 'numeric' }),
      minutes: mins,
      plays: statsForDay?.plays || 0,
      intensity: 0,
    });
  }
  const maxHeatMin = Math.max(1, ...rawHeatmapMins);
  for (const cell of heatmapDays) {
    if (cell.minutes <= 0) cell.intensity = 0;
    else if (cell.minutes <= maxHeatMin * 0.25) cell.intensity = 1;
    else if (cell.minutes <= maxHeatMin * 0.5) cell.intensity = 2;
    else if (cell.minutes <= maxHeatMin * 0.75) cell.intensity = 3;
    else cell.intensity = 4;
  }

  // Streaks across all listening days in scoped window
  const activeDayEpochs = Array.from(dayMap.keys())
    .map((dk) => {
      const [y, m, day] = dk.split('-').map(Number);
      return Math.floor(Date.UTC(y, m - 1, day) / 86_400_000);
    })
    .sort((a, b) => a - b);

  let longestStreakDays = activeDayEpochs.length > 0 ? 1 : 0;
  let curRun = 1;
  for (let i = 1; i < activeDayEpochs.length; i += 1) {
    if (activeDayEpochs[i] === activeDayEpochs[i - 1] + 1) {
      curRun += 1;
      if (curRun > longestStreakDays) longestStreakDays = curRun;
    } else {
      curRun = 1;
    }
  }

  let currentStreakDays = 0;
  if (activeDayEpochs.length > 0) {
    const todayEpoch = Math.floor(
      Date.UTC(new Date(nowMs).getFullYear(), new Date(nowMs).getMonth(), new Date(nowMs).getDate()) /
        86_400_000
    );
    const activeSet = new Set(activeDayEpochs);
    let cursor = activeSet.has(todayEpoch) ? todayEpoch : activeSet.has(todayEpoch - 1) ? todayEpoch - 1 : -1;
    while (cursor >= 0 && activeSet.has(cursor)) {
      currentStreakDays += 1;
      cursor -= 1;
    }
  }

  let peakDayLabel = '—';
  let peakDayMinutes = 0;
  for (const [dk, info] of dayMap.entries()) {
    const m = Math.round(info.minutes);
    if (m > peakDayMinutes) {
      peakDayMinutes = m;
      const [y, mo, da] = dk.split('-').map(Number);
      peakDayLabel = new Date(y, mo - 1, da).toLocaleDateString(undefined, {
        month: 'short',
        day: 'numeric',
      });
    }
  }

  const totalMinutes = Math.round(totalSec / 60);
  const spanDays =
    params.timeframe === '7d'
      ? 7
      : params.timeframe === '30d'
      ? 30
      : params.timeframe === '90d'
      ? 90
      : Math.max(1, dayMap.size || 1);

  const nightOwlMinutes = hourlyMinutes.slice(0, 5).reduce((a, b) => a + b, 0);
  const totalHourMin = hourlyMinutes.reduce((a, b) => a + b, 0) || 1;
  const nightOwlPct = Math.round((nightOwlMinutes / totalHourMin) * 100);

  const windows: Array<{ label: HardcoreStatsReport['peakWindowLabel']; val: number }> = [
    { label: 'Late Night', val: nightOwlMinutes },
    { label: 'Morning', val: hourlyMinutes.slice(5, 12).reduce((a, b) => a + b, 0) },
    { label: 'Afternoon', val: hourlyMinutes.slice(12, 17).reduce((a, b) => a + b, 0) },
    { label: 'Evening', val: hourlyMinutes.slice(17, 24).reduce((a, b) => a + b, 0) },
  ];
  const peakWindowLabel = windows.sort((a, b) => b.val - a.val)[0]?.label || 'Evening';

  // Peak 7-day obsession burst
  const SEVEN_DAYS_MS = 7 * 86_400_000;
  let obsessionBurst: HardcoreStatsReport['obsessionBurst'] = null;
  for (const item of timestampsByTrack.values()) {
    const sorted = [...item.timestamps].sort((a, b) => a - b);
    let left = 0;
    let best = 1;
    for (let right = 0; right < sorted.length; right += 1) {
      while (sorted[right] - sorted[left] > SEVEN_DAYS_MS) left += 1;
      best = Math.max(best, right - left + 1);
    }
    if (!obsessionBurst || best > obsessionBurst.playsInSevenDays) {
      obsessionBurst = {
        track: item.track,
        playsInSevenDays: best,
        artistName: item.artist,
      };
    }
  }

  // HHI Artist Concentration Index (sum of squared percentage shares: 0..10000)
  const totalArtistPlays = Array.from(artistMap.values()).reduce((s, a) => s + a.plays, 0) || 1;
  let hhiRaw = 0;
  for (const a of artistMap.values()) {
    const pct = (a.plays / totalArtistPlays) * 100;
    hhiRaw += pct * pct;
  }
  const hhiIndex = Math.round(hhiRaw);
  const concentrationLabel: HardcoreStatsReport['concentrationLabel'] =
    hhiIndex >= 2500 ? 'Hyper-Focused' : hhiIndex >= 1200 ? 'Balanced' : 'Explorer';
  const diversityScore =
    artistMap.size === 0 ? 0 : Math.max(5, Math.min(100, Math.round(100 - (hhiIndex / 10000) * 100)));

  // Conversion funnel: played -> liked -> playlisted
  const playedIds = new Set(songMap.keys());
  const favIds = new Set(
    (params.favorites || []).map((f) => (getTrackId(f) || `${f.title}::${f.artist}`).toLowerCase())
  );
  const playlistedIds = new Set<string>();
  for (const pl of params.playlists || []) {
    for (const tr of pl.tracks || []) {
      playlistedIds.add((getTrackId(tr) || `${tr.title}::${tr.artist}`).toLowerCase());
    }
  }
  let likedCount = 0;
  let playlistedCount = 0;
  for (const tid of playedIds) {
    if (favIds.has(tid)) likedCount += 1;
    if (playlistedIds.has(tid)) playlistedCount += 1;
  }

  // Language Matrix
  const totalLang = Array.from(langCounts.values()).reduce((a, b) => a + b, 0) || 1;
  const languageMatrix = Array.from(langCounts.entries())
    .sort((a, b) => b[1] - a[1])
    .slice(0, 6)
    .map(([label, plays]) => ({
      label,
      plays,
      percent: Math.max(1, Math.round((plays / totalLang) * 100)),
    }));

  // Queue Origin breakdown
  const originTotal = Math.max(1, totalStreams);
  const originBreakdown = Array.from(originCounts.entries())
    .sort((a, b) => b[1] - a[1])
    .map(([source, plays]) => ({
      source,
      label: ORIGIN_LABELS[source],
      plays,
      percent: Math.max(1, Math.round((plays / originTotal) * 100)),
    }));

  const songsArr = Array.from(songMap.values());
  const topSongsByMinutes = [...songsArr]
    .sort((a, b) => b.seconds - a.seconds || b.plays - a.plays)
    .slice(0, 50);
  const topSongsByPlays = [...songsArr]
    .sort((a, b) => b.plays - a.plays || b.seconds - a.seconds)
    .slice(0, 50);

  const zeroSkipClub = songsArr
    .filter((s) => s.plays >= 2 && s.skips === 0)
    .sort((a, b) => b.plays - a.plays || b.seconds - a.seconds)
    .slice(0, 8);

  const artistRows: HardcoreArtistRow[] = Array.from(artistMap.values()).map((a) => ({
    name: a.name,
    plays: a.plays,
    minutes: Math.max(1, Math.round(a.seconds / 60)),
    seconds: a.seconds,
    skips: a.skips,
    completions: a.completions,
    completionRatePct:
      a.telSamples > 0 ? Math.round((a.completions / a.telSamples) * 100) : 100,
    skipRatePct: a.telSamples > 0 ? Math.round((a.skips / a.telSamples) * 100) : 0,
    thumbnail: a.thumbnail,
    sharePercent: Math.max(1, Math.round((a.plays / totalArtistPlays) * 100)),
  }));

  const topArtistsByMinutes = [...artistRows]
    .sort((a, b) => b.seconds - a.seconds || b.plays - a.plays)
    .slice(0, 25);
  const topArtistsByPlays = [...artistRows]
    .sort((a, b) => b.plays - a.plays || b.seconds - a.seconds)
    .slice(0, 25);

  const totalDiscReplay = Math.max(1, discoveryPlays + replayPlays);

  return {
    timeframe: params.timeframe,
    totalMinutes,
    totalHours: (totalMinutes / 60).toFixed(1),
    totalStreams,
    uniqueTracks: songMap.size,
    uniqueArtists: artistMap.size,
    avgDailyMinutes: totalStreams > 0 ? Math.max(1, Math.round(totalMinutes / spanDays)) : 0,
    avgSongDurationSec: songDurCount > 0 ? Math.round(songDurSum / songDurCount) : 0,
    completionRatePct:
      telemetryEventCount > 0 ? Math.round((completedCount / telemetryEventCount) * 100) : null,
    skipRatePct:
      telemetryEventCount > 0 ? Math.round((earlySkipCount / telemetryEventCount) * 100) : null,
    avgTimeToSkipSec: earlySkipCount > 0 ? Math.round(skipTimeSumSec / earlySkipCount) : null,
    completedCount,
    earlySkipCount,
    telemetryEventCount,
    currentStreakDays,
    longestStreakDays,
    activeDaysCount: activeDayEpochs.length,
    peakDayLabel,
    peakDayMinutes,
    heatmapDays,
    hourlyMinutes: hourlyMinutes.map((m) => Math.round(m)),
    hourlyPlays,
    nightOwlPct,
    dayOfWeekMinutes: dowArr.map((d) => ({
      label: d.label,
      minutes: Math.round(d.minutes),
      plays: d.plays,
    })),
    peakWindowLabel,
    zeroSkipClub,
    obsessionBurst,
    hhiIndex,
    concentrationLabel,
    diversityScore,
    newDiscoveryPct: Math.round((discoveryPlays / totalDiscReplay) * 100),
    replayPct: Math.round((replayPlays / totalDiscReplay) * 100),
    conversionFunnel: {
      playedUnique: playedIds.size,
      likedCount,
      playlistedCount,
    },
    languageMatrix,
    offlineStats: {
      offlinePlays,
      streamedPlays,
      offlinePct: totalStreams > 0 ? Math.round((offlinePlays / totalStreams) * 100) : 0,
    },
    originBreakdown,
    topSongsByMinutes,
    topSongsByPlays,
    topArtistsByMinutes,
    topArtistsByPlays,
  };
}

export function computeArtistDossier(params: {
  artistName: string;
  telemetryEvents: PlayTelemetryEvent[];
  historyTracks: Track[];
}): ArtistDossierStats {
  const target = params.artistName.trim().toLowerCase();
  const all = mergeTelemetryAndHistory(params.telemetryEvents, params.historyTracks).filter((ev) => {
    const primary = (ev.artist || '').split(/[,/&]/)[0]?.trim().toLowerCase() || '';
    return primary === target || (ev.artist || '').toLowerCase().includes(target);
  });

  let totalSec = 0;
  let telCount = 0;
  let completed = 0;
  let skipped = 0;
  let firstMs: number | null = null;
  let lastMs: number | null = null;
  let thumb = '';
  const songMap = new Map<string, HardcoreSongRow>();

  for (const ev of all) {
    const sec =
      ev.playedMs > 0
        ? Math.max(1, Math.round(ev.playedMs / 1000))
        : Math.max(30, ev.durationSec || 185);
    totalSec += sec;
    if (!thumb && ev.albumArt) thumb = ev.albumArt;
    if (firstMs === null || ev.playedAtMs < firstMs) firstMs = ev.playedAtMs;
    if (lastMs === null || ev.playedAtMs > lastMs) lastMs = ev.playedAtMs;

    if (ev.playedMs > 0) {
      telCount += 1;
      if (!ev.wasSkipped && (ev.trackDurationMs > 0 ? ev.playedMs >= ev.trackDurationMs * 0.8 : sec >= 60)) {
        completed += 1;
      } else if (ev.wasSkipped && sec < 25) {
        skipped += 1;
      }
    }

    const key = ev.trackId.toLowerCase();
    const cur = songMap.get(key);
    if (!cur) {
      songMap.set(key, {
        trackId: ev.trackId,
        track: {
          id: ev.trackId,
          providerTrackId: ev.trackId,
          title: ev.title,
          artist: ev.artist,
          album: ev.album,
          albumArt: ev.albumArt,
          duration: ev.durationSec,
          provider: (ev.provider as any) || 'youtube',
        },
        plays: 1,
        seconds: sec,
        minutes: Math.max(1, Math.round(sec / 60)),
        skips: ev.playedMs > 0 && ev.wasSkipped && sec < 25 ? 1 : 0,
        completions: ev.playedMs > 0 && !ev.wasSkipped && sec >= 60 ? 1 : 0,
      });
    } else {
      cur.plays += 1;
      cur.seconds += sec;
      cur.minutes = Math.max(1, Math.round(cur.seconds / 60));
    }
  }

  return {
    name: params.artistName,
    thumbnail: thumb,
    totalMinutes: Math.round(totalSec / 60),
    totalPlays: all.length,
    completionRatePct: telCount > 0 ? Math.round((completed / telCount) * 100) : null,
    skipRatePct: telCount > 0 ? Math.round((skipped / telCount) * 100) : null,
    firstHeardAtMs: firstMs,
    lastHeardAtMs: lastMs,
    topTracks: Array.from(songMap.values())
      .sort((a, b) => b.seconds - a.seconds || b.plays - a.plays)
      .slice(0, 12),
  };
}
