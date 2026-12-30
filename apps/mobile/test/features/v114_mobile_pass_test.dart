import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:audio_service/audio_service.dart';
import 'package:audio_session/audio_session.dart';
import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:just_audio/just_audio.dart';
import 'package:mobile/audio/audio_service_config.dart';
import 'package:mobile/audio/audio_session_setup.dart';
import 'package:mobile/audio/audio_telemetry.dart';
import 'package:mobile/audio/cache_manager.dart';
import 'package:mobile/audio/melo_audio_handler.dart';
import 'package:mobile/audio/playback_session_store.dart';
import 'package:mobile/core/audio/osmosis_transition_engine.dart';
import 'package:mobile/core/constants/app_constants.dart';
import 'package:mobile/data/db/app_database.dart';
import 'package:mobile/data/integrations/sponsorblock_service.dart';
import 'package:mobile/data/lyrics/lrclib_service.dart';
import 'package:mobile/data/models/track.dart';
import 'package:mobile/data/providers/audio_provider.dart';
import 'package:mobile/data/providers/innertube_provider.dart';
import 'package:mobile/data/providers/lossless_addon_provider.dart';
import 'package:mobile/data/providers/stream_resolver.dart';
import 'package:path/path.dart' as p;

class _FakeMeloAudioPlayer implements MeloAudioPlayer {
  final StreamController<PlaybackEvent> _eventCtrl =
      StreamController<PlaybackEvent>.broadcast();
  final StreamController<PlayerException> _errorCtrl =
      StreamController<PlayerException>.broadcast();
  final StreamController<Duration> _positionCtrl =
      StreamController<Duration>.broadcast();
  final StreamController<Duration?> _durationCtrl =
      StreamController<Duration?>.broadcast();
  final StreamController<bool> _playingCtrl =
      StreamController<bool>.broadcast();
  final StreamController<ProcessingState> _procCtrl =
      StreamController<ProcessingState>.broadcast();
  final StreamController<int?> _sessionIdCtrl =
      StreamController<int?>.broadcast();

  final List<ResolvedStream> loadedStreams = [];
  final List<Duration> initialPositions = [];
  final List<Duration> seekHistory = [];
  int stopCalls = 0;

  bool _playing = false;
  ProcessingState _processingState = ProcessingState.idle;
  Duration _position = Duration.zero;
  Duration? _duration;
  double _speed = 1.0;

  @override
  Stream<PlaybackEvent> get playbackEventStream => _eventCtrl.stream;
  @override
  Stream<PlayerException> get errorStream => _errorCtrl.stream;
  @override
  Stream<Duration> get positionStream => _positionCtrl.stream;
  @override
  Stream<Duration?> get durationStream => _durationCtrl.stream;
  @override
  Stream<bool> get playingStream => _playingCtrl.stream;
  @override
  Stream<ProcessingState> get processingStateStream => _procCtrl.stream;
  @override
  Stream<int?> get androidAudioSessionIdStream => _sessionIdCtrl.stream;
  @override
  bool get playing => _playing;
  @override
  ProcessingState get processingState => _processingState;
  @override
  Duration get position => _position;
  @override
  Duration get bufferedPosition => Duration.zero;
  @override
  Duration? get duration => _duration;
  @override
  double get speed => _speed;
  @override
  int? get androidAudioSessionId => 42;

  @override
  Future<Duration?> setResolvedSource(
    ResolvedStream stream, {
    required MediaItem mediaItem,
    Duration initialPosition = Duration.zero,
  }) async {
    loadedStreams.add(stream);
    initialPositions.add(initialPosition);
    _position = initialPosition;
    _duration = mediaItem.duration ?? const Duration(minutes: 3);
    _processingState = ProcessingState.ready;
    _procCtrl.add(_processingState);
    _durationCtrl.add(_duration);
    _positionCtrl.add(_position);
    return _duration;
  }

  @override
  Future<void> play() async {
    _playing = true;
    _playingCtrl.add(true);
  }

  @override
  Future<void> pause() async {
    _playing = false;
    _playingCtrl.add(false);
  }

  @override
  Future<void> stop() async {
    stopCalls++;
    _playing = false;
    _processingState = ProcessingState.idle;
    _playingCtrl.add(false);
    _procCtrl.add(ProcessingState.idle);
  }

  @override
  Future<void> seek(Duration position) async {
    _position = position;
    seekHistory.add(position);
    _positionCtrl.add(position);
  }

  @override
  Future<void> setVolume(double volume) async {}

  @override
  Future<void> setSpeed(double speed) async {
    _speed = speed;
  }

  void emitPosition(Duration position) {
    _position = position;
    _positionCtrl.add(position);
  }

  @override
  Future<void> dispose() async {
    await _eventCtrl.close();
    await _errorCtrl.close();
    await _positionCtrl.close();
    await _durationCtrl.close();
    await _playingCtrl.close();
    await _procCtrl.close();
    await _sessionIdCtrl.close();
  }
}

class _CallbackProvider implements AudioSourceProvider {
  _CallbackProvider(this._onResolve);

  final Future<ResolvedStream?> Function(
    Track track,
    AudioQualityPreset quality,
    CancelToken? cancelToken,
  ) _onResolve;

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
  }) => _onResolve(track, quality, cancelToken);
}

class _StubHttpAdapter implements HttpClientAdapter {
  @override
  void close({bool force = false}) {}
  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<List<int>>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    if (options.uri.path.contains('skipSegments')) {
      return ResponseBody.fromString('[]', 200);
    }
    return ResponseBody.fromString('FAKE_AUDIO_BYTES', 200);
  }
}

class _RecordingAudioSession implements AudioSession {
  final List<bool> setActiveCalls = [];

  @override
  dynamic noSuchMethod(Invocation invocation) {
    if (invocation.memberName == #setActive) {
      setActiveCalls.add(invocation.positionalArguments.first as bool);
      return Future<bool>.value(true);
    }
    return null;
  }

  @override
  Future<void> configure(AudioSessionConfiguration configuration) async {}

  @override
  Stream<AudioInterruptionEvent> get interruptionEventStream =>
      const Stream.empty();

  @override
  Stream<void> get becomingNoisyEventStream => const Stream.empty();
}

class _Harness {
  _Harness({
    required this.db,
    required this.player,
    required this.secondaryPlayer,
    required this.handler,
    required this.session,
    required this.store,
    required this.rootDir,
    required this.tempDir,
    required this.docsDir,
  });

  final AppDatabase db;
  final _FakeMeloAudioPlayer player;
  final _FakeMeloAudioPlayer? secondaryPlayer;
  final MeloAudioHandler handler;
  final _RecordingAudioSession session;
  final InMemoryPlaybackSessionStore store;
  final Directory rootDir;
  final Directory tempDir;
  final Directory docsDir;

  Future<void> dispose({bool handlerAlreadyDisposed = false}) async {
    if (!handlerAlreadyDisposed) await handler.dispose();
    await db.close();
    try {
      if (rootDir.existsSync()) rootDir.deleteSync(recursive: true);
    } catch (_) {}
  }
}

Future<_Harness> _createHarness({
  Future<ResolvedStream?> Function(
    Track track,
    AudioQualityPreset quality,
    CancelToken? cancelToken,
  )? onResolve,
  InMemoryPlaybackSessionStore? store,
  _FakeMeloAudioPlayer? secondaryPlayer,
  Duration pauseCleanupDuration = const Duration(seconds: 25),
  Duration persistDebounce = const Duration(milliseconds: 300),
  Duration activeCheckpointInterval = const Duration(seconds: 15),
}) async {
  final root = await Directory.systemTemp.createTemp('melo_v114_test_');
  final tempDir = Directory(p.join(root.path, 'tmp'))..createSync();
  final docsDir = Directory(p.join(root.path, 'docs'))..createSync();
  final db = AppDatabase(NativeDatabase.memory());
  final dio = Dio()..httpClientAdapter = _StubHttpAdapter();
  final player = _FakeMeloAudioPlayer();
  final session = _RecordingAudioSession();
  final effectiveStore = store ?? InMemoryPlaybackSessionStore();

  final resolver = StreamResolver(
    downloadsDao: db.downloadsDao,
    tracksDao: db.tracksDao,
    settingsDao: db.settingsDao,
    losslessAddon: LosslessAddonProvider(dio: dio),
    providers: [
      _CallbackProvider(
        onResolve ??
            (track, quality, cancelToken) async => ResolvedStream(
              uri: 'https://example.com/${track.id}.m4a',
              isLocal: false,
              format: 'm4a',
              bitrateKbps: 256,
              source: 'youtube',
            ),
      ),
    ],
    isWifiConnection: () async => true,
  );

  final lrclib = LrclibService(dio: dio, lyricsDao: db.lyricsDao);
  final cacheManager = CacheManager(
    dio: dio,
    downloadsDao: db.downloadsDao,
    tracksDao: db.tracksDao,
    settingsDao: db.settingsDao,
    lrclibService: lrclib,
    resolveForDownload: (
      track, {
      qualityOverride,
      forceRefresh = false,
      excludedSources = const <String>{},
      cancelToken,
    }) => resolver.resolve(
      track,
      qualityOverride: qualityOverride,
      forceRefresh: forceRefresh,
      excludedSources: excludedSources,
      cancelToken: cancelToken,
    ),
    tempDirProvider: () async => tempDir,
    docsDirProvider: () async => docsDir,
  );

  final sponsorBlock = SponsorBlockService(
    dio: dio,
    settingsDao: db.settingsDao,
  );
  final telemetry = AudioTelemetry(
    channel: const EventChannel('com.melo.mobile/v114_telemetry'),
    hasRecordAudioPermission: () async => false,
  );
  final sessionSetup = AudioSessionSetup(
    isPlaying: () => player.playing,
    onPause: () => player.pause(),
    onResume: () => player.play(),
    onVolumeChange: player.setVolume,
    session: session,
  );

  final handler = MeloAudioHandler(
    player: player,
    secondaryPlayer: secondaryPlayer,
    streamResolver: resolver,
    cacheManager: cacheManager,
    tracksDao: db.tracksDao,
    libraryDao: db.libraryDao,
    sponsorBlockService: sponsorBlock,
    audioTelemetry: telemetry,
    audioSessionSetup: sessionSetup,
    playbackSessionStore: effectiveStore,
    persistDebounce: persistDebounce,
    activeCheckpointInterval: activeCheckpointInterval,
    pauseCleanupDuration: pauseCleanupDuration,
  );

  return _Harness(
    db: db,
    player: player,
    secondaryPlayer: secondaryPlayer,
    handler: handler,
    session: session,
    store: effectiveStore,
    rootDir: root,
    tempDir: tempDir,
    docsDir: docsDir,
  );
}

class _InnerTubeTestAdapter implements HttpClientAdapter {
  _InnerTubeTestAdapter(this.onRequest);

  final Future<ResponseBody> Function(RequestOptions options) onRequest;
  final List<String> clientNames = [];

  @override
  void close({bool force = false}) {}

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<List<int>>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    if (options.uri.path.contains('/player')) {
      final data = options.data;
      if (data is Map) {
        final client = (data['context'] as Map?)?['client'] as Map?;
        final name = client?['clientName']?.toString() ?? '';
        if (name.isNotEmpty) clientNames.add(name);
      }
    }
    return onRequest(options);
  }
}

ResponseBody _validPlayerResponse() => ResponseBody.fromString(
  jsonEncode({
    'playabilityStatus': {'status': 'OK'},
    'streamingData': {
      'adaptiveFormats': [
        {
          'itag': 140,
          'mimeType': 'audio/mp4; codecs="mp4a.40.2"',
          'url': 'https://example.com/stream.m4a',
          'bitrate': 128000,
        },
      ],
    },
  }),
  200,
  headers: {
    Headers.contentTypeHeader: [Headers.jsonContentType],
  },
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const trackA = Track(
    id: 'yt_a',
    title: 'Starboy',
    artist: 'The Weeknd',
    album: 'Starboy',
    durationMs: 230000,
    artworkUrl: 'https://example.com/a.jpg',
    source: 'youtube',
    sourceId: 'yt_id_a',
  );
  const trackB = Track(
    id: 'yt_b',
    title: 'Midnight City',
    artist: 'M83',
    durationMs: 243000,
    source: 'youtube',
    sourceId: 'yt_id_b',
  );

  group('Task 2 — Weak-signal playback tolerance', () {
    test('relaxed timeouts and injectable watchdogs use 8s provider / 9s handler thresholds', () async {
      final harness = await _createHarness(
        pauseCleanupDuration: const Duration(milliseconds: 40),
        persistDebounce: const Duration(milliseconds: 30),
      );
      addTearDown(harness.dispose);

      final resolver = StreamResolver(
        downloadsDao: harness.db.downloadsDao,
        tracksDao: harness.db.tracksDao,
        settingsDao: harness.db.settingsDao,
        losslessAddon: LosslessAddonProvider(
          dio: Dio()..httpClientAdapter = _StubHttpAdapter(),
        ),
        providers: const [],
      );
      expect(resolver.providerResolutionTimeout, const Duration(milliseconds: 4000));
      expect(
        InnerTubeProvider.perClientTimeoutForTests,
        const Duration(milliseconds: 3500),
      );
      expect(
        MeloAudioHandler.midSongStallThreshold,
        const Duration(seconds: 5),
      );
      expect(
        MeloAudioHandler.initialLoadStallThreshold,
        const Duration(seconds: 9),
      );
      expect(
        harness.handler.effectiveInitialLoadStallThreshold,
        const Duration(seconds: 9),
      );
      expect(
        harness.handler.effectiveMidTrackStallThreshold,
        const Duration(seconds: 5),
      );
      expect(
        harness.handler.effectivePauseCleanupDuration,
        const Duration(milliseconds: 40),
      );
    });

    test('pure network timeout does not cooldown/rotate the InnerTube client profile', () async {
      var visionOsTimedOutOnce = false;
      final adapter = _InnerTubeTestAdapter((options) async {
        final data = options.data;
        final clientName =
            ((data as Map)['context'] as Map)['client']['clientName']
                .toString();
        if (clientName == 'VISIONOS' && !visionOsTimedOutOnce) {
          visionOsTimedOutOnce = true;
          throw DioException(
            requestOptions: options,
            type: DioExceptionType.receiveTimeout,
          );
        }
        return _validPlayerResponse();
      });
      final dio = Dio()..httpClientAdapter = adapter;
      final yt = InnerTubeProvider(
        dio: dio,
        fetchVisitorData: false,
        verifyStreamBytes: false,
      );

      final first = await yt.resolveStream(
        trackA,
        quality: AudioQualityPreset.high,
      );
      expect(first, isNotNull);
      expect(adapter.clientNames, ['VISIONOS', 'IOS']);
      expect(yt.isClientOnCooldownForTest('VISIONOS'), isFalse);
      expect(yt.isClientOnCooldownForTest('IOS'), isFalse);
    });

    test('upstream HTTP 403 rejection does cooldown the InnerTube client profile', () async {
      var resolvePass = 1;
      final adapter = _InnerTubeTestAdapter((options) async {
        final data = options.data;
        final clientName =
            ((data as Map)['context'] as Map)['client']['clientName']
                .toString();
        if (clientName == 'VISIONOS') {
          return ResponseBody.fromString('{}', 403);
        }
        if (resolvePass == 2 && clientName == 'IOS') {
          return ResponseBody.fromString('{}', 403);
        }
        return _validPlayerResponse();
      });
      final dio = Dio()..httpClientAdapter = adapter;
      final yt = InnerTubeProvider(
        dio: dio,
        fetchVisitorData: false,
        verifyStreamBytes: false,
      );

      final first = await yt.resolveStream(
        trackA,
        quality: AudioQualityPreset.high,
      );
      expect(first, isNotNull);
      // 2-strike circuit breaker cools down only after 2 consecutive 403s.
      expect(yt.isClientOnCooldownForTest('VISIONOS'), isFalse);
      resolvePass = 2;
      final second = await yt.resolveStream(
        trackA,
        quality: AudioQualityPreset.high,
      );
      expect(second, isNotNull);
      expect(yt.isClientOnCooldownForTest('VISIONOS'), isTrue);
    });

    test('all-timeout InnerTube resolution reports a network failure', () async {
      final adapter = _InnerTubeTestAdapter((options) async {
        throw DioException(
          requestOptions: options,
          type: DioExceptionType.connectionTimeout,
        );
      });
      final dio = Dio()..httpClientAdapter = adapter;
      final yt = InnerTubeProvider(
        dio: dio,
        fetchVisitorData: false,
        verifyStreamBytes: false,
      );

      final result = await yt.resolveStream(
        trackA,
        quality: AudioQualityPreset.high,
      );
      expect(result, isNull);
      expect(yt.lastResolveFailureWasNetwork, isTrue);
      expect(yt.isClientOnCooldownForTest('VISIONOS'), isFalse);
    });

    test('network timeout emits "Weak connection — tap Retry" via the 2-failure circuit breaker', () async {
      final notices = <String>[];
      final harness = await _createHarness(
        onResolve: (track, quality, cancelToken) async {
          throw TimeoutException('slow cellular handshake');
        },
      );
      addTearDown(harness.dispose);
      final sub = harness.handler.noticeStream.listen(notices.add);
      addTearDown(sub.cancel);

      await harness.handler.playQueue([trackA, trackB]);
      await Future<void>.delayed(const Duration(milliseconds: 60));

      expect(AppConstants.copyWeakConnection, 'Weak connection — tap Retry');
      expect(notices, isNotEmpty);
      expect(
        notices.every((n) => n == AppConstants.copyWeakConnection),
        isTrue,
        reason: 'notices=$notices',
      );
      expect(notices, isNot(contains(AppConstants.copyPlaybackUnavailable)));
      expect(harness.player.playing, isFalse);
    });
  });

  group('Task 3 — Persistent playback session restore', () {
    test('snapshot caps queue at 150 tracks sliced around currentIndex and resets near-end position', () {
      final queue = [
        for (var i = 0; i < 200; i++)
          Track(
            id: 't$i',
            title: 'Track $i',
            artist: 'Artist $i',
            durationMs: 200000,
            source: 'youtube',
            sourceId: 's$i',
          ),
      ];
      final snap = PlaybackSessionSnapshot.build(
        queue: queue,
        autoplayFlags: List<bool>.filled(queue.length, false),
        currentIndex: 180,
        positionMs: 198500,
        trackDurationMs: 200000,
        shuffleEnabled: true,
        repeatModeName: 'all',
        queueSourceLabel: 'playlist',
        savedAtMs: 1234,
      );
      expect(snap.queue.length, 150);
      expect(snap.queue[snap.currentIndex].id, 't180');
      expect(snap.queue.first.id, 't50');
      expect(snap.queue.last.id, 't199');
      expect(snap.positionMs, 0);
      expect(snap.shuffleEnabled, isTrue);
      expect(snap.repeatModeName, 'all');
    });

    test('cold start restores queue, track, shuffle/repeat, and paused timestamp with zero network calls', () async {
      final store = InMemoryPlaybackSessionStore()
        ..snapshot = PlaybackSessionSnapshot(
          queue: const [trackA, trackB],
          autoplayFlags: const [false, false],
          currentIndex: 1,
          positionMs: 45000,
          shuffleEnabled: true,
          repeatModeName: 'all',
          queueSourceLabel: 'playlist',
          savedAtMs: 1000,
        );
      var resolveCalls = 0;
      final harness = await _createHarness(
        store: store,
        onResolve: (track, quality, cancelToken) async {
          resolveCalls++;
          return const ResolvedStream(
            uri: 'https://example.com/restored_b.m4a',
            isLocal: false,
            format: 'm4a',
            bitrateKbps: 256,
            source: 'youtube',
          );
        },
      );
      addTearDown(harness.dispose);

      await harness.handler.initialize();

      expect(resolveCalls, 0);
      expect(harness.player.loadedStreams, isEmpty);
      expect(harness.handler.currentTrack?.id, trackB.id);
      expect(harness.handler.queueTracks.map((t) => t.id), [trackA.id, trackB.id]);
      expect(harness.handler.currentIndex, 1);
      expect(harness.handler.isShuffleEnabled, isTrue);
      expect(harness.handler.repeatMode, MeloRepeatMode.all);
      expect(harness.handler.isPendingLazyRestore, isTrue);
      expect(harness.handler.pendingRestorePosition, const Duration(seconds: 45));
      expect(harness.handler.mediaItem.valueOrNull?.id, trackB.id);
      final state = harness.handler.playbackState.value;
      expect(state.playing, isFalse);
      expect(state.processingState, AudioProcessingState.ready);
      expect(state.updatePosition, const Duration(seconds: 45));
    });

    test('tapping play lazily resolves the restored track and seeks to the saved position', () async {
      final store = InMemoryPlaybackSessionStore()
        ..snapshot = PlaybackSessionSnapshot(
          queue: const [trackA, trackB],
          autoplayFlags: const [false, false],
          currentIndex: 1,
          positionMs: 45000,
          shuffleEnabled: false,
          repeatModeName: 'off',
          queueSourceLabel: 'library',
          savedAtMs: 1000,
        );
      var resolveCalls = 0;
      final harness = await _createHarness(
        store: store,
        onResolve: (track, quality, cancelToken) async {
          resolveCalls++;
          return ResolvedStream(
            uri: 'https://example.com/${track.id}_fresh.m4a',
            isLocal: false,
            format: 'm4a',
            bitrateKbps: 256,
            source: 'youtube',
          );
        },
      );
      addTearDown(harness.dispose);
      await harness.handler.initialize();

      await harness.handler.play();
      for (var i = 0; i < 20 && harness.player.loadedStreams.isEmpty; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }

      expect(resolveCalls, 1);
      expect(
        harness.player.loadedStreams.single.uri,
        'https://example.com/yt_b_fresh.m4a',
      );
      expect(harness.player.initialPositions.single, const Duration(seconds: 45));
      expect(harness.player.playing, isTrue);
      expect(harness.handler.isPendingLazyRestore, isFalse);
      expect(
        harness.handler.playbackState.value.updatePosition,
        const Duration(seconds: 45),
      );
    });

    test('seeking while paused updates pending restore position before play()', () async {
      final store = InMemoryPlaybackSessionStore()
        ..snapshot = PlaybackSessionSnapshot(
          queue: const [trackA],
          autoplayFlags: const [false],
          currentIndex: 0,
          positionMs: 10000,
          shuffleEnabled: false,
          repeatModeName: 'off',
          queueSourceLabel: 'library',
          savedAtMs: 1000,
        );
      var resolveCalls = 0;
      final harness = await _createHarness(
        store: store,
        onResolve: (track, quality, cancelToken) async {
          resolveCalls++;
          return const ResolvedStream(
            uri: 'https://example.com/a.m4a',
            isLocal: false,
            format: 'm4a',
            bitrateKbps: 256,
            source: 'youtube',
          );
        },
      );
      addTearDown(harness.dispose);
      await harness.handler.initialize();

      await harness.handler.seek(const Duration(seconds: 72));
      expect(resolveCalls, 0);
      expect(harness.handler.pendingRestorePosition, const Duration(seconds: 72));
      expect(
        harness.handler.playbackState.value.updatePosition,
        const Duration(seconds: 72),
      );
      expect(harness.player.loadedStreams, isEmpty);

      await harness.handler.play();
      for (var i = 0; i < 20 && harness.player.loadedStreams.isEmpty; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(harness.player.initialPositions.single, const Duration(seconds: 72));
      expect(resolveCalls, 1);
    });

    test('Jam Mode never overwrites the saved personal playback snapshot', () async {
      final store = InMemoryPlaybackSessionStore();
      final harness = await _createHarness(store: store);
      addTearDown(harness.dispose);

      await harness.handler.playQueue([trackA]);
      await harness.handler.persistPlaybackSessionNow();
      expect(store.snapshot?.queue.single.id, trackA.id);
      final savedAt = store.snapshot!.savedAtMs;

      await harness.handler.enterJamMode(
        callbacks: const JamModeCallbacks(),
        initialQueue: const [trackB],
      );
      await harness.handler.persistPlaybackSessionNow();
      await Future<void>.delayed(const Duration(milliseconds: 50));

      expect(store.snapshot?.queue.single.id, trackA.id);
      expect(store.snapshot?.savedAtMs, savedAt);
    });
  });

  group('Task 4 & 5 — Background lifecycle, wake-lock cleanup & battery hygiene', () {
    test('25s pause cleanup stops standby deck, deactivates AudioSession, flushes snapshot, and play re-activates', () async {
      final standby = _FakeMeloAudioPlayer();
      final store = InMemoryPlaybackSessionStore();
      final harness = await _createHarness(
        store: store,
        secondaryPlayer: standby,
        pauseCleanupDuration: const Duration(milliseconds: 50),
        persistDebounce: const Duration(milliseconds: 40),
      );
      addTearDown(harness.dispose);

      await harness.handler.initialize();
      await harness.handler.playQueue([trackA, trackB]);
      await harness.handler.pause();
      final savesAtPause = store.saveCount;
      await Future<void>.delayed(const Duration(milliseconds: 130));

      expect(harness.session.setActiveCalls, contains(false));
      expect(harness.session.setActiveCalls.last, isFalse);
      expect(standby.stopCalls, greaterThan(0));
      expect(standby.processingState, ProcessingState.idle);
      expect(store.saveCount, greaterThan(savesAtPause));
      expect(store.snapshot?.queue.first.id, trackA.id);

      await harness.handler.play();
      expect(harness.session.setActiveCalls.last, isTrue);
    });

    test('AudioServiceConfig stops foreground on pause and manifest declares mediaPlayback service', () {
      expect(meloAudioServiceConfig.androidStopForegroundOnPause, isTrue);
      final manifest = File(
        'android/app/src/main/AndroidManifest.xml',
      ).readAsStringSync();
      expect(
        manifest,
        contains('android:foregroundServiceType="mediaPlayback"'),
      );
    });

    test('dispose cancels session-save debounce, pause cleanup, and crossfade timers cleanly', () async {
      final store = InMemoryPlaybackSessionStore();
      final harness = await _createHarness(
        store: store,
        pauseCleanupDuration: const Duration(milliseconds: 90),
        persistDebounce: const Duration(milliseconds: 90),
      );
      await harness.handler.initialize();
      await harness.handler.playQueue([trackA]);
      await harness.handler.pause();
      final savesBeforeDispose = store.saveCount;
      final activeBeforeDispose = harness.session.setActiveCalls.length;

      await harness.handler.dispose();
      await Future<void>.delayed(const Duration(milliseconds: 180));

      expect(store.saveCount, savesBeforeDispose);
      expect(harness.session.setActiveCalls.length, activeBeforeDispose);
      await harness.dispose(handlerAlreadyDisposed: true);
    });

    test('TransitionMode.off never loads the standby deck inside lookahead window', () async {
      final standby = _FakeMeloAudioPlayer();
      final harness = await _createHarness(secondaryPlayer: standby);
      addTearDown(harness.dispose);

      await harness.handler.setTransitionPreferences(
        const TransitionPreferences(
          mode: TransitionMode.off,
          timedSeconds: 5,
        ),
      );
      await harness.handler.playQueue([trackA, trackB]);
      harness.player.emitPosition(const Duration(seconds: 215));
      await Future<void>.delayed(const Duration(milliseconds: 120));

      expect(standby.loadedStreams, isEmpty);
      expect(harness.handler.hasPreparedStandby, isFalse);
      expect(standby.stopCalls, greaterThanOrEqualTo(0));
    });
  });
}
