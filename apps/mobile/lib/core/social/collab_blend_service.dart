import 'dart:async';
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../audio/audio_providers.dart';
import '../../data/db/app_database.dart';
import '../../data/db/daos/library_dao.dart';
import '../../data/db/daos/settings_dao.dart';
import '../../data/db/daos/tracks_dao.dart';
import '../../data/models/track.dart';
import '../sync/cloud_sync_service.dart';
import '../utils/username_formatter.dart';

class CollabMember {
  const CollabMember({
    required this.userId,
    required this.username,
    required this.role,
    required this.joinedAtMs,
  });

  final String userId;
  final String username;
  final String role;
  final int joinedAtMs;

  factory CollabMember.fromJson(Map<String, dynamic> json) {
    return CollabMember(
      userId: json['userId']?.toString() ?? '',
      username: formatUsername(json['username']?.toString() ?? 'Listener'),
      role: json['role']?.toString() ?? 'editor',
      joinedAtMs: (json['joinedAt'] as num?)?.toInt() ?? 0,
    );
  }
}

class CollabTrackItem {
  const CollabTrackItem({
    required this.trackKey,
    required this.track,
    required this.addedByUserId,
    required this.addedByName,
    required this.addedAtMs,
  });

  final String trackKey;
  final Track track;
  final String addedByUserId;
  final String addedByName;
  final int addedAtMs;
}

class CollabPlaylistDetails {
  const CollabPlaylistDetails({
    required this.id,
    required this.inviteCode,
    required this.ownerId,
    required this.name,
    required this.isLocked,
    required this.version,
    required this.updatedAtMs,
    this.status = 'active',
    this.endedAtMs,
    required this.members,
    required this.tracks,
  });

  final String id;
  final String inviteCode;
  final String ownerId;
  final String name;
  final bool isLocked;
  final int version;
  final int updatedAtMs;
  final String status;
  final int? endedAtMs;
  final List<CollabMember> members;
  final List<CollabTrackItem> tracks;

  bool get isEnded => status == 'ended';

  bool get hasActiveCollab => !isEnded && id.trim().isNotEmpty;

  static Track _parseWorkerTrack(Map<String, dynamic> raw, String fallbackKey) {
    final source = (raw['source'] ?? raw['provider'] ?? 'youtube').toString();
    final sourceId =
        (raw['sourceId'] ?? raw['providerTrackId'] ?? raw['id'] ?? fallbackKey)
            .toString();
    final id = (raw['id'] ?? sourceId).toString();
    final durationMs = (raw['durationMs'] as num?)?.toInt() ??
        (((raw['duration'] as num?)?.toDouble() ?? 0) * 1000).round();
    final art = (raw['artworkUrl'] ?? raw['albumArt'])?.toString();
    return Track(
      id: id.isEmpty ? fallbackKey : id,
      title: raw['title']?.toString() ?? 'Unknown Track',
      artist: raw['artist']?.toString() ?? 'Unknown Artist',
      album: raw['album']?.toString(),
      durationMs: durationMs,
      artworkUrl: art != null && art.isNotEmpty ? art : null,
      source: source.isEmpty ? 'youtube' : source,
      sourceId: sourceId.isEmpty ? id : sourceId,
    );
  }

  factory CollabPlaylistDetails.fromJson(Map<String, dynamic> json) {
    final pl = (json['playlist'] as Map?)?.cast<String, dynamic>() ?? json;
    final rawMembers = (json['members'] as List?) ?? const [];
    final rawTracks = (json['tracks'] as List?) ?? const [];

    return CollabPlaylistDetails(
      id: pl['id']?.toString() ?? '',
      inviteCode: pl['inviteCode']?.toString() ?? '',
      ownerId: pl['ownerId']?.toString() ?? '',
      name: pl['name']?.toString() ?? 'Collaborative Playlist',
      isLocked: pl['isLocked'] == true || pl['isLocked'] == 1,
      version: (pl['version'] as num?)?.toInt() ?? 1,
      updatedAtMs: (pl['updatedAt'] as num?)?.toInt() ?? 0,
      status: pl['status']?.toString() == 'ended' ? 'ended' : 'active',
      endedAtMs: (pl['endedAt'] as num?)?.toInt(),
      members: rawMembers
          .whereType<Map>()
          .map((m) => CollabMember.fromJson(m.cast<String, dynamic>()))
          .toList(),
      tracks: rawTracks.whereType<Map>().map((t) {
        final map = t.cast<String, dynamic>();
        final trackKey = map['trackKey']?.toString() ?? map['id']?.toString() ?? '';
        final parsedTrack = _parseWorkerTrack(map, trackKey);
        return CollabTrackItem(
          trackKey: trackKey.isEmpty ? parsedTrack.id : trackKey,
          track: parsedTrack,
          addedByUserId: map['addedByUserId']?.toString() ?? '',
          addedByName: formatUsername(map['addedByName']?.toString() ?? 'Listener'),
          addedAtMs: (map['addedAt'] as num?)?.toInt() ?? 0,
        );
      }).toList(),
    );
  }
}

class FriendBlendTrack {
  const FriendBlendTrack({
    required this.track,
    required this.originLabel,
  });

  final Track track;
  final String originLabel;
}

class FriendBlendModel {
  const FriendBlendModel({
    required this.id,
    required this.inviteCode,
    required this.userAId,
    required this.userAName,
    required this.userBId,
    required this.userBName,
    required this.isPending,
    required this.matchPercent,
    required this.sharedVibeLabel,
    required this.tracks,
    required this.refreshedAtMs,
    required this.refreshesRemaining,
    required this.createdAtMs,
  });

  final String id;
  final String inviteCode;
  final String userAId;
  final String userAName;
  final String userBId;
  final String userBName;
  final bool isPending;
  final int matchPercent;
  final String sharedVibeLabel;
  final List<FriendBlendTrack> tracks;
  final int refreshedAtMs;
  final int refreshesRemaining;
  final int createdAtMs;

  String get displayTitle =>
      isPending ? '$userAName\'s Blend Invite' : '$userAName + $userBName';

  factory FriendBlendModel.fromJson(Map<String, dynamic> json) {
    final rawTracks = (json['tracks'] as List?) ?? const [];
    final tracks = rawTracks.whereType<Map>().map((t) {
      final map = t.cast<String, dynamic>();
      final track = CollabPlaylistDetails._parseWorkerTrack(
        map,
        map['id']?.toString() ?? '',
      );
      return FriendBlendTrack(
        track: track,
        originLabel: map['originLabel']?.toString() ?? '',
      );
    }).toList();

    return FriendBlendModel(
      id: json['id']?.toString() ?? '',
      inviteCode: json['inviteCode']?.toString() ?? '',
      userAId: json['userAId']?.toString() ?? '',
      userAName: formatUsername(json['userAName']?.toString() ?? 'Listener'),
      userBId: json['userBId']?.toString() ?? '',
      userBName: formatUsername(json['userBName']?.toString() ?? ''),
      isPending: json['isPending'] == true,
      matchPercent: (json['matchPercent'] as num?)?.toInt() ?? 0,
      sharedVibeLabel: json['sharedVibeLabel']?.toString() ?? '',
      tracks: tracks,
      refreshedAtMs: (json['refreshedAt'] as num?)?.toInt() ?? 0,
      refreshesRemaining: (json['refreshesRemaining'] as num?)?.toInt() ?? 3,
      createdAtMs: (json['createdAt'] as num?)?.toInt() ?? 0,
    );
  }
}

class CollabBlendService {
  CollabBlendService({
    required this.cloudSync,
    required this.settingsDao,
    this.libraryDao,
  });

  final CloudSyncService cloudSync;
  final SettingsDao settingsDao;
  final LibraryDao? libraryDao;

  final Map<String, CollabPlaylistDetails> _optimisticActiveCollabs =
      <String, CollabPlaylistDetails>{};
  final Set<String> _endedCollabIds = <String>{};

  List<CollabPlaylistDetails> get optimisticActiveCollabs =>
      _optimisticActiveCollabs.values
          .where((c) => c.hasActiveCollab && !_endedCollabIds.contains(c.id))
          .toList(growable: false);

  void recordOptimisticCollab(CollabPlaylistDetails details) {
    if (!details.hasActiveCollab) return;
    _endedCollabIds.remove(details.id);
    _optimisticActiveCollabs[details.id] = details;
  }

  void clearOptimisticCollab(String playlistId) {
    _optimisticActiveCollabs.remove(playlistId);
    _endedCollabIds.add(playlistId);
  }

  Future<String?> _resolvedUsername() async {
    final raw = await settingsDao.getSetting('melo_username');
    final clean = formatUsername(raw ?? '');
    return clean.isEmpty ? null : clean;
  }

  Future<({bool ok, List<CollabPlaylistDetails> playlists, String? error})>
  fetchCollabPlaylists() async {
    final res = await cloudSync.authedRequest('/api/collab');
    if (!res.ok || res.data == null) {
      return (ok: false, playlists: const <CollabPlaylistDetails>[], error: res.error);
    }
    final raw = (res.data!['playlists'] as List?) ?? const [];
    final list = raw
        .whereType<Map>()
        .map((m) => CollabPlaylistDetails.fromJson(m.cast<String, dynamic>()))
        .where((p) => p.id.isNotEmpty)
        .toList();
    return (ok: true, playlists: list, error: null);
  }

  Future<({bool ok, CollabPlaylistDetails? details, String? error})>
  createCollabPlaylist({
    required String name,
    String? playlistId,
    List<Track> tracks = const [],
    LibraryDao? libraryDaoOverride,
  }) async {
    final username = await _resolvedUsername();
    final res = await cloudSync.authedRequest(
      '/api/collab/create',
      method: 'POST',
      body: <String, dynamic>{
        'name': name,
        'playlistId': ?(playlistId != null && playlistId.isNotEmpty ? playlistId : null),
        'username': ?username,
        'tracks': tracks
            .map(
              (t) => <String, dynamic>{
                'id': t.id,
                'providerTrackId': t.sourceId,
                'source': t.source,
                'sourceId': t.sourceId,
                'title': t.title,
                'artist': t.artist,
                'album': t.album ?? '',
                'albumArt': t.artworkUrl ?? '',
                'artworkUrl': t.artworkUrl ?? '',
                'durationMs': t.durationMs,
                'duration': (t.durationMs / 1000).round(),
              },
            )
            .toList(),
      },
    );
    if (!res.ok || res.data == null) {
      return (ok: false, details: null, error: res.error);
    }
    final details = CollabPlaylistDetails.fromJson(res.data!);
    recordOptimisticCollab(details);
    final dao = libraryDaoOverride ?? libraryDao;
    final targetPlaylistId = (playlistId != null && playlistId.isNotEmpty)
        ? playlistId
        : details.id;
    if (dao != null && targetPlaylistId.isNotEmpty && details.id.isNotEmpty) {
      await dao.upsertPlaylist(id: targetPlaylistId, name: details.name.isNotEmpty ? details.name : name);
      await dao.setPlaylistCollabMeta(
        targetPlaylistId,
        collabId: details.id,
        collabRole: 'owner',
        collabStatus: 'active',
        inviteCode: details.inviteCode,
        ownerId: details.ownerId,
        updatedAtMs: details.updatedAtMs > 0
            ? details.updatedAtMs
            : DateTime.now().millisecondsSinceEpoch,
        markPersonalSyncDirty: true,
      );
    }
    return (
      ok: true,
      details: details,
      error: null,
    );
  }

  final StreamController<String> _endedNotices =
      StreamController<String>.broadcast();
  Stream<String> get endedCollabNotices => _endedNotices.stream;

  Future<({bool ok, CollabPlaylistDetails? details, String? error})>
  joinCollabPlaylist(
    String inviteCode, {
    LibraryDao? libraryDaoOverride,
  }) async {
    final username = await _resolvedUsername();
    final res = await cloudSync.authedRequest(
      '/api/collab/join',
      method: 'POST',
      body: <String, dynamic>{
        'inviteCode': inviteCode.trim().toUpperCase(),
        'username': ?username,
      },
    );
    if (!res.ok || res.data == null) {
      return (ok: false, details: null, error: res.error);
    }
    final details = CollabPlaylistDetails.fromJson(res.data!);
    recordOptimisticCollab(details);
    final dao = libraryDaoOverride ?? libraryDao;
    if (dao != null && details.id.isNotEmpty) {
      await dao.upsertPlaylist(id: details.id, name: details.name);
      await dao.setPlaylistCollabMeta(
        details.id,
        collabId: details.id,
        collabRole: 'editor',
        collabStatus: 'active',
        inviteCode: details.inviteCode,
        ownerId: details.ownerId,
        updatedAtMs: details.updatedAtMs > 0
            ? details.updatedAtMs
            : DateTime.now().millisecondsSinceEpoch,
        markPersonalSyncDirty: false,
      );
    }
    return (
      ok: true,
      details: details,
      error: null,
    );
  }

  Future<({bool ok, CollabPlaylistDetails? details, String? error})>
  getCollabPlaylist(String playlistId) async {
    final res = await cloudSync.authedRequest(
      '/api/collab/${Uri.encodeComponent(playlistId)}',
    );
    if (!res.ok || res.data == null) {
      return (ok: false, details: null, error: res.error);
    }
    return (
      ok: true,
      details: CollabPlaylistDetails.fromJson(res.data!),
      error: null,
    );
  }

  Future<({bool ok, CollabPlaylistDetails? details, String? error})>
  syncCollabChanges({
    required String playlistId,
    required List<Map<String, dynamic>> changes,
    String? name,
  }) async {
    final username = await _resolvedUsername();
    final res = await cloudSync.authedRequest(
      '/api/collab/${Uri.encodeComponent(playlistId)}/sync',
      method: 'POST',
      body: <String, dynamic>{
        'changes': changes,
        'name': ?name,
        'username': ?username,
      },
    );
    if (!res.ok || res.data == null) {
      return (ok: false, details: null, error: res.error);
    }
    return (
      ok: true,
      details: CollabPlaylistDetails.fromJson(res.data!),
      error: null,
    );
  }

  Future<({bool ok, CollabPlaylistDetails? details, String? error})>
  updateCollabSettings({
    required String playlistId,
    bool? isLocked,
    bool regenerateCode = false,
    String? name,
    String? removeUserId,
  }) async {
    final res = await cloudSync.authedRequest(
      '/api/collab/${Uri.encodeComponent(playlistId)}/settings',
      method: 'POST',
      body: <String, dynamic>{
        'isLocked': ?isLocked,
        if (regenerateCode) 'regenerateCode': true,
        'name': ?name,
        'removeUserId':
            ?(removeUserId != null && removeUserId.isNotEmpty
                ? removeUserId
                : null),
      },
    );
    if (!res.ok || res.data == null) {
      return (ok: false, details: null, error: res.error);
    }
    return (
      ok: true,
      details: CollabPlaylistDetails.fromJson(res.data!),
      error: null,
    );
  }

  Future<({bool ok, int? statusCode, CollabPlaylistDetails? details, String? error})>
  endCollabPlaylist(String playlistId) async {
    final res = await cloudSync.authedRequest(
      '/api/collab/${Uri.encodeComponent(playlistId)}/end',
      method: 'POST',
      body: const <String, dynamic>{},
    );
    if (!res.ok || res.data == null) {
      return (
        ok: false,
        statusCode: res.statusCode,
        details: null,
        error: res.error,
      );
    }
    return (
      ok: true,
      statusCode: res.statusCode,
      details: CollabPlaylistDetails.fromJson(res.data!),
      error: null,
    );
  }

  /// Owner action: pull latest tracks from server, call POST /api/collab/:id/end,
  /// clear local collab metadata (with 404/409/410 safe detach fallback), bump
  /// updatedAt, and mark personal bucket dirty.
  Future<({bool ok, String? error})> removeCollaborationAsOwner({
    required String playlistId,
    required String playlistName,
    required LibraryDao libraryDao,
    required TracksDao tracksDao,
    int? nowMs,
  }) async {
    final latestRes = await getCollabPlaylist(playlistId);
    final stamp = nowMs ?? DateTime.now().millisecondsSinceEpoch;
    final frozenTracks = latestRes.ok && latestRes.details != null
        ? latestRes.details!.tracks.map((e) => e.track).toList(growable: false)
        : null;

    final endRes = await endCollabPlaylist(playlistId);
    final safeDetachFallback =
        endRes.statusCode == 404 ||
        endRes.statusCode == 409 ||
        endRes.statusCode == 410;
    if (!endRes.ok && !safeDetachFallback) {
      return (
        ok: false,
        error: endRes.error ?? 'Could not remove collaboration right now.',
      );
    }
    final existingLocalTracks = await libraryDao.getPlaylistTracks(playlistId);
    final finalTracks =
        (frozenTracks != null && frozenTracks.isNotEmpty)
        ? frozenTracks
        : (endRes.details != null && endRes.details!.tracks.isNotEmpty)
        ? endRes.details!.tracks.map((e) => e.track).toList(growable: false)
        : existingLocalTracks;

    await libraryDao.upsertPlaylist(
      id: playlistId,
      name: endRes.details?.name.isNotEmpty == true
          ? endRes.details!.name
          : playlistName,
    );
    if (finalTracks.isNotEmpty) {
      await tracksDao.upsertTracks(finalTracks);
      await libraryDao.replacePlaylistTracks(
        playlistId: playlistId,
        trackIds: finalTracks.map((t) => t.id).toList(growable: false),
      );
    }
    clearOptimisticCollab(playlistId);
    await libraryDao.setPlaylistCollabMeta(
      playlistId,
      collabId: null,
      collabRole: null,
      collabStatus: null,
      inviteCode: null,
      ownerId: null,
      updatedAtMs: stamp,
      markPersonalSyncDirty: true,
    );
    return (ok: true, error: null);
  }

  /// Reconciles local SQLite playlist states against active & ended server
  /// collaborative playlists so secondary owner devices and collaborators detach
  /// smoothly with final frozen tracks intact.
  Future<List<CollabPlaylistDetails>> reconcileServerCollabs({
    required List<CollabPlaylistDetails> serverPlaylists,
    required LibraryDao libraryDao,
    required TracksDao tracksDao,
    String? currentUserId,
  }) async {
    final active = <CollabPlaylistDetails>[];
    final localMeta = await libraryDao.getAllPlaylistCollabMeta();
    final existingIds = localMeta.keys.toSet();

    for (final details in serverPlaylists) {
      if (details.id.isEmpty) continue;
      if (details.isEnded) {
        clearOptimisticCollab(details.id);
        final existing = localMeta[details.id];
        final wasCollabLocally = existing?.hasActiveCollab ?? false;
        final isOwner = currentUserId != null &&
            currentUserId.isNotEmpty &&
            details.ownerId == currentUserId;
        if (wasCollabLocally || !existingIds.contains(details.id)) {
          await libraryDao.upsertPlaylist(id: details.id, name: details.name);
          final finalTracks =
              details.tracks.map((e) => e.track).toList(growable: false);
          if (finalTracks.isNotEmpty) {
            await tracksDao.upsertTracks(finalTracks);
            await libraryDao.replacePlaylistTracks(
              playlistId: details.id,
              trackIds: finalTracks.map((t) => t.id).toList(growable: false),
            );
          }
          await libraryDao.setPlaylistCollabMeta(
            details.id,
            collabId: null,
            collabRole: null,
            collabStatus: null,
            inviteCode: null,
            ownerId: null,
            updatedAtMs: details.endedAtMs ?? details.updatedAtMs,
            markPersonalSyncDirty: isOwner,
          );
          if (wasCollabLocally && !isOwner && !_endedNotices.isClosed) {
            _endedNotices.add(
              'Collaboration ended — saved "${details.name}" as a personal copy',
            );
          }
        }
        continue;
      }

      _endedCollabIds.remove(details.id);
      _optimisticActiveCollabs[details.id] = details;
      active.add(details);
      final isOwner = currentUserId != null &&
          currentUserId.isNotEmpty &&
          details.ownerId == currentUserId;
      await libraryDao.upsertPlaylist(id: details.id, name: details.name);
      final tracks = details.tracks.map((e) => e.track).toList(growable: false);
      if (tracks.isNotEmpty) {
        await tracksDao.upsertTracks(tracks);
        await libraryDao.replacePlaylistTracks(
          playlistId: details.id,
          trackIds: tracks.map((t) => t.id).toList(growable: false),
        );
      }
      await libraryDao.setPlaylistCollabMeta(
        details.id,
        collabId: details.id,
        collabRole: isOwner ? 'owner' : 'editor',
        collabStatus: 'active',
        inviteCode: details.inviteCode,
        ownerId: details.ownerId,
        updatedAtMs: details.updatedAtMs,
        markPersonalSyncDirty: false,
      );
    }
    final activeIds = active.map((c) => c.id).toSet();
    for (final opt in optimisticActiveCollabs) {
      if (!activeIds.contains(opt.id)) {
        active.add(opt);
      }
    }
    return active;
  }

  Future<({bool ok, List<FriendBlendModel> blends, String? error})>
  fetchFriendBlends() async {
    final res = await cloudSync.authedRequest('/api/blend');
    if (!res.ok || res.data == null) {
      return (ok: false, blends: const <FriendBlendModel>[], error: res.error);
    }
    final raw = (res.data!['blends'] as List?) ?? const [];
    final blends = raw
        .whereType<Map>()
        .map((m) => FriendBlendModel.fromJson(m.cast<String, dynamic>()))
        .where((b) => b.id.isNotEmpty)
        .toList();
    return (ok: true, blends: blends, error: null);
  }

  Future<({bool ok, FriendBlendModel? blend, String? error})>
  createFriendBlend() async {
    final username = await _resolvedUsername();
    final res = await cloudSync.authedRequest(
      '/api/blend/create',
      method: 'POST',
      body: <String, dynamic>{'username': ?username},
    );
    if (!res.ok || res.data == null || res.data!['blend'] is! Map) {
      return (ok: false, blend: null, error: res.error);
    }
    return (
      ok: true,
      blend: FriendBlendModel.fromJson(
        (res.data!['blend'] as Map).cast<String, dynamic>(),
      ),
      error: null,
    );
  }

  Future<({bool ok, FriendBlendModel? blend, String? error})>
  joinFriendBlend(String inviteCode) async {
    final username = await _resolvedUsername();
    final res = await cloudSync.authedRequest(
      '/api/blend/join',
      method: 'POST',
      body: <String, dynamic>{
        'inviteCode': inviteCode.trim().toUpperCase(),
        'username': ?username,
      },
    );
    if (!res.ok || res.data == null || res.data!['blend'] is! Map) {
      return (ok: false, blend: null, error: res.error);
    }
    return (
      ok: true,
      blend: FriendBlendModel.fromJson(
        (res.data!['blend'] as Map).cast<String, dynamic>(),
      ),
      error: null,
    );
  }

  Future<({bool ok, FriendBlendModel? blend, String? error})>
  refreshFriendBlend(String blendId) async {
    final res = await cloudSync.authedRequest(
      '/api/blend/${Uri.encodeComponent(blendId)}/refresh',
      method: 'POST',
      body: const <String, dynamic>{},
    );
    if (!res.ok || res.data == null || res.data!['blend'] is! Map) {
      return (ok: false, blend: null, error: res.error);
    }
    return (
      ok: true,
      blend: FriendBlendModel.fromJson(
        (res.data!['blend'] as Map).cast<String, dynamic>(),
      ),
      error: null,
    );
  }
}

// ── Sonic Time Capsule (Local SQLite only, 0 D1 writes) ──────────────────────

class TimeCapsuleModel {
  const TimeCapsuleModel({
    required this.id,
    required this.title,
    required this.note,
    required this.tracks,
    required this.unlockAtMs,
    this.openedAtMs,
    required this.createdAtMs,
  });

  final String id;
  final String title;
  final String note;
  final List<Track> tracks;
  final int unlockAtMs;
  final int? openedAtMs;
  final int createdAtMs;

  bool isUnlocked([int? nowMs]) =>
      (nowMs ?? DateTime.now().millisecondsSinceEpoch) >= unlockAtMs;

  static String encodeLink({
    required String title,
    required String note,
    required int unlockAtMs,
    required List<Track> tracks,
  }) {
    final payload = <String, dynamic>{
      'v': 1,
      't': title.trim(),
      'n': note.trim(),
      'u': unlockAtMs,
      's': tracks
          .take(5)
          .map(
            (tr) => <String, dynamic>{
              'i': tr.sourceId.isNotEmpty ? tr.sourceId : tr.id,
              'p': tr.source,
              't': tr.title,
              'a': tr.artist,
              'al': tr.album ?? '',
              'img': tr.artworkUrl ?? '',
              'd': (tr.durationMs / 1000).round(),
            },
          )
          .toList(),
    };
    final encoded = base64Url
        .encode(utf8.encode(jsonEncode(payload)))
        .replaceAll('=', '');
    return 'melo://capsule?d=$encoded';
  }

  static TimeCapsuleModel? decodeLink(String rawUrl) {
    final trimmed = rawUrl.trim();
    final idx = trimmed.indexOf('?d=');
    if (!trimmed.startsWith('melo://capsule') || idx < 0) return null;
    final token = trimmed.substring(idx + 3).split('&').first.trim();
    if (token.isEmpty) return null;
    try {
      final normalized = base64Url.normalize(token);
      final parsed = jsonDecode(utf8.decode(base64Url.decode(normalized)));
      if (parsed is! Map) return null;
      final title = parsed['t']?.toString().trim() ?? '';
      final unlockAt = (parsed['u'] as num?)?.toInt() ?? 0;
      final songs = (parsed['s'] as List?) ?? const [];
      if (title.isEmpty || unlockAt <= 0 || songs.isEmpty) return null;
      final tracks = songs.whereType<Map>().take(5).map((item) {
        final rawId = item['i']?.toString() ?? '';
        final src = item['p']?.toString() ?? 'youtube';
        return Track(
          id: rawId.isNotEmpty ? rawId : '${item['t']}-${item['a']}',
          title: item['t']?.toString() ?? '',
          artist: item['a']?.toString() ?? '',
          album: item['al']?.toString(),
          durationMs: ((item['d'] as num?)?.toInt() ?? 0) * 1000,
          artworkUrl: item['img']?.toString(),
          source: src,
          sourceId: rawId,
        );
      }).toList();
      if (tracks.isEmpty) return null;
      final now = DateTime.now().millisecondsSinceEpoch;
      return TimeCapsuleModel(
        id: 'cap_${now}_${title.hashCode.abs()}',
        title: title,
        note: parsed['n']?.toString() ?? '',
        tracks: tracks,
        unlockAtMs: unlockAt,
        createdAtMs: now,
      );
    } catch (_) {
      return null;
    }
  }
}

class TimeCapsuleRepository {
  TimeCapsuleRepository(this.db);

  final AppDatabase db;

  Future<void> _ensureTable() async {
    await db.customStatement('''
      CREATE TABLE IF NOT EXISTS time_capsules (
        id TEXT PRIMARY KEY,
        title TEXT NOT NULL,
        note TEXT NOT NULL,
        tracks_json TEXT NOT NULL,
        unlock_at INTEGER NOT NULL,
        opened_at INTEGER,
        created_at INTEGER NOT NULL
      );
    ''');
  }

  Future<List<TimeCapsuleModel>> listCapsules() async {
    await _ensureTable();
    final rows = await db
        .customSelect(
          'SELECT id, title, note, tracks_json, unlock_at, opened_at, created_at FROM time_capsules ORDER BY unlock_at ASC',
        )
        .get();
    final out = <TimeCapsuleModel>[];
    for (final row in rows) {
      var tracks = <Track>[];
      try {
        final raw = jsonDecode(row.read<String>('tracks_json'));
        if (raw is List) {
          tracks = raw
              .whereType<Map>()
              .map((m) => Track.fromJson(m.cast<String, dynamic>()))
              .toList();
        }
      } catch (_) {}
      out.add(
        TimeCapsuleModel(
          id: row.read<String>('id'),
          title: row.read<String>('title'),
          note: row.read<String>('note'),
          tracks: tracks,
          unlockAtMs: row.read<int>('unlock_at'),
          openedAtMs: row.readNullable<int>('opened_at'),
          createdAtMs: row.read<int>('created_at'),
        ),
      );
    }
    return out;
  }

  Future<TimeCapsuleModel> createCapsule({
    required String title,
    required String note,
    required List<Track> tracks,
    required int unlockAtMs,
    int? nowMs,
  }) async {
    await _ensureTable();
    final now = nowMs ?? DateTime.now().millisecondsSinceEpoch;
    final cleanTitle =
        title.trim().isEmpty ? 'Sonic Capsule' : title.trim().substring(0, title.trim().length > 80 ? 80 : title.trim().length);
    final cleanNote =
        note.trim().substring(0, note.trim().length > 280 ? 280 : note.trim().length);
    final clipped = tracks.take(5).toList();
    final id = 'cap_${now}_${cleanTitle.hashCode.abs()}';
    await db.customStatement(
      'INSERT OR REPLACE INTO time_capsules (id, title, note, tracks_json, unlock_at, opened_at, created_at) VALUES (?, ?, ?, ?, ?, NULL, ?)',
      [
        id,
        cleanTitle,
        cleanNote,
        jsonEncode(clipped.map((t) => t.toJson()).toList()),
        unlockAtMs,
        now,
      ],
    );
    return TimeCapsuleModel(
      id: id,
      title: cleanTitle,
      note: cleanNote,
      tracks: clipped,
      unlockAtMs: unlockAtMs,
      createdAtMs: now,
    );
  }

  Future<void> markOpened(String id, {int? nowMs}) async {
    await _ensureTable();
    final now = nowMs ?? DateTime.now().millisecondsSinceEpoch;
    await db.customStatement(
      'UPDATE time_capsules SET opened_at = COALESCE(opened_at, ?) WHERE id = ?',
      [now, id],
    );
  }

  Future<void> deleteCapsule(String id) async {
    await _ensureTable();
    await db.customStatement('DELETE FROM time_capsules WHERE id = ?', [id]);
  }
}

final collabBlendServiceProvider = Provider<CollabBlendService>((ref) {
  return CollabBlendService(
    cloudSync: ref.watch(cloudSyncServiceProvider),
    settingsDao: ref.watch(settingsDaoProvider),
    libraryDao: ref.watch(libraryDaoProvider),
  );
});

final localCollabMetaProvider =
    StreamProvider<Map<String, PlaylistCollabMeta>>((ref) {
  return ref.watch(libraryDaoProvider).watchAllPlaylistCollabMeta();
});

final collabPlaylistsProvider = FutureProvider<List<CollabPlaylistDetails>>((
  ref,
) async {
  ref.watch(collabSyncRevisionProvider);
  final svc = ref.watch(collabBlendServiceProvider);
  final sync = ref.watch(cloudSyncControllerProvider);
  if (!sync.isSignedIn) return svc.optimisticActiveCollabs;
  final res = await svc.fetchCollabPlaylists();
  if (!res.ok) return svc.optimisticActiveCollabs;
  final session = await ref.read(cloudSyncServiceProvider).loadSession();
  final active = await svc.reconcileServerCollabs(
    serverPlaylists: res.playlists,
    libraryDao: ref.read(libraryDaoProvider),
    tracksDao: ref.read(tracksDaoProvider),
    currentUserId: session?.userId,
  );
  ref.invalidate(playlistsStreamProvider);
  return active;
});

final endedCollabNoticesProvider = StreamProvider<String>((ref) {
  return ref.watch(collabBlendServiceProvider).endedCollabNotices;
});

final friendBlendsProvider = FutureProvider<List<FriendBlendModel>>((ref) async {
  final sync = ref.watch(cloudSyncControllerProvider);
  if (!sync.isSignedIn) return const <FriendBlendModel>[];
  final res = await ref.watch(collabBlendServiceProvider).fetchFriendBlends();
  return res.blends;
});

final timeCapsuleRepositoryProvider = Provider<TimeCapsuleRepository>((ref) {
  return TimeCapsuleRepository(ref.watch(appDatabaseProvider));
});

final timeCapsulesProvider = FutureProvider<List<TimeCapsuleModel>>((ref) async {
  return ref.watch(timeCapsuleRepositoryProvider).listCapsules();
});
