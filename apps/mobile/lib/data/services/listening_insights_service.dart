import 'dart:math' as math;

import '../db/app_database.dart';
import 'release_year_cache.dart';

enum InsightsTimeframe {
  d7('7D', Duration(days: 7)),
  d30('30D', Duration(days: 30)),
  d90('90D', Duration(days: 90)),
  allTime('All Time', null);

  const InsightsTimeframe(this.label, this.duration);
  final String label;
  final Duration? duration;
}

class PlayEvent {
  const PlayEvent({
    required this.trackId,
    required this.title,
    required this.artist,
    required this.playedAt,
    required this.playedMs,
    required this.durationMs,
    required this.skipped,
    this.skipPositionMs,
    this.sourceContext,
    this.releaseYear,
  });

  final String trackId;
  final String title;
  final String artist;
  final DateTime playedAt;
  final int playedMs;
  final int durationMs;
  final bool skipped;
  final int? skipPositionMs;
  final String? sourceContext;
  final int? releaseYear;

  int get effectiveDurationMs =>
      durationMs > 0 ? durationMs : (playedMs > 0 ? playedMs : 1);

  bool get isFullListen {
    if (skipped) return false;
    if (durationMs <= 0 && playedMs <= 0) return true;
    return playedMs >= (effectiveDurationMs * 0.8).round();
  }

  bool get isCountable {
    if (playedMs <= 0) return true; // legacy rows with no telemetry
    return playedMs >= 3000;
  }
}

class LorenzPoint {
  const LorenzPoint(this.x, this.y);
  final double x;
  final double y;
}

class RankedArtist {
  const RankedArtist({
    required this.artist,
    required this.plays,
    required this.activePlays,
    required this.previousPlays,
    required this.deltaPct,
    required this.sparkline,
  });

  final String artist;
  final int plays;
  final int activePlays;
  final int previousPlays;
  final double deltaPct;
  final List<int> sparkline;
}

class ArtistSkipStat {
  const ArtistSkipStat({
    required this.trackId,
    required this.title,
    required this.artist,
    required this.plays,
    required this.skips,
    required this.medianSkipMs,
  });

  final String trackId;
  final String title;
  final String artist;
  final int plays;
  final int skips;
  final int medianSkipMs;
}

class InsightsUnlock {
  const InsightsUnlock(this.unlocked, this.message);
  final bool unlocked;
  final String message;
}

class ListeningInsightsSnapshot {
  const ListeningInsightsSnapshot({
    required this.timeframe,
    required this.totalMs,
    required this.totalPlays,
    required this.fullListenPct,
    required this.dailyStreak,
    required this.uniqueArtists,
    required this.tasteRangeScore,
    required this.tasteTier,
    required this.tasteUnlock,
    required this.gini,
    required this.paretoTopCount,
    required this.paretoSharePct,
    required this.paretoLabel,
    required this.lorenzPoints,
    required this.innerCircleUnlock,
    required this.weightedCompletionPct,
    required this.medianSkipMs,
    required this.neverSkipped,
    required this.quickSkips,
    required this.fullListensUnlock,
    required this.flashObsessions,
    required this.alwaysInRotation,
    required this.phaseUnlock,
    required this.keeperRatePct,
    required this.keeperFiveRatePct,
    required this.keeperCohortSize,
    required this.keeperUnlock,
    required this.clockMatrix,
    required this.peakWindowLabel,
    required this.longestRunMs,
    required this.avgSessionTracks,
    required this.clockUnlock,
    required this.risingArtists,
    required this.coolingArtists,
    required this.riseUnlock,
    required this.eraCounts,
    required this.eraUnlock,
    required this.historySpanDays,
    required this.yearTaggedTracks,
  });

  final InsightsTimeframe timeframe;
  final int totalMs;
  final int totalPlays;
  final double fullListenPct;
  final int dailyStreak;
  final int uniqueArtists;
  final double tasteRangeScore;
  final String tasteTier;
  final InsightsUnlock tasteUnlock;
  final double gini;
  final int paretoTopCount;
  final double paretoSharePct;
  final String paretoLabel;
  final List<LorenzPoint> lorenzPoints;
  final InsightsUnlock innerCircleUnlock;
  final double weightedCompletionPct;
  final int? medianSkipMs;
  final List<ArtistSkipStat> neverSkipped;
  final List<ArtistSkipStat> quickSkips;
  final InsightsUnlock fullListensUnlock;
  final List<String> flashObsessions;
  final List<String> alwaysInRotation;
  final InsightsUnlock phaseUnlock;
  final double keeperRatePct;
  final double keeperFiveRatePct;
  final int keeperCohortSize;
  final InsightsUnlock keeperUnlock;
  final List<List<int>> clockMatrix;
  final String peakWindowLabel;
  final int longestRunMs;
  final double avgSessionTracks;
  final InsightsUnlock clockUnlock;
  final List<RankedArtist> risingArtists;
  final List<RankedArtist> coolingArtists;
  final InsightsUnlock riseUnlock;
  final Map<String, int> eraCounts;
  final InsightsUnlock eraUnlock;
  final int historySpanDays;
  final int yearTaggedTracks;
}

/// 100% local Listening Insights engine. Zero network calls, zero D1 cost.
class ListeningInsightsService {
  ListeningInsightsService(this._db);

  final AppDatabase _db;
  static const List<String> eraBuckets = <String>[
    '1970s',
    '1980s',
    '1990s',
    '2000s',
    '2010s',
    '2020s',
  ];

  Future<List<PlayEvent>> loadPlays() async {
    final events = <PlayEvent>[];
    try {
      final rows = await _db
          .customSelect('''
            SELECT h.id, h.track_id, h.played_at, h.played_ms,
                   h.played_duration_ms, h.track_duration_ms, h.was_skipped,
                   h.skip_position_ms, h.play_source, h.source_context,
                   h.release_year,
                   t.title AS track_title, t.artist AS track_artist,
                   t.duration_ms AS track_duration, t.source_id AS source_id
            FROM history h
            LEFT JOIN tracks t ON t.id = h.track_id
            ORDER BY h.played_at ASC, h.id ASC
          ''')
          .get();
      final yearMap = <String, int>{};
      try {
        final cacheRows = await _db
            .customSelect(
              'SELECT entity_key, release_year FROM release_year_cache '
              'WHERE release_year >= 1900 AND release_year <= 2029',
            )
            .get();
        for (final r in cacheRows) {
          yearMap[r.read<String>('entity_key')] = r.read<int>('release_year');
        }
      } catch (_) {}

      for (final row in rows) {
        final trackId = row.readNullable<String>('track_id') ?? '';
        final title = row.readNullable<String>('track_title') ?? 'Unknown Track';
        final artist =
            row.readNullable<String>('track_artist') ?? 'Unknown Artist';
        final sourceId = row.readNullable<String>('source_id') ?? '';
        int? releaseYear = row.readNullable<int>('release_year');
        releaseYear ??= yearMap[ReleaseYearCache.trackKey(trackId, sourceId)];
        releaseYear ??= yearMap['video:$sourceId'];
        final playedAt = _parseDate(row.data['played_at']);
        if (playedAt == null) continue;
        final playedMs =
            row.readNullable<int>('played_ms') ??
            row.readNullable<int>('played_duration_ms') ??
            0;
        final durationMs =
            row.readNullable<int>('track_duration_ms') ??
            row.readNullable<int>('track_duration') ??
            0;
        final skippedRaw = row.readNullable<int>('was_skipped') ?? 0;
        final skipPos = row.readNullable<int>('skip_position_ms');
        final context =
            row.readNullable<String>('source_context') ??
            row.readNullable<String>('play_source');
        events.add(
          PlayEvent(
            trackId: trackId,
            title: title,
            artist: artist,
            playedAt: playedAt,
            playedMs: playedMs,
            durationMs: durationMs,
            skipped: skippedRaw == 1,
            skipPositionMs: skipPos,
            sourceContext: _normalizeContext(context),
            releaseYear: releaseYear,
          ),
        );
      }
    } catch (_) {}
    return events;
  }

  Future<ListeningInsightsSnapshot> compute({
    InsightsTimeframe timeframe = InsightsTimeframe.d30,
    DateTime? now,
  }) async {
    final all = await loadPlays();
    return ListeningInsightsMath.compute(
      all,
      timeframe: timeframe,
      now: now ?? DateTime.now(),
    );
  }

  static DateTime? _parseDate(dynamic raw) {
    if (raw == null) return null;
    if (raw is DateTime) return raw;
    if (raw is int) {
      // Drift stores DateTime as unix seconds by default.
      final ms = raw.abs() < 100000000000 ? raw * 1000 : raw;
      return DateTime.fromMillisecondsSinceEpoch(ms);
    }
    if (raw is String) {
      final parsed = DateTime.tryParse(raw);
      if (parsed != null) return parsed;
      final asInt = int.tryParse(raw);
      if (asInt != null) {
        final ms = asInt.abs() < 100000000000 ? asInt * 1000 : asInt;
        return DateTime.fromMillisecondsSinceEpoch(ms);
      }
    }
    return null;
  }

  static String? _normalizeContext(String? raw) {
    if (raw == null) return null;
    final lower = raw.trim().toLowerCase();
    if (lower.isEmpty) return null;
    if (lower.contains('fresh')) return 'fresh_finds';
    if (lower.contains('radio')) return 'radio';
    if (lower.contains('playlist')) return 'playlist';
    if (lower.contains('search')) return 'search';
    if (lower.contains('library') || lower.contains('download')) {
      return 'library';
    }
    return 'other';
  }
}

class ListeningInsightsMath {
  static ListeningInsightsSnapshot compute(
    List<PlayEvent> allPlays, {
    required InsightsTimeframe timeframe,
    required DateTime now,
  }) {
    final cleanAll = allPlays.where((e) => e.isCountable).toList()
      ..sort((a, b) => a.playedAt.compareTo(b.playedAt));
    final DateTime? cutoff = timeframe.duration == null
        ? null
        : now.subtract(timeframe.duration!);
    final plays = cutoff == null
        ? cleanAll
        : cleanAll.where((e) => !e.playedAt.isBefore(cutoff)).toList();

    final totalMs = plays.fold<int>(0, (sum, e) => sum + e.playedMs);
    final totalPlays = plays.length;
    final fullListens = plays.where((e) => e.isFullListen).length;
    final fullListenPct = totalPlays == 0
        ? 0.0
        : (fullListens * 100.0 / totalPlays).clamp(0.0, 100.0);
    final dailyStreak = _dailyStreak(plays, now);

    final artistCounts = <String, int>{};
    for (final e in plays) {
      final a = e.artist.trim().isEmpty ? 'Unknown Artist' : e.artist.trim();
      artistCounts[a] = (artistCounts[a] ?? 0) + 1;
    }
    final uniqueArtists = artistCounts.length;
    final tasteScore = _normalizedShannonEntropy(artistCounts);
    final tasteTier = _tasteTier(tasteScore);
    final tasteUnlock = uniqueArtists >= 3
        ? const InsightsUnlock(true, '')
        : InsightsUnlock(
            false,
            'Unlocks with 3+ different artists ($uniqueArtists/3)',
          );

    final gini = _gini(artistCounts);
    final pareto = _pareto(artistCounts);
    final lorenz = _lorenzPoints(artistCounts);
    final innerUnlock = uniqueArtists >= 2
        ? const InsightsUnlock(true, '')
        : const InsightsUnlock(false, 'Unlocks with 2+ different artists');

    double weightedCompletion = 0.0;
    var weightedTotal = 0;
    var playedSum = 0;
    for (final e in plays) {
      final d = e.effectiveDurationMs;
      weightedTotal += d;
      playedSum += e.playedMs.clamp(0, d);
    }
    if (weightedTotal > 0) {
      weightedCompletion = (playedSum * 100.0 / weightedTotal).clamp(0.0, 100.0);
    }

    final skipMsValues = <int>[];
    for (final e in plays) {
      if (!e.skipped) continue;
      final pos = e.skipPositionMs ?? e.playedMs;
      if (pos >= 0) skipMsValues.add(pos);
    }
    skipMsValues.sort();
    final medianSkip = skipMsValues.isEmpty
        ? null
        : _medianInt(skipMsValues);

    final trackStats = <String, _TrackAgg>{};
    for (final e in plays) {
      final agg = trackStats.putIfAbsent(e.trackId, () => _TrackAgg(e));
      agg.plays.add(e);
    }
    final neverSkipped = <ArtistSkipStat>[];
    final quickSkips = <ArtistSkipStat>[];
    final minNeverPlays =
        timeframe == InsightsTimeframe.allTime ? 10 : 5;
    for (final agg in trackStats.values) {
      final skips = agg.plays.where((e) => e.skipped).toList();
      final skipsCount = skips.length;
      if (agg.plays.length >= minNeverPlays && skipsCount == 0) {
        neverSkipped.add(
          ArtistSkipStat(
            trackId: agg.sample.trackId,
            title: agg.sample.title,
            artist: agg.sample.artist,
            plays: agg.plays.length,
            skips: 0,
            medianSkipMs: 0,
          ),
        );
      }
      if (skipsCount > 0) {
        final vals = skips
            .map((e) => e.skipPositionMs ?? e.playedMs)
            .toList()
          ..sort();
        final med = _medianInt(vals);
        if (med <= 30000) {
          quickSkips.add(
            ArtistSkipStat(
              trackId: agg.sample.trackId,
              title: agg.sample.title,
              artist: agg.sample.artist,
              plays: agg.plays.length,
              skips: skipsCount,
              medianSkipMs: med,
            ),
          );
        }
      }
    }
    neverSkipped.sort((a, b) => b.plays.compareTo(a.plays));
    quickSkips.sort((a, b) => a.medianSkipMs.compareTo(b.medianSkipMs));
    final fullListensUnlock = totalPlays >= 3
        ? const InsightsUnlock(true, '')
        : const InsightsUnlock(false, 'Unlocks after 3 plays');

    final spanDays = cleanAll.isEmpty
        ? 0
        : now.difference(cleanAll.first.playedAt).inDays;
    final historySpanDays = spanDays < 0 ? 0 : spanDays;

    // Phase vs Forever
    final flash = <String>[];
    final steady = <String>[];
    final phaseUnlock = historySpanDays >= 14
        ? const InsightsUnlock(true, '')
        : InsightsUnlock(
            false,
            'Unlocks after 14 days of listening ($historySpanDays/14)',
          );
    if (phaseUnlock.unlocked) {
      for (final agg in trackStats.values) {
        final dates = agg.plays.map((e) => e.playedAt).toList()..sort();
        if (dates.length >= 3) {
          var bestStart = dates.first;
          var bestCount = 0;
          for (final start in dates) {
            final end = start.add(const Duration(days: 7));
            final count = dates
                .where((d) => !d.isBefore(start) && d.isBefore(end))
                .length;
            if (count > bestCount) {
              bestCount = count;
              bestStart = start;
            }
          }
          final burstEnd = bestStart.add(const Duration(days: 7));
          final last = dates.last;
          final concentrated = bestCount / dates.length >= 0.7;
          final droppedOff =
              !last.isAfter(burstEnd) &&
              burstEnd.isBefore(now.subtract(const Duration(days: 7)));
          if (bestCount >= 3 && concentrated && droppedOff) {
            flash.add(agg.sample.title);
          }
        }
        if (dates.length >= 4) {
          final weeks = dates
              .map((d) => _dayNumber(d) ~/ 7)
              .toSet();
          final span = dates.last.difference(dates.first).inDays;
          var maxGap = 0;
          for (var i = 1; i < dates.length; i++) {
            final gap = dates[i].difference(dates[i - 1]).inDays;
            if (gap > maxGap) maxGap = gap;
          }
          if (weeks.length >= 2 && span >= 14 && maxGap <= 21) {
            steady.add(agg.sample.title);
          }
        }
      }
    }

    // Keeper rate: first-ever plays landing inside the active window.
    final firstPlayByTrack = <String, PlayEvent>{};
    for (final e in cleanAll) {
      firstPlayByTrack.putIfAbsent(e.trackId, () => e);
    }
    final windowFirsts = firstPlayByTrack.values
        .where((e) => cutoff == null || !e.playedAt.isBefore(cutoff))
        .toList();
    var discovery = windowFirsts
        .where(
          (e) =>
              e.sourceContext == 'fresh_finds' || e.sourceContext == 'radio',
        )
        .toList();
    if (discovery.isEmpty) discovery = windowFirsts;
    final totalCountsAll = <String, int>{};
    for (final e in cleanAll) {
      totalCountsAll[e.trackId] = (totalCountsAll[e.trackId] ?? 0) + 1;
    }
    final reached2 = discovery
        .where((e) => (totalCountsAll[e.trackId] ?? 0) >= 2)
        .length;
    final reached5 = discovery
        .where((e) => (totalCountsAll[e.trackId] ?? 0) >= 5)
        .length;
    final keeperRate = discovery.isEmpty
        ? 0.0
        : (reached2 * 100.0 / discovery.length).clamp(0.0, 100.0);
    final keeperFiveRate = discovery.isEmpty
        ? 0.0
        : (reached5 * 100.0 / discovery.length).clamp(0.0, 100.0);
    final keeperUnlock = discovery.isNotEmpty
        ? const InsightsUnlock(true, '')
        : const InsightsUnlock(
            false,
            'Unlocks after discovering tracks from Fresh Finds or Radio',
          );

    // Listening clock 7x24 (Mon=0..Sun=6).
    final clock = List<List<int>>.generate(
      7,
      (_) => List<int>.filled(24, 0),
    );
    for (final e in plays) {
      final day = e.playedAt.weekday - 1;
      final hour = e.playedAt.hour.clamp(0, 23);
      clock[day][hour] += 1;
    }
    var bestWindowStart = 0;
    var bestWindowCount = -1;
    for (var h = 0; h < 24; h++) {
      var count = 0;
      for (var d = 0; d < 7; d++) {
        count += clock[d][h] + clock[d][(h + 1) % 24];
      }
      if (count > bestWindowCount) {
        bestWindowCount = count;
        bestWindowStart = h;
      }
    }
    final peakWindow = totalPlays == 0
        ? '—'
        : '${_hourLabel(bestWindowStart)} – ${_hourLabel((bestWindowStart + 2) % 24)}';

    // Sessions: gaps <= 10 min.
    var longestRunMs = 0;
    var sessionCount = 0;
    if (plays.isNotEmpty) {
      final sorted = List<PlayEvent>.from(plays)
        ..sort((a, b) => a.playedAt.compareTo(b.playedAt));
      var sessionStart = sorted.first.playedAt;
      var sessionEnd = sorted.first.playedAt.add(
        Duration(milliseconds: sorted.first.playedMs.clamp(0, 86400000)),
      );
      sessionCount = 1;
      for (var i = 1; i < sorted.length; i++) {
        final e = sorted[i];
        final prevEnd = sessionEnd;
        if (e.playedAt.difference(prevEnd) > const Duration(minutes: 10)) {
          final dur = sessionEnd.difference(sessionStart).inMilliseconds;
          if (dur > longestRunMs) longestRunMs = dur;
          sessionStart = e.playedAt;
          sessionEnd = e.playedAt.add(
            Duration(milliseconds: e.playedMs.clamp(0, 86400000)),
          );
          sessionCount++;
        } else {
          final end = e.playedAt.add(
            Duration(milliseconds: e.playedMs.clamp(0, 86400000)),
          );
          if (end.isAfter(sessionEnd)) sessionEnd = end;
        }
      }
      final dur = sessionEnd.difference(sessionStart).inMilliseconds;
      if (dur > longestRunMs) longestRunMs = dur;
    }
    final avgSessionTracks = sessionCount == 0
        ? 0.0
        : totalPlays / sessionCount;
    final clockUnlock = totalPlays > 0
        ? const InsightsUnlock(true, '')
        : const InsightsUnlock(false, 'Unlocks after your first play');

    // On the Rise: active vs preceding equal window.
    final riseUnlock = historySpanDays >= 14
        ? const InsightsUnlock(true, '')
        : InsightsUnlock(
            false,
            'Unlocks after 14 days of listening ($historySpanDays/14)',
          );
    final rising = <RankedArtist>[];
    final cooling = <RankedArtist>[];
    if (riseUnlock.unlocked) {
      Duration compareSpan;
      DateTime activeStart;
      if (timeframe.duration != null) {
        compareSpan = timeframe.duration!;
        activeStart = now.subtract(compareSpan);
      } else {
        final earliest = cleanAll.first.playedAt;
        var span = now.difference(earliest);
        if (span < const Duration(days: 7)) span = const Duration(days: 7);
        compareSpan = span;
        activeStart = now.subtract(compareSpan);
      }
      final prevStart = activeStart.subtract(compareSpan);
      final activeCounts = <String, int>{};
      final prevCounts = <String, int>{};
      for (final e in cleanAll) {
        final artist = e.artist.trim().isEmpty
            ? 'Unknown Artist'
            : e.artist.trim();
        if (!e.playedAt.isBefore(activeStart) && !e.playedAt.isAfter(now)) {
          activeCounts[artist] = (activeCounts[artist] ?? 0) + 1;
        } else if (!e.playedAt.isBefore(prevStart) &&
            e.playedAt.isBefore(activeStart)) {
          prevCounts[artist] = (prevCounts[artist] ?? 0) + 1;
        }
      }
      for (final entry in activeCounts.entries) {
        final active = entry.value;
        final prev = prevCounts[entry.key] ?? 0;
        final delta = prev == 0
            ? 100.0
            : ((active - prev) * 100.0 / prev);
        final spark = _sparkline(
          cleanAll.where((e) => e.artist.trim() == entry.key),
          activeStart,
          now,
        );
        final ranked = RankedArtist(
          artist: entry.key,
          plays: active,
          activePlays: active,
          previousPlays: prev,
          deltaPct: delta,
          sparkline: spark,
        );
        if (active > prev) {
          rising.add(ranked);
        } else if (active < prev && prev > 0) {
          cooling.add(ranked);
        }
      }
      rising.sort((a, b) => b.deltaPct.compareTo(a.deltaPct));
      cooling.sort((a, b) => a.deltaPct.compareTo(b.deltaPct));
    }

    // Your Eras decades.
    final eraCounts = <String, int>{for (final b in ListeningInsightsService.eraBuckets) b: 0};
    final taggedTracks = <String>{};
    for (final e in plays) {
      final y = e.releaseYear;
      if (y == null || y < 1900 || y > 2029) continue;
      taggedTracks.add(e.trackId);
      final decade = '${(y ~/ 10) * 10}s';
      if (eraCounts.containsKey(decade)) {
        eraCounts[decade] = eraCounts[decade]! + 1;
      }
    }
    final yearTaggedTracks = taggedTracks.length;
    final eraUnlock = yearTaggedTracks >= 5
        ? const InsightsUnlock(true, '')
        : InsightsUnlock(
            false,
            'Unlocks with 5+ year-tagged tracks ($yearTaggedTracks/5)',
          );

    return ListeningInsightsSnapshot(
      timeframe: timeframe,
      totalMs: totalMs,
      totalPlays: totalPlays,
      fullListenPct: fullListenPct,
      dailyStreak: dailyStreak,
      uniqueArtists: uniqueArtists,
      tasteRangeScore: tasteScore,
      tasteTier: tasteTier,
      tasteUnlock: tasteUnlock,
      gini: gini,
      paretoTopCount: pareto.$1,
      paretoSharePct: pareto.$2,
      paretoLabel:
          'Top ${pareto.$1} artists = ${pareto.$2.toStringAsFixed(0)}% of your time',
      lorenzPoints: lorenz,
      innerCircleUnlock: innerUnlock,
      weightedCompletionPct: weightedCompletion,
      medianSkipMs: medianSkip,
      neverSkipped: neverSkipped.take(5).toList(growable: false),
      quickSkips: quickSkips.take(5).toList(growable: false),
      fullListensUnlock: fullListensUnlock,
      flashObsessions: flash.take(6).toList(growable: false),
      alwaysInRotation: steady.take(6).toList(growable: false),
      phaseUnlock: phaseUnlock,
      keeperRatePct: keeperRate,
      keeperFiveRatePct: keeperFiveRate,
      keeperCohortSize: discovery.length,
      keeperUnlock: keeperUnlock,
      clockMatrix: clock,
      peakWindowLabel: peakWindow,
      longestRunMs: longestRunMs,
      avgSessionTracks: avgSessionTracks,
      clockUnlock: clockUnlock,
      risingArtists: rising.take(5).toList(growable: false),
      coolingArtists: cooling.take(5).toList(growable: false),
      riseUnlock: riseUnlock,
      eraCounts: eraCounts,
      eraUnlock: eraUnlock,
      historySpanDays: historySpanDays,
      yearTaggedTracks: yearTaggedTracks,
    );
  }

  static double _normalizedShannonEntropy(Map<String, int> counts) {
    final total = counts.values.fold<int>(0, (a, b) => a + b);
    final n = counts.length;
    if (total <= 0 || n < 2) return 0.0;
    var h = 0.0;
    for (final c in counts.values) {
      if (c <= 0) continue;
      final p = c / total;
      h -= p * math.log(p);
    }
    final score = (h / math.log(n)) * 100.0;
    return score.clamp(0.0, 100.0);
  }

  static String _tasteTier(double score) {
    if (score < 35) return 'Loyalist';
    if (score < 60) return 'Focused';
    if (score < 80) return 'Balanced';
    return 'Explorer';
  }

  static double _gini(Map<String, int> counts) {
    final values = counts.values.map((e) => e.toDouble()).toList()..sort();
    final n = values.length;
    final total = values.fold<double>(0, (a, b) => a + b);
    if (n <= 1 || total <= 0) return 0.0;
    var weighted = 0.0;
    for (var i = 0; i < n; i++) {
      weighted += (i + 1) * values[i];
    }
    final g = (2 * weighted) / (n * total) - (n + 1) / n;
    return g.clamp(0.0, 1.0);
  }

  static (int, double) _pareto(Map<String, int> counts) {
    if (counts.isEmpty) return (0, 0.0);
    final values = counts.values.toList()..sort((a, b) => b.compareTo(a));
    final total = values.fold<int>(0, (a, b) => a + b);
    if (total <= 0) return (0, 0.0);
    var running = 0;
    var top = 0;
    for (var i = 0; i < values.length; i++) {
      running += values[i];
      top = i + 1;
      if (running / total >= 0.8) break;
    }
    return (top, (running * 100.0 / total).clamp(0.0, 100.0));
  }

  static List<LorenzPoint> _lorenzPoints(Map<String, int> counts) {
    final values = counts.values.toList()..sort();
    final n = values.length;
    final total = values.fold<int>(0, (a, b) => a + b);
    final points = <LorenzPoint>[const LorenzPoint(0, 0)];
    if (n == 0 || total <= 0) {
      points.add(const LorenzPoint(1, 1));
      return points;
    }
    var cumulative = 0;
    for (var i = 0; i < n; i++) {
      cumulative += values[i];
      points.add(
        LorenzPoint(
          (i + 1) / n,
          (cumulative / total).clamp(0.0, 1.0),
        ),
      );
    }
    return points;
  }

  static int _dailyStreak(List<PlayEvent> plays, DateTime now) {
    if (plays.isEmpty) return 0;
    final days = <int>{for (final e in plays) _dayNumber(e.playedAt)};
    final today = _dayNumber(now);
    var cursor = today;
    if (!days.contains(today)) {
      if (!days.contains(today - 1)) return 0;
      cursor = today - 1;
    }
    var streak = 0;
    while (days.contains(cursor)) {
      streak++;
      cursor--;
    }
    return streak;
  }

  static int _dayNumber(DateTime d) =>
      DateTime.utc(d.year, d.month, d.day).millisecondsSinceEpoch ~/
      Duration.millisecondsPerDay;

  static int _medianInt(List<int> sorted) {
    final n = sorted.length;
    if (n == 0) return 0;
    if (n.isOdd) return sorted[n ~/ 2];
    return ((sorted[n ~/ 2 - 1] + sorted[n ~/ 2]) / 2).round();
  }

  static String _hourLabel(int hour) {
    final h = hour % 24;
    final period = h < 12 ? 'AM' : 'PM';
    final h12 = h % 12 == 0 ? 12 : h % 12;
    return '$h12 $period';
  }

  static List<int> _sparkline(
    Iterable<PlayEvent> events,
    DateTime start,
    DateTime end,
  ) {
    final list = events.toList();
    if (list.isEmpty) return const [0, 0, 0, 0];
    final span = end.difference(start).inMilliseconds;
    final buckets = 6;
    final out = List<int>.filled(buckets, 0);
    final denom = span <= 0 ? 1 : span;
    for (final e in list) {
      final ratio = e.playedAt.difference(start).inMilliseconds / denom;
      final idx = (ratio * buckets).floor().clamp(0, buckets - 1);
      out[idx]++;
    }
    return out;
  }
}

class _TrackAgg {
  _TrackAgg(this.sample);
  final PlayEvent sample;
  final List<PlayEvent> plays = <PlayEvent>[];
}
