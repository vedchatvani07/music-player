import 'package:drift/drift.dart';

import '../../models/track.dart';
import '../app_database.dart';

part 'tracks_dao.g.dart';

extension TrackRowMapper on TrackRow {
  Track toModel() {
    final cleanArt = TracksDao._sanitizeValidArtUrl(artworkUrl);
    return Track(
      id: id,
      title: title,
      artist: artist,
      album: album,
      durationMs: durationMs,
      artworkUrl: cleanArt,
      source: source,
      sourceId: sourceId,
      localPath: localPath,
      createdAt: createdAt,
    );
  }
}

@DriftAccessor(tables: [Tracks, Downloads])
class TracksDao extends DatabaseAccessor<AppDatabase> with _$TracksDaoMixin {
  TracksDao(super.db);

  Future<void> upsertTrack(Track track) async {
    var effectiveArt = _sanitizeValidArtUrl(track.artworkUrl);
    final existing = await getTrackById(track.id);
    final existingArt = _sanitizeValidArtUrl(existing?.artworkUrl);
    if (effectiveArt == null) {
      effectiveArt = existingArt;
    } else if (existingArt != null &&
        _artworkHostPriority(existingArt) > _artworkHostPriority(effectiveArt)) {
      effectiveArt = existingArt;
    }
    await into(tracks).insertOnConflictUpdate(
      TracksCompanion(
        id: Value(track.id),
        title: Value(track.title),
        artist: Value(track.artist),
        album: Value(track.album),
        durationMs: Value(track.durationMs),
        artworkUrl: Value(effectiveArt),
        source: Value(track.source),
        sourceId: Value(track.sourceId),
        localPath: Value(track.localPath),
      ),
    );
  }

  Future<void> upsertTracks(List<Track> items) async {
    if (items.isEmpty) return;
    await batch((b) {
      b.insertAllOnConflictUpdate(
        tracks,
        items.map((track) {
          final cleanArt = _sanitizeValidArtUrl(track.artworkUrl);
          return TracksCompanion(
            id: Value(track.id),
            title: Value(track.title),
            artist: Value(track.artist),
            album: Value(track.album),
            durationMs: Value(track.durationMs),
            artworkUrl: Value(cleanArt),
            source: Value(track.source),
            sourceId: Value(track.sourceId),
            localPath: Value(track.localPath),
          );
        }),
      );
    });
  }

  Future<Track?> getTrackById(String trackId) async {
    final row = await (select(
      tracks,
    )..where((t) => t.id.equals(trackId))).getSingleOrNull();
    return row?.toModel();
  }

  Future<List<Track>> getAllTracks() async {
    final rows = await select(tracks).get();
    return rows.map((r) => r.toModel()).toList(growable: false);
  }

  Future<void> updateResolvedSource({
    required String trackId,
    required String source,
    required String sourceId,
    String? artworkUrl,
  }) async {
    await (update(tracks)..where((t) => t.id.equals(trackId))).write(
      TracksCompanion(
        source: Value(source),
        sourceId: Value(sourceId),
        artworkUrl: artworkUrl != null ? Value(artworkUrl) : const Value.absent(),
      ),
    );
  }

  static int _artworkHostPriority(String url) {
    final lower = url.toLowerCase();
    if (lower.contains('mzstatic.com') ||
        lower.contains('googleusercontent.com') ||
        lower.contains('saavncdn.com') ||
        lower.contains('dzcdn.net')) {
      return 3;
    }
    if (lower.startsWith('file://') || lower.startsWith('/')) {
      return 2;
    }
    return 1;
  }

  static final RegExp _videoFrameHostRegex = RegExp(
    r'(?:^|//)(?:[a-z0-9-]+\.)?(?:i\d*\.ytimg\.com|img\.youtube\.com)/',
    caseSensitive: false,
  );

  /// Filters out placeholders and 16:9 `i.ytimg.com` / `img.youtube.com`
  /// video stills so Drift only stores verified square covers or `null`.
  static String? _sanitizeValidArtUrl(String? raw) {
    final trimmed = raw?.trim();
    if (trimmed == null || trimmed.isEmpty) return null;
    final lower = trimmed.toLowerCase();
    if (lower.startsWith('data:') ||
        lower.startsWith('blob:') ||
        lower.contains('organic') ||
        lower.contains('placeholder') ||
        lower.contains('default_cover') ||
        lower.endsWith('.svg') ||
        _videoFrameHostRegex.hasMatch(lower)) {
      return null;
    }
    return trimmed;
  }

  /// Returns tracks stored with missing or legacy 16:9 video-frame artwork so
  /// background healing can upgrade them to official square covers.
  Future<List<Track>> getTracksNeedingSquareArtwork({int limit = 20}) async {
    final rows = await (select(tracks)
          ..where(
            (t) =>
                t.artworkUrl.isNull() |
                t.artworkUrl.equals('') |
                t.artworkUrl.lower().like('%ytimg.com%') |
                t.artworkUrl.lower().like('%img.youtube.com%'),
          )
          ..limit(limit))
        .get();
    return rows.map((r) => r.toModel()).toList(growable: false);
  }

  /// Updates [artworkUrl] for [trackId] without touching source metadata.
  Future<void> updateArtworkUrl(String trackId, String artworkUrl) async {
    final clean = _sanitizeValidArtUrl(artworkUrl);
    if (clean == null) return;
    await (update(tracks)..where((t) => t.id.equals(trackId))).write(
      TracksCompanion(artworkUrl: Value(clean)),
    );
  }

  /// Searches local device tracks and completed offline downloads when offline.
  Future<List<Track>> searchOfflineTracks(String query) async {
    final normalized = query.trim().toLowerCase();
    final pattern = '%$normalized%';

    final localQuery = select(tracks)
      ..where(
        (t) =>
            t.source.equals('local') &
            (t.title.lower().like(pattern) |
                t.artist.lower().like(pattern) |
                t.album.lower().like(pattern)),
      );

    final downloadJoin = select(tracks).join([
      innerJoin(
        downloads,
        downloads.trackId.equalsExp(tracks.id) &
            downloads.status.equals('completed'),
      ),
    ])
      ..where(
        tracks.title.lower().like(pattern) |
            tracks.artist.lower().like(pattern) |
            tracks.album.lower().like(pattern),
      );

    final results = await Future.wait([
      localQuery.get(),
      downloadJoin.get(),
    ]);

    final byId = <String, Track>{};
    for (final row in results[0] as List<TrackRow>) {
      byId[row.id] = row.toModel();
    }
    for (final joined in results[1] as List<TypedResult>) {
      final row = joined.readTable(tracks);
      byId[row.id] = row.toModel();
    }
    return byId.values.toList(growable: false);
  }

  Stream<List<Track>> watchLocalTracks() {
    return (select(tracks)
          ..where((t) => t.source.equals('local'))
          ..orderBy([(t) => OrderingTerm.asc(t.title)]))
        .watch()
        .map((rows) => rows.map((r) => r.toModel()).toList(growable: false))
        .distinct((a, b) {
          if (identical(a, b)) return true;
          if (a.length != b.length) return false;
          for (var i = 0; i < a.length; i++) {
            if (a[i].id != b[i].id || a[i].title != b[i].title) return false;
          }
          return true;
        });
  }

  Future<int> deleteTrack(String trackId) {
    return (delete(tracks)..where((t) => t.id.equals(trackId))).go();
  }
}
