import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:audio_service/audio_service.dart';
import 'package:audio_session/audio_session.dart';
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
import 'package:mobile/core/audio/audio_effects_controller.dart';
import 'package:mobile/core/audio/osmosis_transition_engine.dart';
import 'package:mobile/core/constants/app_constants.dart';
import 'package:mobile/core/services/artwork_upgrade_service.dart';
import 'package:mobile/core/utils/formatters.dart';
import 'package:mobile/data/db/app_database.dart';
import 'package:mobile/data/integrations/sponsorblock_service.dart';
import 'package:mobile/data/lyrics/lrclib_service.dart';
import 'package:mobile/data/models/lyric_models.dart';
import 'package:mobile/data/models/track.dart';
import 'package:mobile/data/providers/audio_provider.dart';
import 'package:mobile/data/providers/stream_resolver.dart';
import 'package:mobile/data/services/recommendation_service.dart';
import 'package:mobile/data/vault/melo_vault_crypto.dart';
import 'package:mobile/data/vault/melo_vault_server.dart';
import 'package:mobile/features/player/desktop_progress_bar.dart';
import 'package:mobile/features/player/now_playing_screen.dart';
import 'package:mobile/theme/oled_theme.dart';
import 'package:path/path.dart' as p;

class _FakeEffectsDeck implements MeloAudioPlayer, MeloAudioEffectsPlayer {
  final _events = StreamController<PlaybackEvent>.broadcast();
  final _errors = StreamController<PlayerException>.broadcast();
  final _positions = StreamController<Duration>.broadcast();
  final _durations = StreamController<Duration?>.broadcast();
  final _playing = StreamController<bool>.broadcast();
  final _proc = StreamController<ProcessingState>.broadcast();
  final _sessions = StreamController<int?>.broadcast();

  bool _isPlaying = false;
  ProcessingState _state = ProcessingState.ready;
  Duration _position = Duration.zero;
  Duration? _duration = const Duration(minutes: 3);
  double _speed = 1.0;

  bool eqEnabled = false;
  List<double> lastEqBands = const [];
  bool loudnessEnabled = false;
  double lastLoudnessGain = 0.0;
  int setSourceCalls = 0;
  final List<double> volumeHistory = [];
  final List<double> speedHistory = [];

  void emitPosition(Duration pos) {
    _position = pos;
    _positions.add(pos);
  }

  void emitCompleted() {
    _state = ProcessingState.completed;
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
  ProcessingState get processingState => _state;
  @override
  Duration get position => _position;
  @override
  Duration get bufferedPosition => _duration ?? Duration.zero;
  @override
  Duration? get duration => _duration;
  @override
  double get speed => _speed;
  @override
  int? get androidAudioSessionId => null;

  @override
  Future<Duration?> setResolvedSource(
    ResolvedStream stream, {
    required MediaItem mediaItem,
    Duration initialPosition = Duration.zero,
  }) async {
    setSourceCalls++;
    _position = initialPosition;
    _duration = mediaItem.duration ?? const Duration(minutes: 3);
    _state = ProcessingState.ready;
    _durations.add(_duration);
    _proc.add(ProcessingState.ready);
    return _duration;
  }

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
    _state = ProcessingState.idle;
    _playing.add(false);
    _proc.add(ProcessingState.idle);
  }

  @override
  Future<void> seek(Duration position) async {
    _position = position;
    _positions.add(position);
  }

  @override
  Future<void> setVolume(double volume) async {
    volumeHistory.add(volume);
  }

  @override
  Future<void> setSpeed(double speed) async {
    _speed = speed;
    speedHistory.add(speed);
  }

  @override
  Future<void> configureEqualizer({
    required bool enabled,
    required List<double> bandGainsDb,
  }) async {
    eqEnabled = enabled;
    lastEqBands = List<double>.from(bandGainsDb);
  }

  @override
  Future<void> configureLoudnessEnhancer({
    required bool enabled,
    double targetGainDb = 4.0,
  }) async {
    loudnessEnabled = enabled;
    lastLoudnessGain = targetGainDb;
  }

  @override
  Future<List<double>> getEqualizerCenterFreqsHz() async => const [
        60.0,
        230.0,
        910.0,
        3600.0,
        14000.0,
      ];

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

class _StubAudioSession implements AudioSession {
  @override
  dynamic noSuchMethod(Invocation invocation) => null;
  @override
  Future<void> configure(AudioSessionConfiguration configuration) async {}
  @override
  Stream<AudioInterruptionEvent> get interruptionEventStream => const Stream.empty();
  @override
  Stream<void> get becomingNoisyEventStream => const Stream.empty();
}

class _StaticProvider implements AudioSourceProvider {
  _StaticProvider(this.streamsById);
  final Map<String, ResolvedStream> streamsById;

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
  }) async => streamsById[track.id];
}

void main() {
  const pathChannel = MethodChannel('plugins.flutter.io/path_provider');

  setUpAll(() {
    TestWidgetsFlutterBinding.ensureInitialized();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(pathChannel, (call) async {
      return Directory.systemTemp.path;
    });
  });

  group('OsmosisTransitionEngine DSP & Do No Harm safeguards', () {
    test('Off returns gapless and Timed returns exact configured seconds', () {
      const a = OsmosisTrackMetrics(trackId: 'a', durationMs: 180000);
      const b = OsmosisTrackMetrics(trackId: 'b', durationMs: 180000);

      final offPlan = OsmosisTransitionEngine.analyze(
        const OsmosisAnalysisInput(
          trackA: a,
          trackB: b,
          mode: TransitionMode.off,
        ),
      );
      expect(offPlan.useCrossfade, isFalse);
      expect(offPlan.reason, OsmosisPlanReason.gaplessMode);

      final timedPlan = OsmosisTransitionEngine.analyze(
        const OsmosisAnalysisInput(
          trackA: a,
          trackB: b,
          mode: TransitionMode.timed,
          timedCrossfadeSeconds: 7,
        ),
      );
      expect(timedPlan.useCrossfade, isTrue);
      expect(timedPlan.reason, OsmosisPlanReason.timedCrossfade);
      expect(timedPlan.overlapMs, 7000);
      expect(timedPlan.startOffsetBeforeEndMs, 7000);
    });

    test('Autocorrelation extracts 120 BPM from envelope and handles 0.5x/2x harmonic matching', () async {
      // Build 50Hz envelope with spikes every 25 samples -> 0.5s beat = 120 BPM.
      final env120 = List<double>.generate(
        400,
        (i) => (i % 25 == 0) ? 1.0 : 0.1,
      );
      // 60 BPM envelope (spikes every 50 samples) -> matches 120 BPM at 2.0x harmonic!
      final env60 = List<double>.generate(
        400,
        (i) => (i % 50 == 0) ? 1.0 : 0.1,
      );

      final plan = await OsmosisTransitionEngine.analyzeAsync(
        OsmosisAnalysisInput(
          trackA: OsmosisTrackMetrics(
            trackId: 'a',
            durationMs: 180000,
            onsetEnvelope: env120,
            envelopeHz: 50.0,
            vocalEnergyRatio: 0.12,
          ),
          trackB: OsmosisTrackMetrics(
            trackId: 'b',
            durationMs: 180000,
            onsetEnvelope: env60,
            envelopeHz: 50.0,
            vocalEnergyRatio: 0.15,
          ),
          mode: TransitionMode.osmosis,
        ),
      );

      expect(plan.useCrossfade, isTrue);
      expect(plan.reason, OsmosisPlanReason.osmosisBeatAligned);
      expect(plan.bpmA, closeTo(120.0, 2.0));
      expect(plan.harmonicRatio, 2.0);
      expect(plan.trackBRateNudge, inInclusiveRange(0.97, 1.03));
      expect(plan.overlapMs, 4000); // 8 beats @ 120 BPM = 4000 ms
    });

    test('Triggers Do No Harm gapless fallback on >6% BPM clash, same album, early silence, or vocal collision', () {
      const baseA = OsmosisTrackMetrics(
        trackId: 'a',
        durationMs: 180000,
        bpmHint: 120.0,
        vocalEnergyRatio: 0.15,
      );
      const clashB = OsmosisTrackMetrics(
        trackId: 'b',
        durationMs: 180000,
        bpmHint: 145.0,
        vocalEnergyRatio: 0.15,
      );

      final bpmMismatch = OsmosisTransitionEngine.analyze(
        const OsmosisAnalysisInput(
          trackA: baseA,
          trackB: clashB,
          mode: TransitionMode.osmosis,
        ),
      );
      expect(bpmMismatch.useCrossfade, isFalse);
      expect(bpmMismatch.reason, OsmosisPlanReason.doNoHarmBpmMismatch);

      // Goertzel vocal-presence probe: 1000 Hz vocal tone vs 80 Hz sub-bass tone.
      const sr = 22050;
      final vocalPcm = List<double>.generate(
        4096,
        (i) => math.sin(2.0 * math.pi * 1000.0 * i / sr),
      );
      final bassPcm = List<double>.generate(
        4096,
        (i) => math.sin(2.0 * math.pi * 80.0 * i / sr),
      );
      expect(
        OsmosisTransitionEngine.computeVocalBandEnergyRatio(vocalPcm, sampleRate: sr),
        greaterThan(0.65),
      );
      expect(
        OsmosisTransitionEngine.computeVocalBandEnergyRatio(bassPcm, sampleRate: sr),
        lessThan(0.1),
      );

      final vocalClash = OsmosisTransitionEngine.analyze(
        OsmosisAnalysisInput(
          trackA: OsmosisTrackMetrics(
            trackId: 'a',
            durationMs: 180000,
            bpmHint: 120.0,
            pcmSamples: vocalPcm,
          ),
          trackB: OsmosisTrackMetrics(
            trackId: 'b',
            durationMs: 180000,
            bpmHint: 120.0,
            pcmSamples: vocalPcm,
          ),
          mode: TransitionMode.osmosis,
        ),
      );
      expect(vocalClash.useCrossfade, isTrue);
      expect(vocalClash.reason, OsmosisPlanReason.doNoHarmVocalCollision);
      expect(vocalClash.overlapMs, OsmosisTransitionEngine.shortClashFadeMs);

      final sameAlbum = OsmosisTransitionEngine.analyze(
        const OsmosisAnalysisInput(
          trackA: baseA,
          trackB: OsmosisTrackMetrics(
            trackId: 'b2',
            durationMs: 180000,
            bpmHint: 120.0,
            vocalEnergyRatio: 0.1,
          ),
          mode: TransitionMode.osmosis,
          sameAlbumConsecutive: true,
        ),
      );
      expect(sameAlbum.useCrossfade, isFalse);
      expect(sameAlbum.reason, OsmosisPlanReason.doNoHarmSameAlbum);

      final silencePlan = OsmosisTransitionEngine.analyze(
        const OsmosisAnalysisInput(
          trackA: OsmosisTrackMetrics(
            trackId: 'a_sil',
            durationMs: 180000,
            bpmHint: 120.0,
            trailingSilenceMs: 4200,
          ),
          trackB: OsmosisTrackMetrics(
            trackId: 'b_sil',
            durationMs: 180000,
            bpmHint: 120.0,
          ),
          mode: TransitionMode.osmosis,
        ),
      );
      expect(silencePlan.useCrossfade, isFalse);
      expect(silencePlan.reason, OsmosisPlanReason.doNoHarmEarlySilence);
    });

    test('Equal-power fade maintains constant energy sum of squares == 1.0', () {
      for (var step = 0; step <= 10; step++) {
        final t = step / 10.0;
        final outG = OsmosisTransitionPlan.equalPowerOutGain(t);
        final inG = OsmosisTransitionPlan.equalPowerInGain(t);
        expect(outG * outG + inG * inG, closeTo(1.0, 1e-6));
      }
    });
  });

  group('CacheManager human-readable filenames & encryption toggle', () {
    late AppDatabase db;
    late Directory tempDir;
    late Directory docsDir;

    setUp(() async {
      db = AppDatabase(NativeDatabase.memory());
      tempDir = await Directory.systemTemp.createTemp('melo_2f_temp_');
      docsDir = await Directory.systemTemp.createTemp('melo_2f_docs_');
    });

    tearDown(() async {
      await db.close();
      if (await tempDir.exists()) await tempDir.delete(recursive: true);
      if (await docsDir.exists()) await docsDir.delete(recursive: true);
    });

    test('MeloFormatters.buildHumanReadableAudioFileName strips illegal chars and formats collisions', () {
      final clean = MeloFormatters.buildHumanReadableAudioFileName(
        artist: 'The: Weeknd / Live?',
        title: 'Starboy * "Remix" | <HQ>',
        ext: '.opus',
      );
      expect(clean, 'The Weeknd Live - Starboy Remix HQ.opus');

      final dup = MeloFormatters.buildHumanReadableAudioFileName(
        artist: 'The Weeknd',
        title: 'Starboy',
        ext: 'm4a',
        duplicateIndex: 2,
      );
      expect(dup, 'The Weeknd - Starboy (2).m4a');
    });

    test('Turning OFF encryption saves plain <Artist - Title.ext> while legacy .melo stays playable', () async {
      final crypto = MeloVaultCrypto(
        inMemoryOverrideKey: Uint8List.fromList(List<int>.generate(32, (i) => i + 1)),
      );
      final cache = CacheManager(
        dio: Dio(),
        downloadsDao: db.downloadsDao,
        tracksDao: db.tracksDao,
        settingsDao: db.settingsDao,
        lrclibService: LrclibService(dio: Dio(), lyricsDao: db.lyricsDao),
        vaultCrypto: crypto,
        tempDirProvider: () async => tempDir,
        docsDirProvider: () async => docsDir,
        resolveForDownload: (_, {qualityOverride, forceRefresh = false, excludedSources = const {}, cancelToken}) async => null,
      );

      final track1 = const Track(
        id: 'yt:plain_1',
        title: 'Blinding Lights',
        artist: 'The Weeknd',
        durationMs: 200000,
        source: 'youtube',
        sourceId: 'plain_1',
      );
      final track2 = const Track(
        id: 'yt:enc_2',
        title: 'After Hours',
        artist: 'The Weeknd',
        durationMs: 240000,
        source: 'youtube',
        sourceId: 'enc_2',
      );

      // 1. Encryption ON -> downloads as .melo inside melo_vault with human-readable stem.
      await cache.setEncryptDownloadsEnabled(true);
      final streamCacheDir = await cache.getStreamCacheDir();
      final cachedEnc = File(p.join(streamCacheDir.path, 'yt_enc_2.m4a'));
      await cachedEnc.writeAsBytes(List<int>.filled(4096, 42));

      final resEnc = await cache.enqueueDownload(track2);
      expect(resEnc.accepted, isTrue);
      final dlEnc = await db.downloadsDao.getCompletedDownload(track2.id);
      expect(dlEnc, isNotNull);
      expect(dlEnc!.filePath.toLowerCase(), endsWith('.melo'));
      expect(p.basename(dlEnc.filePath), 'The Weeknd - After Hours.melo');

      // 2. Turn OFF encryption -> downloads as plain .opus inside downloads/audio/!
      await cache.setEncryptDownloadsEnabled(false);
      expect(await cache.isEncryptDownloadsEnabled(), isFalse);

      final cachedPlain = File(p.join(streamCacheDir.path, 'yt_plain_1.opus'));
      await cachedPlain.writeAsBytes(List<int>.filled(4096, 99));

      final resPlain = await cache.enqueueDownload(track1);
      expect(resPlain.accepted, isTrue);
      final dlPlain = await db.downloadsDao.getCompletedDownload(track1.id);
      expect(dlPlain, isNotNull);
      expect(dlPlain!.filePath.toLowerCase(), endsWith('.opus'));
      expect(
        p.basename(dlPlain.filePath),
        'The Weeknd - Blinding Lights [plain_1].opus',
      );
      expect((await cache.getCachedFile(track1.id))?.path, dlPlain.filePath);

      // Verify previously encrypted .melo still resolves cleanly via MeloVaultServer!
      final vaultServer = MeloVaultServer(
        crypto: crypto,
        resolveVaultFile: (id) => cache.findVaultFileForTrack(id),
      );
      await vaultServer.start();
      addTearDown(vaultServer.stop);

      final resolver = StreamResolver(
        downloadsDao: db.downloadsDao,
        tracksDao: db.tracksDao,
        settingsDao: db.settingsDao,
        cacheLookup: cache,
        vaultServer: vaultServer,
      );
      final resolvedEnc = await resolver.resolve(track2);
      expect(resolvedEnc, isNotNull);
      expect(resolvedEnc!.uri, startsWith('http://127.0.0.1:'));

      final resolvedPlain = await resolver.resolve(track1);
      expect(resolvedPlain, isNotNull);
      expect(resolvedPlain!.isLocal, isTrue);
      expect(resolvedPlain.uri, dlPlain.filePath);
    });
  });

  group('Dual-deck Osmosis handoff, EQ/Speed & Not-Interested loop', () {
    late AppDatabase db;
    late Directory tempDir;
    late Directory docsDir;
    late _FakeEffectsDeck deckA;
    late _FakeEffectsDeck deckB;
    late MeloAudioHandler handler;

    setUp(() async {
      db = AppDatabase(NativeDatabase.memory());
      tempDir = await Directory.systemTemp.createTemp('melo_2f_hdl_t_');
      docsDir = await Directory.systemTemp.createTemp('melo_2f_hdl_d_');
      deckA = _FakeEffectsDeck();
      deckB = _FakeEffectsDeck();

      const trackA = Track(
        id: 'yt:a',
        title: 'Track One',
        artist: 'Artist One',
        durationMs: 180000,
        source: 'youtube',
        sourceId: 'a',
      );
      const trackB = Track(
        id: 'yt:b',
        title: 'Track Two',
        artist: 'Artist Two',
        durationMs: 180000,
        source: 'youtube',
        sourceId: 'b',
      );

      final resolver = StreamResolver(
        downloadsDao: db.downloadsDao,
        tracksDao: db.tracksDao,
        settingsDao: db.settingsDao,
        providers: [
          _StaticProvider({
            trackA.id: const ResolvedStream(
              uri: '/tmp/a.m4a',
              isLocal: true,
              format: 'm4a',
              bitrateKbps: 128,
              source: 'youtube',
            ),
            trackB.id: const ResolvedStream(
              uri: '/tmp/b.m4a',
              isLocal: true,
              format: 'm4a',
              bitrateKbps: 128,
              source: 'youtube',
            ),
          }),
        ],
      );

      final cache = CacheManager(
        dio: Dio(),
        downloadsDao: db.downloadsDao,
        tracksDao: db.tracksDao,
        settingsDao: db.settingsDao,
        lrclibService: LrclibService(dio: Dio(), lyricsDao: db.lyricsDao),
        tempDirProvider: () async => tempDir,
        docsDirProvider: () async => docsDir,
        resolveForDownload: (_, {qualityOverride, forceRefresh = false, excludedSources = const {}, cancelToken}) async => null,
      );

      handler = MeloAudioHandler(
        player: deckA,
        secondaryPlayer: deckB,
        streamResolver: resolver,
        cacheManager: cache,
        tracksDao: db.tracksDao,
        libraryDao: db.libraryDao,
        sponsorBlockService: SponsorBlockService(
          dio: Dio(),
          settingsDao: db.settingsDao,
        ),
        audioTelemetry: AudioTelemetry(),
        audioSessionSetup: AudioSessionSetup(
          session: _StubAudioSession(),
          isPlaying: () => false,
          onPause: () async {},
          onResume: () async {},
          onVolumeChange: (_) async {},
        ),
        trackMetricsProvider: (track, _) async => OsmosisTrackMetrics(
          trackId: track.id,
          durationMs: 180000,
          bpmHint: track.id == 'yt:a' ? 120.0 : 122.0, // +1.6% nudge
          vocalEnergyRatio: 0.1,
        ),
      );
      await handler.initialize();
    });

    tearDown(() async {
      await handler.dispose();
      await db.close();
      if (await tempDir.exists()) await tempDir.delete(recursive: true);
      if (await docsDir.exists()) await docsDir.delete(recursive: true);
    });

    test('Pre-buffers standby deck, starts Osmosis crossfade, promotes cleanly & restores speed', () async {
      const trackA = Track(
        id: 'yt:a',
        title: 'Track One',
        artist: 'Artist One',
        durationMs: 180000,
        source: 'youtube',
        sourceId: 'a',
      );
      const trackB = Track(
        id: 'yt:b',
        title: 'Track Two',
        artist: 'Artist Two',
        durationMs: 180000,
        source: 'youtube',
        sourceId: 'b',
      );

      await handler.playQueue([trackA, trackB]);
      expect(handler.currentTrack?.id, 'yt:a');
      expect(deckA.setSourceCalls, 1);

      // Tick to 19s remaining -> arms standby pre-buffering on deckB.
      deckA.emitPosition(const Duration(seconds: 161));
      await Future<void>.delayed(const Duration(milliseconds: 220));

      expect(handler.hasPreparedStandby, isTrue);
      expect(deckB.setSourceCalls, 1);
      expect(deckB.speed, closeTo(120.0 / 122.0, 0.005));

      // Tick inside overlap threshold (< 4000ms remaining) -> triggers Early Handoff + crossfade.
      deckA.emitPosition(const Duration(seconds: 177));
      await Future<void>.delayed(const Duration(milliseconds: 120));
      expect(handler.isCrossfading, isTrue);
      expect(handler.currentTrack?.id, 'yt:b');
      expect(deckB.playing, isTrue);

      // Outgoing Deck A completing mid-fade is cleanly ignored without double-advancing.
      deckA.emitCompleted();
      await Future<void>.delayed(const Duration(milliseconds: 120));
      expect(handler.currentTrack?.id, 'yt:b');

      // Seeking or finishing overlap settles fade cleanly & restores base speed.
      await handler.seek(const Duration(seconds: 1));
      expect(handler.isCrossfading, isFalse);
      expect(deckB.speed, closeTo(1.0, 1e-6));
    });

    test('EQ, Loudness Enhancer & Speed controllers persist settings and tune hardware deck', () async {
      final fxCtrl = AudioEffectsController(
        db.settingsDao,
        onChanged: (state) => handler.applyAudioEffects(state),
      );
      addTearDown(fxCtrl.dispose);

      await fxCtrl.selectPreset(EqPreset.bassBoost);
      await fxCtrl.setLoudnessEnabled(true);
      await fxCtrl.setPlaybackSpeed(1.25);

      expect(deckA.eqEnabled, isTrue);
      expect(deckA.lastEqBands.first, 5.5);
      expect(deckA.loudnessEnabled, isTrue);
      expect(deckA.speed, 1.25);
      expect(
        await db.settingsDao.getSetting(AppConstants.settingEqPreset),
        'bassBoost',
      );
      expect(
        await db.settingsDao.getSetting(AppConstants.settingPlaybackSpeed),
        '1.25',
      );
    });

    test('Disliking current track hides artist/track and immediately skips to next', () async {
      const trackA = Track(
        id: 'yt:a',
        title: 'Track One',
        artist: 'Artist One',
        durationMs: 180000,
        source: 'youtube',
        sourceId: 'a',
      );
      const trackB = Track(
        id: 'yt:b',
        title: 'Track Two',
        artist: 'Artist Two',
        durationMs: 180000,
        source: 'youtube',
        sourceId: 'b',
      );

      await handler.playQueue([trackA, trackB]);
      await db.libraryDao.hideTrack(trackA);
      await handler.skipOrStopTrack(trackA.id);

      expect(handler.currentTrack?.id, 'yt:b');
      final snapshot = await db.libraryDao.getHiddenFeedbackSnapshot();
      expect(snapshot.isTrackHidden(trackA), isTrue);
      expect(snapshot.isTrackHidden(trackB), isFalse);
    });
  });

  group('Now Playing Transition Selector & Audio Effects Sheet widgets', () {
    late AppDatabase db;
    late Directory tempDir;
    late Directory docsDir;
    late _FakeEffectsDeck deckA;
    late StreamResolver resolver;
    late CacheManager cache;
    late AudioTelemetry telemetry;
    late MeloAudioHandler handler;
    const track = Track(
      id: 'yt:ui_1',
      title: 'Starboy',
      artist: 'The Weeknd',
      durationMs: 210000,
      source: 'youtube',
      sourceId: 'ui_1',
    );

    setUp(() async {
      db = AppDatabase(NativeDatabase.memory());
      tempDir = await Directory.systemTemp.createTemp('melo_2f_w_t_');
      docsDir = await Directory.systemTemp.createTemp('melo_2f_w_d_');
      deckA = _FakeEffectsDeck();
      resolver = StreamResolver(
        downloadsDao: db.downloadsDao,
        tracksDao: db.tracksDao,
        settingsDao: db.settingsDao,
        providers: [
          _StaticProvider({
            track.id: const ResolvedStream(
              uri: '/tmp/ui1.m4a',
              isLocal: true,
              format: 'm4a',
              bitrateKbps: 128,
              source: 'youtube',
            ),
          }),
        ],
      );
      cache = CacheManager(
        dio: Dio(),
        downloadsDao: db.downloadsDao,
        tracksDao: db.tracksDao,
        settingsDao: db.settingsDao,
        lrclibService: LrclibService(dio: Dio(), lyricsDao: db.lyricsDao),
        tempDirProvider: () async => tempDir,
        docsDirProvider: () async => docsDir,
        resolveForDownload: (_, {qualityOverride, forceRefresh = false, excludedSources = const {}, cancelToken}) async => null,
      );
      telemetry = AudioTelemetry(
        channel: const EventChannel('com.melo.mobile/step2f_test_telemetry'),
        hasRecordAudioPermission: () async => false,
      );
      handler = MeloAudioHandler(
        player: deckA,
        streamResolver: resolver,
        cacheManager: cache,
        tracksDao: db.tracksDao,
        libraryDao: db.libraryDao,
        sponsorBlockService: SponsorBlockService(
          dio: Dio(),
          settingsDao: db.settingsDao,
        ),
        audioTelemetry: telemetry,
        audioSessionSetup: AudioSessionSetup(
          session: _StubAudioSession(),
          isPlaying: () => false,
          onPause: () async {},
          onResume: () async {},
          onVolumeChange: (_) async {},
        ),
      );
      await handler.initialize();
      await handler.playTrack(track);
    });

    tearDown(() async {
      await handler.dispose();
      await telemetry.dispose();
      await db.close();
      if (await tempDir.exists()) await tempDir.delete(recursive: true);
      if (await docsDir.exists()) await docsDir.delete(recursive: true);
    });

    testWidgets('Transition pill opens 3-mode sheet and updates live pill badge', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(412, 915);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            streamResolverProvider.overrideWithValue(resolver),
            cacheManagerProvider.overrideWithValue(cache),
            audioHandlerProvider.overrideWithValue(handler),
            currentLyricsProvider.overrideWith(
              (_) async => const LyricsDocument(trackId: 'yt:ui_1'),
            ),
          ],
          child: MaterialApp(
            theme: OledTheme.darkTheme,
            home: const NowPlayingScreen(),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 80));

      expect(find.text('Osmosis • Auto'), findsOneWidget);

      await tester.tap(find.byKey(const Key('now_playing_transition_pill')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));

      expect(find.text('Track Transitions'), findsOneWidget);
      expect(find.byKey(const Key('transition_mode_osmosis')), findsOneWidget);
      expect(find.byKey(const Key('transition_mode_timed')), findsOneWidget);
      expect(find.byKey(const Key('transition_mode_off')), findsOneWidget);

      await tester.tap(find.byKey(const Key('transition_mode_timed')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      await tester.tap(find.byKey(const Key('crossfade_preset_7s')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));

      // Dismiss sheet and verify live pill updated to Crossfade • 7s.
      Navigator.of(tester.element(find.text('Track Transitions'))).pop();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      expect(find.text('Crossfade • 7s'), findsOneWidget);

      // Open Sound & Speed sheet and pick Vocal Clarity + 1.25x.
      await tester.tap(find.byKey(const Key('now_playing_effects_pill')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      expect(find.text('Vocal Clarity'), findsOneWidget);
      await tester.tap(find.byKey(const Key('eq_preset_vocalClarity')));
      await tester.pump();
      await tester.tap(find.byKey(const Key('playback_speed_1.25x')));
      await tester.pump();

      expect(deckA.eqEnabled, isTrue);
      expect(deckA.speed, 1.25);

      Navigator.of(tester.element(find.text('Vocal Clarity'))).pop();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 50));
    });
  });

  group('Home artwork fallback & FluidWavy DesktopProgressBar', () {
    test('Home starter tracks never use 16:9 i.ytimg.com frames and deleted local covers fall back cleanly without 16:9 frames', () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final resolver = StreamResolver(
        downloadsDao: db.downloadsDao,
        tracksDao: db.tracksDao,
        settingsDao: db.settingsDao,
        providers: const [],
      );

      for (final starter in RecommendationService.curatedStarterTracks) {
        expect(ArtworkUpgradeService.isVideoFrameThumbnail(starter.artworkUrl), isFalse);
      }

      const staleYt = Track(
        id: 'yt:J7p4bzqLvCw',
        title: 'Blinding Lights',
        artist: 'The Weeknd',
        durationMs: 200000,
        artworkUrl: '/nonexistent/cache/yt_J7p4bzqLvCw.jpg',
        source: 'youtube',
        sourceId: 'J7p4bzqLvCw',
      );
      await db.tracksDao.upsertTrack(staleYt);
      await db.libraryDao.recordHistory(trackId: staleYt.id);

      // Existing official square artwork must not be wiped when re-upserted with null.
      await db.tracksDao.upsertTrack(
        const Track(
          id: 'yt:preserve_art',
          title: 'Preserve Cover',
          artist: 'Artist',
          durationMs: 180000,
          artworkUrl: 'https://lh3.googleusercontent.com/cover=w544-h544-l90-rj',
          source: 'jiosaavn',
          sourceId: 'preserve_art',
        ),
      );
      await db.tracksDao.upsertTrack(
        const Track(
          id: 'yt:preserve_art',
          title: 'Preserve Cover',
          artist: 'Artist',
          durationMs: 180000,
          artworkUrl: null,
          source: 'jiosaavn',
          sourceId: 'preserve_art',
        ),
      );
      final kept = await db.tracksDao.getTrackById('yt:preserve_art');
      expect(kept?.artworkUrl, 'https://lh3.googleusercontent.com/cover=w544-h544-l90-rj');

      final recService = RecommendationService(
        libraryDao: db.libraryDao,
        streamResolver: resolver,
        discoveryFetcher: (_, _) async => const [],
      );
      final feed = await recService.buildHomeFeed(allowNetwork: false);
      expect(feed.recentlyPlayed.first.artworkUrl, isNull);
      expect(
        ArtworkUpgradeService.isVideoFrameThumbnail(feed.recentlyPlayed.first.artworkUrl),
        isFalse,
      );
    });

    testWidgets('FluidWavy DesktopProgressBar animates while playing and seeks cleanly on drag release', (
      tester,
    ) async {
      final seeks = <Duration>[];
      await tester.pumpWidget(
        MaterialApp(
          theme: OledTheme.darkTheme,
          home: Scaffold(
            body: Center(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 20),
                child: DesktopProgressBar(
                  key: const Key('fluid_wavy_progress_test'),
                  position: const Duration(seconds: 30),
                  duration: const Duration(seconds: 180),
                  isPlaying: true,
                  accentColor: const Color(0xFFE11D48),
                  onSeek: seeks.add,
                ),
              ),
            ),
          ),
        ),
      );

      await tester.pump(const Duration(milliseconds: 50));
      expect(find.text('0:30'), findsOneWidget);
      expect(find.text('-2:30'), findsOneWidget);

      final barFinder = find.byKey(const Key('fluid_wavy_progress_test'));
      final gesture = await tester.startGesture(tester.getCenter(barFinder));
      await tester.pump(const Duration(milliseconds: 20));
      await gesture.moveBy(const Offset(40, 0));
      await tester.pump(const Duration(milliseconds: 20));
      expect(seeks, isEmpty);
      await gesture.up();
      await tester.pump();
      expect(seeks.length, 1);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    });
  });
}
