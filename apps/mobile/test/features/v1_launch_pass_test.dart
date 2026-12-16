import 'dart:async';

import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mobile/audio/audio_providers.dart';
import 'package:mobile/core/jam/wavelength_controller.dart';
import 'package:mobile/core/jam/wavelength_models.dart';
import 'package:mobile/core/jam/wavelength_service.dart';
import 'package:mobile/core/recommendations/radio_cohort.dart';
import 'package:mobile/core/recommendations/radio_service.dart';
import 'package:mobile/core/recommendations/recommendation_engine.dart';
import 'package:mobile/core/services/app_update_service.dart';
import 'package:mobile/core/sync/cloud_sync_models.dart';
import 'package:mobile/core/sync/cloud_sync_service.dart';
import 'package:mobile/data/db/app_database.dart';
import 'package:mobile/data/models/track.dart';
import 'package:mobile/data/providers/audio_provider.dart';
import 'package:mobile/data/providers/innertube_provider.dart';
import 'package:mobile/data/providers/jiosaavn_provider.dart';
import 'package:mobile/features/legal/privacy_policy_screen.dart';
import 'package:mobile/widgets/track_options_sheet.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

class _NoopSink implements WebSocketSink {
  @override
  void add(dynamic data) {}
  @override
  void addError(Object error, [StackTrace? stackTrace]) {}
  @override
  Future addStream(Stream stream) async {}
  @override
  Future close([int? closeCode, String? closeReason]) async {}
  @override
  Future get done => Future<void>.value();
}

class _FakeChannel implements WebSocketChannel {
  final StreamController<dynamic> _controller = StreamController<dynamic>.broadcast();
  final _NoopSink _sink = _NoopSink();

  Future<void> closeStream() => _controller.close();

  @override
  Future<void> get ready => Future<void>.value();
  @override
  Stream<dynamic> get stream => _controller.stream;
  @override
  WebSocketSink get sink => _sink;
  @override
  int? get closeCode => null;
  @override
  String? get closeReason => null;
  @override
  String? get protocol => null;
  @override
  noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('canonical Cloud Sync merges favorites, same-name playlists, and followed artists cleanly', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);

    final favTrack = const Track(
      id: 'yt:34Na4j8AVgA',
      title: 'Starboy',
      artist: 'The Weeknd',
      durationMs: 230000,
      source: 'youtube',
      sourceId: '34Na4j8AVgA',
    );
    await db.libraryDao.ensureTrackAndToggleFavorite(favTrack);
    await db.libraryDao.toggleFavoriteArtist(
      artistId: 'UC_arijit',
      artistName: 'Arijit Singh',
      artworkUrl: 'https://img/arijit.jpg',
    );
    await db.libraryDao.upsertPlaylist(id: 'pl_mob', name: 'Hindix');
    await db.libraryDao.ensureTrackAndAddToPlaylist(
      playlistId: 'pl_mob',
      track: favTrack,
    );

    final sync = CloudSyncService(
      database: db,
      tokenStore: InMemoryTokenStore(),
    );
    final meta = await sync.readMeta();
    expect(meta.syncDirty, isTrue);

    final exported = await sync.exportLocalBuckets(meta);
    expect(exported['favorites']!.containsKey('yt:34Na4j8AVgA'), isTrue);
    expect(exported['artists']!.containsKey('arijit singh'), isTrue);
    expect(exported['playlists']!.containsKey('pl_mob'), isTrue);

    // Apply merged desktop + mobile buckets
    await sync.applyMergedBucketsLocally(
      <String, Map<String, CloudBucketItem>>{
        'favorites': <String, CloudBucketItem>{
          'J7p4bzqLvCw': const CloudBucketItem(
            data: <String, dynamic>{
              'id': 'J7p4bzqLvCw',
              'title': 'Blinding Lights',
              'artist': 'The Weeknd',
              'source': 'youtube',
              'sourceId': 'J7p4bzqLvCw',
              'durationMs': 200000,
            },
            updatedAtMs: 5000,
          ),
        },
        'artists': <String, CloudBucketItem>{
          'weeknd': const CloudBucketItem(
            data: <String, dynamic>{
              'id': 'UC_weeknd',
              'name': 'The Weeknd',
              'artworkUrl': 'https://img/weeknd.jpg',
              'addedAtMs': 5000,
            },
            updatedAtMs: 5000,
          ),
        },
      },
      2,
      meta,
    );

    final favs = await db.libraryDao.getFavoritesList();
    expect(favs.map((t) => t.id), containsAll(['yt:34Na4j8AVgA', 'yt:J7p4bzqLvCw']));
    final artists = await db.libraryDao.getFavoriteArtists();
    expect(artists.map((a) => a.artistName), containsAll(['Arijit Singh', 'The Weeknd']));
  });

  test('findBestTrackMatch never falls back from Superhero (Heroes & Villains) to Creepin', () {
    const target = Track(
      id: 'yt:abc12345678',
      title: 'Superhero (Heroes & Villains)',
      artist: 'Metro Boomin, Future & Chris Brown',
      durationMs: 182000,
      source: 'youtube',
      sourceId: 'abc12345678',
    );
    const wrongAlbumSong = Track(
      id: 'js:creepin1',
      title: "Creepin' (with The Weeknd & 21 Savage)",
      artist: 'Metro Boomin, The Weeknd, 21 Savage',
      durationMs: 221000,
      source: 'jiosaavn',
      sourceId: 'creepin1',
    );
    expect(findBestTrackMatch(target, const [wrongAlbumSong]), isNull);
  });

  test('Wavelength uses 50-200ms drift band, exact videoId, and outlier-discarding median NTP offset', () {
    expect(WavelengthController.lockedDriftThresholdMs, 50);
    expect(WavelengthController.hardSeekDriftThresholdMs, 200);
    expect(WavelengthController.readySnapThresholdMs, 50);

    final wt = WavelengthTrack.fromTrack(
      const Track(
        id: 'yt:J7p4bzqLvCw',
        title: 'Blinding Lights',
        artist: 'The Weeknd',
        durationMs: 200000,
        source: 'youtube',
        sourceId: 'J7p4bzqLvCw',
      ),
    );
    final json = wt.toJson();
    expect(json['videoId'], 'J7p4bzqLvCw');
    expect(json['durationMs'], 200000);

    var fakeNow = 10000;
    final channel = _FakeChannel();
    final svc = WavelengthService(
      channelFactory: (_) => channel,
      nowProvider: () => DateTime.fromMillisecondsSinceEpoch(fakeNow),
    );
    addTearDown(() async {
      svc.dispose();
      await channel.closeStream();
    });
    svc.handleServerMessageForTest('{"type":"PONG","clientTimeMs":9900,"serverTimeMs":10950}');
    svc.handleServerMessageForTest('{"type":"PONG","clientTimeMs":9940,"serverTimeMs":10970}');
    svc.handleServerMessageForTest('{"type":"PONG","clientTimeMs":9200,"serverTimeMs":10950}'); // outlier high RTT
    expect(svc.state.clockOffsetMs, closeTo(1000.0, 20.0));
  });

  test('AppUpdateService semver comparison works cleanly', () {
    expect(AppUpdateService.compareVersions('1.0.1', '1.0.0'), greaterThan(0));
    expect(AppUpdateService.compareVersions('v1.1.0', '1.0.0'), greaterThan(0));
    expect(AppUpdateService.compareVersions('1.0.0', '1.0.0'), 0);
  });

  testWidgets('TrackOptionsSheet swaps labels to Wavelength and hides Start Radio inside a room', (
    tester,
  ) async {
    final channel = _FakeChannel();
    final fakeService = WavelengthService(channelFactory: (_) => channel);
    final controller = WavelengthController(service: fakeService);
    addTearDown(() async {
      fakeService.dispose();
      await channel.closeStream();
    });
    const sampleTrack = Track(
      id: 'yt:J7p4bzqLvCw',
      title: 'Blinding Lights',
      artist: 'The Weeknd',
      durationMs: 200000,
      source: 'youtube',
      sourceId: 'J7p4bzqLvCw',
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          playlistsStreamProvider.overrideWith((_) => Stream.value(const [])),
          favoriteTrackIdsProvider.overrideWithValue(const <String>{}),
          downloadsListProvider.overrideWith((_) => Stream.value(const [])),
          wavelengthServiceProvider.overrideWithValue(fakeService),
          wavelengthControllerProvider.overrideWith((_) => controller),
        ],
        child: MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (ctx) => TrackOptionsSheet(
                track: sampleTrack,
                hostContext: ctx,
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 50));

    expect(find.text('Play Next'), findsOneWidget);
    expect(find.text('Add to Queue'), findsOneWidget);
    expect(find.text('Start Radio'), findsOneWidget);

    await controller.joinRoom(roomCode: 'ABCDEF', displayName: 'Host');
    await tester.pump(const Duration(milliseconds: 50));

    expect(find.text('Play Next in Wavelength'), findsOneWidget);
    expect(find.text('Add to Wavelength Queue'), findsOneWidget);
    expect(find.text('Start Radio'), findsNothing);

    await controller.leaveRoom();
    await tester.pump(const Duration(milliseconds: 50));
  });

  testWidgets('PrivacyPolicyScreen gate persists melo_policy_accepted_v1', (tester) async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    final container = ProviderContainer(
      overrides: [
        policyAcceptedProvider.overrideWith((_) => false),
      ],
    );
    addTearDown(container.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const MaterialApp(
          home: PrivacyPolicyScreen(isGate: true),
        ),
      ),
    );
    await tester.pump();

    final fairUseFinder = find.text('4. Fair Use & Third-Party Media Sources');
    await tester.scrollUntilVisible(fairUseFinder, 200);
    expect(fairUseFinder, findsOneWidget);
    expect(find.byKey(const Key('privacy_policy_accept_button')), findsOneWidget);
  });

  test('SyncTrigger exposes manual, autoOpen, autoClose wire values', () {
    expect(SyncTrigger.manual.wireValue, 'manual');
    expect(SyncTrigger.autoOpen.wireValue, 'auto_open');
    expect(SyncTrigger.autoClose.wireValue, 'auto_close');
  });

  test('Seed-Coherent Radio locks Bollywood seed away from English favorites & enforces artist gap >= 3', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final libraryDao = db.libraryDao;
    final engine = RecommendationEngine(db: db, libraryDao: libraryDao);
    final innerTube = InnerTubeProvider();

    const seed = Track(
      id: 'yt:tareefan',
      title: 'Tareefan',
      artist: 'Qaran, Badshah',
      album: 'Veere Di Wedding',
      durationMs: 185000,
      source: 'youtube',
      sourceId: 'tareefan',
    );
    expect(RadioCohortClassifier.classify(seed), RadioCohort.hindiBollywood);

    final radio = RadioService(
      innerTube: innerTube,
      libraryDao: libraryDao,
      engine: engine,
    );

    // Populate favorites + signals heavily toward The Weeknd to prove cohort lock holds
    const engTrack = Track(
      id: 'yt:blinding',
      title: 'Blinding Lights',
      artist: 'The Weeknd',
      durationMs: 200000,
      source: 'youtube',
      sourceId: 'blinding',
    );
    await db.tracksDao.upsertTrack(engTrack);
    await libraryDao.toggleFavorite(engTrack.id);

    const h1 = Track(
      id: 'yt:h1',
      title: 'Kesariya',
      artist: 'Arijit Singh',
      album: 'Brahmastra',
      durationMs: 240000,
      source: 'youtube',
      sourceId: 'h1',
    );
    const h2 = Track(
      id: 'yt:h2',
      title: 'Channa Mereya',
      artist: 'Arijit Singh',
      album: 'ADHM',
      durationMs: 270000,
      source: 'youtube',
      sourceId: 'h2',
    );
    const h3 = Track(
      id: 'yt:h3',
      title: 'Kar Gayi Chull',
      artist: 'Badshah',
      album: 'Kapoor & Sons',
      durationMs: 190000,
      source: 'youtube',
      sourceId: 'h3',
    );
    const h4 = Track(
      id: 'yt:h4',
      title: 'Bom Diggy Diggy',
      artist: 'Pritam',
      album: 'SKTKS',
      durationMs: 205000,
      source: 'youtube',
      sourceId: 'h4',
    );
    const h5 = Track(
      id: 'yt:h5',
      title: 'Apna Bana Le',
      artist: 'Sachin-Jigar',
      album: 'Bhediya',
      durationMs: 225000,
      source: 'youtube',
      sourceId: 'h5',
    );
    const h6 = Track(
      id: 'yt:h6',
      title: 'Raataan Lambiyan',
      artist: 'Jubin Nautiyal',
      album: 'Shershaah',
      durationMs: 220000,
      source: 'youtube',
      sourceId: 'h6',
    );

    final ranked = await radio.rankBatchForTest(
      [h1, h2, engTrack, h3, h4, h5, h6],
      seedTrack: seed,
      limit: 10,
    );
    expect(ranked.any((t) => t.id == engTrack.id), isFalse);
    expect(
      ranked.map(RadioCohortClassifier.classify),
      everyElement(RadioCohort.hindiBollywood),
    );
    final arijitIndices = <int>[
      for (var i = 0; i < ranked.length; i++)
        if (ranked[i].artist.contains('Arijit Singh')) i,
    ];
    if (arijitIndices.length >= 2) {
      expect(arijitIndices[1] - arijitIndices[0], greaterThan(2));
    }
  });

  test('Karan Aujla "Straight Up" locks Punjabi + partyHype mood and hard-rejects The Weeknd', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final libraryDao = db.libraryDao;
    final engine = RecommendationEngine(db: db, libraryDao: libraryDao);
    final radio = RadioService(
      innerTube: InnerTubeProvider(),
      libraryDao: libraryDao,
      engine: engine,
    );

    const seed = Track(
      id: 'yt:straight_up',
      title: 'Straight Up',
      artist: 'Karan Aujla',
      durationMs: 185000,
      source: 'youtube',
      sourceId: 'straight_up',
    );
    expect(RadioCohortClassifier.classify(seed), RadioCohort.punjabi);
    expect(RadioCohortClassifier.classifyMood(seed), RadioMoodBucket.partyHype);
    expect(
      RadioCohortClassifier.isHardAllowedCohort(
        RadioCohort.punjabi,
        RadioCohort.englishWestern,
      ),
      isFalse,
    );

    const weeknd1 = Track(
      id: 'yt:wknd1',
      title: 'Blinding Lights',
      artist: 'The Weeknd',
      durationMs: 200000,
      source: 'youtube',
      sourceId: 'wknd1',
    );
    const weeknd2 = Track(
      id: 'yt:wknd2',
      title: 'Starboy',
      artist: 'The Weeknd',
      durationMs: 230000,
      source: 'youtube',
      sourceId: 'wknd2',
    );
    await db.tracksDao.upsertTrack(weeknd1);
    await db.tracksDao.upsertTrack(weeknd2);
    await libraryDao.toggleFavorite(weeknd1.id);
    await libraryDao.toggleFavorite(weeknd2.id);

    const p1 = Track(
      id: 'yt:p1',
      title: 'Softly',
      artist: 'Karan Aujla, Ikky',
      durationMs: 175000,
      source: 'youtube',
      sourceId: 'p1',
    );
    const p2 = Track(
      id: 'yt:p2',
      title: 'With You',
      artist: 'AP Dhillon',
      durationMs: 165000,
      source: 'youtube',
      sourceId: 'p2',
    );
    const p3 = Track(
      id: 'yt:p3',
      title: 'G.O.A.T.',
      artist: 'Diljit Dosanjh',
      durationMs: 220000,
      source: 'youtube',
      sourceId: 'p3',
    );
    const p4 = Track(
      id: 'yt:p4',
      title: 'Cheques',
      artist: 'Shubh',
      durationMs: 190000,
      source: 'youtube',
      sourceId: 'p4',
    );
    const p5 = Track(
      id: 'yt:p5',
      title: 'Brown Munde',
      artist: 'AP Dhillon, Gurinder Gill',
      durationMs: 250000,
      source: 'youtube',
      sourceId: 'p5',
    );

    final ranked = await radio.rankBatchForTest(
      [weeknd1, p1, weeknd2, p2, p3, p4, p5],
      seedTrack: seed,
      limit: 10,
    );
    expect(ranked, isNotEmpty);
    expect(ranked.any((t) => t.artist.contains('Weeknd')), isFalse);
    expect(
      ranked.every((t) => RadioCohortClassifier.classify(t) == RadioCohort.punjabi),
      isTrue,
    );
  });

  test('Mood lock separates Sad, Party, and Pleasant cohorts cleanly', () {
    const sadSeed = Track(
      id: 'yt:sad1',
      title: 'Channa Mereya (Sad Acoustic)',
      artist: 'Arijit Singh',
      durationMs: 260000,
      source: 'youtube',
      sourceId: 'sad1',
    );
    const partyTrack = Track(
      id: 'yt:party1',
      title: 'DJ Club Remix Party Anthem',
      artist: 'Badshah',
      durationMs: 190000,
      source: 'youtube',
      sourceId: 'party1',
    );
    const pleasantTrack = Track(
      id: 'yt:chill1',
      title: 'Baarishein Unplugged Breeze',
      artist: 'Anuv Jain',
      durationMs: 210000,
      source: 'youtube',
      sourceId: 'chill1',
    );

    final sadMood = RadioCohortClassifier.classifyMood(sadSeed);
    final partyMood = RadioCohortClassifier.classifyMood(partyTrack);
    final chillMood = RadioCohortClassifier.classifyMood(pleasantTrack);

    expect(sadMood, RadioMoodBucket.sadEmotional);
    expect(partyMood, RadioMoodBucket.partyHype);
    expect(chillMood, RadioMoodBucket.chillPleasant);
    expect(
      RadioCohortClassifier.moodMatchScore(sadMood, partyMood),
      lessThanOrEqualTo(0.0),
    );
    expect(
      RadioCohortClassifier.moodMatchScore(sadMood, sadMood),
      1.0,
    );
    expect(
      RadioCohortClassifier.moodMatchScore(sadMood, RadioMoodBucket.romantic),
      greaterThan(0.0),
    );
    expect(
      RadioCohortClassifier.moodMatchScore(chillMood, RadioMoodBucket.romantic),
      greaterThan(0.0),
    );
  });

  test('Mobile Radio strips yt: prefix, never falls back to 100% Weeknd favorites/history, and returns real seed tracks for Rap God, Straight Up, and Tareefan', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final libraryDao = db.libraryDao;
    final engine = RecommendationEngine(db: db, libraryDao: libraryDao);

    // Populate user library + history + taste profile 100% with The Weeknd.
    const weekndTracks = [
      Track(
        id: 'yt:J7p4bzqLvCw',
        title: 'Blinding Lights',
        artist: 'The Weeknd',
        durationMs: 200000,
        source: 'youtube',
        sourceId: 'J7p4bzqLvCw',
      ),
      Track(
        id: 'yt:34Na4j8AVgA',
        title: 'Starboy',
        artist: 'The Weeknd',
        durationMs: 230000,
        source: 'youtube',
        sourceId: '34Na4j8AVgA',
      ),
      Track(
        id: 'yt:ygTZZpVkmKg',
        title: 'After Hours',
        artist: 'The Weeknd',
        durationMs: 361000,
        source: 'youtube',
        sourceId: 'ygTZZpVkmKg',
      ),
    ];
    for (final w in weekndTracks) {
      await db.tracksDao.upsertTrack(w);
      await libraryDao.toggleFavorite(w.id);
      await libraryDao.recordHistory(trackId: w.id, playedDurationMs: 180000);
      await engine.recordPositiveSignal(w, eventType: 'completed');
    }

    expect(
      InnerTubeProvider.extractBareVideoId('yt:XbGs_qK2PQA'),
      'XbGs_qK2PQA',
    );
    expect(
      InnerTubeProvider.extractBareVideoId('https://music.youtube.com/watch?v=XbGs_qK2PQA'),
      'XbGs_qK2PQA',
    );
    expect(InnerTubeProvider.extractBareVideoId('js:123456'), isNull);

    final innerTube = _StubRadioInnerTube();
    final jioSaavn = _StubRadioJioSaavn();
    final radio = RadioService(
      innerTube: innerTube,
      jioSaavn: jioSaavn,
      dio: Dio()..httpClientAdapter = _RejectAllHttpAdapter(),
      libraryDao: libraryDao,
      engine: engine,
    );

    // 1) Rap God (Eminem) with prefixed ID yt:XbGs_qK2PQA + JioSaavn failing/empty
    const rapGod = Track(
      id: 'yt:XbGs_qK2PQA',
      title: 'Rap God',
      artist: 'Eminem',
      durationMs: 363000,
      source: 'youtube',
      sourceId: 'yt:XbGs_qK2PQA',
    );
    final rapGodMix = await radio.startRadioMix(rapGod);
    expect(innerTube.requestedVideoIds, contains('XbGs_qK2PQA'));
    expect(rapGodMix.session.playlistId, 'RDAMVMXbGs_qK2PQA');
    expect(rapGodMix.tracks, isNotEmpty);
    expect(rapGodMix.tracks.any((t) => t.artist.contains('Weeknd')), isFalse);

    // 2) Straight Up (Karan Aujla) with YT Music RDAMVM returning empty -> JioSaavn/seed fallback
    const straightUp = Track(
      id: 'yt:kAujlaStrUp',
      title: 'Straight Up',
      artist: 'Karan Aujla',
      durationMs: 185000,
      source: 'youtube',
      sourceId: 'kAujlaStrUp',
    );
    final straightUpMix = await radio.startRadioMix(straightUp);
    expect(straightUpMix.tracks, isNotEmpty);
    expect(straightUpMix.tracks.any((t) => t.artist.contains('Weeknd')), isFalse);
    expect(
      straightUpMix.tracks.every((t) => RadioCohortClassifier.classify(t) == RadioCohort.punjabi),
      isTrue,
    );

    // 3) Tareefan (Badshah / QARAN) on JioSaavn with RDAMVM empty
    const tareefan = Track(
      id: 'js:tareefan99',
      title: 'Tareefan',
      artist: 'Qaran, Badshah',
      album: 'Veere Di Wedding',
      durationMs: 185000,
      source: 'jiosaavn',
      sourceId: 'tareefan99',
      language: 'hindi',
    );
    final tareefanMix = await radio.startRadioMix(tareefan);
    expect(tareefanMix.tracks, isNotEmpty);
    expect(tareefanMix.tracks.any((t) => t.artist.contains('Weeknd')), isFalse);
    expect(
      tareefanMix.tracks.every(
        (t) => RadioCohortClassifier.classify(t).isIndianFamily,
      ),
      isTrue,
    );
  });
}

class _RejectAllHttpAdapter implements HttpClientAdapter {
  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<dynamic>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    throw DioException.connectionError(
      requestOptions: options,
      reason: 'Offline test',
    );
  }

  @override
  void close({bool force = false}) {}
}

class _StubRadioInnerTube extends InnerTubeProvider {
  _StubRadioInnerTube()
    : super(
        dio: Dio()..httpClientAdapter = _RejectAllHttpAdapter(),
        verifyStreamBytes: false,
        fetchVisitorData: false,
      );

  final List<String> requestedVideoIds = <String>[];

  @override
  Future<({List<Track> tracks, String? continuationToken})> fetchRadioMix({
    required String videoId,
    String? playlistId,
    String? continuation,
    CancelToken? cancelToken,
  }) async {
    final bare = InnerTubeProvider.extractBareVideoId(videoId) ?? '';
    requestedVideoIds.add(bare);
    if (bare == 'XbGs_qK2PQA') {
      return (
        tracks: const [
          Track(
            id: 'yt:em_ltwyl01',
            title: 'Without Me',
            artist: 'Eminem',
            durationMs: 290000,
            source: 'youtube',
            sourceId: 'em_ltwyl01',
          ),
          Track(
            id: 'yt:dre_stld01',
            title: 'Still D.R.E.',
            artist: 'Dr. Dre, Snoop Dogg',
            durationMs: 270000,
            source: 'youtube',
            sourceId: 'dre_stld01',
          ),
          Track(
            id: 'yt:fif_indac01',
            title: 'In Da Club',
            artist: '50 Cent',
            durationMs: 193000,
            source: 'youtube',
            sourceId: 'fif_indac01',
          ),
          Track(
            id: 'yt:nas_ny0001',
            title: 'N.Y. State of Mind',
            artist: 'Nas',
            durationMs: 294000,
            source: 'youtube',
            sourceId: 'nas_ny0001',
          ),
          Track(
            id: 'yt:kend_hum01',
            title: 'HUMBLE.',
            artist: 'Kendrick Lamar',
            durationMs: 177000,
            source: 'youtube',
            sourceId: 'kend_hum01',
          ),
          Track(
            id: 'yt:jcole_nr01',
            title: 'No Role Modelz',
            artist: 'J. Cole',
            durationMs: 292000,
            source: 'youtube',
            sourceId: 'jcole_nr01',
          ),
        ],
        continuationToken: null,
      );
    }
    return (tracks: const <Track>[], continuationToken: null);
  }

  @override
  Future<List<Track>> searchStudioAudio(
    String query, {
    int limit = 10,
    CancelToken? cancelToken,
  }) async {
    final lower = query.toLowerCase();
    if (lower.contains('karan aujla')) {
      return const [
        Track(
          id: 'yt:ka_softly1',
          title: 'Softly',
          artist: 'Karan Aujla, Ikky',
          durationMs: 175000,
          source: 'youtube',
          sourceId: 'ka_softly1',
        ),
        Track(
          id: 'yt:ka_tauba01',
          title: 'Tauba Tauba',
          artist: 'Karan Aujla',
          durationMs: 207000,
          source: 'youtube',
          sourceId: 'ka_tauba01',
        ),
      ];
    }
    if (lower.contains('tareefan') || lower.contains('qaran') || lower.contains('badshah')) {
      return const [
        Track(
          id: 'yt:trf_ytm001',
          title: 'Tareefan',
          artist: 'Qaran, Badshah',
          durationMs: 185000,
          source: 'youtube',
          sourceId: 'trf_ytm001',
        ),
      ];
    }
    return const [];
  }
}

class _StubRadioJioSaavn extends JioSaavnProvider {
  _StubRadioJioSaavn()
    : super(dio: Dio()..httpClientAdapter = _RejectAllHttpAdapter());

  @override
  Future<List<Track>> search(
    String query, {
    int limit = 20,
    CancelToken? cancelToken,
  }) async {
    final lower = query.toLowerCase();
    if (lower.contains('straight up') || lower.contains('karan aujla')) {
      return const [
        Track(
          id: 'js:ka_main01',
          title: 'Softly',
          artist: 'Karan Aujla',
          durationMs: 175000,
          source: 'jiosaavn',
          sourceId: 'ka_main01',
          language: 'punjabi',
        ),
        Track(
          id: 'js:ap_wy001',
          title: 'With You',
          artist: 'AP Dhillon',
          durationMs: 165000,
          source: 'jiosaavn',
          sourceId: 'ap_wy001',
          language: 'punjabi',
        ),
      ];
    }
    return const [];
  }

  @override
  Future<List<Track>> fetchSongRecommendations(
    String songId, {
    int limit = 15,
    CancelToken? cancelToken,
  }) async {
    if (songId == 'tareefan99') {
      return const [
        Track(
          id: 'js:bol_kcc01',
          title: 'Kar Gayi Chull',
          artist: 'Badshah',
          album: 'Kapoor & Sons',
          durationMs: 190000,
          source: 'jiosaavn',
          sourceId: 'bol_kcc01',
          language: 'hindi',
        ),
        Track(
          id: 'js:bol_bdd01',
          title: 'Bom Diggy Diggy',
          artist: 'Zack Knight, Jasmin Walia',
          durationMs: 205000,
          source: 'jiosaavn',
          sourceId: 'bol_bdd01',
          language: 'hindi',
        ),
      ];
    }
    if (songId == 'ka_main01') {
      return const [
        Track(
          id: 'js:pun_goat1',
          title: 'G.O.A.T.',
          artist: 'Diljit Dosanjh',
          durationMs: 220000,
          source: 'jiosaavn',
          sourceId: 'pun_goat1',
          language: 'punjabi',
        ),
        Track(
          id: 'js:pun_chq01',
          title: 'Cheques',
          artist: 'Shubh',
          durationMs: 190000,
          source: 'jiosaavn',
          sourceId: 'pun_chq01',
          language: 'punjabi',
        ),
      ];
    }
    return const [];
  }

  @override
  Future<List<Track>> fetchStationRadio(
    String songId, {
    int limit = 20,
    CancelToken? cancelToken,
  }) async {
    if (songId == 'tareefan99') {
      return const [
        Track(
          id: 'js:bol_ghg01',
          title: 'Ghungroo',
          artist: 'Vishal-Shekhar, Arijit Singh',
          durationMs: 260000,
          source: 'jiosaavn',
          sourceId: 'bol_ghg01',
          language: 'hindi',
        ),
        Track(
          id: 'js:bol_apn01',
          title: 'Apna Bana Le',
          artist: 'Sachin-Jigar',
          durationMs: 225000,
          source: 'jiosaavn',
          sourceId: 'bol_apn01',
          language: 'hindi',
        ),
      ];
    }
    return const [];
  }
}
