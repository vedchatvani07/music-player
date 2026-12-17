import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mobile/audio/audio_providers.dart';
import 'package:mobile/core/recommendations/recommendation_engine.dart';
import 'package:mobile/core/services/wrapped_engine.dart';
import 'package:mobile/core/social/collab_blend_service.dart';
import 'package:mobile/core/sync/cloud_sync_controller.dart';
import 'package:mobile/core/sync/cloud_sync_models.dart';
import 'package:mobile/core/sync/cloud_sync_service.dart';
import 'package:mobile/core/utils/private_session_state.dart';
import 'package:mobile/core/utils/username_formatter.dart';
import 'package:mobile/data/db/app_database.dart';
import 'package:mobile/data/models/track.dart';
import 'package:mobile/data/providers/innertube_provider.dart';
import 'package:mobile/data/services/new_release_radar_service.dart';
import 'package:mobile/features/stats/stats_and_wrapped_screen.dart';

class _RadarMockAdapter implements HttpClientAdapter {
  int requests = 0;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requests++;
    final qp = options.queryParameters;
    if (options.path.contains('/search') && qp['entity'] == 'musicArtist') {
      final term = (qp['term'] ?? '').toString().toLowerCase();
      final artistId = term.contains('eminem')
          ? 111051
          : (term.contains('pritam') ? 284898 : 479756766);
      final artistName = term.contains('eminem')
          ? 'Eminem'
          : (term.contains('pritam') ? 'Pritam' : 'The Weeknd');
      return ResponseBody.fromString(
        jsonEncode({
          'results': [
            {
              'wrapperType': 'artist',
              'artistType': 'Artist',
              'artistId': artistId,
              'artistName': artistName,
            },
          ],
        }),
        200,
        headers: {
          Headers.contentTypeHeader: [Headers.jsonContentType],
        },
      );
    }

    if (options.path.contains('/lookup') && qp['entity'] == 'album') {
      final id = (qp['id'] as num?)?.toInt() ?? 0;
      if (id == 111051) {
        return ResponseBody.fromString(
          jsonEncode({
            'results': [
              {'wrapperType': 'artist', 'artistId': 111051, 'artistName': 'Eminem'},
              {
                'wrapperType': 'collection',
                'collectionId': 801,
                'artistName': 'Eminem',
                'collectionName': 'Infinite - EP',
                'releaseDate': '2026-06-12T00:00:00Z',
                'copyright': '℗ 1996 Web Entertainment',
                'artworkUrl100': 'https://is1-ssl.mzstatic.com/image/100x100bb.jpg',
                'trackCount': 6,
              },
            ],
          }),
          200,
          headers: {
            Headers.contentTypeHeader: [Headers.jsonContentType],
          },
        );
      }
      if (id == 284898) {
        return ResponseBody.fromString(
          jsonEncode({
            'results': [
              {'wrapperType': 'artist', 'artistId': 284898, 'artistName': 'Pritam'},
              {
                'wrapperType': 'collection',
                'collectionId': 802,
                'artistName': 'Pritam, Himesh Reshammiya & Arijit Singh',
                'collectionName': 'Bollywood Wedding Songs',
                'releaseDate': '2026-06-14T00:00:00Z',
                'artworkUrl100': 'https://is1-ssl.mzstatic.com/image/100x100bb.jpg',
                'trackCount': 18,
              },
              {
                'wrapperType': 'collection',
                'collectionId': 803,
                'artistName': 'Various Artists',
                'collectionName': 'Monsoon Romance',
                'releaseDate': '2026-06-14T00:00:00Z',
                'artworkUrl100': 'https://is1-ssl.mzstatic.com/image/100x100bb.jpg',
                'trackCount': 12,
              },
            ],
          }),
          200,
          headers: {
            Headers.contentTypeHeader: [Headers.jsonContentType],
          },
        );
      }
      return ResponseBody.fromString(
        jsonEncode({
          'results': [
            {'wrapperType': 'artist', 'artistId': 479756766, 'artistName': 'The Weeknd'},
            {
              'wrapperType': 'collection',
              'collectionId': 701,
              'artistName': 'The Weeknd',
              'collectionName': 'Sao Paulo - Single',
              'releaseDate': '2026-06-15T00:00:00Z',
              'artworkUrl100': 'https://is1-ssl.mzstatic.com/image/100x100bb.jpg',
              'trackCount': 1,
            },
            {
              'wrapperType': 'collection',
              'collectionId': 702,
              'artistName': 'The Weeknd',
              'collectionName': 'Sao Paulo (Slowed Reverb)',
              'releaseDate': '2026-06-15T00:00:00Z',
              'artworkUrl100': 'https://is1-ssl.mzstatic.com/image/100x100bb.jpg',
              'trackCount': 1,
            },
            {
              'wrapperType': 'collection',
              'collectionId': 703,
              'artistName': 'The Weeknd',
              'collectionName': 'After Hours',
              'releaseDate': '2025-11-01T00:00:00Z',
              'artworkUrl100': 'https://is1-ssl.mzstatic.com/image/100x100bb.jpg',
              'trackCount': 14,
            },
          ],
        }),
        200,
        headers: {
          Headers.contentTypeHeader: [Headers.jsonContentType],
        },
      );
    }

    return ResponseBody.fromString(
      jsonEncode({'results': []}),
      200,
      headers: {
        Headers.contentTypeHeader: [Headers.jsonContentType],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

class _StubRadarInnerTube extends InnerTubeProvider {
  _StubRadarInnerTube(this.results)
    : super(verifyStreamBytes: false, fetchVisitorData: false);

  final List<Track> results;
  final List<String> queries = <String>[];

  @override
  Future<List<Track>> searchStudioAudio(
    String query, {
    int limit = 10,
    CancelToken? cancelToken,
  }) async {
    queries.add(query);
    return results;
  }
}

class _HangingTimeoutSyncAdapter implements HttpClientAdapter {
  int syncCalls = 0;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    syncCalls++;
    throw DioException(
      requestOptions: options,
      type: DioExceptionType.connectionTimeout,
      error: 'Simulated timeout',
    );
  }

  @override
  void close({bool force = false}) {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  tearDown(() {
    PrivateSessionGuard.setActive(false);
  });

  group('v1.1.0 Feature Pass (Mobile)', () {
    test('formatUsername and UsernameFirstCapFormatter normalize cleanly', () {
      expect(formatUsername('ved'), 'Ved');
      expect(formatUsername('  karan'), 'Karan');
      expect(formatUsername('@abel'), 'Abel');
      expect(formatUsername('   '), '');
      expect(formatUsernameLive('  @ved '), 'Ved ');

      final formatter = UsernameFirstCapFormatter();
      final res = formatter.formatEditUpdate(
        const TextEditingValue(text: ''),
        const TextEditingValue(
          text: '@ved',
          selection: TextSelection.collapsed(offset: 4),
        ),
      );
      expect(res.text, 'Ved');
    });

    test('PrivateSessionGuard blocks recommendation signals and background flush', () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);

      final rec = RecommendationEngine(db: db, libraryDao: db.libraryDao);
      PrivateSessionGuard.setActive(true);
      const track = Track(
        id: 'priv_m1',
        title: 'Private Tune',
        artist: 'Hidden Artist',
        durationMs: 210000,
        source: 'youtube',
        sourceId: 'priv_m1',
      );

      rec.recordTrackStarted(track);
      await rec.recordPlaybackEngagement(
        track,
        playedMs: 180000,
        durationMs: 210000,
      );
      final signals = await db
          .customSelect('SELECT COUNT(*) AS c FROM listening_signals')
          .getSingle();
      expect(signals.read<int>('c'), 0);

      final sync = CloudSyncService(
        database: db,
        tokenStore: InMemoryTokenStore(),
      );
      expect(await sync.flushDirtySyncOnClose(), isFalse);
      expect(await sync.autoSyncOnAppOpen(), isNull);
    });

    test('NewReleaseRadarService rejects compilations/reissues, caches with 6h TTL, and resolves playable Single tracks', () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);

      final adapter = _RadarMockAdapter();
      final dio = Dio()..httpClientAdapter = adapter;
      final innerTube = _StubRadarInnerTube(const [
        Track(
          id: 'yt:sao_paulo_live',
          title: 'Sao Paulo',
          artist: 'The Weeknd',
          durationMs: 215000,
          source: 'youtube',
          sourceId: 'sao_paulo_live',
        ),
      ]);
      final radar = NewReleaseRadarService(
        settingsDao: db.settingsDao,
        libraryDao: db.libraryDao,
        dio: dio,
        innerTube: innerTube,
      );

      final nowMs = DateTime.utc(2026, 6, 20).millisecondsSinceEpoch;
      final first = await radar.fetchRadar(
        seedArtists: const ['The Weeknd', 'Eminem', 'Pritam'],
        nowMs: nowMs,
      );
      expect(first.length, 1);
      expect(first.first.title, 'Sao Paulo');
      expect(first.first.kind, 'Single');
      // 3 artists x 2 requests (musicArtist + lookup) = 6 requests
      expect(adapter.requests, 6);

      // Cached within 6h window -> 0 extra network requests
      final cached = await radar.fetchRadar(
        seedArtists: const ['The Weeknd', 'Eminem', 'Pritam'],
        nowMs: nowMs + 60000,
      );
      expect(cached.length, 1);
      expect(adapter.requests, 6);

      // Resolving the Single release returns a genuine playable YouTube studio track
      final playable = await radar.resolvePlayableTracksForRelease(first.first);
      expect(playable.length, 1);
      expect(playable.first.sourceId, 'sao_paulo_live');
      expect(innerTube.queries.first, 'Sao Paulo The Weeknd');
    });

    test('WrappedEngine computes only earned editions from SQLite history and capitalizes Top Language', () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);

      await db.customStatement(
        'INSERT OR REPLACE INTO user_taste_profile (id, languages_json, seed_artists_json, updated_at) VALUES (1, ?, ?, ?)',
        [jsonEncode(['hindi']), jsonEncode(['Arijit Singh']), 1000],
      );

      const t1 = Track(
        id: 'yt:w1',
        title: 'Starboy',
        artist: 'The Weeknd',
        durationMs: 240000,
        source: 'youtube',
        sourceId: 'w1',
      );
      const t2 = Track(
        id: 'yt:w2',
        title: 'December Snow',
        artist: 'Arijit Singh',
        durationMs: 200000,
        source: 'youtube',
        sourceId: 'w2',
      );
      await db.tracksDao.upsertTracks(const [t1, t2]);

      // Insert 1 H1 play (<5 threshold -> no Mid-Year 2026!) and 5 H2 plays in Nov/Dec 2026 (>=5 -> ONLY 2026 Wrapped!)
      await db.customStatement(
        'INSERT INTO history (track_id, played_at, played_duration_ms) VALUES (?, ?, ?)',
        ['yt:w1', DateTime.utc(2026, 3, 10, 23).millisecondsSinceEpoch, 240000],
      );
      for (var d = 1; d <= 5; d++) {
        await db.customStatement(
          'INSERT INTO history (track_id, played_at, played_duration_ms) VALUES (?, ?, ?)',
          ['yt:w2', DateTime.utc(2026, 12, d, 20).millisecondsSinceEpoch, 200000],
        );
      }

      final earned = await WrappedEngine.earnedEditions(
        db,
        now: DateTime.utc(2026, 12, 16),
      );
      expect(earned.map((e) => e.shortLabel).toList(), ['2026 Wrapped']);

      final annual = WrappedEngine.createEdition(2026, WrappedEditionKind.annual);
      final annualReport = await WrappedEngine.buildReport(
        db,
        edition: annual,
        isPreviewLive: false,
      );
      expect(annualReport.totalTracks, 2);
      expect(annualReport.topLanguage, 'Hindi');
      expect(annualReport.wrappedPlaylist.length, 2);
    });

    testWidgets('StatsAndWrappedScreen hides Lyric DNA and omits unearned 2025/Mid-Year 2026 Vault cards', (tester) async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);

      const t = Track(
        id: 'yt:st1',
        title: 'Blinding Lights',
        artist: 'The Weeknd',
        durationMs: 200000,
        source: 'youtube',
        sourceId: 'st1',
      );
      await db.tracksDao.upsertTrack(t);
      await db.customStatement(
        'INSERT OR REPLACE INTO user_taste_profile (id, languages_json, seed_artists_json, updated_at) VALUES (1, ?, ?, ?)',
        [jsonEncode(['hindi']), jsonEncode(['The Weeknd']), 1000],
      );
      for (var d = 1; d <= 5; d++) {
        await db.customStatement(
          'INSERT INTO history (track_id, played_at, played_duration_ms) VALUES (?, ?, ?)',
          ['yt:st1', DateTime.utc(2026, 12, d, 21).millisecondsSinceEpoch, 200000],
        );
      }

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            usernameProvider.overrideWith((_) async => 'Ved'),
          ],
          child: const MaterialApp(home: StatsAndWrappedScreen()),
        ),
      );
      await tester.pump();
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 120));
      });
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      expect(find.text('2026 Wrapped'), findsOneWidget);
      expect(find.text('Mid-Year 2026'), findsNothing);
      expect(find.text('2025 Wrapped'), findsNothing);
      expect(find.text('Lyric DNA'), findsNothing);
      expect(find.text('Vibe DNA'), findsNothing);
      expect(find.text('Hindi'), findsOneWidget);
    });

    test('CloudSyncController resets isSyncing on timeout and enforces 60s auto-sync cooldown without re-entry', () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final tokens = InMemoryTokenStore();
      var now = DateTime.utc(2026, 12, 16, 12, 0, 0);
      final adapter = _HangingTimeoutSyncAdapter();
      final dio = Dio()..httpClientAdapter = adapter;

      final service = CloudSyncService(
        database: db,
        dio: dio,
        tokenStore: tokens,
        nowProvider: () => now,
      );
      await service.saveSession(
        const CloudAuthSession(
          accessToken: 'jwt_test',
          refreshToken: 'ref_test',
          email: 'ved@example.com',
          userId: 'u1',
        ),
      );

      final ctrl = CloudSyncController(service: service, nowProvider: () => now);
      addTearDown(ctrl.dispose);
      await ctrl.hydrate();

      final res = await ctrl.syncNow(trigger: SyncTrigger.manual);
      expect(res.ok, isFalse);
      expect(ctrl.state.isSyncing, isFalse);
      expect(ctrl.state.hasSyncError, isTrue);

      // Auto-sync open runs at most once per 60s
      final firstAuto = await service.autoSyncOnAppOpen();
      expect(firstAuto, isNull);
      final callsAfterFirst = adapter.syncCalls;

      now = now.add(const Duration(seconds: 30));
      await service.autoSyncOnAppOpen();
      expect(adapter.syncCalls, callsAfterFirst);
    });

    test('TimeCapsuleRepository persists capsules and encodes/decodes share links', () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);

      final repo = TimeCapsuleRepository(db);
      final futureMs = DateTime.now().millisecondsSinceEpoch + 86400000;
      const track = Track(
        id: 'yt:cap1',
        title: 'Timeless',
        artist: 'The Weeknd',
        durationMs: 256000,
        source: 'youtube',
        sourceId: 'cap1',
      );
      final saved = await repo.createCapsule(
        title: 'College Memory',
        note: 'Replay next summer',
        tracks: const [track],
        unlockAtMs: futureMs,
      );
      expect(saved.isUnlocked(), isFalse);
      final all = await repo.listCapsules();
      expect(all.length, 1);
      expect(all.first.title, 'College Memory');

      final link = TimeCapsuleModel.encodeLink(
        title: saved.title,
        note: saved.note,
        unlockAtMs: saved.unlockAtMs,
        tracks: saved.tracks,
      );
      expect(link.startsWith('melo://capsule?d='), isTrue);
      final decoded = TimeCapsuleModel.decodeLink(link);
      expect(decoded, isNotNull);
      expect(decoded!.tracks.first.title, 'Timeless');
    });
  });
}
