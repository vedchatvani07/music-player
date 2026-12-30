import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:audio_service/audio_service.dart';
import 'package:dio/dio.dart';
import 'package:drift/native.dart';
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

class _TestAudioDeck implements MeloAudioPlayer {
  _TestAudioDeck(this.label);

  final String label;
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
  Duration _buffered = const Duration(seconds: 30);
  Duration? _duration;
  double _volume = 1.0;
  double _speed = 1.0;
  String? loadedUri;
  String? loadedTrackId;
  int playCalls = 0;
  int pauseCalls = 0;
  int stopCalls = 0;
  final List<double> recordedSpeeds = [];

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
  int? get androidAudioSessionId => 7;

  @override
  Future<Duration?> setResolvedSource(
    ResolvedStream stream, {
    required MediaItem mediaItem,
    Duration initialPosition = Duration.zero,
  }) async {
    loadedUri = stream.uri;
    loadedTrackId = mediaItem.id;
    _playing = false;
    _playingCtrl.add(false);
    _position = initialPosition;
    _duration = mediaItem.duration ?? const Duration(milliseconds: 210000);
    _buffered = const Duration(seconds: 40);
    _processingState = ProcessingState.ready;
    _procCtrl.add(ProcessingState.ready);
    _durationCtrl.add(_duration);
    _positionCtrl.add(_position);
    return _duration;
  }

  void emitPosition(Duration pos) {
    _position = pos;
    _positionCtrl.add(pos);
  }

  void emitCompleted() {
    _processingState = ProcessingState.completed;
    _playing = false;
    _procCtrl.add(ProcessingState.completed);
    _playingCtrl.add(false);
  }

  @override
  Future<void> play() async {
    playCalls++;
    _playing = true;
    _playingCtrl.add(true);
  }

  @override
  Future<void> pause() async {
    pauseCalls++;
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
    _positionCtrl.add(position);
  }

  @override
  Future<void> setVolume(double volume) async {
    _volume = volume;
  }

  @override
  Future<void> setSpeed(double speed) async {
    _speed = speed;
    recordedSpeeds.add(speed);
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

class _RecordingStreamProvider implements AudioSourceProvider {
  _RecordingStreamProvider();

  final List<String> resolvedIds = [];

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
    resolvedIds.add(track.id);
    return ResolvedStream(
      uri: '/local/${track.id}.m4a',
      isLocal: true,
      format: 'm4a',
      bitrateKbps: 160,
      source: 'youtube',
    );
  }
}

class _FakeSolsticeBackend implements SolsticeInferenceBackend {
  FlutterError? nextError;
  int beatCalls = 0;
  int releaseCalls = 0;
  double bpm = 124.0;
  final List<String> calledForLengths = [];

  @override
  String? get lastErrorCode => null;

  @override
  Future<({List<double> beatLogits, List<double> downbeatLogits})?>
  runBeatTracker(Float32List melFlat, int frames, int mels) async {
    beatCalls++;
    calledForLengths.add('$frames');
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
    return List<double>.filled(usableFrames, 0.05);
  }

  @override
  Future<void> releaseSessions() async {
    releaseCalls++;
  }
}

class _ScriptedHttpAdapter implements HttpClientAdapter {
  _ScriptedHttpAdapter({
    required this.onFetch,
  });

  final Future<ResponseBody> Function(RequestOptions options) onFetch;

  @override
  void close({bool force = false}) {}

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) => onFetch(options);
}

Track _makeTrack(
  String id, {
  String title = 'Track',
  String artist = 'Artist',
  int durationMs = 210000,
  String source = 'youtube',
  String? localPath,
}) {
  return Track(
    id: id,
    title: title,
    artist: artist,
    durationMs: durationMs,
    source: source,
    sourceId: id.replaceFirst('yt:', ''),
    localPath: localPath,
  );
}

Future<({
  AppDatabase db,
  CacheManager cache,
  StreamResolver resolver,
  SolsticeEngine solstice,
  _FakeSolsticeBackend backend,
  _TestAudioDeck deckA,
  _TestAudioDeck deckB,
  MeloAudioHandler handler,
})> _buildHandlerHarness({
  required Directory tempDir,
  List<Track> tracks = const [],
  _RecordingStreamProvider? provider,
  Dio? dioOverride,
  SolsticeEngine? solsticeOverride,
  Future<OsmosisTrackMetrics> Function(Track, ResolvedStream)? metricsProvider,
}) async {
  SharedPreferences.setMockInitialValues({});
  final db = AppDatabase(NativeDatabase.memory());
  for (final t in tracks) {
    await db.tracksDao.upsertTrack(t);
  }
  final dio = dioOverride ?? Dio();
  final lookup = DelegatingStreamCacheLookup();
  final prov = provider ?? _RecordingStreamProvider();
  final resolver = StreamResolver(
    downloadsDao: db.downloadsDao,
    tracksDao: db.tracksDao,
    settingsDao: db.settingsDao,
    cacheLookup: lookup,
    providers: [prov],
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
  );
  lookup.delegate = cache;

  final backend = _FakeSolsticeBackend();
  final solstice = solsticeOverride ??
      SolsticeEngine(
        backend: backend,
        cache: SolsticeProfileCache(dirProvider: () async => tempDir),
        scratchpadSweeper: cache.sweepSolsticeScratchpad,
        localAudioResolver: (track, stream, {required headOnly}) =>
            cache.resolveAudioForSolstice(
              track,
              stream: stream,
              role: headOnly ? 'next' : 'cur',
              allowScratchpadDownload: true,
            ),
        cancellableAudioResolver:
            (track, stream, {required headOnly, cancelToken}) =>
                cache.resolveAudioForSolstice(
                  track,
                  stream: stream,
                  role: headOnly ? 'next' : 'cur',
                  allowScratchpadDownload: true,
                  cancelToken: cancelToken,
                ),
        pcmDecoder: (
          path, {
          required startMs,
          required durationMs,
          required targetSampleRate,
        }) async {
          final pcm = Float32List(targetSampleRate * 5);
          for (var i = 0; i < pcm.length; i++) {
            pcm[i] = 0.2;
          }
          return pcm;
        },
      );

  final deckA = _TestAudioDeck('A');
  final deckB = _TestAudioDeck('B');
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
    trackMetricsProvider: metricsProvider,
  );

  return (
    db: db,
    cache: cache,
    resolver: resolver,
    solstice: solstice,
    backend: backend,
    deckA: deckA,
    deckB: deckB,
    handler: handler,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Task 1 — 0 MB Solstice Scratchpad & Downloads/.melo Resolution', () {
    test('Online scratchpad works with AudioCache Off, forwards headers, decodes full file, and leaves 0 MB', () async {
      final tempDir = await Directory.systemTemp.createTemp('solstice_sp_online_');
      addTearDown(() async {
        if (await tempDir.exists()) await tempDir.delete(recursive: true);
      });

      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      await db.settingsDao.setSetting(AppConstants.settingStreamCacheMaxMb, '0');

      Map<String, dynamic>? capturedHeaders;
      final payload = Uint8List.fromList(List<int>.generate(24576, (i) => i & 0xFF));
      final dio = Dio();
      dio.httpClientAdapter = _ScriptedHttpAdapter(
        onFetch: (options) async {
          capturedHeaders = Map<String, dynamic>.from(options.headers);
          return ResponseBody.fromBytes(
            payload,
            200,
            headers: {
              Headers.contentLengthHeader: ['${payload.length}'],
              Headers.contentTypeHeader: ['audio/mp4'],
            },
          );
        },
      );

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

      // Seed orphan file + legacy solstice_tmp file to confirm startup sweep.
      final scratchDir = await cache.getSolsticeScratchDir(create: true);
      final orphan = File(p.join(scratchDir.path, 'stale_orphan.m4a'))
        ..writeAsBytesSync(const [1, 2, 3]);
      final streamDir = await cache.getStreamCacheDir();
      final legacyDir = Directory(p.join(streamDir.path, 'solstice_tmp'))
        ..createSync(recursive: true);
      File(p.join(legacyDir.path, 'old.m4a')).writeAsBytesSync(const [9, 9]);

      // Delete scratchDir to verify lazy recreation even after OS Clear Cache!
      await scratchDir.delete(recursive: true);
      expect(scratchDir.existsSync(), isFalse);

      var sawHeadOnly = true;
      var scratchFilesDuringDecode = 0;
      String? usedScratchPath;
      final backend = _FakeSolsticeBackend();
      final engine = SolsticeEngine(
        backend: backend,
        cache: SolsticeProfileCache(dirProvider: () async => tempDir),
        scratchpadSweeper: cache.sweepSolsticeScratchpad,
        cancellableAudioResolver:
            (track, stream, {required headOnly, cancelToken}) =>
                cache.resolveAudioForSolstice(
                  track,
                  stream: stream,
                  role: headOnly ? 'next' : 'cur',
                  allowScratchpadDownload: true,
                  cancelToken: cancelToken,
                ),
        pcmDecoder: (
          filePath, {
          required startMs,
          required durationMs,
          required targetSampleRate,
        }) async {
          usedScratchPath = filePath;
          sawHeadOnly = false;
          scratchFilesDuringDecode = scratchDir
              .listSync()
              .whereType<File>()
              .length;
          final f = File(filePath);
          expect(f.lengthSync(), payload.length);
          return Float32List(targetSampleRate * 5)..fillRange(0, targetSampleRate * 5, 0.25);
        },
      );
      addTearDown(engine.dispose);

      const onlineTrack = Track(
        id: 'yt:online123',
        title: 'Online Hit',
        artist: 'Tester',
        durationMs: 210000,
        source: 'youtube',
        sourceId: 'online123',
      );
      const remoteStream = ResolvedStream(
        uri: 'https://cdn.example.com/audio.m4a',
        isLocal: false,
        format: 'm4a',
        bitrateKbps: 160,
        source: 'youtube',
        headers: {'User-Agent': 'MELO-Test/1.0'},
      );

      final profile = await engine.getOrAnalyzeTrack(
        track: onlineTrack,
        stream: remoteStream,
        allowHeadOnlyFallback: true,
      );

      expect(profile, isNotNull);
      expect(profile!.isPartial, isFalse);
      expect(sawHeadOnly, isFalse);
      expect(scratchFilesDuringDecode, 1);
      expect(usedScratchPath, isNotNull);
      expect(usedScratchPath!.contains(CacheManager.solsticeScratchDirName), isTrue);
      expect(capturedHeaders?['User-Agent'], 'MELO-Test/1.0');
      expect(orphan.existsSync(), isFalse);
      expect(legacyDir.existsSync(), isFalse);

      // Clean 0 MB at rest after decode finishes!
      expect(File(usedScratchPath!).existsSync(), isFalse);
      expect(scratchDir.listSync(), isEmpty);
      expect(
        streamDir.listSync().whereType<File>(),
        isEmpty,
        reason: 'Solstice scratchpad must never pollute stream_cache when Cache=Off',
      );
    });

    test('Streams > 18 MiB abort scratchpad safely and fall back cleanly', () async {
      final tempDir = await Directory.systemTemp.createTemp('solstice_sp_cap_');
      addTearDown(() async {
        if (await tempDir.exists()) await tempDir.delete(recursive: true);
      });

      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);

      final dio = Dio();
      dio.httpClientAdapter = _ScriptedHttpAdapter(
        onFetch: (_) async => ResponseBody.fromBytes(
          Uint8List(32),
          200,
          headers: {
            Headers.contentLengthHeader: [
              '${CacheManager.solsticeMaxScratchBytes + 1024}',
            ],
          },
        ),
      );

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

      const track = Track(
        id: 'yt:flac_big',
        title: 'HiRes Huge',
        artist: 'Artist',
        durationMs: 220000,
        source: 'lossless',
        sourceId: 'flac_big',
      );
      final resolved = await cache.resolveAudioForSolstice(
        track,
        stream: const ResolvedStream(
          uri: 'https://cdn.example.com/huge.flac',
          isLocal: false,
          format: 'flac',
          bitrateKbps: 1411,
          source: 'lossless',
        ),
        allowScratchpadDownload: true,
      );
      expect(resolved, isNull);
      final scratchDir = await cache.getSolsticeScratchDir(create: false);
      if (await scratchDir.exists()) {
        expect(scratchDir.listSync(), isEmpty);
      }
    });

    test('Offline .melo file matched via Vault directory scan when downloadsDao is empty', () async {
      final tempDir = await Directory.systemTemp.createTemp('solstice_dl_scan_');
      addTearDown(() async {
        if (await tempDir.exists()) await tempDir.delete(recursive: true);
      });

      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final crypto = MeloVaultCrypto(
        inMemoryOverrideKey: Uint8List.fromList(List<int>.filled(32, 4)),
      );
      final dio = Dio();
      final cache = CacheManager(
        dio: dio,
        downloadsDao: db.downloadsDao,
        tracksDao: db.tracksDao,
        settingsDao: db.settingsDao,
        lrclibService: LrclibService(dio: dio, lyricsDao: db.lyricsDao),
        vaultCrypto: crypto,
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

      final vaultDir = await cache.getMeloVaultDir();
      final plainBytes = Uint8List.fromList(List<int>.generate(4096, (i) => i & 0xFF));
      final plainSrc = File(p.join(tempDir.path, 'src.m4a'))
        ..writeAsBytesSync(plainBytes);
      // Saved under human filename containing [videoId] without DB row.
      final meloPath = File(p.join(vaultDir.path, 'Custom Name [vidScan99].melo'));
      await crypto.encryptFileToMelo(plainSrc, meloPath, containerExt: 'm4a');

      const track = Track(
        id: 'yt:vidScan99',
        title: 'Offline Scanned Track',
        artist: 'Artist',
        durationMs: 185000,
        source: 'youtube',
        sourceId: 'vidScan99',
      );
      final resolved = await cache.resolveAudioForSolstice(track, role: 'a');
      expect(resolved, isNotNull);
      expect(resolved!.deleteAfterDecode, isTrue);
      expect(resolved.filePath.endsWith('.m4a'), isTrue);
      expect(File(resolved.filePath).readAsBytesSync(), equals(plainBytes));
      await File(resolved.filePath).delete();

      // Repeat-One / unique names check.
      final a = await cache.resolveAudioForSolstice(track, role: 'cur');
      final b = await cache.resolveAudioForSolstice(track, role: 'next');
      expect(a?.filePath, isNot(equals(b?.filePath)));
      await File(a!.filePath).delete();
      await File(b!.filePath).delete();
    });
  });

  group('Task 2 — Clean Monochrome Consumer UI Status Labels', () {
    test('SolsticeTransitionStatus emits only consumer-friendly monochrome labels', () {
      const analyzing = SolsticeTransitionStatus.analyzing();
      expect(analyzing.displayLabel, 'SOLSTICE · ANALYZING NEXT MIX');

      const ready = SolsticeTransitionStatus.ready();
      expect(ready.displayLabel, 'SOLSTICE · READY');

      final fallback = SolsticeTransitionStatus.fallback('NO_CACHE');
      expect(fallback.displayLabel, 'SOLSTICE · SMOOTH FADE');
      expect(fallback.diagnosticLabel, 'SOLSTICE · FALLBACK (NO_CACHE)');

      final beatLock = SolsticeTransitionStatus.fromOutcome(
        const SolsticePlanOutcome(
          usedSolsticeAi: true,
          plan: OsmosisTransitionPlan(
            useCrossfade: true,
            reason: OsmosisPlanReason.solsticeBeatVocalAligned,
            overlapMs: 8500,
            startOffsetBeforeEndMs: 8500,
            trackBRateNudge: 1.02,
            bpmA: 124,
            bpmB: 126,
          ),
        ),
      );
      expect(beatLock.displayLabel, 'SOLSTICE · BEAT LOCK · 124 → 126 BPM');
      expect(beatLock.displayLabel, isNot(contains('×')));

      final phaseMix = SolsticeTransitionStatus.fromOutcome(
        const SolsticePlanOutcome(
          usedSolsticeAi: true,
          plan: OsmosisTransitionPlan(
            useCrossfade: true,
            reason: OsmosisPlanReason.solsticeVocalPhaseMix,
            overlapMs: 7000,
            startOffsetBeforeEndMs: 7000,
            bpmA: 120,
            bpmB: 92,
          ),
        ),
      );
      expect(phaseMix.displayLabel, 'SOLSTICE · PHASE MIX · 120 → 92 BPM');
    });

    testWidgets('TransitionModeSheet never displays FALLBACK / NO_CACHE / DECRYPT_ERR / ONNX_ERR', (tester) async {
      SharedPreferences.setMockInitialValues({});
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      await db.settingsDao.setSetting(AppConstants.settingTransitionMode, 'solstice');

      final statusStream = StreamController<SolsticeTransitionStatus>.broadcast();
      addTearDown(statusStream.close);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            settingsDaoProvider.overrideWithValue(db.settingsDao),
            solsticeStatusProvider.overrideWith((_) async* {
              yield SolsticeTransitionStatus.fallback('DECRYPT_ERR');
              yield* statusStream.stream;
            }),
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
      expect(find.textContaining('FALLBACK'), findsNothing);
      expect(find.textContaining('DECRYPT_ERR'), findsNothing);
      expect(find.textContaining('NO_CACHE'), findsNothing);
      expect(find.textContaining('ONNX_ERR'), findsNothing);
    });
  });

  group('Tasks 3 & 4 — Early Handoff, Pause/Next/Seek & Queue Anti-Break', () {
    test('Early Handoff promotes Track B immediately at overlap start and Next advances B -> C without replaying B', () async {
      final tempDir = await Directory.systemTemp.createTemp('solstice_eh_next_');
      addTearDown(() async {
        if (await tempDir.exists()) await tempDir.delete(recursive: true);
      });

      final tA = _makeTrack('tA', title: 'Song A', durationMs: 180000);
      final tB = _makeTrack('tB', title: 'Song B', durationMs: 180000);
      final tC = _makeTrack('tC', title: 'Song C', durationMs: 180000);
      final h = await _buildHandlerHarness(tempDir: tempDir, tracks: [tA, tB, tC]);
      addTearDown(() async {
        await h.handler.dispose();
        await h.cache.dispose();
        await h.solstice.dispose();
        await h.db.close();
      });

      await h.handler.setTransitionPreferences(
        const TransitionPreferences(mode: TransitionMode.timed, timedSeconds: 6),
      );
      await h.handler.playQueue([tA, tB, tC]);
      expect(h.handler.currentTrack?.id, 'tA');
      expect(h.handler.currentIndex, 0);

      // Reach pre-buffer window (~15s remaining) so Deck B arms cleanly.
      h.deckA.emitPosition(const Duration(milliseconds: 165000));
      await Future<void>.delayed(const Duration(milliseconds: 80));
      expect(h.handler.hasPreparedStandby, isTrue);

      // Cross overlap threshold (~5s remaining) -> Early Handoff happens at t=0!
      h.deckA.emitPosition(const Duration(milliseconds: 175000));
      await Future<void>.delayed(const Duration(milliseconds: 40));

      expect(h.handler.isFadeOutActive, isTrue);
      expect(h.handler.currentIndex, 1);
      expect(h.handler.currentTrack?.id, 'tB');
      expect(h.handler.mediaItem.valueOrNull?.id, 'tB');
      expect(h.deckB.playing, isTrue);

      // Outgoing Deck A completing naturally mid-fade is ignored (zero double skip!).
      h.deckA.emitCompleted();
      await Future<void>.delayed(const Duration(milliseconds: 40));
      expect(h.handler.currentIndex, 1);
      expect(h.handler.currentTrack?.id, 'tB');

      // Tapping Next mid-overlap immediately stops Deck A fade-out and advances B -> C!
      await h.handler.skipToNext();
      await Future<void>.delayed(const Duration(milliseconds: 40));
      expect(h.handler.isFadeOutActive, isFalse);
      expect(h.handler.currentIndex, 2);
      expect(h.handler.currentTrack?.id, 'tC');
      expect(h.deckA.stopCalls, greaterThanOrEqualTo(1));
      expect(h.deckB.loadedTrackId, 'tC');
    });

    test('Pause / Play freezes BOTH decks & fade timer without wall-clock drift; Off mid-overlap silences A only', () async {
      final tempDir = await Directory.systemTemp.createTemp('solstice_eh_pause_');
      addTearDown(() async {
        if (await tempDir.exists()) await tempDir.delete(recursive: true);
      });

      final tA = _makeTrack('tA', title: 'Song A', durationMs: 180000);
      final tB = _makeTrack('tB', title: 'Song B', durationMs: 180000);
      final h = await _buildHandlerHarness(tempDir: tempDir, tracks: [tA, tB]);
      addTearDown(() async {
        await h.handler.dispose();
        await h.cache.dispose();
        await h.solstice.dispose();
        await h.db.close();
      });

      await h.handler.setTransitionPreferences(
        const TransitionPreferences(mode: TransitionMode.timed, timedSeconds: 4),
      );
      await h.handler.playQueue([tA, tB]);

      h.deckA.emitPosition(const Duration(milliseconds: 165000));
      await Future<void>.delayed(const Duration(milliseconds: 80));
      h.deckA.emitPosition(const Duration(milliseconds: 177000));
      await Future<void>.delayed(const Duration(milliseconds: 60));

      expect(h.handler.isFadeOutActive, isTrue);
      expect(h.deckB.playing, isTrue);
      expect(h.deckA.playing, isTrue);

      // Pause freezes BOTH decks and prevents fade timer completion during pause!
      await h.handler.pause();
      expect(h.deckB.playing, isFalse);
      expect(h.deckA.playing, isFalse);
      final frozenVolB = h.deckB.volume;

      await Future<void>.delayed(const Duration(milliseconds: 220));
      expect(h.handler.isFadeOutActive, isTrue);
      expect(h.deckB.volume, frozenVolB);

      // Resume continues both decks smoothly!
      await h.handler.play();
      expect(h.deckB.playing, isTrue);
      expect(h.deckA.playing, isTrue);

      // Switching transition mode to Off mid-overlap silences Deck A cleanly while B stays playing!
      await h.handler.setTransitionPreferences(
        const TransitionPreferences(mode: TransitionMode.off),
      );
      expect(h.handler.isFadeOutActive, isFalse);
      expect(h.deckB.playing, isTrue);
      expect(h.deckB.volume, 1.0);
      expect(h.deckA.playing, isFalse);
    });

    test('Time-Budget Step-Down: playNext cancels stale prep and handles >=12s, 4-12s (skip ONNX), and <4s (skip overlap)', () async {
      final tempDir = await Directory.systemTemp.createTemp('solstice_stepdown_');
      final tA = _makeTrack('tA', title: 'Song A', durationMs: 180000);
      final tB = _makeTrack('tB', title: 'Song B', durationMs: 180000);
      final tC = _makeTrack('tC', title: 'Song C', durationMs: 180000);
      final tD = _makeTrack('tD', title: 'Song D', durationMs: 180000);
      final h = await _buildHandlerHarness(
        tempDir: tempDir,
        tracks: [tA, tB, tC, tD],
        metricsProvider: (t, _) async => OsmosisTrackMetrics(
          trackId: t.id,
          durationMs: t.durationMs,
          bpmHint: t.id == 'tA' ? 120 : 124,
        ),
      );
      addTearDown(() async {
        await h.handler.dispose();
        await h.cache.dispose();
        await h.solstice.dispose();
        await h.db.close();
        if (await tempDir.exists()) await tempDir.delete(recursive: true);
      });

      await h.handler.setTransitionPreferences(
        const TransitionPreferences(mode: TransitionMode.solstice, timedSeconds: 6),
      );
      await h.handler.playQueue([tA, tB]);

      // Warm standby for B around ~15s remaining (wait for FFT+ONNX isolate).
      h.deckA.emitPosition(const Duration(milliseconds: 165000));
      for (var i = 0; i < 60 && !h.handler.hasPreparedStandby; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
      expect(h.handler.hasPreparedStandby, isTrue);
      final beatCallsBefore = h.backend.beatCalls;

      // Case 1: 4-12s remaining (before overlap starts) + Play Next uncached C ->
      // skips ONNX, prebuffers C with budgeted overlap!
      final preOverlapPos = 180000 -
          (h.handler.lastTransitionPlan!.startOffsetBeforeEndMs + 1000)
              .clamp(5000, 10000);
      h.deckA.emitPosition(Duration(milliseconds: preOverlapPos));
      final genBefore = h.handler.prepGenerationForTesting;
      await h.handler.playNext(tC);
      for (var i = 0; i < 40 && !h.handler.hasPreparedStandby; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 25));
      }

      expect(h.handler.prepGenerationForTesting, greaterThan(genBefore));
      expect(h.handler.hasPreparedStandby, isTrue);
      expect(h.deckB.loadedTrackId, 'tC');
      expect(
        h.backend.beatCalls,
        beatCallsBefore,
        reason: 'Must skip ONNX when 4..12s remaining for uncached track C',
      );
      expect(h.handler.lastTransitionPlan!.overlapMs, lessThanOrEqualTo(9000));

      // Case 2: < 4s remaining (2.5s left) + Play Next D -> skips overlap completely, lets A finish to 0:00 then loads D!
      h.deckA.emitPosition(const Duration(milliseconds: 177500));
      await h.handler.playNext(tD);
      await Future<void>.delayed(const Duration(milliseconds: 80));

      expect(h.handler.hasPreparedStandby, isFalse);
      h.deckA.emitCompleted();
      await Future<void>.delayed(const Duration(milliseconds: 80));
      expect(h.handler.currentTrack?.id, 'tD');
    });

    test('User custom playbackSpeed != 1.0x disables Solstice tempo stretch and setSpeed stops active glide', () async {
      final tempDir = await Directory.systemTemp.createTemp('solstice_speed_');
      addTearDown(() async {
        if (await tempDir.exists()) await tempDir.delete(recursive: true);
      });

      final tA = _makeTrack('tA', title: 'Song A', durationMs: 180000);
      final tB = _makeTrack('tB', title: 'Song B', durationMs: 180000);
      final h = await _buildHandlerHarness(
        tempDir: tempDir,
        tracks: [tA, tB],
        metricsProvider: (t, _) async => OsmosisTrackMetrics(
          trackId: t.id,
          durationMs: t.durationMs,
          bpmHint: t.id == 'tA' ? 120 : 123,
        ),
      );
      addTearDown(() async {
        await h.handler.dispose();
        await h.cache.dispose();
        await h.solstice.dispose();
        await h.db.close();
      });

      await h.handler.setSpeed(1.25);
      await h.handler.setTransitionPreferences(
        const TransitionPreferences(mode: TransitionMode.osmosis),
      );
      await h.handler.playQueue([tA, tB]);

      h.deckA.emitPosition(const Duration(milliseconds: 165000));
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(h.handler.hasPreparedStandby, isTrue);
      expect(h.deckB.speed, closeTo(1.25, 0.001));

      final triggerPos = 180000 -
          h.handler.lastTransitionPlan!.startOffsetBeforeEndMs +
          200;
      h.deckA.emitPosition(Duration(milliseconds: triggerPos));
      await Future<void>.delayed(const Duration(milliseconds: 40));
      expect(h.handler.currentTrack?.id, 'tB');
      expect(h.deckB.speed, closeTo(1.25, 0.001));

      await h.handler.setSpeed(1.5);
      expect(h.deckB.speed, closeTo(1.5, 0.001));
    });

    test('Queue mutations (clearUpcomingQueue, cycleRepeatMode -> One) cancel standby and end cleanly', () async {
      final tempDir = await Directory.systemTemp.createTemp('solstice_qmut_');
      addTearDown(() async {
        if (await tempDir.exists()) await tempDir.delete(recursive: true);
      });

      final tA = _makeTrack('tA', title: 'Song A', durationMs: 180000);
      final tB = _makeTrack('tB', title: 'Song B', durationMs: 180000);
      final h = await _buildHandlerHarness(tempDir: tempDir, tracks: [tA, tB]);
      addTearDown(() async {
        await h.handler.dispose();
        await h.cache.dispose();
        await h.solstice.dispose();
        await h.db.close();
      });

      await h.handler.setTransitionPreferences(
        const TransitionPreferences(mode: TransitionMode.timed, timedSeconds: 5),
      );
      await h.handler.playQueue([tA, tB]);

      h.deckA.emitPosition(const Duration(milliseconds: 165000));
      await Future<void>.delayed(const Duration(milliseconds: 80));
      expect(h.handler.hasPreparedStandby, isTrue);

      await h.handler.clearUpcomingQueue();
      expect(h.handler.hasPreparedStandby, isFalse);
      expect(h.deckB.playing, isFalse);
    });
  });
}
