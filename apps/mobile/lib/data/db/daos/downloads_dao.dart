import 'package:drift/drift.dart';

import '../../models/download_item.dart';
import '../app_database.dart';

part 'downloads_dao.g.dart';

extension DownloadRowMapper on DownloadRow {
  DownloadItem toModel() {
    return DownloadItem(
      trackId: trackId,
      filePath: filePath,
      artworkPath: artworkPath,
      format: format,
      sizeBytes: sizeBytes,
      status: DownloadStatus.fromString(status),
      progress: progress,
      downloadedAt: downloadedAt,
    );
  }
}

@DriftAccessor(tables: [Downloads])
class DownloadsDao extends DatabaseAccessor<AppDatabase>
    with _$DownloadsDaoMixin {
  DownloadsDao(super.db);

  Future<void> upsertDownload(DownloadItem item) async {
    await into(downloads).insertOnConflictUpdate(
      DownloadsCompanion(
        trackId: Value(item.trackId),
        filePath: Value(item.filePath),
        artworkPath: Value(item.artworkPath),
        format: Value(item.format),
        sizeBytes: Value(item.sizeBytes),
        status: Value(item.status.name),
        progress: Value(item.progress),
        downloadedAt: Value(item.downloadedAt),
      ),
    );
    if (item.artworkPath != null && item.artworkPath!.isNotEmpty) {
      await _syncLocalCoverColumn(item.trackId, item.artworkPath);
    }
  }

  /// Inserts or updates a batch of download rows in ONE atomic SQLite
  /// transaction so queuing 50–500 playlist tracks completes in milliseconds.
  Future<void> upsertDownloadsBatch(List<DownloadItem> items) async {
    if (items.isEmpty) return;
    await batch((b) {
      for (final item in items) {
        b.insert(
          downloads,
          DownloadsCompanion(
            trackId: Value(item.trackId),
            filePath: Value(item.filePath),
            artworkPath: Value(item.artworkPath),
            format: Value(item.format),
            sizeBytes: Value(item.sizeBytes),
            status: Value(item.status.name),
            progress: Value(item.progress),
            downloadedAt: Value(item.downloadedAt),
          ),
          mode: InsertMode.insertOrReplace,
        );
      }
    });
  }

  Future<void> _syncLocalCoverColumn(String trackId, String? coverPath) async {
    try {
      await attachedDatabase.customStatement(
        'UPDATE downloads SET local_cover_path = ? WHERE track_id = ?;',
        [coverPath, trackId],
      );
    } catch (_) {}
  }

  Future<void> updateLocalCoverPath(String trackId, String? coverPath) async {
    await (update(downloads)..where((d) => d.trackId.equals(trackId))).write(
      DownloadsCompanion(artworkPath: Value(coverPath)),
    );
    await _syncLocalCoverColumn(trackId, coverPath);
  }

  Future<int> deleteAllDownloads() {
    return delete(downloads).go();
  }

  Future<void> updateProgress({
    required String trackId,
    required DownloadStatus status,
    required double progress,
    int? sizeBytes,
  }) {
    return (update(downloads)..where((d) => d.trackId.equals(trackId))).write(
      DownloadsCompanion(
        status: Value(status.name),
        progress: Value(progress),
        sizeBytes: sizeBytes != null ? Value(sizeBytes) : const Value.absent(),
      ),
    );
  }

  Future<DownloadItem?> getDownload(String trackId) async {
    final row = await (select(
      downloads,
    )..where((d) => d.trackId.equals(trackId))).getSingleOrNull();
    return row?.toModel();
  }

  Future<DownloadItem?> getCompletedDownload(String trackId) async {
    final row = await (select(downloads)
          ..where(
            (d) =>
                d.trackId.equals(trackId) &
                d.status.equals(DownloadStatus.completed.name),
          ))
        .getSingleOrNull();
    return row?.toModel();
  }

  Stream<List<DownloadItem>> watchAllDownloads() {
    return (select(
      downloads,
    )..orderBy([(d) => OrderingTerm.desc(d.downloadedAt)]))
        .watch()
        .map((rows) => rows.map((r) => r.toModel()).toList(growable: false))
        .distinct(_sameDownloadList);
  }

  Stream<List<DownloadItem>> watchCompletedDownloads() {
    return (select(downloads)
          ..where((d) => d.status.equals(DownloadStatus.completed.name))
          ..orderBy([(d) => OrderingTerm.desc(d.downloadedAt)]))
        .watch()
        .map((rows) => rows.map((r) => r.toModel()).toList(growable: false))
        .distinct(_sameDownloadList);
  }

  static bool _sameDownloadList(List<DownloadItem> a, List<DownloadItem> b) {
    if (identical(a, b)) return true;
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i].trackId != b[i].trackId ||
          a[i].filePath != b[i].filePath ||
          a[i].format != b[i].format ||
          a[i].status != b[i].status ||
          (a[i].progress - b[i].progress).abs() > 0.005 ||
          a[i].sizeBytes != b[i].sizeBytes) {
        return false;
      }
    }
    return true;
  }

  Future<int> getTotalCompletedBytes() async {
    final rows = await (select(downloads)
          ..where((d) => d.status.equals(DownloadStatus.completed.name)))
        .get();
    var sum = 0;
    for (final row in rows) {
      sum += row.sizeBytes;
    }
    return sum;
  }

  Future<List<DownloadItem>> getAllDownloads() async {
    final rows = await (select(
      downloads,
    )..orderBy([(d) => OrderingTerm.desc(d.downloadedAt)])).get();
    return rows.map((r) => r.toModel()).toList(growable: false);
  }

  Future<int> deleteDownload(String trackId) {
    return (delete(downloads)..where((d) => d.trackId.equals(trackId))).go();
  }
}
