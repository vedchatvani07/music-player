import 'dart:async';

import 'package:drift/drift.dart';

import '../db/app_database.dart';

/// Local-only release-year cache stored in Drift SQLite (`release_year_cache`)
/// so Fresh Finds pre-2000 verification and Listening Insights eras never hit
/// any remote Cloudflare D1 database.
class ReleaseYearCache {
  ReleaseYearCache(this._db);

  final AppDatabase _db;

  static const String tableSql = '''
    CREATE TABLE IF NOT EXISTS release_year_cache (
      entity_key TEXT PRIMARY KEY,
      release_year INTEGER,
      checked_at_ms INTEGER NOT NULL
    );
  ''';

  static String trackKey(String trackId, String sourceId) {
    final cleanId = trackId.trim();
    if (cleanId.isNotEmpty) return 'track:$cleanId';
    return 'video:${sourceId.trim()}';
  }

  static String albumKey(String albumId) => 'album:${albumId.trim()}';

  static String searchKey(String title, String artist) {
    final t = title.trim().toLowerCase().replaceAll(RegExp(r'\s+'), ' ');
    final a = artist.trim().toLowerCase().replaceAll(RegExp(r'\s+'), ' ');
    return 'search:$t|$a';
  }

  Future<int?> get(String key) async {
    try {
      final rows = await _db
          .customSelect(
            'SELECT release_year FROM release_year_cache WHERE entity_key = ? LIMIT 1',
            variables: [Variable.withString(key)],
          )
          .get();
      if (rows.isEmpty) return null;
      final year = rows.first.readNullable<int>('release_year');
      if (year == null || year <= 0) return null;
      return year;
    } catch (_) {
      return null;
    }
  }

  Future<bool> isChecked(String key) async {
    try {
      final rows = await _db
          .customSelect(
            'SELECT entity_key FROM release_year_cache WHERE entity_key = ? LIMIT 1',
            variables: [Variable.withString(key)],
          )
          .get();
      return rows.isNotEmpty;
    } catch (_) {
      return false;
    }
  }

  Future<void> put(String key, int? year, {DateTime? now}) async {
    final checkedAt = (now ?? DateTime.now()).millisecondsSinceEpoch;
    try {
      await _db.customStatement(
        'INSERT INTO release_year_cache (entity_key, release_year, checked_at_ms) '
        'VALUES (?, ?, ?) '
        'ON CONFLICT(entity_key) DO UPDATE SET '
        'release_year = excluded.release_year, checked_at_ms = excluded.checked_at_ms',
        [key, year ?? 0, checkedAt],
      );
    } catch (_) {}
  }

  Future<int> countVerified() async {
    try {
      final rows = await _db
          .customSelect(
            'SELECT COUNT(*) AS c FROM release_year_cache WHERE release_year >= 1950 AND release_year <= 2029',
          )
          .get();
      return rows.isEmpty ? 0 : rows.first.read<int>('c');
    } catch (_) {
      return 0;
    }
  }
}
