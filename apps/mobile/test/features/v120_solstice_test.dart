import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mobile/audio/audio_providers.dart';
import 'package:mobile/audio/cache_manager.dart';
import 'package:mobile/audio/solstice_engine.dart';
import 'package:mobile/audio/solstice_planner.dart';
import 'package:mobile/core/audio/audio_effects_controller.dart';
import 'package:mobile/core/audio/osmosis_transition_engine.dart';
import 'package:mobile/core/theme/oled_tokens.dart';
import 'package:mobile/data/db/app_database.dart';
import 'package:mobile/data/lyrics/lrclib_service.dart';
import 'package:mobile/data/models/download_item.dart';
import 'package:mobile/data/models/track.dart';
import 'package:mobile/data/providers/audio_provider.dart';
import 'package:mobile/data/providers/stream_resolver.dart';
import 'package:mobile/data/vault/melo_vault_crypto.dart';
import 'package:mobile/features/player/transition_mode_sheet.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

class _FakeBackend implements SolsticeInferenceBackend {
  int beatCalls = 0;
  int vocalCalls = 0;
  int releaseCalls = 0;
  List<int>? lastBeatDims;
  List<int>? lastVocalDims;
  bool failBeat = false;
  String? errorCodeOverride;

  @override
  String? get lastErrorCode => errorCodeOverride;

  @override
  Future<({List<double> beatLogits, List<double> downbeatLogits})?>
  runBeatTracker(Float32List melFlat, int frames, int mels) async {
    lastBeatDims = [1, frames, mels];
    if (failBeat) {
      errorCodeOverride ??= 'TENSOR_ERR';
      return null;
    }
    beatCalls++;
    final beats = List<double>.filled(frames, -4.0);
    final downs = List<double>.filled(frames, -4.0);
    // 50 Hz fps, spike every 25 frames => 120 BPM; every 100 frames => downbeat
    for (var i = 0; i < frames; i += 25) {
      beats[i] = 3.5;
      if (i % 100 == 0) downs[i] = 3.2;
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
    lastVocalDims = [1, channels, bins, frames];
    vocalCalls++;
    return List<double>.generate(
      usableFrames,
      (i) => i < usableFrames ~/ 2 ? 0.8 : 0.1,
    );
  }

  @override
  Future<void> releaseSessions() async {
    releaseCalls++;
  }
}

Track _track(String id, {int durationMs = 210000, String title = 'Groove'}) {
  return Track(
    id: id,
    title: title,
    artist: 'Artist $id',
    durationMs: durationMs,
    source: 'local',
    sourceId: id,
    localPath: '/storage/emulated/0/Music/$id.mp3',
  );
}

SolsticeTrackProfile _profile({
  required String id,
  double bpm = 120.0,
  double confidence = 0.88,
  int durationMs = 180000,
  List<int>? tailDownbeatsMs,
  List<double>? tailVocalMask,
  List<int>? headDownbeatsMs,
  List<double>? headVocalMask,
}) {
  return SolsticeTrackProfile(
    trackId: id,
    durationMs: durationMs,
    bpm: bpm,
    beatConfidence: confidence,
    tailWindowStartMs: durationMs - 30000,
    tailFrameRateHz: 10.0,
    headFrameRateHz: 10.0,
    tailBeatsMs: tailDownbeatsMs ?? [156000, 160000, 164000, 168000, 172000],
    tailDownbeatsMs: tailDownbeatsMs ?? [156000, 160000, 164000, 168000, 172000],
    tailVocalMask: tailVocalMask ?? List<double>.filled(300, 0.1),
    headBeatsMs: headDownbeatsMs ?? [0, 2000, 4000, 6000, 8000],
    headDownbeatsMs: headDownbeatsMs ?? [0, 2000, 4000, 6000, 8000],
    headVocalMask: headVocalMask ?? List<double>.filled(300, 0.1),
    analyzedAtMs: 1700000000000,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Pass 2 Task 1 & 3 - TransitionMode 4-mode UI, Osmosis isolation & Solstice planner', () {
    test('TransitionMode defines Off, Timed, Osmosis, and Solstice cleanly while preserving Osmosis DSP', () {
      expect(TransitionMode.values, hasLength(4));
      expect(TransitionMode.fromStorage('solstice'), TransitionMode.solstice);
      expect(TransitionMode.fromStorage('osmosis'), TransitionMode.osmosis);
      expect(TransitionMode.solstice.title, 'Solstice');
      expect(TransitionMode.solstice.shortLabel, 'Solstice');
      expect(
        TransitionMode.solstice.subtitle,
        'Beat & vocal-aware mixing.',
      );
      expect(
        const TransitionPreferences(mode: TransitionMode.solstice).pillLabel,
        'Solstice • Auto',
      );

      // Existing Osmosis DSP unchanged.
      final osmosisPlan = OsmosisTransitionEngine.analyze(
        const OsmosisAnalysisInput(
          trackA: OsmosisTrackMetrics(
            trackId: 'oa',
            durationMs: 200000,
            bpmHint: 120,
            vocalEnergyRatio: 0.15,
          ),
          trackB: OsmosisTrackMetrics(
            trackId: 'ob',
            durationMs: 200000,
            bpmHint: 122,
            vocalEnergyRatio: 0.15,
          ),
          mode: TransitionMode.osmosis,
        ),
      );
      expect(osmosisPlan.reason, OsmosisPlanReason.osmosisBeatAligned);
    });

    testWidgets('TransitionModeSheet renders all 4 monochrome pills (Off · Crossfade · Osmosis · Solstice)', (tester) async {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final dao = db.settingsDao;
      final ctrl = TransitionController(dao);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            transitionControllerProvider.overrideWith((_) => ctrl),
            solsticeStatusProvider.overrideWith(
              (_) => Stream.value(const SolsticeTransitionStatus.analyzing()),
            ),
          ],
          child: const MaterialApp(
            home: Scaffold(body: TransitionModeSheet()),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('transition_pill_off')), findsOneWidget);
      expect(find.byKey(const Key('transition_pill_timed')), findsOneWidget);
      expect(find.byKey(const Key('transition_pill_osmosis')), findsOneWidget);
      expect(find.byKey(const Key('transition_pill_solstice')), findsOneWidget);
      expect(find.text('Solstice'), findsWidgets);
      expect(find.textContaining('Offline AI'), findsNothing);
      expect(
        find.text('Beat & vocal-aware mixing.'),
        findsOneWidget,
      );

      await tester.tap(find.byKey(const Key('transition_pill_solstice')));
      await tester.pump();
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 80)),
      );
      await tester.pump();
      expect(ctrl.state.mode, TransitionMode.solstice);
      expect(await dao.getSetting('transition_mode'), 'solstice');
      expect(find.byKey(const Key('solstice_status_readout')), findsOneWidget);
      expect(find.text('SOLSTICE · ANALYZING NEXT MIX'), findsOneWidget);
    });

    test('SolsticePlanner picks vocal-free overlap window, snaps downbeats & clamps tempo to [0.92, 1.10]', () {
      // Outgoing tail: high vocals from 0..10s (150s..160s), instrumental from 10s..30s (160s..180s).
      final tailMask = List<double>.generate(
        300,
        (i) => i < 100 ? 0.85 : 0.08,
      );
      // Incoming head: instrumental from 0..12s, heavy vocals after 12s.
      final headMask = List<double>.generate(
        300,
        (i) => i > 120 ? 0.85 : 0.08,
      );

      final profA = _profile(
        id: 'a',
        bpm: 124.0,
        tailVocalMask: tailMask,
        tailDownbeatsMs: [154000, 160000, 164000, 170000],
      );
      final profB = _profile(
        id: 'b',
        bpm: 240.0, // double-time 120.0 * 2.0 => ratio 124 / 120 = 1.0333 inside [0.92, 1.10]!
        headVocalMask: headMask,
        headDownbeatsMs: [0, 4000, 14000],
      );

      final res = SolsticePlanner.plan(
        profileA: profA,
        profileB: profB,
        trackA: _track('a', durationMs: 180000),
        trackB: _track('b', durationMs: 180000),
      );

      expect(res.usedSolsticeAi, isTrue);
      expect(res.plan.reason, OsmosisPlanReason.solsticeBeatVocalAligned);
      expect(res.plan.harmonicRatio, 0.5);
      expect(res.plan.trackBRateNudge, closeTo(124.0 / 120.0, 0.002));
      // Chosen outgoing exit must be inside vocal-free outro (>= 160000 ms => offset <= 20000ms).
      expect(res.plan.startOffsetBeforeEndMs, lessThanOrEqualTo(20000));
      // Chosen incoming entry must avoid heavy vocals after 12s.
      expect(res.plan.trackBEntryOffsetMs, lessThanOrEqualTo(4000));
    });

    test('SolsticePlanner trims intro silence to downbeat, uses vocal-aware Phase Mix on wide BPM gaps, and falls back on low confidence', () {
      final lowConf = SolsticePlanner.plan(
        profileA: _profile(id: 'a', bpm: 120, confidence: 0.42),
        profileB: _profile(id: 'b', bpm: 120, confidence: 0.90),
        trackA: _track('a'),
        trackB: _track('b'),
      );
      expect(lowConf.usedSolsticeAi, isFalse);
      expect(lowConf.fallbackCode, 'LOW_CONF');
      expect(lowConf.plan.useCrossfade, isTrue);

      // Divergent BPMs (120 -> 92) with high confidence still execute vocal-aware Phase Mix (rate = 1.0x).
      final phaseMix = SolsticePlanner.plan(
        profileA: _profile(id: 'a', bpm: 120, confidence: 0.90),
        profileB: SolsticeTrackProfile(
          trackId: 'b',
          durationMs: 180000,
          bpm: 92,
          beatConfidence: 0.90,
          headSilenceEndMs: 3200,
          tailWindowStartMs: 150000,
          tailBeatsMs: const [156000, 160000, 164000, 168000, 172000],
          tailDownbeatsMs: const [156000, 160000, 164000, 168000, 172000],
          tailVocalMask: List<double>.filled(300, 0.1),
          headBeatsMs: const [500, 3500, 7500, 11500],
          headDownbeatsMs: const [500, 3500, 7500, 11500],
          headVocalMask: List<double>.filled(300, 0.1),
          analyzedAtMs: 1700000000000,
        ),
        trackA: _track('a'),
        trackB: _track('b'),
      );
      expect(phaseMix.usedSolsticeAi, isFalse);
      expect(phaseMix.fallbackCode, 'BPM_CLASH');
      expect(phaseMix.plan.useCrossfade, isTrue);
      expect(phaseMix.plan.overlapMs, OsmosisTransitionEngine.shortClashFadeMs);
      expect(phaseMix.plan.trackBEntryOffsetMs, greaterThanOrEqualTo(3200));

      final phaseStatus = SolsticeTransitionStatus.fromOutcome(phaseMix);
      expect(phaseStatus.state, SolsticeStatusState.fallback);
    });
  });

  group('Pass 2 Task 3 & 4 - SolsticeEngine cache, guards, idle release & bundled MIT ONNX assets', () {
    test('Skips tracks < 45s or podcasts, caches repeat tracks, and releases sessions on pause/disable', () async {
      final cacheDir = await Directory.systemTemp.createTemp('solstice_test_');
      addTearDown(() async {
        if (await cacheDir.exists()) await cacheDir.delete(recursive: true);
      });

      final backend = _FakeBackend();
      var decodeCalls = 0;
      final engine = SolsticeEngine(
        backend: backend,
        cache: SolsticeProfileCache(dirProvider: () async => cacheDir),
        idleReleaseDuration: const Duration(milliseconds: 50),
        pcmDecoder: (path, {required startMs, required durationMs, required targetSampleRate}) async {
          decodeCalls++;
          // Return 5s (>= 8 beats @ 120 BPM) of waveform at targetSampleRate.
          return Float32List(targetSampleRate * 5);
        },
      );
      addTearDown(engine.dispose);

      final shortProf = await engine.getOrAnalyzeTrack(
        track: _track('short', durationMs: 32000),
        stream: const ResolvedStream(
          uri: '/local/short.mp3',
          source: 'local',
          bitrateKbps: 320,
          format: 'mp3',
          isLocal: true,
        ),
      );
      expect(shortProf, isNull);
      expect(decodeCalls, 0);

      final podProf = await engine.getOrAnalyzeTrack(
        track: _track('pod', title: 'Tech Talk Podcast Episode 12', durationMs: 1800000),
        stream: const ResolvedStream(
          uri: '/local/pod.mp3',
          source: 'local',
          bitrateKbps: 128,
          format: 'mp3',
          isLocal: true,
        ),
      );
      expect(podProf, isNull);
      expect(decodeCalls, 0);

      final musicTrack = _track('song1', title: 'After Hours', durationMs: 180000);
      const localStream = ResolvedStream(
        uri: '/local/song1.mp3',
        source: 'local',
        bitrateKbps: 320,
        format: 'mp3',
        isLocal: true,
      );
      final first = await engine.getOrAnalyzeTrack(
        track: musicTrack,
        stream: localStream,
      );
      expect(first, isNotNull);
      expect(first!.bpm, closeTo(120.0, 2.0));
      expect(backend.beatCalls, 2); // head + tail

      final cachedSecond = await engine.getOrAnalyzeTrack(
        track: musicTrack,
        stream: localStream,
      );
      expect(cachedSecond, isNotNull);
      expect(backend.beatCalls, 2); // cached -> zero re-inference!

      engine.onPlaybackPaused();
      await Future<void>.delayed(const Duration(milliseconds: 90));
      expect(backend.releaseCalls, 1);

      await engine.getOrAnalyzeTrack(
        track: _track('song2', durationMs: 180000),
        stream: localStream,
      );
      await engine.onModeDisabled();
      expect(backend.releaseCalls, 2);
    });

    test('Bundled MIT-licensed beat_this .onnx asset and MODELS_LICENSE.txt are present (open-unmix removed)', () {
      // Support running `flutter test` from `apps/mobile` or repo root.
      final modelsDir = Directory('assets/models').existsSync()
          ? Directory('assets/models')
          : Directory('apps/mobile/assets/models');
      expect(modelsDir.existsSync(), isTrue);

      final beatModel = File(p.join(modelsDir.path, 'beat_this_final0_q8.onnx'));
      final vocalModel = File(p.join(modelsDir.path, 'vocals_umxhq_int8.onnx'));
      final license = File(p.join(modelsDir.path, 'MODELS_LICENSE.txt'));

      expect(beatModel.existsSync(), isTrue);
      expect(beatModel.lengthSync(), 23138816);
      expect(vocalModel.existsSync(), isFalse);
      expect(license.existsSync(), isTrue);
      final licenseText = license.readAsStringSync();
      expect(licenseText, contains('Beat This!'));
      expect(licenseText, isNot(contains('Open-Unmix')));
      expect(licenseText, contains('MIT License'));
      expect(OledTokens.oledBlack, const Color(0xFF000000));
    });

    test('Offline AES-256-CTR .melo downloads decrypt to temporary plaintext audio, decode, and clean up temp file', () async {
      final tempDir = await Directory.systemTemp.createTemp('solstice_melo_dec_');
      addTearDown(() async {
        if (await tempDir.exists()) await tempDir.delete(recursive: true);
      });

      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);

      final crypto = MeloVaultCrypto(
        inMemoryOverrideKey: Uint8List.fromList(List<int>.filled(32, 9)),
      );
      final plainBytes = Uint8List.fromList(
        List<int>.generate(4096, (i) => (i * 13) & 0xFF),
      );
      final plainSrc = File(p.join(tempDir.path, 'orig.m4a'))
        ..writeAsBytesSync(plainBytes);
      final meloFile = File(p.join(tempDir.path, 'vault.melo'));
      await crypto.encryptFileToMelo(
        plainSrc,
        meloFile,
        containerExt: 'm4a',
      );

      const vaultTrack = Track(
        id: 'yt:melo_offline_1',
        title: 'Offline Vault Groove',
        artist: 'Test Artist',
        durationMs: 195000,
        source: 'youtube',
        sourceId: 'melo_offline_1',
      );
      await db.tracksDao.upsertTrack(vaultTrack);
      await db.downloadsDao.upsertDownload(
        DownloadItem(
          trackId: vaultTrack.id,
          filePath: meloFile.path,
          format: 'm4a',
          sizeBytes: plainBytes.length,
          status: DownloadStatus.completed,
          progress: 1.0,
          downloadedAt: DateTime(2026, 12, 20),
        ),
      );

      final dio = Dio();
      final cacheManager = CacheManager(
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
      );
      addTearDown(cacheManager.dispose);

      String? decodedPath;
      Uint8List? decodedBytes;
      final backend = _FakeBackend();
      final engine = SolsticeEngine(
        backend: backend,
        cache: SolsticeProfileCache(dirProvider: () async => tempDir),
        localAudioResolver: (track, stream, {required headOnly}) =>
            cacheManager.resolveAudioForSolstice(track, stream: stream),
        pcmDecoder: (path, {required startMs, required durationMs, required targetSampleRate}) async {
          decodedPath = path;
          decodedBytes ??= await File(path).readAsBytes();
          return Float32List(targetSampleRate * 5);
        },
      );
      addTearDown(engine.dispose);

      final profile = await engine.getOrAnalyzeTrack(
        track: vaultTrack,
        stream: const ResolvedStream(
          uri: 'http://127.0.0.1:45123/vault/yt:melo_offline_1?token=abc',
          isLocal: true,
          format: 'm4a',
          bitrateKbps: 256,
          source: 'youtube',
          resolvedFromTier: 'tier2_download',
        ),
      );

      expect(profile, isNotNull);
      expect(decodedPath, isNotNull);
      expect(decodedPath!.endsWith('.m4a'), isTrue);
      expect(decodedPath!.endsWith('.melo'), isFalse);
      expect(decodedBytes, equals(plainBytes));
      // Temp file deleted cleanly after decode finished.
      expect(File(decodedPath!).existsSync(), isFalse);
    });

    test('StreamResolver prefers completed Tier 1 local file over remote memory cache and SolsticeEngine emits live status', () async {
      final tempDir = await Directory.systemTemp.createTemp('solstice_online_');
      addTearDown(() async {
        if (await tempDir.exists()) await tempDir.delete(recursive: true);
      });

      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final lookup = DelegatingStreamCacheLookup();
      final dio = Dio();
      final cacheManager = CacheManager(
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
      );
      lookup.delegate = cacheManager;
      addTearDown(cacheManager.dispose);

      const remoteTrack = Track(
        id: 'yt:online_prewarm',
        title: 'Online Hit',
        artist: 'Test Artist',
        durationMs: 200000,
        source: 'youtube',
        sourceId: 'online_prewarm',
      );
      await db.tracksDao.upsertTrack(remoteTrack);

      final resolver = StreamResolver(
        downloadsDao: db.downloadsDao,
        tracksDao: db.tracksDao,
        settingsDao: db.settingsDao,
        cacheLookup: lookup,
        providers: [
          _MockStreamProvider(
            sourceKey: 'youtube',
            result: const ResolvedStream(
              uri: 'https://cdn.example.com/audio.m4a',
              isLocal: false,
              format: 'm4a',
              bitrateKbps: 160,
              source: 'youtube',
            ),
          ),
        ],
      );

      // Step 1: Pre-resolve caches HTTP stream in _memoryResolvedCache.
      final first = await resolver.resolve(remoteTrack);
      expect(first?.isLocal, isFalse);

      // Step 2: Background prefetch finishes writing into stream_cache/.
      final streamCacheDir = await cacheManager.getStreamCacheDir();
      final cachedFile = File(p.join(streamCacheDir.path, 'yt_online_prewarm.m4a'))
        ..writeAsBytesSync(const [1, 2, 3, 4, 5, 6]);

      // Step 3: Next resolve MUST return Tier 1 local file (NOT stale remote memory cache!).
      final second = await resolver.resolve(remoteTrack);
      expect(second?.isLocal, isTrue);
      expect(second?.resolvedFromTier, 'tier1_cache');
      expect(second?.uri, cachedFile.path);

      // Verify tensor shapes & status transitions (BEAT LOCK + FALLBACK).
      final backend = _FakeBackend();
      final engine = SolsticeEngine(
        backend: backend,
        cache: SolsticeProfileCache(dirProvider: () async => tempDir),
        pcmDecoder: (path, {required startMs, required durationMs, required targetSampleRate}) async {
          // Return audio with 2s silent intro followed by strong signal.
          final total = targetSampleRate * 5;
          final pcm = Float32List(total);
          for (var i = targetSampleRate * 2; i < total; i++) {
            pcm[i] = 0.25 * math.sin(i * 0.05);
          }
          return pcm;
        },
      );
      addTearDown(engine.dispose);

      final outcome = await engine.planTransition(
        trackA: remoteTrack,
        streamA: second!,
        trackB: _track('b_local', durationMs: 200000),
        streamB: const ResolvedStream(
          uri: '/local/b.mp3',
          isLocal: true,
          format: 'mp3',
          bitrateKbps: 320,
          source: 'local',
        ),
        durationAMs: 200000,
        durationBMs: 200000,
      );
      expect(outcome.usedSolsticeAi, isTrue);
      expect(backend.lastBeatDims, [1, 251, 128]);
      expect(backend.lastVocalDims, isNull);
      expect(engine.currentStatus.state, SolsticeStatusState.beatLock);
      expect(engine.currentStatus.displayLabel, contains('SOLSTICE · BEAT LOCK'));

      // Verify explicit fallback status code on tensor error.
      backend.failBeat = true;
      await engine.planTransition(
        trackA: _track('fail_a', durationMs: 180000),
        streamA: const ResolvedStream(
          uri: '/local/fa.mp3',
          isLocal: true,
          format: 'mp3',
          bitrateKbps: 320,
          source: 'local',
        ),
        trackB: _track('fail_b', durationMs: 180000),
        streamB: const ResolvedStream(
          uri: '/local/fb.mp3',
          isLocal: true,
          format: 'mp3',
          bitrateKbps: 320,
          source: 'local',
        ),
        durationAMs: 180000,
        durationBMs: 180000,
      );
      expect(engine.currentStatus.state, SolsticeStatusState.fallback);
      expect(engine.currentStatus.displayLabel, 'SOLSTICE · SMOOTH FADE');
      expect(engine.lastDiagnosticStatus, 'SOLSTICE · FALLBACK (TENSOR_ERR)');
    });
  });
}

class _MockStreamProvider implements AudioSourceProvider {
  const _MockStreamProvider({required this.sourceKey, required this.result});
  @override
  final String sourceKey;
  final ResolvedStream result;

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
  }) async => result;
}
