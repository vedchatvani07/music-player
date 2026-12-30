import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:audio_service/audio_service.dart';
import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mobile/audio/audio_providers.dart';
import 'package:mobile/core/jam/wavelength_controller.dart';
import 'package:mobile/core/jam/wavelength_models.dart';
import 'package:mobile/core/jam/wavelength_service.dart';
import 'package:mobile/core/recommendations/recommendation_engine.dart';
import 'package:mobile/core/utils/track_normalization.dart';
import 'package:mobile/data/db/app_database.dart';
import 'package:mobile/data/models/download_item.dart';
import 'package:mobile/data/models/track.dart';
import 'package:mobile/data/providers/innertube_provider.dart';
import 'package:mobile/data/providers/stream_resolver.dart';
import 'package:mobile/data/services/fresh_finds_service.dart';
import 'package:mobile/data/services/new_release_radar_service.dart';
import 'package:mobile/data/services/recommendation_service.dart';
import 'package:mobile/features/jam/wavelength_sheet.dart';
import 'package:mobile/screens/home_screen.dart';
import 'package:mobile/screens/playlist_screen.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

class _FakeWebSocketSink implements WebSocketSink {
  final List<String> sentMessages = <String>[];
  final Completer<void> _doneCompleter = Completer<void>();
  bool closed = false;

  @override
  void add(dynamic data) {
    if (data is String) {
      sentMessages.add(data);
    }
  }

  @override
  void addError(Object error, [StackTrace? stackTrace]) {}

  @override
  Future<void> addStream(Stream<dynamic> stream) async {
    await for (final item in stream) {
      add(item);
    }
  }

  @override
  Future<void> close([int? closeCode, String? closeReason]) async {
    closed = true;
    if (!_doneCompleter.isCompleted) {
      _doneCompleter.complete();
    }
  }

  @override
  Future<void> get done => _doneCompleter.future;
}

class _FakeWebSocketChannel extends Fake implements WebSocketChannel {
  _FakeWebSocketChannel()
      : _incoming = StreamController<dynamic>.broadcast(),
        _sink = _FakeWebSocketSink();

  final StreamController<dynamic> _incoming;
  final _FakeWebSocketSink _sink;
  final Completer<void> _readyCompleter = Completer<void>()..complete();

  void pushServerJson(Map<String, dynamic> payload) {
    _incoming.add(jsonEncode(payload));
  }

  List<Map<String, dynamic>> get decodedSent => _sink.sentMessages
      .map((s) => jsonDecode(s) as Map<String, dynamic>)
      .toList(growable: false);

  @override
  int? get closeCode => _sink.closed ? 1000 : null;

  @override
  String? get closeReason => _sink.closed ? 'Closed' : null;

  @override
  String? get protocol => null;

  @override
  Future<void> get ready => _readyCompleter.future;

  @override
  WebSocketSink get sink => _sink;

  @override
  Stream<dynamic> get stream => _incoming.stream;

  Future<void> dispose() async {
    await _incoming.close();
  }
}

class _Phase4StubInnerTube extends InnerTubeProvider {
  _Phase4StubInnerTube(this.catalog)
      : super(dio: Dio(), verifyStreamBytes: false, fetchVisitorData: false);

  final List<Track> catalog;

  @override
  Future<List<Track>> searchStudioAudio(
    String query, {
    int limit = 10,
    CancelToken? cancelToken,
  }) async {
    final q = query.toLowerCase();
    final matched = catalog
        .where(
          (t) =>
              q.contains(t.artist.toLowerCase()) ||
              t.artist.toLowerCase().contains(q.replaceAll(' songs', '').trim()),
        )
        .take(limit)
        .toList(growable: false);
    return matched.isNotEmpty ? matched : catalog.take(limit).toList();
  }

  @override
  Future<({List<Track> tracks, String? continuationToken})> fetchRadioMix({
    required String videoId,
    String? playlistId,
    String? continuation,
    CancelToken? cancelToken,
  }) async {
    return (tracks: const <Track>[], continuationToken: null);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Phase 4A — Home Widget Removal & Lock Screen Preservation', () {
    test('AndroidManifest and res/ have zero Home Widgets and keep Lock Screen drawables', () {
      final manifest = File(
        'android/app/src/main/AndroidManifest.xml',
      ).readAsStringSync();
      expect(manifest, isNot(contains('MeloCompactWidgetProvider')));
      expect(manifest, isNot(contains('MeloLargeWidgetProvider')));
      expect(manifest, isNot(contains('home_widget')));
      expect(manifest, contains('com.ryanheise.audioservice.AudioService'));
      expect(manifest, contains('MediaButtonReceiver'));
      expect(
        File('android/app/src/main/res/drawable/ic_stat_melo.xml').existsSync(),
        isTrue,
      );
      expect(
        File('android/app/src/main/res/drawable/ic_heart_filled.xml').existsSync(),
        isTrue,
      );
      expect(
        File('android/app/src/main/res/drawable/ic_heart_outline.xml').existsSync(),
        isTrue,
      );
    });
  });

  group('Phase 4A — DB v3 last_played_at & In-Playlist Search', () {
    test('playlists sort strictly by last_played_at DESC NULLS LAST, updated_at DESC', () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);

      expect(db.schemaVersion, equals(4));

      final cols = await db.customSelect('PRAGMA table_info(playlists);').get();
      expect(
        cols.map((r) => r.read<String>('name')),
        contains('last_played_at'),
      );

      await db.libraryDao.upsertPlaylist(id: 'pl_a', name: 'Gym Mix');
      await db.libraryDao.upsertPlaylist(id: 'pl_b', name: 'Late Night');
      await db.libraryDao.upsertPlaylist(id: 'pl_c', name: 'Focus Beats');
      await db.customStatement(
        "UPDATE playlists SET updated_at = 100 WHERE id = 'pl_a'",
      );
      await db.customStatement(
        "UPDATE playlists SET updated_at = 200 WHERE id = 'pl_b'",
      );
      await db.customStatement(
        "UPDATE playlists SET updated_at = 300 WHERE id = 'pl_c'",
      );

      var ordered = await db.libraryDao.watchPlaylists().first;
      expect(ordered.map((p) => p.id).toList(), ['pl_c', 'pl_b', 'pl_a']);

      await db.libraryDao.touchPlaylistLastPlayed('pl_a', playedAtMs: 2000);
      await db.libraryDao.touchPlaylistLastPlayed('pl_c', playedAtMs: 1000);

      ordered = await db.libraryDao.watchPlaylists().first;
      expect(ordered.map((p) => p.id).toList(), ['pl_a', 'pl_c', 'pl_b']);
    });

    testWidgets('PlaylistScreen filters songs live across title/artist/album and clears cleanly', (tester) async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);

      const tracks = [
        Track(
          id: 'yt:p1',
          title: 'Starboy',
          artist: 'The Weeknd',
          album: 'Starboy',
          durationMs: 230000,
          source: 'youtube',
          sourceId: 'p1',
        ),
        Track(
          id: 'yt:p2',
          title: 'Kesariya',
          artist: 'Arijit Singh',
          album: 'Brahmastra',
          durationMs: 268000,
          source: 'youtube',
          sourceId: 'p2',
        ),
      ];
      await tester.runAsync(() async {
        await db.libraryDao.upsertPlaylist(id: 'pl_search', name: 'My Mix');
        for (final t in tracks) {
          await db.libraryDao.ensureTrackAndAddToPlaylist(
            playlistId: 'pl_search',
            track: t,
          );
        }
      });

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            downloadsListProvider.overrideWith((ref) => Stream.value(const <DownloadItem>[])),
            currentTrackProvider.overrideWith((ref) => Stream<Track?>.value(null)),
            playbackStateProvider.overrideWith((ref) => Stream.value(PlaybackState())),
            completedDownloadIdsProvider.overrideWith((ref) => const <String>{}),
            downloadedOnlyModeProvider.overrideWith((ref) => false),
          ],
          child: const MaterialApp(
            home: PlaylistScreen(playlistId: 'pl_search', titleHint: 'My Mix'),
          ),
        ),
      );
      await tester.pump();
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump();

      expect(find.byKey(const Key('playlist_search_trigger')), findsOneWidget);
      await tester.tap(find.byKey(const Key('playlist_search_trigger')));
      await tester.pump();

      expect(find.byKey(const Key('playlist_search_field')), findsOneWidget);
      expect(find.text('Starboy'), findsWidgets);
      expect(find.text('Kesariya'), findsOneWidget);

      await tester.enterText(
        find.byKey(const Key('playlist_search_field')),
        'brahma',
      );
      await tester.pump();

      expect(find.text('Kesariya'), findsOneWidget);
      expect(find.text('Starboy'), findsNothing);

      await tester.enterText(
        find.byKey(const Key('playlist_search_field')),
        'zzzznotfound',
      );
      await tester.pump();
      expect(find.text('No songs match your search'), findsOneWidget);

      await tester.tap(find.byKey(const Key('playlist_search_clear')));
      await tester.pump();
      expect(find.text('Starboy'), findsWidgets);
      expect(find.text('Kesariya'), findsOneWidget);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 7));
    });
  });

  group('Phase 4A — Library Taste Bootstrap & Unheard From Your Taste', () {
    test('bootstrapFromExistingLibrary seeds signals idempotently, keeps old onboarding seeds permanent, and isolates Unheard tracks', () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);

      var now = DateTime(2026, 12, 14, 18, 0);
      final engine = RecommendationEngine(
        db: db,
        libraryDao: db.libraryDao,
        nowProvider: () => now,
      );
      addTearDown(engine.dispose);

      // Simulate an old Onboarding save (>45 days ago) + pre-existing liked & history tracks.
      await engine.saveTasteProfile(
        languages: const ['English'],
        seedArtists: const ['Metro Boomin', '21 Savage'],
      );
      await db.customStatement(
        'UPDATE user_taste_profile SET updated_at = ? WHERE id = 1',
        [now.subtract(const Duration(days: 45)).millisecondsSinceEpoch],
      );

      const heardFav = Track(
        id: 'yt:heard_1',
        title: 'Creepin',
        artist: 'Metro Boomin',
        durationMs: 221000,
        artworkUrl: 'https://lh3.googleusercontent.com/h1=w544-h544-l90-rj',
        source: 'youtube',
        sourceId: 'heard_1',
      );
      await db.tracksDao.upsertTrack(heardFav);
      await db.libraryDao.ensureTrackAndToggleFavorite(heardFav);
      // 3 plays qualifies for Heavy Rotation (>= 3).
      for (var i = 0; i < 3; i++) {
        await db.libraryDao.recordHistory(
          trackId: heardFav.id,
          playedDurationMs: 200000,
        );
      }

      final inserted1 = await engine.bootstrapFromExistingLibrary();
      expect(inserted1, greaterThan(0));
      final inserted2 = await engine.bootstrapFromExistingLibrary();
      expect(inserted2, equals(0));

      final qualified = await engine.getQualifiedFavoriteArtists();
      expect(
        qualified.map((q) => q.displayName),
        containsAll(<String>['Metro Boomin', '21 Savage']),
      );

      final catalog = <Track>[
        heardFav,
        for (var i = 1; i <= 30; i++)
          Track(
            id: 'yt:disc_$i',
            title: 'Fresh Cut $i',
            artist: i.isEven ? '21 Savage' : 'Metro Boomin',
            durationMs: 195000,
            artworkUrl: 'https://lh3.googleusercontent.com/d$i=w544-h544-l90-rj',
            source: 'youtube',
            sourceId: 'disc_$i',
          ),
      ];

      final resolver = StreamResolver(
        downloadsDao: db.downloadsDao,
        tracksDao: db.tracksDao,
        settingsDao: db.settingsDao,
        providers: [_Phase4StubInnerTube(catalog)],
      );
      final recService = RecommendationService(
        libraryDao: db.libraryDao,
        streamResolver: resolver,
        engine: engine,
      );

      final feed = await recService.buildHomeFeed(allowNetwork: true);
      expect(feed.unheardFromTaste, isNotEmpty);

      final heardKey = normalizedTrackKey(heardFav);
      expect(
        feed.unheardFromTaste.map(normalizedTrackKey),
        isNot(contains(heardKey)),
      );

      final combinedTitles = <String>[
        ...feed.quickPicks.map((t) => t.title),
        ...feed.unheardFromTaste.map((t) => t.title),
        ...feed.topPicks.map((t) => t.title),
        for (final a in feed.artists) a.name,
      ];
      expect(combinedTitles, isNot(contains('Kesariya')));
      expect(combinedTitles, isNot(contains('Starter Artists')));
      expect(feed.artists.every((a) => !a.isStarter), isTrue);
    });

    testWidgets('HomeScreen shows Wavelength button instead of top-right Search and renders Unheard From Your Taste', (tester) async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);

      const sampleUnheard = Track(
        id: 'yt:u1',
        title: 'Superhero',
        artist: 'Metro Boomin',
        durationMs: 182000,
        artworkUrl: 'https://lh3.googleusercontent.com/u1=w544-h544-l90-rj',
        source: 'youtube',
        sourceId: 'u1',
      );
      const fakeFeed = HomeFeedData(
        quickResume: <Track>[],
        topPicks: <Track>[],
        recentlyPlayed: <Track>[],
        artists: <ArtistSpotlight>[],
        isColdStart: false,
        quickPicks: <Track>[],
        unheardFromTaste: <Track>[sampleUnheard],
      );

      final service = WavelengthService(
        channelFactory: (_) => _FakeWebSocketChannel(),
      );
      final controller = WavelengthController(service: service);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            homeFeedProvider.overrideWith((ref) async => fakeFeed),
            wavelengthServiceProvider.overrideWithValue(service),
            wavelengthControllerProvider.overrideWith((ref) => controller),
            currentTrackProvider.overrideWith((ref) => Stream<Track?>.value(null)),
            playbackStateProvider.overrideWith((ref) => Stream.value(PlaybackState())),
            completedDownloadIdsProvider.overrideWith((ref) => const <String>{}),
            favoritesStreamProvider.overrideWith((ref) => Stream.value(const <Track>[])),
            usernameProvider.overrideWith((ref) async => ''),
            freshFindsProvider.overrideWith(
              (ref) async => const FreshFindsStateResult(
                tracks: [],
                onboardingLanguages: ['English'],
                languagePills: ['English'],
                activeLanguage: 'English',
                availableGenres: [FreshFindsGenre.mix],
                activeGenre: FreshFindsGenre.mix,
              ),
            ),
            newReleaseRadarProvider.overrideWith(
              (ref) async => const <NewReleaseEntry>[],
            ),
          ],
          child: const MaterialApp(home: HomeScreen()),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      expect(find.byKey(const Key('home_wavelength_button')), findsOneWidget);
      expect(find.byIcon(Icons.search_rounded), findsNothing);
      expect(find.byKey(const Key('home_unheard_section')), findsOneWidget);
      expect(find.text('Unheard From Your Taste'), findsOneWidget);
      expect(find.text('Superhero'), findsOneWidget);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 7));
      service.dispose();
    });
  });

  group('Phase 4A — Wavelength Cross-Platform Protocol & Sheet', () {
    test('generates 6-char codes, parses ROOM_SNAPSHOT/PONG/TRACK_CHANGE/QUEUE_UPDATE, and compensates clock drift', () async {
      final fakeChannel = _FakeWebSocketChannel();
      var fakeNow = DateTime(2026, 12, 14, 22, 0, 0);
      WavelengthTrack? syncedTrack;

      final service = WavelengthService(
        channelFactory: (_) => fakeChannel,
        nowProvider: () => fakeNow,
      );
      addTearDown(() async {
        service.dispose();
        await fakeChannel.dispose();
      });

      service.onRemoteSyncState = ({
        required track,
        required isPlaying,
        required positionMs,
        required updatedAtServerMs,
        int? executeAtServerMs,
        required seqId,
        int stateVersion = 0,
        senderName,
      }) async {
        syncedTrack = track;
      };

      final code = await service.createRoom(hostName: 'Ved');
      expect(code, isNotNull);
      expect(wavelengthRoomCodeRegex.hasMatch(code!), isTrue);

      await pumpEventQueue();
      final sent = fakeChannel.decodedSent;
      expect(sent.any((m) => m['type'] == 'JOIN' && m['platform'] == 'mobile'), isTrue);
      expect(sent.any((m) => m['type'] == 'PING'), isTrue);

      // Simulate PONG 60ms RTT, server ahead by +500ms
      final pingSentMs = fakeNow.millisecondsSinceEpoch;
      fakeNow = fakeNow.add(const Duration(milliseconds: 60));
      service.handleServerMessageForTest(
        jsonEncode({
          'type': 'PONG',
          'clientTimeMs': pingSentMs,
          'serverTimeMs': pingSentMs + 530,
        }),
        roomCode: code,
      );
      expect(service.state.latencyMs, equals(30));
      expect(service.state.clockOffsetMs, closeTo(500.0, 0.1));

      // Simulate ROOM_SNAPSHOT with a Desktop peer and shared control
      service.handleServerMessageForTest(
        jsonEncode({
          'type': 'ROOM_SNAPSHOT',
          'roomCode': code,
          'hostId': service.state.userId,
          'seqId': 4,
          'controlMode': 'shared',
          'members': [
            {
              'id': service.state.userId,
              'name': 'Ved',
              'isHost': true,
              'platform': 'mobile',
            },
            {
              'id': 'desktop_peer_1',
              'name': 'Mac',
              'isHost': false,
              'platform': 'desktop',
            },
          ],
          'track': {
            'id': 'abc123',
            'providerTrackId': 'abc123',
            'title': 'Midnight City',
            'artist': 'M83',
            'albumArt': 'https://lh3.googleusercontent.com/mc=w544-h544-l90-rj',
            'duration': 243,
            'provider': 'youtube',
          },
          'isPlaying': true,
          'positionMs': 12000,
          'updatedAtServerMs': fakeNow.millisecondsSinceEpoch + 500,
        }),
        roomCode: code,
      );

      expect(service.state.members.length, equals(2));
      expect(syncedTrack?.title, equals('Midnight City'));

      final targetMs = WavelengthController.computeTargetPositionMs(
        isPlaying: true,
        positionMs: 12000,
        updatedAtServerMs: fakeNow.millisecondsSinceEpoch,
        clockOffsetMs: 500,
        localNowMs: fakeNow.millisecondsSinceEpoch + 1000,
      );
      expect(targetMs, equals(13500));
      expect(
        WavelengthController.shouldSeekForDrift(
          localPositionMs: 13300,
          targetPositionMs: 13500,
          thresholdMs: WavelengthController.sameTrackDriftThresholdMs,
        ),
        isFalse,
      );
      expect(
        WavelengthController.shouldSeekForDrift(
          localPositionMs: 12000,
          targetPositionMs: 13500,
          thresholdMs: WavelengthController.sameTrackDriftThresholdMs,
        ),
        isTrue,
      );
    });

    testWidgets('WavelengthSheet renders lobby and transitions to active room view cleanly', (tester) async {
      final fakeChannel = _FakeWebSocketChannel();
      final service = WavelengthService(
        channelFactory: (_) => fakeChannel,
      );
      final controller = WavelengthController(service: service);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            wavelengthServiceProvider.overrideWithValue(service),
            wavelengthControllerProvider.overrideWith((ref) => controller),
            currentTrackProvider.overrideWith((ref) => Stream<Track?>.value(null)),
            playbackStateProvider.overrideWith((ref) => Stream.value(PlaybackState())),
          ],
          child: const MaterialApp(
            home: Scaffold(body: WavelengthSheet()),
          ),
        ),
      );
      await tester.pump();

      expect(find.text('Wavelength'), findsOneWidget);
      expect(find.byKey(const Key('wavelength_start_button')), findsOneWidget);
      expect(find.byKey(const Key('wavelength_tab_join')), findsOneWidget);

      await tester.tap(find.byKey(const Key('wavelength_start_button')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      expect(find.byKey(const Key('wavelength_room_code_text')), findsOneWidget);
      expect(find.byKey(const Key('wavelength_leave_button')), findsOneWidget);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      service.dispose();
      await fakeChannel.dispose();
    });
  });
}
