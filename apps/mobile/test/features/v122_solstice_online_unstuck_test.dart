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
import 'package:mobile/core/audio/osmosis_transition_engine.dart';
import 'package:mobile/core/constants/app_constants.dart';
import 'package:mobile/data/db/app_database.dart';
import 'package:mobile/data/integrations/sponsorblock_service.dart';
import 'package:mobile/data/lyrics/lrclib_service.dart';
import 'package:mobile/data/models/track.dart';
import 'package:mobile/data/providers/audio_provider.dart';
import 'package:mobile/data/providers/ipv4_network_memory.dart';
import 'package:mobile/data/providers/stream_resolver.dart';
import 'package:mobile/data/vault/melo_vault_crypto.dart';
import 'package:mobile/features/player/transition_mode_sheet.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

class _TestAudioDeck implements MeloAudioPlayer {
  _TestAudioDeck({this.emitZeroDurationInitially = false});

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
  int playCalls = 0;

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
  int? get androidAudioSessionId => 9;

  @override
  Future<Duration?> setResolvedSource(
    ResolvedStream stream, {
    required MediaItem mediaItem,
    Duration initialPosition = Duration.zero,
  }) async {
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
    playCalls++;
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

class _CountingProvider implements AudioSourceProvider {
  _CountingProvider({required this.resolver});

  final Future<ResolvedStream?> Function(Track track) resolver;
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
    return resolver(track);
  }
}

class _MutexTrackingSolsticeBackend implements SolsticeInferenceBackend {
  _MutexTrackingSolsticeBackend({
    this.beatDelay = Duration.zero,
    this.throwOnBeat = false,
  });

  final Duration beatDelay;
  final bool throwOnBeat;
  int beatCalls = 0;
  int vocalCalls = 0;
  int currentInFlight = 0;
  int maxConcurrentBeatCalls = 0;
  final List<int> beatFrames = [];

  @override
  String? get lastErrorCode => throwOnBeat ? 'ONNX_ERR' : null;

  @override
  Future<({List<double> beatLogits, List<double> downbeatLogits})?>
  runBeatTracker(Float32List melFlat, int frames, int mels) async {
    currentInFlight++;
    if (currentInFlight > maxConcurrentBeatCalls) {
      maxConcurrentBeatCalls = currentInFlight;
    }
    try {
      if (beatDelay > Duration.zero) {
        await Future<void>.delayed(beatDelay);
      }
      if (throwOnBeat) {
        throw StateError('Simulated ONNX beat failure');
      }
      beatCalls++;
      beatFrames.add(frames);
      final beats = List<double>.filled(frames, -4.0);
      final downs = List<double>.filled(frames, -4.0);
      for (var i = 0; i < frames; i += 25) {
        beats[i] = 3.5;
        if ((i ~/ 25) % 4 == 0) downs[i] = 3.0;
      }
      return (beatLogits: beats, downbeatLogits: downs);
    } finally {
      currentInFlight--;
    }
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

Track _track(
  String id, {
  int durationMs = 210000,
  String source = 'youtube',
  String? localPath,
}) {
  return Track(
    id: id,
    title: 'Song $id',
    artist: 'Artist $id',
    durationMs: durationMs,
    source: source,
    sourceId: id,
    localPath: localPath,
  );
}

Future<({AppDatabase db, CacheManager cache, StreamResolver resolver})>
_makeCacheHarness({
  required Directory tempDir,
  required Dio dio,
  required Future<ResolvedStream?> Function(Track track) resolveCallback,
  Ipv4NetworkMemory? ipv4Memory,
  MeloVaultCrypto? vaultCrypto,
}) async {
  SharedPreferences.setMockInitialValues({});
  final db = AppDatabase(NativeDatabase.memory());
  final lookup = DelegatingStreamCacheLookup();
  final provider = _CountingProvider(resolver: resolveCallback);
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
    }) => resolver.resolve(
      track,
      qualityOverride: qualityOverride,
      forceRefresh: forceRefresh,
      excludedSources: excludedSources,
      cancelToken: cancelToken,
    ),
    tempDirProvider: () async => tempDir,
    docsDirProvider: () async => tempDir,
    legacyTempDirProvider: () async => tempDir,
    ipv4Memory: ipv4Memory,
    vaultCrypto: vaultCrypto,
  );
  lookup.delegate = cache;
  return (db: db, cache: cache, resolver: resolver);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Task 1 — Fast Online Scratchpad Downloader & Guards', () {
    test(
      'googlevideo.com uses sequential <=1.5 MiB &range= requests, strips old range=, forwards headers, writes .webm for opus, and emits telemetry',
      () async {
        final tempDir = await Directory.systemTemp.createTemp('solstice_gv_');
        addTearDown(() async {
          if (await tempDir.exists()) await tempDir.delete(recursive: true);
        });

        // 2.0 MiB mock audio -> must be fetched in 2 sequential &range= chunks (1.5 MiB + 0.5 MiB).
        const totalSize = 2 * 1024 * 1024;
        final fullBytes = Uint8List.fromList(
          List<int>.generate(totalSize, (i) => (i * 13) & 0xff),
        );
        final recordedUris = <Uri>[];
        final recordedUserAgents = <String?>[];
        final dio = Dio();
        dio.httpClientAdapter = _ScriptedHttpAdapter((options, _) async {
          recordedUris.add(options.uri);
          recordedUserAgents.add(options.headers['User-Agent']?.toString());
          expect(options.headers.containsKey('Range'), isFalse);
          final range = options.uri.queryParameters['range']!;
          final parts = range.split('-');
          final start = int.parse(parts[0]);
          final end = int.parse(parts[1]).clamp(0, totalSize - 1);
          final slice = fullBytes.sublist(start, end + 1);
          return ResponseBody.fromBytes(
            slice,
            200,
            headers: {
              Headers.contentTypeHeader: ['audio/webm'],
            },
          );
        });

        final harness = await _makeCacheHarness(
          tempDir: tempDir,
          dio: dio,
          resolveCallback: (_) async => null,
        );
        addTearDown(() async {
          await harness.cache.dispose();
          await harness.db.close();
        });

        final t = _track('yt_chunk');
        await harness.db.tracksDao.upsertTrack(t);

        SolsticeFetchTelemetry? capturedTelemetry;
        const stream = ResolvedStream(
          uri:
              'https://rr1---sn-test.googlevideo.com/videoplayback?itag=251&range=0-100',
          isLocal: false,
          format: 'opus',
          bitrateKbps: 128,
          source: 'youtube',
          contentLengthBytes: totalSize,
          headers: {'User-Agent': 'MELO-Desktop-UA/1.0'},
        );

        final resolved = await harness.cache.resolveAudioForSolstice(
          t,
          stream: stream,
          role: 'cur',
          allowScratchpadDownload: true,
          onFetchTelemetry: (tel) => capturedTelemetry = tel,
        );

        expect(resolved, isNotNull);
        expect(resolved!.deleteAfterDecode, isTrue);
        expect(resolved.filePath.endsWith('.webm'), isTrue);
        expect(await File(resolved.filePath).length(), totalSize);
        expect(recordedUris.length, 2);
        expect(recordedUris[0].queryParameters['range'], '0-1572863');
        expect(
          recordedUris[1].queryParameters['range'],
          '1572864-${totalSize - 1}',
        );
        expect(recordedUserAgents, everyElement('MELO-Desktop-UA/1.0'));
        expect(capturedTelemetry?.origin, 'online');
        expect(capturedTelemetry?.chunks, 2);
        expect(capturedTelemetry?.bytes, totalSize);
      },
    );

    test(
      'Content-Range > 18 MiB aborts cleanly without leaving partial scratchpad files',
      () async {
        final tempDir = await Directory.systemTemp.createTemp('solstice_cap_');
        addTearDown(() async {
          if (await tempDir.exists()) await tempDir.delete(recursive: true);
        });

        final dio = Dio();
        dio.httpClientAdapter = _ScriptedHttpAdapter((options, _) async {
          return ResponseBody.fromBytes(
            Uint8List(1024),
            200,
            headers: {
              'content-range': ['bytes 0-1023/${25 * 1024 * 1024}'],
            },
          );
        });

        final harness = await _makeCacheHarness(
          tempDir: tempDir,
          dio: dio,
          resolveCallback: (_) async => null,
        );
        addTearDown(() async {
          await harness.cache.dispose();
          await harness.db.close();
        });

        final t = _track('yt_oversize');
        await harness.db.tracksDao.upsertTrack(t);
        SolsticeFetchTelemetry? tel;
        final resolved = await harness.cache.resolveAudioForSolstice(
          t,
          stream: const ResolvedStream(
            uri: 'https://rr2---sn-test.googlevideo.com/videoplayback?itag=251',
            isLocal: false,
            format: 'opus',
            bitrateKbps: 128,
            source: 'youtube',
          ),
          allowScratchpadDownload: true,
          onFetchTelemetry: (v) => tel = v,
        );

        expect(resolved, isNull);
        expect(tel?.failureReason, 'TOO_LARGE');
        final scratchDir = Directory(
          p.join(tempDir.path, CacheManager.solsticeScratchDirName),
        );
        if (await scratchDir.exists()) {
          expect(scratchDir.listSync(), isEmpty);
        }
      },
    );

    test(
      'Persistent HTTP 403/410 refreshes stream URL once, remembers IPv4, and returns null cleanly',
      () async {
        final tempDir = await Directory.systemTemp.createTemp('solstice_403_');
        addTearDown(() async {
          if (await tempDir.exists()) await tempDir.delete(recursive: true);
        });

        var httpCalls = 0;
        var refreshCalls = 0;
        final dio = Dio();
        dio.httpClientAdapter = _ScriptedHttpAdapter((options, _) async {
          httpCalls++;
          return ResponseBody.fromBytes(Uint8List(0), 403);
        });

        final ipv4 = Ipv4NetworkMemory(
          networkSignatureResolver: () async => 'wifi:solstice_test',
        );
        final harness = await _makeCacheHarness(
          tempDir: tempDir,
          dio: dio,
          ipv4Memory: ipv4,
          resolveCallback: (t) async {
            refreshCalls++;
            return const ResolvedStream(
              uri:
                  'https://rr3---sn-test.googlevideo.com/videoplayback?itag=140&fresh=1',
              isLocal: false,
              format: 'm4a',
              bitrateKbps: 128,
              source: 'youtube',
            );
          },
        );
        addTearDown(() async {
          await harness.cache.dispose();
          await harness.db.close();
        });

        final t = _track('yt_403');
        await harness.db.tracksDao.upsertTrack(t);
        SolsticeFetchTelemetry? tel;
        final resolved = await harness.cache.resolveAudioForSolstice(
          t,
          stream: const ResolvedStream(
            uri: 'https://rr3---sn-test.googlevideo.com/videoplayback?itag=140',
            isLocal: false,
            format: 'm4a',
            bitrateKbps: 128,
            source: 'youtube',
          ),
          allowScratchpadDownload: true,
          onFetchTelemetry: (v) => tel = v,
        );

        expect(resolved, isNull);
        expect(refreshCalls, 1);
        expect(httpCalls, 2);
        expect(tel?.httpStatus, 403);
        expect(await ipv4.shouldPreferIpv4(), isTrue);
      },
    );

    test(
      'Non-YouTube stream enforces 18 MiB byte cap mid-stream even when Content-Length is missing',
      () async {
        final tempDir = await Directory.systemTemp.createTemp('solstice_js_');
        addTearDown(() async {
          if (await tempDir.exists()) await tempDir.delete(recursive: true);
        });

        final dio = Dio();
        dio.httpClientAdapter = _ScriptedHttpAdapter((options, _) async {
          final bigChunk = Uint8List(5 * 1024 * 1024);
          return ResponseBody(
            Stream<Uint8List>.fromIterable([
              bigChunk,
              bigChunk,
              bigChunk,
              bigChunk, // 20 MiB total -> crosses 18 MiB cap!
            ]),
            200,
          );
        });

        final harness = await _makeCacheHarness(
          tempDir: tempDir,
          dio: dio,
          resolveCallback: (_) async => null,
        );
        addTearDown(() async {
          await harness.cache.dispose();
          await harness.db.close();
        });

        final t = _track('js_big', source: 'jiosaavn');
        await harness.db.tracksDao.upsertTrack(t);
        SolsticeFetchTelemetry? tel;
        final resolved = await harness.cache.resolveAudioForSolstice(
          t,
          stream: const ResolvedStream(
            uri: 'https://aac.saavncdn.com/test/track.mp4',
            isLocal: false,
            format: 'm4a',
            bitrateKbps: 320,
            source: 'jiosaavn',
          ),
          allowScratchpadDownload: true,
          onFetchTelemetry: (v) => tel = v,
        );

        expect(resolved, isNull);
        expect(tel?.failureReason, 'TOO_LARGE');
        final scratchDir = Directory(
          p.join(tempDir.path, CacheManager.solsticeScratchDirName),
        );
        if (await scratchDir.exists()) {
          expect(scratchDir.listSync(), isEmpty);
        }
      },
    );

    test(
      'Wall-clock deadline cancels trickling download mid-stream, cleans partial file, and planTransition settles cleanly to SMOOTH FADE',
      () async {
        final tempDir = await Directory.systemTemp.createTemp('solstice_ddl_');
        addTearDown(() async {
          if (await tempDir.exists()) await tempDir.delete(recursive: true);
        });

        final dio = Dio();
        dio.httpClientAdapter = _ScriptedHttpAdapter((
          options,
          cancelFuture,
        ) async {
          late StreamController<Uint8List> ctrl;
          ctrl = StreamController<Uint8List>();
          cancelFuture?.then((_) {
            if (!ctrl.isClosed) ctrl.close();
          });
          Timer(const Duration(milliseconds: 20), () {
            if (!ctrl.isClosed) ctrl.add(Uint8List(4096));
          });
          return ResponseBody(ctrl.stream, 200);
        });

        final harness = await _makeCacheHarness(
          tempDir: tempDir,
          dio: dio,
          resolveCallback: (_) async => null,
        );
        addTearDown(() async {
          await harness.cache.dispose();
          await harness.db.close();
        });

        final backend = _MutexTrackingSolsticeBackend();
        final solstice = SolsticeEngine(
          backend: backend,
          cache: SolsticeProfileCache(dirProvider: () async => tempDir),
          scratchpadSweeper: harness.cache.sweepSolsticeScratchpad,
          richAudioResolver: (
            track,
            stream, {
            required headOnly,
            wallClockDeadline = const Duration(seconds: 12),
            onFetchTelemetry,
            cancelToken,
          }) => harness.cache.resolveAudioForSolstice(
            track,
            stream: stream,
            role: headOnly ? 'next' : 'cur',
            allowScratchpadDownload: true,
            wallClockDeadline: const Duration(milliseconds: 140),
            onFetchTelemetry: onFetchTelemetry,
            cancelToken: cancelToken,
          ),
        );
        addTearDown(solstice.dispose);

        final tA = _track('yt_slow_a');
        final tB = _track('yt_slow_b');
        final outcome = await solstice.planTransition(
          trackA: tA,
          trackB: tB,
          streamA: const ResolvedStream(
            uri: 'https://rr4---sn-test.googlevideo.com/videoplayback?itag=251',
            isLocal: false,
            format: 'opus',
            bitrateKbps: 128,
            source: 'youtube',
            contentLengthBytes: 2 * 1024 * 1024,
          ),
          streamB: const ResolvedStream(
            uri: 'https://rr4---sn-test.googlevideo.com/videoplayback?itag=251',
            isLocal: false,
            format: 'opus',
            bitrateKbps: 128,
            source: 'youtube',
            contentLengthBytes: 2 * 1024 * 1024,
          ),
          durationAMs: 210000,
          durationBMs: 210000,
          wallClockDeadline: const Duration(milliseconds: 140),
          diagnosticGen: 1,
        );

        expect(outcome.usedSolsticeAi, isFalse);
        expect(solstice.currentStatus.state, SolsticeStatusState.fallback);
        expect(solstice.currentStatus.displayLabel, 'SOLSTICE · SMOOTH FADE');
        expect(solstice.lastDiagnosticSummary, contains('result=SMOOTH_FADE'));

        final scratchDir = Directory(
          p.join(tempDir.path, CacheManager.solsticeScratchDirName),
        );
        if (await scratchDir.exists()) {
          expect(scratchDir.listSync(), isEmpty);
        }
      },
    );
  });

  group('Task 2 — Mutex, Tail Merge & Early DurationStream Reuse', () {
    test(
      'Serialized ONNX mutex guarantees <= 1 concurrent beat/vocal session in flight',
      () async {
        final tempDir = await Directory.systemTemp.createTemp('solstice_mtx_');
        addTearDown(() async {
          if (await tempDir.exists()) await tempDir.delete(recursive: true);
        });

        final fileA = File(p.join(tempDir.path, 'a.m4a'))
          ..writeAsBytesSync(Uint8List(1024));
        final fileB = File(p.join(tempDir.path, 'b.m4a'))
          ..writeAsBytesSync(Uint8List(1024));
        final fileC = File(p.join(tempDir.path, 'c.m4a'))
          ..writeAsBytesSync(Uint8List(1024));

        final backend = _MutexTrackingSolsticeBackend(
          beatDelay: const Duration(milliseconds: 25),
        );
        final engine = SolsticeEngine(
          backend: backend,
          cache: SolsticeProfileCache(dirProvider: () async => tempDir),
          pcmDecoder: (
            path, {
            required startMs,
            required durationMs,
            required targetSampleRate,
          }) async => Float32List(targetSampleRate * 4)
            ..fillRange(0, targetSampleRate * 4, 0.25),
        );
        addTearDown(engine.dispose);

        await Future.wait([
          engine.getOrAnalyzeTrack(
            track: _track('mtx_a', localPath: fileA.path),
            stream: ResolvedStream(
              uri: fileA.path,
              isLocal: true,
              format: 'm4a',
              bitrateKbps: 160,
              source: 'local',
            ),
            allowHeadOnlyFallback: true,
          ),
          engine.getOrAnalyzeTrack(
            track: _track('mtx_b', localPath: fileB.path),
            stream: ResolvedStream(
              uri: fileB.path,
              isLocal: true,
              format: 'm4a',
              bitrateKbps: 160,
              source: 'local',
            ),
            allowHeadOnlyFallback: true,
          ),
          engine.getOrAnalyzeTrack(
            track: _track('mtx_c', localPath: fileC.path),
            stream: ResolvedStream(
              uri: fileC.path,
              isLocal: true,
              format: 'm4a',
              bitrateKbps: 160,
              source: 'local',
            ),
            allowHeadOnlyFallback: true,
          ),
        ]);

        expect(backend.beatCalls, 6);
        expect(backend.maxConcurrentBeatCalls, 1);
      },
    );

    test(
      'Promoted headOnly track computes tail-only analysis instead of re-decoding head',
      () async {
        final tempDir = await Directory.systemTemp.createTemp('solstice_tail_');
        addTearDown(() async {
          if (await tempDir.exists()) await tempDir.delete(recursive: true);
        });

        final fileB = File(p.join(tempDir.path, 'b.m4a'))
          ..writeAsBytesSync(Uint8List(1024));
        final fileC = File(p.join(tempDir.path, 'c.m4a'))
          ..writeAsBytesSync(Uint8List(1024));
        final decodedStartMs = <int>[];

        final backend = _MutexTrackingSolsticeBackend();
        final engine = SolsticeEngine(
          backend: backend,
          cache: SolsticeProfileCache(dirProvider: () async => tempDir),
          richAudioResolver: (
            track,
            stream, {
            required headOnly,
            wallClockDeadline = const Duration(seconds: 12),
            onFetchTelemetry,
            cancelToken,
          }) async => SolsticeResolvedAudio(
            filePath: track.id == 'tB' ? fileB.path : fileC.path,
            isHeadOnly: headOnly,
          ),
          pcmDecoder: (
            path, {
            required startMs,
            required durationMs,
            required targetSampleRate,
          }) async {
            if (path == fileB.path) {
              decodedStartMs.add(startMs);
            }
            return Float32List(targetSampleRate * 4)
              ..fillRange(0, targetSampleRate * 4, 0.25);
          },
        );
        addTearDown(engine.dispose);

        final tB = _track('tB', durationMs: 200000);
        const streamB = ResolvedStream(
          uri: 'https://rr1---sn-test.googlevideo.com/videoplayback?itag=251',
          isLocal: false,
          format: 'opus',
          bitrateKbps: 128,
          source: 'youtube',
        );

        // Step 1: Analyze tB as headOnly (e.g. when it was upcoming Track B).
        final headProfile = await engine.getOrAnalyzeTrack(
          track: tB,
          stream: streamB,
          allowHeadOnlyFallback: true,
        );
        expect(headProfile, isNotNull);
        expect(headProfile!.isPartial, isTrue);
        expect(decodedStartMs, [0]);

        final beatCallsBeforePromote = backend.beatCalls;
        decodedStartMs.clear();

        // Step 2: tB promotes to currentTrack -> must analyze ONLY tail (>= 155000ms), NOT head [0]!
        final outcome = await engine.planTransition(
          trackA: tB,
          trackB: _track('tC', durationMs: 200000),
          streamA: streamB,
          streamB: const ResolvedStream(
            uri: 'https://rr2---sn-test.googlevideo.com/videoplayback?itag=251',
            isLocal: false,
            format: 'opus',
            bitrateKbps: 128,
            source: 'youtube',
          ),
          durationAMs: 200000,
          durationBMs: 200000,
        );

        expect(
          outcome.usedSolsticeAi,
          isTrue,
          reason: 'diag=${engine.lastDiagnosticSummary}',
        );
        expect(decodedStartMs.length, 1);
        expect(decodedStartMs.first, greaterThan(100000));
        // Only tail for tB (+1) and head for tC (+1) => +2 beatCalls total!
        expect(backend.beatCalls, beatCallsBeforePromote + 2);
      },
    );

    test(
      'Delayed durationStream triggers early warm-up once duration arrives AND reuses active Track A stream without re-resolving',
      () async {
        final tempDir = await Directory.systemTemp.createTemp('solstice_dur_');
        addTearDown(() async {
          if (await tempDir.exists()) await tempDir.delete(recursive: true);
        });

        SharedPreferences.setMockInitialValues({});
        final db = AppDatabase(NativeDatabase.memory());
        addTearDown(db.close);

        final tA = _track('tA', durationMs: 0);
        final tB = _track('tB', durationMs: 200000);
        await db.tracksDao.upsertTrack(tA);
        await db.tracksDao.upsertTrack(tB);

        final fileA = File(p.join(tempDir.path, 'tA.m4a'))
          ..writeAsBytesSync(Uint8List(2048));
        final fileB = File(p.join(tempDir.path, 'tB.m4a'))
          ..writeAsBytesSync(Uint8List(2048));

        final dio = Dio();
        final lookup = DelegatingStreamCacheLookup();
        final provider = _CountingProvider(
          resolver: (t) async => ResolvedStream(
            uri: t.id == 'tA' ? fileA.path : fileB.path,
            isLocal: true,
            format: 'm4a',
            bitrateKbps: 160,
            source: 'youtube',
          ),
        );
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

        final backend = _MutexTrackingSolsticeBackend();
        final solstice = SolsticeEngine(
          backend: backend,
          cache: SolsticeProfileCache(dirProvider: () async => tempDir),
          scratchpadSweeper: cache.sweepSolsticeScratchpad,
          richAudioResolver: (
            track,
            stream, {
            required headOnly,
            wallClockDeadline = const Duration(seconds: 12),
            onFetchTelemetry,
            cancelToken,
          }) async => SolsticeResolvedAudio(
            filePath: track.id == 'tA' ? fileA.path : fileB.path,
            telemetry: const SolsticeFetchTelemetry(
              origin: 'online',
              hostTag: 'yt',
              downloadMs: 25,
            ),
          ),
          pcmDecoder: (
            path, {
            required startMs,
            required durationMs,
            required targetSampleRate,
          }) async => Float32List(targetSampleRate * 4),
        );
        addTearDown(solstice.dispose);

        final deckA = _TestAudioDeck(emitZeroDurationInitially: true);
        final deckB = _TestAudioDeck();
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

        // Advance past 4s while duration is still 0/unknown -> defers cleanly.
        deckA.emitPosition(const Duration(seconds: 5));
        await Future<void>.delayed(const Duration(milliseconds: 50));
        expect(backend.beatCalls, 0);

        // Now real ExoPlayer duration arrives -> deferred warm-up fires automatically!
        deckA.emitDuration(const Duration(milliseconds: 210000));
        for (
          var i = 0;
          i < 40 &&
              solstice.currentStatus.state != SolsticeStatusState.beatLock &&
              solstice.currentStatus.state != SolsticeStatusState.phaseMix &&
              solstice.currentStatus.state != SolsticeStatusState.ready;
          i++
        ) {
          await Future<void>.delayed(const Duration(milliseconds: 25));
        }

        expect(
          solstice.currentStatus.state,
          isNot(SolsticeStatusState.analyzing),
        );
        expect(solstice.currentStatus.state, isNot(SolsticeStatusState.fallback));
        // Track A stream resolved ONLY once (at initial playback), never re-resolved!
        expect(provider.resolveCounts['tA'], 1);
      },
    );
  });

  group('Task 3 — Impossible-to-Stuck State Machine & Hidden Diagnostics', () {
    test(
      'Single-track queue (nextTrack == null), short track (<45s), overall watchdog, and ONNX error all settle out of analyzing',
      () async {
        final tempDir = await Directory.systemTemp.createTemp('solstice_sm_');
        addTearDown(() async {
          if (await tempDir.exists()) await tempDir.delete(recursive: true);
        });

        SharedPreferences.setMockInitialValues({});
        final db = AppDatabase(NativeDatabase.memory());
        addTearDown(db.close);

        final tOnly = _track('only', durationMs: 200000);
        final tShort = _track('short', durationMs: 30000);
        final tSlowA = _track('slowA', durationMs: 200000);
        final tSlowB = _track('slowB', durationMs: 200000);
        for (final t in [tOnly, tShort, tSlowA, tSlowB]) {
          await db.tracksDao.upsertTrack(t);
        }

        final dio = Dio();
        final lookup = DelegatingStreamCacheLookup();
        final provider = _CountingProvider(
          resolver: (t) async => const ResolvedStream(
            uri: 'https://rr1---sn-test.googlevideo.com/videoplayback?itag=251',
            isLocal: false,
            format: 'opus',
            bitrateKbps: 128,
            source: 'youtube',
          ),
        );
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

        final hangCompleter = Completer<SolsticeResolvedAudio?>();
        final backend = _MutexTrackingSolsticeBackend(throwOnBeat: false);
        final solstice = SolsticeEngine(
          backend: backend,
          cache: SolsticeProfileCache(dirProvider: () async => tempDir),
          scratchpadSweeper: cache.sweepSolsticeScratchpad,
          richAudioResolver: (
            track,
            stream, {
            required headOnly,
            wallClockDeadline = const Duration(seconds: 12),
            onFetchTelemetry,
            cancelToken,
          }) {
            if (track.id == 'slowB') {
              return hangCompleter.future;
            }
            return Future.value(
              SolsticeResolvedAudio(
                filePath: p.join(tempDir.path, '${track.id}.webm'),
              ),
            );
          },
          pcmDecoder: (
            path, {
            required startMs,
            required durationMs,
            required targetSampleRate,
          }) async => Float32List(targetSampleRate * 4),
        );
        addTearDown(() {
          if (!hangCompleter.isCompleted) hangCompleter.complete(null);
          return solstice.dispose();
        });

        final deckA = _TestAudioDeck();
        final deckB = _TestAudioDeck();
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
          solsticeOverallWatchdogTimeout: const Duration(milliseconds: 150),
          solsticeWarmupLeadPosition: const Duration(seconds: 4),
        );
        addTearDown(handler.dispose);

        await handler.setTransitionPreferences(
          const TransitionPreferences(mode: TransitionMode.solstice),
        );

        // 1. Single-track queue -> READY immediately, never stuck analyzing.
        await handler.playQueue([tOnly]);
        expect(solstice.currentStatus.state, SolsticeStatusState.ready);
        expect(handler.solsticeDiagnosticSummary, contains('result=READY'));

        // 2. Short track < 45s -> SMOOTH FADE immediately.
        await handler.playQueue([tShort, tSlowB]);
        expect(solstice.currentStatus.state, SolsticeStatusState.fallback);
        expect(solstice.currentStatus.displayLabel, 'SOLSTICE · SMOOTH FADE');
        expect(
          handler.solsticeDiagnosticSummary,
          contains('result=SMOOTH_FADE(SHORT_TRACK)'),
        );

        // 3. Hanging planner -> 150ms overall watchdog forces ANALYZING -> SMOOTH FADE!
        await handler.playQueue([tSlowA, tSlowB]);
        deckA.emitPosition(const Duration(seconds: 5));
        await Future<void>.delayed(const Duration(milliseconds: 240));
        expect(solstice.currentStatus.state, SolsticeStatusState.fallback);
        expect(solstice.currentStatus.displayLabel, 'SOLSTICE · SMOOTH FADE');
        expect(
          handler.solsticeDiagnosticSummary,
          contains('TIME_BUDGET'),
        );

        // 4. Stale cancelled generation cannot overwrite newer READY status even after hang finishes.
        await handler.playQueue([tOnly]);
        if (!hangCompleter.isCompleted) hangCompleter.complete(null);
        await Future<void>.delayed(const Duration(milliseconds: 40));
        expect(solstice.currentStatus.state, SolsticeStatusState.ready);

        // 5. Direct ONNX error inside planTransition settles cleanly to SMOOTH FADE.
        final f1 = File(p.join(tempDir.path, 'err1.webm'))
          ..writeAsBytesSync(Uint8List(512));
        final f2 = File(p.join(tempDir.path, 'err2.webm'))
          ..writeAsBytesSync(Uint8List(512));
        final errEngine = SolsticeEngine(
          backend: _MutexTrackingSolsticeBackend(throwOnBeat: true),
          cache: SolsticeProfileCache(dirProvider: () async => tempDir),
          pcmDecoder: (
            path, {
            required startMs,
            required durationMs,
            required targetSampleRate,
          }) async => Float32List(targetSampleRate * 4),
        );
        addTearDown(errEngine.dispose);
        final errOutcome = await errEngine.planTransition(
          trackA: _track('err1', localPath: f1.path),
          trackB: _track('err2', localPath: f2.path),
          streamA: ResolvedStream(
            uri: f1.path,
            isLocal: true,
            format: 'webm',
            bitrateKbps: 128,
            source: 'local',
          ),
          streamB: ResolvedStream(
            uri: f2.path,
            isLocal: true,
            format: 'webm',
            bitrateKbps: 128,
            source: 'local',
          ),
          durationAMs: 200000,
          durationBMs: 200000,
        );
        expect(errOutcome.usedSolsticeAi, isFalse);
        expect(errEngine.currentStatus.state, SolsticeStatusState.fallback);
        expect(errEngine.lastDiagnosticSummary, contains('SMOOTH_FADE'));
      },
    );

    test(
      'Offline .melo <-> Online mixed pair resolves, decodes, cleans up, and plans Solstice transition',
      () async {
        final tempDir = await Directory.systemTemp.createTemp('solstice_mix_');
        addTearDown(() async {
          if (await tempDir.exists()) await tempDir.delete(recursive: true);
        });

        SharedPreferences.setMockInitialValues({});
        final db = AppDatabase(NativeDatabase.memory());
        addTearDown(db.close);

        final crypto = MeloVaultCrypto(
          inMemoryOverrideKey: Uint8List.fromList(List<int>.filled(32, 7)),
        );
        final plainAudio = Uint8List.fromList(
          List<int>.generate(24576, (i) => i & 0xff),
        );
        final plainSrc = File(p.join(tempDir.path, 'src.m4a'))
          ..writeAsBytesSync(plainAudio);

        final dio = Dio();
        dio.httpClientAdapter = _ScriptedHttpAdapter((options, _) async {
          return ResponseBody.fromBytes(plainAudio, 200);
        });

        final lookup = DelegatingStreamCacheLookup();
        final provider = _CountingProvider(
          resolver: (_) async => const ResolvedStream(
            uri: 'https://rr1---sn-test.googlevideo.com/videoplayback?itag=251',
            isLocal: false,
            format: 'opus',
            bitrateKbps: 128,
            source: 'youtube',
            contentLengthBytes: 24576,
          ),
        );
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
        final meloFile = File(p.join(vaultDir.path, 'Offline [tOff].melo'));
        await crypto.encryptFileToMelo(
          plainSrc,
          meloFile,
          containerExt: 'm4a',
        );

        const tOff = Track(
          id: 'yt:tOff',
          title: 'Offline Song',
          artist: 'Artist',
          durationMs: 200000,
          source: 'youtube',
          sourceId: 'tOff',
        );
        final tOn = _track('tOn');
        await db.tracksDao.upsertTrack(tOff);
        await db.tracksDao.upsertTrack(tOn);

        final backend = _MutexTrackingSolsticeBackend();
        final engine = SolsticeEngine(
          backend: backend,
          cache: SolsticeProfileCache(dirProvider: () async => tempDir),
          scratchpadSweeper: cache.sweepSolsticeScratchpad,
          richAudioResolver: (
            track,
            stream, {
            required headOnly,
            wallClockDeadline = const Duration(seconds: 12),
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
        addTearDown(engine.dispose);

        final outcome = await engine.planTransition(
          trackA: tOff,
          trackB: tOn,
          streamA: ResolvedStream(
            uri: meloFile.path,
            isLocal: true,
            format: 'm4a',
            bitrateKbps: 160,
            source: 'local',
          ),
          streamB: const ResolvedStream(
            uri: 'https://rr1---sn-test.googlevideo.com/videoplayback?itag=251',
            isLocal: false,
            format: 'opus',
            bitrateKbps: 128,
            source: 'youtube',
            contentLengthBytes: 24576,
          ),
          durationAMs: 200000,
          durationBMs: 200000,
        );

        expect(
          outcome.usedSolsticeAi,
          isTrue,
          reason: 'diag=${engine.lastDiagnosticSummary}',
        );
        expect(
          engine.currentStatus.state,
          anyOf(SolsticeStatusState.beatLock, SolsticeStatusState.phaseMix),
        );
        expect(
          engine.lastDiagnosticSummary,
          anyOf(contains('BEAT_LOCK'), contains('PHASE_MIX')),
        );
        final scratchDir = Directory(
          p.join(tempDir.path, CacheManager.solsticeScratchDirName),
        );
        if (await scratchDir.exists()) {
          expect(scratchDir.listSync(), isEmpty);
        }
      },
    );

    testWidgets(
      'TransitionModeSheet keeps monochrome UI clean and copies diagnostic summary on long-press',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final db = AppDatabase(NativeDatabase.memory());
        addTearDown(db.close);
        await db.settingsDao.setSetting(
          AppConstants.settingTransitionMode,
          'solstice',
        );

        String? copiedText;
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          (call) async {
            if (call.method == 'Clipboard.setData') {
              copiedText = (call.arguments as Map)['text']?.toString();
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

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              settingsDaoProvider.overrideWithValue(db.settingsDao),
              solsticeStatusProvider.overrideWith(
                (_) async* {
                  yield SolsticeTransitionStatus.fallback('TIME_BUDGET');
                },
              ),
              solsticeDiagnosticProvider.overrideWithValue(
                () =>
                    'gen=3 | A=online(yt,chunks=1,1.5MB,120ms) | B=online(yt,chunks=1,1.5MB,140ms) | dec=210ms | result=SMOOTH_FADE(TIME_BUDGET)',
              ),
            ],
            child: const MaterialApp(
              home: Scaffold(body: TransitionModeSheet()),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final statusFinder = find.descendant(
          of: find.byKey(const Key('solstice_status_readout')),
          matching: find.byType(Text),
        );
        final text = tester.widget<Text>(statusFinder);
        expect(text.data, 'SOLSTICE · SMOOTH FADE');
        expect(find.textContaining('gen=3'), findsNothing);
        expect(find.textContaining('TIME_BUDGET'), findsNothing);

        await tester.longPress(
          find.byKey(const Key('solstice_status_long_press')),
        );
        await tester.pump();

        expect(
          copiedText,
          'gen=3 | A=online(yt,chunks=1,1.5MB,120ms) | B=online(yt,chunks=1,1.5MB,140ms) | dec=210ms | result=SMOOTH_FADE(TIME_BUDGET)',
        );
        expect(find.text('Solstice diagnostics copied'), findsOneWidget);
      },
    );
  });
}
