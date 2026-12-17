import 'package:drift/drift.dart';

import '../../../core/sync/cloud_sync_models.dart';
import '../app_database.dart';

part 'lyrics_dao.g.dart';

class ExtendedLyricsCacheRow {
  const ExtendedLyricsCacheRow({
    required this.trackId,
    this.syncedLrc,
    this.plainLyrics,
    this.isInstrumental = false,
    this.source,
    this.submitterName,
    this.sourceUrl,
    this.etag,
    this.offsetMs = 0,
    this.fetchedAtMs = 0,
  });

  final String trackId;
  final String? syncedLrc;
  final String? plainLyrics;
  final bool isInstrumental;
  final String? source;
  final String? submitterName;
  final String? sourceUrl;
  final String? etag;
  final int offsetMs;
  final int fetchedAtMs;
}

@DriftAccessor(tables: [LyricsCache, TrackPreferences])
class LyricsDao extends DatabaseAccessor<AppDatabase> with _$LyricsDaoMixin {
  LyricsDao(super.db);

  Future<LyricsCacheRow?> getCachedLyrics(String trackId) {
    return (select(
      lyricsCache,
    )..where((l) => l.trackId.equals(trackId))).getSingleOrNull();
  }

  Future<ExtendedLyricsCacheRow?> getCachedLyricsExtended(String trackId) async {
    try {
      final row = await attachedDatabase
          .customSelect(
            'SELECT track_id, synced_lrc, plain_lyrics, is_instrumental, source, submitter_name, source_url, etag, offset_ms, fetched_at FROM lyrics_cache WHERE track_id = ?',
            variables: [Variable.withString(trackId)],
          )
          .getSingleOrNull();
      if (row == null) return null;
      final rawFetched = row.read<int>('fetched_at');
      final fetchedMs = rawFetched < 100000000000 ? rawFetched * 1000 : rawFetched;
      final instrRaw = row.readNullable<int>('is_instrumental') ?? 0;
      return ExtendedLyricsCacheRow(
        trackId: row.read<String>('track_id'),
        syncedLrc: row.readNullable<String>('synced_lrc'),
        plainLyrics: row.readNullable<String>('plain_lyrics'),
        isInstrumental: instrRaw == 1,
        source: row.readNullable<String>('source'),
        submitterName: row.readNullable<String>('submitter_name'),
        sourceUrl: row.readNullable<String>('source_url'),
        etag: row.readNullable<String>('etag'),
        offsetMs: row.readNullable<int>('offset_ms') ?? 0,
        fetchedAtMs: fetchedMs,
      );
    } catch (_) {
      final legacy = await getCachedLyrics(trackId);
      if (legacy == null) return null;
      return ExtendedLyricsCacheRow(
        trackId: legacy.trackId,
        syncedLrc: legacy.syncedLrc,
        plainLyrics: legacy.plainLyrics,
        isInstrumental: legacy.isInstrumental,
        fetchedAtMs: legacy.fetchedAt.millisecondsSinceEpoch,
      );
    }
  }

  Future<void> saveLyricsCache({
    required String trackId,
    String? syncedLrc,
    String? plainLyrics,
    bool isInstrumental = false,
  }) {
    return saveLyricsCacheExtended(
      trackId: trackId,
      syncedLrc: syncedLrc,
      plainLyrics: plainLyrics,
      isInstrumental: isInstrumental,
    );
  }

  Future<void> saveLyricsCacheExtended({
    required String trackId,
    String? syncedLrc,
    String? plainLyrics,
    bool isInstrumental = false,
    String? source,
    String? submitterName,
    String? sourceUrl,
    String? etag,
    int? offsetMs,
  }) async {
    final existingOffset = offsetMs ?? (await getCachedLyricsExtended(trackId))?.offsetMs ?? 0;
    await into(lyricsCache).insertOnConflictUpdate(
      LyricsCacheCompanion(
        trackId: Value(trackId),
        syncedLrc: Value(syncedLrc),
        plainLyrics: Value(plainLyrics),
        isInstrumental: Value(isInstrumental),
        fetchedAt: Value(DateTime.now()),
      ),
    );
    try {
      await attachedDatabase.customStatement(
        'UPDATE lyrics_cache SET source = ?, submitter_name = ?, source_url = ?, etag = ?, offset_ms = ? WHERE track_id = ?',
        [
          source,
          submitterName,
          sourceUrl,
          etag,
          existingOffset,
          trackId,
        ],
      );
    } catch (_) {}
  }

  Future<void> updateLyricsOffsetMs(String trackId, int offsetMs) async {
    try {
      await attachedDatabase.customStatement(
        'UPDATE lyrics_cache SET offset_ms = ? WHERE track_id = ?',
        [offsetMs, trackId],
      );
    } catch (_) {}
  }

  Future<String?> getPinnedLyricStyle(String trackId) async {
    final row = await (select(
      trackPreferences,
    )..where((p) => p.trackId.equals(trackId))).getSingleOrNull();
    return row?.pinnedLyricStyle;
  }

  Future<void> setPinnedLyricStyle({
    required String trackId,
    String? styleId,
  }) async {
    await into(trackPreferences).insertOnConflictUpdate(
      TrackPreferencesCompanion(
        trackId: Value(trackId),
        pinnedLyricStyle: Value(styleId),
        updatedAt: Value(DateTime.now()),
      ),
    );
    await CloudSyncDirtyTracker.instance.markItemDirty(
      attachedDatabase.settingsDao,
      'pinned_styles',
      trackId,
      deleted: styleId == null,
    );
  }
}
