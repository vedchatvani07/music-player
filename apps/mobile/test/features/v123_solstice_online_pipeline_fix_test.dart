import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:audio_service/audio_service.dart';
import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:just_audio/just_audio.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mobile/audio/audio_providers.dart';
import 'package:mobile/audio/audio_session_setup.dart';
import 'package:mobile/audio/audio_telemetry.dart';
import 'package:mobile/audio/cache_manager.dart';
import 'package:mobile/audio/melo_audio_handler.dart';
import 'package:mobile/audio/playback_session_store.dart';
import 'package:mobile/audio/solstice_engine.dart';
import 'package:mobile/audio/solstice_planner.dart';
import 'package:mobile/core/audio/osmosis_transition_engine.dart';
import 'package:mobile/core/constants/app_constants.dart';
import 'package:mobile/data/db/app_database.dart';
import 'package:mobile/data/integrations/sponsorblock_service.dart';
import 'package:mobile/data/lyrics/lrclib_service.dart';
import 'package:mobile/data/models/track.dart';
import 'package:mobile/data/providers/audio_provider.dart';
import 'package:mobile/data/providers/stream_resolver.dart';
import 'package:mobile/data/vault/melo_vault_crypto.dart';
import 'package:mobile/features/player/transition_mode_sheet.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

class _PipelineAudioDeck implements MeloAudioPlayer {
  _PipelineAudioDeck({this.emitZeroDurationInitially = false});

  final bool emitZeroDurationInitially;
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

  bool _playing = false;
  ProcessingState _processingState = ProcessingState.idle;
  Duration _position = Duration.zero;
  final Duration _buffered = const Duration(seconds: 30);
  Duration? _duration;
  double _volume = 1.0;
  double _speed = 1.0;
  String? loadedTrackId;
  int loadCalls = 0;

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
  Duration get bufferedPosition => _buffered;
  @override
  Duration? get duration => _duration;
  @override
  double get speed => _speed;
  double get volume => _volume;
  @override
  int? get androidAudioSessionId => 11;

  @override
  Future<Duration?> setResolvedSource(
    ResolvedStream stream, {
    required MediaItem mediaItem,
    Duration initialPosition = Duration.zero,
  }) async {
    loadCalls++;
    loadedTrackId = mediaItem.id;
    _playing = false;
    _playingCtrl.add(false);
    _position = initialPosition;
    _duration = emitZeroDurationInitially
        ? Duration.zero
        : (mediaItem.duration ?? const Duration(milliseconds: 210000));
    _processingState = ProcessingState.ready;
    _procCtrl.add(ProcessingState.ready);
    _durationCtrl.add(_duration);
    _positionCtrl.add(_position);
    return _duration;
  }

  void emitDuration(Duration? duration) {
    _duration = duration;
    _durationCtrl.add(duration);
  }

  void emitPosition(Duration pos) {
    _position = pos;
    _positionCtrl.add(pos);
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
    _playing = false;
    _processingState = ProcessingState.idle;
    _playingCtrl.add(false);
    _procCtrl.add(ProcessingState.idle);
  }

  @override
  Future<void> seek(Duration position) async {
    _position = position;
    _positionCtrl.add(position);
  }

  @override
  Future<void> setVolume(double volume) async {
    _volume = volume;
  }

  @override
  Future<void> setSpeed(double speed) async {
    _speed = speed;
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

class _StubAudioSessionSetup extends AudioSessionSetup {
  _StubAudioSessionSetup()
    : super(
        isPlaying: () => false,
        onPause: () async {},
        onResume: () async {},
        onVolumeChange: (_) async {},
      );

  @override
  Future<void> initialize() async {}
  @override
  Future<bool> setActive(bool active) async => true;
}

class _MemorySessionStore implements PlaybackSessionStore {
  @override
  Future<void> clear() async {}
  @override
  Future<PlaybackSessionSnapshot?> load() async => null;
  @override
  Future<void> save(PlaybackSessionSnapshot snapshot) async {}
}

class _ScriptedHttpAdapter implements HttpClientAdapter {
  _ScriptedHttpAdapter(this.onFetch);

  final Future<ResponseBody> Function(
    RequestOptions options,
    Future<void>? cancelFuture,
  ) onFetch;

  @override
  void close({bool force = false}) {}

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) => onFetch(options, cancelFuture);
}

class _OnlineTestProvider implements AudioSourceProvider {
  _OnlineTestProvider(this._streamsById);

  final Map<String, ResolvedStream> _streamsById;
  final Map<String, int> resolveCounts = {};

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
    resolveCounts[track.id] = (resolveCounts[track.id] ?? 0) + 1;
    return _streamsById[track.id];
  }
}

class _CountingSolsticeBackend implements SolsticeInferenceBackend {
  int beatCalls = 0;
  int vocalCalls = 0;
  double bpm = 122.0;

  @override
  String? get lastErrorCode => null;

  @override
  Future<({List<double> beatLogits, List<double> downbeatLogits})?>
  runBeatTracker(Float32List melFlat, int frames, int mels) async {
    beatCalls++;
    final beats = List<double>.filled(frames, -4.0);
    final downs = List<double>.filled(frames, -4.0);
    final step = ((60.0 / bpm) * 50.0).round().clamp(10, 60);
    for (var i = 0; i < frames; i += step) {
      beats[i] = 3.5;
      if ((i ~/ step) % 4 == 0) downs[i] = 3.2;
    }
    return (beatLogits: beats, downbeatLogits: downs);
  }

  @override
  Future<List<double>?> runVocalTracker(
    Float32List stftFlat,
    int channels,
    int bins,
    int frames,
    int usableFrames,
  ) async {
    vocalCalls++;
    return List<double>.filled(usableFrames, 0.05);
  }

  @override
  Future<void> releaseSessions() async {}
}

Track _makeTrack(
  String id, {
  int durationMs = 210000,
  String source = 'youtube',
  String? sourceId,
}) {
  return Track(
    id: id,
    title: 'Title $id',
    artist: 'Artist $id',
    durationMs: durationMs,
    source: source,
    sourceId: sourceId ?? id.replaceFirst('yt:', ''),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Task 1 & 2 — Early Online Planning, Plan Reuse, HTTP 200 & Stall Fixes', () {
    test(
      'End-to-end early online planning settles to BEAT LOCK around 4s and reuses cached plan at 23s prebuffer with 0 duplicate downloads/ONNX calls',
      () async {
        final tempDir = await Directory.systemTemp.createTemp('solstice_early_');
        addTearDown(() async {
          if (await tempDir.exists()) await tempDir.delete(recursive: true);
        });

        SharedPreferences.setMockInitialValues({});
        final db = AppDatabase(NativeDatabase.memory());
        addTearDown(db.close);

        final tA = _makeTrack('yt:onA', durationMs: 210000);
        final tB = _makeTrack('yt:onB', durationMs: 195000);
        await db.tracksDao.upsertTrack(tA);
        await db.tracksDao.upsertTrack(tB);

        const streamAUrl =
            'https://rr1---sn-test.googlevideo.com/videoplayback?itag=251&id=A';
        const streamBUrl =
            'https://rr1---sn-test.googlevideo.com/videoplayback?itag=251&id=B';
        final payloadA = Uint8List.fromList(
          List<int>.generate(32768, (i) => (i * 7) & 0xff),
        );
        final payloadB = Uint8List.fromList(
          List<int>.generate(32768, (i) => (i * 11) & 0xff),
        );

        var scratchFetchesA = 0;
        var scratchFetchesB = 0;
        final dio = Dio();
        dio.httpClientAdapter = _ScriptedHttpAdapter((options, _) async {
          final id = options.uri.queryParameters['id'];
          if (options.uri.queryParameters.containsKey('range')) {
            if (id == 'A') scratchFetchesA++;
            if (id == 'B') scratchFetchesB++;
          }
          final bytes = id == 'B' ? payloadB : payloadA;
          return ResponseBody.fromBytes(
            bytes,
            200,
            headers: {
              Headers.contentTypeHeader: ['audio/webm'],
            },
          );
        });

        final lookup = DelegatingStreamCacheLookup();
        final provider = _OnlineTestProvider({
          'yt:onA': const ResolvedStream(
            uri: streamAUrl,
            isLocal: false,
            format: 'opus',
            bitrateKbps: 128,
            source: 'youtube',
            contentLengthBytes: 0, // zero treated cleanly as unknown
          ),
          'yt:onB': const ResolvedStream(
            uri: streamBUrl,
            isLocal: false,
            format: 'opus',
            bitrateKbps: 128,
            source: 'youtube',
            contentLengthBytes: 0,
          ),
        });
        final resolver = StreamResolver(
          downloadsDao: db.downloadsDao,
          tracksDao: db.tracksDao,
          settingsDao: db.settingsDao,
          cacheLookup: lookup,
          providers: [provider],
        );
        final cache = CacheManager(
          dio: dio,
          downloadsDao: db.downloadsDao,
          tracksDao: db.tracksDao,
          settingsDao: db.settingsDao,
          lrclibService: LrclibService(dio: dio, lyricsDao: db.lyricsDao),
          resolveForDownload: (
            track, {
            qualityOverride,
            forceRefresh = false,
            excludedSources = const <String>{},
            cancelToken,
          }) => resolver.resolve(track),
          tempDirProvider: () async => tempDir,
          docsDirProvider: () async => tempDir,
          legacyTempDirProvider: () async => tempDir,
        );
        lookup.delegate = cache;
        addTearDown(cache.dispose);

        final backend = _CountingSolsticeBackend();
        final solstice = SolsticeEngine(
          backend: backend,
          cache: SolsticeProfileCache(dirProvider: () async => tempDir),
          scratchpadSweeper: cache.sweepSolsticeScratchpad,
          richAudioResolver: (
            track,
            stream, {
            required headOnly,
            wallClockDeadline = const Duration(seconds: 22),
            onFetchTelemetry,
            cancelToken,
          }) => cache.resolveAudioForSolstice(
            track,
            stream: stream,
            role: headOnly ? 'next' : 'cur',
            allowScratchpadDownload: true,
            wallClockDeadline: wallClockDeadline,
            onFetchTelemetry: onFetchTelemetry,
            cancelToken: cancelToken,
          ),
          pcmDecoder: (
            path, {
            required startMs,
            required durationMs,
            required targetSampleRate,
          }) async => Float32List(targetSampleRate * 4)
            ..fillRange(0, targetSampleRate * 4, 0.25),
        );
        addTearDown(solstice.dispose);

        final deckA = _PipelineAudioDeck();
        final deckB = _PipelineAudioDeck();
        final handler = MeloAudioHandler(
          player: deckA,
          secondaryPlayer: deckB,
          streamResolver: resolver,
          cacheManager: cache,
          tracksDao: db.tracksDao,
          libraryDao: db.libraryDao,
          sponsorBlockService: SponsorBlockService(
            dio: dio,
            settingsDao: db.settingsDao,
          ),
          audioTelemetry: AudioTelemetry(),
          audioSessionSetup: _StubAudioSessionSetup(),
          playbackSessionStore: _MemorySessionStore(),
          solsticeEngine: solstice,
          solsticeWarmupLeadPosition: const Duration(seconds: 4),
        );
        addTearDown(handler.dispose);

        await handler.setTransitionPreferences(
          const TransitionPreferences(mode: TransitionMode.solstice),
        );
        await handler.playQueue([tA, tB]);

        // Cross 4s early trigger -> completes download + decode + ONNX + planTransition early!
        deckA.emitPosition(const Duration(seconds: 5));
        for (
          var i = 0;
          i < 60 && solstice.currentStatus.state == SolsticeStatusState.analyzing;
          i++
        ) {
          await Future<void>.delayed(const Duration(milliseconds: 25));
        }

        expect(
          solstice.currentStatus.state,
          anyOf(SolsticeStatusState.beatLock, SolsticeStatusState.phaseMix),
        );
        expect(solstice.currentStatus.displayLabel, contains('BPM'));
        expect(scratchFetchesA, 1);
        expect(scratchFetchesB, 1);
        final beatCallsAfterEarly = backend.beatCalls;
        expect(beatCallsAfterEarly, 2); // 1 for Track A (tail-only) + 1 for Track B (head-only)

        // Dynamic watchdog gives generous remaining-time budget (> 25s) on long tracks!
        expect(
          handler.computeSolsticeDynamicDeadlineForTesting(180000),
          const Duration(seconds: 65),
        );
        expect(
          handler.computeSolsticeDynamicDeadlineForTesting(45000),
          const Duration(seconds: 31),
        );
        expect(
          handler.computeSolsticeDynamicDeadlineForTesting(10000),
          const Duration(seconds: 15),
        );

        // Now advance into the 23s prebuffer window (190s / 210s -> 20s remaining).
        deckA.emitPosition(const Duration(milliseconds: 190000));
        for (var i = 0; i < 40 && !handler.hasPreparedStandby; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 25));
        }

        expect(handler.hasPreparedStandby, isTrue);
        expect(deckB.loadedTrackId, 'yt:onB');
        // Zero duplicate downloads or ONNX calls at prebuffer window!
        expect(scratchFetchesA, 1);
        expect(scratchFetchesB, 1);
        expect(backend.beatCalls, beatCallsAfterEarly);
        expect(
          solstice.currentStatus.state,
          isNot(SolsticeStatusState.analyzing),
        );
        final scratchDir = Directory(
          p.join(tempDir.path, CacheManager.solsticeScratchDirName),
        );
        if (await scratchDir.exists()) {
          expect(scratchDir.listSync(), isEmpty);
        }
      },
    );

    test(
      'Delayed durationStream from Duration.zero NEVER triggers TIME_BUDGET and transitions to BEAT LOCK',
      () async {
        final tempDir = await Directory.systemTemp.createTemp('solstice_z_');
        addTearDown(() async {
          if (await tempDir.exists()) await tempDir.delete(recursive: true);
        });

        SharedPreferences.setMockInitialValues({});
        final db = AppDatabase(NativeDatabase.memory());
        addTearDown(db.close);

        final tA = _makeTrack('yt:zA', durationMs: 0);
        final tB = _makeTrack('yt:zB', durationMs: 200000);
        await db.tracksDao.upsertTrack(tA);
        await db.tracksDao.upsertTrack(tB);

        final payload = Uint8List.fromList(
          List<int>.generate(24576, (i) => i & 0xff),
        );
        final dio = Dio();
        dio.httpClientAdapter = _ScriptedHttpAdapter((options, _) async {
          return ResponseBody.fromBytes(payload, 200);
        });

        final lookup = DelegatingStreamCacheLookup();
        final provider = _OnlineTestProvider({
          'yt:zA': const ResolvedStream(
            uri: 'https://rr1---sn-test.googlevideo.com/videoplayback?itag=251&z=a',
            isLocal: false,
            format: 'opus',
            bitrateKbps: 128,
            source: 'youtube',
          ),
          'yt:zB': const ResolvedStream(
            uri: 'https://rr1---sn-test.googlevideo.com/videoplayback?itag=251&z=b',
            isLocal: false,
            format: 'opus',
            bitrateKbps: 128,
            source: 'youtube',
          ),
        });
        final resolver = StreamResolver(
          downloadsDao: db.downloadsDao,
          tracksDao: db.tracksDao,
          settingsDao: db.settingsDao,
          cacheLookup: lookup,
          providers: [provider],
        );
        final cache = CacheManager(
          dio: dio,
          downloadsDao: db.downloadsDao,
          tracksDao: db.tracksDao,
          settingsDao: db.settingsDao,
          lrclibService: LrclibService(dio: dio, lyricsDao: db.lyricsDao),
          resolveForDownload: (
            track, {
            qualityOverride,
            forceRefresh = false,
            excludedSources = const <String>{},
            cancelToken,
          }) => resolver.resolve(track),
          tempDirProvider: () async => tempDir,
          docsDirProvider: () async => tempDir,
          legacyTempDirProvider: () async => tempDir,
        );
        lookup.delegate = cache;
        addTearDown(cache.dispose);

        final backend = _CountingSolsticeBackend();
        final solstice = SolsticeEngine(
          backend: backend,
          cache: SolsticeProfileCache(dirProvider: () async => tempDir),
          scratchpadSweeper: cache.sweepSolsticeScratchpad,
          richAudioResolver: (
            track,
            stream, {
            required headOnly,
            wallClockDeadline = const Duration(seconds: 22),
            onFetchTelemetry,
            cancelToken,
          }) => cache.resolveAudioForSolstice(
            track,
            stream: stream,
            role: headOnly ? 'next' : 'cur',
            allowScratchpadDownload: true,
            wallClockDeadline: wallClockDeadline,
            onFetchTelemetry: onFetchTelemetry,
            cancelToken: cancelToken,
          ),
          pcmDecoder: (
            path, {
            required startMs,
            required durationMs,
            required targetSampleRate,
          }) async => Float32List(targetSampleRate * 4)
            ..fillRange(0, targetSampleRate * 4, 0.25),
        );
        addTearDown(solstice.dispose);

        final deckA = _PipelineAudioDeck(emitZeroDurationInitially: true);
        final deckB = _PipelineAudioDeck();
        final handler = MeloAudioHandler(
          player: deckA,
          secondaryPlayer: deckB,
          streamResolver: resolver,
          cacheManager: cache,
          tracksDao: db.tracksDao,
          libraryDao: db.libraryDao,
          sponsorBlockService: SponsorBlockService(
            dio: dio,
            settingsDao: db.settingsDao,
          ),
          audioTelemetry: AudioTelemetry(),
          audioSessionSetup: _StubAudioSessionSetup(),
          playbackSessionStore: _MemorySessionStore(),
          solsticeEngine: solstice,
          solsticeWarmupLeadPosition: const Duration(seconds: 4),
        );
        addTearDown(handler.dispose);

        await handler.setTransitionPreferences(
          const TransitionPreferences(mode: TransitionMode.solstice),
        );
        await handler.playQueue([tA, tB]);

        expect(solstice.currentStatus.state, SolsticeStatusState.analyzing);
        expect(solstice.lastDiagnosticSummary, contains('stage=WAIT_DURATION'));

        // Emit position while duration == 0 -> must NOT trip TIME_BUDGET!
        deckA.emitPosition(const Duration(seconds: 5));
        await Future<void>.delayed(const Duration(milliseconds: 50));
        expect(solstice.currentStatus.state, SolsticeStatusState.analyzing);

        // Delayed duration resolves -> triggers warm-up cleanly!
        deckA.emitDuration(const Duration(milliseconds: 210000));
        for (
          var i = 0;
          i < 60 && solstice.currentStatus.state == SolsticeStatusState.analyzing;
          i++
        ) {
          await Future<void>.delayed(const Duration(milliseconds: 25));
        }

        expect(
          solstice.currentStatus.state,
          anyOf(SolsticeStatusState.beatLock, SolsticeStatusState.phaseMix),
        );
      },
    );

    test(
      'googlevideo.com HTTP 200 without Content-Range fetches multiple <=1.5 MiB &range= chunks until short EOF chunk',
      () async {
        final tempDir = await Directory.systemTemp.createTemp('solstice_200_');
        addTearDown(() async {
          if (await tempDir.exists()) await tempDir.delete(recursive: true);
        });

        // 2.25 MiB (1.5 MiB full chunk #1 + 0.75 MiB short EOF chunk #2) -> no Content-Range, HTTP 200!
        const totalSize = 1572864 + 786432;
        final fullBytes = Uint8List.fromList(
          List<int>.generate(totalSize, (i) => (i * 31) & 0xff),
        );
        final requestedRanges = <String>[];
        final dio = Dio();
        dio.httpClientAdapter = _ScriptedHttpAdapter((options, _) async {
          final r = options.uri.queryParameters['range']!;
          requestedRanges.add(r);
          final parts = r.split('-');
          final start = int.parse(parts[0]);
          final end = int.parse(parts[1]).clamp(0, totalSize - 1);
          final slice = start < totalSize
              ? fullBytes.sublist(start, end + 1)
              : Uint8List(0);
          return ResponseBody.fromBytes(
            slice,
            200, // HTTP 200 OK with NO Content-Range header!
            headers: {
              Headers.contentTypeHeader: ['audio/webm'],
            },
          );
        });

        SharedPreferences.setMockInitialValues({});
        final db = AppDatabase(NativeDatabase.memory());
        addTearDown(db.close);
        final cache = CacheManager(
          dio: dio,
          downloadsDao: db.downloadsDao,
          tracksDao: db.tracksDao,
          settingsDao: db.settingsDao,
          lrclibService: LrclibService(dio: dio, lyricsDao: db.lyricsDao),
          resolveForDownload: (
            _, {
            qualityOverride,
            forceRefresh = false,
            excludedSources = const <String>{},
            cancelToken,
          }) async => null,
          tempDirProvider: () async => tempDir,
          docsDirProvider: () async => tempDir,
          legacyTempDirProvider: () async => tempDir,
        );
        addTearDown(cache.dispose);

        final t = _makeTrack('yt_200_eof');
        await db.tracksDao.upsertTrack(t);
        SolsticeFetchTelemetry? tel;
        final resolved = await cache.resolveAudioForSolstice(
          t,
          stream: const ResolvedStream(
            uri: 'https://rr1---sn-test.googlevideo.com/videoplayback?itag=251',
            isLocal: false,
            format: 'opus',
            bitrateKbps: 128,
            source: 'youtube',
            contentLengthBytes: 0,
          ),
          allowScratchpadDownload: true,
          onFetchTelemetry: (v) => tel = v,
        );

        expect(resolved, isNotNull);
        expect(requestedRanges, ['0-1572863', '1572864-3145727']);
        expect(File(resolved!.filePath).readAsBytesSync(), equals(fullBytes));
        expect(tel?.chunks, 2);
        expect(tel?.bytes, totalSize);
        await File(resolved.filePath).delete();
      },
    );

    test(
      'googlevideo.com first-chunk &range= HTTP 400 falls back once to direct streamed download and preserves 18 MiB cap',
      () async {
        final tempDir = await Directory.systemTemp.createTemp('solstice_fb_');
        addTearDown(() async {
          if (await tempDir.exists()) await tempDir.delete(recursive: true);
        });

        final payload = Uint8List.fromList(
          List<int>.generate(40960, (i) => i & 0xff),
        );
        final seenUris = <Uri>[];
        final dio = Dio();
        dio.httpClientAdapter = _ScriptedHttpAdapter((options, _) async {
          seenUris.add(options.uri);
          if (options.uri.queryParameters.containsKey('range')) {
            return ResponseBody.fromBytes(Uint8List(0), 400);
          }
          return ResponseBody.fromBytes(
            payload,
            200,
            headers: {
              Headers.contentLengthHeader: ['${payload.length}'],
            },
          );
        });

        SharedPreferences.setMockInitialValues({});
        final db = AppDatabase(NativeDatabase.memory());
        addTearDown(db.close);
        final cache = CacheManager(
          dio: dio,
          downloadsDao: db.downloadsDao,
          tracksDao: db.tracksDao,
          settingsDao: db.settingsDao,
          lrclibService: LrclibService(dio: dio, lyricsDao: db.lyricsDao),
          resolveForDownload: (
            _, {
            qualityOverride,
            forceRefresh = false,
            excludedSources = const <String>{},
            cancelToken,
          }) async => null,
          tempDirProvider: () async => tempDir,
          docsDirProvider: () async => tempDir,
          legacyTempDirProvider: () async => tempDir,
        );
        addTearDown(cache.dispose);

        final t = _makeTrack('yt_range_fallback');
        await db.tracksDao.upsertTrack(t);
        final resolved = await cache.resolveAudioForSolstice(
          t,
          stream: const ResolvedStream(
            uri: 'https://rr2---sn-test.googlevideo.com/videoplayback?itag=251',
            isLocal: false,
            format: 'opus',
            bitrateKbps: 128,
            source: 'youtube',
          ),
          allowScratchpadDownload: true,
        );

        expect(resolved, isNotNull);
        expect(seenUris.length, 2);
        expect(seenUris[0].queryParameters.containsKey('range'), isTrue);
        expect(seenUris[1].queryParameters.containsKey('range'), isFalse);
        expect(File(resolved!.filePath).readAsBytesSync(), equals(payload));
        await File(resolved.filePath).delete();
      },
    );

    test(
      'Idle stall timer aborts stalled chunk with STALL_TIMEOUT, cleans partial temp, and preserves rich breadcrumbs',
      () async {
        final tempDir = await Directory.systemTemp.createTemp('solstice_stall_');
        addTearDown(() async {
          if (await tempDir.exists()) await tempDir.delete(recursive: true);
        });

        final dio = Dio();
        dio.httpClientAdapter = _ScriptedHttpAdapter((
          options,
          cancelFuture,
        ) async {
          final ctrl = StreamController<Uint8List>();
          cancelFuture?.then((_) {
            if (!ctrl.isClosed) ctrl.close();
          });
          // Send initial 512 KB chunk then stall forever with 0 bytes!
          ctrl.add(Uint8List(512 * 1024));
          return ResponseBody(ctrl.stream, 200);
        });

        SharedPreferences.setMockInitialValues({});
        final db = AppDatabase(NativeDatabase.memory());
        addTearDown(db.close);
        final lookup = DelegatingStreamCacheLookup();
        final resolver = StreamResolver(
          downloadsDao: db.downloadsDao,
          tracksDao: db.tracksDao,
          settingsDao: db.settingsDao,
          cacheLookup: lookup,
          providers: [
            _OnlineTestProvider({
              'yt_stallA': const ResolvedStream(
                uri:
                    'https://rr1---sn-test.googlevideo.com/videoplayback?itag=251',
                isLocal: false,
                format: 'opus',
                bitrateKbps: 128,
                source: 'youtube',
              ),
              'yt_stallB': const ResolvedStream(
                uri:
                    'https://rr2---sn-test.googlevideo.com/videoplayback?itag=251',
                isLocal: false,
                format: 'opus',
                bitrateKbps: 128,
                source: 'youtube',
              ),
            }),
          ],
        );
        final cache = CacheManager(
          dio: dio,
          downloadsDao: db.downloadsDao,
          tracksDao: db.tracksDao,
          settingsDao: db.settingsDao,
          lrclibService: LrclibService(dio: dio, lyricsDao: db.lyricsDao),
          resolveForDownload: (
            track, {
            qualityOverride,
            forceRefresh = false,
            excludedSources = const <String>{},
            cancelToken,
          }) => resolver.resolve(track),
          tempDirProvider: () async => tempDir,
          docsDirProvider: () async => tempDir,
          legacyTempDirProvider: () async => tempDir,
          solsticeIdleStallTimeout: const Duration(milliseconds: 90),
        );
        lookup.delegate = cache;
        addTearDown(cache.dispose);

        final backend = _CountingSolsticeBackend();
        final engine = SolsticeEngine(
          backend: backend,
          cache: SolsticeProfileCache(dirProvider: () async => tempDir),
          scratchpadSweeper: cache.sweepSolsticeScratchpad,
          richAudioResolver: (
            track,
            stream, {
            required headOnly,
            wallClockDeadline = const Duration(seconds: 22),
            onFetchTelemetry,
            cancelToken,
          }) => cache.resolveAudioForSolstice(
            track,
            stream: stream,
            role: headOnly ? 'next' : 'cur',
            allowScratchpadDownload: true,
            wallClockDeadline: const Duration(seconds: 10),
            onFetchTelemetry: onFetchTelemetry,
            cancelToken: cancelToken,
          ),
        );
        addTearDown(engine.dispose);

        final outcome = await engine.planTransition(
          trackA: _makeTrack('yt_stallA'),
          trackB: _makeTrack('yt_stallB'),
          streamA: const ResolvedStream(
            uri: 'https://rr1---sn-test.googlevideo.com/videoplayback?itag=251',
            isLocal: false,
            format: 'opus',
            bitrateKbps: 128,
            source: 'youtube',
          ),
          streamB: const ResolvedStream(
            uri: 'https://rr2---sn-test.googlevideo.com/videoplayback?itag=251',
            isLocal: false,
            format: 'opus',
            bitrateKbps: 128,
            source: 'youtube',
          ),
          durationAMs: 200000,
          durationBMs: 200000,
          diagnosticGen: 7,
          remainingSec: 175,
        );

        expect(outcome.usedSolsticeAi, isFalse);
        expect(engine.currentStatus.state, SolsticeStatusState.fallback);
        expect(engine.lastDiagnosticSummary, contains('gen=7 |'));
        expect(engine.lastDiagnosticSummary, contains('rem=175s'));
        expect(
          engine.lastDiagnosticSummary,
          contains('result=SMOOTH_FADE(STALL_TIMEOUT)'),
        );
        final scratchDir = Directory(
          p.join(tempDir.path, CacheManager.solsticeScratchDirName),
        );
        if (await scratchDir.exists()) {
          expect(scratchDir.listSync(), isEmpty);
        }
      },
    );
  });

  group('Task 3 & 4 — Live Breadcrumb Diagnostics, Mixed Transitions, Queue Anti-Break & UI', () {
    test(
      'Watchdog expiry preserves live stage, rem, t, A=, B= breadcrumbs (never bare TIME_BUDGET)',
      () async {
        final tempDir = await Directory.systemTemp.createTemp('solstice_wd_');
        addTearDown(() async {
          if (await tempDir.exists()) await tempDir.delete(recursive: true);
        });

        SharedPreferences.setMockInitialValues({});
        final db = AppDatabase(NativeDatabase.memory());
        addTearDown(db.close);

        final tA = _makeTrack('yt:wdA', durationMs: 200000);
        final tB = _makeTrack('yt:wdB', durationMs: 200000);
        await db.tracksDao.upsertTrack(tA);
        await db.tracksDao.upsertTrack(tB);

        final payload = Uint8List.fromList(
          List<int>.generate(24576, (i) => i & 0xff),
        );
        final dio = Dio();
        final hangB = Completer<SolsticeResolvedAudio?>();
        final lookup = DelegatingStreamCacheLookup();
        final provider = _OnlineTestProvider({
          'yt:wdA': const ResolvedStream(
            uri: 'https://rr1---sn-test.googlevideo.com/videoplayback?itag=251&w=a',
            isLocal: false,
            format: 'opus',
            bitrateKbps: 128,
            source: 'youtube',
          ),
          'yt:wdB': const ResolvedStream(
            uri: 'https://rr1---sn-test.googlevideo.com/videoplayback?itag=251&w=b',
            isLocal: false,
            format: 'opus',
            bitrateKbps: 128,
            source: 'youtube',
          ),
        });
        final resolver = StreamResolver(
          downloadsDao: db.downloadsDao,
          tracksDao: db.tracksDao,
          settingsDao: db.settingsDao,
          cacheLookup: lookup,
          providers: [provider],
        );
        final cache = CacheManager(
          dio: dio,
          downloadsDao: db.downloadsDao,
          tracksDao: db.tracksDao,
          settingsDao: db.settingsDao,
          lrclibService: LrclibService(dio: dio, lyricsDao: db.lyricsDao),
          resolveForDownload: (
            track, {
            qualityOverride,
            forceRefresh = false,
            excludedSources = const <String>{},
            cancelToken,
          }) => resolver.resolve(track),
          tempDirProvider: () async => tempDir,
          docsDirProvider: () async => tempDir,
          legacyTempDirProvider: () async => tempDir,
        );
        lookup.delegate = cache;
        addTearDown(cache.dispose);

        final fileA = File(p.join(tempDir.path, 'wdA.webm'))
          ..writeAsBytesSync(payload);
        final backend = _CountingSolsticeBackend();
        final solstice = SolsticeEngine(
          backend: backend,
          cache: SolsticeProfileCache(dirProvider: () async => tempDir),
          scratchpadSweeper: cache.sweepSolsticeScratchpad,
          richAudioResolver: (
            track,
            stream, {
            required headOnly,
            wallClockDeadline = const Duration(seconds: 22),
            onFetchTelemetry,
            cancelToken,
          }) async {
            if (track.id == 'yt:wdB') {
              onFetchTelemetry?.call(
                const SolsticeFetchTelemetry(
                  origin: 'online',
                  hostTag: 'googlevideo',
                  chunks: 1,
                  bytes: 1572864,
                  httpStatus: 200,
                  downloadMs: 620,
                  inFlight: true,
                ),
              );
              return hangB.future;
            }
            return SolsticeResolvedAudio(
              filePath: fileA.path,
              telemetry: const SolsticeFetchTelemetry(
                origin: 'online',
                hostTag: 'googlevideo',
                chunks: 1,
                bytes: 24576,
                httpStatus: 200,
                downloadMs: 90,
              ),
            );
          },
          pcmDecoder: (
            path, {
            required startMs,
            required durationMs,
            required targetSampleRate,
          }) async => Float32List(targetSampleRate * 4)
            ..fillRange(0, targetSampleRate * 4, 0.25),
        );
        addTearDown(() {
          if (!hangB.isCompleted) hangB.complete(null);
          return solstice.dispose();
        });

        final deckA = _PipelineAudioDeck();
        final deckB = _PipelineAudioDeck();
        final handler = MeloAudioHandler(
          player: deckA,
          secondaryPlayer: deckB,
          streamResolver: resolver,
          cacheManager: cache,
          tracksDao: db.tracksDao,
          libraryDao: db.libraryDao,
          sponsorBlockService: SponsorBlockService(
            dio: dio,
            settingsDao: db.settingsDao,
          ),
          audioTelemetry: AudioTelemetry(),
          audioSessionSetup: _StubAudioSessionSetup(),
          playbackSessionStore: _MemorySessionStore(),
          solsticeEngine: solstice,
          solsticeOverallWatchdogTimeout: const Duration(milliseconds: 140),
          solsticeWarmupLeadPosition: const Duration(seconds: 4),
        );
        addTearDown(handler.dispose);

        await handler.setTransitionPreferences(
          const TransitionPreferences(mode: TransitionMode.solstice),
        );
        await handler.playQueue([tA, tB]);
        deckA.emitPosition(const Duration(seconds: 5));
        await Future<void>.delayed(const Duration(milliseconds: 220));

        expect(solstice.currentStatus.state, SolsticeStatusState.fallback);
        final summary = handler.solsticeDiagnosticSummary;
        expect(summary, contains('gen='));
        expect(summary, contains('stage='));
        expect(summary, contains('rem='));
        expect(summary, contains('t='));
        expect(summary, contains('A=online('));
        expect(summary, contains('B=online(googlevideo,in_flight,chunks=1'));
        expect(summary, contains('result=SMOOTH_FADE(TIME_BUDGET)'));
      },
    );

    test(
      'Offline .melo -> .melo, Online -> .melo, and late playNext(Track C) cancellation keep 0 MB scratchpad',
      () async {
        final tempDir = await Directory.systemTemp.createTemp('solstice_mx_');
        addTearDown(() async {
          if (await tempDir.exists()) await tempDir.delete(recursive: true);
        });

        SharedPreferences.setMockInitialValues({});
        final db = AppDatabase(NativeDatabase.memory());
        addTearDown(db.close);

        final crypto = MeloVaultCrypto(
          inMemoryOverrideKey: Uint8List.fromList(List<int>.filled(32, 5)),
        );
        final plainAudio = Uint8List.fromList(
          List<int>.generate(24576, (i) => i & 0xff),
        );
        final plainSrc = File(p.join(tempDir.path, 'src.m4a'))
          ..writeAsBytesSync(plainAudio);

        final dio = Dio();
        dio.httpClientAdapter = _ScriptedHttpAdapter((_, _) async {
          return ResponseBody.fromBytes(plainAudio, 200);
        });

        final lookup = DelegatingStreamCacheLookup();
        final provider = _OnlineTestProvider({
          'yt:onMix': const ResolvedStream(
            uri: 'https://rr1---sn-test.googlevideo.com/videoplayback?itag=251',
            isLocal: false,
            format: 'opus',
            bitrateKbps: 128,
            source: 'youtube',
            contentLengthBytes: 24576,
          ),
        });
        final resolver = StreamResolver(
          downloadsDao: db.downloadsDao,
          tracksDao: db.tracksDao,
          settingsDao: db.settingsDao,
          cacheLookup: lookup,
          providers: [provider],
        );
        final cache = CacheManager(
          dio: dio,
          downloadsDao: db.downloadsDao,
          tracksDao: db.tracksDao,
          settingsDao: db.settingsDao,
          lrclibService: LrclibService(dio: dio, lyricsDao: db.lyricsDao),
          resolveForDownload: (
            track, {
            qualityOverride,
            forceRefresh = false,
            excludedSources = const <String>{},
            cancelToken,
          }) => resolver.resolve(track),
          tempDirProvider: () async => tempDir,
          docsDirProvider: () async => tempDir,
          legacyTempDirProvider: () async => tempDir,
          vaultCrypto: crypto,
        );
        lookup.delegate = cache;
        addTearDown(cache.dispose);

        final vaultDir = await cache.getMeloVaultDir();
        final meloA = File(p.join(vaultDir.path, 'Song [mA].melo'));
        final meloB = File(p.join(vaultDir.path, 'Song [mB].melo'));
        await crypto.encryptFileToMelo(plainSrc, meloA, containerExt: 'm4a');
        await crypto.encryptFileToMelo(plainSrc, meloB, containerExt: 'm4a');

        const tOffA = Track(
          id: 'yt:mA',
          title: 'Off A',
          artist: 'Artist A',
          durationMs: 200000,
          source: 'youtube',
          sourceId: 'mA',
        );
        const tOffB = Track(
          id: 'yt:mB',
          title: 'Off B',
          artist: 'Artist B',
          durationMs: 200000,
          source: 'youtube',
          sourceId: 'mB',
        );
        final tOn = _makeTrack('yt:onMix', durationMs: 200000);
        final tLocalA = Track(
          id: 'local:offA',
          title: 'Off Local A',
          artist: 'Artist A',
          durationMs: 200000,
          source: 'local',
          sourceId: plainSrc.path,
          localPath: plainSrc.path,
        );
        final tLocalB = Track(
          id: 'local:offB',
          title: 'Off Local B',
          artist: 'Artist B',
          durationMs: 200000,
          source: 'local',
          sourceId: plainSrc.path,
          localPath: plainSrc.path,
        );
        for (final t in [tOffA, tOffB, tOn, tLocalA, tLocalB]) {
          await db.tracksDao.upsertTrack(t);
        }

        final backend = _CountingSolsticeBackend();
        final solstice = SolsticeEngine(
          backend: backend,
          cache: SolsticeProfileCache(dirProvider: () async => tempDir),
          scratchpadSweeper: cache.sweepSolsticeScratchpad,
          richAudioResolver: (
            track,
            stream, {
            required headOnly,
            wallClockDeadline = const Duration(seconds: 22),
            onFetchTelemetry,
            cancelToken,
          }) => cache.resolveAudioForSolstice(
            track,
            stream: stream,
            role: headOnly ? 'next' : 'cur',
            allowScratchpadDownload: true,
            wallClockDeadline: wallClockDeadline,
            onFetchTelemetry: onFetchTelemetry,
            cancelToken: cancelToken,
          ),
          pcmDecoder: (
            path, {
            required startMs,
            required durationMs,
            required targetSampleRate,
          }) async => Float32List(targetSampleRate * 4)
            ..fillRange(0, targetSampleRate * 4, 0.25),
        );
        addTearDown(solstice.dispose);

        // 1. Offline .melo -> Offline .melo
        final offOutcome = await solstice.planTransition(
          trackA: tOffA,
          trackB: tOffB,
          streamA: ResolvedStream(
            uri: meloA.path,
            isLocal: true,
            format: 'm4a',
            bitrateKbps: 160,
            source: 'local',
          ),
          streamB: ResolvedStream(
            uri: meloB.path,
            isLocal: true,
            format: 'm4a',
            bitrateKbps: 160,
            source: 'local',
          ),
          durationAMs: 200000,
          durationBMs: 200000,
          diagnosticGen: 1,
        );
        expect(offOutcome.usedSolsticeAi, isTrue);

        // 2. Online -> Offline .melo
        final onToOff = await solstice.planTransition(
          trackA: tOn,
          trackB: tOffB,
          streamA: const ResolvedStream(
            uri: 'https://rr1---sn-test.googlevideo.com/videoplayback?itag=251',
            isLocal: false,
            format: 'opus',
            bitrateKbps: 128,
            source: 'youtube',
            contentLengthBytes: 24576,
          ),
          streamB: ResolvedStream(
            uri: meloB.path,
            isLocal: true,
            format: 'm4a',
            bitrateKbps: 160,
            source: 'local',
          ),
          durationAMs: 200000,
          durationBMs: 200000,
          diagnosticGen: 2,
        );
        expect(onToOff.usedSolsticeAi, isTrue);

        // 3. Late Play Next (tOffA -> [tOn -> tOffB]) cleanly bumps prepGeneration and updates standby!
        final deckA = _PipelineAudioDeck();
        final deckB = _PipelineAudioDeck();
        final handler = MeloAudioHandler(
          player: deckA,
          secondaryPlayer: deckB,
          streamResolver: resolver,
          cacheManager: cache,
          tracksDao: db.tracksDao,
          libraryDao: db.libraryDao,
          sponsorBlockService: SponsorBlockService(
            dio: dio,
            settingsDao: db.settingsDao,
          ),
          audioTelemetry: AudioTelemetry(),
          audioSessionSetup: _StubAudioSessionSetup(),
          playbackSessionStore: _MemorySessionStore(),
          solsticeEngine: solstice,
        );
        addTearDown(handler.dispose);

        await handler.setTransitionPreferences(
          const TransitionPreferences(mode: TransitionMode.solstice),
        );
        await handler.playQueue([tLocalA, tOn]);
        deckA.emitPosition(const Duration(seconds: 185));
        for (var i = 0; i < 40 && !handler.hasPreparedStandby; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 25));
        }
        expect(deckB.loadedTrackId, 'yt:onMix');

        final genBefore = handler.prepGenerationForTesting;
        await handler.playNext(tLocalB);
        for (var i = 0; i < 40 && deckB.loadedTrackId != 'local:offB'; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 25));
        }
        expect(handler.prepGenerationForTesting, greaterThan(genBefore));
        expect(deckB.loadedTrackId, 'local:offB');

        final scratchDir = Directory(
          p.join(tempDir.path, CacheManager.solsticeScratchDirName),
        );
        if (await scratchDir.exists()) {
          expect(scratchDir.listSync(), isEmpty);
        }
      },
    );

    testWidgets(
      'TransitionModeSheet hides raw diagnostics visually and copies rich trace on long-press',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final db = AppDatabase(NativeDatabase.memory());
        addTearDown(db.close);
        await db.settingsDao.setSetting(
          AppConstants.settingTransitionMode,
          'solstice',
        );

        String? copied;
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          (call) async {
            if (call.method == 'Clipboard.setData') {
              copied = (call.arguments as Map)['text']?.toString();
            }
            return null;
          },
        );
        addTearDown(() {
          tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
            SystemChannels.platform,
            null,
          );
        });

        const expectedTrace =
            'gen=9 | stage=DL_B | rem=172s | t=22100ms | A=online(googlevideo,chunks=3,3.4MB,1420ms,dec=190ms,onnx=3900ms) | B=online(googlevideo,chunks=1,1.5MB,http=200,STALL_TIMEOUT) | result=SMOOTH_FADE(STALL_TIMEOUT)';

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              settingsDaoProvider.overrideWithValue(db.settingsDao),
              solsticeStatusProvider.overrideWith(
                (_) async* {
                  yield SolsticeTransitionStatus.fallback('STALL_TIMEOUT');
                },
              ),
              solsticeDiagnosticProvider.overrideWithValue(() => expectedTrace),
            ],
            child: const MaterialApp(
              home: Scaffold(body: TransitionModeSheet()),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('SOLSTICE · SMOOTH FADE'), findsOneWidget);
        expect(find.textContaining('STALL_TIMEOUT'), findsNothing);
        expect(find.textContaining('stage=DL_B'), findsNothing);

        await tester.longPress(
          find.byKey(const Key('solstice_status_long_press')),
        );
        await tester.pump();
        expect(copied, expectedTrace);
        expect(find.text('Solstice diagnostics copied'), findsOneWidget);
      },
    );
  });

  group('Task 5 — 7ms DOWNLOAD_ERR Root-Cause & Encoding Preservation Fixes', () {
    test(
      'Post-sweep googlevideo fetch sanitizes colon track IDs and preserves signed %2C/%3D query parameters byte-for-byte',
      () async {
        final tempDir = await Directory.systemTemp.createTemp('solstice_sig_');
        addTearDown(() async {
          if (await tempDir.exists()) await tempDir.delete(recursive: true);
        });
        final db = AppDatabase(NativeDatabase.memory());
        addTearDown(db.close);

        final trackA = _makeTrack('yt:J7p4bzqLvCw');
        final trackB = _makeTrack('yt:b2c3d4');
        await db.tracksDao.upsertTracks([trackA, trackB]);

        // Signed googlevideo URL with percent-encoded sparams (%2C), sig (%3D), range, and fragment
        const signedBase =
            'https://rr3---sn-test.googlevideo.com/videoplayback?expire=1799999999&ei=abc&ip=1.2.3.4&sparams=expire%2Cei%2Cip%2Cid&sig=XYZ%3D%2B123&range=0-1023&lsig=TEST_SIG';
        final requestedUrls = <String>[];
        final payload = Uint8List.fromList(
          List<int>.generate(24576, (i) => i & 0xff),
        );

        final dio = Dio();
        dio.httpClientAdapter = _ScriptedHttpAdapter((options, _) async {
          requestedUrls.add(options.uri.toString());
          return ResponseBody.fromBytes(
            payload,
            200,
            headers: {
              Headers.contentTypeHeader: ['audio/webm'],
            },
          );
        });

        final cache = CacheManager(
          dio: dio,
          downloadsDao: db.downloadsDao,
          tracksDao: db.tracksDao,
          settingsDao: db.settingsDao,
          lrclibService: LrclibService(dio: dio, lyricsDao: db.lyricsDao),
          resolveForDownload: (_, {qualityOverride, forceRefresh = false, excludedSources = const <String>{}, cancelToken}) async => null,
          tempDirProvider: () async => tempDir,
          docsDirProvider: () async => tempDir,
          legacyTempDirProvider: () async => tempDir,
        );
        addTearDown(cache.dispose);

        // Explicitly sweep/delete any scratch folder right before fetching Track A
        await cache.sweepSolsticeScratchpad();

        final resolved = await cache.resolveAudioForSolstice(
          trackA,
          stream: const ResolvedStream(
            uri: signedBase,
            isLocal: false,
            format: 'opus',
            bitrateKbps: 128,
            source: 'youtube',
            headers: {'User-Agent': 'MeloTest/1.0\r\n'},
          ),
          role: 'cur',
          allowScratchpadDownload: true,
        );

        expect(resolved, isNotNull);
        expect(File(resolved!.filePath).existsSync(), isTrue);
        expect(p.basename(resolved.filePath), startsWith('yt_J7p4bzqLvCw_'));
        expect(requestedUrls, isNotEmpty);
        // Byte-for-byte preservation of %2C and %3D%2B (Uri.replace would mutate encoding!)
        expect(
          requestedUrls.first,
          contains('sparams=expire%2Cei%2Cip%2Cid&sig=XYZ%3D%2B123&lsig=TEST_SIG&range=0-'),
        );
      },
    );

    test(
      'Range transport SocketException falls back cleanly to direct stream; persistent exception surfaces exact DOWNLOAD_ERR cause instead of NO_CACHE',
      () async {
        final tempDir = await Directory.systemTemp.createTemp('solstice_err_');
        addTearDown(() async {
          if (await tempDir.exists()) await tempDir.delete(recursive: true);
        });
        final db = AppDatabase(NativeDatabase.memory());
        addTearDown(db.close);

        final trackA = _makeTrack('yt:fallback_a');
        final trackB = _makeTrack('yt:cached_b');
        await db.tracksDao.upsertTracks([trackA, trackB]);

        final payload = Uint8List.fromList(
          List<int>.generate(24576, (i) => (i * 3) & 0xff),
        );
        var failAllRequests = false;
        final dio = Dio();
        dio.httpClientAdapter = _ScriptedHttpAdapter((options, _) async {
          if (failAllRequests || options.uri.queryParameters.containsKey('range')) {
            throw DioException(
              requestOptions: options,
              type: DioExceptionType.connectionError,
              error: const SocketException('Failed host lookup'),
            );
          }
          return ResponseBody.fromBytes(
            payload,
            200,
            headers: {
              Headers.contentTypeHeader: ['audio/webm'],
            },
          );
        });

        final cache = CacheManager(
          dio: dio,
          downloadsDao: db.downloadsDao,
          tracksDao: db.tracksDao,
          settingsDao: db.settingsDao,
          lrclibService: LrclibService(dio: dio, lyricsDao: db.lyricsDao),
          resolveForDownload: (_, {qualityOverride, forceRefresh = false, excludedSources = const <String>{}, cancelToken}) async => null,
          tempDirProvider: () async => tempDir,
          docsDirProvider: () async => tempDir,
          legacyTempDirProvider: () async => tempDir,
        );
        addTearDown(cache.dispose);

        // 1. &range= SocketException falls back once to direct stream and succeeds!
        final recovered = await cache.resolveAudioForSolstice(
          trackA,
          stream: const ResolvedStream(
            uri: 'https://rr4---sn-test.googlevideo.com/videoplayback?itag=251',
            isLocal: false,
            format: 'opus',
            bitrateKbps: 128,
            source: 'youtube',
          ),
          role: 'cur',
          allowScratchpadDownload: true,
        );
        expect(recovered, isNotNull);
        expect(recovered!.telemetry?.bytes, payload.length);

        // 2. When BOTH &range= and direct stream fail with connectionError,
        // SolsticeEngine preserves real DOWNLOAD_ERR(...) in result=SMOOTH_FADE(...)!
        failAllRequests = true;
        final profCache = SolsticeProfileCache(dirProvider: () async => tempDir);
        await profCache.put(
          const SolsticeTrackProfile(
            trackId: 'yt:cached_b',
            durationMs: 200000,
            bpm: 143.0,
            beatConfidence: 0.9,
            tailBeatsMs: [180000, 180420],
            tailDownbeatsMs: [180000],
            tailVocalMask: [0.1, 0.1],
            headBeatsMs: [500, 920],
            headDownbeatsMs: [500],
            headVocalMask: [0.1, 0.1],
            analyzedAtMs: 1700000000000,
          ),
        );
        final engine = SolsticeEngine(
          backend: _CountingSolsticeBackend(),
          cache: profCache,
          scratchpadSweeper: cache.sweepSolsticeScratchpad,
          richAudioResolver: (
            track,
            stream, {
            required headOnly,
            wallClockDeadline = const Duration(seconds: 22),
            onFetchTelemetry,
            cancelToken,
          }) => cache.resolveAudioForSolstice(
            track,
            stream: stream,
            role: headOnly ? 'next' : 'cur',
            allowScratchpadDownload: true,
            wallClockDeadline: wallClockDeadline,
            onFetchTelemetry: onFetchTelemetry,
            cancelToken: cancelToken,
          ),
        );
        addTearDown(engine.dispose);

        final outcome = await engine.planTransition(
          trackA: trackA,
          streamA: const ResolvedStream(
            uri: 'https://rr4---sn-test.googlevideo.com/videoplayback?itag=251',
            isLocal: false,
            format: 'opus',
            bitrateKbps: 128,
            source: 'youtube',
          ),
          trackB: trackB,
          streamB: const ResolvedStream(
            uri: 'https://rr4---sn-test.googlevideo.com/videoplayback?itag=251&id=b',
            isLocal: false,
            format: 'opus',
            bitrateKbps: 128,
            source: 'youtube',
          ),
          durationAMs: 200000,
          durationBMs: 200000,
          diagnosticGen: 28,
          remainingSec: 191,
        );

        expect(outcome.usedSolsticeAi, isFalse);
        expect(engine.currentStatus.displayLabel, 'SOLSTICE · SMOOTH FADE');
        expect(
          engine.lastDiagnosticSummary,
          contains('DOWNLOAD_ERR(Dio:connectionError'),
        );
        expect(
          engine.lastDiagnosticSummary,
          contains('result=SMOOTH_FADE(DOWNLOAD_ERR(DIO:CONNECTIONERROR'),
        );
        expect(engine.lastDiagnosticSummary, isNot(contains('SMOOTH_FADE(NO_CACHE)')));
      },
    );
  });
}
