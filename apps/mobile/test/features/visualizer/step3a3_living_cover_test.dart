import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:audio_service/audio_service.dart';
import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mobile/audio/audio_providers.dart';
import 'package:mobile/audio/audio_telemetry.dart';
import 'package:mobile/audio/cache_manager.dart';
import 'package:mobile/audio/melo_audio_handler.dart';
import 'package:mobile/core/color/palette_extractor.dart';
import 'package:mobile/core/constants/app_constants.dart';
import 'package:mobile/core/theme/oled_tokens.dart';
import 'package:mobile/data/db/app_database.dart';
import 'package:mobile/data/lyrics/lrclib_service.dart';
import 'package:mobile/data/models/audio_telemetry_frame.dart';
import 'package:mobile/data/models/download_item.dart';
import 'package:mobile/data/models/lyric_models.dart';
import 'package:mobile/data/models/track.dart';
import 'package:mobile/data/providers/lossless_addon_provider.dart';
import 'package:mobile/data/providers/stream_resolver.dart';
import 'package:mobile/data/services/recommendation_service.dart';
import 'package:mobile/data/vault/melo_vault_crypto.dart';
import 'package:mobile/features/cinema/cinema_mode_screen.dart';
import 'package:mobile/features/lyrics/lyric_viewport.dart';
import 'package:mobile/features/player/now_playing_screen.dart';
import 'package:mobile/features/player/sleep_timer_controller.dart';
import 'package:mobile/features/settings/settings_screen.dart';
import 'package:mobile/features/visualizer/living_cover/focus_pocket_controller.dart';
import 'package:mobile/features/visualizer/living_cover/living_cover_backdrop_prefs.dart';
import 'package:mobile/features/visualizer/living_cover/living_cover_painter.dart';
import 'package:mobile/features/visualizer/living_cover/living_cover_view.dart';

class _FakeLivingCoverAudioHandler extends BaseAudioHandler
    implements MeloAudioHandler {
  int pauseCalls = 0;
  int playCalls = 0;

  @override
  double get volume => 1.0;

  @override
  Stream<SleepTimerState> get sleepTimerStream => const Stream.empty();

  @override
  Stream<MeloRepeatMode> get repeatModeStream =>
      Stream<MeloRepeatMode>.value(MeloRepeatMode.off);

  @override
  Stream<bool> get shuffleStream => Stream<bool>.value(false);

  @override
  Stream<ResolvedStream?> get currentResolvedStreamStream =>
      Stream<ResolvedStream?>.value(null);

  @override
  Stream<int> get currentIndexStream => Stream<int>.value(0);

  @override
  Stream<List<bool>> get autoplayFlagsStream =>
      Stream<List<bool>>.value(const <bool>[]);

  @override
  Stream<bool> get autoplayEnabledStream => Stream<bool>.value(false);

  @override
  bool get isAutoplayEnabled => true;

  @override
  Future<void> setAutoplayEnabled(bool enabled) async {}

  @override
  void configureSleepAndAutoplayHooks({
    Future<List<Track>> Function(Track seedTrack, Set<String> excludeIds)?
    autoplayFetcher,
    Future<bool> Function()? onBeforeTrackAdvance,
  }) {}

  @override
  void configureRecommendationHooks({
    radioService,
    recommendationEngine,
    Future<void> Function(bool enabled)? onAutoplayChanged,
  }) {}

  @override
  Future<void> setVolume(double volume) async {}

  @override
  Future<void> pause() async {
    pauseCalls++;
  }

  @override
  Future<void> play() async {
    playCalls++;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Future<ui.Image> _makeTestRgbaImage({int width = 32, int height = 32}) {
  final bytes = Uint8List(width * height * 4);
  for (var i = 0; i < bytes.length; i += 4) {
    bytes[i] = 225;
    bytes[i + 1] = 29;
    bytes[i + 2] = 72;
    bytes[i + 3] = 255;
  }
  final completer = Completer<ui.Image>();
  ui.decodeImageFromPixels(
    bytes,
    width,
    height,
    ui.PixelFormat.rgba8888,
    completer.complete,
  );
  return completer.future;
}

void main() {
  group('Phase 3A-3 — FocusPocketController & LivingCoverEngineState', () {
    test(
      'reassigns coordinates ONLY while opacity == 0 during rest and obeys Portrait y in [22%, 72%]',
      () {
        final ctrl = FocusPocketController(random: math.Random(42));
        expect(ctrl.pockets.length, 2);

        for (final p in ctrl.pockets) {
          expect(p.py, inInclusiveRange(22.0, 72.0));
          expect(p.px, inInclusiveRange(15.0, 85.0));
        }

        var previousCoords = [
          for (final p in ctrl.pockets) (p.px, p.py, p.phase, p.baseOpacity),
        ];

        for (var step = 0; step < 300; step++) {
          ctrl.step(0.08, isPortrait: true, hasArt: true);
          for (var i = 0; i < ctrl.pockets.length; i++) {
            final p = ctrl.pockets[i];
            final prev = previousCoords[i];
            if (p.px != prev.$1 || p.py != prev.$2) {
              expect(prev.$3, PocketPhase.rest);
              expect(prev.$4, 0.0);
              expect(p.py, inInclusiveRange(22.0, 72.0));
              expect(p.px, inInclusiveRange(15.0, 85.0));
            }
          }
          previousCoords = [
            for (final p in ctrl.pockets) (p.px, p.py, p.phase, p.baseOpacity),
          ];
        }
      },
    );

    test(
      'advances motionTime faster when playing with energy and keeps 16 dust motes active',
      () {
        final engine = LivingCoverEngineState(random: math.Random(7));

        engine.step(
          dtSeconds: 0.05,
          frame: const AudioTelemetryFrame(
            rawBass: 0.1,
            rawEnergy: 0.8,
            smoothBass: 0.1,
            smoothEnergy: 0.8,
            timestampMs: 0,
            isPlaying: false,
          ),
          isPlaying: false,
          isPortrait: true,
          reducedMotion: false,
        );
        final pausedMotion = engine.motionTime;
        expect(pausedMotion, closeTo(0.05 * 0.25, 0.001));

        engine.step(
          dtSeconds: 0.05,
          frame: const AudioTelemetryFrame(
            rawBass: 0.85,
            rawEnergy: 0.90,
            smoothBass: 0.10,
            smoothEnergy: 0.90,
            timestampMs: 50,
            isPlaying: true,
          ),
          isPlaying: true,
          isPortrait: true,
          reducedMotion: false,
        );
        expect(engine.motionTime - pausedMotion, greaterThan(0.05 * 0.65));
      },
    );
  });

  group('Phase 3A-3 — LivingCoverView Portrait, Landscape & Lifecycle', () {
    testWidgets(
      'renders cleanly in Portrait and Landscape and pauses Ticker when backgrounded',
      (tester) async {
        final img = await tester.runAsync(_makeTestRgbaImage);
        addTearDown(() => img?.dispose());

        const palette = ExtractedPalette(
          accent: Color(0xFFE11D48),
          secondary: Color(0xFF2563EB),
          c1ToC5: [
            Color(0xFF7F1D1D),
            Color(0xFF991B1B),
            Color(0xFFE11D48),
            Color(0xFF2563EB),
            Color(0xFFFCA5A5),
          ],
          isMonochrome: false,
        );

        final telemetry = AudioTelemetry(
          channel: const EventChannel('com.melo.mobile/test_s3a3_lc_tel'),
          hasRecordAudioPermission: () async => false,
        );
        addTearDown(telemetry.dispose);

        final viewKey = GlobalKey<LivingCoverViewState>();

        tester.view.physicalSize = const Size(400, 840);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              audioTelemetryProvider.overrideWithValue(telemetry),
              telemetryStreamProvider.overrideWith((ref) => telemetry.stream),
            ],
            child: MaterialApp(
              home: Scaffold(
                backgroundColor: OledTokens.oledBlack,
                body: LivingCoverView(
                  key: viewKey,
                  artworkUrlOverride: 'test://cover.png',
                  artworkImageOverride: img,
                  blurOnDecode: false,
                  isPlayingOverride: true,
                  paletteOverride: palette,
                  telemetryOverride: const AudioTelemetryFrame(
                    rawBass: 0.72,
                    rawEnergy: 0.64,
                    smoothBass: 0.55,
                    smoothEnergy: 0.52,
                    timestampMs: 120,
                    isPlaying: true,
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));

        expect(find.byKey(const Key('living_cover_view')), findsOneWidget);
        expect(viewKey.currentState?.isTickerActive, isTrue);

        tester.view.physicalSize = const Size(880, 400);
        await tester.pump(const Duration(milliseconds: 64));
        expect(find.byKey(const Key('living_cover_view')), findsOneWidget);

        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
        await tester.pump();
        expect(viewKey.currentState?.isTickerActive, isFalse);

        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        await tester.pump();
        expect(viewKey.currentState?.isTickerActive, isTrue);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(milliseconds: 50));
      },
    );
  });

  group('Phase 3A-3 — Now Playing, Cinema Mode & AURØ Harmony', () {
    late Directory tempRoot;
    late Directory docsRoot;
    late Dio dio;
    late AppDatabase db;
    late AudioTelemetry telemetry;
    late StreamResolver resolver;
    late CacheManager cacheManager;

    setUp(() async {
      tempRoot = await Directory.systemTemp.createTemp('melo_s3a3_tmp_');
      docsRoot = await Directory.systemTemp.createTemp('melo_s3a3_docs_');
      dio = Dio();
      db = AppDatabase(NativeDatabase.memory());
      await db.settingsDao.setExternalAddonUrl('');
      telemetry = AudioTelemetry(
        channel: const EventChannel('com.melo.mobile/test_s3a3_tel'),
        hasRecordAudioPermission: () async => false,
      );
      resolver = StreamResolver(
        downloadsDao: db.downloadsDao,
        tracksDao: db.tracksDao,
        settingsDao: db.settingsDao,
        providers: const [],
      );
      cacheManager = CacheManager(
        dio: dio,
        downloadsDao: db.downloadsDao,
        tracksDao: db.tracksDao,
        settingsDao: db.settingsDao,
        lrclibService: LrclibService(dio: dio, lyricsDao: db.lyricsDao),
        vaultCrypto: MeloVaultCrypto(
          inMemoryOverrideKey: Uint8List.fromList(List<int>.filled(32, 9)),
        ),
        tempDirProvider: () async => tempRoot,
        docsDirProvider: () async => docsRoot,
        resolveForDownload: (
          _, {
          qualityOverride,
          forceRefresh = false,
          excludedSources = const <String>{},
          cancelToken,
        }) async => null,
      );
    });

    tearDown(() async {
      await cacheManager.dispose();
      await telemetry.dispose();
      await db.close();
      if (await tempRoot.exists()) await tempRoot.delete(recursive: true);
      if (await docsRoot.exists()) await docsRoot.delete(recursive: true);
    });

    testWidgets(
      'NowPlayingScreen crossfades Living Cover <-> OLED Minimal, sets AURØ dimForLivingCover, and persists preference',
      (tester) async {
        final fakeHandler = _FakeLivingCoverAudioHandler();
        final playbackCtrl = StreamController<PlaybackState>.broadcast();
        addTearDown(playbackCtrl.close);
        const track = Track(
          id: 'np_lc_1',
          title: 'Blinding Lights',
          artist: 'The Weeknd',
          durationMs: 200000,
          source: 'youtube',
          sourceId: 'np_lc_1',
        );

        tester.view.physicalSize = const Size(420, 860);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              appDatabaseProvider.overrideWithValue(db),
              audioTelemetryProvider.overrideWithValue(telemetry),
              telemetryStreamProvider.overrideWith((ref) => telemetry.stream),
              audioHandlerProvider.overrideWithValue(fakeHandler),
              streamResolverProvider.overrideWithValue(resolver),
              cacheManagerProvider.overrideWithValue(cacheManager),
              losslessAddonProvider.overrideWithValue(
                LosslessAddonProvider(dio: dio),
              ),
              recommendationServiceProvider.overrideWithValue(
                RecommendationService(
                  libraryDao: db.libraryDao,
                  streamResolver: resolver,
                  discoveryFetcher: (_, _) async => const [],
                ),
              ),
              upgradedTrackArtworkProvider.overrideWith(
                (ref, t) async => t.artworkUrl,
              ),
              currentTrackProvider.overrideWith(
                (ref) => Stream<Track?>.value(track),
              ),
              playbackStateProvider.overrideWith((ref) => playbackCtrl.stream),
              positionStreamProvider.overrideWith(
                (ref) => Stream<Duration>.value(const Duration(seconds: 24)),
              ),
              durationStreamProvider.overrideWith(
                (ref) =>
                    Stream<Duration?>.value(const Duration(milliseconds: 200000)),
              ),
              downloadsListProvider.overrideWith(
                (ref) => Stream<List<DownloadItem>>.value(const []),
              ),
              currentLyricsProvider.overrideWith(
                (ref) => Future<LyricsDocument?>.value(null),
              ),
            ],
            child: const MaterialApp(home: NowPlayingScreen()),
          ),
        );
        playbackCtrl.add(PlaybackState(playing: true));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 80));

        expect(find.byType(LivingCoverView), findsOneWidget);

        for (final banned in const [
          'Impeller',
          'Shader',
          'GLSL',
          'FPS',
          'Lissajous',
          'Telemetry',
        ]) {
          expect(find.textContaining(banned), findsNothing);
        }

        final element = tester.element(find.byType(NowPlayingScreen));
        final container = ProviderScope.containerOf(element);
        await tester.runAsync(
          () => container
              .read(nowPlayingBackdropModeProvider.notifier)
              .setMode(NowPlayingBackdropMode.oledMinimal),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 650));

        expect(find.byType(LivingCoverView), findsNothing);
        expect(find.byKey(const ValueKey('np_oled_minimal')), findsOneWidget);

        await tester.runAsync(() async {
          final persisted = await db.settingsDao.getSetting(
            AppConstants.settingNowPlayingBackdropMode,
          );
          expect(persisted, 'oled_minimal');
        });

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(milliseconds: 50));
      },
    );

    testWidgets(
      'Cinema Mode switches Living Cover <-> Pure OLED live with zero playback pause',
      (tester) async {
        final fakeHandler = _FakeLivingCoverAudioHandler();
        final playbackCtrl = StreamController<PlaybackState>.broadcast();
        addTearDown(playbackCtrl.close);
        const track = Track(
          id: 'cin_lc_1',
          title: 'Starboy',
          artist: 'The Weeknd',
          durationMs: 220000,
          source: 'youtube',
          sourceId: 'cin_lc_1',
        );
        const sampleFrame = LyricFrameState(
          lines: [
            LyricLine(
              startMs: 0,
              endMs: 4000,
              text: 'House so empty need a centerpiece',
            ),
          ],
          activeLineIndex: 0,
          lineProgress: 0.4,
          activeWordIndex: 1,
          wordProgress: 0.5,
          smoothBass: 0.5,
          smoothEnergy: 0.5,
          smoothHighs: 0.3,
          beat: 0.4,
          accentColor: Colors.white,
          secondaryColor: Colors.white70,
          trackTitle: 'Starboy',
          artistName: 'The Weeknd',
          isInstrumental: false,
          isInterlude: false,
        );

        tester.view.physicalSize = const Size(420, 860);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              appDatabaseProvider.overrideWithValue(db),
              audioTelemetryProvider.overrideWithValue(telemetry),
              telemetryStreamProvider.overrideWith((ref) => telemetry.stream),
              audioHandlerProvider.overrideWithValue(fakeHandler),
              upgradedTrackArtworkProvider.overrideWith(
                (ref, t) async => t.artworkUrl,
              ),
              currentTrackProvider.overrideWith(
                (ref) => Stream<Track?>.value(track),
              ),
              playbackStateProvider.overrideWith((ref) => playbackCtrl.stream),
              positionStreamProvider.overrideWith(
                (ref) => Stream<Duration>.value(const Duration(seconds: 2)),
              ),
              durationStreamProvider.overrideWith(
                (ref) => Stream<Duration?>.value(const Duration(seconds: 220)),
              ),
            ],
            child: const MaterialApp(
              home: CinemaModeScreen(
                manageSystemUi: false,
                frameOverride: sampleFrame,
              ),
            ),
          ),
        );
        playbackCtrl.add(PlaybackState(playing: true));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 80));

        expect(find.byType(LivingCoverView), findsOneWidget);

        await tester.tap(find.byKey(const Key('cinema_stage_tap_area')));
        await tester.pump(const Duration(milliseconds: 400));
        await tester.tap(find.byKey(const Key('cinema_options_button')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));

        await tester.tap(find.byKey(const Key('cinema_bg_pure_oled')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 650));

        expect(find.byType(LivingCoverView), findsNothing);
        expect(find.byKey(const ValueKey('cinema_pure_oled')), findsOneWidget);
        expect(fakeHandler.pauseCalls, 0);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(milliseconds: 50));
      },
    );

    testWidgets(
      'Settings screen renders clean consumer labels for Living Cover & OLED Minimal',
      (tester) async {
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              appDatabaseProvider.overrideWithValue(db),
              losslessAddonProvider.overrideWithValue(
                LosslessAddonProvider(dio: dio),
              ),
              cacheManagerProvider.overrideWithValue(cacheManager),
            ],
            child: const MaterialApp(
              home: SettingsScreen(),
            ),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 120));

        expect(
          find.byKey(const Key('settings_np_backdrop_oled_minimal')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('settings_cinema_backdrop_pure_oled')),
          findsOneWidget,
        );

        for (final banned in const [
          'Impeller',
          'Shader',
          'GLSL',
          'FPS',
          'Lissajous',
          'Telemetry',
        ]) {
          expect(find.textContaining(banned), findsNothing);
        }

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(milliseconds: 50));
      },
    );
  });
}
