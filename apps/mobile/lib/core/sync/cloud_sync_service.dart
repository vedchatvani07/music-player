import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:dio/dio.dart';
import 'package:dio/io.dart';
import 'package:drift/drift.dart' show Variable;
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show PlatformException;
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import '../../data/db/app_database.dart';
import '../../data/db/daos/library_dao.dart';
import '../../data/db/daos/lyrics_dao.dart';
import '../../data/db/daos/settings_dao.dart';
import '../../data/db/daos/tracks_dao.dart';
import '../../data/models/track.dart';
import '../constants/app_constants.dart';
import '../audio/audio_source_preference.dart';
import '../utils/private_session_state.dart';
import 'cloud_sync_models.dart';

abstract class SecureTokenStore {
  Future<String?> read(String key);
  Future<void> write(String key, String value);
  Future<void> delete(String key);
}

class FlutterSecureTokenStore implements SecureTokenStore {
  FlutterSecureTokenStore([FlutterSecureStorage? storage])
    : _storage = storage ?? const FlutterSecureStorage();

  final FlutterSecureStorage _storage;

  @override
  Future<String?> read(String key) async {
    try {
      return await _storage.read(key: key);
    } on PlatformException catch (e, st) {
      debugPrint('[CloudSync] secure read failed ($key): $e\n$st');
      return null;
    } catch (e, st) {
      debugPrint('[CloudSync] secure read error ($key): $e\n$st');
      return null;
    }
  }

  @override
  Future<void> write(String key, String value) async {
    try {
      await _storage.write(key: key, value: value);
    } on PlatformException catch (e, st) {
      debugPrint('[CloudSync] secure write failed ($key): $e\n$st');
    } catch (e, st) {
      debugPrint('[CloudSync] secure write error ($key): $e\n$st');
    }
  }

  @override
  Future<void> delete(String key) async {
    try {
      await _storage.delete(key: key);
    } on PlatformException catch (e, st) {
      debugPrint('[CloudSync] secure delete failed ($key): $e\n$st');
    } catch (e, st) {
      debugPrint('[CloudSync] secure delete error ($key): $e\n$st');
    }
  }
}

class InMemoryTokenStore implements SecureTokenStore {
  final Map<String, String> _values = <String, String>{};

  @override
  Future<String?> read(String key) async => _values[key];

  @override
  Future<void> write(String key, String value) async {
    _values[key] = value;
  }

  @override
  Future<void> delete(String key) async {
    _values.remove(key);
  }
}

class CloudSyncApplyReport {
  const CloudSyncApplyReport({
    required this.syncVersion,
    this.favoritesUpdated = false,
    this.playlistsUpdated = false,
    this.artistsUpdated = false,
    this.tasteUpdated = false,
    this.lyricsUpdated = false,
    this.settingsUpdated = false,
  });

  final int syncVersion;
  final bool favoritesUpdated;
  final bool playlistsUpdated;
  final bool artistsUpdated;
  final bool tasteUpdated;
  final bool lyricsUpdated;
  final bool settingsUpdated;
}

class CloudSyncService {
  CloudSyncService({
    required AppDatabase database,
    Dio? dio,
    SecureTokenStore? tokenStore,
    String? baseUrl,
    DateTime Function()? nowProvider,
  }) : _db = database,
       _tracksDao = database.tracksDao,
       _libraryDao = database.libraryDao,
       _lyricsDao = database.lyricsDao,
       _settingsDao = database.settingsDao,
       _dio =
           dio ??
           _createDefaultSyncDio(),
       _tokenStore = tokenStore ?? FlutterSecureTokenStore(),
       _baseUrl = normalizeCloudSyncHttpUrl(baseUrl),
       _now = nowProvider ?? DateTime.now;

  static Dio _createDefaultSyncDio() {
    final dio = Dio(
      BaseOptions(
        connectTimeout: const Duration(seconds: 10),
        sendTimeout: const Duration(seconds: 12),
        receiveTimeout: const Duration(seconds: 12),
      ),
    );
    dio.httpClientAdapter = IOHttpClientAdapter(
      createHttpClient: () =>
          HttpClient()..connectionTimeout = const Duration(seconds: 10),
    );
    return dio;
  }

  static const Duration _hardRequestTimeout = Duration(seconds: 12);
  static const String _secureSessionKey = 'melo_cloud_session_v1';

  bool _inFlightSync = false;
  bool _isApplyingRemoteChanges = false;
  int _lastAutoSyncAtMs = 0;
  String? _cachedUserId;

  String? get cachedUserId => _cachedUserId;

  @visibleForTesting
  bool get isApplyingRemoteChanges => _isApplyingRemoteChanges;

  @visibleForTesting
  bool get isSyncInFlight => _inFlightSync;

  final AppDatabase _db;
  final TracksDao _tracksDao;
  final LibraryDao _libraryDao;
  final LyricsDao _lyricsDao;
  final SettingsDao _settingsDao;
  final Dio _dio;
  final SecureTokenStore _tokenStore;
  final String _baseUrl;
  final DateTime Function() _now;

  static const Map<String, String> syncedSettingKeyMap = <String, String>{
    AppConstants.settingAppFont: 'appFont',
    AppConstants.settingExternalAddonUrl: 'externalLosslessUrl',
    AppConstants.settingLyricStyleMode: 'lyricSelectionMode',
    AppConstants.settingFixedLyricStyle: 'fixedLyricStyle',
    AppConstants.settingNowPlayingArtworkMode: 'nowPlayingArtworkMode',
    AppConstants.settingNowPlayingBackdropMode: 'nowPlayingBackdropMode',
    AppConstants.settingCinemaBackdropMode: 'cinemaBackdropMode',
    'wavelength_display_name': 'wavelengthName',
  };

  static String get deviceHeaderName {
    if (kIsWeb) return 'MELO Web';
    try {
      if (Platform.isIOS) return 'MELO iOS';
    } catch (_) {}
    return 'MELO Android';
  }

  Future<CloudAuthSession?> loadSession() async {
    try {
      final raw = await _tokenStore.read(_secureSessionKey);
      if (raw == null || raw.isEmpty) {
        _cachedUserId = null;
        return null;
      }
      final parsed = CloudAuthSession.tryFromJson(jsonDecode(raw));
      _cachedUserId = parsed?.userId;
      return parsed;
    } catch (e, st) {
      debugPrint('[CloudSync] loadSession failed: $e\n$st');
      return null;
    }
  }

  Future<void> saveSession(CloudAuthSession session) async {
    _cachedUserId = session.userId;
    await _tokenStore.write(_secureSessionKey, jsonEncode(session.toJson()));
  }

  Future<void> clearSession() async {
    _cachedUserId = null;
    await _tokenStore.delete(_secureSessionKey);
  }

  Future<LocalSyncMeta> readMeta() async {
    final raw = await _settingsDao.getSetting(cloudSyncMetaSettingKey);
    return LocalSyncMeta.fromJsonString(raw);
  }

  Future<void> writeMeta(LocalSyncMeta meta) async {
    await _settingsDao.setSetting(
      cloudSyncMetaSettingKey,
      jsonEncode(meta.toJson()),
    );
    CloudSyncDirtyTracker.instance.notifyMetaUpdated();
  }

  Future<CloudApiResult<Map<String, dynamic>>> _rawRequest(
    String path, {
    String method = 'GET',
    Map<String, dynamic>? body,
    String? accessToken,
  }) async {
    try {
      final res = await _dio
          .request<dynamic>(
            '$_baseUrl$path',
            data: body,
            options: Options(
              method: method,
              sendTimeout: const Duration(seconds: 12),
              receiveTimeout: const Duration(seconds: 12),
              headers: <String, String>{
                // Dart HttpHeaders enforces 7-bit US-ASCII header field values;
                // non-ASCII characters throw FormatException before any network I/O.
                'X-Device-Name': deviceHeaderName,
                'Accept': 'application/json',
                if (body != null) 'Content-Type': 'application/json',
                if (accessToken != null && accessToken.isNotEmpty)
                  'Authorization': 'Bearer $accessToken',
              },
              validateStatus: (_) => true,
            ),
          )
          .timeout(_hardRequestTimeout);
      final code = res.statusCode ?? 0;
      SyncQuotaStatus? headerQuota;
      final rawQuotaHeader = res.headers.value('x-sync-quota');
      if (rawQuotaHeader != null && rawQuotaHeader.trim().isNotEmpty) {
        try {
          headerQuota = SyncQuotaStatus.tryFromJson(jsonDecode(rawQuotaHeader));
        } catch (e, st) {
          debugPrint('[CloudSync] parse x-sync-quota header failed: $e\n$st');
        }
      }
      if (code == 304) {
        return CloudApiResult(
          ok: true,
          statusCode: 304,
          quota: headerQuota,
        );
      }
      var decodedData = res.data;
      if (decodedData is String && decodedData.trim().isNotEmpty) {
        try {
          decodedData = jsonDecode(decodedData);
        } catch (e, st) {
          debugPrint('[CloudSync] jsonDecode response failed ($path): $e\n$st');
        }
      }
      final map = syncSafeMap(decodedData);
      final parsedQuota =
          SyncQuotaStatus.tryFromJson(map['quota']) ?? headerQuota;
      if (code >= 200 && code < 300) {
        return CloudApiResult(
          ok: true,
          statusCode: code,
          data: map,
          quota: parsedQuota,
        );
      }
      final retrySec = syncAsNullableInt(map['retryAfterSec']);
      return CloudApiResult(
        ok: false,
        statusCode: code,
        error:
            (map['error']?.toString().trim().isNotEmpty == true)
                ? map['error'].toString()
                : 'Could not reach Cloud Sync right now.',
        retryAfterSec: retrySec,
        quota: parsedQuota,
        reason: map['reason']?.toString(),
      );
    } on DioException catch (e) {
      final msg = switch (e.type) {
        DioExceptionType.connectionTimeout ||
        DioExceptionType.sendTimeout ||
        DioExceptionType.receiveTimeout =>
          'Taking longer than expected. Please try again in a moment.',
        DioExceptionType.connectionError =>
          'No internet connection detected. Check your network and try again.',
        DioExceptionType.badCertificate =>
          'Could not verify a secure connection. Check your date and time and try again.',
        _ when e.error is SocketException =>
          'No internet connection detected. Check your network and try again.',
        _ => 'Could not reach Cloud Sync right now. Please try again.',
      };
      return CloudApiResult(
        ok: false,
        statusCode: e.response?.statusCode ?? 0,
        error: msg,
      );
    } on TimeoutException {
      return const CloudApiResult(
        ok: false,
        statusCode: 0,
        error: 'Taking longer than expected. Please try again in a moment.',
      );
    } catch (e, st) {
      debugPrint('[CloudSync] _rawRequest($method $path) failed: $e\n$st');
      return const CloudApiResult(
        ok: false,
        statusCode: 0,
        error: 'Could not sync right now. Please try again.',
      );
    }
  }

  Future<CloudAuthSession?> refreshSession() async {
    final existing = await loadSession();
    if (existing == null || existing.refreshToken.isEmpty) return null;
    final res = await _rawRequest(
      '/api/auth/refresh',
      method: 'POST',
      body: <String, dynamic>{'refreshToken': existing.refreshToken},
    );
    if (!res.ok || res.data == null) {
      if (res.statusCode == 401) {
        await clearSession();
      }
      return null;
    }
    final access = (res.data!['accessToken'] ?? '').toString();
    final refresh = (res.data!['refreshToken'] ?? '').toString();
    final user = syncSafeMap(res.data!['user']);
    if (access.isEmpty || refresh.isEmpty) return null;
    final updated = CloudAuthSession(
      accessToken: access,
      refreshToken: refresh,
      email: (user['email'] ?? existing.email).toString(),
      userId: (user['id'] ?? existing.userId).toString(),
    );
    await saveSession(updated);
    return updated;
  }

  Future<CloudApiResult<Map<String, dynamic>>> authedRequest(
    String path, {
    String method = 'GET',
    Map<String, dynamic>? body,
  }) => _authedRequest(path, method: method, body: body);

  Future<CloudApiResult<Map<String, dynamic>>> _authedRequest(
    String path, {
    String method = 'GET',
    Map<String, dynamic>? body,
  }) async {
    var session = await loadSession();
    if (session == null) {
      return const CloudApiResult(
        ok: false,
        statusCode: 401,
        error: 'Please sign in first.',
      );
    }
    var res = await _rawRequest(
      path,
      method: method,
      body: body,
      accessToken: session.accessToken,
    );
    if (res.statusCode == 401) {
      final refreshed = await refreshSession();
      if (refreshed != null) {
        res = await _rawRequest(
          path,
          method: method,
          body: body,
          accessToken: refreshed.accessToken,
        );
      }
    }
    return res;
  }

  Future<CloudApiResult<({CloudAuthSession session, String recoveryKey})>>
  signUp({required String email, required String password}) async {
    final res = await _rawRequest(
      '/api/auth/signup',
      method: 'POST',
      body: <String, dynamic>{'email': email.trim(), 'password': password},
    );
    if (!res.ok || res.data == null) {
      return CloudApiResult(
        ok: false,
        statusCode: res.statusCode,
        error: res.error,
        retryAfterSec: res.retryAfterSec,
      );
    }
    final user = syncSafeMap(res.data!['user']);
    final session = CloudAuthSession(
      accessToken: (res.data!['accessToken'] ?? '').toString(),
      refreshToken: (res.data!['refreshToken'] ?? '').toString(),
      email: (user['email'] ?? email.trim()).toString(),
      userId: (user['id'] ?? '').toString(),
    );
    await saveSession(session);
    return CloudApiResult(
      ok: true,
      statusCode: res.statusCode,
      data: (
        session: session,
        recoveryKey: (res.data!['recoveryKey'] ?? '').toString(),
      ),
    );
  }

  Future<CloudApiResult<CloudAuthSession>> login({
    required String email,
    required String password,
  }) async {
    final res = await _rawRequest(
      '/api/auth/login',
      method: 'POST',
      body: <String, dynamic>{'email': email.trim(), 'password': password},
    );
    if (!res.ok || res.data == null) {
      return CloudApiResult(
        ok: false,
        statusCode: res.statusCode,
        error: res.error,
        retryAfterSec: res.retryAfterSec,
      );
    }
    final user = syncSafeMap(res.data!['user']);
    final session = CloudAuthSession(
      accessToken: (res.data!['accessToken'] ?? '').toString(),
      refreshToken: (res.data!['refreshToken'] ?? '').toString(),
      email: (user['email'] ?? email.trim()).toString(),
      userId: (user['id'] ?? '').toString(),
    );
    await saveSession(session);
    return CloudApiResult(ok: true, statusCode: res.statusCode, data: session);
  }

  Future<void> logout() async {
    final session = await loadSession();
    if (session != null && session.refreshToken.isNotEmpty) {
      await _rawRequest(
        '/api/auth/logout',
        method: 'POST',
        body: <String, dynamic>{'refreshToken': session.refreshToken},
      );
    }
    await clearSession();
  }

  Future<CloudApiResult<({String? recoveryKey})>> changePassword({
    String? currentPassword,
    bool confirmTrustedSession = false,
    required String newPassword,
    bool rotateRecoveryKey = false,
  }) async {
    final res = await _authedRequest(
      '/api/auth/change-password',
      method: 'POST',
      body: <String, dynamic>{
        if (currentPassword != null && currentPassword.isNotEmpty)
          'currentPassword': currentPassword,
        'confirmTrustedSession': confirmTrustedSession,
        'newPassword': newPassword,
        'rotateRecoveryKey': rotateRecoveryKey,
      },
    );
    if (!res.ok || res.data == null) {
      return CloudApiResult(
        ok: false,
        statusCode: res.statusCode,
        error: res.error,
      );
    }
    final user = syncSafeMap(res.data!['user']);
    final existing = await loadSession();
    final updated = CloudAuthSession(
      accessToken: (res.data!['accessToken'] ?? '').toString(),
      refreshToken: (res.data!['refreshToken'] ?? '').toString(),
      email: (user['email'] ?? existing?.email ?? '').toString(),
      userId: (user['id'] ?? existing?.userId ?? '').toString(),
    );
    if (updated.accessToken.isNotEmpty) {
      await saveSession(updated);
    }
    return CloudApiResult(
      ok: true,
      statusCode: res.statusCode,
      data: (recoveryKey: res.data!['recoveryKey']?.toString()),
    );
  }

  Future<CloudApiResult<String>> requestResetOtp(String email) async {
    final res = await _rawRequest(
      '/api/auth/forgot/request-otp',
      method: 'POST',
      body: <String, dynamic>{'email': email.trim()},
    );
    return CloudApiResult(
      ok: res.ok,
      statusCode: res.statusCode,
      data: res.data?['message']?.toString(),
      error: res.error,
      retryAfterSec: res.retryAfterSec,
    );
  }

  Future<CloudApiResult<CloudAuthSession>> verifyResetOtp({
    required String email,
    required String otp,
    required String newPassword,
  }) async {
    final res = await _rawRequest(
      '/api/auth/forgot/verify-otp',
      method: 'POST',
      body: <String, dynamic>{
        'email': email.trim(),
        'otp': otp.trim(),
        'newPassword': newPassword,
      },
    );
    if (!res.ok || res.data == null) {
      return CloudApiResult(
        ok: false,
        statusCode: res.statusCode,
        error: res.error,
        retryAfterSec: res.retryAfterSec,
      );
    }
    final user = syncSafeMap(res.data!['user']);
    final session = CloudAuthSession(
      accessToken: (res.data!['accessToken'] ?? '').toString(),
      refreshToken: (res.data!['refreshToken'] ?? '').toString(),
      email: (user['email'] ?? email.trim()).toString(),
      userId: (user['id'] ?? '').toString(),
    );
    await saveSession(session);
    return CloudApiResult(ok: true, statusCode: res.statusCode, data: session);
  }

  Future<CloudApiResult<({CloudAuthSession session, String recoveryKey})>>
  resetWithRecoveryKey({
    required String email,
    required String recoveryKey,
    required String newPassword,
  }) async {
    final res = await _rawRequest(
      '/api/auth/forgot/recovery-key',
      method: 'POST',
      body: <String, dynamic>{
        'email': email.trim(),
        'recoveryKey': recoveryKey.trim(),
        'newPassword': newPassword,
      },
    );
    if (!res.ok || res.data == null) {
      return CloudApiResult(
        ok: false,
        statusCode: res.statusCode,
        error: res.error,
        retryAfterSec: res.retryAfterSec,
      );
    }
    final user = syncSafeMap(res.data!['user']);
    final session = CloudAuthSession(
      accessToken: (res.data!['accessToken'] ?? '').toString(),
      refreshToken: (res.data!['refreshToken'] ?? '').toString(),
      email: (user['email'] ?? email.trim()).toString(),
      userId: (user['id'] ?? '').toString(),
    );
    await saveSession(session);
    return CloudApiResult(
      ok: true,
      statusCode: res.statusCode,
      data: (
        session: session,
        recoveryKey: (res.data!['recoveryKey'] ?? '').toString(),
      ),
    );
  }

  Map<String, dynamic> _trackToJson(Track track, {int? addedAtMs}) {
    final cleanSource = track.source == 'local' ? 'youtube' : track.source;
    final bareId = stripSyncTrackPrefix(
      track.sourceId.isNotEmpty ? track.sourceId : track.id,
    );
    final canonKey = canonicalSyncTrackKey(
      track.id.isNotEmpty ? track.id : bareId,
      source: cleanSource,
    );
    return <String, dynamic>{
      'id': canonKey.isNotEmpty ? canonKey : track.id,
      'title': track.title,
      'artist': track.artist,
      'album': track.album,
      'artworkUrl': track.artworkUrl,
      'durationMs': track.durationMs,
      'source': cleanSource,
      'sourceId': bareId,
      'addedAtMs': ?addedAtMs,
    };
  }

  Track? _trackFromBucket(dynamic raw, String fallbackId) {
    if (raw is! Map) return null;
    final map = syncSafeMap(raw);
    final rawSource = (map['source'] ?? map['provider'] ?? 'youtube')
        .toString()
        .trim();
    final cleanSource = rawSource.isEmpty || rawSource == 'local'
        ? 'youtube'
        : rawSource;
    final rawSourceId = (map['sourceId'] ?? map['videoId'] ?? map['id'] ?? fallbackId)
        .toString()
        .trim();
    final title = (map['title'] ?? '').toString().trim();
    if (rawSourceId.isEmpty || title.isEmpty) return null;
    final canonicalId = canonicalSyncTrackKey(rawSourceId, source: cleanSource);
    final parsedDurationMs = syncAsNullableInt(map['durationMs']);
    final durationMs = parsedDurationMs ??
        (syncAsDouble(map['duration']) * 1000).round();
    return Track(
      id: canonicalId.isNotEmpty ? canonicalId : rawSourceId,
      title: title,
      artist: (map['artist'] ?? 'Unknown Artist').toString().trim(),
      album: map['album']?.toString(),
      durationMs: math.max(0, durationMs),
      artworkUrl: (map['artworkUrl'] ?? map['albumArt'] ?? map['coverUrl'])
          ?.toString(),
      source: cleanSource,
      sourceId: stripSyncTrackPrefix(rawSourceId),
    );
  }

  Future<SyncQuotaStatus?> fetchQuota() async {
    final res = await _authedRequest('/api/sync/quota');
    if (res.ok && res.data != null) {
      final q = SyncQuotaStatus.tryFromJson(res.data!['quota']) ?? res.quota;
      if (q != null) {
        final meta = await readMeta();
        meta.quota = q;
        await writeMeta(meta);
        return q;
      }
    }
    return null;
  }

  Future<Map<String, Map<String, CloudBucketItem>>> exportLocalBuckets(
    LocalSyncMeta meta,
  ) async {
    final nowMs = _now().millisecondsSinceEpoch;

    // 1. Favorites (canonicalized keys)
    final favMap = <String, CloudBucketItem>{};
    try {
      final favorites = await _libraryDao.getFavoritesList();
      final favTs = meta.timestampsFor('favorites');
      for (final track in favorites) {
        if (track.source == 'local') continue;
        final canonKey = canonicalSyncTrackKey(
          track.id,
          source: track.source,
        );
        if (canonKey.isEmpty) continue;
        final ts = favTs[canonKey] ?? favTs[track.id] ?? nowMs;
        favMap[canonKey] = CloudBucketItem(
          data: _trackToJson(track),
          updatedAtMs: ts,
        );
      }
      for (final e in meta.tombstonesFor('favorites').entries) {
        final canonKey = canonicalSyncTrackKey(e.key);
        if (canonKey.isEmpty) continue;
        final cur = favMap[canonKey];
        if (cur == null || e.value > cur.updatedAtMs) {
          favMap[canonKey] = CloudBucketItem(updatedAtMs: e.value, deleted: true);
        }
      }
    } catch (e, st) {
      debugPrint('[CloudSync] export favorites failed: $e\n$st');
    }

    // 2. Playlists (preserve active collab_id / collab_role metadata; keep collab_tracks authoritative on /api/collab/:id)
    final plMap = <String, CloudBucketItem>{};
    try {
      final playlists = await _libraryDao.watchPlaylists().first;
      final collabMetaById = await _libraryDao.getAllPlaylistCollabMeta();
      final plTs = meta.timestampsFor('playlists');
      for (final pl in playlists) {
        final plTracks = await _libraryDao.getPlaylistTracks(pl.id);
        final collabMeta = collabMetaById[pl.id];
        final activeCollabId = collabMeta?.collabId?.trim();
        final isActiveCollab =
            collabMeta?.hasActiveCollab ??
            (activeCollabId != null && activeCollabId.isNotEmpty);
        final plUpdated = math.max(
          plTs[pl.id] ?? 0,
          math.max(
            collabMeta?.updatedAtMs ?? 0,
            pl.updatedAt.millisecondsSinceEpoch,
          ),
        );
        final trackTsMap = meta.playlistTrackTimestamps[pl.id] ?? const {};
        final removedMap = meta.playlistRemovedTracks[pl.id] ?? const {};
        plMap[pl.id] = CloudBucketItem(
          data: <String, dynamic>{
            'id': pl.id,
            'name': pl.name,
            'description': pl.description,
            'artworkUrl': pl.artworkUrl,
            'collabId': isActiveCollab ? activeCollabId : null,
            'collabRole': isActiveCollab ? collabMeta?.collabRole : null,
            'collabMetadataOnly': isActiveCollab,
            'createdAtMs': pl.createdAt.millisecondsSinceEpoch,
            'updatedAtMs': plUpdated,
            'removedTrackTombstones': removedMap,
            'tracks': isActiveCollab
                ? const <Map<String, dynamic>>[]
                : [
                    for (final t in plTracks)
                      if (t.source != 'local')
                        _trackToJson(
                          t,
                          addedAtMs:
                              trackTsMap[canonicalSyncTrackKey(t.id, source: t.source)] ??
                              plUpdated,
                        ),
                  ],
          },
          updatedAtMs: plUpdated,
        );
      }
      for (final e in meta.tombstonesFor('playlists').entries) {
        final cur = plMap[e.key];
        if (cur == null || e.value > cur.updatedAtMs) {
          plMap[e.key] = CloudBucketItem(updatedAtMs: e.value, deleted: true);
        }
      }
    } catch (e, st) {
      debugPrint('[CloudSync] export playlists failed: $e\n$st');
    }

    // 3. Followed Artists
    final artistMap = <String, CloudBucketItem>{};
    try {
      final likedArtists = await _libraryDao.getFavoriteArtists();
      final artistTs = meta.timestampsFor('artists');
      for (final a in likedArtists) {
        final aKey = canonicalSyncArtistKey(a.artistName);
        if (aKey.isEmpty) continue;
        final ts = artistTs[aKey] ?? a.createdAtMs;
        artistMap[aKey] = CloudBucketItem(
          data: <String, dynamic>{
            'id': a.artistId,
            'name': a.artistName,
            'artworkUrl': a.artworkUrl,
            'addedAtMs': a.createdAtMs,
          },
          updatedAtMs: math.max(ts, a.createdAtMs),
        );
      }
      for (final e in meta.tombstonesFor('artists').entries) {
        final cur = artistMap[e.key];
        if (cur == null || e.value > cur.updatedAtMs) {
          artistMap[e.key] = CloudBucketItem(updatedAtMs: e.value, deleted: true);
        }
      }
    } catch (e, st) {
      debugPrint('[CloudSync] export artists failed: $e\n$st');
    }

    // 4. Pinned Lyric Styles
    final pinnedMap = <String, CloudBucketItem>{};
    try {
      final pinRows = await _db
          .customSelect(
            'SELECT track_id, pinned_lyric_style FROM track_preferences WHERE pinned_lyric_style IS NOT NULL',
          )
          .get();
      final pinTs = meta.timestampsFor('pinned_styles');
      for (final row in pinRows) {
        final tid = row.read<String>('track_id');
        final style = row.readNullable<String>('pinned_lyric_style');
        if (tid.isEmpty || style == null || style.isEmpty) continue;
        pinnedMap[tid] = CloudBucketItem(
          data: style,
          updatedAtMs: pinTs[tid] ?? nowMs,
        );
      }
      for (final e in meta.tombstonesFor('pinned_styles').entries) {
        final cur = pinnedMap[e.key];
        if (cur == null || e.value > cur.updatedAtMs) {
          pinnedMap[e.key] = CloudBucketItem(updatedAtMs: e.value, deleted: true);
        }
      }
    } catch (e, st) {
      debugPrint('[CloudSync] export pinned_styles failed: $e\n$st');
    }

    // 5. Settings
    final settingsMap = <String, CloudBucketItem>{};
    try {
      final settingsTs = meta.timestampsFor('settings');
      for (final entry in syncedSettingKeyMap.entries) {
        final val = await _settingsDao.getSetting(entry.key);
        if (val != null && val.isNotEmpty) {
          settingsMap[entry.value] = CloudBucketItem(
            data: val,
            updatedAtMs: settingsTs[entry.value] ?? 1,
          );
        }
      }
    } catch (e, st) {
      debugPrint('[CloudSync] export settings failed: $e\n$st');
    }

    // 6. Taste Profile
    var languages = const <String>[];
    var seedArtists = const <String>[];
    var tasteUpdatedAt = meta.timestampsFor('taste_profile')['profile'] ?? 1;
    try {
      final row = await _db
          .customSelect(
            'SELECT languages_json, seed_artists_json, updated_at FROM user_taste_profile WHERE id = 1',
          )
          .getSingleOrNull();
      if (row != null) {
        final rawLang = row.read<String>('languages_json');
        final rawArt = row.read<String>('seed_artists_json');
        final dbTs = row.read<int>('updated_at');
        languages = syncAsStringList(rawLang);
        seedArtists = syncAsStringList(rawArt);
        tasteUpdatedAt = math.max(tasteUpdatedAt, dbTs);
      }
    } catch (e, st) {
      debugPrint('[CloudSync] export taste_profile failed: $e\n$st');
    }

    final tasteMap = <String, CloudBucketItem>{
      'profile': CloudBucketItem(
        data: <String, dynamic>{
          'seedArtists': seedArtists,
          'languages': languages,
        },
        updatedAtMs: tasteUpdatedAt,
      ),
    };

    return <String, Map<String, CloudBucketItem>>{
      'favorites': favMap,
      'playlists': plMap,
      'artists': artistMap,
      'pinned_styles': pinnedMap,
      'settings': settingsMap,
      'taste_profile': tasteMap,
    };
  }

  Map<String, Map<String, CloudBucketItem>> _parseBucketsPayload(dynamic raw) {
    final result = <String, Map<String, CloudBucketItem>>{
      for (final k in syncBucketKeys) k: <String, CloudBucketItem>{},
    };
    if (raw is! Map) return result;
    for (final k in syncBucketKeys) {
      final sub = raw[k];
      if (sub is Map) {
        for (final entry in sub.entries) {
          final parsed = CloudBucketItem.tryFromJson(entry.value);
          if (parsed != null && entry.key.toString().isNotEmpty) {
            result[k]![entry.key.toString()] = parsed;
          }
        }
      }
    }
    return result;
  }

  Future<CloudSyncApplyReport> applyMergedBucketsLocally(
    Map<String, Map<String, CloudBucketItem>> buckets,
    int syncVersion,
    LocalSyncMeta meta, {
    SyncQuotaStatus? quota,
  }) async {
    var favoritesUpdated = false;
    var playlistsUpdated = false;
    var artistsUpdated = false;
    var tasteUpdated = false;
    var lyricsUpdated = false;
    var settingsUpdated = false;

    _isApplyingRemoteChanges = true;
    CloudSyncDirtyTracker.instance.beginApplyingRemote();
    try {
      // 1. Favorites (canonicalized key lookup + batch upsert + idempotent writes)
      try {
        final rawFavBucket = buckets['favorites'] ?? const {};
        final favBucket = mergeCloudBucketMaps(
          const <String, CloudBucketItem>{},
          rawFavBucket,
          bucketKey: 'favorites',
        );
        if (favBucket.isNotEmpty) {
          final favTs = meta.timestampsFor('favorites');
          final favTomb = meta.tombstonesFor('favorites');
          final existingFavs = await _libraryDao.getFavoritesList();
          final existingByCanon = <String, Track>{
            for (final f in existingFavs)
              canonicalSyncTrackKey(f.id, source: f.source): f,
          };
          final tracksToUpsert = <Track>[];
          final favIdsToAdd = <String>{};
          final favIdsToRemove = <String>{};
          for (final entry in favBucket.entries) {
            final env = entry.value;
            favTs[entry.key] = math.max(
              favTs[entry.key] ?? 0,
              env.updatedAtMs,
            );
            if (env.deleted) {
              favTomb[entry.key] = env.updatedAtMs;
              final existing = existingByCanon[entry.key];
              if (existing != null) {
                favIdsToRemove.add(existing.id);
              }
            } else {
              favTomb.remove(entry.key);
              if (!existingByCanon.containsKey(entry.key)) {
                final track = _trackFromBucket(env.data, entry.key);
                if (track != null) {
                  tracksToUpsert.add(track);
                  favIdsToAdd.add(track.id);
                }
              }
            }
          }
          if (tracksToUpsert.isNotEmpty) {
            await _tracksDao.upsertTracks(tracksToUpsert);
          }
          for (final id in favIdsToRemove) {
            if (await _libraryDao.isFavorite(id)) {
              await _libraryDao.toggleFavorite(id);
              favoritesUpdated = true;
            }
          }
          for (final id in favIdsToAdd) {
            if (!await _libraryDao.isFavorite(id)) {
              await _libraryDao.toggleFavorite(id);
              favoritesUpdated = true;
            }
          }
        }
      } catch (e, st) {
        debugPrint('[CloudSync] apply favorites failed: $e\n$st');
      }

      // 2. Playlists
      try {
        final plBucket = buckets['playlists'] ?? const {};
        if (plBucket.isNotEmpty) {
          final plTs = meta.timestampsFor('playlists');
          final plTomb = meta.tombstonesFor('playlists');
          final existingPlaylists = await _libraryDao.watchPlaylists().first;
          final byPlId = {for (final p in existingPlaylists) p.id: p};
          for (final entry in plBucket.entries) {
            final env = entry.value;
            plTs[entry.key] = math.max(
              plTs[entry.key] ?? 0,
              env.updatedAtMs,
            );
            if (env.deleted) {
              plTomb[entry.key] = env.updatedAtMs;
              if (byPlId.containsKey(entry.key)) {
                await _libraryDao.deletePlaylist(entry.key);
                playlistsUpdated = true;
              }
              continue;
            }
            plTomb.remove(entry.key);
            if (env.data is! Map) continue;
            final pData = syncSafeMap(env.data);
            final existingMeta = await _libraryDao.getPlaylistCollabMeta(entry.key);
            final incomingCollabId = pData['collabId']?.toString().trim();
            final incomingCollabRole = pData['collabRole']?.toString().trim();
            final metadataOnly = pData['collabMetadataOnly'] == true ||
                (incomingCollabId != null && incomingCollabId.isNotEmpty);

            await _libraryDao.upsertPlaylist(
              id: entry.key,
              name: (pData['name'] ?? 'Playlist').toString(),
              description: pData['description']?.toString(),
              artworkUrl: pData['artworkUrl']?.toString(),
            );
            if (incomingCollabId != null && incomingCollabId.isNotEmpty) {
              await _libraryDao.setPlaylistCollabMeta(
                entry.key,
                collabId: incomingCollabId,
                collabRole: incomingCollabRole?.isNotEmpty == true
                    ? incomingCollabRole
                    : 'editor',
                collabStatus: 'active',
                updatedAtMs: env.updatedAtMs,
                markPersonalSyncDirty: false,
              );
            } else if (existingMeta.collabId != null &&
                existingMeta.collabId!.isNotEmpty &&
                env.updatedAtMs >= existingMeta.updatedAtMs) {
              await _libraryDao.setPlaylistCollabMeta(
                entry.key,
                collabId: null,
                collabRole: null,
                collabStatus: null,
                inviteCode: null,
                ownerId: null,
                updatedAtMs: env.updatedAtMs,
                markPersonalSyncDirty: false,
              );
            }
            final rawTracks = pData['tracks'];
            if (rawTracks is List && (!metadataOnly || rawTracks.isNotEmpty)) {
              final parsedTracks = <Track>[];
              final trackTs = meta.playlistTrackTimestamps.putIfAbsent(
                entry.key,
                () => <String, int>{},
              );
              for (var i = 0; i < rawTracks.length; i++) {
                final tr = _trackFromBucket(rawTracks[i], '${entry.key}_$i');
                if (tr != null) {
                  parsedTracks.add(tr);
                  if (rawTracks[i] is Map) {
                    final added = syncAsInt(
                      syncSafeMap(rawTracks[i])['addedAtMs'],
                      fallback: env.updatedAtMs,
                    );
                    trackTs[tr.id] = math.max(trackTs[tr.id] ?? 0, added);
                  }
                }
              }
              if (parsedTracks.isNotEmpty) {
                await _tracksDao.upsertTracks(parsedTracks);
              }
              await _libraryDao.replacePlaylistTracks(
                playlistId: entry.key,
                trackIds: parsedTracks.map((t) => t.id).toList(growable: false),
              );
            }
            if (pData['removedTrackTombstones'] is Map) {
              final rem = meta.playlistRemovedTracks.putIfAbsent(
                entry.key,
                () => <String, int>{},
              );
              for (final re in (pData['removedTrackTombstones'] as Map).entries) {
                final k = canonicalSyncTrackKey(re.key.toString());
                final ts = syncAsInt(re.value);
                if (k.isNotEmpty && ts > (rem[k] ?? 0)) {
                  rem[k] = ts;
                }
              }
            }
            playlistsUpdated = true;
          }
        }
      } catch (e, st) {
        debugPrint('[CloudSync] apply playlists failed: $e\n$st');
      }

      // 3. Followed Artists
      try {
        final rawArtists = buckets['artists'] ?? const {};
        final artistBucket = mergeCloudBucketMaps(
          const <String, CloudBucketItem>{},
          rawArtists,
          bucketKey: 'artists',
        );
        if (artistBucket.isNotEmpty) {
          final artistTs = meta.timestampsFor('artists');
          final artistTomb = meta.tombstonesFor('artists');
          for (final entry in artistBucket.entries) {
            final env = entry.value;
            artistTs[entry.key] = math.max(
              artistTs[entry.key] ?? 0,
              env.updatedAtMs,
            );
            if (env.deleted) {
              artistTomb[entry.key] = env.updatedAtMs;
              await _db.customStatement(
                'DELETE FROM liked_artists WHERE canonical_key = ?',
                [entry.key],
              );
              artistsUpdated = true;
            } else if (env.data is Map) {
              artistTomb.remove(entry.key);
              final aData = syncSafeMap(env.data);
              final aName = (aData['name'] ?? '').toString().trim();
              if (aName.isNotEmpty) {
                final aId = (aData['id'] ?? entry.key).toString().trim();
                final art = aData['artworkUrl']?.toString();
                final addedAt = syncAsInt(
                  aData['addedAtMs'],
                  fallback: env.updatedAtMs,
                );
                await _db.customStatement(
                  '''
                  INSERT OR REPLACE INTO liked_artists
                    (canonical_key, artist_id, artist_name, artwork_url, created_at)
                  VALUES (?, ?, ?, ?, ?)
                  ''',
                  [
                    entry.key,
                    aId.isNotEmpty ? aId : entry.key,
                    aName,
                    art,
                    addedAt > 0 ? addedAt : _now().millisecondsSinceEpoch,
                  ],
                );
                artistsUpdated = true;
              }
            }
          }
          if (artistsUpdated) {
            _libraryDao.notifyLikedArtistsChangedForSync();
          }
        }
      } catch (e, st) {
        debugPrint('[CloudSync] apply artists failed: $e\n$st');
      }

      // 4. Taste Profile
      try {
        final tasteEnv = buckets['taste_profile']?['profile'];
        if (tasteEnv != null && !tasteEnv.deleted && tasteEnv.data is Map) {
          final tData = syncSafeMap(tasteEnv.data);
          final tasteTs = meta.timestampsFor('taste_profile');
          final localTs = tasteTs['profile'] ?? 0;
          if (tasteEnv.updatedAtMs >= localTs) {
            final nextSeeds = syncAsStringList(tData['seedArtists']);
            final nextLangs = syncAsStringList(tData['languages']);
            await _db.customStatement(
              '''
              INSERT OR REPLACE INTO user_taste_profile
                (id, languages_json, seed_artists_json, updated_at)
              VALUES (1, ?, ?, ?)
              ''',
              [jsonEncode(nextLangs), jsonEncode(nextSeeds), tasteEnv.updatedAtMs],
            );
            tasteTs['profile'] = tasteEnv.updatedAtMs;
            tasteUpdated = true;
          }
        }
      } catch (e, st) {
        debugPrint('[CloudSync] apply taste_profile failed: $e\n$st');
      }

      // 5. Pinned Lyric Styles (guard FK against tracks missing locally)
      try {
        final pinBucket = buckets['pinned_styles'] ?? const {};
        if (pinBucket.isNotEmpty) {
          final pinTs = meta.timestampsFor('pinned_styles');
          final pinTomb = meta.tombstonesFor('pinned_styles');
          for (final entry in pinBucket.entries) {
            final env = entry.value;
            pinTs[entry.key] = math.max(
              pinTs[entry.key] ?? 0,
              env.updatedAtMs,
            );
            final trackExists = await _db
                .customSelect(
                  'SELECT 1 FROM tracks WHERE id = ? LIMIT 1',
                  variables: [Variable.withString(entry.key)],
                )
                .getSingleOrNull();
            if (env.deleted) {
              pinTomb[entry.key] = env.updatedAtMs;
              if (trackExists != null) {
                await _lyricsDao.setPinnedLyricStyle(
                  trackId: entry.key,
                  styleId: null,
                );
                lyricsUpdated = true;
              }
            } else if (env.data is String && (env.data as String).isNotEmpty) {
              pinTomb.remove(entry.key);
              if (trackExists != null) {
                await _lyricsDao.setPinnedLyricStyle(
                  trackId: entry.key,
                  styleId: env.data as String,
                );
                lyricsUpdated = true;
              } else {
                debugPrint(
                  '[CloudSync] skip pinned_style FK missing track: ${entry.key}',
                );
              }
            }
          }
        }
      } catch (e, st) {
        debugPrint('[CloudSync] apply pinned_styles failed: $e\n$st');
      }

      // 6. Settings
      try {
        final sBucket = buckets['settings'] ?? const {};
        final settingsTs = meta.timestampsFor('settings');
        final reverseMap = {
          for (final e in syncedSettingKeyMap.entries) e.value: e.key,
        };
        for (final entry in sBucket.entries) {
          final dbKey = reverseMap[entry.key];
          final env = entry.value;
          if (dbKey == null || env.deleted || env.data is! String) continue;
          final localTs = settingsTs[entry.key] ?? 0;
          if (env.updatedAtMs >= localTs) {
            settingsTs[entry.key] = env.updatedAtMs;
            await _settingsDao.setSetting(dbKey, env.data as String);
            settingsUpdated = true;
          }
        }
      } catch (e, st) {
        debugPrint('[CloudSync] apply settings failed: $e\n$st');
      }

      meta.syncVersion = math.max(meta.syncVersion, syncVersion);
      meta.syncDirty = false;
      meta.lastSyncedAtMs = _now().millisecondsSinceEpoch;
      if (quota != null) {
        meta.quota = quota;
      }
      await writeMeta(meta);
    } finally {
      _isApplyingRemoteChanges = false;
      CloudSyncDirtyTracker.instance.endApplyingRemote();
    }

    return CloudSyncApplyReport(
      syncVersion: meta.syncVersion,
      favoritesUpdated: favoritesUpdated,
      playlistsUpdated: playlistsUpdated,
      artistsUpdated: artistsUpdated,
      tasteUpdated: tasteUpdated,
      lyricsUpdated: lyricsUpdated,
      settingsUpdated: settingsUpdated,
    );
  }

  Future<CloudApiResult<CloudSyncApplyReport>> syncLibraryNow({
    bool firstSignIn = false,
    SyncTrigger trigger = SyncTrigger.manual,
  }) async {
    if (_inFlightSync) {
      return const CloudApiResult(
        ok: false,
        statusCode: 409,
        error: 'Sync already in progress.',
      );
    }
    _inFlightSync = true;
    try {
      final nowMs = _now().millisecondsSinceEpoch;
      final meta = await readMeta();

      if (!firstSignIn &&
          trigger == SyncTrigger.manual &&
          meta.lastManualSyncAtMs > 0 &&
          nowMs - meta.lastManualSyncAtMs < manualSyncCooldown.inMilliseconds) {
        final waitSec =
            ((manualSyncCooldown.inMilliseconds -
                        (nowMs - meta.lastManualSyncAtMs)) /
                    1000)
                .ceil();
        return CloudApiResult(
          ok: false,
          statusCode: 429,
          retryAfterSec: waitSec,
          quota: meta.quota,
          error: 'Up to date · try again in ${waitSec}s',
        );
      }

      final effectiveMode = firstSignIn || trigger != SyncTrigger.manual
          ? 'auto'
          : 'manual';
      final effectiveTrigger =
          firstSignIn ? SyncTrigger.autoOpen : trigger;

      final localBuckets = await exportLocalBuckets(meta);
      final pushRes = await _authedRequest(
        '/api/sync',
        method: 'POST',
        body: <String, dynamic>{
          'baseVersion': meta.syncVersion,
          'mode': effectiveMode,
          'trigger': effectiveTrigger.wireValue,
          'buckets': {
            for (final k in syncBucketKeys)
              k: {
                for (final e in (localBuckets[k] ?? const {}).entries)
                  e.key: e.value.toJson(),
              },
          },
        },
      );

      if (pushRes.quota != null) {
        meta.quota = pushRes.quota;
        await writeMeta(meta);
      }

      if (pushRes.ok && pushRes.statusCode == 304) {
        meta.lastManualSyncAtMs = nowMs;
        meta.lastSyncedAtMs = nowMs;
        meta.syncDirty = false;
        await writeMeta(meta);
        return CloudApiResult(
          ok: true,
          statusCode: 304,
          data: CloudSyncApplyReport(syncVersion: meta.syncVersion),
          quota: meta.quota,
        );
      }

      if (!pushRes.ok || pushRes.data == null) {
        return CloudApiResult(
          ok: false,
          statusCode: pushRes.statusCode,
          error: pushRes.error ?? 'Could not sync right now. Please try again.',
          retryAfterSec: pushRes.retryAfterSec,
          quota: pushRes.quota,
          reason: pushRes.reason,
        );
      }

      final nextVer = syncAsInt(
        pushRes.data!['syncVersion'],
        fallback: meta.syncVersion,
      );
      final report = await applyMergedBucketsLocally(
        _parseBucketsPayload(pushRes.data!['mergedBuckets']),
        nextVer,
        meta,
        quota: pushRes.quota,
      );
      meta.lastManualSyncAtMs = nowMs;
      await writeMeta(meta);
      return CloudApiResult(
        ok: true,
        statusCode: 200,
        data: report,
        quota: meta.quota,
      );
    } on TimeoutException catch (e, st) {
      debugPrint('[CloudSync] syncLibraryNow timed out: $e\n$st');
      return const CloudApiResult(
        ok: false,
        statusCode: 0,
        error: 'Taking longer than expected. Please try again in a moment.',
      );
    } catch (e, st) {
      debugPrint('[CloudSync] syncLibraryNow failed: $e\n$st');
      return const CloudApiResult(
        ok: false,
        statusCode: 0,
        error: 'Could not sync right now. Please try again.',
      );
    } finally {
      _inFlightSync = false;
    }
  }

  Future<CloudSyncApplyReport?> autoSyncOnAppOpen() async {
    if (PrivateSessionGuard.isActive ||
        _inFlightSync ||
        _isApplyingRemoteChanges) {
      return null;
    }
    final nowMs = _now().millisecondsSinceEpoch;
    if (_lastAutoSyncAtMs > 0 &&
        nowMs - _lastAutoSyncAtMs < autoPullCooldown.inMilliseconds) {
      return null;
    }
    _inFlightSync = true;
    try {
      final session = await loadSession();
      if (session == null || session.accessToken.isEmpty) return null;
      final meta = await readMeta();
      if (!meta.autoSyncEnabled) return null;
      if (nowMs - meta.lastAutoPullAtMs < autoPullCooldown.inMilliseconds) {
        return null;
      }
      _lastAutoSyncAtMs = nowMs;
      meta.lastAutoPullAtMs = nowMs;
      await writeMeta(meta);

      final res = await _authedRequest(
        '/api/sync?sinceVersion=${meta.syncVersion}&trigger=auto_open',
      );
      if (res.quota != null) {
        meta.quota = res.quota;
        await writeMeta(meta);
      }
      if (!res.ok) return null;
      if (res.statusCode == 304) {
        meta.lastSyncedAtMs = nowMs;
        await writeMeta(meta);
        return CloudSyncApplyReport(syncVersion: meta.syncVersion);
      }
      final nextVer = syncAsInt(
        res.data?['syncVersion'],
        fallback: meta.syncVersion,
      );
      return await applyMergedBucketsLocally(
        _parseBucketsPayload(res.data?['buckets']),
        nextVer,
        meta,
        quota: res.quota,
      );
    } catch (e, st) {
      debugPrint('[CloudSync] autoSyncOnAppOpen failed: $e\n$st');
      return null;
    } finally {
      _inFlightSync = false;
    }
  }

  Future<bool> flushDirtySyncOnClose() async {
    if (PrivateSessionGuard.isActive ||
        _inFlightSync ||
        _isApplyingRemoteChanges) {
      return false;
    }
    final nowMs = _now().millisecondsSinceEpoch;
    if (_lastAutoSyncAtMs > 0 &&
        nowMs - _lastAutoSyncAtMs < autoPushCooldown.inMilliseconds) {
      return false;
    }
    _inFlightSync = true;
    try {
      final session = await loadSession();
      if (session == null || session.accessToken.isEmpty) return false;
      final meta = await readMeta();
      if (!meta.autoSyncEnabled || !meta.syncDirty) return false;
      if (nowMs - meta.lastAutoPushAtMs < autoPushCooldown.inMilliseconds) {
        return false;
      }
      _lastAutoSyncAtMs = nowMs;
      meta.lastAutoPushAtMs = nowMs;
      await writeMeta(meta);

      final localBuckets = await exportLocalBuckets(meta);
      final res = await _authedRequest(
        '/api/sync',
        method: 'POST',
        body: <String, dynamic>{
          'baseVersion': meta.syncVersion,
          'mode': 'auto',
          'trigger': 'auto_close',
          'buckets': {
            for (final k in syncBucketKeys)
              k: {
                for (final e in (localBuckets[k] ?? const {}).entries)
                  e.key: e.value.toJson(),
              },
          },
        },
      );
      if (res.quota != null) {
        meta.quota = res.quota;
        await writeMeta(meta);
      }
      if (!res.ok || res.data == null) return false;
      final nextVer = syncAsInt(
        res.data!['syncVersion'],
        fallback: meta.syncVersion,
      );
      await applyMergedBucketsLocally(
        _parseBucketsPayload(res.data!['mergedBuckets']),
        nextVer,
        meta,
        quota: res.quota,
      );
      return true;
    } catch (e, st) {
      debugPrint('[CloudSync] flushDirtySyncOnClose failed: $e\n$st');
      return false;
    } finally {
      _inFlightSync = false;
    }
  }

  /// Exposed cleanly for tests needing AudioSourcePreference sanity without unused warning.
  @visibleForTesting
  static String normalizeSourcePref(AudioSourcePreference pref) =>
      pref.storageId;
}
