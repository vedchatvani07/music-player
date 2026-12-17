import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import '../../data/db/daos/settings_dao.dart';
import '../jam/wavelength_models.dart';

const String defaultCloudSyncBaseUrl = 'https://melo-jam.melo-ved.workers.dev';
const Duration autoPullCooldown = Duration(seconds: 60);
const Duration autoPushCooldown = Duration(seconds: 60);
const Duration manualSyncCooldown = Duration(seconds: 15);

/// Origin trigger sent to the Cloud Sync backend for quota accounting.
enum SyncTrigger {
  manual('manual'),
  autoOpen('auto_open'),
  autoClose('auto_close');

  const SyncTrigger(this.wireValue);
  final String wireValue;
}

const String cloudSyncMetaSettingKey = 'cloud_sync_meta_v1';

const List<String> syncBucketKeys = <String>[
  'favorites',
  'playlists',
  'artists',
  'pinned_styles',
  'settings',
  'taste_profile',
];

String normalizeCloudSyncHttpUrl(String? rawUrl) {
  final clean = (rawUrl ?? defaultCloudSyncBaseUrl)
      .trim()
      .replaceFirst(RegExp(r'/+$'), '');
  if (clean.isEmpty) return defaultCloudSyncBaseUrl;
  if (clean.startsWith('wss://')) return 'https://${clean.substring(6)}';
  if (clean.startsWith('ws://')) return 'http://${clean.substring(5)}';
  if (clean.startsWith('https://') || clean.startsWith('http://')) return clean;
  return 'https://$clean';
}

String cloudSyncBaseUrlFromRelay([String? relayWsUrl]) =>
    normalizeCloudSyncHttpUrl(relayWsUrl ?? defaultWavelengthServerWsUrl);

String canonicalSyncSourcePrefix(String? rawSource) {
  final clean = (rawSource ?? 'youtube').trim().toLowerCase();
  if (clean.isEmpty || clean == 'local' || clean == 'youtube') return 'yt';
  if (clean == 'jiosaavn') return 'js';
  if (clean == 'soundcloud') return 'sc';
  if (clean == 'bandcamp') return 'bc';
  if (clean == 'lossless') return 'lossless';
  return clean;
}

String stripSyncTrackPrefix(String rawId) {
  final clean = rawId.trim();
  final idx = clean.indexOf(':');
  return idx >= 0 ? clean.substring(idx + 1).trim() : clean;
}

String canonicalSyncTrackKey(String rawId, {String? source}) {
  final clean = rawId.trim();
  if (clean.isEmpty) return '';
  final idx = clean.indexOf(':');
  final bareId = idx >= 0 ? clean.substring(idx + 1).trim() : clean;
  if (bareId.isEmpty) return '';
  final existingPrefix = idx > 0 ? clean.substring(0, idx).trim().toLowerCase() : '';
  final prefix = existingPrefix.isNotEmpty
      ? existingPrefix
      : canonicalSyncSourcePrefix(source);
  return '$prefix:$bareId';
}

String canonicalSyncArtistKey(String rawName) {
  return rawName
      .trim()
      .toLowerCase()
      .replaceAll(RegExp(r'\s+'), ' ')
      .replaceFirst(RegExp(r'^the\s+'), '')
      .trim();
}

class SyncQuotaStatus {
  const SyncQuotaStatus({
    required this.utcDate,
    required this.manualUsed,
    required this.manualLimit,
    required this.manualRemaining,
    required this.autoUsed,
    required this.autoLimit,
    required this.autoRemaining,
    required this.resetAtMs,
  });

  final String utcDate;
  final int manualUsed;
  final int manualLimit;
  final int manualRemaining;
  final int autoUsed;
  final int autoLimit;
  final int autoRemaining;
  final int resetAtMs;

  Map<String, dynamic> toJson() => <String, dynamic>{
        'utcDate': utcDate,
        'manualUsed': manualUsed,
        'manualLimit': manualLimit,
        'manualRemaining': manualRemaining,
        'autoUsed': autoUsed,
        'autoLimit': autoLimit,
        'autoRemaining': autoRemaining,
        'resetAtMs': resetAtMs,
      };

  static SyncQuotaStatus? tryFromJson(dynamic raw) {
    if (raw is! Map) return null;
    final map = raw.cast<String, dynamic>();
    final limit = (map['manualLimit'] as num?)?.toInt() ?? 3;
    final autoLimit = (map['autoLimit'] as num?)?.toInt() ?? 20;
    final used = (map['manualUsed'] as num?)?.toInt() ?? 0;
    final autoUsed = (map['autoUsed'] as num?)?.toInt() ?? 0;
    return SyncQuotaStatus(
      utcDate: (map['utcDate'] ?? '').toString(),
      manualUsed: used,
      manualLimit: limit,
      manualRemaining:
          (map['manualRemaining'] as num?)?.toInt() ?? math.max(0, limit - used),
      autoUsed: autoUsed,
      autoLimit: autoLimit,
      autoRemaining:
          (map['autoRemaining'] as num?)?.toInt() ??
          math.max(0, autoLimit - autoUsed),
      resetAtMs: (map['resetAtMs'] as num?)?.toInt() ?? 0,
    );
  }
}

class CloudAuthSession {
  const CloudAuthSession({
    required this.accessToken,
    required this.refreshToken,
    required this.email,
    required this.userId,
  });

  final String accessToken;
  final String refreshToken;
  final String email;
  final String userId;

  Map<String, dynamic> toJson() => <String, dynamic>{
        'accessToken': accessToken,
        'refreshToken': refreshToken,
        'email': email,
        'userId': userId,
      };

  static CloudAuthSession? tryFromJson(dynamic raw) {
    if (raw is! Map) return null;
    final map = raw.cast<String, dynamic>();
    final access = (map['accessToken'] ?? '').toString().trim();
    final refresh = (map['refreshToken'] ?? '').toString().trim();
    final email = (map['email'] ?? '').toString().trim();
    final userId = (map['userId'] ?? '').toString().trim();
    if (access.isEmpty || refresh.isEmpty || email.isEmpty) return null;
    return CloudAuthSession(
      accessToken: access,
      refreshToken: refresh,
      email: email,
      userId: userId,
    );
  }
}

class CloudBucketItem {
  const CloudBucketItem({
    this.data,
    required this.updatedAtMs,
    this.deleted = false,
  });

  final dynamic data;
  final int updatedAtMs;
  final bool deleted;

  Map<String, dynamic> toJson() => <String, dynamic>{
        'data': deleted ? null : data,
        'updatedAtMs': updatedAtMs,
        'deleted': deleted,
      };

  static CloudBucketItem? tryFromJson(dynamic raw) {
    if (raw is! Map) return null;
    final map = raw.cast<String, dynamic>();
    final deleted = map['deleted'] == true;
    final ts = (map['updatedAtMs'] as num?)?.toInt() ?? 0;
    return CloudBucketItem(
      data: deleted ? null : map['data'],
      updatedAtMs: ts,
      deleted: deleted,
    );
  }
}

Map<String, CloudBucketItem> _normalizeBucketKeysForMerge(
  Map<String, CloudBucketItem> input,
  String? bucketKey,
) {
  if (bucketKey != 'favorites' && bucketKey != 'artists') {
    return input;
  }
  final out = <String, CloudBucketItem>{};
  for (final e in input.entries) {
    if (e.key.isEmpty) continue;
    final dataMap = e.value.data is Map
        ? (e.value.data as Map).cast<String, dynamic>()
        : null;
    final normKey = bucketKey == 'favorites'
        ? canonicalSyncTrackKey(
            e.key,
            source: dataMap?['source']?.toString() ?? dataMap?['provider']?.toString(),
          )
        : canonicalSyncArtistKey(dataMap?['name']?.toString() ?? e.key);
    final targetKey = normKey.isNotEmpty ? normKey : e.key;
    final prev = out[targetKey];
    if (prev == null ||
        e.value.updatedAtMs > prev.updatedAtMs ||
        (e.value.updatedAtMs == prev.updatedAtMs &&
            e.value.deleted &&
            !prev.deleted)) {
      out[targetKey] = e.value;
    }
  }
  return out;
}

Map<String, dynamic> _mergePlaylistData(
  dynamic prevRaw,
  int prevUpdatedAt,
  dynamic incRaw,
  int incUpdatedAt,
) {
  final prev = prevRaw is Map
      ? prevRaw.cast<String, dynamic>()
      : const <String, dynamic>{};
  final inc = incRaw is Map
      ? incRaw.cast<String, dynamic>()
      : const <String, dynamic>{};
  final pickLatest = incUpdatedAt >= prevUpdatedAt ? inc : prev;
  final pickFallback = incUpdatedAt >= prevUpdatedAt ? prev : inc;

  final tombstones = <String, int>{};
  for (final mapRaw in [
    prev['removedTrackTombstones'],
    inc['removedTrackTombstones'],
  ]) {
    if (mapRaw is Map) {
      for (final e in mapRaw.entries) {
        final key = canonicalSyncTrackKey(e.key.toString());
        final ts = (e.value as num?)?.toInt() ?? 0;
        if (key.isNotEmpty && ts > (tombstones[key] ?? 0)) {
          tombstones[key] = ts;
        }
      }
    }
  }

  final byKey = <String, ({Map<String, dynamic> obj, int addedAtMs})>{};
  final orderedKeys = <String>[];
  for (final listRaw in [prev['tracks'], inc['tracks']]) {
    if (listRaw is! List) continue;
    for (final rawItem in listRaw) {
      if (rawItem is! Map) continue;
      final trackObj = rawItem.cast<String, dynamic>();
      final key = canonicalSyncTrackKey(
        (trackObj['id'] ?? trackObj['sourceId'] ?? '').toString(),
        source: trackObj['source']?.toString() ?? trackObj['provider']?.toString(),
      );
      if (key.isEmpty) continue;
      final addedAt = (trackObj['addedAtMs'] as num?)?.toInt() ?? 1;
      final existing = byKey[key];
      if (existing == null) {
        orderedKeys.add(key);
        byKey[key] = (
          obj: <String, dynamic>{...trackObj, 'id': key},
          addedAtMs: addedAt,
        );
      } else if (addedAt >= existing.addedAtMs) {
        byKey[key] = (
          obj: <String, dynamic>{...existing.obj, ...trackObj, 'id': key},
          addedAtMs: addedAt,
        );
      }
    }
  }

  final mergedTracks = <Map<String, dynamic>>[];
  for (final key in orderedKeys) {
    final entry = byKey[key];
    if (entry == null) continue;
    if ((tombstones[key] ?? 0) > entry.addedAtMs) continue;
    mergedTracks.add(entry.obj);
  }

  final mergedUpdatedAt = math.max(prevUpdatedAt, incUpdatedAt);
  final prevCreated = (prev['createdAtMs'] as num?)?.toInt() ?? mergedUpdatedAt;
  final incCreated = (inc['createdAtMs'] as num?)?.toInt() ?? mergedUpdatedAt;
  return <String, dynamic>{
    'id': (pickLatest['id'] ?? pickFallback['id'] ?? '').toString(),
    'name': (pickLatest['name'] ?? pickFallback['name'] ?? 'Playlist').toString(),
    'description': pickLatest['description'] ?? pickFallback['description'],
    'artworkUrl': pickLatest['artworkUrl'] ?? pickFallback['artworkUrl'],
    'createdAtMs': math.min(prevCreated, incCreated),
    'updatedAtMs': mergedUpdatedAt,
    'removedTrackTombstones': tombstones,
    'tracks': mergedTracks,
  };
}

Map<String, CloudBucketItem> mergeCloudBucketMaps(
  Map<String, CloudBucketItem> localMapRaw,
  Map<String, CloudBucketItem> remoteMapRaw, {
  String? bucketKey,
}) {
  final localMap = _normalizeBucketKeysForMerge(localMapRaw, bucketKey);
  final remoteMap = _normalizeBucketKeysForMerge(remoteMapRaw, bucketKey);
  final merged = Map<String, CloudBucketItem>.from(localMap);

  for (final entry in remoteMap.entries) {
    if (entry.key.isEmpty) continue;
    final local = merged[entry.key];
    final remote = entry.value;
    if (local == null) {
      merged[entry.key] = CloudBucketItem(
        data: remote.deleted ? null : remote.data,
        updatedAtMs: remote.updatedAtMs,
        deleted: remote.deleted,
      );
      continue;
    }
    if (bucketKey == 'playlists' && !local.deleted && !remote.deleted) {
      merged[entry.key] = CloudBucketItem(
        data: _mergePlaylistData(
          local.data,
          local.updatedAtMs,
          remote.data,
          remote.updatedAtMs,
        ),
        updatedAtMs: math.max(local.updatedAtMs, remote.updatedAtMs),
        deleted: false,
      );
      continue;
    }
    if (remote.updatedAtMs > local.updatedAtMs ||
        (remote.updatedAtMs == local.updatedAtMs &&
            remote.deleted &&
            !local.deleted)) {
      merged[entry.key] = CloudBucketItem(
        data: remote.deleted ? null : remote.data,
        updatedAtMs: remote.updatedAtMs,
        deleted: remote.deleted,
      );
    }
  }

  if (bucketKey == 'playlists') {
    final byNormName = <String, String>{};
    for (final pid in merged.keys.toList(growable: false)) {
      final env = merged[pid];
      if (env == null || env.deleted || env.data is! Map) continue;
      final pMap = (env.data as Map).cast<String, dynamic>();
      final normName = (pMap['name'] ?? '').toString().trim().toLowerCase();
      if (normName.isEmpty) continue;
      final primaryPid = byNormName[normName];
      if (primaryPid == null || primaryPid == pid) {
        byNormName[normName] = pid;
        continue;
      }
      final primaryEnv = merged[primaryPid];
      if (primaryEnv == null || primaryEnv.deleted || primaryEnv.data is! Map) {
        byNormName[normName] = pid;
        continue;
      }
      final primaryMap = (primaryEnv.data as Map).cast<String, dynamic>();
      final primaryCreated =
          (primaryMap['createdAtMs'] as num?)?.toInt() ?? primaryEnv.updatedAtMs;
      final curCreated = (pMap['createdAtMs'] as num?)?.toInt() ?? env.updatedAtMs;
      final keepId =
          curCreated > 0 && (primaryCreated == 0 || curCreated < primaryCreated)
          ? pid
          : primaryPid;
      final dropId = keepId == pid ? primaryPid : pid;
      final keepEnv = merged[keepId]!;
      final dropEnv = merged[dropId]!;
      final mergedData = _mergePlaylistData(
        keepEnv.data,
        keepEnv.updatedAtMs,
        dropEnv.data,
        dropEnv.updatedAtMs,
      );
      mergedData['id'] = keepId;
      final stamp = math.max(
        math.max(keepEnv.updatedAtMs, dropEnv.updatedAtMs),
        DateTime.now().millisecondsSinceEpoch,
      );
      merged[keepId] = CloudBucketItem(
        data: mergedData,
        updatedAtMs: stamp,
        deleted: false,
      );
      merged[dropId] = CloudBucketItem(
        data: null,
        updatedAtMs: stamp,
        deleted: true,
      );
      byNormName[normName] = keepId;
    }
  }

  return merged;
}

class LocalSyncMeta {
  LocalSyncMeta({
    this.syncVersion = 0,
    this.syncDirty = false,
    this.autoSyncEnabled = true,
    this.lastSyncedAtMs,
    this.lastAutoPullAtMs = 0,
    this.lastAutoPushAtMs = 0,
    this.lastManualSyncAtMs = 0,
    this.quota,
    Map<String, Map<String, int>>? itemTimestamps,
    Map<String, Map<String, int>>? tombstones,
    Map<String, Map<String, int>>? playlistTrackTimestamps,
    Map<String, Map<String, int>>? playlistRemovedTracks,
  }) : itemTimestamps = itemTimestamps ?? _emptyBucketMap(),
       tombstones = tombstones ?? _emptyBucketMap(),
       playlistTrackTimestamps = playlistTrackTimestamps ?? <String, Map<String, int>>{},
       playlistRemovedTracks = playlistRemovedTracks ?? <String, Map<String, int>>{};

  int syncVersion;
  bool syncDirty;
  bool autoSyncEnabled;
  int? lastSyncedAtMs;
  int lastAutoPullAtMs;
  int lastAutoPushAtMs;
  int lastManualSyncAtMs;
  SyncQuotaStatus? quota;
  final Map<String, Map<String, int>> itemTimestamps;
  final Map<String, Map<String, int>> tombstones;
  final Map<String, Map<String, int>> playlistTrackTimestamps;
  final Map<String, Map<String, int>> playlistRemovedTracks;

  static Map<String, Map<String, int>> _emptyBucketMap() =>
      <String, Map<String, int>>{for (final k in syncBucketKeys) k: <String, int>{}};

  static Map<String, Map<String, int>> _parseBucketMap(dynamic raw) {
    final result = _emptyBucketMap();
    if (raw is! Map) return result;
    for (final k in syncBucketKeys) {
      final sub = raw[k];
      if (sub is Map) {
        for (final e in sub.entries) {
          final ts = (e.value as num?)?.toInt();
          if (ts != null && e.key.toString().isNotEmpty) {
            result[k]![e.key.toString()] = ts;
          }
        }
      }
    }
    return result;
  }

  static Map<String, Map<String, int>> _parseNestedIntMap(dynamic raw) {
    final result = <String, Map<String, int>>{};
    if (raw is! Map) return result;
    for (final entry in raw.entries) {
      final outerKey = entry.key.toString();
      if (outerKey.isEmpty || entry.value is! Map) continue;
      final inner = <String, int>{};
      for (final ie in (entry.value as Map).entries) {
        final ts = (ie.value as num?)?.toInt();
        if (ts != null && ie.key.toString().isNotEmpty) {
          inner[ie.key.toString()] = ts;
        }
      }
      result[outerKey] = inner;
    }
    return result;
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'syncVersion': syncVersion,
        'syncDirty': syncDirty,
        'autoSyncEnabled': autoSyncEnabled,
        'lastSyncedAtMs': lastSyncedAtMs,
        'lastAutoPullAtMs': lastAutoPullAtMs,
        'lastAutoPushAtMs': lastAutoPushAtMs,
        'lastManualSyncAtMs': lastManualSyncAtMs,
        if (quota != null) 'quota': quota!.toJson(),
        'itemTimestamps': itemTimestamps,
        'tombstones': tombstones,
        'playlistTrackTimestamps': playlistTrackTimestamps,
        'playlistRemovedTracks': playlistRemovedTracks,
      };

  factory LocalSyncMeta.fromJsonString(String? rawJson) {
    if (rawJson == null || rawJson.trim().isEmpty) return LocalSyncMeta();
    try {
      final decoded = jsonDecode(rawJson);
      if (decoded is! Map) return LocalSyncMeta();
      final map = decoded.cast<String, dynamic>();
      return LocalSyncMeta(
        syncVersion: math.max(0, (map['syncVersion'] as num?)?.toInt() ?? 0),
        syncDirty: map['syncDirty'] == true,
        autoSyncEnabled: map['autoSyncEnabled'] != false,
        lastSyncedAtMs: (map['lastSyncedAtMs'] as num?)?.toInt(),
        lastAutoPullAtMs: (map['lastAutoPullAtMs'] as num?)?.toInt() ?? 0,
        lastAutoPushAtMs: (map['lastAutoPushAtMs'] as num?)?.toInt() ?? 0,
        lastManualSyncAtMs: (map['lastManualSyncAtMs'] as num?)?.toInt() ?? 0,
        quota: SyncQuotaStatus.tryFromJson(map['quota']),
        itemTimestamps: _parseBucketMap(map['itemTimestamps']),
        tombstones: _parseBucketMap(map['tombstones']),
        playlistTrackTimestamps: _parseNestedIntMap(map['playlistTrackTimestamps']),
        playlistRemovedTracks: _parseNestedIntMap(map['playlistRemovedTracks']),
      );
    } catch (_) {
      return LocalSyncMeta();
    }
  }
}

class CloudSyncState {
  const CloudSyncState({
    this.isSignedIn = false,
    this.email,
    this.syncDirty = false,
    this.autoSyncEnabled = true,
    this.lastSyncedAtMs,
    this.syncVersion = 0,
    this.quota,
    this.isSyncing = false,
    this.hasSyncError = false,
    this.cooldownUntilMs = 0,
    this.statusHint,
  });

  final bool isSignedIn;
  final String? email;
  final bool syncDirty;
  final bool autoSyncEnabled;
  final int? lastSyncedAtMs;
  final int syncVersion;
  final SyncQuotaStatus? quota;
  final bool isSyncing;
  final bool hasSyncError;
  final int cooldownUntilMs;
  final String? statusHint;

  CloudSyncState copyWith({
    bool? isSignedIn,
    String? email,
    bool clearEmail = false,
    bool? syncDirty,
    bool? autoSyncEnabled,
    int? lastSyncedAtMs,
    int? syncVersion,
    SyncQuotaStatus? quota,
    bool? isSyncing,
    bool? hasSyncError,
    int? cooldownUntilMs,
    String? statusHint,
    bool clearStatusHint = false,
  }) {
    return CloudSyncState(
      isSignedIn: isSignedIn ?? this.isSignedIn,
      email: clearEmail ? null : (email ?? this.email),
      syncDirty: syncDirty ?? this.syncDirty,
      autoSyncEnabled: autoSyncEnabled ?? this.autoSyncEnabled,
      lastSyncedAtMs: lastSyncedAtMs ?? this.lastSyncedAtMs,
      syncVersion: syncVersion ?? this.syncVersion,
      quota: quota ?? this.quota,
      isSyncing: isSyncing ?? this.isSyncing,
      hasSyncError: hasSyncError ?? this.hasSyncError,
      cooldownUntilMs: cooldownUntilMs ?? this.cooldownUntilMs,
      statusHint:
          clearStatusHint ? null : (statusHint ?? this.statusHint),
    );
  }
}

class CloudApiResult<T> {
  const CloudApiResult({
    required this.ok,
    required this.statusCode,
    this.data,
    this.error,
    this.retryAfterSec,
    this.quota,
    this.reason,
  });

  final bool ok;
  final int statusCode;
  final T? data;
  final String? error;
  final int? retryAfterSec;
  final SyncQuotaStatus? quota;
  final String? reason;
}

class CloudSyncDirtyTracker {
  CloudSyncDirtyTracker._();

  static final CloudSyncDirtyTracker instance = CloudSyncDirtyTracker._();

  int _applyingDepth = 0;
  final StreamController<void> _dirtyChanges = StreamController<void>.broadcast();

  bool get isApplyingRemote => _applyingDepth > 0;
  Stream<void> get changes => _dirtyChanges.stream;

  void beginApplyingRemote() {
    _applyingDepth += 1;
  }

  void endApplyingRemote() {
    if (_applyingDepth > 0) _applyingDepth -= 1;
  }

  void notifyMetaUpdated() {
    if (!_dirtyChanges.isClosed) {
      _dirtyChanges.add(null);
    }
  }

  Future<void> markItemDirty(
    SettingsDao settingsDao,
    String bucket,
    String itemId, {
    bool deleted = false,
    int? timestampMs,
  }) async {
    final rawClean = itemId.trim();
    if (rawClean.isEmpty || isApplyingRemote) return;
    if (!syncBucketKeys.contains(bucket)) return;

    final cleanId = switch (bucket) {
      'favorites' => canonicalSyncTrackKey(rawClean),
      'artists' => canonicalSyncArtistKey(rawClean),
      _ => rawClean,
    };
    if (cleanId.isEmpty) return;

    final raw = await settingsDao.getSetting(cloudSyncMetaSettingKey);
    final meta = LocalSyncMeta.fromJsonString(raw);
    final nowMs = timestampMs ?? DateTime.now().millisecondsSinceEpoch;
    meta.syncDirty = true;
    meta.itemTimestamps[bucket]![cleanId] = nowMs;
    if (deleted) {
      meta.tombstones[bucket]![cleanId] = nowMs;
    } else {
      meta.tombstones[bucket]!.remove(cleanId);
    }
    await settingsDao.setSetting(
      cloudSyncMetaSettingKey,
      jsonEncode(meta.toJson()),
    );
    notifyMetaUpdated();
  }

  Future<void> markPlaylistTrackMutation(
    SettingsDao settingsDao, {
    required String playlistId,
    required String trackId,
    bool deleted = false,
    int? timestampMs,
  }) async {
    final pid = playlistId.trim();
    final tKey = canonicalSyncTrackKey(trackId);
    if (pid.isEmpty || tKey.isEmpty || isApplyingRemote) return;

    final raw = await settingsDao.getSetting(cloudSyncMetaSettingKey);
    final meta = LocalSyncMeta.fromJsonString(raw);
    final nowMs = timestampMs ?? DateTime.now().millisecondsSinceEpoch;
    meta.syncDirty = true;
    meta.itemTimestamps['playlists']![pid] = nowMs;
    meta.playlistTrackTimestamps.putIfAbsent(pid, () => <String, int>{});
    meta.playlistRemovedTracks.putIfAbsent(pid, () => <String, int>{});
    if (deleted) {
      meta.playlistRemovedTracks[pid]![tKey] = nowMs;
    } else {
      meta.playlistTrackTimestamps[pid]![tKey] = nowMs;
      meta.playlistRemovedTracks[pid]!.remove(tKey);
    }
    await settingsDao.setSetting(
      cloudSyncMetaSettingKey,
      jsonEncode(meta.toJson()),
    );
    notifyMetaUpdated();
  }
}
