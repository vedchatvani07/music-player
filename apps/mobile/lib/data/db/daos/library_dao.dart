import 'dart:async';

import 'package:drift/drift.dart';

import '../../../core/sync/cloud_sync_models.dart';
import '../../../core/utils/track_normalization.dart';
import '../../models/track.dart';
import '../app_database.dart';
import 'tracks_dao.dart';

part 'library_dao.g.dart';

/// Normalizes a free-form play source into the analytics context enum:
/// `fresh_finds | radio | playlist | search | library | other`.
String normalizeSourceContext(String? raw) {
  final lower = (raw ?? '').trim().toLowerCase();
  if (lower.contains('fresh')) return 'fresh_finds';
  if (lower.contains('radio')) return 'radio';
  if (lower.contains('playlist')) return 'playlist';
  if (lower.contains('search')) return 'search';
  if (lower.contains('library') || lower == 'download' || lower == 'downloads') {
    return 'library';
  }
  return 'other';
}

/// Immutable snapshot of persistent user negative-feedback rules.
class HiddenFeedbackSnapshot {
  const HiddenFeedbackSnapshot({
    this.hiddenTrackIds = const <String>{},
    this.hiddenTrackKeys = const <String>{},
    this.hiddenArtists = const <String>{},
    this.dislikedArtistCounts = const <String, int>{},
  });

  final Set<String> hiddenTrackIds;
  final Set<String> hiddenTrackKeys;
  final Set<String> hiddenArtists;
  final Map<String, int> dislikedArtistCounts;

  bool isTrackHidden(Track track) {
    if (hiddenTrackIds.contains(track.id)) return true;
    final key = normalizedTrackKey(track);
    if (key != '::' && hiddenTrackKeys.contains(key)) return true;
    final artistKey = normalizePrimaryArtist(track.artist);
    if (artistKey.isNotEmpty && hiddenArtists.contains(artistKey)) return true;
    return false;
  }

  double artistWeightMultiplier(String artist) {
    final key = normalizePrimaryArtist(artist);
    if (key.isEmpty) return 1.0;
    if (hiddenArtists.contains(key)) return 0.0;
    final dislikes = dislikedArtistCounts[key] ?? 0;
    if (dislikes <= 0) return 1.0;
    return (1.0 - 0.25 * dislikes).clamp(0.2, 1.0);
  }
}

class LikedArtistEntry {
  const LikedArtistEntry({
    required this.canonicalKey,
    required this.artistId,
    required this.artistName,
    this.artworkUrl,
    required this.createdAtMs,
  });

  final String canonicalKey;
  final String artistId;
  final String artistName;
  final String? artworkUrl;
  final int createdAtMs;
}

bool isPlaylistCollabActive({String? collabId, String? collabStatus}) {
  final id = collabId?.trim();
  if (id == null || id.isEmpty) return false;
  return collabStatus?.trim().toLowerCase() != 'ended';
}

class PlaylistCollabMeta {
  const PlaylistCollabMeta({
    this.collabId,
    this.collabRole,
    this.collabStatus,
    this.inviteCode,
    this.ownerId,
    this.updatedAtMs = 0,
  });

  final String? collabId;
  final String? collabRole;
  final String? collabStatus;
  final String? inviteCode;
  final String? ownerId;
  final int updatedAtMs;

  bool get hasActiveCollab =>
      isPlaylistCollabActive(collabId: collabId, collabStatus: collabStatus);
}

@DriftAccessor(tables: [Tracks, Playlists, PlaylistTracks, Favorites, History, RecentSearches])
class LibraryDao extends DatabaseAccessor<AppDatabase> with _$LibraryDaoMixin {
  LibraryDao(super.db);

  final StreamController<void> _feedbackChanges =
      StreamController<void>.broadcast();
  final StreamController<void> _likedArtistChanges =
      StreamController<void>.broadcast();
  final StreamController<void> _collabMetaChanges =
      StreamController<void>.broadcast();
  final StreamController<void> _libraryMembershipChanges =
      StreamController<void>.broadcast();

  Stream<void> get onLibraryMembershipChanged =>
      _libraryMembershipChanges.stream;

  void _notifyFeedbackChanged() {
    if (!_feedbackChanges.isClosed) {
      _feedbackChanges.add(null);
    }
  }

  void _notifyLikedArtistsChanged() {
    if (!_likedArtistChanges.isClosed) {
      _likedArtistChanges.add(null);
    }
  }

  void _notifyCollabMetaChanged() {
    if (!_collabMetaChanges.isClosed) {
      _collabMetaChanges.add(null);
    }
  }

  void _notifyLibraryMembershipChanged() {
    if (!_libraryMembershipChanges.isClosed) {
      _libraryMembershipChanges.add(null);
    }
  }

  static bool _sameTrackList(List<Track> a, List<Track> b) {
    if (identical(a, b)) return true;
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i].id != b[i].id ||
          a[i].title != b[i].title ||
          a[i].artworkUrl != b[i].artworkUrl) {
        return false;
      }
    }
    return true;
  }

  static bool _samePlaylistList(List<PlaylistRow> a, List<PlaylistRow> b) {
    if (identical(a, b)) return true;
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i].id != b[i].id ||
          a[i].name != b[i].name ||
          a[i].artworkUrl != b[i].artworkUrl ||
          a[i].updatedAt != b[i].updatedAt ||
          a[i].lastPlayedAt != b[i].lastPlayedAt) {
        return false;
      }
    }
    return true;
  }

  // ── Favorites ──────────────────────────────────────────────────────────────

  Future<bool> toggleFavorite(String trackId) async {
    final existing = await (select(
      favorites,
    )..where((f) => f.trackId.equals(trackId))).getSingleOrNull();
    if (existing != null) {
      await (delete(favorites)..where((f) => f.trackId.equals(trackId))).go();
      await CloudSyncDirtyTracker.instance.markItemDirty(
        attachedDatabase.settingsDao,
        'favorites',
        trackId,
        deleted: true,
      );
      _notifyLibraryMembershipChanged();
      return false;
    }
    await into(favorites).insert(FavoritesCompanion.insert(trackId: trackId));
    await CloudSyncDirtyTracker.instance.markItemDirty(
      attachedDatabase.settingsDao,
      'favorites',
      trackId,
    );
    _notifyLibraryMembershipChanged();
    return true;
  }

  /// Ensures [track] exists in `tracks` (preserving FK integrity) before toggling favorite.
  Future<bool> ensureTrackAndToggleFavorite(Track track) async {
    await db.tracksDao.upsertTrack(track);
    return toggleFavorite(track.id);
  }

  Future<List<Track>> getFavoritesList() async {
    final rows = await (select(favorites).join([
      innerJoin(tracks, tracks.id.equalsExp(favorites.trackId)),
    ])
      ..orderBy([OrderingTerm.desc(favorites.likedAt)]))
        .get();
    return rows.map((r) => r.readTable(tracks).toModel()).toList(growable: false);
  }

  Future<bool> isFavorite(String trackId) async {
    final row = await (select(
      favorites,
    )..where((f) => f.trackId.equals(trackId))).getSingleOrNull();
    return row != null;
  }

  Stream<List<Track>> watchFavorites() {
    final query = select(favorites).join([
      innerJoin(tracks, tracks.id.equalsExp(favorites.trackId)),
    ])
      ..orderBy([OrderingTerm.desc(favorites.likedAt)]);

    return query
        .watch()
        .map(
          (rows) =>
              rows.map((r) => r.readTable(tracks).toModel()).toList(growable: false),
        )
        .distinct(_sameTrackList);
  }

  // ── History ────────────────────────────────────────────────────────────────

  Future<int> recordHistory({
    required String trackId,
    int playedDurationMs = 0,
    int? trackDurationMs,
    bool wasSkipped = false,
    String playSource = 'library',
    bool isOffline = false,
    int? playedAtEpochSec,
    int? skipPositionMs,
    String? sourceContext,
    int? releaseYear,
  }) async {
    final cleanSource = playSource.trim().isEmpty ? 'library' : playSource.trim();
    final normalizedContext = normalizeSourceContext(
      sourceContext ?? cleanSource,
    );
    final id = await into(history).insert(
      HistoryCompanion.insert(
        trackId: trackId,
        playedDurationMs: Value(playedDurationMs),
        playedAt: playedAtEpochSec != null
            ? Value(DateTime.fromMillisecondsSinceEpoch(playedAtEpochSec * 1000))
            : const Value.absent(),
      ),
    );
    try {
      await attachedDatabase.customStatement(
        '''
        UPDATE history
        SET played_ms = ?,
            track_duration_ms = ?,
            was_skipped = ?,
            play_source = ?,
            is_offline = ?,
            skip_position_ms = ?,
            source_context = ?,
            release_year = ?
        WHERE id = ?
        ''',
        [
          playedDurationMs,
          trackDurationMs ?? 0,
          wasSkipped ? 1 : 0,
          cleanSource,
          isOffline ? 1 : 0,
          skipPositionMs,
          normalizedContext,
          releaseYear,
          id,
        ],
      );
    } catch (_) {}
    return id;
  }

  /// Updates the telemetry metrics on the most recent history play row for
  /// [trackId] (used when a track finishes or is skipped manually).
  Future<void> updateLatestHistoryTelemetry({
    required String trackId,
    required int playedMs,
    required int trackDurationMs,
    required bool wasSkipped,
    required String playSource,
    required bool isOffline,
    int? skipPositionMs,
    String? sourceContext,
    int? releaseYear,
  }) async {
    try {
      final latest = await attachedDatabase
          .customSelect(
            'SELECT id, played_ms FROM history WHERE track_id = ? ORDER BY played_at DESC, id DESC LIMIT 1',
            variables: [Variable.withString(trackId)],
          )
          .getSingleOrNull();
      if (latest == null) return;
      final rowId = latest.read<int>('id');
      final normalizedContext = normalizeSourceContext(
        sourceContext ?? playSource,
      );
      await attachedDatabase.customStatement(
        '''
        UPDATE history
        SET played_duration_ms = ?,
            played_ms = ?,
            track_duration_ms = ?,
            was_skipped = ?,
            play_source = ?,
            is_offline = ?,
            skip_position_ms = ?,
            source_context = ?,
            release_year = ?
        WHERE id = ?
        ''',
        [
          playedMs,
          playedMs,
          trackDurationMs,
          wasSkipped ? 1 : 0,
          playSource.trim().isEmpty ? 'library' : playSource.trim(),
          isOffline ? 1 : 0,
          skipPositionMs,
          normalizedContext,
          releaseYear,
          rowId,
        ],
      );
    } catch (_) {}
  }

  Stream<List<Track>> watchRecentHistory({int limit = 30}) {
    final query = (select(history).join([
      innerJoin(tracks, tracks.id.equalsExp(history.trackId)),
    ])
      ..orderBy([OrderingTerm.desc(history.playedAt)])
      ..limit(limit));

    return query
        .watch()
        .map(
          (rows) =>
              rows.map((r) => r.readTable(tracks).toModel()).toList(growable: false),
        )
        .distinct(_sameTrackList);
  }

  /// Watches user top tracks ranked by total play count (tie-broken by recency).
  Stream<List<Track>> watchMostPlayedTracks({int limit = 25}) {
    final query = (select(history).join([
      innerJoin(tracks, tracks.id.equalsExp(history.trackId)),
    ])..orderBy([OrderingTerm.desc(history.playedAt)]));

    return query
        .watch()
        .map((rows) {
          final counts = <String, int>{};
          final latestTrack = <String, Track>{};
          for (final row in rows) {
            final t = row.readTable(tracks).toModel();
            counts[t.id] = (counts[t.id] ?? 0) + 1;
            latestTrack.putIfAbsent(t.id, () => t);
          }
          final rankedIds = counts.keys.toList()
            ..sort((a, b) => (counts[b] ?? 0).compareTo(counts[a] ?? 0));
          return rankedIds
              .take(limit)
              .map((id) => latestTrack[id]!)
              .toList(growable: false);
        })
        .distinct(_sameTrackList);
  }

  Future<List<Track>> getRecentHistory({int limit = 50}) async {
    final rows = await (select(history).join([
      innerJoin(tracks, tracks.id.equalsExp(history.trackId)),
    ])
      ..orderBy([OrderingTerm.desc(history.playedAt)])
      ..limit(limit))
        .get();
    return rows.map((r) => r.readTable(tracks).toModel()).toList(growable: false);
  }

  // ── Playlists ──────────────────────────────────────────────────────────────

  Future<void> upsertPlaylist({
    required String id,
    required String name,
    String? description,
    String? artworkUrl,
    String? sourceUrl,
  }) async {
    await into(playlists).insertOnConflictUpdate(
      PlaylistsCompanion(
        id: Value(id),
        name: Value(name),
        description: Value(description),
        artworkUrl: Value(artworkUrl),
        sourceUrl: Value(sourceUrl),
        updatedAt: Value(DateTime.now()),
      ),
    );
    await CloudSyncDirtyTracker.instance.markItemDirty(
      attachedDatabase.settingsDao,
      'playlists',
      id,
    );
  }

  /// Ensures [track] exists in `tracks` before inserting into [playlistId].
  Future<void> ensureTrackAndAddToPlaylist({
    required String playlistId,
    required Track track,
  }) async {
    await db.tracksDao.upsertTrack(track);
    await addTrackToPlaylist(playlistId: playlistId, trackId: track.id);
  }

  Future<void> addTrackToPlaylist({
    required String playlistId,
    required String trackId,
    int? position,
  }) async {
    var targetPos = position;
    if (targetPos == null) {
      final existing = await (select(
        playlistTracks,
      )..where((pt) => pt.playlistId.equals(playlistId))).get();
      targetPos = existing.length;
    }

    await into(playlistTracks).insertOnConflictUpdate(
      PlaylistTracksCompanion(
        playlistId: Value(playlistId),
        trackId: Value(trackId),
        position: Value(targetPos),
      ),
    );
    await CloudSyncDirtyTracker.instance.markPlaylistTrackMutation(
      attachedDatabase.settingsDao,
      playlistId: playlistId,
      trackId: trackId,
      deleted: false,
    );
    _notifyLibraryMembershipChanged();
  }

  Future<void> replacePlaylistTracks({
    required String playlistId,
    required List<String> trackIds,
  }) async {
    await transaction(() async {
      await (delete(
        playlistTracks,
      )..where((pt) => pt.playlistId.equals(playlistId))).go();
      if (trackIds.isEmpty) return;

      await batch((b) {
        b.insertAllOnConflictUpdate(
          playlistTracks,
          [
            for (var i = 0; i < trackIds.length; i++)
              PlaylistTracksCompanion(
                playlistId: Value(playlistId),
                trackId: Value(trackIds[i]),
                position: Value(i),
              ),
          ],
        );
      });
    });
    await CloudSyncDirtyTracker.instance.markItemDirty(
      attachedDatabase.settingsDao,
      'playlists',
      playlistId,
    );
    _notifyLibraryMembershipChanged();
  }

  Future<List<Track>> getAllPlaylistTracks() async {
    final rows = await (select(playlistTracks).join([
      innerJoin(tracks, tracks.id.equalsExp(playlistTracks.trackId)),
    ])).get();
    final byId = <String, Track>{};
    for (final r in rows) {
      final t = r.readTable(tracks).toModel();
      byId[t.id] = t;
    }
    return byId.values.toList(growable: false);
  }

  Future<void> removeTrackFromPlaylist({
    required String playlistId,
    required String trackId,
  }) async {
    await (delete(playlistTracks)
          ..where(
            (pt) => pt.playlistId.equals(playlistId) & pt.trackId.equals(trackId),
          ))
        .go();
    await CloudSyncDirtyTracker.instance.markPlaylistTrackMutation(
      attachedDatabase.settingsDao,
      playlistId: playlistId,
      trackId: trackId,
      deleted: true,
    );
  }

  Future<int> deletePlaylist(String playlistId) async {
    final deletedCount =
        await (delete(playlists)..where((p) => p.id.equals(playlistId))).go();
    await CloudSyncDirtyTracker.instance.markItemDirty(
      attachedDatabase.settingsDao,
      'playlists',
      playlistId,
      deleted: true,
    );
    return deletedCount;
  }

  /// Stamps the playlist's `last_played_at` timestamp so Library always bubbles
  /// the most recently played playlist to the top immediately.
  Future<void> touchPlaylistLastPlayed(
    String playlistId, {
    int? playedAtMs,
  }) async {
    final cleanId = playlistId.trim();
    if (cleanId.isEmpty) return;
    final stamp = playedAtMs ?? DateTime.now().millisecondsSinceEpoch;
    await (update(playlists)..where((p) => p.id.equals(cleanId))).write(
      PlaylistsCompanion(lastPlayedAt: Value(stamp)),
    );
  }

  Future<PlaylistCollabMeta> getPlaylistCollabMeta(String playlistId) async {
    try {
      final row = await attachedDatabase
          .customSelect(
            'SELECT collab_id, collab_role, collab_status, collab_invite_code, collab_owner_id, updated_at FROM playlists WHERE id = ?',
            variables: [Variable.withString(playlistId)],
          )
          .getSingleOrNull();
      if (row == null) {
        return const PlaylistCollabMeta();
      }
      final rawUpd = row.read<int>('updated_at');
      final updMs = rawUpd < 100000000000 ? rawUpd * 1000 : rawUpd;
      return PlaylistCollabMeta(
        collabId: row.readNullable<String>('collab_id'),
        collabRole: row.readNullable<String>('collab_role'),
        collabStatus: row.readNullable<String>('collab_status'),
        inviteCode: row.readNullable<String>('collab_invite_code'),
        ownerId: row.readNullable<String>('collab_owner_id'),
        updatedAtMs: updMs,
      );
    } catch (_) {
      return const PlaylistCollabMeta();
    }
  }

  Future<Map<String, PlaylistCollabMeta>> getAllPlaylistCollabMeta() async {
    final map = <String, PlaylistCollabMeta>{};
    try {
      final rows = await attachedDatabase
          .customSelect(
            'SELECT id, collab_id, collab_role, collab_status, collab_invite_code, collab_owner_id, updated_at FROM playlists',
          )
          .get();
      for (final row in rows) {
        final rawUpd = row.read<int>('updated_at');
        final updMs = rawUpd < 100000000000 ? rawUpd * 1000 : rawUpd;
        map[row.read<String>('id')] = PlaylistCollabMeta(
          collabId: row.readNullable<String>('collab_id'),
          collabRole: row.readNullable<String>('collab_role'),
          collabStatus: row.readNullable<String>('collab_status'),
          inviteCode: row.readNullable<String>('collab_invite_code'),
          ownerId: row.readNullable<String>('collab_owner_id'),
          updatedAtMs: updMs,
        );
      }
    } catch (_) {}
    return map;
  }

  Stream<Map<String, PlaylistCollabMeta>> watchAllPlaylistCollabMeta() async* {
    yield await getAllPlaylistCollabMeta();
    await for (final _ in _collabMetaChanges.stream) {
      yield await getAllPlaylistCollabMeta();
    }
  }

  Future<void> setPlaylistCollabMeta(
    String playlistId, {
    required String? collabId,
    required String? collabRole,
    String? collabStatus,
    String? inviteCode,
    String? ownerId,
    int? updatedAtMs,
    bool markPersonalSyncDirty = true,
  }) async {
    final updSec = (updatedAtMs ?? DateTime.now().millisecondsSinceEpoch) ~/ 1000;
    final cleanCollabId =
        (collabId != null && collabId.trim().isNotEmpty) ? collabId.trim() : null;
    final effectiveStatus = cleanCollabId == null
        ? (collabStatus?.trim().isNotEmpty == true ? collabStatus!.trim() : null)
        : (collabStatus?.trim().isNotEmpty == true ? collabStatus!.trim() : 'active');
    try {
      await attachedDatabase.customStatement(
        'UPDATE playlists SET collab_id = ?, collab_role = ?, collab_status = ?, collab_invite_code = ?, collab_owner_id = ?, updated_at = ? WHERE id = ?',
        [
          cleanCollabId,
          cleanCollabId == null ? null : collabRole,
          effectiveStatus,
          cleanCollabId == null ? null : inviteCode,
          cleanCollabId == null ? null : ownerId,
          updSec,
          playlistId,
        ],
      );
      _notifyCollabMetaChanged();
    } catch (_) {}
    if (markPersonalSyncDirty) {
      await CloudSyncDirtyTracker.instance.markItemDirty(
        attachedDatabase.settingsDao,
        'playlists',
        playlistId,
        timestampMs: updatedAtMs,
      );
    }
  }

  Stream<List<PlaylistRow>> watchPlaylists() {
    return (select(playlists)..orderBy([
          (p) => OrderingTerm(
            expression: p.lastPlayedAt,
            mode: OrderingMode.desc,
            nulls: NullsOrder.last,
          ),
          (p) => OrderingTerm.desc(p.updatedAt),
          (p) => OrderingTerm.desc(p.createdAt),
        ]))
        .watch()
        .distinct(_samePlaylistList);
  }

  Stream<List<Track>> watchPlaylistTracks(String playlistId) {
    final query = select(playlistTracks).join([
      innerJoin(tracks, tracks.id.equalsExp(playlistTracks.trackId)),
    ])
      ..where(playlistTracks.playlistId.equals(playlistId))
      ..orderBy([OrderingTerm.asc(playlistTracks.position)]);

    return query
        .watch()
        .map(
          (rows) =>
              rows.map((r) => r.readTable(tracks).toModel()).toList(growable: false),
        )
        .distinct(_sameTrackList);
  }

  Future<List<Track>> getPlaylistTracks(String playlistId) async {
    final rows = await (select(playlistTracks).join([
      innerJoin(tracks, tracks.id.equalsExp(playlistTracks.trackId)),
    ])
      ..where(playlistTracks.playlistId.equals(playlistId))
      ..orderBy([OrderingTerm.asc(playlistTracks.position)]))
        .get();
    return rows.map((r) => r.readTable(tracks).toModel()).toList(growable: false);
  }

  // ── Recent Searches ────────────────────────────────────────────────────────

  Future<void> addRecentSearch(String query) {
    final clean = query.trim();
    if (clean.isEmpty) return Future.value();
    return into(recentSearches).insertOnConflictUpdate(
      RecentSearchesCompanion(
        query: Value(clean),
        searchedAt: Value(DateTime.now()),
      ),
    );
  }

  Stream<List<RecentSearchRow>> watchRecentSearches({int limit = 15}) {
    return (select(recentSearches)
          ..orderBy([(r) => OrderingTerm.desc(r.searchedAt)])
          ..limit(limit))
        .watch();
  }

  Future<int> deleteRecentSearch(String query) {
    return (delete(recentSearches)..where((r) => r.query.equals(query))).go();
  }

  Future<int> clearRecentSearches() => delete(recentSearches).go();

  // ── Negative Feedback ("Not interested" & Hidden Artists) ──────────────────

  Future<void> hideTrack(Track track) async {
    final normKey = normalizedTrackKey(track);
    final normArtist = normalizePrimaryArtist(track.artist);
    final now = DateTime.now().millisecondsSinceEpoch;
    await customStatement(
      '''
      INSERT OR REPLACE INTO hidden_tracks
        (track_id, normalized_key, artist, normalized_artist, created_at)
      VALUES (?, ?, ?, ?, ?)
      ''',
      [track.id, normKey, track.artist, normArtist, now],
    );
    _notifyFeedbackChanged();
  }

  Future<void> unhideTrack(String trackId, String normalizedKey) async {
    await customStatement(
      'DELETE FROM hidden_tracks WHERE track_id = ? OR normalized_key = ?',
      [trackId, normalizedKey],
    );
    _notifyFeedbackChanged();
  }

  Future<void> hideArtist(String artist) async {
    final normArtist = normalizePrimaryArtist(artist);
    if (normArtist.isEmpty) return;
    final cleanName = extractPrimaryArtist(artist);
    final now = DateTime.now().millisecondsSinceEpoch;
    await customStatement(
      '''
      INSERT OR REPLACE INTO hidden_artists
        (normalized_artist, artist_name, created_at)
      VALUES (?, ?, ?)
      ''',
      [normArtist, cleanName.isNotEmpty ? cleanName : artist.trim(), now],
    );
    _notifyFeedbackChanged();
  }

  Future<void> unhideArtist(String artist) async {
    final normArtist = normalizePrimaryArtist(artist);
    if (normArtist.isEmpty) return;
    await customStatement(
      'DELETE FROM hidden_artists WHERE normalized_artist = ?',
      [normArtist],
    );
    _notifyFeedbackChanged();
  }

  Future<void> clearAllHiddenFeedback() async {
    await customStatement('DELETE FROM hidden_tracks');
    await customStatement('DELETE FROM hidden_artists');
    _notifyFeedbackChanged();
  }

  Future<HiddenFeedbackSnapshot> getHiddenFeedbackSnapshot() async {
    final trackRows = await customSelect(
      'SELECT track_id, normalized_key, normalized_artist FROM hidden_tracks',
    ).get();
    final artistRows = await customSelect(
      'SELECT normalized_artist FROM hidden_artists',
    ).get();

    final ids = <String>{};
    final keys = <String>{};
    final dislikeCounts = <String, int>{};
    for (final row in trackRows) {
      final tid = row.read<String>('track_id');
      final key = row.read<String>('normalized_key');
      final normArtist = row.read<String>('normalized_artist');
      if (tid.isNotEmpty) ids.add(tid);
      if (key.isNotEmpty) keys.add(key);
      if (normArtist.isNotEmpty) {
        dislikeCounts[normArtist] = (dislikeCounts[normArtist] ?? 0) + 1;
      }
    }

    final hiddenArtists = <String>{};
    for (final row in artistRows) {
      final normArtist = row.read<String>('normalized_artist');
      if (normArtist.isNotEmpty) hiddenArtists.add(normArtist);
    }

    return HiddenFeedbackSnapshot(
      hiddenTrackIds: ids,
      hiddenTrackKeys: keys,
      hiddenArtists: hiddenArtists,
      dislikedArtistCounts: dislikeCounts,
    );
  }

  Stream<HiddenFeedbackSnapshot> watchHiddenFeedback() async* {
    yield await getHiddenFeedbackSnapshot();
    await for (final _ in _feedbackChanges.stream) {
      yield await getHiddenFeedbackSnapshot();
    }
  }

  Stream<List<Track>> watchHiddenAwarePlaceholder() => const Stream.empty();

  // ── Liked / Followed Artists ───────────────────────────────────────────────

  Future<bool> toggleFavoriteArtist({
    required String artistId,
    required String artistName,
    String? artworkUrl,
  }) async {
    final key = canonicalArtistKey(artistName);
    if (key.isEmpty) return false;

    final existing = await customSelect(
      'SELECT canonical_key FROM liked_artists WHERE canonical_key = ?',
      variables: [Variable.withString(key)],
    ).getSingleOrNull();

    if (existing != null) {
      await customStatement(
        'DELETE FROM liked_artists WHERE canonical_key = ?',
        [key],
      );
      await CloudSyncDirtyTracker.instance.markItemDirty(
        attachedDatabase.settingsDao,
        'artists',
        key,
        deleted: true,
      );
      _notifyLikedArtistsChanged();
      return false;
    }

    final displayName = cleanDisplayArtistName(artistName);
    await customStatement(
      '''
      INSERT OR REPLACE INTO liked_artists
        (canonical_key, artist_id, artist_name, artwork_url, created_at)
      VALUES (?, ?, ?, ?, ?)
      ''',
      [
        key,
        artistId.trim().isNotEmpty ? artistId.trim() : key,
        displayName.isNotEmpty ? displayName : artistName.trim(),
        artworkUrl,
        DateTime.now().millisecondsSinceEpoch,
      ],
    );
    await CloudSyncDirtyTracker.instance.markItemDirty(
      attachedDatabase.settingsDao,
      'artists',
      key,
      deleted: false,
    );
    _notifyLikedArtistsChanged();
    return true;
  }

  void notifyLikedArtistsChangedForSync() => _notifyLikedArtistsChanged();

  Future<bool> isFavoriteArtist(String artistName) async {
    final key = canonicalArtistKey(artistName);
    if (key.isEmpty) return false;
    final row = await customSelect(
      'SELECT canonical_key FROM liked_artists WHERE canonical_key = ?',
      variables: [Variable.withString(key)],
    ).getSingleOrNull();
    return row != null;
  }

  Future<List<LikedArtistEntry>> getFavoriteArtists() async {
    final rows = await customSelect(
      '''
      SELECT canonical_key, artist_id, artist_name, artwork_url, created_at
      FROM liked_artists
      ORDER BY created_at DESC
      ''',
    ).get();
    return rows
        .map(
          (row) => LikedArtistEntry(
            canonicalKey: row.read<String>('canonical_key'),
            artistId: row.read<String>('artist_id'),
            artistName: row.read<String>('artist_name'),
            artworkUrl: row.readNullable<String>('artwork_url'),
            createdAtMs: row.read<int>('created_at'),
          ),
        )
        .toList(growable: false);
  }

  Stream<List<LikedArtistEntry>> watchFavoriteArtists() async* {
    List<LikedArtistEntry>? prev;
    bool same(List<LikedArtistEntry> next) {
      final prevList = prev;
      if (prevList == null || prevList.length != next.length) return false;
      for (var i = 0; i < next.length; i++) {
        if (prevList[i].canonicalKey != next[i].canonicalKey ||
            prevList[i].artworkUrl != next[i].artworkUrl) {
          return false;
        }
      }
      return true;
    }

    final initial = await getFavoriteArtists();
    prev = initial;
    yield initial;

    await for (final _ in _likedArtistChanges.stream) {
      final next = await getFavoriteArtists();
      if (!same(next)) {
        prev = next;
        yield next;
      }
    }
  }

  Stream<Set<String>> watchFavoriteArtistKeys() => watchFavoriteArtists().map(
    (artists) => artists.map((a) => a.canonicalKey).toSet(),
  );

  Stream<Set<String>> watchHiddenTrackKeys() =>
      watchHiddenFeedback().map((s) => s.hiddenTrackKeys);

  Stream<Set<String>> watchHiddenArtists() =>
      watchHiddenFeedback().map((s) => s.hiddenArtists);
}
