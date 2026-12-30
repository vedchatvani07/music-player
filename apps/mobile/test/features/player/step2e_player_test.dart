import 'dart:async';
import 'dart:io';

import 'package:audio_service/audio_service.dart';
import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:just_audio/just_audio.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mobile/app.dart';
import 'package:mobile/audio/audio_providers.dart';
import 'package:mobile/audio/audio_session_setup.dart';
import 'package:mobile/audio/audio_telemetry.dart';
import 'package:mobile/audio/cache_manager.dart';
import 'package:mobile/audio/melo_audio_handler.dart';
import 'package:mobile/core/constants/app_constants.dart';
import 'package:mobile/data/db/app_database.dart';
import 'package:mobile/data/integrations/sponsorblock_service.dart';
import 'package:mobile/data/lyrics/lrclib_service.dart';
import 'package:mobile/data/models/download_item.dart';
import 'package:mobile/data/models/lyric_models.dart';
import 'package:mobile/data/models/track.dart';
import 'package:mobile/data/providers/audio_provider.dart';
import 'package:mobile/data/providers/stream_resolver.dart';
import 'package:mobile/data/services/artist_album_service.dart';
import 'package:mobile/data/services/recommendation_service.dart';
import 'package:mobile/features/player/crescent_sleep_timer_icon.dart';
import 'package:mobile/features/player/depth_lyrics_view.dart';
import 'package:mobile/features/player/desktop_progress_bar.dart';
import 'package:mobile/features/player/gramophone_turntable.dart';
import 'package:mobile/features/player/queue_sheet.dart';
import 'package:mobile/features/player/sleep_timer_controller.dart';
import 'package:mobile/theme/oled_theme.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _StubAudioPlayer implements MeloAudioPlayer {
  final _events = StreamController<PlaybackEvent>.broadcast();
  final _errors = StreamController<PlayerException>.broadcast();
  final _positions = StreamController<Duration>.broadcast();
  final _durations = StreamController<Duration?>.broadcast();
  final _playing = StreamController<bool>.broadcast();
  final _proc = StreamController<ProcessingState>.broadcast();
  final _sessions = StreamController<int?>.broadcast();

  bool _isPlaying = false;
  double lastVolume = 1.0;

  void emitCompleted() {
    _proc.add(ProcessingState.completed);
  }

  @override
  Stream<PlaybackEvent> get playbackEventStream => _events.stream;
  @override
  Stream<PlayerException> get errorStream => _errors.stream;
  @override
  Stream<Duration> get positionStream => _positions.stream;
  @override
  Stream<Duration?> get durationStream => _durations.stream;
  @override
  Stream<bool> get playingStream => _playing.stream;
  @override
  Stream<ProcessingState> get processingStateStream => _proc.stream;
  @override
  Stream<int?> get androidAudioSessionIdStream => _sessions.stream;

  @override
  bool get playing => _isPlaying;
  @override
  ProcessingState get processingState => ProcessingState.ready;
  @override
  Duration get position => Duration.zero;
  @override
  Duration get bufferedPosition => Duration.zero;
  @override
  Duration? get duration => const Duration(minutes: 3);
  @override
  double get speed => 1.0;
  @override
  int? get androidAudioSessionId => null;

  @override
  Future<Duration?> setResolvedSource(
    ResolvedStream stream, {
    required MediaItem mediaItem,
    Duration initialPosition = Duration.zero,
  }) async => const Duration(minutes: 3);

  @override
  Future<void> play() async {
    _isPlaying = true;
    _playing.add(true);
  }

  @override
  Future<void> pause() async {
    _isPlaying = false;
    _playing.add(false);
  }

  @override
  Future<void> stop() async {
    _isPlaying = false;
    _playing.add(false);
  }

  @override
  Future<void> seek(Duration position) async {}

  @override
  Future<void> setVolume(double volume) async {
    lastVolume = volume;
  }

  @override
  Future<void> setSpeed(double speed) async {}

  @override
  Future<void> dispose() async {
    await _events.close();
    await _errors.close();
    await _positions.close();
    await _durations.close();
    await _playing.close();
    await _proc.close();
    await _sessions.close();
  }
}

class _NoOpAudioSession extends AudioSessionSetup {
  _NoOpAudioSession()
      : super(
          isPlaying: () => false,
          onPause: () async {},
          onResume: () async {},
          onVolumeChange: (_) async {},
        );

  @override
  Future<void> initialize() async {}
}

class _MockSourceProvider implements AudioSourceProvider {
  const _MockSourceProvider();

  @override
  String get sourceKey => 'youtube';

  @override
  Future<List<Track>> search(
    String query, {
    int limit = 20,
    CancelToken? cancelToken,
  }) async => const [];

  @override
  Future<ResolvedStream?> resolveStream(
    Track track, {
    required AudioQualityPreset quality,
    CancelToken? cancelToken,
  }) async {
    return ResolvedStream(
      uri: 'file:///tmp/${track.sourceId}.opus',
      source: 'youtube',
      format: 'opus',
      bitrateKbps: 160,
      isLocal: true,
    );
  }
}

void main() {
  const t1 = Track(
    id: 'yt:2e_1',
    title: 'After Hours',
    artist: 'The Weeknd',
    durationMs: 240000,
    source: 'youtube',
    sourceId: '2e_1',
  );
  const t2 = Track(
    id: 'yt:2e_2',
    title: 'Blinding Lights',
    artist: 'The Weeknd',
    durationMs: 200000,
    source: 'youtube',
    sourceId: '2e_2',
  );
  const t3 = Track(
    id: 'yt:2e_3',
    title: 'Get Lucky',
    artist: 'Daft Punk',
    durationMs: 248000,
    source: 'youtube',
    sourceId: '2e_3',
  );

  late AppDatabase db;
  late Directory tempRoot;
  late Directory docsRoot;
  late AudioTelemetry telemetry;
  late StreamResolver resolver;
  late _StubAudioPlayer stubPlayer;
  late MeloAudioHandler handler;

  setUp(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues(<String, Object>{});
    db = AppDatabase(NativeDatabase.memory());
    final dio = Dio();
    tempRoot = await Directory.systemTemp.createTemp('melo_2e_temp_');
    docsRoot = await Directory.systemTemp.createTemp('melo_2e_docs_');
    resolver = StreamResolver(
      downloadsDao: db.downloadsDao,
      tracksDao: db.tracksDao,
      settingsDao: db.settingsDao,
      providers: const [_MockSourceProvider()],
    );
    final lrclib = LrclibService(dio: dio, lyricsDao: db.lyricsDao);
    final cache = CacheManager(
      dio: dio,
      downloadsDao: db.downloadsDao,
      tracksDao: db.tracksDao,
      settingsDao: db.settingsDao,
      lrclibService: lrclib,
      resolveForDownload: (
        _, {
        qualityOverride,
        forceRefresh = false,
        excludedSources = const <String>{},
        cancelToken,
      }) async => null,
      tempDirProvider: () async => tempRoot,
      docsDirProvider: () async => docsRoot,
    );
    telemetry = AudioTelemetry(
      channel: const EventChannel('com.melo.mobile/step2e_test_telemetry'),
      hasRecordAudioPermission: () async => false,
    );
    stubPlayer = _StubAudioPlayer();
    handler = MeloAudioHandler(
      player: stubPlayer,
      streamResolver: resolver,
      cacheManager: cache,
      tracksDao: db.tracksDao,
      libraryDao: db.libraryDao,
      sponsorBlockService: SponsorBlockService(
        dio: dio,
        settingsDao: db.settingsDao,
      ),
      audioTelemetry: telemetry,
      audioSessionSetup: _NoOpAudioSession(),
    );
  });

  tearDown(() async {
    await handler.dispose();
    await telemetry.dispose();
    await db.close();
    if (await tempRoot.exists()) await tempRoot.delete(recursive: true);
    if (await docsRoot.exists()) await docsRoot.delete(recursive: true);
  });

  testWidgets('DesktopProgressBar renders tabular timestamps and seeks only on drag release', (
    tester,
  ) async {
    final seeks = <Duration>[];
    await tester.pumpWidget(
      MaterialApp(
        theme: OledTheme.darkTheme,
        home: Scaffold(
          body: Padding(
            padding: const EdgeInsets.all(24),
            child: DesktopProgressBar(
              key: const Key('test_desktop_progress'),
              position: const Duration(seconds: 14),
              duration: const Duration(seconds: 175),
              isPlaying: true,
              accentColor: const Color(0xFFE11D48),
              onSeek: seeks.add,
            ),
          ),
        ),
      ),
    );

    expect(find.text('0:14'), findsOneWidget);
    expect(find.text('-2:41'), findsOneWidget);

    final barFinder = find.byKey(const Key('test_desktop_progress'));
    final center = tester.getCenter(barFinder);
    final gesture = await tester.startGesture(center);
    await gesture.moveBy(const Offset(50, 0));
    await tester.pump();
    expect(seeks, isEmpty);
    await gesture.up();
    await tester.pump();
    expect(seeks.length, 1);
  });

  testWidgets('NowPlayingScreen switches Cover <-> Gramophone and persists selection in SettingsDao', (
    tester,
  ) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          audioHandlerProvider.overrideWithValue(handler),
          currentTrackProvider.overrideWith((ref) => Stream<Track?>.value(t1)),
          playbackStateProvider.overrideWith(
            (ref) => Stream<PlaybackState>.value(
              PlaybackState(
                playing: true,
                processingState: AudioProcessingState.ready,
              ),
            ),
          ),
          positionStreamProvider.overrideWith(
            (ref) => Stream<Duration>.value(const Duration(seconds: 30)),
          ),
          durationStreamProvider.overrideWith(
            (ref) => Stream<Duration?>.value(const Duration(milliseconds: 240000)),
          ),
          sponsorSkipStreamProvider.overrideWith((ref) => const Stream.empty()),
          playerNoticeStreamProvider.overrideWith((ref) => const Stream.empty()),
          downloadNoticeStreamProvider.overrideWith((ref) => const Stream.empty()),
          downloadsListProvider.overrideWith(
            (ref) => Stream<List<DownloadItem>>.value(const []),
          ),
          currentLyricsProvider.overrideWith(
            (ref) => Future<LyricsDocument?>.value(null),
          ),
          recommendationServiceProvider.overrideWithValue(
            RecommendationService(
              libraryDao: db.libraryDao,
              streamResolver: resolver,
              discoveryFetcher: (_, _) async => const [],
            ),
          ),
          artistAlbumServiceProvider.overrideWithValue(
            ArtistAlbumService(streamResolver: resolver),
          ),
        ],
        child: const MeloApp(),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 280));

    // Open Now Playing
    await tester.tap(find.byKey(const Key('mini_player_gesture')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));

    expect(find.byType(GramophoneTurntable), findsNothing);
    await tester.tap(find.byKey(const Key('artwork_mode_gramophone')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    expect(find.byType(GramophoneTurntable), findsOneWidget);

    await tester.runAsync(() async {
      final persisted = await db.settingsDao.getSetting(
        AppConstants.settingNowPlayingArtworkMode,
      );
      expect(persisted, 'gramophone');
    });

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 50));
  });

  testWidgets('3D Depth Lyrics scales active line, computes progressive distance blur, and seeks on tap', (
    tester,
  ) async {
    final activeStyle = computeLyricDepthStyle(index: 1, activeIndex: 1);
    final neighborStyle = computeLyricDepthStyle(index: 0, activeIndex: 1);
    final farStyle = computeLyricDepthStyle(index: 3, activeIndex: 1);
    expect(activeStyle.scale, 1.05);
    expect(activeStyle.blurSigma, 0.0);
    expect(neighborStyle.blurSigma, greaterThan(0.0));
    expect(farStyle.blurSigma, greaterThan(neighborStyle.blurSigma));

    // Confirm LRCLIB cache persistence in LyricsDao works offline
    await db.tracksDao.upsertTrack(t1);
    await db.lyricsDao.saveLyricsCache(
      trackId: t1.id,
      syncedLrc: '[00:05.00] Line one\n[00:12.00] Line two',
    );
    final lrclib = LrclibService(dio: Dio(), lyricsDao: db.lyricsDao);
    final cachedDoc = await lrclib.getLyrics(t1);
    expect(cachedDoc, isNotNull);
    expect(cachedDoc!.lines.length, 2);

    final seeks = <Duration>[];
    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          theme: OledTheme.darkTheme,
          home: Scaffold(
            body: DepthLyricsView(
              lyricsOverride: AsyncValue.data(cachedDoc),
              positionMsOverride: 6000,
              onSeek: seeks.add,
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    expect(find.text('Line one'), findsOneWidget);
    expect(find.text('Line two'), findsOneWidget);

    await tester.tap(find.text('Line two'));
    await tester.pump();
    expect(seeks, [const Duration(milliseconds: 12000)]);
  });

  test('CrescentSleepTimerIcon path builds reversed-C and SleepTimerController fades volume over final 5 seconds before pausing', () async {
    final path = buildReversedCrescentPath(const Size(24, 24));
    final bounds = path.getBounds();
    // Open mouth on left (>= 0.30w), thick belly extending right (> 0.70w)
    expect(bounds.left, greaterThan(6.0));
    expect(bounds.right, greaterThan(17.0));

    var pausedCount = 0;
    final volumeLog = <double>[];
    final controller = SleepTimerController(
      onPausePlayback: () async => pausedCount++,
      onSetVolume: (v) async => volumeLog.add(v),
      onReadVolume: () => 0.8,
      fadeOutSeconds: 5,
    );

    controller.startDuration(1); // 60 seconds
    expect(controller.state.isActive, isTrue);
    expect(controller.state.formattedCountdown, '1:00');
    expect(controller.state.fillFraction, 1.0);

    // Advance down to 6s -> still full volume, no fade yet
    for (var i = 0; i < 54; i++) {
      await controller.stepSecond();
    }
    expect(controller.state.remainingSeconds, 6);
    expect(controller.state.isFadingOut, isFalse);
    expect(volumeLog, isEmpty);

    // Step through final 5 seconds (5, 4, 3, 2, 1, 0)
    await controller.stepSecond(); // -> 5
    await controller.stepSecond(); // -> 4
    await controller.stepSecond(); // -> 3
    await controller.stepSecond(); // -> 2
    await controller.stepSecond(); // -> 1
    expect(controller.state.isFadingOut, isTrue);
    expect(volumeLog.length, 5);
    expect(volumeLog.first, closeTo(0.8, 0.001));
    expect(volumeLog.last, closeTo(0.8 * (1 / 5), 0.001));

    await controller.stepSecond(); // -> 0: fade to 0.0 -> pause -> restore 0.8 -> reset
    expect(pausedCount, 1);
    expect(controller.state.isActive, isFalse);
    expect(controller.state.fillFraction, 0.0);
    expect(volumeLog[volumeLog.length - 2], 0.0);
    expect(volumeLog.last, closeTo(0.8, 0.001));

    controller.dispose();
  });

  testWidgets('QueueSheet reorders upcoming tracks, swipes to remove, and triggers Autoplay continuation', (
    tester,
  ) async {
    await tester.runAsync(() async {
      handler.configureSleepAndAutoplayHooks(
        autoplayFetcher: (seed, excludeIds) async => [t3],
      );
      await handler.playQueue([t1, t2], initialIndex: 0);
      expect(handler.queueTracks.map((t) => t.id).toList(), [t1.id, t2.id]);

      // Trigger natural completion after last explicit track -> Autoplay appends t3 and advances!
      await handler.skipToQueueItem(1);
      stubPlayer.emitCompleted();
      await Future<void>.delayed(const Duration(milliseconds: 80));

      expect(handler.queueTracks.map((t) => t.id).toList(), [
        t1.id,
        t2.id,
        t3.id,
      ]);
      expect(handler.isAutoplayTrackAt(2), isTrue);

      // Verify reorderUpcomingQueue and removeFromQueueAt
      await handler.playQueue([t1, t2, t3], initialIndex: 0);
      await handler.reorderUpcomingQueue(0, 2);
      expect(handler.queueTracks.map((t) => t.id).toList(), [
        t1.id,
        t3.id,
        t2.id,
      ]);
      await handler.removeFromQueueAt(1);
      expect(handler.queueTracks.map((t) => t.id).toList(), [t1.id, t2.id]);
    });

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          audioHandlerProvider.overrideWithValue(handler),
        ],
        child: MaterialApp(
          theme: OledTheme.darkTheme,
          home: const Scaffold(body: QueueSheetView()),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Playing Next'), findsOneWidget);
    expect(find.byKey(const Key('queue_save_playlist_button')), findsOneWidget);
    expect(find.byKey(const Key('queue_clear_up_next_button')), findsOneWidget);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 50));
  });
}
