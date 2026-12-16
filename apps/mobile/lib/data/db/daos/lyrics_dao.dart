import 'package:drift/drift.dart';

import '../../../core/sync/cloud_sync_models.dart';
import '../app_database.dart';

part 'lyrics_dao.g.dart';

@DriftAccessor(tables: [LyricsCache, TrackPreferences])
class LyricsDao extends DatabaseAccessor<AppDatabase> with _$LyricsDaoMixin {
  LyricsDao(super.db);

  Future<LyricsCacheRow?> getCachedLyrics(String trackId) {
    return (select(
      lyricsCache,
    )..where((l) => l.trackId.equals(trackId))).getSingleOrNull();
  }

  Future<void> saveLyricsCache({
    required String trackId,
    String? syncedLrc,
    String? plainLyrics,
    bool isInstrumental = false,
  }) {
    return into(lyricsCache).insertOnConflictUpdate(
      LyricsCacheCompanion(
        trackId: Value(trackId),
        syncedLrc: Value(syncedLrc),
        plainLyrics: Value(plainLyrics),
        isInstrumental: Value(isInstrumental),
        fetchedAt: Value(DateTime.now()),
      ),
    );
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
