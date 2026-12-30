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
import 'package:mobile/data/db/app_database.dart';
import 'package:mobile/data/integrations/sponsorblock_service.dart';
import 'package:mobile/data/lyrics/lrclib_service.dart';
import 'package:mobile/data/models/download_item.dart';
import 'package:mobile/data/models/lyric_models.dart';
import 'package:mobile/data/models/track.dart';
import 'package:mobile/data/providers/stream_resolver.dart';
import 'package:mobile/data/services/artist_album_service.dart';
import 'package:mobile/data/services/fresh_finds_service.dart';
import 'package:mobile/data/services/new_release_radar_service.dart';
import 'package:mobile/data/services/recommendation_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _EmptyDioAdapter implements HttpClientAdapter {
  @override
  void close({bool force = false}) {}

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    return ResponseBody.fromString(
      '{}',
      200,
      headers: {
        Headers.contentTypeHeader: ['application/json'],
      },
    );
  }
}

class _StubAudioPlayer implements MeloAudioPlayer {
  final _events = StreamController<PlaybackEvent>.broadcast();
  final _errors = StreamController<PlayerException>.broadcast();
  final _positions = StreamController<Duration>.broadcast();
  final _durations = StreamController<Duration?>.broadcast();
  final _playing = StreamController<bool>.broadcast();
  final _proc = StreamController<ProcessingState>.broadcast();
  final _sessions = StreamController<int?>.broadcast();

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
  bool get playing => false;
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
  Future<void> play() async {}
  @override
  Future<void> pause() async {}
  @override
  Future<void> stop() async {}
  @override
  Future<void> seek(Duration position) async {}
  @override
  Future<void> setVolume(double volume) async {}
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

class _SpyAudioHandler extends MeloAudioHandler {
  _SpyAudioHandler({
    required super.player,
    required super.streamResolver,
    required super.cacheManager,
    required super.tracksDao,
    required super.libraryDao,
    required super.sponsorBlockService,
    required super.audioTelemetry,
    required super.audioSessionSetup,
  });

  int skipNextCount = 0;
  int skipPrevCount = 0;
  int playCount = 0;
  int pauseCount = 0;
  final List<Duration> seekCalls = [];

  @override
  Future<void> skipToNext() async {
    skipNextCount++;
  }

  @override
  Future<void> skipToPrevious() async {
    skipPrevCount++;
  }

  @override
  Future<void> play() async {
    playCount++;
  }

  @override
  Future<void> pause() async {
    pauseCount++;
  }

  @override
  Future<void> seek(Duration position) async {
    seekCalls.add(position);
  }
}

void main() {
  const activeTrack = Track(
    id: 'yt:shell_1',
    title: 'Starboy',
    artist: 'The Weeknd',
    durationMs: 230000,
    source: 'youtube',
    sourceId: 'shell_1',
  );

  late AppDatabase db;
  late Directory tempRoot;
  late Directory docsRoot;
  late AudioTelemetry telemetry;
  late StreamResolver resolver;
  late CacheManager cache;
  late _SpyAudioHandler handler;

  setUp(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues(<String, Object>{});
    db = AppDatabase(NativeDatabase.memory());
    final dio = Dio();
    tempRoot = await Directory.systemTemp.createTemp('melo_shell_temp_');
    docsRoot = await Directory.systemTemp.createTemp('melo_shell_docs_');
    resolver = StreamResolver(
      downloadsDao: db.downloadsDao,
      tracksDao: db.tracksDao,
      settingsDao: db.settingsDao,
      providers: const [],
    );
    final lrclib = LrclibService(dio: dio, lyricsDao: db.lyricsDao);
    cache = CacheManager(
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
      channel: const EventChannel('com.melo.mobile/shell_test_telemetry'),
      hasRecordAudioPermission: () async => false,
    );
    handler = _SpyAudioHandler(
      player: _StubAudioPlayer(),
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

  Widget buildApp({
    required Track? track,
    PlaybackState? playbackState,
  }) {
    return ProviderScope(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        audioHandlerProvider.overrideWithValue(handler),
        currentTrackProvider.overrideWith((ref) => Stream<Track?>.value(track)),
        playbackStateProvider.overrideWith(
          (ref) => Stream<PlaybackState>.value(
            playbackState ??
                PlaybackState(
                  playing: true,
                  processingState: AudioProcessingState.ready,
                ),
          ),
        ),
        positionStreamProvider.overrideWith(
          (ref) => Stream<Duration>.value(const Duration(seconds: 40)),
        ),
        durationStreamProvider.overrideWith(
          (ref) => Stream<Duration?>.value(const Duration(milliseconds: 230000)),
        ),
        sponsorSkipStreamProvider.overrideWith((ref) => const Stream.empty()),
        playerNoticeStreamProvider.overrideWith((ref) => const Stream.empty()),
        downloadNoticeStreamProvider.overrideWith(
          (ref) => const Stream.empty(),
        ),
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
        streamResolverProvider.overrideWithValue(resolver),
        cacheManagerProvider.overrideWithValue(cache),
        artistAlbumServiceProvider.overrideWithValue(
          ArtistAlbumService(
            dio: Dio()..httpClientAdapter = _EmptyDioAdapter(),
            streamResolver: resolver,
          ),
        ),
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
        usernameProvider.overrideWith((ref) async => ''),
      ],
      child: const MeloApp(),
    );
  }

  testWidgets('3-tab GlassNavBar switches Home, Search, Library and preserves Search state', (
    tester,
  ) async {
    await tester.pumpWidget(buildApp(track: null));
    await tester.pumpAndSettle();

    // Starts on Home
    expect(find.text('Quick Picks'), findsOneWidget);

    // Switch to Search tab via GlassNavBar
    await tester.tap(find.text('Search').last);
    await tester.pumpAndSettle();
    expect(
      find.text('Songs, artists, albums, or playlist link'),
      findsOneWidget,
    );

    // Type query into Search field
    await tester.enterText(find.byType(TextField), 'Blinding Lights');
    await tester.pump();
    expect(find.text('Blinding Lights'), findsOneWidget);

    // Switch to Library tab and back to Search
    await tester.tap(find.text('Library').last);
    await tester.pumpAndSettle();
    expect(find.text('Liked Songs'), findsOneWidget);
    await tester.tap(find.textContaining('Downloads (').first);
    await tester.pumpAndSettle();
    expect(find.text('No downloaded songs yet'), findsOneWidget);

    await tester.tap(find.text('Search').last);
    await tester.pumpAndSettle();

    // Preserved query text in indexed stack
    expect(find.text('Blinding Lights'), findsOneWidget);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 50));
  });

  testWidgets('MiniPlayer appears for active track, renders Desktop progress bar, plays/pauses, and dispatches swipe next/previous', (
    tester,
  ) async {
    await tester.pumpWidget(
      buildApp(
        track: activeTrack,
        playbackState: PlaybackState(
          playing: true,
          processingState: AudioProcessingState.ready,
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 280));

    expect(
      find.byKey(const Key('mini_player_progress_bar')),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: find.byKey(const Key('mini_player_gesture')),
        matching: find.text('Starboy'),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: find.byKey(const Key('mini_player_gesture')),
        matching: find.text('The Weeknd'),
      ),
      findsOneWidget,
    );

    // Play/Pause button
    await tester.tap(find.byKey(const Key('mini_player_play_pause')));
    await tester.pump();
    expect(handler.pauseCount, 1);

    // Swipe left -> skipToNext
    await tester.fling(
      find.byKey(const Key('mini_player_gesture')),
      const Offset(-300, 0),
      1000,
    );
    await tester.pump(const Duration(milliseconds: 300));
    expect(handler.skipNextCount, 1);

    // Swipe right -> skipToPrevious
    await tester.fling(
      find.byKey(const Key('mini_player_gesture')),
      const Offset(300, 0),
      1000,
    );
    await tester.pump(const Duration(milliseconds: 300));
    expect(handler.skipPrevCount, 1);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 50));
  });

  testWidgets('Now Playing DesktopProgressBar does NOT call seek during drag and calls seek once on drag end', (
    tester,
  ) async {
    await tester.pumpWidget(buildApp(track: activeTrack));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 280));

    // Tap MiniPlayer to open Fullscreen Now Playing Screen
    await tester.tap(find.byKey(const Key('mini_player_gesture')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));

    final scrubberFinder = find.byKey(const Key('now_playing_progress_bar'));
    expect(scrubberFinder, findsOneWidget);

    final center = tester.getCenter(scrubberFinder);
    final gesture = await tester.startGesture(center);
    await gesture.moveBy(const Offset(45, 0));
    await tester.pump();
    await gesture.moveBy(const Offset(45, 0));
    await tester.pump();

    // Crucial Opus crash fix: ZERO seek calls during continuous drag!
    expect(handler.seekCalls, isEmpty);

    // Releasing finger fires seek() exactly once
    await gesture.up();
    await tester.pump(const Duration(milliseconds: 250));
    expect(handler.seekCalls.length, 1);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 50));
  });

  testWidgets('MiniPlayer Heart toggle likes/unlikes active track and updates Liked Songs', (
    tester,
  ) async {
    await tester.pumpWidget(buildApp(track: activeTrack));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 280));

    final heartFinder = find.byKey(const Key('mini_player_heart_button'));
    expect(heartFinder, findsOneWidget);
    expect(await db.libraryDao.isFavorite(activeTrack.id), isFalse);

    await tester.tap(heartFinder);
    await tester.pump();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    await tester.pump();
    expect(await db.libraryDao.isFavorite(activeTrack.id), isTrue);

    await tester.tap(heartFinder);
    await tester.pump();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    await tester.pump();
    expect(await db.libraryDao.isFavorite(activeTrack.id), isFalse);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 50));
  });
}
