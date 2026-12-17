import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../audio/audio_providers.dart';
import '../../data/db/app_database.dart';
import '../../data/models/track.dart';

enum WrappedEditionKind { h1, annual }

class WrappedEdition {
  const WrappedEdition({
    required this.key,
    required this.label,
    required this.shortLabel,
    required this.kind,
    required this.year,
    required this.startMs,
    required this.endMs,
    required this.playlistTitle,
  });

  final String key;
  final String label;
  final String shortLabel;
  final WrappedEditionKind kind;
  final int year;
  final int startMs;
  final int endMs;
  final String playlistTitle;
}

class WrappedArtistStat {
  const WrappedArtistStat({
    required this.name,
    required this.plays,
    required this.minutesStreamed,
    this.artworkUrl,
    required this.sharePercent,
  });

  final String name;
  final int plays;
  final int minutesStreamed;
  final String? artworkUrl;
  final int sharePercent;
}

class WrappedTrackStat {
  const WrappedTrackStat({
    required this.track,
    required this.plays,
    required this.minutesStreamed,
  });

  final Track track;
  final int plays;
  final int minutesStreamed;
}

class WrappedReport {
  const WrappedReport({
    required this.edition,
    required this.isPreviewLive,
    required this.totalMinutes,
    required this.totalHours,
    required this.totalTracks,
    required this.totalPlays,
    required this.longestStreakDays,
    required this.topTracks,
    required this.biggestObsession,
    required this.topArtists,
    required this.topLanguage,
    required this.peakWindow,
    required this.offlineSharePercent,
    required this.wavelengthSessions,
    required this.personaTitle,
    required this.personaDescription,
    required this.wrappedPlaylist,
  });

  final WrappedEdition edition;
  final bool isPreviewLive;
  final int totalMinutes;
  final String totalHours;
  final int totalTracks;
  final int totalPlays;
  final int longestStreakDays;
  final List<WrappedTrackStat> topTracks;
  final ({Track track, int playsInSevenDays})? biggestObsession;
  final List<WrappedArtistStat> topArtists;
  final String topLanguage;
  final String peakWindow;
  final int offlineSharePercent;
  final int wavelengthSessions;
  final String personaTitle;
  final String personaDescription;
  final List<Track> wrappedPlaylist;
}

abstract final class WrappedEngine {
  static const int minPlaysPerEdition = 5;

  static String formatDisplayLanguage(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return 'Multi-Genre';
    return trimmed
        .split(RegExp(r'\s+'))
        .where((w) => w.isNotEmpty)
        .map((word) {
          final hyphenParts = word.split('-').where((p) => p.isNotEmpty).map((p) {
            final lower = p.toLowerCase();
            return lower[0].toUpperCase() + lower.substring(1);
          });
          return hyphenParts.join('-');
        })
        .join(' ');
  }

  static WrappedEdition createEdition(int year, WrappedEditionKind kind) {
    if (kind == WrappedEditionKind.h1) {
      return WrappedEdition(
        key: '$year-h1',
        label: 'Mid-Year $year (Jan – Jun)',
        shortLabel: 'Mid-Year $year',
        kind: WrappedEditionKind.h1,
        year: year,
        startMs: DateTime.utc(year, 1, 1).millisecondsSinceEpoch,
        endMs: DateTime.utc(year, 6, 30, 23, 59, 59, 999).millisecondsSinceEpoch,
        playlistTitle: 'MELØ Wrapped · Mid-Year $year',
      );
    }
    return WrappedEdition(
      key: '$year-annual',
      label: 'Year-End $year (Jan – Dec)',
      shortLabel: '$year Wrapped',
      kind: WrappedEditionKind.annual,
      year: year,
      startMs: DateTime.utc(year, 1, 1).millisecondsSinceEpoch,
      endMs: DateTime.utc(year, 12, 31, 23, 59, 59, 999).millisecondsSinceEpoch,
      playlistTitle: 'MELØ Wrapped · $year',
    );
  }

  static WrappedEdition currentActiveEdition([DateTime? now]) {
    final dt = (now ?? DateTime.now()).toUtc();
    return dt.month <= 6
        ? createEdition(dt.year, WrappedEditionKind.h1)
        : createEdition(dt.year, WrappedEditionKind.annual);
  }

  static WrappedEdition editionFromKey(String key, [DateTime? now]) {
    final match = RegExp(r'^(\d{4})-(h1|annual)$').firstMatch(key.trim());
    if (match != null) {
      final year = int.tryParse(match.group(1)!) ?? DateTime.now().year;
      final kind = match.group(2) == 'h1'
          ? WrappedEditionKind.h1
          : WrappedEditionKind.annual;
      return createEdition(year, kind);
    }
    return currentActiveEdition(now);
  }

  static List<WrappedEdition> computeEarnedEditions(
    List<int> rawHistoryTimestamps, {
    DateTime? now,
  }) {
    final nowUtc = (now ?? DateTime.now()).toUtc();
    final normalizedMs = <int>[];
    final years = <int>{};
    for (final raw in rawHistoryTimestamps) {
      if (raw <= 0) continue;
      final tsMs = raw < 100000000000 ? raw * 1000 : raw;
      normalizedMs.add(tsMs);
      years.add(DateTime.fromMillisecondsSinceEpoch(tsMs, isUtc: true).year);
    }

    final sortedYears = years.toList()..sort((a, b) => b.compareTo(a));
    final out = <WrappedEdition>[];
    for (final year in sortedYears) {
      final annual = createEdition(year, WrappedEditionKind.annual);
      final annualUnlockDate = DateTime.utc(year, 12, 15);
      if (!nowUtc.isBefore(annualUnlockDate)) {
        final annualCount = normalizedMs
            .where((ts) => ts >= annual.startMs && ts <= annual.endMs)
            .length;
        if (annualCount >= minPlaysPerEdition) {
          out.add(annual);
        }
      }

      final h1 = createEdition(year, WrappedEditionKind.h1);
      final h1UnlockDate = DateTime.utc(year, 6, 25);
      if (!nowUtc.isBefore(h1UnlockDate)) {
        final h1Count = normalizedMs
            .where((ts) => ts >= h1.startMs && ts <= h1.endMs)
            .length;
        if (h1Count >= minPlaysPerEdition) {
          out.add(h1);
        }
      }
    }
    return out;
  }

  static Future<List<WrappedEdition>> earnedEditions(
    AppDatabase db, {
    DateTime? now,
  }) async {
    final rows = await db
        .customSelect('SELECT played_at FROM history')
        .get();
    final timestamps = rows.map((r) => r.read<int>('played_at')).toList();
    return computeEarnedEditions(timestamps, now: now);
  }

  static WrappedEdition? seasonalBannerEdition([DateTime? now]) {
    final dt = (now ?? DateTime.now()).toUtc();
    if ((dt.month == 6 && dt.day >= 15) || (dt.month == 7 && dt.day <= 15)) {
      return createEdition(dt.year, WrappedEditionKind.h1);
    }
    if (dt.month == 12) {
      return createEdition(dt.year, WrappedEditionKind.annual);
    }
    if (dt.month == 1 && dt.day <= 15) {
      return createEdition(dt.year - 1, WrappedEditionKind.annual);
    }
    return null;
  }

  static int computeLongestStreakDays(List<int> timestampsMs) {
    final days = timestampsMs
        .where((ts) => ts > 0)
        .map((ts) {
          final d = DateTime.fromMillisecondsSinceEpoch(ts);
          return DateTime.utc(d.year, d.month, d.day).millisecondsSinceEpoch ~/
              86400000;
        })
        .toSet()
        .toList()
      ..sort();
    if (days.isEmpty) return 0;
    var best = 1;
    var cur = 1;
    for (var i = 1; i < days.length; i++) {
      if (days[i] == days[i - 1] + 1) {
        cur += 1;
        if (cur > best) best = cur;
      } else {
        cur = 1;
      }
    }
    return best;
  }

  static Future<WrappedReport> buildReport(
    AppDatabase db, {
    required WrappedEdition edition,
    bool isPreviewLive = true,
  }) async {
    final historyRows = await db.customSelect(
      '''
      SELECT h.track_id, h.played_at, h.played_duration_ms,
             t.title, t.artist, t.album, t.duration_ms, t.artwork_url, t.source, t.source_id
      FROM history h
      INNER JOIN tracks t ON t.id = h.track_id
      ORDER BY h.played_at DESC
      LIMIT 1000
      ''',
    ).get();

    final favTracks = await db.libraryDao.getFavoritesList();
    final downloadCountRow = await db
        .customSelect("SELECT COUNT(*) AS cnt FROM downloads WHERE status = 'completed'")
        .getSingle();
    final offlineCount = downloadCountRow.read<int>('cnt');

    final tasteRow = await db
        .customSelect('SELECT languages_json, seed_artists_json FROM user_taste_profile WHERE id = 1')
        .getSingleOrNull();
    var languages = <String>[];
    if (tasteRow != null) {
      try {
        final raw = jsonDecode(tasteRow.read<String>('languages_json'));
        if (raw is List) languages = raw.map((e) => e.toString()).toList();
      } catch (_) {}
    }

    final wavelengthRaw = await db.settingsDao.getSetting('melo_wavelength_sessions_count');
    final wavelengthSessions = int.tryParse(wavelengthRaw ?? '') ?? 0;

    final parsedEvents = <({Track track, int playedAtMs, int playedMs})>[];
    for (final row in historyRows) {
      final rawTs = row.read<int>('played_at');
      final tsMs = rawTs < 100000000000 ? rawTs * 1000 : rawTs;
      final track = Track(
        id: row.read<String>('track_id'),
        title: row.read<String>('title'),
        artist: row.read<String>('artist'),
        album: row.readNullable<String>('album'),
        durationMs: row.read<int>('duration_ms'),
        artworkUrl: row.readNullable<String>('artwork_url'),
        source: row.read<String>('source'),
        sourceId: row.read<String>('source_id'),
      );
      parsedEvents.add((
        track: track,
        playedAtMs: tsMs,
        playedMs: row.read<int>('played_duration_ms'),
      ));
    }

    final windowed = parsedEvents
        .where((e) => e.playedAtMs >= edition.startMs && e.playedAtMs <= edition.endMs)
        .toList();
    final scoped = windowed.isNotEmpty
        ? windowed
        : (isPreviewLive ? parsedEvents : const []);

    final trackAgg = <String, ({Track track, int plays, int ms, List<int> tsList})>{};
    final artistAgg = <String, ({String name, int plays, int ms, String? art})>{};
    final timestamps = <int>[];
    final hourBuckets = <String, int>{
      'Late Night': 0,
      'Morning': 0,
      'Afternoon': 0,
      'Evening': 0,
    };

    for (final ev in scoped) {
      timestamps.add(ev.playedAtMs);
      final hour = DateTime.fromMillisecondsSinceEpoch(ev.playedAtMs).hour;
      if (hour < 5) {
        hourBuckets['Late Night'] = (hourBuckets['Late Night'] ?? 0) + 1;
      } else if (hour < 12) {
        hourBuckets['Morning'] = (hourBuckets['Morning'] ?? 0) + 1;
      } else if (hour < 17) {
        hourBuckets['Afternoon'] = (hourBuckets['Afternoon'] ?? 0) + 1;
      } else {
        hourBuckets['Evening'] = (hourBuckets['Evening'] ?? 0) + 1;
      }

      final int ms = ev.playedMs > 5000
          ? ev.playedMs
          : (ev.track.durationMs > 10000 ? ev.track.durationMs : 195000);
      final prev = trackAgg[ev.track.id];
      if (prev == null) {
        trackAgg[ev.track.id] = (
          track: ev.track,
          plays: 1,
          ms: ms,
          tsList: [ev.playedAtMs],
        );
      } else {
        trackAgg[ev.track.id] = (
          track: prev.track.artworkUrl != null ? prev.track : ev.track,
          plays: prev.plays + 1,
          ms: prev.ms + ms,
          tsList: [...prev.tsList, ev.playedAtMs],
        );
      }

      final primaryArtist = ev.track.artist.split(RegExp(r'[,/&]')).first.trim();
      final aKey = primaryArtist.toLowerCase();
      final prevArtist = artistAgg[aKey];
      if (prevArtist == null) {
        artistAgg[aKey] = (
          name: primaryArtist.isEmpty ? 'Unknown Artist' : primaryArtist,
          plays: 1,
          ms: ms,
          art: ev.track.artworkUrl,
        );
      } else {
        artistAgg[aKey] = (
          name: prevArtist.name,
          plays: prevArtist.plays + 1,
          ms: prevArtist.ms + ms,
          art: prevArtist.art ?? ev.track.artworkUrl,
        );
      }
    }

    final totalMs = trackAgg.values.fold<int>(0, (s, e) => s + e.ms);
    final totalPlays = trackAgg.values.fold<int>(0, (s, e) => s + e.plays);
    final totalMinutes = (totalMs / 60000).round();
    final totalHours = (totalMinutes / 60).toStringAsFixed(1);

    final sortedTracks = trackAgg.values.toList()
      ..sort((a, b) => b.ms.compareTo(a.ms));
    final topTracks = sortedTracks
        .take(5)
        .map(
          (e) => WrappedTrackStat(
            track: e.track,
            plays: e.plays,
            minutesStreamed: (e.ms / 60000).round().clamp(1, 999999),
          ),
        )
        .toList();

    ({Track track, int playsInSevenDays})? biggestObsession;
    const sevenDaysMs = 7 * 86400 * 1000;
    for (final entry in trackAgg.values) {
      final sortedTs = [...entry.tsList]..sort();
      var maxWin = 1;
      var left = 0;
      for (var right = 0; right < sortedTs.length; right++) {
        while (sortedTs[right] - sortedTs[left] > sevenDaysMs) {
          left++;
        }
        final span = right - left + 1;
        if (span > maxWin) maxWin = span;
      }
      if (biggestObsession == null || maxWin > biggestObsession.playsInSevenDays) {
        biggestObsession = (track: entry.track, playsInSevenDays: maxWin);
      }
    }

    final totalArtistPlays = totalPlays > 0 ? totalPlays : 1;
    final sortedArtists = artistAgg.values.toList()
      ..sort((a, b) => b.ms.compareTo(a.ms));
    final topArtists = sortedArtists
        .take(5)
        .map(
          (a) => WrappedArtistStat(
            name: a.name,
            plays: a.plays,
            minutesStreamed: (a.ms / 60000).round().clamp(1, 999999),
            artworkUrl: a.art,
            sharePercent: ((a.plays / totalArtistPlays) * 100).round().clamp(1, 100),
          ),
        )
        .toList();

    final peakWindow = (hourBuckets.entries.toList()
          ..sort((a, b) => b.value.compareTo(a.value)))
        .first
        .key;

    final persona = _resolvePersona(
      totalMinutes: totalMinutes,
      totalPlays: totalPlays,
      peakWindow: peakWindow,
      topArtistName: topArtists.isNotEmpty ? topArtists.first.name : null,
      topArtistShare: topArtists.isNotEmpty ? topArtists.first.sharePercent : 0,
    );

    final playlist = <Track>[];
    final seenIds = <String>{};
    for (final tr in [...sortedTracks.map((e) => e.track), ...favTracks]) {
      if (playlist.length >= 30) break;
      if (seenIds.add(tr.id)) playlist.add(tr);
    }

    final denom = trackAgg.isNotEmpty ? trackAgg.length : 1;
    final offlineShare = ((offlineCount / denom) * 100).round().clamp(0, 100);

    return WrappedReport(
      edition: edition,
      isPreviewLive: isPreviewLive,
      totalMinutes: totalMinutes,
      totalHours: totalHours,
      totalTracks: trackAgg.length,
      totalPlays: totalPlays,
      longestStreakDays: computeLongestStreakDays(timestamps),
      topTracks: topTracks,
      biggestObsession: biggestObsession,
      topArtists: topArtists,
      topLanguage: languages.isNotEmpty
          ? formatDisplayLanguage(languages.first)
          : 'Multi-Genre',
      peakWindow: peakWindow,
      offlineSharePercent: offlineShare,
      wavelengthSessions: wavelengthSessions,
      personaTitle: persona.title,
      personaDescription: persona.description,
      wrappedPlaylist: playlist,
    );
  }

  static ({String title, String description}) _resolvePersona({
    required int totalMinutes,
    required int totalPlays,
    required String peakWindow,
    String? topArtistName,
    required int topArtistShare,
  }) {
    if (topArtistName != null && topArtistShare >= 40 && totalPlays >= 5) {
      return (
        title: 'The Loyal Devotee',
        description:
            '$topArtistName defined this era for you — unmistakable loyalty.',
      );
    }
    if (peakWindow == 'Late Night') {
      return (
        title: 'The Midnight Cartographer',
        description:
            'Your finest sessions unfold after midnight when the world slows down.',
      );
    }
    if (totalMinutes >= 600) {
      return (
        title: 'The Marathon Listener',
        description:
            'Music scores every chapter of your week without skipping a beat.',
      );
    }
    return (
      title: 'The Sonic Sommelier',
      description:
          'Refined instincts across moods, eras, and unexpected deep cuts.',
    );
  }
}

final wrappedEditionsProvider = FutureProvider<List<WrappedEdition>>((ref) async {
  final db = ref.watch(appDatabaseProvider);
  return WrappedEngine.earnedEditions(db);
});

final wrappedReportProvider =
    FutureProvider.family<WrappedReport, String>((ref, editionKey) async {
      final db = ref.watch(appDatabaseProvider);
      final selected = WrappedEngine.editionFromKey(editionKey);
      return WrappedEngine.buildReport(db, edition: selected);
    });
