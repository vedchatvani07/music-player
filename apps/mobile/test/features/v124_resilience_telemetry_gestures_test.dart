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
import 'package:mobile/core/color/palette_extractor.dart';
import 'package:mobile/core/system/device_health_monitor.dart';
import 'package:mobile/core/system/offline_mode_controller.dart';
import 'package:mobile/data/db/app_database.dart';
import 'package:mobile/data/integrations/sponsorblock_service.dart';
import 'package:mobile/data/lyrics/lrclib_service.dart';
import 'package:mobile/data/models/download_item.dart';
import 'package:mobile/data/models/track.dart';
import 'package:mobile/data/providers/audio_provider.dart';
import 'package:mobile/data/providers/stream_resolver.dart';
import 'package:mobile/data/vault/melo_vault_crypto.dart';
import 'package:mobile/features/player/desktop_progress_bar.dart';
import 'package:mobile/features/player/gramophone_turntable.dart';
import 'package:mobile/features/player/now_playing_screen.dart';
import 'package:mobile/features/player/queue_sheet.dart';
import 'package:mobile/features/player/sleep_timer_controller.dart';
import 'package:mobile/widgets/mini_player.dart';
import 'package:mobile/widgets/offline_status_banner.dart';
import 'package:mobile/widgets/swipeable_track_tile.dart';
import 'package:path/path.dart' as p;
// ignore: depend_on_referenced_packages
import 'package:rxdart/rxdart.dart' show BehaviorSubject;
import 'package:shared_preferences/shared_preferences.dart';

class _TestAudioDeck implements MeloAudioPlayer {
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
  final List<double> volumeHistory = [];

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
    _duration = mediaItem.duration ?? const Duration(milliseconds: 210000);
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
    _procCtrl.add(ProcessingState.completed);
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
    volumeHistory.add(volume);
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

class _StaticGuardrailEnv implements SolsticeGuardrailEnvironment {
  _StaticGuardrailEnv(this.health);

  SolsticeDeviceHealth health;

  @override
  Future<SolsticeDeviceHealth> readHealth() async => health;
}

class _FakeHttpAdapter implements HttpClientAdapter {
  _FakeHttpAdapter();

  int requests = 0;

  @override
  void close({bool force = false}) {}

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requests++;
    return ResponseBody.fromBytes(
      Uint8List.fromList(List<int>.filled(4096, 1)),
      200,
    );
  }
}

class _FakeSourceProvider implements AudioSourceProvider {
  _FakeSourceProvider(this._streamsById, {this.searchHits = const []});

  final Map<String, ResolvedStream> _streamsById;
  final List<Track> searchHits;
  int searchCalls = 0;
  final Map<String, int> resolveCalls = {};

  @override
  String get sourceKey => 'youtube';

  @override
  Future<List<Track>> search(
    String query, {
    int limit = 20,
    CancelToken? cancelToken,
  }) async {
    searchCalls++;
    return searchHits;
  }

  @override
  Future<ResolvedStream?> resolveStream(
    Track track, {
    required AudioQualityPreset quality,
    CancelToken? cancelToken,
  }) async {
    resolveCalls[track.id] = (resolveCalls[track.id] ?? 0) + 1;
    return _streamsById[track.id];
  }
}

class _StubSolsticeBackend implements SolsticeInferenceBackend {
  int beatCalls = 0;
  int vocalCalls = 0;

  @override
  String? get lastErrorCode => null;

  @override
  Future<({List<double> beatLogits, List<double> downbeatLogits})?>
  runBeatTracker(Float32List melFlat, int frames, int mels) async {
    beatCalls++;
    final beats = List<double>.filled(frames, -4.0);
    final downs = List<double>.filled(frames, -4.0);
    for (var i = 0; i < frames; i += 25) {
      beats[i] = 3.5;
      if ((i ~/ 25) % 4 == 0) downs[i] = 3.2;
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

class _TestCacheManager extends CacheManager {
  _TestCacheManager({
    required super.dio,
    required super.downloadsDao,
    required super.tracksDao,
    required super.settingsDao,
    required super.lrclibService,
    required super.resolveForDownload,
    required super.tempDirProvider,
    required super.docsDirProvider,
    required super.legacyTempDirProvider,
    required this.tempDir,
    super.vaultCrypto,
    super.isOfflineMode,
  }) : _offlineCheck = isOfflineMode ?? (() => false);

  final Directory tempDir;
  final bool Function() _offlineCheck;
  int scratchpadDownloadAttempts = 0;
  final Map<String, String> localAudioPaths = {};

  @override
  Future<void> prefetchTrack(Track track) async {}

  @override
  Future<SolsticeResolvedAudio?> resolveAudioForSolstice(
    Track track, {
    ResolvedStream? stream,
    String role = 'track',
    bool allowScratchpadDownload = false,
    Duration wallClockDeadline = const Duration(seconds: 12),
    void Function(SolsticeFetchTelemetry telemetry)? onFetchTelemetry,
    CancelToken? cancelToken,
  }) async {
    final existing = localAudioPaths[track.id];
    if (existing != null) {
      return SolsticeResolvedAudio(filePath: existing);
    }
    if (!allowScratchpadDownload || _offlineCheck()) {
      return null;
    }
    scratchpadDownloadAttempts++;
    final out = File(p.join(tempDir.path, '${role}_${track.id}.bin'));
    await out.writeAsBytes(Uint8List.fromList(List<int>.filled(2048, 7)));
    return SolsticeResolvedAudio(filePath: out.path, deleteAfterDecode: true);
  }

  @override
  Future<bool> hasLocalSolsticeAudio(
    Track track, {
    ResolvedStream? stream,
  }) async {
    if (localAudioPaths.containsKey(track.id)) return true;
    return super.hasLocalSolsticeAudio(track, stream: stream);
  }

  @override
  Future<void> sweepSolsticeScratchpad() async {}
}

AudioTelemetry _stubTelemetry(String tag) => AudioTelemetry(
  channel: EventChannel('com.melo.mobile/test_v124_$tag'),
  hasRecordAudioPermission: () async => false,
);

MeloVaultCrypto _stubVaultCrypto() => MeloVaultCrypto(
  inMemoryOverrideKey: Uint8List.fromList(List<int>.filled(32, 7)),
);

Track _track(
  String id, {
  int durationMs = 210000,
  String source = 'youtube',
  String? localPath,
}) {
  return Track(
    id: id,
    title: 'Title $id',
    artist: 'Artist $id',
    durationMs: durationMs,
    source: source,
    sourceId: id.replaceFirst('yt:', ''),
    localPath: localPath,
  );
}

/// Pure-Dart spy [MeloAudioHandler] for fast UI gesture widget tests without
/// background SQLite/channel blocking inside `FakeAsync`.
class _UiSpyAudioHandler extends Fake implements MeloAudioHandler {
  _UiSpyAudioHandler(this._tracks)
    : _currentTrackSubject = BehaviorSubject<Track?>.seeded(_tracks.first),
      _playbackSubject = BehaviorSubject<PlaybackState>.seeded(
        PlaybackState(
          playing: true,
          processingState: AudioProcessingState.ready,
          updatePosition: const Duration(seconds: 20),
        ),
      ),
      _positionCtrl = StreamController<Duration>.broadcast(),
      _durationCtrl = StreamController<Duration?>.broadcast(),
      _queueCtrl = StreamController<List<Track>>.broadcast(),
      _indexCtrl = StreamController<int>.broadcast();

  final List<Track> _tracks;
  int _index = 0;
  Duration _position = const Duration(seconds: 20);
  final Duration _duration = const Duration(seconds: 210);
  final BehaviorSubject<Track?> _currentTrackSubject;
  final BehaviorSubject<PlaybackState> _playbackSubject;
  final StreamController<Duration> _positionCtrl;
  final StreamController<Duration?> _durationCtrl;
  final StreamController<List<Track>> _queueCtrl;
  final StreamController<int> _indexCtrl;

  int skipNextCalls = 0;
  int skipPreviousCalls = 0;
  final List<Duration> seekCalls = [];

  @override
  BehaviorSubject<PlaybackState> get playbackState => _playbackSubject;

  @override
  Track? get currentTrack => _tracks[_index];

  @override
  Stream<Track?> get currentTrackStream => _currentTrackSubject.stream;

  @override
  List<Track> get queueTracks => _tracks;

  @override
  Stream<List<Track>> get queueTracksStream => _queueCtrl.stream;

  @override
  int get currentIndex => _index;

  @override
  Stream<int> get currentIndexStream => _indexCtrl.stream;

  Duration get position => _position;

  @override
  Stream<Duration> get positionStream => _positionCtrl.stream;

  Duration? get duration => _duration;

  @override
  Stream<Duration?> get durationStream => _durationCtrl.stream;

  @override
  SolsticeMixTelemetry? get currentSolsticeMixTelemetry => null;

  @override
  Stream<SolsticeMixTelemetry?> get solsticeMixTelemetryStream =>
      const Stream<SolsticeMixTelemetry?>.empty();

  @override
  Future<void> skipToNext() async {
    skipNextCalls++;
    if (_index + 1 < _tracks.length) {
      _index++;
      _currentTrackSubject.add(_tracks[_index]);
      _indexCtrl.add(_index);
    }
  }

  @override
  Future<void> skipToPrevious() async {
    skipPreviousCalls++;
    if (_index > 0) {
      _index--;
      _currentTrackSubject.add(_tracks[_index]);
      _indexCtrl.add(_index);
    }
  }

  @override
  Future<void> seek(Duration position) async {
    _position = position;
    seekCalls.add(position);
    _positionCtrl.add(position);
    _playbackSubject.add(
      _playbackSubject.value.copyWith(updatePosition: position),
    );
  }

  @override
  Future<void> play() async {
    _playbackSubject.add(_playbackSubject.value.copyWith(playing: true));
  }

  @override
  Future<void> pause() async {
    _playbackSubject.add(_playbackSubject.value.copyWith(playing: false));
  }

  @override
  Future<void> dispose() async {
    await _playbackSubject.close();
    await _currentTrackSubject.close();
    await _positionCtrl.close();
    await _durationCtrl.close();
    await _queueCtrl.close();
    await _indexCtrl.close();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    OfflineGuard.setActive(false);
  });

  tearDown(() {
    OfflineGuard.setActive(false);
  });

  group('Feature 1 — Solstice Battery, Thermal & Metered-Data Guardrails', () {
    test(
      'evaluateSolsticeGuardrail enforces battery/thermal/Wi-Fi rules with charging & 0-byte exceptions',
      () {
        expect(
          evaluateSolsticeGuardrail(
            health: const SolsticeDeviceHealth(batteryLevel: 12, isCharging: false),
            dataPolicy: SolsticeOnlineDataPolicy.always,
            bothTracksZeroData: true,
          ),
          'LOW_BATTERY',
        );
        expect(
          evaluateSolsticeGuardrail(
            health: const SolsticeDeviceHealth(batteryLevel: 12, isCharging: true),
            dataPolicy: SolsticeOnlineDataPolicy.always,
            bothTracksZeroData: false,
          ),
          isNull,
        );
        expect(
          evaluateSolsticeGuardrail(
            health: const SolsticeDeviceHealth(isPowerSaveMode: true),
            dataPolicy: SolsticeOnlineDataPolicy.always,
            bothTracksZeroData: true,
          ),
          'BATTERY_SAVER',
        );
        expect(
          evaluateSolsticeGuardrail(
            health: const SolsticeDeviceHealth(
              thermalStatus: SolsticeDeviceHealth.thermalStatusSevere,
            ),
            dataPolicy: SolsticeOnlineDataPolicy.always,
            bothTracksZeroData: true,
          ),
          'THERMAL_SEVERE',
        );
        expect(
          evaluateSolsticeGuardrail(
            health: const SolsticeDeviceHealth(isMeteredNetwork: true),
            dataPolicy: SolsticeOnlineDataPolicy.wifiOnly,
            bothTracksZeroData: false,
          ),
          'METERED_DATA_WIFI_ONLY',
        );
        expect(
          evaluateSolsticeGuardrail(
            health: const SolsticeDeviceHealth(isMeteredNetwork: true),
            dataPolicy: SolsticeOnlineDataPolicy.wifiOnly,
            bothTracksZeroData: true,
          ),
          isNull,
        );
      },
    );

    test(
      'MeloAudioHandler steps down cleanly on Wi-Fi Only metered online tracks and allows local 0-byte tracks',
      () async {
        SharedPreferences.setMockInitialValues({});
        final tempDir = await Directory.systemTemp.createTemp('melo_guardrail_');
        addTearDown(() async {
          if (tempDir.existsSync()) await tempDir.delete(recursive: true);
        });
        final db = AppDatabase(NativeDatabase.memory());
        addTearDown(db.close);

        final trackA = _track('yt:ga');
        final trackB = _track('yt:gb');
        final localA = File(p.join(tempDir.path, 'localA.m4a'));
        final localB = File(p.join(tempDir.path, 'localB.m4a'));
        await localA.writeAsBytes(Uint8List.fromList([1, 2, 3, 4]));
        await localB.writeAsBytes(Uint8List.fromList([5, 6, 7, 8]));
        final localTrackA = _track(
          'local:a',
          source: 'local',
          localPath: localA.path,
        );
        final localTrackB = _track(
          'local:b',
          source: 'local',
          localPath: localB.path,
        );
        await db.tracksDao.upsertTracks([trackA, trackB, localTrackA, localTrackB]);

        final dio = Dio()..httpClientAdapter = _FakeHttpAdapter();
        final provider = _FakeSourceProvider({
          'yt:ga': const ResolvedStream(
            uri: 'https://example.invalid/ga.m4a',
            isLocal: false,
            source: 'youtube',
            bitrateKbps: 128,
            format: 'm4a',
          ),
          'yt:gb': const ResolvedStream(
            uri: 'https://example.invalid/gb.m4a',
            isLocal: false,
            source: 'youtube',
            bitrateKbps: 128,
            format: 'm4a',
          ),
          'local:a': ResolvedStream(
            uri: Uri.file(localA.path).toString(),
            isLocal: true,
            source: 'local',
            bitrateKbps: 1411,
            format: 'm4a',
          ),
          'local:b': ResolvedStream(
            uri: Uri.file(localB.path).toString(),
            isLocal: true,
            source: 'local',
            bitrateKbps: 1411,
            format: 'm4a',
          ),
        });

        final resolver = StreamResolver(
          providers: [provider],
          tracksDao: db.tracksDao,
          downloadsDao: db.downloadsDao,
          settingsDao: db.settingsDao,
        );
        final cache = _TestCacheManager(
          dio: dio,
          downloadsDao: db.downloadsDao,
          tracksDao: db.tracksDao,
          settingsDao: db.settingsDao,
          lrclibService: LrclibService(dio: dio, lyricsDao: db.lyricsDao),
          resolveForDownload: (_, {qualityOverride, forceRefresh = false, excludedSources = const <String>{}, cancelToken}) async => null,
          tempDirProvider: () async => tempDir,
          docsDirProvider: () async => tempDir,
          legacyTempDirProvider: () async => tempDir,
          vaultCrypto: _stubVaultCrypto(),
          tempDir: tempDir,
        );
        addTearDown(cache.dispose);

        final backend = _StubSolsticeBackend();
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
          scratchpadSweeper: () async {},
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

        final env = _StaticGuardrailEnv(
          const SolsticeDeviceHealth(batteryLevel: 10, isCharging: false),
        );
        final primary = _TestAudioDeck();
        final secondary = _TestAudioDeck();
        final handler = MeloAudioHandler(
          player: primary,
          secondaryPlayer: secondary,
          streamResolver: resolver,
          cacheManager: cache,
          tracksDao: db.tracksDao,
          libraryDao: db.libraryDao,
          sponsorBlockService: SponsorBlockService(
            dio: dio,
            settingsDao: db.settingsDao,
          ),
          audioTelemetry: _stubTelemetry('f1'),
          audioSessionSetup: _StubAudioSessionSetup(),
          playbackSessionStore: _MemorySessionStore(),
          solsticeEngine: engine,
          guardrailEnvironment: env,
          initialSolsticeOnlineDataPolicy: SolsticeOnlineDataPolicy.wifiOnly,
          solsticeWarmupLeadPosition: const Duration(milliseconds: 50),
        );
        addTearDown(handler.dispose);

        await handler.setTransitionPreferences(
          const TransitionPreferences(mode: TransitionMode.solstice),
        );
        await handler.playQueue([trackA, trackB]);
        primary.emitPosition(const Duration(seconds: 5));
        for (var i = 0;
            i < 25 &&
                handler.currentSolsticeStatus.state !=
                    SolsticeStatusState.fallback;
            i++) {
          await Future<void>.delayed(const Duration(milliseconds: 25));
        }

        expect(cache.scratchpadDownloadAttempts, 0);
        expect(handler.currentSolsticeStatus.state, SolsticeStatusState.fallback);
        expect(handler.solsticeDiagnosticSummary, contains('LOW_BATTERY'));

        // Switch to healthy metered Wi-Fi Only -> still skips online download
        env.health = const SolsticeDeviceHealth(
          batteryLevel: 85,
          isMeteredNetwork: true,
        );
        await handler.skipToNext();
        await Future<void>.delayed(const Duration(milliseconds: 40));
        expect(cache.scratchpadDownloadAttempts, 0);

        // Same metered Wi-Fi Only with two local 0-byte tracks -> Smart 0-Byte Exception runs!
        cache.localAudioPaths['local:a'] = localA.path;
        cache.localAudioPaths['local:b'] = localB.path;
        await handler.playQueue([localTrackA, localTrackB]);
        primary.emitPosition(const Duration(seconds: 5));
        await Future<void>.delayed(const Duration(milliseconds: 160));

        expect(backend.beatCalls, greaterThan(0));
        expect(cache.scratchpadDownloadAttempts, 0);
      },
    );
  });

  group('Feature 2 — Offline Mode & Auto Network-Loss Debounce', () {
    test(
      'OfflineModeController debounces 3s loss, recovers when online, and respects manual override',
      () async {
        final db = AppDatabase(NativeDatabase.memory());
        addTearDown(db.close);
        final netCtrl = StreamController<bool>.broadcast();
        addTearDown(netCtrl.close);
        final ctrl = OfflineModeController(
          settingsDao: db.settingsDao,
          validatedInternetStream: netCtrl.stream,
          lossDebounce: const Duration(milliseconds: 120),
        );
        addTearDown(ctrl.dispose);

        // Brief blip < 120ms does NOT flip autoOfflineMode
        netCtrl.add(false);
        await Future<void>.delayed(const Duration(milliseconds: 40));
        expect(ctrl.state.autoOfflineMode, isFalse);
        netCtrl.add(true);
        await Future<void>.delayed(const Duration(milliseconds: 140));
        expect(ctrl.state.effectiveOfflineMode, isFalse);
        expect(OfflineGuard.isActive, isFalse);

        // Sustained network loss flips autoOfflineMode
        netCtrl.add(false);
        await Future<void>.delayed(const Duration(milliseconds: 160));
        expect(ctrl.state.autoOfflineMode, isTrue);
        expect(ctrl.state.effectiveOfflineMode, isTrue);
        expect(OfflineGuard.isActive, isTrue);

        // Network returns -> autoOfflineMode clears cleanly
        netCtrl.add(true);
        await Future<void>.delayed(const Duration(milliseconds: 20));
        expect(ctrl.state.autoOfflineMode, isFalse);
        expect(ctrl.state.effectiveOfflineMode, isFalse);

        // Manual override keeps effectiveOfflineMode true even while online
        await ctrl.setManualOffline(true);
        expect(ctrl.state.manualOfflineMode, isTrue);
        expect(ctrl.state.effectiveOfflineMode, isTrue);
        expect(OfflineGuard.isActive, isTrue);
      },
    );

    test(
      'Offline search/lyrics suppress remote HTTP, active online track stays alive, skipToNext skips unplayable tracks',
      () async {
        SharedPreferences.setMockInitialValues({});
        final tempDir = await Directory.systemTemp.createTemp('melo_off_');
        addTearDown(() async {
          if (tempDir.existsSync()) await tempDir.delete(recursive: true);
        });
        final db = AppDatabase(NativeDatabase.memory());
        addTearDown(db.close);

        final offlineTrackFile = File(p.join(tempDir.path, 'saved.m4a'));
        await offlineTrackFile.writeAsBytes(Uint8List.fromList([1, 2, 3, 4]));

        final onlineA = _track('yt:on_a');
        final onlineUnplayable = _track('yt:on_b');
        final downloadedC = _track('yt:dl_c');
        await db.tracksDao.upsertTracks([onlineA, onlineUnplayable, downloadedC]);
        await db.downloadsDao.upsertDownload(
          DownloadItem(
            trackId: downloadedC.id,
            filePath: offlineTrackFile.path,
            format: 'm4a',
            sizeBytes: 4,
            status: DownloadStatus.completed,
            progress: 1.0,
            downloadedAt: DateTime(2026),
          ),
        );

        final fakeHttp = _FakeHttpAdapter();
        final dio = Dio()..httpClientAdapter = fakeHttp;
        final provider = _FakeSourceProvider(
          {
            'yt:on_a': const ResolvedStream(
              uri: 'https://example.invalid/a.m4a',
              isLocal: false,
              source: 'youtube',
              bitrateKbps: 128,
              format: 'm4a',
            ),
          },
          searchHits: [_track('yt:remote_hit')],
        );
        var offlineFlag = true;
        final resolver = StreamResolver(
          providers: [provider],
          tracksDao: db.tracksDao,
          downloadsDao: db.downloadsDao,
          settingsDao: db.settingsDao,
          isOfflineMode: () => offlineFlag,
        );
        final lrclib = LrclibService(
          dio: dio,
          lyricsDao: db.lyricsDao,
          isOfflineMode: () => offlineFlag,
        );

        // Search while offline returns local downloaded match & hits 0 providers
        final offlineSearch = await resolver.searchAll('Title yt:dl_c');
        expect(provider.searchCalls, 0);
        expect(offlineSearch.map((t) => t.id), contains(downloadedC.id));
        expect(await lrclib.getLyrics(onlineA), isNull);
        expect(fakeHttp.requests, 0);

        // Start online first, then flip offline mid-song -> active deck stays alive
        offlineFlag = false;
        final primary = _TestAudioDeck();
        final secondary = _TestAudioDeck();
        final cache = _TestCacheManager(
          dio: dio,
          downloadsDao: db.downloadsDao,
          tracksDao: db.tracksDao,
          settingsDao: db.settingsDao,
          lrclibService: lrclib,
          resolveForDownload: (_, {qualityOverride, forceRefresh = false, excludedSources = const <String>{}, cancelToken}) async => null,
          tempDirProvider: () async => tempDir,
          docsDirProvider: () async => tempDir,
          legacyTempDirProvider: () async => tempDir,
          vaultCrypto: _stubVaultCrypto(),
          tempDir: tempDir,
          isOfflineMode: () => offlineFlag,
        );
        addTearDown(cache.dispose);

        final handler = MeloAudioHandler(
          player: primary,
          secondaryPlayer: secondary,
          streamResolver: resolver,
          cacheManager: cache,
          tracksDao: db.tracksDao,
          libraryDao: db.libraryDao,
          sponsorBlockService: SponsorBlockService(
            dio: dio,
            settingsDao: db.settingsDao,
          ),
          audioTelemetry: _stubTelemetry('f2'),
          audioSessionSetup: _StubAudioSessionSetup(),
          playbackSessionStore: _MemorySessionStore(),
          isOfflineMode: () => offlineFlag,
        );
        addTearDown(handler.dispose);

        await handler.playQueue([onlineA, onlineUnplayable, downloadedC]);
        expect(handler.currentTrack?.id, onlineA.id);
        expect(primary.playing, isTrue);

        // Flip offline while onlineA plays -> stays playing without error
        offlineFlag = true;
        expect(primary.playing, isTrue);
        expect(handler.playbackState.value.playing, isTrue);

        // Advancing skips onlineUnplayable and lands on downloadedC
        await handler.skipToNext();
        expect(handler.currentTrack?.id, downloadedC.id);

        // Exhaustion notice when no downloaded tracks remain
        await handler.playQueue([downloadedC, onlineUnplayable]);
        final noticeFuture = handler.noticeStream.firstWhere(
          (msg) => msg == 'No downloaded tracks left in queue',
        );
        await handler.skipToNext();
        await noticeFuture;
      },
    );

    testWidgets(
      'OfflineStatusBanner shows Go Online for manual mode and hides on tap',
      (tester) async {
        final db = AppDatabase(NativeDatabase.memory());
        final ctrl = OfflineModeController(
          settingsDao: db.settingsDao,
          validatedInternetStream: Stream<bool>.value(true),
        );
        await tester.runAsync(() async {
          await ctrl.setManualOffline(true);
        });

        try {
          await tester.pumpWidget(
            ProviderScope(
              overrides: [
                appDatabaseProvider.overrideWithValue(db),
                settingsDaoProvider.overrideWithValue(db.settingsDao),
                offlineModeProvider.overrideWith((_) => ctrl),
              ],
              child: const MaterialApp(
                home: Scaffold(body: OfflineStatusBanner()),
              ),
            ),
          );
          await tester.pump(const Duration(milliseconds: 50));

          expect(find.byKey(const Key('offline_status_banner')), findsOneWidget);
          expect(find.text('Offline Mode · Showing Downloads'), findsOneWidget);
          expect(find.byKey(const Key('offline_go_online_button')), findsOneWidget);

          await tester.tap(find.byKey(const Key('offline_go_online_button')));
          await tester.pump(const Duration(milliseconds: 50));
          expect(ctrl.state.manualOfflineMode, isFalse);
          expect(find.byKey(const Key('offline_status_banner')), findsNothing);
        } finally {
          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pump();
          await tester.runAsync(() async {
            await db.close();
          });
        }
      },
    );
  });

  group('Feature 3 — Transition-Aware Sleep Timer', () {
    test(
      'Timed sleep timer fades _sleepFadeMultiplier 1->0 and seek/addMinutes/cancel/EoT restore cleanly',
      () async {
        SharedPreferences.setMockInitialValues({});
        final tempDir = await Directory.systemTemp.createTemp('melo_sleep_');
        addTearDown(() async {
          if (tempDir.existsSync()) await tempDir.delete(recursive: true);
        });
        final db = AppDatabase(NativeDatabase.memory());
        addTearDown(db.close);

        final trackA = _track('yt:sleep_a');
        final trackB = _track('yt:sleep_b');
        await db.tracksDao.upsertTracks([trackA, trackB]);

        final dio = Dio()..httpClientAdapter = _FakeHttpAdapter();
        final provider = _FakeSourceProvider({
          'yt:sleep_a': const ResolvedStream(
            uri: 'https://example.invalid/sa.m4a',
            isLocal: false,
            source: 'youtube',
            bitrateKbps: 128,
            format: 'm4a',
          ),
          'yt:sleep_b': const ResolvedStream(
            uri: 'https://example.invalid/sb.m4a',
            isLocal: false,
            source: 'youtube',
            bitrateKbps: 128,
            format: 'm4a',
          ),
        });
        final primary = _TestAudioDeck();
        final secondary = _TestAudioDeck();
        final resolver = StreamResolver(
          providers: [provider],
          tracksDao: db.tracksDao,
          downloadsDao: db.downloadsDao,
          settingsDao: db.settingsDao,
        );
        final cache = _TestCacheManager(
          dio: dio,
          downloadsDao: db.downloadsDao,
          tracksDao: db.tracksDao,
          settingsDao: db.settingsDao,
          lrclibService: LrclibService(dio: dio, lyricsDao: db.lyricsDao),
          resolveForDownload: (_, {qualityOverride, forceRefresh = false, excludedSources = const <String>{}, cancelToken}) async => null,
          tempDirProvider: () async => tempDir,
          docsDirProvider: () async => tempDir,
          legacyTempDirProvider: () async => tempDir,
          vaultCrypto: _stubVaultCrypto(),
          tempDir: tempDir,
        );
        addTearDown(cache.dispose);

        final handler = MeloAudioHandler(
          player: primary,
          secondaryPlayer: secondary,
          streamResolver: resolver,
          cacheManager: cache,
          tracksDao: db.tracksDao,
          libraryDao: db.libraryDao,
          sponsorBlockService: SponsorBlockService(
            dio: dio,
            settingsDao: db.settingsDao,
          ),
          audioTelemetry: _stubTelemetry('f3'),
          audioSessionSetup: _StubAudioSessionSetup(),
          playbackSessionStore: _MemorySessionStore(),
        );
        addTearDown(handler.dispose);

        await handler.playQueue([trackA, trackB]);
        handler.startSleepTimerSeconds(4, fadeOutSeconds: 4);
        await Future<void>.delayed(const Duration(milliseconds: 1600));
        expect(handler.sleepFadeMultiplierForTesting, lessThan(1.0));
        expect(primary.volume, lessThan(1.0));

        // Interrupting mid-fade with seek restores full volume immediately
        await handler.seek(const Duration(seconds: 10));
        expect(handler.sleepFadeMultiplierForTesting, 1.0);
        expect(primary.volume, 1.0);

        // Timed fade completion pauses cleanly and restores multiplier to 1.0
        handler.startSleepTimerSeconds(1, fadeOutSeconds: 1);
        await Future<void>.delayed(const Duration(milliseconds: 1400));
        expect(primary.playing, isFalse);
        expect(handler.sleepFadeMultiplierForTesting, 1.0);
        expect(primary.volume, 1.0);

        // Mid-fade addSleepTimerMinutes + cancelSleepTimer restore cleanly
        await handler.play();
        handler.startSleepTimerSeconds(3, fadeOutSeconds: 3);
        await Future<void>.delayed(const Duration(milliseconds: 900));
        handler.addSleepTimerMinutes(5);
        expect(handler.sleepFadeMultiplierForTesting, 1.0);
        await handler.cancelSleepTimer();
        expect(handler.sleepFadeMultiplierForTesting, 1.0);

        // End of Track mode plays current song cleanly to completion without waking Track B
        final loadsBeforeEot = primary.loadCalls + secondary.loadCalls;
        handler.startSleepEndOfTrack(remainingTrackSeconds: 30);
        primary.emitCompleted();
        await Future<void>.delayed(const Duration(milliseconds: 120));
        expect(primary.playing, isFalse);
        expect(handler.sleepFadeMultiplierForTesting, 1.0);
        expect(primary.loadCalls + secondary.loadCalls, loadsBeforeEot);
      },
    );
  });

  group('Feature 4 — Subtle Monochrome Mix Telemetry', () {
    testWidgets(
      'QueueSheetView shows monochrome bridge only when active and next track match telemetry; DesktopProgressBar renders mixTriggerFraction',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        late Directory tempDir;
        late AppDatabase db;
        late Dio dio;
        late _TestCacheManager cache;
        late MeloAudioHandler handler;
        final trackA = _track('yt:mix_a', durationMs: 200000);
        final trackB = _track('yt:mix_b', durationMs: 180000);
        final trackC = _track('yt:mix_c', durationMs: 180000);

        await tester.runAsync(() async {
          tempDir = await Directory.systemTemp.createTemp('melo_telem_');
          db = AppDatabase(NativeDatabase.memory());
          dio = Dio()..httpClientAdapter = _FakeHttpAdapter();
          final primary = _TestAudioDeck();
          final resolver = StreamResolver(
            providers: [
              _FakeSourceProvider({
                'yt:mix_a': const ResolvedStream(
                  uri: 'https://example.invalid/ma.m4a',
                  isLocal: false,
                  source: 'youtube',
                  bitrateKbps: 128,
                  format: 'm4a',
                ),
                'yt:mix_b': const ResolvedStream(
                  uri: 'https://example.invalid/mb.m4a',
                  isLocal: false,
                  source: 'youtube',
                  bitrateKbps: 128,
                  format: 'm4a',
                ),
                'yt:mix_c': const ResolvedStream(
                  uri: 'https://example.invalid/mc.m4a',
                  isLocal: false,
                  source: 'youtube',
                  bitrateKbps: 128,
                  format: 'm4a',
                ),
              }),
            ],
            tracksDao: db.tracksDao,
            downloadsDao: db.downloadsDao,
            settingsDao: db.settingsDao,
          );
          cache = _TestCacheManager(
            dio: dio,
            downloadsDao: db.downloadsDao,
            tracksDao: db.tracksDao,
            settingsDao: db.settingsDao,
            lrclibService: LrclibService(dio: dio, lyricsDao: db.lyricsDao),
            resolveForDownload: (_, {qualityOverride, forceRefresh = false, excludedSources = const <String>{}, cancelToken}) async => null,
            tempDirProvider: () async => tempDir,
            docsDirProvider: () async => tempDir,
            legacyTempDirProvider: () async => tempDir,
            vaultCrypto: _stubVaultCrypto(),
            tempDir: tempDir,
          );
          handler = MeloAudioHandler(
            player: primary,
            streamResolver: resolver,
            cacheManager: cache,
            tracksDao: db.tracksDao,
            libraryDao: db.libraryDao,
            sponsorBlockService: SponsorBlockService(
              dio: dio,
              settingsDao: db.settingsDao,
            ),
            audioTelemetry: _stubTelemetry('f4'),
            audioSessionSetup: _StubAudioSessionSetup(),
            playbackSessionStore: _MemorySessionStore(),
          );
        });

        final telemetryCtrl = StreamController<SolsticeMixTelemetry?>.broadcast();
        final queueCtrl = StreamController<List<Track>>.broadcast();
        final currentTrackCtrl = StreamController<Track?>.broadcast();

        try {
          await tester.pumpWidget(
            ProviderScope(
              overrides: [
                appDatabaseProvider.overrideWithValue(db),
                settingsDaoProvider.overrideWithValue(db.settingsDao),
                libraryDaoProvider.overrideWithValue(db.libraryDao),
                tracksDaoProvider.overrideWithValue(db.tracksDao),
                downloadsDaoProvider.overrideWithValue(db.downloadsDao),
                sharedDioProvider.overrideWithValue(dio),
                audioHandlerProvider.overrideWithValue(handler),
                upgradedTrackArtworkProvider.overrideWith((ref, track) => null),
                currentExtractedPaletteProvider.overrideWith(
                  (ref) async => ExtractedPalette.monochrome,
                ),
                playlistsStreamProvider.overrideWith((_) => Stream.value(const [])),
                downloadsListProvider.overrideWith((_) => Stream.value(const [])),
                completedDownloadIdsProvider.overrideWith((ref) => const <String>{}),
                favoriteTrackIdsProvider.overrideWith((ref) => const <String>{}),
                currentTrackProvider.overrideWith((_) => currentTrackCtrl.stream),
                queueProvider.overrideWith((_) => queueCtrl.stream),
                currentIndexProvider.overrideWith((_) => Stream.value(0)),
                autoplayFlagsProvider.overrideWith(
                  (_) => Stream.value(const [false, false]),
                ),
                autoplayEnabledProvider.overrideWith((_) => Stream.value(true)),
                radioSessionProvider.overrideWith((_) => Stream.value(null)),
                activeSolsticeMixTelemetryProvider.overrideWith(
                  (ref) => telemetryCtrl.stream,
                ),
              ],
              child: MaterialApp(
                home: Scaffold(
                  body: Column(
                    children: [
                      Expanded(child: QueueSheetView(onClose: () {})),
                      DesktopProgressBar(
                        position: const Duration(seconds: 30),
                        duration: const Duration(seconds: 200),
                        mixTriggerFraction: 0.85,
                        onSeek: (_) {},
                      ),
                    ],
                  ),
                ),
              ),
            ),
          );

          currentTrackCtrl.add(trackA);
          queueCtrl.add([trackA, trackB]);
          telemetryCtrl.add(
            const SolsticeMixTelemetry(
              trackAId: 'yt:mix_a',
              trackBId: 'yt:mix_b',
              generation: 1,
              triggerPositionMs: 170000,
              overlapDurationSec: 12,
              compactBadgeLabel: 'Solstice · Beat Lock · 12s',
            ),
          );
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 240));

          expect(find.byKey(const Key('queue_solstice_mix_bridge')), findsOneWidget);
          expect(find.text('Solstice · Beat Lock · 12s'), findsOneWidget);

          // Next track mismatch hides bridge
          queueCtrl.add([trackA, trackC]);
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 240));
          expect(find.byKey(const Key('queue_solstice_mix_bridge')), findsNothing);
        } finally {
          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pump();
          await tester.runAsync(() async {
            await Future<void>.delayed(const Duration(milliseconds: 50));
            await telemetryCtrl.close();
            await queueCtrl.close();
            await currentTrackCtrl.close();
            await handler.dispose();
            await cache.dispose();
            await db.close();
            dio.close(force: true);
            if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
          });
        }
      },
    );
  });

  group('Feature 5 — Gestural Ergonomics & Micro-Haptics', () {
    testWidgets(
      'SwipeableTrackTile fires Play Next on right swipe, Add to Queue on left swipe, and cancels short drags',
      (tester) async {
        var playNextCount = 0;
        var enqueueCount = 0;

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SizedBox(
                width: 300,
                child: SwipeableTrackTile(
                  onPlayNext: () => playNextCount++,
                  onEnqueue: () => enqueueCount++,
                  child: const ListTile(title: Text('Swipeable Song')),
                ),
              ),
            ),
          ),
        );

        // Short drag < 24% does nothing
        await tester.drag(find.text('Swipeable Song'), const Offset(30, 0));
        await tester.pump(const Duration(milliseconds: 280));
        expect(playNextCount, 0);
        expect(enqueueCount, 0);

        // Right drag >= 24% calls Play Next
        await tester.drag(find.text('Swipeable Song'), const Offset(140, 0));
        await tester.pump(const Duration(milliseconds: 280));
        expect(playNextCount, 1);
        expect(enqueueCount, 0);

        // Left drag >= 24% calls Add to Queue
        await tester.drag(find.text('Swipeable Song'), const Offset(-140, 0));
        await tester.pump(const Duration(milliseconds: 280));
        expect(enqueueCount, 1);
      },
    );

    test(
      'GramophoneScrubHaptics enforces >= 1500ms delta AND >= 75ms interval',
      () {
        var now = DateTime(2026, 1, 1, 12, 0, 0);
        final haptics = GramophoneScrubHaptics(clock: () => now, onTriggerHaptic: () {});

        // First detent fires cleanly
        expect(haptics.maybeTick(seekMs: 10000), isTrue);
        // Same wall time -> blocked even if seek delta large
        expect(haptics.maybeTick(seekMs: 20000), isFalse);

        // Advance >= 75ms, small seek delta -> blocked
        now = now.add(const Duration(milliseconds: 90));
        expect(haptics.maybeTick(seekMs: 10800), isFalse);

        // Advance >= 75ms AND >= 1500ms delta -> fires!
        expect(haptics.maybeTick(seekMs: 12000), isTrue);
        expect(haptics.triggerCount, 2);
      },
    );

    testWidgets(
      'MiniPlayer skips on horizontal swipe and springs back when short',
      (tester) async {
        final trackA = _track('yt:mp_a');
        final trackB = _track('yt:mp_b');
        final handler = _UiSpyAudioHandler([trackA, trackB]);
        addTearDown(handler.dispose);

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              audioHandlerProvider.overrideWithValue(handler),
              currentTrackProvider.overrideWith((_) => handler.currentTrackStream),
              playbackStateProvider.overrideWith((_) => handler.playbackState.stream),
              positionStreamProvider.overrideWith(
                (_) => Stream.value(const Duration(seconds: 20)),
              ),
              durationStreamProvider.overrideWith(
                (_) => Stream.value(const Duration(seconds: 210)),
              ),
              queueProvider.overrideWith((_) => Stream.value([trackA, trackB])),
              currentIndexProvider.overrideWith((_) => Stream.value(0)),
              upgradedTrackArtworkProvider.overrideWith((ref, track) => null),
              currentExtractedPaletteProvider.overrideWith(
                (ref) async => ExtractedPalette.monochrome,
              ),
              favoriteTrackIdsProvider.overrideWith((ref) => const <String>{}),
              completedDownloadIdsProvider.overrideWith((ref) => const <String>{}),
            ],
            child: const MaterialApp(
              home: Scaffold(
                body: Align(
                  alignment: Alignment.bottomCenter,
                  child: MiniPlayer(),
                ),
              ),
            ),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 80));

        // Short swipe stays on trackA
        await tester.drag(
          find.byKey(const Key('mini_player_gesture')),
          const Offset(-20, 0),
        );
        await tester.pump(const Duration(milliseconds: 220));
        expect(handler.currentTrack?.id, trackA.id);
        expect(handler.skipNextCalls, 0);

        // Full left swipe skips to trackB
        await tester.drag(
          find.byKey(const Key('mini_player_gesture')),
          const Offset(-140, 0),
        );
        await tester.pump(const Duration(milliseconds: 120));
        expect(handler.skipNextCalls, 1);
        expect(handler.currentTrack?.id, trackB.id);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(milliseconds: 40));
      },
    );

    testWidgets(
      'NowPlayingScreen limits horizontal swipe to Cover mode, keeps Gramophone interactive scrubbing, and dismisses on pull-down',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        late AppDatabase db;
        await tester.runAsync(() async {
          db = AppDatabase(NativeDatabase.memory());
        });
        final trackA = _track('yt:np_a');
        final trackB = _track('yt:np_b');
        final handler = _UiSpyAudioHandler([trackA, trackB]);
        final artNotifier = NowPlayingArtworkModeNotifier(db.settingsDao);
        await artNotifier.setMode(NowPlayingArtworkMode.cover);

        try {
          await tester.pumpWidget(
            ProviderScope(
              overrides: [
                appDatabaseProvider.overrideWithValue(db),
                settingsDaoProvider.overrideWithValue(db.settingsDao),
                libraryDaoProvider.overrideWithValue(db.libraryDao),
                tracksDaoProvider.overrideWithValue(db.tracksDao),
                lyricsDaoProvider.overrideWithValue(db.lyricsDao),
                downloadsDaoProvider.overrideWithValue(db.downloadsDao),
                audioHandlerProvider.overrideWithValue(handler),
                nowPlayingArtworkModeProvider.overrideWith((_) => artNotifier),
                currentTrackProvider.overrideWith((_) => handler.currentTrackStream),
                playbackStateProvider.overrideWith((_) => handler.playbackState.stream),
                positionStreamProvider.overrideWith(
                  (_) => Stream.value(const Duration(seconds: 20)),
                ),
                durationStreamProvider.overrideWith(
                  (_) => Stream.value(const Duration(seconds: 210)),
                ),
                repeatModeProvider.overrideWith((_) => Stream.value(MeloRepeatMode.off)),
                shuffleEnabledProvider.overrideWith((_) => Stream.value(false)),
                upgradedTrackArtworkProvider.overrideWith((ref, track) => null),
                currentExtractedPaletteProvider.overrideWith(
                  (ref) async => ExtractedPalette.monochrome,
                ),
                currentCoverAccentProvider.overrideWith((ref) async => Colors.white),
                currentCoverPaletteProvider.overrideWith(
                  (ref) async => const [Colors.white],
                ),
                currentResolvedStreamProvider.overrideWith(
                  (_) => Stream.value(null),
                ),
                currentLyricsProvider.overrideWith((ref) async => null),
                favoriteTrackIdsProvider.overrideWith((ref) => const <String>{}),
                completedDownloadIdsProvider.overrideWith((ref) => const <String>{}),
                activeSolsticeMixTelemetryProvider.overrideWith(
                  (_) => Stream.value(null),
                ),
                sleepTimerProvider.overrideWith(
                  (_) => SleepTimerController(
                    onPausePlayback: () async {},
                    onSetVolume: (_) async {},
                    onReadVolume: () => 1.0,
                  ),
                ),
              ],
              child: MaterialApp(
                home: Builder(
                  builder: (context) => Scaffold(
                    body: Center(
                      child: ElevatedButton(
                        onPressed: () => unawaited(showNowPlayingScreen(context)),
                        child: const Text('Open'),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          );

          await tester.tap(find.text('Open'));
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 350));

          // Cover mode exposes artwork swipe & left swipe skips trackA -> trackB
          expect(find.byKey(const Key('now_playing_artwork_swipe')), findsOneWidget);
          await tester.drag(
            find.byKey(const Key('now_playing_artwork_swipe')),
            const Offset(-160, 0),
          );
          await tester.pump(const Duration(milliseconds: 120));
          expect(handler.skipNextCalls, 1);
          expect(handler.currentTrack?.id, trackB.id);

          // Switch to Gramophone mode -> artwork swipe wrapper absent, turntable accepts scrub
          await artNotifier.setMode(NowPlayingArtworkMode.gramophone);
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 300));
          expect(find.byKey(const Key('now_playing_artwork_swipe')), findsNothing);
          expect(find.byType(GramophoneTurntable), findsOneWidget);

          final posBefore = handler.position;
          await tester.drag(
            find.byType(GramophoneTurntable),
            const Offset(80, 0),
          );
          await tester.pump(const Duration(milliseconds: 120));
          expect(handler.seekCalls, isNotEmpty);
          expect(handler.position, greaterThan(posBefore));

          // Continuous pull-down > 110px pops Now Playing screen
          await tester.drag(
            find.byKey(const Key('now_playing_body_pull_down')),
            const Offset(0, 180),
          );
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 380));
          expect(find.byKey(const Key('now_playing_body_pull_down')), findsNothing);
        } finally {
          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pump();
          await handler.dispose();
          await tester.runAsync(() async {
            await db.close();
          });
        }
      },
    );
  });
}
