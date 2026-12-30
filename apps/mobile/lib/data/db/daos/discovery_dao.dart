import 'dart:convert';

import 'package:drift/drift.dart';

import '../../../core/utils/track_normalization.dart';
import '../../models/track.dart';
import '../app_database.dart';

/// Cached artist language distribution backing Layer 3 of the Discovery
/// Language Guard so bilingual Indian indie/DHH artists are never hard-locked.
class ArtistLanguageStats {
  const ArtistLanguageStats({
    required this.artistKey,
    this.hindiCount = 0,
    this.hinglishCount = 0,
    this.englishCount = 0,
    this.punjabiCount = 0,
    this.instrumentalCount = 0,
    this.isBilingual = false,
    this.updatedAtMs = 0,
  });

  final String artistKey;
  final int hindiCount;
  final int hinglishCount;
  final int englishCount;
  final int punjabiCount;
  final int instrumentalCount;
  final bool isBilingual;
  final int updatedAtMs;

  int get totalCount =>
      hindiCount + hinglishCount + englishCount + punjabiCount + instrumentalCount;
}

/// Persisted Weekly Fresh Crate entry with its transparent monochrome reason tag.
class WeeklyFreshCrateEntry {
  const WeeklyFreshCrateEntry({
    required this.track,
    required this.reasonTag,
    required this.position,
    required this.generatedAtMs,
  });

  final Track track;
  final String reasonTag;
  final int position;
  final int generatedAtMs;
}

/// Local-only Discovery Paradise DAO (zero cloud/D1 cost, zero codegen needed).
class DiscoveryDao {
  DiscoveryDao(this._db);

  final AppDatabase _db;

  /// Unions `history`, `favorites`, `playlist_tracks`, and `discovery_dismissed`
  /// into canonical keys (`canonicalTrackLookupKey`) and raw `trackId`s for 100%
  /// genuine local Unheard filtering.
  Future<({Set<String> normalizedKeys, Set<String> trackIds})>
  getHeardNormalizedKeys() async {
    final keys = <String>{};
    final ids = <String>{};

    void addRow(String id, String? title, String? artist) {
      if (id.isNotEmpty) ids.add(id);
      final k = canonicalTrackLookupKey(title, artist);
      if (k.isNotEmpty) keys.add(k);
    }

    try {
      final histRows = await _db
          .customSelect(
            'SELECT DISTINCT t.id, t.title, t.artist '
            'FROM history h INNER JOIN tracks t ON t.id = h.track_id;',
          )
          .get();
      for (final r in histRows) {
        addRow(
          r.read<String>('id'),
          r.readNullable<String>('title'),
          r.readNullable<String>('artist'),
        );
      }
    } catch (_) {}

    try {
      final favRows = await _db
          .customSelect(
            'SELECT DISTINCT t.id, t.title, t.artist '
            'FROM favorites f INNER JOIN tracks t ON t.id = f.track_id;',
          )
          .get();
      for (final r in favRows) {
        addRow(
          r.read<String>('id'),
          r.readNullable<String>('title'),
          r.readNullable<String>('artist'),
        );
      }
    } catch (_) {}

    try {
      final plRows = await _db
          .customSelect(
            'SELECT DISTINCT t.id, t.title, t.artist '
            'FROM playlist_tracks p INNER JOIN tracks t ON t.id = p.track_id;',
          )
          .get();
      for (final r in plRows) {
        addRow(
          r.read<String>('id'),
          r.readNullable<String>('title'),
          r.readNullable<String>('artist'),
        );
      }
    } catch (_) {}

    try {
      final dismissedRows = await _db
          .customSelect(
            'SELECT track_id, normalized_key FROM discovery_dismissed;',
          )
          .get();
      for (final r in dismissedRows) {
        final tid = r.read<String>('track_id');
        final norm = r.read<String>('normalized_key');
        if (tid.isNotEmpty) ids.add(tid);
        if (norm.isNotEmpty) keys.add(norm);
      }
    } catch (_) {}

    return (normalizedKeys: keys, trackIds: ids);
  }

  /// Permanently suppresses [track] from all discovery feeds (`dismissed` or
  /// `wrong_language`).
  Future<void> dismissTrack(
    Track track, {
    required String reason,
  }) async {
    final normKey = canonicalTrackLookupKey(track.title, track.artist);
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    try {
      await _db.customStatement(
        'INSERT OR REPLACE INTO discovery_dismissed '
        '(track_id, normalized_key, artist_name, reason, created_at) '
        'VALUES (?, ?, ?, ?, ?);',
        [track.id, normKey, track.artist, reason, nowMs],
      );
    } catch (_) {}
  }

  /// Returns cached language counts for [artistName] keyed by canonical artist.
  Future<ArtistLanguageStats?> getArtistLanguageStats(String artistName) async {
    final key = canonicalArtistKey(artistName);
    if (key.isEmpty) return null;
    try {
      final row = await _db
          .customSelect(
            'SELECT artist_key, hindi_count, hinglish_count, english_count, '
            'punjabi_count, instrumental_count, is_bilingual, updated_at '
            'FROM discovery_artist_languages WHERE artist_key = ? LIMIT 1;',
            variables: [Variable.withString(key)],
          )
          .getSingleOrNull();
      if (row == null) return null;
      return ArtistLanguageStats(
        artistKey: row.read<String>('artist_key'),
        hindiCount: row.readNullable<int>('hindi_count') ?? 0,
        hinglishCount: row.readNullable<int>('hinglish_count') ?? 0,
        englishCount: row.readNullable<int>('english_count') ?? 0,
        punjabiCount: row.readNullable<int>('punjabi_count') ?? 0,
        instrumentalCount: row.readNullable<int>('instrumental_count') ?? 0,
        isBilingual: (row.readNullable<int>('is_bilingual') ?? 0) == 1,
        updatedAtMs: row.readNullable<int>('updated_at') ?? 0,
      );
    } catch (_) {
      return null;
    }
  }

  /// Increments the detected language bucket for [artistName] and marks
  /// `is_bilingual = 1` automatically when multiple language families appear.
  Future<void> recordArtistLanguageObservation({
    required String artistName,
    required String languageClassName,
  }) async {
    final key = canonicalArtistKey(artistName);
    if (key.isEmpty) return;
    final prev =
        await getArtistLanguageStats(artistName) ??
        ArtistLanguageStats(artistKey: key);

    var hindi = prev.hindiCount;
    var hinglish = prev.hinglishCount;
    var english = prev.englishCount;
    var punjabi = prev.punjabiCount;
    var instrumental = prev.instrumentalCount;

    switch (languageClassName) {
      case 'hindi':
        hindi++;
        break;
      case 'hinglish':
        hinglish++;
        break;
      case 'english':
        english++;
        break;
      case 'punjabi':
      case 'punjabiMixed':
        punjabi++;
        break;
      case 'instrumental':
        instrumental++;
        break;
      default:
        return;
    }

    final distinctFamilies = <String>{
      if (hindi > 0 || hinglish > 0) 'hi',
      if (english > 0) 'en',
      if (punjabi > 0) 'pa',
      if (instrumental > 0) 'inst',
    };
    final isBilingual =
        prev.isBilingual || hinglish > 0 || distinctFamilies.length >= 2;

    try {
      await _db.customStatement(
        'INSERT OR REPLACE INTO discovery_artist_languages '
        '(artist_key, hindi_count, hinglish_count, english_count, '
        'punjabi_count, instrumental_count, is_bilingual, updated_at) '
        'VALUES (?, ?, ?, ?, ?, ?, ?, ?);',
        [
          key,
          hindi,
          hinglish,
          english,
          punjabi,
          instrumental,
          isBilingual ? 1 : 0,
          DateTime.now().millisecondsSinceEpoch,
        ],
      );
    } catch (_) {}
  }

  /// Loads cached Weekly Fresh Crate entries for [profileKey] ordered by position.
  Future<List<WeeklyFreshCrateEntry>> getWeeklyFreshCrate(
    String profileKey,
  ) async {
    try {
      final rows = await _db
          .customSelect(
            'SELECT track_json, reason_tag, position, generated_at '
            'FROM weekly_fresh_crate WHERE profile_key = ? '
            'ORDER BY position ASC;',
            variables: [Variable.withString(profileKey)],
          )
          .get();
      final out = <WeeklyFreshCrateEntry>[];
      for (final r in rows) {
        final rawJson = r.read<String>('track_json');
        final decoded = jsonDecode(rawJson);
        if (decoded is! Map) continue;
        final track = Track.fromJson(decoded.cast<String, dynamic>());
        out.add(
          WeeklyFreshCrateEntry(
            track: track,
            reasonTag: r.read<String>('reason_tag'),
            position: r.read<int>('position'),
            generatedAtMs: r.read<int>('generated_at'),
          ),
        );
      }
      return out;
    } catch (_) {
      return const <WeeklyFreshCrateEntry>[];
    }
  }

  /// Atomically replaces the cached Weekly Fresh Crate for [profileKey].
  Future<void> saveWeeklyFreshCrate({
    required String profileKey,
    required List<({Track track, String reasonTag})> entries,
  }) async {
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    try {
      await _db.transaction(() async {
        await _db.customStatement(
          'DELETE FROM weekly_fresh_crate WHERE profile_key = ?;',
          [profileKey],
        );
        for (var i = 0; i < entries.length; i++) {
          final e = entries[i];
          await _db.customStatement(
            'INSERT INTO weekly_fresh_crate '
            '(profile_key, track_json, reason_tag, position, generated_at) '
            'VALUES (?, ?, ?, ?, ?);',
            [profileKey, jsonEncode(e.track.toJson()), e.reasonTag, i, nowMs],
          );
        }
      });
    } catch (_) {}
  }

  /// Returns top recently listened artist names (up to [limit]) for zero-seed
  /// discovery & Weekly Fresh Crate generation.
  Future<List<String>> getTopListenedArtists({int limit = 8}) async {
    try {
      final rows = await _db
          .customSelect(
            'SELECT t.artist, COUNT(*) AS cnt '
            'FROM history h INNER JOIN tracks t ON t.id = h.track_id '
            'GROUP BY t.artist ORDER BY cnt DESC LIMIT ?;',
            variables: [Variable.withInt(limit * 2)],
          )
          .get();
      final seen = <String>{};
      final artists = <String>[];
      for (final r in rows) {
        final raw = (r.readNullable<String>('artist') ?? '').trim();
        final primary = cleanDisplayArtistName(raw);
        final key = canonicalArtistKey(primary);
        if (primary.isEmpty || key.isEmpty || !seen.add(key)) continue;
        artists.add(primary);
        if (artists.length >= limit) break;
      }
      return artists;
    } catch (_) {
      return const <String>[];
    }
  }
}
