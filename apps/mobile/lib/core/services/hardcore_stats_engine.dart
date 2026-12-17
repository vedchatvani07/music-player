import 'dart:convert';

import '../../data/db/app_database.dart';

enum StatsTimeframe { d7, d30, d90, ytd, all }

extension StatsTimeframeX on StatsTimeframe {
  String get shortLabel => switch (this) {
    StatsTimeframe.d7 => '7D',
    StatsTimeframe.d30 => '30D',
    StatsTimeframe.d90 => '90D',
    StatsTimeframe.ytd => 'YTD',
    StatsTimeframe.all => 'ALL TIME',
  };
}

class HeatmapDayCell {
  const HeatmapDayCell({
    required this.dayKey,
    required this.date,
    required this.plays,
    required this.minutes,
    required this.intensity,
  });

  final String dayKey;
  final DateTime date;
  final int plays;
  final double minutes;
  final double intensity; // 0.0 .. 1.0
}

class LanguageCohortStat {
  const LanguageCohortStat({
    required this.label,
    required this.plays,
    required this.minutes,
    required this.sharePercent,
    required this.deltaPercent,
  });

  final String label;
  final int plays;
  final double minutes;
  final double sharePercent;
  final double? deltaPercent;
}

class SongLeaderboardEntry {
  const SongLeaderboardEntry({
    required this.trackId,
    required this.title,
    required this.artist,
    this.artworkUrl,
    required this.plays,
    required this.minutes,
    required this.skips,
  });

  final String trackId;
  final String title;
  final String artist;
  final String? artworkUrl;
  final int plays;
  final double minutes;
  final int skips;
}

class ArtistLeaderboardEntry {
  const ArtistLeaderboardEntry({
    required this.artist,
    this.artworkUrl,
    required this.plays,
    required this.minutes,
    required this.sharePercent,
    required this.uniqueTracks,
    required this.firstDiscovered,
    required this.activeDays,
    required this.topTracks,
  });

  final String artist;
  final String? artworkUrl;
  final int plays;
  final double minutes;
  final double sharePercent;
  final int uniqueTracks;
  final DateTime firstDiscovered;
  final int activeDays;
  final List<SongLeaderboardEntry> topTracks;
}

class ObsessionBurstStat {
  const ObsessionBurstStat({
    required this.trackId,
    required this.title,
    required this.artist,
    this.artworkUrl,
    required this.playsIn7Days,
    required this.windowLabel,
  });

  final String trackId;
  final String title;
  final String artist;
  final String? artworkUrl;
  final int playsIn7Days;
  final String windowLabel;
}

class DiscoveryFunnelStat {
  const DiscoveryFunnelStat({
    required this.discoveredCount,
    required this.replayedCount,
    required this.likedCount,
    required this.savedToCollectionCount,
  });

  final int discoveredCount;
  final int replayedCount;
  final int likedCount;
  final int savedToCollectionCount;
}

class HardcoreStatsReport {
  const HardcoreStatsReport({
    required this.timeframe,
    required this.totalMinutes,
    required this.totalPlays,
    required this.hoursPerDayAvg,
    required this.minutesDeltaPercent,
    required this.uniqueSongs,
    required this.uniqueArtists,
    required this.uniqueAlbums,
    required this.avgSessionMinutes,
    required this.longestSessionMinutes,
    required this.longestSessionTrackCount,
    required this.activeStreakDays,
    required this.longestStreakDays,
    required this.longestGapDays,
    required this.activeDaysCount,
    required this.windowDaysCount,
    required this.heatmapCells,
    required this.hourlyMinutes,
    required this.peakHour,
    required this.nightOwlPercent,
    required this.weekdayMinutes,
    required this.peakWeekdayIndex,
    required this.hasTelemetrySample,
    required this.completionRatePercent,
    required this.skipRatePercent,
    required this.avgTimeToSkipSeconds,
    required this.trackObsessionIndex,
    required this.peakObsessionBurst,
    required this.zeroSkipClub,
    required this.diversityScore,
    required this.diversityLabel,
    required this.top1ArtistSharePercent,
    required this.top3ArtistSharePercent,
    required this.top5ArtistSharePercent,
    required this.discoveryPercent,
    required this.replayPercent,
    required this.funnel,
    required this.languages,
    required this.offlinePercent,
    required this.streamedPercent,
    required this.sourceBreakdown,
    required this.topLanguage,
    required this.topSongsByMinutes,
    required this.topSongsByPlays,
    required this.topArtistsByMinutes,
    required this.topArtistsByPlays,
  });

  final StatsTimeframe timeframe;
  final double totalMinutes;
  final int totalPlays;
  final double hoursPerDayAvg;
  final double? minutesDeltaPercent;
  final int uniqueSongs;
  final int uniqueArtists;
  final int uniqueAlbums;
  final double avgSessionMinutes;
  final double longestSessionMinutes;
  final int longestSessionTrackCount;
  final int activeStreakDays;
  final int longestStreakDays;
  final int longestGapDays;
  final int activeDaysCount;
  final int windowDaysCount;
  final List<HeatmapDayCell> heatmapCells;
  final List<double> hourlyMinutes; // 24 bins
  final int peakHour;
  final double nightOwlPercent;
  final List<double> weekdayMinutes; // 7 bins: Mon(0)..Sun(6)
  final int peakWeekdayIndex;
  final bool hasTelemetrySample;
  final double completionRatePercent;
  final double skipRatePercent;
  final double avgTimeToSkipSeconds;
  final double trackObsessionIndex;
  final ObsessionBurstStat? peakObsessionBurst;
  final List<SongLeaderboardEntry> zeroSkipClub;
  final int diversityScore; // 0..100
  final String diversityLabel;
  final double top1ArtistSharePercent;
  final double top3ArtistSharePercent;
  final double top5ArtistSharePercent;
  final double discoveryPercent;
  final double replayPercent;
  final DiscoveryFunnelStat funnel;
  final List<LanguageCohortStat> languages;
  final double offlinePercent;
  final double streamedPercent;
  final Map<String, double> sourceBreakdown; // source label -> %
  final String topLanguage;
  final List<SongLeaderboardEntry> topSongsByMinutes;
  final List<SongLeaderboardEntry> topSongsByPlays;
  final List<ArtistLeaderboardEntry> topArtistsByMinutes;
  final List<ArtistLeaderboardEntry> topArtistsByPlays;
}

class HistoryTelemetryRecord {
  const HistoryTelemetryRecord({
    required this.trackId,
    required this.title,
    required this.artist,
    this.album,
    this.artworkUrl,
    required this.source,
    required this.trackDurationMs,
    required this.playedMs,
    required this.playedDurationMs,
    required this.wasSkipped,
    required this.playSource,
    required this.isOffline,
    required this.playedAt,
  });

  final String trackId;
  final String title;
  final String artist;
  final String? album;
  final String? artworkUrl;
  final String source;
  final int trackDurationMs;
  final int playedMs;
  final int playedDurationMs;
  final bool wasSkipped;
  final String playSource;
  final bool isOffline;
  final DateTime playedAt;

  /// Safe effective listening duration in ms (uses captured `playedMs`, falls back
  /// cleanly to legacy `playedDurationMs` or track metadata duration up to 12m).
  int get effectivePlayedMs {
    if (playedMs > 0) return playedMs;
    if (playedDurationMs > 0) return playedDurationMs;
    if (trackDurationMs > 0) return trackDurationMs.clamp(0, 12 * 60 * 1000);
    return 180000;
  }

  /// True when telemetry columns (`played_ms > 0 && track_duration_ms > 0`) were recorded.
  bool get hasExplicitTelemetry => playedMs > 0 && trackDurationMs > 0;
}

/// 100% local SQLite extreme audio telemetry aggregation engine (0 D1 cost).
class HardcoreStatsEngine {
  static Future<HardcoreStatsReport> computeFromDb(
    AppDatabase db, {
    required StatsTimeframe timeframe,
    DateTime? nowOverride,
  }) async {
    final now = nowOverride ?? DateTime.now();
    final rows = await db
        .customSelect('''
      SELECT
        h.track_id,
        h.played_at,
        COALESCE(h.played_duration_ms, 0) AS played_duration_ms,
        COALESCE(h.played_ms, 0) AS played_ms,
        COALESCE(h.track_duration_ms, 0) AS raw_track_dur_ms,
        COALESCE(h.was_skipped, 0) AS was_skipped,
        COALESCE(h.play_source, 'library') AS play_source,
        COALESCE(h.is_offline, 0) AS is_offline,
        t.title,
        t.artist,
        t.album,
        t.artwork_url,
        t.source,
        t.duration_ms AS meta_duration_ms
      FROM history h
      INNER JOIN tracks t ON t.id = h.track_id
      ORDER BY h.played_at ASC, h.id ASC
      ''')
        .get();

    final records = <HistoryTelemetryRecord>[];
    for (final r in rows) {
      final rawPlayedAt = r.read<int>('played_at');
      final playedAtMs =
          rawPlayedAt < 100000000000 ? rawPlayedAt * 1000 : rawPlayedAt;
      final rawDur = r.read<int>('raw_track_dur_ms');
      final metaDur = r.read<int>('meta_duration_ms');
      records.add(
        HistoryTelemetryRecord(
          trackId: r.read<String>('track_id'),
          title: r.read<String>('title'),
          artist: r.read<String>('artist'),
          album: r.readNullable<String>('album'),
          artworkUrl: r.readNullable<String>('artwork_url'),
          source: r.read<String>('source'),
          trackDurationMs: rawDur > 0 ? rawDur : metaDur,
          playedMs: r.read<int>('played_ms'),
          playedDurationMs: r.read<int>('played_duration_ms'),
          wasSkipped: r.read<int>('was_skipped') == 1,
          playSource: r.read<String>('play_source'),
          isOffline: r.read<int>('is_offline') == 1,
          playedAt: DateTime.fromMillisecondsSinceEpoch(playedAtMs),
        ),
      );
    }

    final favRows = await db.customSelect('SELECT track_id FROM favorites').get();
    final likedTrackIds = {for (final r in favRows) r.read<String>('track_id')};

    final plTrackRows = await db
        .customSelect('SELECT DISTINCT track_id FROM playlist_tracks')
        .get();
    final playlistTrackIds = {
      for (final r in plTrackRows) r.read<String>('track_id'),
    };

    final dlRows = await db
        .customSelect('SELECT track_id FROM downloads WHERE status = 2')
        .get();
    final downloadedTrackIds = {
      for (final r in dlRows) r.read<String>('track_id'),
    };

    var profileLangs = const <String>[];
    try {
      final tasteRow = await db
          .customSelect('SELECT languages_json FROM user_taste_profile WHERE id = 1')
          .getSingleOrNull();
      if (tasteRow != null) {
        final parsed = jsonDecode(tasteRow.read<String>('languages_json'));
        if (parsed is List) {
          profileLangs = parsed
              .map((e) => e.toString().trim())
              .where((e) => e.isNotEmpty)
              .map((e) => '${e[0].toUpperCase()}${e.substring(1).toLowerCase()}')
              .toList(growable: false);
        }
      }
    } catch (_) {}

    return computeFromRecords(
      records,
      timeframe: timeframe,
      likedTrackIds: likedTrackIds,
      savedTrackIds: {...playlistTrackIds, ...downloadedTrackIds},
      downloadedTrackIds: downloadedTrackIds,
      profileLanguages: profileLangs,
      now: now,
    );
  }

  static HardcoreStatsReport computeFromRecords(
    List<HistoryTelemetryRecord> allRecords, {
    required StatsTimeframe timeframe,
    Set<String> likedTrackIds = const <String>{},
    Set<String> savedTrackIds = const <String>{},
    Set<String> downloadedTrackIds = const <String>{},
    List<String> profileLanguages = const <String>[],
    DateTime? now,
  }) {
    final refNow = now ?? DateTime.now();
    final today = DateTime(refNow.year, refNow.month, refNow.day);

    final (windowStart, prevStart, prevEnd) = _windowBounds(timeframe, refNow);

    // Sort chronologically for streak/session/discovery calculation.
    final sortedAll = List<HistoryTelemetryRecord>.from(allRecords)
      ..sort((a, b) => a.playedAt.compareTo(b.playedAt));

    // Track first ever seen time across all time for Discovery vs Replay.
    final firstSeenByTrack = <String, DateTime>{};
    final firstDiscoveredByArtist = <String, DateTime>{};
    for (final rec in sortedAll) {
      firstSeenByTrack.putIfAbsent(rec.trackId, () => rec.playedAt);
      final artistKey = _primaryArtist(rec.artist);
      if (artistKey.isNotEmpty) {
        firstDiscoveredByArtist.putIfAbsent(artistKey, () => rec.playedAt);
      }
    }

    final windowRecords = sortedAll.where((r) {
      if (windowStart == null) return true;
      return !r.playedAt.isBefore(windowStart);
    }).toList(growable: false);

    final prevRecords = (prevStart != null && prevEnd != null)
        ? sortedAll
              .where(
                (r) =>
                    !r.playedAt.isBefore(prevStart) &&
                    r.playedAt.isBefore(prevEnd),
              )
              .toList(growable: false)
        : const <HistoryTelemetryRecord>[];

    // Core totals
    var totalMs = 0;
    final uniqueSongIds = <String>{};
    final uniqueArtists = <String>{};
    final uniqueAlbums = <String>{};
    final activeDayKeys = <String>{};
    final dayPlays = <String, int>{};
    final dayMinutes = <String, double>{};
    final hourlyMs = List<int>.filled(24, 0);
    final weekdayMs = List<int>.filled(7, 0);

    var telemetryRowsCount = 0;
    var completedTelemetryCount = 0;
    var skippedTelemetryCount = 0;
    var skipPlayedMsSum = 0;

    var offlineCount = 0;
    final sourceCounts = <String, int>{};

    var discoveryPlays = 0;
    var replayPlays = 0;
    final seenInWindowSongs = <String>{};

    final songAccum = <String, _SongAccum>{};
    final artistAccum = <String, _ArtistAccum>{};
    final langMs = <String, int>{};
    final prevLangMs = <String, int>{};

    for (final r in windowRecords) {
      final ms = r.effectivePlayedMs;
      totalMs += ms;
      uniqueSongIds.add(r.trackId);
      final artist = _primaryArtist(r.artist);
      if (artist.isNotEmpty) uniqueArtists.add(artist);
      final alb = r.album?.trim() ?? '';
      if (alb.isNotEmpty) uniqueAlbums.add(alb.toLowerCase());

      final dk = _dayKey(r.playedAt);
      activeDayKeys.add(dk);
      dayPlays[dk] = (dayPlays[dk] ?? 0) + 1;
      dayMinutes[dk] = (dayMinutes[dk] ?? 0.0) + ms / 60000.0;

      hourlyMs[r.playedAt.hour] += ms;
      weekdayMs[(r.playedAt.weekday - 1).clamp(0, 6)] += ms;

      if (r.hasExplicitTelemetry) {
        telemetryRowsCount++;
        final completed =
            !r.wasSkipped && r.playedMs >= (r.trackDurationMs * 0.80).round();
        if (completed) {
          completedTelemetryCount++;
        } else if (r.wasSkipped) {
          skippedTelemetryCount++;
          skipPlayedMsSum += r.playedMs;
        }
      }

      final isOff =
          r.isOffline ||
          r.source == 'local' ||
          downloadedTrackIds.contains(r.trackId);
      if (isOff) offlineCount++;

      final srcLabel = _normalizeSourceLabel(r.playSource);
      sourceCounts[srcLabel] = (sourceCounts[srcLabel] ?? 0) + 1;

      final firstEver = firstSeenByTrack[r.trackId] ?? r.playedAt;
      final isFirstInWindow =
          seenInWindowSongs.add(r.trackId) &&
          (windowStart == null || !firstEver.isBefore(windowStart));
      if (isFirstInWindow) {
        discoveryPlays++;
      } else {
        replayPlays++;
      }

      final sa = songAccum.putIfAbsent(
        r.trackId,
        () => _SongAccum(
          trackId: r.trackId,
          title: r.title,
          artist: artist.isEmpty ? r.artist : artist,
          artworkUrl: r.artworkUrl,
        ),
      );
      sa.plays++;
      sa.ms += ms;
      if (r.hasExplicitTelemetry && r.wasSkipped) sa.skips++;
      if ((sa.artworkUrl == null || sa.artworkUrl!.isEmpty) &&
          r.artworkUrl != null &&
          r.artworkUrl!.isNotEmpty) {
        sa.artworkUrl = r.artworkUrl;
      }

      if (artist.isNotEmpty) {
        final aa = artistAccum.putIfAbsent(
          artist,
          () => _ArtistAccum(
            artist: artist,
            artworkUrl: r.artworkUrl,
            firstDiscovered: firstDiscoveredByArtist[artist] ?? r.playedAt,
          ),
        );
        aa.plays++;
        aa.ms += ms;
        aa.activeDays.add(dk);
        aa.songCounts.putIfAbsent(
          r.trackId,
          () => _SongAccum(
            trackId: r.trackId,
            title: r.title,
            artist: artist,
            artworkUrl: r.artworkUrl,
          ),
        );
        final aSong = aa.songCounts[r.trackId]!;
        aSong.plays++;
        aSong.ms += ms;
        if (r.hasExplicitTelemetry && r.wasSkipped) aSong.skips++;
        if ((aa.artworkUrl == null || aa.artworkUrl!.isEmpty) &&
            r.artworkUrl != null &&
            r.artworkUrl!.isNotEmpty) {
          aa.artworkUrl = r.artworkUrl;
        }
      }

      final lang = detectLanguageCohort(r.title, r.artist);
      langMs[lang] = (langMs[lang] ?? 0) + ms;
    }

    var prevTotalMs = 0;
    for (final r in prevRecords) {
      final ms = r.effectivePlayedMs;
      prevTotalMs += ms;
      final lang = detectLanguageCohort(r.title, r.artist);
      prevLangMs[lang] = (prevLangMs[lang] ?? 0) + ms;
    }

    final totalMinutes = totalMs / 60000.0;
    final windowDays = _effectiveWindowDays(timeframe, sortedAll, windowStart, today);
    final hoursPerDayAvg =
        windowDays > 0 ? (totalMinutes / 60.0) / windowDays : 0.0;
    final double? minutesDeltaPercent = prevTotalMs > 0
        ? (((totalMs - prevTotalMs) / prevTotalMs) * 100.0)
        : null;

    // Sessions (25 min max gap between track starts)
    final sessions = _computeSessions(windowRecords);
    final avgSessionMin = sessions.isEmpty
        ? 0.0
        : sessions.fold<double>(0.0, (sum, s) => sum + s.minutes) /
              sessions.length;
    final longestSession = sessions.isEmpty
        ? null
        : sessions.reduce((a, b) => a.minutes >= b.minutes ? a : b);

    // Streaks & Longest gap (evaluated across all-time sorted day keys for streaks)
    final streakStats = _computeStreaks(sortedAll, today);

    // 84-day heatmap ending today (always 12 cols x 7 days)
    final heatmapCells = _build84DayHeatmap(today, dayPlays, dayMinutes);

    // Hourly + Weekday profiles
    final hourlyMinutes = hourlyMs
        .map((m) => m / 60000.0)
        .toList(growable: false);
    var peakHour = 0;
    var bestHourMs = -1;
    var nightOwlMs = 0;
    for (var h = 0; h < 24; h++) {
      if (hourlyMs[h] > bestHourMs) {
        bestHourMs = hourlyMs[h];
        peakHour = h;
      }
      if (h >= 0 && h < 5) {
        nightOwlMs += hourlyMs[h];
      }
    }
    final nightOwlPercent = totalMs > 0 ? (nightOwlMs / totalMs) * 100.0 : 0.0;

    final weekdayMinutes = weekdayMs
        .map((m) => m / 60000.0)
        .toList(growable: false);
    var peakWeekday = 0;
    var bestWeekdayMs = -1;
    for (var d = 0; d < 7; d++) {
      if (weekdayMs[d] > bestWeekdayMs) {
        bestWeekdayMs = weekdayMs[d];
        peakWeekday = d;
      }
    }

    // Engagement telemetry
    final hasTelemetrySample = telemetryRowsCount > 0;
    final completionRate = hasTelemetrySample
        ? (completedTelemetryCount / telemetryRowsCount) * 100.0
        : 0.0;
    final skipRate = hasTelemetrySample
        ? (skippedTelemetryCount / telemetryRowsCount) * 100.0
        : 0.0;
    final avgTimeToSkipSec = skippedTelemetryCount > 0
        ? (skipPlayedMsSum / skippedTelemetryCount) / 1000.0
        : 0.0;
    final obsessionIndex = uniqueSongIds.isNotEmpty
        ? windowRecords.length / uniqueSongIds.length
        : 0.0;

    final peakBurst = _computePeak7DayObsession(windowRecords);

    final songEntriesAll = songAccum.values
        .map(
          (s) => SongLeaderboardEntry(
            trackId: s.trackId,
            title: s.title,
            artist: s.artist,
            artworkUrl: s.artworkUrl,
            plays: s.plays,
            minutes: s.ms / 60000.0,
            skips: s.skips,
          ),
        )
        .toList();

    final zeroSkipClub = songEntriesAll
        .where((s) => s.plays >= 3 && s.skips == 0)
        .toList()
      ..sort((a, b) => b.plays.compareTo(a.plays));

    // Diversity (HHI across artists)
    final artistList = artistAccum.values.toList()
      ..sort((a, b) => b.ms.compareTo(a.ms));
    var hhi = 0.0;
    if (totalMs > 0 && artistList.isNotEmpty) {
      for (final a in artistList) {
        final share = a.ms / totalMs;
        hhi += share * share;
      }
    }
    final diversityScore = artistList.isEmpty
        ? 0
        : ((1.0 - hhi) * 100.0).round().clamp(0, 100);
    final diversityLabel = switch (diversityScore) {
      >= 82 => 'Sonic Omnivore',
      >= 60 => 'Balanced Explorer',
      > 0 => 'Deep Loyalist',
      _ => 'Warming Up',
    };

    double shareForTopN(int n) {
      if (totalMs <= 0 || artistList.isEmpty) return 0.0;
      final sumMs = artistList.take(n).fold<int>(0, (s, a) => s + a.ms);
      return (sumMs / totalMs) * 100.0;
    }

    // Conversion funnel
    final replayedSongsCount = songAccum.values.where((s) => s.plays >= 2).length;
    final likedInWindow = uniqueSongIds.where(likedTrackIds.contains).length;
    final savedInWindow = uniqueSongIds.where(savedTrackIds.contains).length;

    // Language Cohort Matrix
    final langTotalMs = langMs.values.fold<int>(0, (s, v) => s + v);
    final prevLangTotalMs = prevLangMs.values.fold<int>(0, (s, v) => s + v);
    final languages = langMs.entries.map((e) {
      final share = langTotalMs > 0 ? (e.value / langTotalMs) * 100.0 : 0.0;
      double? delta;
      if (prevLangTotalMs > 0) {
        final prevShare = ((prevLangMs[e.key] ?? 0) / prevLangTotalMs) * 100.0;
        delta = share - prevShare;
      }
      return LanguageCohortStat(
        label: e.key,
        plays: windowRecords
            .where((r) => detectLanguageCohort(r.title, r.artist) == e.key)
            .length,
        minutes: e.value / 60000.0,
        sharePercent: share,
        deltaPercent: delta,
      );
    }).toList()
      ..sort((a, b) => b.minutes.compareTo(a.minutes));

    // Offline & Queue Origins
    final totalPlaysCount = windowRecords.length;
    final offlinePct =
        totalPlaysCount > 0 ? (offlineCount / totalPlaysCount) * 100.0 : 0.0;
    final sourceBreakdown = <String, double>{};
    if (totalPlaysCount > 0) {
      final sortedSources = sourceCounts.entries.toList()
        ..sort((a, b) => b.value.compareTo(a.value));
      for (final e in sortedSources) {
        sourceBreakdown[e.key] = (e.value / totalPlaysCount) * 100.0;
      }
    }

    // Leaderboards
    final songsByMin = List<SongLeaderboardEntry>.from(songEntriesAll)
      ..sort((a, b) {
        final cmp = b.minutes.compareTo(a.minutes);
        return cmp != 0 ? cmp : b.plays.compareTo(a.plays);
      });
    final songsByPlays = List<SongLeaderboardEntry>.from(songEntriesAll)
      ..sort((a, b) {
        final cmp = b.plays.compareTo(a.plays);
        return cmp != 0 ? cmp : b.minutes.compareTo(a.minutes);
      });

    final artistEntriesAll = artistList.map((a) {
      final topSongs = a.songCounts.values
          .map(
            (s) => SongLeaderboardEntry(
              trackId: s.trackId,
              title: s.title,
              artist: s.artist,
              artworkUrl: s.artworkUrl,
              plays: s.plays,
              minutes: s.ms / 60000.0,
              skips: s.skips,
            ),
          )
          .toList()
        ..sort((x, y) => y.plays.compareTo(x.plays));
      return ArtistLeaderboardEntry(
        artist: a.artist,
        artworkUrl: a.artworkUrl,
        plays: a.plays,
        minutes: a.ms / 60000.0,
        sharePercent: totalMs > 0 ? (a.ms / totalMs) * 100.0 : 0.0,
        uniqueTracks: a.songCounts.length,
        firstDiscovered: a.firstDiscovered,
        activeDays: a.activeDays.length,
        topTracks: topSongs.take(5).toList(growable: false),
      );
    }).toList();

    final artistsByMin = List<ArtistLeaderboardEntry>.from(artistEntriesAll)
      ..sort((a, b) => b.minutes.compareTo(a.minutes));
    final artistsByPlays = List<ArtistLeaderboardEntry>.from(artistEntriesAll)
      ..sort((a, b) => b.plays.compareTo(a.plays));

    final discoveryReplayDenom = discoveryPlays + replayPlays;
    final resolvedTopLang = profileLanguages.isNotEmpty &&
            (languages.isEmpty ||
                languages.every((l) => l.label == 'English'))
        ? profileLanguages.first
        : (languages.isNotEmpty ? languages.first.label : 'English');
    return HardcoreStatsReport(
      timeframe: timeframe,
      totalMinutes: totalMinutes,
      totalPlays: totalPlaysCount,
      hoursPerDayAvg: hoursPerDayAvg,
      minutesDeltaPercent: minutesDeltaPercent,
      uniqueSongs: uniqueSongIds.length,
      uniqueArtists: uniqueArtists.length,
      uniqueAlbums: uniqueAlbums.length,
      avgSessionMinutes: avgSessionMin,
      longestSessionMinutes: longestSession?.minutes ?? 0.0,
      longestSessionTrackCount: longestSession?.tracks ?? 0,
      activeStreakDays: streakStats.activeStreak,
      longestStreakDays: streakStats.longestStreak,
      longestGapDays: streakStats.longestGap,
      activeDaysCount: activeDayKeys.length,
      windowDaysCount: windowDays,
      heatmapCells: heatmapCells,
      hourlyMinutes: hourlyMinutes,
      peakHour: peakHour,
      nightOwlPercent: nightOwlPercent,
      weekdayMinutes: weekdayMinutes,
      peakWeekdayIndex: peakWeekday,
      hasTelemetrySample: hasTelemetrySample,
      completionRatePercent: completionRate,
      skipRatePercent: skipRate,
      avgTimeToSkipSeconds: avgTimeToSkipSec,
      trackObsessionIndex: obsessionIndex,
      peakObsessionBurst: peakBurst,
      zeroSkipClub: zeroSkipClub.take(8).toList(growable: false),
      diversityScore: diversityScore,
      diversityLabel: diversityLabel,
      top1ArtistSharePercent: shareForTopN(1),
      top3ArtistSharePercent: shareForTopN(3),
      top5ArtistSharePercent: shareForTopN(5),
      discoveryPercent: discoveryReplayDenom > 0
          ? (discoveryPlays / discoveryReplayDenom) * 100.0
          : 0.0,
      replayPercent: discoveryReplayDenom > 0
          ? (replayPlays / discoveryReplayDenom) * 100.0
          : 0.0,
      funnel: DiscoveryFunnelStat(
        discoveredCount: uniqueSongIds.length,
        replayedCount: replayedSongsCount,
        likedCount: likedInWindow,
        savedToCollectionCount: savedInWindow,
      ),
      languages: languages,
      offlinePercent: offlinePct,
      streamedPercent: totalPlaysCount > 0 ? 100.0 - offlinePct : 0.0,
      sourceBreakdown: sourceBreakdown,
      topLanguage: resolvedTopLang,
      topSongsByMinutes: songsByMin.take(50).toList(growable: false),
      topSongsByPlays: songsByPlays.take(50).toList(growable: false),
      topArtistsByMinutes: artistsByMin.take(25).toList(growable: false),
      topArtistsByPlays: artistsByPlays.take(25).toList(growable: false),
    );
  }

  static (DateTime?, DateTime?, DateTime?) _windowBounds(
    StatsTimeframe tf,
    DateTime now,
  ) {
    final todayStart = DateTime(now.year, now.month, now.day);
    return switch (tf) {
      StatsTimeframe.d7 => (
        todayStart.subtract(const Duration(days: 6)),
        todayStart.subtract(const Duration(days: 13)),
        todayStart.subtract(const Duration(days: 6)),
      ),
      StatsTimeframe.d30 => (
        todayStart.subtract(const Duration(days: 29)),
        todayStart.subtract(const Duration(days: 59)),
        todayStart.subtract(const Duration(days: 29)),
      ),
      StatsTimeframe.d90 => (
        todayStart.subtract(const Duration(days: 89)),
        todayStart.subtract(const Duration(days: 179)),
        todayStart.subtract(const Duration(days: 89)),
      ),
      StatsTimeframe.ytd => (
        DateTime(now.year, 1, 1),
        DateTime(now.year - 1, 1, 1),
        DateTime(now.year, 1, 1),
      ),
      StatsTimeframe.all => (null, null, null),
    };
  }

  static int _effectiveWindowDays(
    StatsTimeframe tf,
    List<HistoryTelemetryRecord> all,
    DateTime? start,
    DateTime today,
  ) {
    if (start != null) {
      return (today.difference(start).inDays + 1).clamp(1, 3660);
    }
    if (all.isEmpty) return 1;
    final first = all.first.playedAt;
    final firstDay = DateTime(first.year, first.month, first.day);
    return (today.difference(firstDay).inDays + 1).clamp(1, 3660);
  }

  static List<({double minutes, int tracks})> _computeSessions(
    List<HistoryTelemetryRecord> records,
  ) {
    if (records.isEmpty) return const [];
    final out = <({double minutes, int tracks})>[];
    var curMs = records.first.effectivePlayedMs;
    var curTracks = 1;
    var prevTime = records.first.playedAt;

    for (var i = 1; i < records.length; i++) {
      final r = records[i];
      if (r.playedAt.difference(prevTime).inMinutes <= 25) {
        curMs += r.effectivePlayedMs;
        curTracks++;
      } else {
        out.add((minutes: curMs / 60000.0, tracks: curTracks));
        curMs = r.effectivePlayedMs;
        curTracks = 1;
      }
      prevTime = r.playedAt;
    }
    out.add((minutes: curMs / 60000.0, tracks: curTracks));
    return out;
  }

  static ({int activeStreak, int longestStreak, int longestGap}) _computeStreaks(
    List<HistoryTelemetryRecord> sortedAll,
    DateTime today,
  ) {
    if (sortedAll.isEmpty) {
      return (activeStreak: 0, longestStreak: 0, longestGap: 0);
    }
    final uniqueDays = <DateTime>[];
    final seen = <String>{};
    for (final r in sortedAll) {
      final d = DateTime(r.playedAt.year, r.playedAt.month, r.playedAt.day);
      final k = _dayKey(d);
      if (seen.add(k)) uniqueDays.add(d);
    }
    uniqueDays.sort();

    var longest = 1;
    var currentRun = 1;
    var longestGap = 0;
    for (var i = 1; i < uniqueDays.length; i++) {
      final diff = uniqueDays[i].difference(uniqueDays[i - 1]).inDays;
      if (diff == 1) {
        currentRun++;
        if (currentRun > longest) longest = currentRun;
      } else {
        if (diff - 1 > longestGap) longestGap = diff - 1;
        currentRun = 1;
      }
    }

    var active = 0;
    final lastDay = uniqueDays.last;
    if (today.difference(lastDay).inDays <= 1) {
      active = 1;
      for (var i = uniqueDays.length - 1; i > 0; i--) {
        if (uniqueDays[i].difference(uniqueDays[i - 1]).inDays == 1) {
          active++;
        } else {
          break;
        }
      }
    }
    return (
      activeStreak: active,
      longestStreak: longest,
      longestGap: longestGap,
    );
  }

  static List<HeatmapDayCell> _build84DayHeatmap(
    DateTime today,
    Map<String, int> dayPlays,
    Map<String, double> dayMinutes,
  ) {
    final start = today.subtract(const Duration(days: 83));
    var maxMin = 0.0;
    for (var i = 0; i < 84; i++) {
      final d = start.add(Duration(days: i));
      final m = dayMinutes[_dayKey(d)] ?? 0.0;
      if (m > maxMin) maxMin = m;
    }
    final cells = <HeatmapDayCell>[];
    for (var i = 0; i < 84; i++) {
      final d = start.add(Duration(days: i));
      final k = _dayKey(d);
      final m = dayMinutes[k] ?? 0.0;
      final p = dayPlays[k] ?? 0;
      final intensity = maxMin > 0 ? (m / maxMin).clamp(0.0, 1.0) : 0.0;
      cells.add(
        HeatmapDayCell(
          dayKey: k,
          date: d,
          plays: p,
          minutes: m,
          intensity: intensity,
        ),
      );
    }
    return cells;
  }

  static ObsessionBurstStat? _computePeak7DayObsession(
    List<HistoryTelemetryRecord> records,
  ) {
    if (records.isEmpty) return null;
    final byTrack = <String, List<HistoryTelemetryRecord>>{};
    for (final r in records) {
      byTrack.putIfAbsent(r.trackId, () => []).add(r);
    }
    ObsessionBurstStat? best;
    for (final list in byTrack.values) {
      if (list.length < 2) continue;
      var left = 0;
      for (var right = 0; right < list.length; right++) {
        while (list[right].playedAt.difference(list[left].playedAt).inDays >= 7) {
          left++;
        }
        final count = right - left + 1;
        if (best == null || count > best.playsIn7Days) {
          final first = list[left];
          final last = list[right];
          best = ObsessionBurstStat(
            trackId: first.trackId,
            title: first.title,
            artist: _primaryArtist(first.artist).isEmpty
                ? first.artist
                : _primaryArtist(first.artist),
            artworkUrl: first.artworkUrl,
            playsIn7Days: count,
            windowLabel:
                '${_shortDate(first.playedAt)} – ${_shortDate(last.playedAt)}',
          );
        }
      }
    }
    return best;
  }

  static String _dayKey(DateTime d) =>
      '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

  static String _shortDate(DateTime d) {
    const m = [
      'Jan',
      'Feb',
      'Mar',
      'Apr',
      'May',
      'Jun',
      'Jul',
      'Aug',
      'Sep',
      'Oct',
      'Nov',
      'Dec',
    ];
    return '${m[d.month - 1]} ${d.day}';
  }

  static String _primaryArtist(String raw) {
    final cleaned = raw
        .split(RegExp(r'\s*(?:,|&|feat\.?|ft\.?|×|x)\s*', caseSensitive: false))
        .first
        .trim();
    return cleaned.isEmpty ? raw.trim() : cleaned;
  }

  static String _normalizeSourceLabel(String raw) {
    return switch (raw.trim().toLowerCase()) {
      'search' => 'Search',
      'playlist' => 'Playlists',
      'collab' => 'Collab',
      'radio' => 'Radio',
      'downloads' => 'Downloads',
      'album' => 'Albums',
      'blend' => 'Blend',
      _ => 'Library & Home',
    };
  }

  static String detectLanguageCohort(String title, String artist) {
    final text = '$title $artist'.trim();
    if (RegExp(r'[\u0A00-\u0A7F]').hasMatch(text)) return 'Punjabi';
    if (RegExp(r'[\u0900-\u097F]').hasMatch(text)) return 'Hindi';
    if (RegExp(r'[\u0B80-\u0DFF\u0C00-\u0C7F]').hasMatch(text)) {
      return 'Regional';
    }
    final lower = text.toLowerCase();
    const punjabiHints = [
      'karan aujla',
      'diljit',
      'sidhu moose',
      'ap dhillon',
      'shubh',
      'guru randhawa',
      'jatt',
      'gabhru',
      'punjab',
    ];
    if (punjabiHints.any(lower.contains)) return 'Punjabi';
    const hindiHints = [
      'arijit singh',
      'pritam',
      'shreya ghoshal',
      'atif aslam',
      'badshah',
      'king',
      'anuv jain',
      'darshan raval',
      'vishal',
      'ishq',
      'pyaar',
      'dil ',
      'tere',
      'mera',
      'tum ',
      'tumhare',
    ];
    if (hindiHints.any(lower.contains)) return 'Hindi';
    return 'English';
  }
}

class _SongAccum {
  _SongAccum({
    required this.trackId,
    required this.title,
    required this.artist,
    this.artworkUrl,
  });

  final String trackId;
  final String title;
  final String artist;
  String? artworkUrl;
  int plays = 0;
  int ms = 0;
  int skips = 0;
}

class _ArtistAccum {
  _ArtistAccum({
    required this.artist,
    this.artworkUrl,
    required this.firstDiscovered,
  });

  final String artist;
  String? artworkUrl;
  final DateTime firstDiscovered;
  int plays = 0;
  int ms = 0;
  final Set<String> activeDays = <String>{};
  final Map<String, _SongAccum> songCounts = <String, _SongAccum>{};
}
