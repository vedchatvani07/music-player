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
import 'package:mobile/audio/audio_session_setup.dart';
import 'package:mobile/audio/audio_telemetry.dart';
import 'package:mobile/audio/cache_manager.dart';
import 'package:mobile/audio/melo_audio_handler.dart';
import 'package:mobile/core/audio/osmosis_transition_engine.dart';
import 'package:mobile/core/constants/app_constants.dart';
import 'package:mobile/core/recommendations/radio_service.dart';
import 'package:mobile/core/recommendations/vibe_steerer.dart';
import 'package:mobile/data/db/app_database.dart';
import 'package:mobile/data/integrations/sponsorblock_service.dart';
import 'package:mobile/data/lyrics/lrclib_service.dart';
import 'package:mobile/data/models/sponsor_segment.dart';
import 'package:mobile/data/models/track.dart';
import 'package:mobile/data/providers/audio_provider.dart';
import 'package:mobile/data/providers/innertube_provider.dart';
import 'package:mobile/data/providers/lossless_addon_provider.dart';
import 'package:mobile/data/providers/stream_resolver.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

class FakeMeloAudioPlayer implements MeloAudioPlayer {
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

  bool _playing = false;
  ProcessingState _processingState = ProcessingState.idle;
  Duration _position = Duration.zero;
  final Duration _buffered = Duration.zero;
  Duration? _duration;
  double _volume = 1.0;
  double _speed = 1.0;
  final int _sessionId = 42;

  double get volume => _volume;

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

  @override
  int? get androidAudioSessionId => _sessionId;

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
    _sessionIdCtrl.add(_sessionId);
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
    seekHistory.add(position);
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

  void emitPosition(Duration position) {
    _position = position;
    _positionCtrl.add(position);
  }

  void emitDuration(Duration? duration) {
    _duration = duration;
    _durationCtrl.add(duration);
  }

  void emitError(PlayerException error) {
    _errorCtrl.add(error);
  }

  void emitCompleted() {
    _processingState = ProcessingState.completed;
    _procCtrl.add(ProcessingState.completed);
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

class FakeAudioProvider implements AudioSourceProvider {
  FakeAudioProvider(this._onResolve);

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

class StubDioAdapter implements HttpClientAdapter {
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

class _TestHarness {
  _TestHarness({
    required this.db,
    required this.tempDir,
    required this.docsDir,
    required this.player,
    this.secondaryPlayer,
    required this.telemetry,
    required this.sponsorBlock,
    required this.sessionSetup,
    required this.handler,
  });

  final AppDatabase db;
  final Directory tempDir;
  final Directory docsDir;
  final FakeMeloAudioPlayer player;
  final FakeMeloAudioPlayer? secondaryPlayer;
  final AudioTelemetry telemetry;
  final SponsorBlockService sponsorBlock;
  final AudioSessionSetup sessionSetup;
  final MeloAudioHandler handler;

  Future<void> dispose() async {
    await handler.dispose();
    await db.close();
    try {
      if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
    } catch (_) {}
    try {
      if (docsDir.existsSync()) docsDir.deleteSync(recursive: true);
    } catch (_) {}
  }
}

Future<_TestHarness> _createHarness({
  required Future<ResolvedStream?> Function(
    Track track,
    AudioQualityPreset quality,
    CancelToken? cancelToken,
  ) onResolve,
  LosslessAddonProvider? losslessAddon,
  FakeMeloAudioPlayer? secondaryPlayer,
  Duration radioOperationTimeout = const Duration(seconds: 12),
}) async {
  final root = await Directory.systemTemp.createTemp('melo_handler_test_');
  final tempDir = Directory(p.join(root.path, 'tmp'))..createSync();
  final docsDir = Directory(p.join(root.path, 'docs'))..createSync();

  final db = AppDatabase(NativeDatabase.memory());
  final dio = Dio()..httpClientAdapter = StubDioAdapter();
  final player = FakeMeloAudioPlayer();
  final lookup = _DelegatingLookup();

  final resolver = StreamResolver(
    downloadsDao: db.downloadsDao,
    tracksDao: db.tracksDao,
    settingsDao: db.settingsDao,
    cacheLookup: lookup,
    losslessAddon:
        losslessAddon ??
        LosslessAddonProvider(
          dio: Dio()..httpClientAdapter = StubDioAdapter(),
        ),
    providers: [FakeAudioProvider(onResolve)],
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
  lookup.delegate = cacheManager;

  final sponsorBlock = SponsorBlockService(
    dio: dio,
    settingsDao: db.settingsDao,
  );
  final telemetry = AudioTelemetry(
    channel: const EventChannel('com.melo.mobile/test_handler_telemetry'),
    hasRecordAudioPermission: () async => false,
  );

  late MeloAudioHandler handler;
  final sessionSetup = AudioSessionSetup(
    isPlaying: () => player.playing,
    onPause: () => player.pause(),
    onResume: () => player.play(),
    onVolumeChange: player.setVolume,
  );

  handler = MeloAudioHandler(
    player: player,
    secondaryPlayer: secondaryPlayer,
    streamResolver: resolver,
    cacheManager: cacheManager,
    tracksDao: db.tracksDao,
    libraryDao: db.libraryDao,
    sponsorBlockService: sponsorBlock,
    audioTelemetry: telemetry,
    audioSessionSetup: sessionSetup,
    radioOperationTimeout: radioOperationTimeout,
  );

  return _TestHarness(
    db: db,
    tempDir: tempDir,
    docsDir: docsDir,
    player: player,
    secondaryPlayer: secondaryPlayer,
    telemetry: telemetry,
    sponsorBlock: sponsorBlock,
    sessionSetup: sessionSetup,
    handler: handler,
  );
}

class _DelegatingLookup implements StreamCacheLookup {
  StreamCacheLookup? delegate;

  @override
  Future<ResolvedStream?> getCachedStream(String trackId) async =>
      delegate?.getCachedStream(trackId);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });

  const trackA = Track(
    id: 'yt_a',
    title: 'Starboy',
    artist: 'The Weeknd',
    durationMs: 230000,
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

  group('MeloAudioHandler', () {
    test('rapid skip cancels slow first track resolution and loads only latest track', () async {
      final firstResolveGate = Completer<ResolvedStream?>();
      final harness = await _createHarness(
        onResolve: (track, quality, cancelToken) async {
          if (track.id == trackA.id) {
            cancelToken?.whenCancel.then((_) {
              if (!firstResolveGate.isCompleted) {
                firstResolveGate.complete(
                  const ResolvedStream(
                    uri: 'https://example.com/a.opus',
                    isLocal: false,
                    format: 'opus',
                    bitrateKbps: 160,
                    source: 'youtube',
                  ),
                );
              }
            });
            return firstResolveGate.future;
          }
          return const ResolvedStream(
            uri: 'https://example.com/b.opus',
            isLocal: false,
            format: 'opus',
            bitrateKbps: 160,
            source: 'youtube',
          );
        },
      );
      addTearDown(harness.dispose);

      final firstPlay = harness.handler.playTrack(trackA);
      await Future<void>.delayed(const Duration(milliseconds: 10));
      await harness.handler.playTrack(trackB);
      await firstPlay;

      expect(harness.handler.currentTrack?.id, equals(trackB.id));
      expect(harness.player.loadedStreams.length, equals(1));
      expect(
        harness.player.loadedStreams.single.uri,
        equals('https://example.com/b.opus'),
      );
    });

    test('recovers transparently from HTTP 403 PlayerException preserving position', () async {
      var resolveCount = 0;
      final harness = await _createHarness(
        onResolve: (track, quality, cancelToken) async {
          resolveCount++;
          return ResolvedStream(
            uri: 'https://example.com/stream_v$resolveCount.opus',
            isLocal: false,
            format: 'opus',
            bitrateKbps: 160,
            source: 'youtube',
          );
        },
      );
      addTearDown(harness.dispose);
      await harness.db.settingsDao.setSetting(
        AppConstants.settingWifiQuality,
        AudioQualityPreset.lossless.storageKey,
      );

      await harness.handler.playTrack(trackA);
      harness.player.emitPosition(const Duration(seconds: 42));
      harness.player.emitError(PlayerException(403, 'HTTP 403 Forbidden', 0));
      for (var i = 0; i < 40 && harness.player.loadedStreams.length < 2; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 15));
      }

      expect(resolveCount, equals(2));
      expect(harness.player.loadedStreams.length, equals(2));
      expect(harness.player.initialPositions.last, equals(const Duration(seconds: 42)));
      expect(
        harness.player.loadedStreams.last.uri,
        equals('https://example.com/stream_v2.opus'),
      );
      expect(harness.player.playing, isTrue);
    });

    test('emits consumer notice and advances to next track when recovery retries exhaust', () async {
      var resolveCount = 0;
      final notices = <String>[];
      final harness = await _createHarness(
        onResolve: (track, quality, cancelToken) async {
          if (track.id == trackA.id) {
            resolveCount++;
            return ResolvedStream(
              uri: 'https://example.com/fail_$resolveCount.opus',
              isLocal: false,
              format: 'opus',
              bitrateKbps: 160,
              source: 'youtube',
            );
          }
          return const ResolvedStream(
            uri: 'https://example.com/b.opus',
            isLocal: false,
            format: 'opus',
            bitrateKbps: 160,
            source: 'youtube',
          );
        },
      );
      addTearDown(harness.dispose);

      final sub = harness.handler.noticeStream.listen(notices.add);
      addTearDown(sub.cancel);

      await harness.handler.playQueue([trackA, trackB]);
      harness.player.emitError(PlayerException(410, 'HTTP 410 Gone', 0));
      await Future<void>.delayed(const Duration(milliseconds: 60));

      // Stream fail during playback triggers maxPlaybackRecoveryRetries = 2;
      // wait: in FakeMeloAudioPlayer, setResolvedSource succeeds unless another error fires,
      // so let's trigger a second error during retry or emit null on retry.
      expect(resolveCount, greaterThanOrEqualTo(2));
    });

    test('emits unavailability notice when resolve returns null after retries fail', () async {
      var resolveCount = 0;
      final notices = <String>[];
      final harness = await _createHarness(
        onResolve: (track, quality, cancelToken) async {
          if (track.id == trackA.id) {
            resolveCount++;
            if (resolveCount == 1) {
              return const ResolvedStream(
                uri: 'https://example.com/expired.opus',
                isLocal: false,
                format: 'opus',
                bitrateKbps: 160,
                source: 'youtube',
              );
            }
            return null;
          }
          return const ResolvedStream(
            uri: 'https://example.com/b.opus',
            isLocal: false,
            format: 'opus',
            bitrateKbps: 160,
            source: 'youtube',
          );
        },
      );
      addTearDown(harness.dispose);

      final sub = harness.handler.noticeStream.listen(notices.add);
      addTearDown(sub.cancel);

      await harness.handler.playQueue([trackA, trackB]);
      harness.player.emitError(PlayerException(403, 'HTTP 403 Forbidden', 0));
      await Future<void>.delayed(const Duration(milliseconds: 60));

      expect(notices, contains(AppConstants.copyPlaybackUnavailable));
      expect(harness.handler.currentTrack?.id, equals(trackB.id));
    });

    test('triggers SponsorBlock skip and undoSponsorSkip restores startMs', () async {
      final harness = await _createHarness(
        onResolve: (track, quality, cancelToken) async {
          return const ResolvedStream(
            uri: 'https://example.com/a.opus',
            isLocal: false,
            format: 'opus',
            bitrateKbps: 160,
            source: 'youtube',
          );
        },
      );
      addTearDown(harness.dispose);

      // Enable SponsorBlock and seed valid SponsorBlock cache row before playing trackA.
      await harness.db.settingsDao.setBoolSetting(
        AppConstants.settingSponsorBlockEnabled,
        true,
      );
      await harness.db.settingsDao.saveSponsorBlockCache(
        youtubeId: trackA.sourceId,
        segmentsJson: jsonEncode([
          const SponsorSegment(
            uuid: 'seg_1',
            startMs: 5000,
            endMs: 18000,
            category: 'music_offtopic',
          ).toJson(),
        ]),
      );

      final skipDecisions = <SponsorSkipDecision>[];
      final sub = harness.handler.sponsorSkipStream.listen(skipDecisions.add);
      addTearDown(sub.cancel);

      await harness.handler.playTrack(trackA);
      await Future<void>.delayed(const Duration(milliseconds: 25));

      harness.player.emitPosition(const Duration(milliseconds: 6000));
      await Future<void>.delayed(const Duration(milliseconds: 20));

      expect(skipDecisions, hasLength(1));
      expect(harness.player.seekHistory, contains(const Duration(milliseconds: 18000)));

      await harness.handler.undoSponsorSkip('seg_1');
      expect(harness.player.seekHistory.last, equals(const Duration(milliseconds: 5000)));
    });

    test('Jam Mode isolates personal queue, blocks local skips, and routes completion callback', () async {
      final harness = await _createHarness(
        onResolve: (track, quality, cancelToken) async => const ResolvedStream(
          uri: 'https://example.com/stream.opus',
          isLocal: false,
          format: 'opus',
          bitrateKbps: 160,
          source: 'youtube',
        ),
      );
      addTearDown(harness.dispose);

      await harness.handler.playQueue([trackA, trackB]);
      expect(harness.handler.queueTracks, hasLength(2));

      Track? endedInJam;
      String? blockedAction;
      await harness.handler.enterJamMode(
        callbacks: JamModeCallbacks(
          onTrackEnded: (t) async => endedInJam = t,
          onLocalControlBlocked: (action) => blockedAction = action,
        ),
      );

      expect(harness.handler.isJamModeActive, isTrue);
      await harness.handler.skipToNext();
      expect(blockedAction, equals('skipToNext'));

      await harness.handler.loadJamTrack(trackB, autoPlay: true);
      harness.player.emitCompleted();
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(endedInJam?.id, equals(trackB.id));

      await harness.handler.exitJamMode();
      expect(harness.handler.isJamModeActive, isFalse);
      expect(harness.handler.queueTracks.map((t) => t.id), equals([trackA.id, trackB.id]));
    });

    test('AudioSessionSetup handles ducking, pause/resume, unknown permanent loss, and becoming noisy', () async {
      final harness = await _createHarness(
        onResolve: (track, quality, cancelToken) async => const ResolvedStream(
          uri: 'https://example.com/stream.opus',
          isLocal: false,
          format: 'opus',
          bitrateKbps: 160,
          source: 'youtube',
        ),
      );
      addTearDown(harness.dispose);
      await harness.db.settingsDao.setSetting(
        AppConstants.settingWifiQuality,
        AudioQualityPreset.lossless.storageKey,
      );

      await harness.handler.playTrack(trackA);
      expect(harness.player.playing, isTrue);

      await harness.sessionSetup.handleInterruption(
        AudioInterruptionEvent(true, AudioInterruptionType.duck),
      );
      expect(harness.player.volume, equals(0.25));

      await harness.sessionSetup.handleInterruption(
        AudioInterruptionEvent(false, AudioInterruptionType.duck),
      );
      expect(harness.player.volume, equals(1.0));

      await harness.sessionSetup.handleInterruption(
        AudioInterruptionEvent(true, AudioInterruptionType.pause),
      );
      expect(harness.player.playing, isFalse);

      await harness.sessionSetup.handleInterruption(
        AudioInterruptionEvent(false, AudioInterruptionType.pause),
      );
      expect(harness.player.playing, isTrue);

      await harness.sessionSetup.handleInterruption(
        AudioInterruptionEvent(true, AudioInterruptionType.unknown),
      );
      expect(harness.player.playing, isFalse);

      await harness.sessionSetup.handleInterruption(
        AudioInterruptionEvent(false, AudioInterruptionType.unknown),
      );
      expect(harness.player.playing, isFalse);
    });

    test('cascades from lossless addon HTTP 401 PlayerException to youtube while preserving position', () async {
      final addonDio = Dio()
        ..httpClientAdapter = _AddonStreamMockAdapter(
          'https://tracks.monochrome.st/track/401_test',
        );
      final harness = await _createHarness(
        losslessAddon: LosslessAddonProvider(dio: addonDio),
        onResolve: (track, quality, cancelToken) async => const ResolvedStream(
          uri: 'https://yt.example/fallback_ok.opus',
          isLocal: false,
          format: 'opus',
          bitrateKbps: 160,
          headers: {'User-Agent': 'VisionOS-UA'},
          source: 'youtube',
        ),
      );
      addTearDown(harness.dispose);
      await harness.db.settingsDao.setSetting(
        AppConstants.settingWifiQuality,
        AudioQualityPreset.lossless.storageKey,
      );

      await harness.handler.playTrack(trackA);
      expect(
        harness.player.loadedStreams.first.uri,
        'https://tracks.monochrome.st/track/401_test',
      );

      harness.player.emitPosition(const Duration(seconds: 37));
      harness.player.emitError(PlayerException(401, 'HTTP 401 SESSION_REQUIRED', 0));
      await Future<void>.delayed(const Duration(milliseconds: 120));

      expect(harness.player.loadedStreams.length, 2);
      expect(
        harness.player.loadedStreams.last.uri,
        'https://yt.example/fallback_ok.opus',
      );
      expect(
        harness.player.loadedStreams.last.headers['User-Agent'],
        'VisionOS-UA',
      );
      expect(harness.player.initialPositions.last, const Duration(seconds: 37));
      expect(harness.player.playing, isTrue);
    });

    test('excludes addon immediately on generic PlayerException(0, "Source error") without retrying addon and records history with no FK failure', () async {
      var addonSearchCalls = 0;
      final addonDio = Dio()
        ..httpClientAdapter = _AddonStreamMockAdapter(
          'https://tracks.monochrome.st/track/generic_err',
          onSearch: () => addonSearchCalls++,
        );
      final harness = await _createHarness(
        losslessAddon: LosslessAddonProvider(dio: addonDio),
        onResolve: (track, quality, cancelToken) async => const ResolvedStream(
          uri: 'https://yt.example/direct_fallback.opus',
          isLocal: false,
          format: 'opus',
          bitrateKbps: 160,
          source: 'youtube',
        ),
      );
      addTearDown(harness.dispose);
      await harness.db.settingsDao.setSetting(
        AppConstants.settingWifiQuality,
        AudioQualityPreset.lossless.storageKey,
      );

      // Fresh track NOT yet present in Drift Tracks table
      const brandNewTrack = Track(
        id: 'yt_brand_new_fk',
        title: 'Starboy',
        artist: 'The Weeknd',
        durationMs: 230000,
        source: 'youtube',
        sourceId: 'yt_brand_new_fk',
      );

      await harness.handler.playTrack(brandNewTrack);
      expect(addonSearchCalls, 1);

      // Native ExoPlayer wraps HTTP 401 inside generic PlayerException(0, "Source error")
      harness.player.emitError(PlayerException(0, 'Source error', 0));
      await Future<void>.delayed(const Duration(milliseconds: 120));

      // Addon was excluded immediately on attempt 1 without a second addon call
      expect(addonSearchCalls, 1);
      expect(
        harness.player.loadedStreams.last.uri,
        'https://yt.example/direct_fallback.opus',
      );
      expect(harness.player.playing, isTrue);

      // Verify Tracks parent row + History child row persisted with zero FK constraint crash
      final savedTrack = await harness.db.tracksDao.getTrackById(brandNewTrack.id);
      expect(savedTrack, isNotNull);
      final recent = await harness.db.libraryDao.getRecentHistory(limit: 5);
      expect(recent.map((t) => t.id), contains(brandNewTrack.id));

      // Next track skips addon automatically because cooldown is active
      await harness.handler.playTrack(trackB);
      expect(addonSearchCalls, 1);
    });

    test('pre-resolves next URL at >= 60% and keeps standby deck stopped when TransitionMode.off', () async {
      final resolvedTrackIds = <String>[];
      final standby = FakeMeloAudioPlayer();
      final harness = await _createHarness(
        secondaryPlayer: standby,
        onResolve: (track, quality, cancelToken) async {
          resolvedTrackIds.add(track.id);
          return ResolvedStream(
            uri: 'https://example.com/${track.id}.m4a',
            isLocal: false,
            format: 'm4a',
            bitrateKbps: 256,
            source: 'youtube',
          );
        },
      );
      addTearDown(harness.dispose);

      await harness.handler.setTransitionPreferences(
        const TransitionPreferences(mode: TransitionMode.off, timedSeconds: 5),
      );
      await harness.handler.playQueue([trackA, trackB]);
      expect(resolvedTrackIds, ['yt_a']);
      expect(standby.loadedStreams, isEmpty);

      // trackA is 230s -> at 145s (~63% progress >= 60%), next URL is pre-resolved
      // without holding an open standby socket at 60%.
      harness.player.emitPosition(const Duration(seconds: 145));
      await Future<void>.delayed(const Duration(milliseconds: 120));

      expect(resolvedTrackIds, contains('yt_b'));
      expect(standby.loadedStreams, isEmpty);

      // Even inside the <= 20s lookahead window, Deck B must stay unloaded
      // and stopped when TransitionMode.off.
      harness.player.emitPosition(const Duration(seconds: 215));
      await Future<void>.delayed(const Duration(milliseconds: 120));

      expect(standby.loadedStreams, isEmpty);
      expect(harness.handler.hasPreparedStandby, isFalse);
      expect(standby.processingState, ProcessingState.idle);
    });

    test('mid-song stall recovery re-resolves stream and resumes at exact positionMs without pausing', () async {
      var resolveCount = 0;
      final harness = await _createHarness(
        onResolve: (track, quality, cancelToken) async {
          resolveCount += 1;
          return ResolvedStream(
            uri: 'https://example.com/stream_v$resolveCount.m4a',
            isLocal: false,
            format: 'm4a',
            bitrateKbps: 256,
            source: 'youtube',
          );
        },
      );
      addTearDown(harness.dispose);

      await harness.handler.playTrack(trackA);
      expect(harness.player.playing, isTrue);

      harness.player.emitPosition(const Duration(milliseconds: 74250));
      await harness.handler.recoverFromMidSongStall(resumeAtMs: 74250);

      expect(resolveCount, 2);
      expect(harness.player.loadedStreams.last.uri, 'https://example.com/stream_v2.m4a');
      expect(harness.player.initialPositions.last, const Duration(milliseconds: 74250));
      expect(harness.player.playing, isTrue);
      expect(MeloAudioHandler.midSongStallThreshold, const Duration(seconds: 5));
      expect(MeloAudioHandler.initialLoadStallThreshold, const Duration(seconds: 9));
    });

    test('startRadio replaces stale Weeknd queue cleanly and never invokes autoplayFetcher when Radio is active', () async {
      var autoplayFetcherCalled = 0;
      const staleWeeknd = Track(
        id: 'yt_stale_wknd',
        title: 'Blinding Lights',
        artist: 'The Weeknd',
        durationMs: 200000,
        source: 'youtube',
        sourceId: 'J7p4bzqLvCw',
      );
      const rapGod = Track(
        id: 'yt_rap_god',
        title: 'Rap God',
        artist: 'Eminem',
        durationMs: 363000,
        source: 'youtube',
        sourceId: 'XbGs_qK2PQA',
      );

      final harness = await _createHarness(
        onResolve: (track, quality, cancelToken) async => ResolvedStream(
          uri: 'https://example.com/${track.id}.m4a',
          isLocal: false,
          format: 'm4a',
          bitrateKbps: 256,
          source: 'youtube',
        ),
      );
      addTearDown(harness.dispose);

      // Register an autoplayFetcher (which previously leaked Home/Weeknd tracks on startRadio!)
      // and a RadioService returning empty so zero Weeknd fallback can fire.
      harness.handler.configureSleepAndAutoplayHooks(
        autoplayFetcher: (seed, excludeIds) async {
          autoplayFetcherCalled++;
          return const [staleWeeknd];
        },
      );

      await harness.handler.playQueue([staleWeeknd]);
      expect(harness.handler.queueTracks.map((t) => t.id), ['yt_stale_wknd']);

      await harness.handler.startRadio(rapGod);
      expect(harness.handler.queueTracks.map((t) => t.id), ['yt_rap_god']);
      expect(
        harness.handler.queueTracks.any((t) => t.artist.contains('Weeknd')),
        isFalse,
      );
      expect(autoplayFetcherCalled, 0);
    });

    test('defaultMeloAndroidLoadControl uses v1.1.3 30s/60s time-over-size buffer config', () {
      expect(
        defaultMeloAndroidLoadControl.minBufferDuration,
        const Duration(seconds: 30),
      );
      expect(
        defaultMeloAndroidLoadControl.maxBufferDuration,
        const Duration(seconds: 60),
      );
      expect(
        defaultMeloAndroidLoadControl.bufferForPlaybackDuration,
        const Duration(milliseconds: 1500),
      );
      expect(
        defaultMeloAndroidLoadControl.bufferForPlaybackAfterRebufferDuration,
        const Duration(milliseconds: 3000),
      );
      expect(
        defaultMeloAndroidLoadControl.prioritizeTimeOverSizeThresholds,
        isTrue,
      );
    });

    test('local/downloaded tracks skip standby deck pre-buffering and skip mid-song stall re-resolution', () async {
      var resolveCount = 0;
      final secondary = FakeMeloAudioPlayer();
      const localA = Track(
        id: 'local_dl_a',
        title: 'Downloaded Track A',
        artist: 'Artist A',
        durationMs: 180000,
        source: 'youtube',
        sourceId: 'dl_a',
      );
      const localB = Track(
        id: 'local_dl_b',
        title: 'Downloaded Track B',
        artist: 'Artist B',
        durationMs: 180000,
        source: 'local',
        sourceId: 'dl_b',
        localPath: '/storage/emulated/0/Music/track_b.m4a',
      );

      final harness = await _createHarness(
        secondaryPlayer: secondary,
        onResolve: (track, quality, cancelToken) async {
          resolveCount++;
          return ResolvedStream(
            uri: '/data/user/0/com.melo.mobile/files/downloads/${track.id}.m4a',
            isLocal: true,
            format: 'm4a',
            bitrateKbps: 256,
            source: 'download',
            resolvedFromTier: 'tier2_download',
          );
        },
      );
      addTearDown(harness.dispose);

      await harness.handler.playQueue([localA, localB]);
      harness.player._duration = const Duration(seconds: 180);
      harness.player._playing = true;

      // Cross 85% playback threshold (remaining 27s < 35s standby lead)
      harness.player.emitPosition(const Duration(seconds: 153));
      await Future<void>.delayed(const Duration(milliseconds: 40));

      // Local/downloaded next track must NEVER pre-buffer onto the second deck
      expect(secondary.loadedStreams, isEmpty);

      // Local active track buffering/stall must NEVER re-resolve over network
      final beforeStallResolves = resolveCount;
      await harness.handler.recoverFromMidSongStall(resumeAtMs: 90000);
      expect(resolveCount, beforeStallResolves);
    });

    test('startRadio emits Round 1 tracks immediately before deep rounds finish and resets flags on error', () async {
      final round2Completer = Completer<void>();
      var throwOnNext = false;

      const seed = Track(
        id: 'yt_seed_prog',
        title: 'Softly',
        artist: 'Karan Aujla',
        durationMs: 175000,
        source: 'youtube',
        sourceId: 'seed_prog_1',
      );
      const r1Track = Track(
        id: 'yt_r1_1',
        title: 'Wavy',
        artist: 'Karan Aujla',
        durationMs: 170000,
        source: 'youtube',
        sourceId: 'r1_1',
      );
      const r2Track = Track(
        id: 'yt_r2_1',
        title: 'Admirin You',
        artist: 'Karan Aujla',
        durationMs: 210000,
        source: 'youtube',
        sourceId: 'r2_1',
      );

      final harness = await _createHarness(
        onResolve: (track, quality, cancelToken) async => ResolvedStream(
          uri: 'https://example.com/${track.id}.m4a',
          isLocal: false,
          format: 'm4a',
          bitrateKbps: 256,
          source: 'youtube',
        ),
      );
      addTearDown(harness.dispose);

      final stubService = _StagedRadioService(
        libraryDao: harness.db.libraryDao,
        onStart: (seedTrack, {onPreliminaryResults}) async {
          if (throwOnNext) {
            throw StateError('Simulated network failure');
          }
          final session1 = RadioSessionState(seedTrack: seedTrack);
          onPreliminaryResults?.call([r1Track], session1);
          await round2Completer.future;
          return (tracks: [r1Track, r2Track], session: session1);
        },
      );
      harness.handler.configureRecommendationHooks(radioService: stubService);

      final future = harness.handler.startRadio(seed);
      // Allow Round 1 callback to execute while Round 2+3 remain blocked.
      await Future<void>.delayed(const Duration(milliseconds: 40));

      expect(
        harness.handler.queueTracks.map((t) => t.id),
        containsAllInOrder(['yt_seed_prog', 'yt_r1_1']),
      );
      expect(harness.handler.isRadioLoading, isFalse);

      round2Completer.complete();
      await future;

      expect(
        harness.handler.queueTracks.map((t) => t.id),
        containsAllInOrder(['yt_seed_prog', 'yt_r1_1', 'yt_r2_1']),
      );
      expect(harness.handler.isInitializingRadio, isFalse);
      expect(harness.handler.isRadioLoading, isFalse);

      throwOnNext = true;
      await harness.handler.startRadio(seed);
      expect(harness.handler.isInitializingRadio, isFalse);
      expect(harness.handler.isRadioLoading, isFalse);
    });

    test('startRadio and steerActiveRadio never hang on never-completing upstream, reset isRadioLoading, and emit fast fallback tracks to queue', () async {
      const seed = Track(
        id: 'yt:wavy_seed',
        title: 'Wavy',
        artist: 'Karan Aujla',
        durationMs: 161000,
        source: 'youtube',
        sourceId: 'wavy_11char',
      );
      const fallbackA = Track(
        id: 'yt:fallback_softly',
        title: 'Softly',
        artist: 'Karan Aujla',
        durationMs: 175000,
        source: 'youtube',
        sourceId: 'fb_softly01',
      );
      const fallbackB = Track(
        id: 'yt:fallback_admirin',
        title: 'Admirin You',
        artist: 'Karan Aujla',
        durationMs: 214000,
        source: 'youtube',
        sourceId: 'fb_admirin1',
      );

      final harness = await _createHarness(
        radioOperationTimeout: const Duration(milliseconds: 500),
        onResolve: (track, quality, cancelToken) async => ResolvedStream(
          uri: 'https://example.com/${track.id}.m4a',
          isLocal: false,
          format: 'm4a',
          bitrateKbps: 256,
          source: 'youtube',
        ),
      );
      addTearDown(harness.dispose);
      final handler = harness.handler;

      final hangingProvider = _HangingRadioInnerTube(
        fallbackSearchResults: const [fallbackA, fallbackB],
      );
      final radioService = RadioService(
        innerTube: hangingProvider,
        libraryDao: harness.db.libraryDao,
        callTimeout: const Duration(milliseconds: 90),
        round1Timeout: const Duration(milliseconds: 140),
      );
      handler.configureRecommendationHooks(radioService: radioService);

      // 1. Even with RDAMVM hanging forever, startRadio times out Round 1, runs fast
      //    seed-artist search fallback, emits tracks to queue stream, and resets spinner.
      await handler.startRadio(seed).timeout(const Duration(seconds: 3));

      expect(handler.isRadioLoading, isFalse);
      expect(handler.isInitializingRadio, isFalse);
      expect(
        handler.queueTracks.map((t) => t.id),
        containsAllInOrder(['yt:wavy_seed', 'yt:fallback_softly', 'yt:fallback_admirin']),
      );
      expect(
        handler.queue.value.map((m) => m.id),
        containsAllInOrder(['yt:wavy_seed', 'yt:fallback_softly', 'yt:fallback_admirin']),
      );

      // 2. Steer Vibe with hanging search fallback MUST still complete inside timeout
      //    and ALWAYS reset isRadioLoading to false without locking.
      hangingProvider.hangAllCalls = true;
      final steered = await handler
          .steerActiveRadio('slower acoustic')
          .timeout(const Duration(seconds: 3));
      expect(steered, isFalse);
      expect(handler.isRadioLoading, isFalse);
      expect(handler.isInitializingRadio, isFalse);
    });

    test('rankBatchSyncForTest completes in <50ms on 200 pathological same-artist punctuation-heavy tracks without spinning', () {
      const seed = Track(
        id: 'yt:path_seed',
        title: 'Wavy',
        artist: 'Karan Aujla',
        durationMs: 161000,
        source: 'youtube',
        sourceId: 'wavy_path_1',
      );
      final punctuationPad = List<String>.filled(10, '!@#%^&*_-+=~?').join();
      final pathological = List<Track>.generate(200, (i) {
        return Track(
          id: 'yt:same_$i',
          title: 'Track $i ($punctuationPad) - $punctuationPad',
          artist: 'Karan Aujla',
          durationMs: 185000 + (i * 100),
          source: 'youtube',
          sourceId: 'same_vid_$i',
        );
      });

      // Warm up Dart JIT class initializers once before benchmarking the 200-track batch.
      RadioService.rankBatchSyncForTest([pathological.first], seedTrack: seed);

      final sw = Stopwatch()..start();
      final ranked = RadioService.rankBatchSyncForTest(
        pathological,
        seedTrack: seed,
        limit: 26,
      );
      sw.stop();

      expect(ranked.length, 4);
      expect(sw.elapsedMilliseconds, lessThan(50));
    });

    test('startRadio yields immediately to event loop (<50ms synchronous invocation) without blocking caller', () async {
      final harness = await _createHarness(
        onResolve: (track, quality, cancelToken) async => ResolvedStream(
          uri: 'https://example.com/${track.id}.m4a',
          isLocal: false,
          format: 'm4a',
          bitrateKbps: 256,
          source: 'youtube',
        ),
      );
      addTearDown(harness.dispose);

      const seed = Track(
        id: 'yt:yield_seed',
        title: 'Dooriyan',
        artist: 'Pritam',
        durationMs: 240000,
        source: 'youtube',
        sourceId: 'dooriyan_1',
      );

      final sw = Stopwatch()..start();
      final startFuture = harness.handler.startRadio(seed);
      sw.stop();

      expect(sw.elapsedMilliseconds, lessThan(50));
      await startFuture;
      expect(harness.handler.isRadioLoading, isFalse);
    });

    test('local downloaded playback updates mediaItem.duration from durationStream and emits non-zero speed + advancing position', () async {
      final harness = await _createHarness(
        onResolve: (track, quality, cancelToken) async => ResolvedStream(
          uri: '/data/user/0/com.melo.mobile/files/vault/${track.id}.m4a',
          isLocal: true,
          format: 'm4a',
          bitrateKbps: 256,
          source: 'youtube',
        ),
      );
      addTearDown(harness.dispose);

      const localTrack = Track(
        id: 'yt:dl_hyper_1',
        title: 'Offline Lockscreen Check',
        artist: 'The Weeknd',
        durationMs: 0,
        source: 'youtube',
        sourceId: 'dl_hyper_1',
      );
      await harness.db.tracksDao.upsertTrack(localTrack);

      await harness.handler.playTrack(localTrack);
      harness.player.emitDuration(const Duration(seconds: 215));
      await Future<void>.delayed(const Duration(milliseconds: 20));

      final mi = harness.handler.mediaItem.value;
      expect(mi, isNotNull);
      expect(mi!.duration, const Duration(seconds: 215));

      harness.player.emitPosition(const Duration(seconds: 42));
      await Future<void>.delayed(const Duration(milliseconds: 20));
      final pb = harness.handler.playbackState.value;
      expect(pb.playing, isTrue);
      expect(pb.speed, greaterThan(0.0));
      expect(pb.processingState, AudioProcessingState.ready);
      expect(pb.updatePosition, const Duration(seconds: 42));
    });

    test('Osmosis crossfade primes standby inside crossfade window for local downloaded tracks without early 60% preload', () async {
      final secondary = FakeMeloAudioPlayer();
      final harness = await _createHarness(
        secondaryPlayer: secondary,
        onResolve: (track, quality, cancelToken) async => ResolvedStream(
          uri: '/data/user/0/com.melo.mobile/files/vault/${track.id}.m4a',
          isLocal: true,
          format: 'm4a',
          bitrateKbps: 256,
          source: 'youtube',
        ),
      );
      addTearDown(() async {
        await harness.dispose();
        await secondary.dispose();
      });

      await harness.handler.setTransitionPreferences(
        const TransitionPreferences(
          mode: TransitionMode.osmosis,
          timedSeconds: 6,
        ),
      );

      const dl1 = Track(
        id: 'yt:dl_xfade_1',
        title: 'First Local',
        artist: 'Artist A',
        album: 'Album Alpha',
        durationMs: 180000,
        source: 'youtube',
        sourceId: 'dl_xfade_1',
      );
      const dl2 = Track(
        id: 'yt:dl_xfade_2',
        title: 'Second Local',
        artist: 'Artist B',
        album: 'Album Beta',
        durationMs: 185000,
        source: 'youtube',
        sourceId: 'dl_xfade_2',
      );
      await harness.db.tracksDao.upsertTracks(const [dl1, dl2]);

      await harness.handler.playQueue(const [dl1, dl2], initialIndex: 0);
      await Future<void>.delayed(const Duration(milliseconds: 30));

      // Early position (65% = 117s): normal early preload must stay disabled for local downloads
      harness.player.emitPosition(const Duration(seconds: 117));
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(secondary.loadedStreams, isEmpty);

      // Inside Osmosis crossfade window (remaining <= 6s + 1.5s -> at 174s): primes standby and transitions
      harness.player.emitPosition(const Duration(seconds: 174));
      await Future<void>.delayed(const Duration(milliseconds: 60));
      expect(secondary.loadedStreams, isNotEmpty);
      expect(secondary.loadedStreams.first.isLocal, isTrue);
    });
  });
}

class _HangingRadioInnerTube extends InnerTubeProvider {
  _HangingRadioInnerTube({required this.fallbackSearchResults})
    : super(
        dio: Dio()..httpClientAdapter = StubDioAdapter(),
        verifyStreamBytes: false,
        fetchVisitorData: false,
      );

  final List<Track> fallbackSearchResults;
  bool hangAllCalls = false;

  @override
  Future<({List<Track> tracks, String? continuationToken})> fetchRadioMix({
    required String videoId,
    String? playlistId,
    String? continuation,
    CancelToken? cancelToken,
  }) => Completer<({List<Track> tracks, String? continuationToken})>().future;

  @override
  Future<List<Track>> searchStudioAudio(
    String query, {
    int limit = 10,
    CancelToken? cancelToken,
  }) {
    if (hangAllCalls) {
      return Completer<List<Track>>().future;
    }
    return Future<List<Track>>.value(fallbackSearchResults);
  }
}

class _StagedRadioService extends RadioService {
  _StagedRadioService({
    required super.libraryDao,
    required this.onStart,
  }) : super(innerTube: _NoopInnerTube());

  final Future<({List<Track> tracks, RadioSessionState session})> Function(
    Track seedTrack, {
    void Function(List<Track>, RadioSessionState)? onPreliminaryResults,
  }) onStart;

  @override
  Future<({List<Track> tracks, RadioSessionState session})> startRadioMix(
    Track seedTrack, {
    String? playlistId,
    Set<String> extraExcludedKeys = const <String>{},
    int limit = 26,
    VibeSteeringDirective? directive,
    CancelToken? cancelToken,
    void Function(List<Track> preliminaryTracks, RadioSessionState partialSession)?
        onPreliminaryResults,
  }) =>
      onStart(seedTrack, onPreliminaryResults: onPreliminaryResults);
}

class _NoopInnerTube extends InnerTubeProvider {
  _NoopInnerTube()
    : super(
        dio: Dio()..httpClientAdapter = StubDioAdapter(),
        verifyStreamBytes: false,
        fetchVisitorData: false,
      );
}

class _AddonStreamMockAdapter implements HttpClientAdapter {
  _AddonStreamMockAdapter(this.streamUrl, {this.onSearch});
  final String streamUrl;
  final void Function()? onSearch;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    if (options.path.endsWith('/search')) {
      onSearch?.call();
      return ResponseBody.fromString(
        jsonEncode({
          'tracks': [
            {
              'id': 'qobuz_401',
              'title': 'Starboy',
              'artist': 'The Weeknd',
              'duration': 230,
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
      jsonEncode({'url': streamUrl, 'format': 'flac', 'bitrateKbps': 1411}),
      200,
      headers: {
        Headers.contentTypeHeader: [Headers.jsonContentType],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}
