import { getTrackId, type Track } from '../store/usePlayerStore';
import { computeSonicPersona } from './sonicPersona';
import { classifyRadioCohort, type RadioCohort } from './recEngine/radioCohort';

export type WrappedEditionKind = 'h1' | 'annual';

export interface WrappedEdition {
  key: string;
  label: string;
  shortLabel: string;
  kind: WrappedEditionKind;
  year: number;
  startMs: number;
  endMs: number;
  playlistTitle: string;
}

export interface WrappedEcosystemHighlights {
  topLanguage: string;
  languageBreakdown: Array<{ label: string; percent: number }>;
  peakWindow: 'Late Night' | 'Morning' | 'Afternoon' | 'Evening';
  topVibes: string[];
  wavelengthSessions: number;
  offlineSharePercent: number;
}

export interface WrappedReport {
  edition: WrappedEdition;
  isPreviewLive: boolean;
  totalMinutes: number;
  totalHours: string;
  totalTracks: number;
  totalPlays: number;
  longestStreakDays: number;
  topTracks: Array<Track & { playCount: number; minutesStreamed: number }>;
  biggestObsession: {
    track: Track;
    playsInSevenDays: number;
  } | null;
  topArtists: Array<{
    name: string;
    plays: number;
    minutesStreamed: number;
    thumbnail?: string;
    sharePercent: number;
  }>;
  ecosystem: WrappedEcosystemHighlights;
  persona: {
    title: string;
    tagline: string;
    description: string;
    emoji: string;
  };
  wrappedPlaylist: Track[];
}

const COHORT_LABELS: Partial<Record<RadioCohort, string>> = {
  hindi_bollywood: 'Hindi',
  punjabi: 'Punjabi',
  english_western: 'English',
  regional_indian: 'Regional Indian',
  kpop: 'K-Pop',
  latin: 'Latin',
  instrumental: 'Instrumental',
};

export function capitalizeLanguageLabel(raw: string): string {
  const clean = raw.trim();
  if (!clean) return 'Multi-Genre';
  return clean
    .split(/\s+/)
    .map((part) => (part ? part.charAt(0).toUpperCase() + part.slice(1).toLowerCase() : ''))
    .join(' ');
}

export function createWrappedEdition(year: number, kind: WrappedEditionKind): WrappedEdition {
  if (kind === 'h1') {
    return {
      key: `${year}-h1`,
      label: `Mid-Year ${year} (Jan – Jun)`,
      shortLabel: `Mid-Year ${year}`,
      kind: 'h1',
      year,
      startMs: Date.UTC(year, 0, 1, 0, 0, 0, 0),
      endMs: Date.UTC(year, 5, 30, 23, 59, 59, 999),
      playlistTitle: `MELØ Wrapped · Mid-Year ${year}`,
    };
  }
  return {
    key: `${year}-annual`,
    label: `Year-End ${year} (Jan – Dec)`,
    shortLabel: `${year} Wrapped`,
    kind: 'annual',
    year,
    startMs: Date.UTC(year, 0, 1, 0, 0, 0, 0),
    endMs: Date.UTC(year, 11, 31, 23, 59, 59, 999),
    playlistTitle: `MELØ Wrapped · ${year}`,
  };
}

export function getDefaultLiveWrappedEdition(nowMs = Date.now()): WrappedEdition {
  const dt = new Date(nowMs);
  const year = dt.getUTCFullYear();
  const month = dt.getUTCMonth();
  return createWrappedEdition(year, month < 6 ? 'h1' : 'annual');
}

/**
 * Earned-Only Wrapped Editions:
 * - Never returns hardcoded empty past cards for periods without listening history.
 * - Includes an edition ONLY if:
 *   1) At least 5 plays fall inside [startMs, endMs], AND
 *   2) Publish threshold is reached (June 25 UTC for H1; Dec 15 UTC for Annual).
 */
export function getAvailableWrappedEditions(
  timestampsMs: number[] = [],
  nowMs = Date.now()
): WrappedEdition[] {
  const validTs = timestampsMs.filter((t) => Number.isFinite(t) && t > 0);
  if (validTs.length < 5) return [];

  const dt = new Date(nowMs);
  const currentYear = dt.getUTCFullYear();
  const minYear = Math.max(
    currentYear - 4,
    new Date(Math.min(...validTs)).getUTCFullYear()
  );

  const earned: WrappedEdition[] = [];
  for (let year = currentYear; year >= minYear; year -= 1) {
    const annual = createWrappedEdition(year, 'annual');
    const annualThresholdMs = Date.UTC(year, 11, 15, 0, 0, 0, 0);
    if (nowMs >= annualThresholdMs) {
      const count = validTs.filter((t) => t >= annual.startMs && t <= annual.endMs).length;
      if (count >= 5) earned.push(annual);
    }

    const h1 = createWrappedEdition(year, 'h1');
    const h1ThresholdMs = Date.UTC(year, 5, 25, 0, 0, 0, 0);
    if (nowMs >= h1ThresholdMs) {
      const count = validTs.filter((t) => t >= h1.startMs && t <= h1.endMs).length;
      if (count >= 5) earned.push(h1);
    }
  }
  return earned;
}

export function isWrappedSeasonalWindow(nowMs = Date.now()): WrappedEdition | null {
  const dt = new Date(nowMs);
  const year = dt.getUTCFullYear();
  const month = dt.getUTCMonth();
  const day = dt.getUTCDate();
  if ((month === 5 && day >= 25) || (month === 6 && day <= 15)) {
    return createWrappedEdition(year, 'h1');
  }
  if (month === 11 && day >= 15) {
    return createWrappedEdition(year, 'annual');
  }
  if (month === 0 && day <= 15) {
    return createWrappedEdition(year - 1, 'annual');
  }
  return null;
}

export function computeLongestStreakDays(timestampsMs: number[]): number {
  if (timestampsMs.length === 0) return 0;
  const uniqueDays = Array.from(
    new Set(
      timestampsMs
        .filter((ts) => Number.isFinite(ts) && ts > 0)
        .map((ts) => {
          const d = new Date(ts);
          return Math.floor(Date.UTC(d.getFullYear(), d.getMonth(), d.getDate()) / 86400000);
        })
    )
  ).sort((a, b) => a - b);

  if (uniqueDays.length === 0) return 0;
  let longest = 1;
  let current = 1;
  for (let i = 1; i < uniqueDays.length; i += 1) {
    if (uniqueDays[i] === uniqueDays[i - 1] + 1) {
      current += 1;
      if (current > longest) longest = current;
    } else {
      current = 1;
    }
  }
  return longest;
}

function resolvePeakWindow(timestampsMs: number[]): WrappedEcosystemHighlights['peakWindow'] {
  if (timestampsMs.length === 0) return 'Evening';
  const buckets = {
    'Late Night': 0,
    Morning: 0,
    Afternoon: 0,
    Evening: 0,
  };
  for (const ts of timestampsMs) {
    const h = new Date(ts).getHours();
    if (h >= 0 && h < 5) buckets['Late Night'] += 1;
    else if (h >= 5 && h < 12) buckets.Morning += 1;
    else if (h >= 12 && h < 17) buckets.Afternoon += 1;
    else buckets.Evening += 1;
  }
  return (Object.entries(buckets).sort((a, b) => b[1] - a[1])[0]?.[0] || 'Evening') as any;
}

export function computeWrappedReport(params: {
  edition: WrappedEdition;
  historyTracks: Track[];
  favorites?: Track[];
  preferredLanguages?: string[];
  vibeTags?: string[];
  wavelengthSessions?: number;
  downloadedCount?: number;
  isPreviewLive?: boolean;
}): WrappedReport {
  const {
    edition,
    historyTracks,
    favorites = [],
    preferredLanguages = [],
    vibeTags = [],
    wavelengthSessions = 0,
    downloadedCount = 0,
    isPreviewLive = false,
  } = params;

  const windowed = historyTracks.filter((t) => {
    const ts = Number((t as any).playedAt || (t as any).played_at || (t as any).timestamp || 0);
    if (!ts) return false;
    return ts >= edition.startMs && ts <= edition.endMs;
  });
  const scoped = windowed.length > 0 ? windowed : isPreviewLive ? historyTracks : [];

  const trackAgg = new Map<
    string,
    { track: Track; plays: number; seconds: number; playTimestamps: number[] }
  >();
  const artistAgg = new Map<
    string,
    { name: string; plays: number; seconds: number; thumbnail?: string }
  >();
  const allTimestamps: number[] = [];

  for (const tr of scoped) {
    const tid = (getTrackId(tr) || `${tr.title}::${tr.artist}`).toLowerCase();
    const plays = Math.max(1, Number((tr as any).playCount) || 1);
    const dur = tr.duration && tr.duration > 10 ? tr.duration : 185;
    const sec = Number((tr as any).totalSecondsStreamed) || plays * dur;
    const ts = Number((tr as any).playedAt || (tr as any).played_at || (tr as any).timestamp || 0);
    if (ts > 0) allTimestamps.push(ts);

    const existing = trackAgg.get(tid);
    if (!existing) {
      trackAgg.set(tid, {
        track: tr,
        plays,
        seconds: sec,
        playTimestamps: ts > 0 ? [ts] : [],
      });
    } else {
      existing.plays += plays;
      existing.seconds += sec;
      if (ts > 0) existing.playTimestamps.push(ts);
    }

    const primaryArtist = (tr.artist || 'Unknown Artist').split(/[,/&]/)[0]?.trim() || 'Unknown Artist';
    const artKey = primaryArtist.toLowerCase();
    const aEntry = artistAgg.get(artKey) || {
      name: primaryArtist,
      plays: 0,
      seconds: 0,
      thumbnail: tr.albumArt,
    };
    aEntry.plays += plays;
    aEntry.seconds += sec;
    if (!aEntry.thumbnail && tr.albumArt) aEntry.thumbnail = tr.albumArt;
    artistAgg.set(artKey, aEntry);
  }

  let totalSec = 0;
  let totalPlays = 0;
  for (const entry of trackAgg.values()) {
    totalSec += entry.seconds;
    totalPlays += entry.plays;
  }
  const totalMinutes = Math.round(totalSec / 60);
  const totalHours = (totalMinutes / 60).toFixed(1);

  const sortedTracks = Array.from(trackAgg.values())
    .sort((a, b) => b.seconds - a.seconds || b.plays - a.plays)
    .map((e) => ({
      ...e.track,
      playCount: e.plays,
      minutesStreamed: Math.max(1, Math.round(e.seconds / 60)),
    }));

  const SEVEN_DAYS_MS = 7 * 24 * 60 * 60 * 1000;
  let biggestObsession: WrappedReport['biggestObsession'] = null;
  for (const entry of trackAgg.values()) {
    const sortedTs = [...entry.playTimestamps].sort((a, b) => a - b);
    let maxWindowPlays = entry.plays;
    if (sortedTs.length > 1) {
      let left = 0;
      let best = 1;
      for (let right = 0; right < sortedTs.length; right += 1) {
        while (sortedTs[right] - sortedTs[left] > SEVEN_DAYS_MS) left += 1;
        best = Math.max(best, right - left + 1);
      }
      maxWindowPlays = best;
    }
    if (!biggestObsession || maxWindowPlays > biggestObsession.playsInSevenDays) {
      biggestObsession = {
        track: entry.track,
        playsInSevenDays: maxWindowPlays,
      };
    }
  }

  const artistSumPlays = Array.from(artistAgg.values()).reduce((sum, a) => sum + a.plays, 0) || 1;
  const topArtists = Array.from(artistAgg.values())
    .sort((a, b) => b.seconds - a.seconds || b.plays - a.plays)
    .slice(0, 5)
    .map((a) => ({
      name: a.name,
      plays: a.plays,
      minutesStreamed: Math.max(1, Math.round(a.seconds / 60)),
      thumbnail: a.thumbnail,
      sharePercent: Math.max(1, Math.round((a.plays / artistSumPlays) * 100)),
    }));

  const personaRes = computeSonicPersona(scoped, 'lifetime');

  const playlistTracks: Track[] = [];
  const seenIds = new Set<string>();
  const appendTrack = (t: Track) => {
    if (playlistTracks.length >= 30) return;
    const tid = (getTrackId(t) || `${t.title}::${t.artist}`).toLowerCase();
    if (!tid || seenIds.has(tid)) return;
    seenIds.add(tid);
    playlistTracks.push(t);
  };
  for (const t of sortedTracks) appendTrack(t);
  for (const t of favorites) appendTrack(t);
  for (const t of historyTracks) appendTrack(t);

  const langCounts = new Map<string, number>();
  for (const tr of scoped) {
    const cohort = classifyRadioCohort(tr);
    const label = COHORT_LABELS[cohort];
    if (label) {
      langCounts.set(label, (langCounts.get(label) || 0) + 1);
    }
  }
  if (langCounts.size === 0) {
    for (const l of preferredLanguages) {
      const clean = capitalizeLanguageLabel(l);
      if (clean && clean !== 'Multi-Genre') {
        langCounts.set(clean, (langCounts.get(clean) || 0) + 1);
      }
    }
  }
  const totalLangHits = Array.from(langCounts.values()).reduce((a, b) => a + b, 0) || 1;
  const sortedLangs = Array.from(langCounts.entries()).sort((a, b) => b[1] - a[1]);
  const topLang = sortedLangs[0]?.[0] || 'Multi-Genre';
  const languageBreakdown =
    sortedLangs.length > 0
      ? sortedLangs.map(([label, c]) => ({
          label: capitalizeLanguageLabel(label),
          percent: Math.round((c / totalLangHits) * 100),
        }))
      : [{ label: topLang, percent: 100 }];

  const totalKnown = Math.max(1, trackAgg.size);
  const offlineSharePercent = Math.min(100, Math.round((downloadedCount / totalKnown) * 100));

  return {
    edition,
    isPreviewLive,
    totalMinutes,
    totalHours,
    totalTracks: trackAgg.size,
    totalPlays,
    longestStreakDays: computeLongestStreakDays(allTimestamps),
    topTracks: sortedTracks.slice(0, 5),
    biggestObsession,
    topArtists,
    ecosystem: {
      topLanguage: capitalizeLanguageLabel(topLang),
      languageBreakdown,
      peakWindow: resolvePeakWindow(allTimestamps),
      topVibes: vibeTags.slice(0, 4),
      wavelengthSessions: Math.max(0, wavelengthSessions),
      offlineSharePercent,
    },
    persona: {
      title: personaRes.persona.name,
      tagline: personaRes.persona.tagline,
      description: personaRes.persona.description,
      emoji: personaRes.persona.badgeEmoji,
    },
    wrappedPlaylist: playlistTracks,
  };
}
