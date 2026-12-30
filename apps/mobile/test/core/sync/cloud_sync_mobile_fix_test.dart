import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:mobile/core/constants/app_constants.dart';
import 'package:mobile/core/sync/cloud_sync_controller.dart';
import 'package:mobile/core/sync/cloud_sync_models.dart';
import 'package:mobile/core/sync/cloud_sync_service.dart';
import 'package:mobile/data/db/app_database.dart';
import 'package:mobile/data/models/track.dart';

class _CapturedRequest {
  _CapturedRequest({
    required this.method,
    required this.path,
    required this.headers,
    required this.body,
  });

  final String method;
  final String path;
  final Map<String, dynamic> headers;
  final dynamic body;
}

class _MockSyncAdapter implements HttpClientAdapter {
  _MockSyncAdapter(this.handler);

  final Future<ResponseBody> Function(_CapturedRequest req) handler;
  final List<_CapturedRequest> requests = <_CapturedRequest>[];

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    final captured = _CapturedRequest(
      method: options.method.toUpperCase(),
      path: options.uri.path,
      headers: Map<String, dynamic>.from(options.headers),
      body: options.data,
    );
    requests.add(captured);
    return handler(captured);
  }

  @override
  void close({bool force = false}) {}
}

ResponseBody _jsonResponse(Map<String, dynamic> payload, {int statusCode = 200}) {
  return ResponseBody.fromString(
    jsonEncode(payload),
    statusCode,
    headers: <String, List<String>>{
      Headers.contentTypeHeader: <String>['application/json'],
    },
  );
}

class _ThrowingSecureStorage extends FlutterSecureStorage {
  const _ThrowingSecureStorage();

  @override
  Future<String?> read({
    required String key,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async {
    throw PlatformException(code: 'ERR_KEYCHAIN', message: 'Keychain locked');
  }

  @override
  Future<void> write({
    required String key,
    required String? value,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async {
    throw PlatformException(code: 'ERR_KEYCHAIN', message: 'Keychain locked');
  }

  @override
  Future<void> delete({
    required String key,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async {
    throw PlatformException(code: 'ERR_KEYCHAIN', message: 'Keychain locked');
  }
}

void main() {
  const sampleSession = CloudAuthSession(
    accessToken: 'test-access-token',
    refreshToken: 'test-refresh-token',
    email: 'listener@example.com',
    userId: 'user-123',
  );

  const sampleQuota = <String, dynamic>{
    'utcDate': '2026-12-30',
    'manualUsed': '1',
    'manualLimit': '3',
    'manualRemaining': '2',
    'autoUsed': '2',
    'autoLimit': '20',
    'autoRemaining': '18',
    'resetAtMs': '1798675200000',
  };

  group('Cloud Sync Mobile Regression Fixes', () {
    late AppDatabase db;
    late InMemoryTokenStore tokenStore;

    setUp(() async {
      db = AppDatabase(NativeDatabase.memory());
      tokenStore = InMemoryTokenStore();
      await tokenStore.write(
        'melo_cloud_session_v1',
        jsonEncode(sampleSession.toJson()),
      );
    });

    tearDown(() async {
      await db.close();
    });

    test(
      'full round-trip sync applies Desktop-formatted buckets without crashing',
      () async {
        // Legacy LocalSyncMeta missing all bucket keys and with stringified version.
        await db.settingsDao.setSetting(
          cloudSyncMetaSettingKey,
          jsonEncode(<String, dynamic>{'syncVersion': '1'}),
        );

        // Pre-seed one track so its pinned style passes FK check; leave another absent.
        await db.tracksDao.upsertTrack(
          const Track(
            id: 'yt:local_pin_ok',
            title: 'Local Track',
            artist: 'Local Artist',
            durationMs: 200000,
            source: 'youtube',
            sourceId: 'local_pin_ok',
          ),
        );

        final adapter = _MockSyncAdapter((req) async {
          expect(req.method, 'POST');
          expect(req.path, '/api/sync');
          return _jsonResponse(<String, dynamic>{
            'syncVersion': '4',
            'quota': sampleQuota,
            'mergedBuckets': <String, dynamic>{
              'favorites': <String, dynamic>{
                'yt:fav_str_ms': <String, dynamic>{
                  'updatedAtMs': '1798500000000',
                  'deleted': false,
                  'data': <String, dynamic>{
                    'id': 'yt:fav_str_ms',
                    'source': 'youtube',
                    'sourceId': 'fav_str_ms',
                    'title': 'String Ms Song',
                    'artist': 'Artist One',
                    'durationMs': '215000',
                  },
                },
                'yt:fav_str_sec': <String, dynamic>{
                  'updatedAtMs': 1798500000100,
                  'deleted': false,
                  'data': <String, dynamic>{
                    'id': 'fav_str_sec',
                    'provider': 'youtube',
                    'title': 'String Sec Song',
                    'artist': 'Artist Two',
                    'duration': '182.5',
                  },
                },
              },
              'playlists': <String, dynamic>{
                'pl_desktop_1': <String, dynamic>{
                  'updatedAtMs': '1798500001000',
                  'deleted': false,
                  'data': <String, dynamic>{
                    'id': 'pl_desktop_1',
                    'name': 'Late Night Drive',
                    'createdAtMs': '1798400000000',
                    'removedTrackTombstones': <String, dynamic>{
                      'yt:removed_one': '1798500000900',
                    },
                    'tracks': <Map<String, dynamic>>[
                      <String, dynamic>{
                        'id': 'yt:pl_track_1',
                        'source': 'youtube',
                        'sourceId': 'pl_track_1',
                        'title': 'Midnight Echo',
                        'artist': 'The Weeknd',
                        'durationMs': '240000',
                        'addedAtMs': '1798500000500',
                      },
                    ],
                  },
                },
              },
              'artists': <String, dynamic>{
                'arijit singh': <String, dynamic>{
                  'updatedAtMs': '1798500002000',
                  'deleted': false,
                  'data': <String, dynamic>{
                    'id': 'art_1',
                    'name': 'Arijit Singh',
                    'artworkUrl': 'https://example.com/arijit.jpg',
                    'addedAtMs': '1798450000000',
                  },
                },
              },
              'taste_profile': <String, dynamic>{
                'profile': <String, dynamic>{
                  'updatedAtMs': '1798500003000',
                  'deleted': false,
                  'data': <String, dynamic>{
                    'seedArtists': <dynamic>[
                      <String, dynamic>{'id': 'a1', 'name': 'Arijit Singh'},
                      <String, dynamic>{'name': 'The Weeknd'},
                      'Karan Aujla',
                    ],
                    'languages': <dynamic>['hindi', 'english'],
                  },
                },
              },
              'pinned_styles': <String, dynamic>{
                'yt:local_pin_ok': <String, dynamic>{
                  'updatedAtMs': '1798500004000',
                  'deleted': false,
                  'data': 'constellation',
                },
                'yt:missing_fk_track': <String, dynamic>{
                  'updatedAtMs': '1798500004001',
                  'deleted': false,
                  'data': 'split_flap',
                },
              },
              'settings': <String, dynamic>{
                'appFont': <String, dynamic>{
                  'updatedAtMs': '1798500005000',
                  'deleted': false,
                  'data': 'system',
                },
              },
            },
          });
        });

        final dio = Dio()..httpClientAdapter = adapter;
        final service = CloudSyncService(
          database: db,
          dio: dio,
          tokenStore: tokenStore,
          baseUrl: 'https://sync.example.test',
          nowProvider: () => DateTime.fromMillisecondsSinceEpoch(1798500010000),
        );

        final res = await service.syncLibraryNow();
        expect(res.ok, isTrue, reason: res.error);
        expect(res.statusCode, 200);
        expect(res.data?.syncVersion, 4);
        expect(res.quota?.manualLimit, 3);
        expect(res.quota?.manualRemaining, 2);

        // Favorites parsed stringified durationMs and duration (seconds).
        final favs = await db.libraryDao.getFavoritesList();
        final favById = {for (final t in favs) t.id: t};
        expect(favById.containsKey('yt:fav_str_ms'), isTrue);
        expect(favById['yt:fav_str_ms']!.durationMs, 215000);
        expect(favById.containsKey('yt:fav_str_sec'), isTrue);
        expect(favById['yt:fav_str_sec']!.durationMs, 182500);

        // Playlist and tombstone persisted.
        final plTracks = await db.libraryDao.getPlaylistTracks('pl_desktop_1');
        expect(plTracks.map((t) => t.id).toList(), <String>['yt:pl_track_1']);
        final updatedMeta = await service.readMeta();
        expect(
          updatedMeta.playlistRemovedTracks['pl_desktop_1']?['yt:removed_one'],
          1798500000900,
        );

        // Liked artist persisted.
        final artists = await db.libraryDao.getFavoriteArtists();
        expect(artists.map((a) => a.artistName), contains('Arijit Singh'));

        // Taste profile extracts clean names from object entries.
        final tasteRow = await db
            .customSelect(
              'SELECT seed_artists_json, languages_json FROM user_taste_profile WHERE id = 1',
            )
            .getSingle();
        expect(
          jsonDecode(tasteRow.read<String>('seed_artists_json')),
          <String>['Arijit Singh', 'The Weeknd', 'Karan Aujla'],
        );
        expect(
          jsonDecode(tasteRow.read<String>('languages_json')),
          <String>['hindi', 'english'],
        );

        // Local track gets pinned style; missing FK track does not fail sync.
        expect(
          await db.lyricsDao.getPinnedLyricStyle('yt:local_pin_ok'),
          'constellation',
        );

        // Setting applied.
        expect(
          await db.settingsDao.getSetting(AppConstants.settingAppFont),
          'system',
        );
      },
    );

    test(
      'firstSignIn fires exactly ONE POST /api/sync request (no GET double-request)',
      () async {
        final adapter = _MockSyncAdapter((req) async {
          return _jsonResponse(<String, dynamic>{
            'syncVersion': 2,
            'quota': sampleQuota,
            'mergedBuckets': <String, dynamic>{},
          });
        });

        final dio = Dio()..httpClientAdapter = adapter;
        final service = CloudSyncService(
          database: db,
          dio: dio,
          tokenStore: tokenStore,
          baseUrl: 'https://sync.example.test',
        );

        final res = await service.syncLibraryNow(firstSignIn: true);
        expect(res.ok, isTrue, reason: res.error);
        expect(adapter.requests.length, 1);
        expect(adapter.requests.single.method, 'POST');
        expect(adapter.requests.single.path, '/api/sync');
        final body = adapter.requests.single.body as Map<String, dynamic>;
        expect(body['mode'], 'auto');
        expect(body['trigger'], 'auto_open');
      },
    );

    test(
      'onRemoteApplied throwing does not turn a 200 OK sync into an error',
      () async {
        final adapter = _MockSyncAdapter((req) async {
          return _jsonResponse(<String, dynamic>{
            'syncVersion': 3,
            'quota': sampleQuota,
            'mergedBuckets': <String, dynamic>{},
          });
        });

        final dio = Dio()..httpClientAdapter = adapter;
        final service = CloudSyncService(
          database: db,
          dio: dio,
          tokenStore: tokenStore,
          baseUrl: 'https://sync.example.test',
        );

        final controller = CloudSyncController(
          service: service,
          onRemoteApplied: (_) {
            throw StateError('Simulated Riverpod invalidation failure');
          },
        );
        addTearDown(controller.dispose);

        await controller.hydrate();
        final result = await controller.syncNow();
        expect(result.ok, isTrue, reason: result.error);
        expect(result.error, isNull);
        expect(controller.state.hasSyncError, isFalse);
        expect(controller.state.isSyncing, isFalse);
        expect(
          controller.state.statusHint,
          'Library synced across devices',
        );
      },
    );

    test('X-Device-Name header is strictly ASCII', () async {
      final adapter = _MockSyncAdapter((req) async {
        return _jsonResponse(<String, dynamic>{
          'syncVersion': 1,
          'mergedBuckets': <String, dynamic>{},
        });
      });

      final dio = Dio()..httpClientAdapter = adapter;
      final service = CloudSyncService(
        database: db,
        dio: dio,
        tokenStore: tokenStore,
        baseUrl: 'https://sync.example.test',
      );

      final res = await service.syncLibraryNow();
      expect(res.ok, isTrue, reason: res.error);
      final deviceName = adapter.requests.single.headers['X-Device-Name']?.toString();
      expect(deviceName, anyOf('MELO Android', 'MELO iOS', 'MELO Web'));
      expect(deviceName!.codeUnits.every((c) => c >= 0x20 && c <= 0x7E), isTrue);
    });

    test('FlutterSecureTokenStore swallows PlatformException safely', () async {
      final store = FlutterSecureTokenStore(const _ThrowingSecureStorage());
      expect(await store.read('k'), isNull);
      await store.write('k', 'v');
      await store.delete('k');
    });
  });
}
