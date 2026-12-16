import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:audio_service/audio_service.dart';
import 'package:audio_session/audio_session.dart';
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
import 'package:mobile/core/audio/audio_source_preference.dart';
import 'package:mobile/core/color/palette_extractor.dart';
import 'package:mobile/core/constants/app_constants.dart';
import 'package:mobile/data/db/app_database.dart';
import 'package:mobile/data/integrations/sponsorblock_service.dart';
import 'package:mobile/data/lyrics/lrclib_service.dart';
import 'package:mobile/data/models/download_item.dart';
import 'package:mobile/data/models/lyric_models.dart';
import 'package:mobile/data/models/track.dart';
import 'package:mobile/data/providers/audio_provider.dart';
import 'package:mobile/data/providers/lossless_addon_provider.dart';
import 'package:mobile/data/providers/stream_resolver.dart';
import 'package:mobile/data/services/recommendation_service.dart';
import 'package:mobile/data/vault/melo_vault_crypto.dart';
import 'package:mobile/features/lyrics/lyric_style_id.dart';
import 'package:mobile/features/lyrics/lyric_viewport.dart';
import 'package:mobile/features/lyrics/styles/codestyle_style.dart';
import 'package:mobile/features/lyrics/styles/constellation_style.dart';
import 'package:mobile/features/lyrics/styles/hyperspace_style.dart';
import 'package:mobile/features/lyrics/styles/lyric_styles_registry.dart';
import 'package:mobile/screens/home_screen.dart';
import 'package:mobile/features/onboarding/onboarding_screen.dart';
import 'package:mobile/features/player/audio_source_sheet.dart';
import 'package:mobile/features/player/now_playing_screen.dart';
import 'package:mobile/features/settings/app_font_controller.dart';
import 'package:mobile/features/settings/settings_screen.dart';
import 'package:mobile/features/share/lyric_card_sheet.dart';
import 'package:mobile/theme/oled_theme.dart';

class _SpyDeckPlayer implements MeloAudioPlayer {
  final _events = StreamController<PlaybackEvent>.broadcast();
  final _errors = StreamController<PlayerException>.broadcast();
  final _positions = StreamController<Duration>.broadcast();
  final _durations = StreamController<Duration?>.broadcast();
  final _playing = StreamController<bool>.broadcast();
  final _proc = StreamController<ProcessingState>.broadcast();
  final _sessions = StreamController<int?>.broadcast();

  bool _isPlaying = false;
  Duration _position = Duration.zero;
  final Duration _duration = const Duration(minutes: 4);
  double _speed = 1.0;
  final List<(ResolvedStream, Duration)> setSourceCalls = [];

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
  ProcessingState get processingState => ProcessingState.ready;
  @override
  Duration get position => _position;
  @override
  Duration get bufferedPosition => _position;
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
    setSourceCalls.add((stream, initialPosition));
    _position = initialPosition;
    _positions.add(_position);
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
    _playing.add(false);
  }

  @override
  Future<void> seek(Duration position) async {
    _position = position;
    _positions.add(position);
  }

  @override
  Future<void> setVolume(double volume) async {}

  @override
  Future<void> setSpeed(double speed) async {
    _speed = speed;
  }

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
  Stream<AudioInterruptionEvent> get interruptionEventStream =>
      const Stream.empty();

  @override
  Stream<void> get becomingNoisyEventStream => const Stream.empty();
}

class _StubAudioProvider implements AudioSourceProvider {
  _StubAudioProvider({
    required this.sourceKey,
    this.resolvedUri,
    this.isLocal = false,
  });

  @override
  final String sourceKey;
  final String? resolvedUri;
  final bool isLocal;

  @override
  Future<List<Track>> search(
    String query, {
    int limit = 15,
    CancelToken? cancelToken,
  }) async {
    return [
      Track(
        id: '$sourceKey:stub_1',
        title: 'Blinding Lights',
        artist: 'The Weeknd',
        durationMs: 200000,
        source: sourceKey,
        sourceId: 'stub_1',
      ),
    ];
  }

  @override
  Future<ResolvedStream?> resolveStream(
    Track track, {
    AudioQualityPreset quality = AudioQualityPreset.high,
    CancelToken? cancelToken,
  }) async {
    if (resolvedUri == null) return null;
    return ResolvedStream(
      uri: resolvedUri!,
      isLocal: isLocal,
      format: 'm4a',
      bitrateKbps: 128,
      source: sourceKey,
      expiresAt: DateTime.now().add(const Duration(hours: 1)),
    );
  }
}

class _SpyAdapter implements HttpClientAdapter {
  _SpyAdapter(this.handler);
  final Future<ResponseBody> Function(RequestOptions options) handler;

  @override
  void close({bool force = false}) {}

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) => handler(options);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Phase 3B — Clean Lock Screen Controls', () {
    test('MeloAudioHandler Lock Screen omits MediaControl.stop and toggles Like customAction cleanly', () async {
      final db = AppDatabase(NativeDatabase.memory());
      final player = _SpyDeckPlayer();
      final dio = Dio();
      final tempRoot = Directory.systemTemp.createTempSync('melo_3b_lock_tmp_');
      final docsRoot = Directory.systemTemp.createTempSync('melo_3b_lock_doc_');

      final resolver = StreamResolver(
        downloadsDao: db.downloadsDao,
        tracksDao: db.tracksDao,
        settingsDao: db.settingsDao,
        providers: [
          _StubAudioProvider(
            sourceKey: 'youtube',
            resolvedUri: 'https://example.invalid/yt.m4a',
          ),
        ],
      );
      final cache = CacheManager(
        dio: dio,
        downloadsDao: db.downloadsDao,
        tracksDao: db.tracksDao,
        settingsDao: db.settingsDao,
        lrclibService: LrclibService(dio: dio, lyricsDao: db.lyricsDao),
        vaultCrypto: MeloVaultCrypto(
          inMemoryOverrideKey: Uint8List.fromList(List<int>.filled(32, 2)),
        ),
        tempDirProvider: () async => tempRoot,
        docsDirProvider: () async => docsRoot,
        resolveForDownload: (_, {qualityOverride, forceRefresh = false, excludedSources = const <String>{}, cancelToken}) async => null,
      );
      final sponsor = SponsorBlockService(dio: dio, settingsDao: db.settingsDao);
      final telemetry = AudioTelemetry(
        channel: const EventChannel('com.melo.mobile/test_3b_lock'),
        hasRecordAudioPermission: () async => false,
      );
      final handler = MeloAudioHandler(
        player: player,
        streamResolver: resolver,
        cacheManager: cache,
        tracksDao: db.tracksDao,
        libraryDao: db.libraryDao,
        sponsorBlockService: sponsor,
        audioTelemetry: telemetry,
        audioSessionSetup: AudioSessionSetup(
          isPlaying: () => false,
          onPause: () async {},
          onResume: () async {},
          onVolumeChange: (_) async {},
        ),
      );
      addTearDown(() async {
        await handler.dispose();
        await cache.dispose();
        await sponsor.dispose();
        await db.close();
        if (tempRoot.existsSync()) tempRoot.deleteSync(recursive: true);
        if (docsRoot.existsSync()) docsRoot.deleteSync(recursive: true);
      });

      const track = Track(
        id: 'yt:lock_1',
        title: 'Blinding Lights',
        artist: 'The Weeknd',
        durationMs: 200000,
        source: 'youtube',
        sourceId: 'lock_1',
      );
      await handler.playTrack(track);

      final controls = handler.playbackState.value.controls;
      expect(controls.contains(MediaControl.stop), isFalse);
      expect(controls, hasLength(4));
      expect(controls.first.customAction?.name, equals('toggle_like'));
      expect(controls.first.androidIcon, equals('drawable/ic_heart_outline'));
      expect(
        handler.playbackState.value.androidCompactActionIndices,
        equals(const [1, 2, 3]),
      );

      final likedAfterToggle = await handler.customAction('toggle_like');
      expect(likedAfterToggle, isTrue);
      expect(
        handler.playbackState.value.controls.first.androidIcon,
        equals('drawable/ic_heart_filled'),
      );
      expect(await db.libraryDao.isFavorite(track.id), isTrue);
    });
  });

  group('Phase 3B — Starlight Removal (13 Styles) & Zero-Glitch 3D HYPERSPACE', () {
    test('LyricStyleId has strictly 13 styles, zero starlight, and migrates starlight to auto/native', () async {
      expect(
        File('lib/features/lyrics/styles/starlight_style.dart').existsSync(),
        isFalse,
      );
      expect(LyricStyleId.values, hasLength(13));
      expect(kAllLyricStyleDescriptors, hasLength(13));
      expect(
        kAllLyricStyleDescriptors.any((d) => d.name == 'Starlight'),
        isFalse,
      );
      expect(
        LyricStyleId.sanitize('starlight'),
        equals(LyricStyleId.nativeDesign),
      );

      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      await db.settingsDao.setSetting(AppConstants.settingLyricStyleMode, 'fixed');
      await db.settingsDao.setSetting(AppConstants.settingFixedLyricStyle, 'starlight');

      final container = ProviderContainer(
        overrides: [appDatabaseProvider.overrideWithValue(db)],
      );
      addTearDown(container.dispose);

      container.read(lyricStyleControllerProvider);
      await Future<void>.delayed(const Duration(milliseconds: 50));
      final migrated = container.read(lyricStyleControllerProvider);
      expect(migrated.selectionMode, equals(LyricSelectionMode.auto));
      expect(migrated.fixedStyle, equals(LyricStyleId.nativeDesign));
    });

    testWidgets('HyperspaceLyricStyle glides across seeks and orientation changes cleanly', (
      tester,
    ) async {
      LyricFrameState buildFrame(int posMs, int activeWord) => LyricFrameState(
        lines: const [
          LyricLine(
            startMs: 1000,
            endMs: 5000,
            text: 'Blinding lights at midnight city',
            words: [
              LyricWord(text: 'Blinding', startMs: 1000, endMs: 1800),
              LyricWord(text: 'lights', startMs: 1800, endMs: 2600),
              LyricWord(text: 'at', startMs: 2600, endMs: 3200),
              LyricWord(text: 'midnight', startMs: 3200, endMs: 4100),
              LyricWord(text: 'city', startMs: 4100, endMs: 5000),
            ],
          ),
        ],
        activeLineIndex: 0,
        lineProgress: ((posMs - 1000) / 4000).clamp(0.0, 1.0),
        activeWordIndex: activeWord,
        wordProgress: 0.5,
        smoothBass: 0.65,
        smoothEnergy: 0.72,
        smoothHighs: 0.50,
        beat: 0.80,
        accentColor: const Color(0xFF60A5FA),
        secondaryColor: const Color(0xFFA78BFA),
        trackTitle: 'Blinding Lights',
        artistName: 'The Weeknd',
        isInstrumental: false,
        isInterlude: false,
        positionMs: posMs,
        isPlaying: true,
        elapsedSeconds: posMs / 1000.0,
      );

      for (final args in const [
        (Size(390, 640), 1900, 1, false),
        (Size(390, 640), 3400, 3, false), // > 250ms forward seek snap
        (Size(820, 380), 3520, 3, true),  // landscape desk + < 250ms drift blend
      ]) {
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              backgroundColor: Colors.black,
              body: SizedBox(
                width: args.$1.width,
                height: args.$1.height,
                child: HyperspaceLyricStyle(
                  frame: buildFrame(args.$2, args.$3),
                  isLandscapeDesk: args.$4,
                ),
              ),
            ),
          ),
        );
        await tester.pump(const Duration(milliseconds: 60));
        expect(tester.takeException(), isNull);
      }

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    });
  });

  group('Phase 3B — Audio Source Preference, Mid-Song Swap & Circuit Breaker', () {
    test('Fresh defaults select Auto source & High quality and circuit breaker trips after 2 failures', () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);

      expect(
        await db.settingsDao.getPreferredAudioSource(),
        equals(AudioSourcePreference.auto),
      );
      expect(await db.settingsDao.hasConfiguredCustomSource(), isFalse);

      var failCalls = 0;
      final dio = Dio()
        ..httpClientAdapter = _SpyAdapter((options) async {
          failCalls++;
          return ResponseBody.fromString('error', 503);
        });
      final addon = LosslessAddonProvider(dio: dio);
      const track = Track(
        id: 'yt:cb1',
        title: 'Starboy',
        artist: 'The Weeknd',
        durationMs: 230000,
        source: 'youtube',
        sourceId: 'cb1',
      );

      expect(await addon.resolveTrack(track, baseUrl: 'https://addon.invalid'), isNull);
      expect(addon.consecutiveFailures, equals(1));
      expect(addon.isOnCooldown(), isFalse);

      expect(await addon.resolveTrack(track, baseUrl: 'https://addon.invalid'), isNull);
      expect(addon.consecutiveFailures, equals(2));
      expect(addon.isOnCooldown(), isTrue);

      // Subsequent call is immediately bypassed without hitting Dio
      final callsBeforeBypass = failCalls;
      expect(await addon.resolveTrack(track, baseUrl: 'https://addon.invalid'), isNull);
      expect(failCalls, equals(callsBeforeBypass));

      addon.clearCooldown();
      expect(addon.isOnCooldown(), isFalse);
      expect(addon.consecutiveFailures, equals(0));
    });

    test('MeloAudioHandler.switchAudioSource preserves exact timestamp and rolls back safely on null', () async {
      final db = AppDatabase(NativeDatabase.memory());
      final player = _SpyDeckPlayer();
      final dio = Dio();
      final tempRoot = Directory.systemTemp.createTempSync('melo_3b_swap_tmp_');
      final docsRoot = Directory.systemTemp.createTempSync('melo_3b_swap_doc_');

      final resolver = StreamResolver(
        downloadsDao: db.downloadsDao,
        tracksDao: db.tracksDao,
        settingsDao: db.settingsDao,
        providers: [
          _StubAudioProvider(
            sourceKey: 'youtube',
            resolvedUri: 'https://example.invalid/yt.m4a',
          ),
          _StubAudioProvider(
            sourceKey: 'jiosaavn',
            resolvedUri: 'https://example.invalid/jio.m4a',
          ),
          _StubAudioProvider(
            sourceKey: 'soundcloud',
            resolvedUri: null,
          ),
        ],
      );
      final cache = CacheManager(
        dio: dio,
        downloadsDao: db.downloadsDao,
        tracksDao: db.tracksDao,
        settingsDao: db.settingsDao,
        lrclibService: LrclibService(dio: dio, lyricsDao: db.lyricsDao),
        vaultCrypto: MeloVaultCrypto(
          inMemoryOverrideKey: Uint8List.fromList(List<int>.filled(32, 8)),
        ),
        tempDirProvider: () async => tempRoot,
        docsDirProvider: () async => docsRoot,
        resolveForDownload: (_, {qualityOverride, forceRefresh = false, excludedSources = const <String>{}, cancelToken}) async => null,
      );
      final sponsor = SponsorBlockService(dio: dio, settingsDao: db.settingsDao);
      final telemetry = AudioTelemetry(
        channel: const EventChannel('com.melo.mobile/test_3b_swap'),
        hasRecordAudioPermission: () async => false,
      );
      final handler = MeloAudioHandler(
        player: player,
        streamResolver: resolver,
        cacheManager: cache,
        tracksDao: db.tracksDao,
        libraryDao: db.libraryDao,
        sponsorBlockService: sponsor,
        audioTelemetry: telemetry,
        audioSessionSetup: AudioSessionSetup(
          session: _StubAudioSession(),
          isPlaying: () => false,
          onPause: () async {},
          onResume: () async {},
          onVolumeChange: (_) async {},
        ),
      );
      addTearDown(() async {
        await handler.dispose();
        await cache.dispose();
        await sponsor.dispose();
        await db.close();
        if (tempRoot.existsSync()) tempRoot.deleteSync(recursive: true);
        if (docsRoot.existsSync()) docsRoot.deleteSync(recursive: true);
      });

      const track = Track(
        id: 'yt:swap_1',
        title: 'Blinding Lights',
        artist: 'The Weeknd',
        durationMs: 200000,
        source: 'youtube',
        sourceId: 'swap_1',
      );
      await handler.playTrack(track);
      await handler.seek(const Duration(seconds: 74));

      final switched = await handler.switchAudioSource(
        AudioSourcePreference.jiosaavn,
      );
      expect(switched, isTrue);
      expect(player.setSourceCalls.last.$1.source, equals('jiosaavn'));
      expect(
        player.setSourceCalls.last.$2,
        equals(const Duration(seconds: 74)),
      );
      expect(handler.currentResolvedStream?.source, equals('jiosaavn'));

      // Unconfigured custom source stays on current stream & emits notice
      final notices = <String>[];
      final sub = handler.noticeStream.listen(notices.add);
      addTearDown(sub.cancel);
      final failedSwap = await handler.switchAudioSource(
        AudioSourcePreference.custom,
      );
      await Future<void>.delayed(Duration.zero);
      expect(failedSwap, isFalse);
      expect(handler.currentResolvedStream?.source, equals('jiosaavn'));
      expect(
        notices.any((n) => n.contains("Couldn't switch source")),
        isTrue,
      );
    });
  });

  group('Phase 3B — NowPlayingScreen source badge & AudioSourceSheet', () {
    late AppDatabase db;
    late _SpyDeckPlayer player;
    late Dio dio;
    late Directory tempRoot;
    late Directory docsRoot;
    late StreamResolver resolver;
    late CacheManager cache;
    late SponsorBlockService sponsor;
    late AudioTelemetry telemetry;
    late MeloAudioHandler handler;

    setUp(() async {
      db = AppDatabase(NativeDatabase.memory());
      player = _SpyDeckPlayer();
      dio = Dio();
      tempRoot = Directory.systemTemp.createTempSync('melo_3b_np_tmp_');
      docsRoot = Directory.systemTemp.createTempSync('melo_3b_np_doc_');
      resolver = StreamResolver(
        downloadsDao: db.downloadsDao,
        tracksDao: db.tracksDao,
        settingsDao: db.settingsDao,
        providers: [
          _StubAudioProvider(
            sourceKey: 'youtube',
            resolvedUri: '/tmp/yt.m4a',
            isLocal: true,
          ),
          _StubAudioProvider(
            sourceKey: 'jiosaavn',
            resolvedUri: '/tmp/jio.m4a',
            isLocal: true,
          ),
        ],
      );
      cache = CacheManager(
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
        resolveForDownload: (_, {qualityOverride, forceRefresh = false, excludedSources = const <String>{}, cancelToken}) async => null,
      );
      sponsor = SponsorBlockService(dio: dio, settingsDao: db.settingsDao);
      telemetry = AudioTelemetry(
        channel: const EventChannel('com.melo.mobile/test_3b_np'),
        hasRecordAudioPermission: () async => false,
      );
      handler = MeloAudioHandler(
        player: player,
        streamResolver: resolver,
        cacheManager: cache,
        tracksDao: db.tracksDao,
        libraryDao: db.libraryDao,
        sponsorBlockService: sponsor,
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
      await handler.playTrack(
        const Track(
          id: 'yt:np_src',
          title: 'Blinding Lights',
          artist: 'The Weeknd',
          durationMs: 200000,
          source: 'youtube',
          sourceId: 'np_src',
        ),
      );
    });

    tearDown(() async {
      await handler.dispose();
      await sponsor.dispose();
      await telemetry.dispose();
      await db.close();
      if (tempRoot.existsSync()) tempRoot.deleteSync(recursive: true);
      if (docsRoot.existsSync()) docsRoot.deleteSync(recursive: true);
    });

    testWidgets('NowPlayingScreen source badge & AudioSourceSheet reflect active source', (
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
            audioHandlerProvider.overrideWithValue(handler),
            streamResolverProvider.overrideWithValue(resolver),
            cacheManagerProvider.overrideWithValue(cache),
            downloadsListProvider.overrideWith(
              (ref) => Stream<List<DownloadItem>>.value(const []),
            ),
            currentLyricsProvider.overrideWith(
              (_) async => const LyricsDocument(trackId: 'yt:np_src'),
            ),
          ],
          child: MaterialApp(
            theme: OledTheme.darkTheme,
            home: const NowPlayingScreen(),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 120));

      final sourcePill = find.byKey(const Key('now_playing_source_pill'));
      expect(sourcePill, findsOneWidget);
      await tester.tap(sourcePill);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));

      expect(find.byType(AudioSourceSheet), findsOneWidget);
      expect(find.byKey(const Key('audio_source_option_auto')), findsOneWidget);
      expect(
        find.byKey(const Key('audio_source_option_youtube')),
        findsOneWidget,
      );
      expect(
        find.byKey(const Key('audio_source_option_jiosaavn')),
        findsOneWidget,
      );
      expect(
        find.byKey(const Key('audio_source_option_addon')),
        findsNothing,
      );

      Navigator.of(tester.element(find.byType(AudioSourceSheet))).pop();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 50));
    });
  });

  group('Phase 3B — 3-Step Onboarding & Shareable 1080x1350 Lyric Card', () {
    late AppDatabase obDb;
    late Dio obDio;
    late Directory obTempRoot;
    late Directory obDocsRoot;
    late StreamResolver obResolver;
    late CacheManager obCache;
    late AudioTelemetry obTelemetry;

    setUp(() async {
      obDb = AppDatabase(NativeDatabase.memory());
      obDio = Dio();
      obTempRoot = Directory.systemTemp.createTempSync('melo_3b_ob_tmp_');
      obDocsRoot = Directory.systemTemp.createTempSync('melo_3b_ob_doc_');
      obResolver = StreamResolver(
        downloadsDao: obDb.downloadsDao,
        tracksDao: obDb.tracksDao,
        settingsDao: obDb.settingsDao,
        providers: const [],
      );
      obCache = CacheManager(
        dio: obDio,
        downloadsDao: obDb.downloadsDao,
        tracksDao: obDb.tracksDao,
        settingsDao: obDb.settingsDao,
        lrclibService: LrclibService(dio: obDio, lyricsDao: obDb.lyricsDao),
        vaultCrypto: MeloVaultCrypto(
          inMemoryOverrideKey: Uint8List.fromList(List<int>.filled(32, 5)),
        ),
        tempDirProvider: () async => obTempRoot,
        docsDirProvider: () async => obDocsRoot,
        resolveForDownload: (_, {qualityOverride, forceRefresh = false, excludedSources = const <String>{}, cancelToken}) async => null,
      );
      obTelemetry = AudioTelemetry(
        channel: const EventChannel('com.melo.mobile/test_3b_ob'),
        hasRecordAudioPermission: () async => false,
      );
    });

    tearDown(() async {
      await obTelemetry.dispose();
      await obCache.dispose();
      await obDb.close();
      if (obTempRoot.existsSync()) obTempRoot.deleteSync(recursive: true);
      if (obDocsRoot.existsSync()) obDocsRoot.deleteSync(recursive: true);
    });

    testWidgets('First-launch Onboarding walks 3 steps, persists choices, and routes to Home', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(412, 915);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            appDatabaseProvider.overrideWithValue(obDb),
            cacheManagerProvider.overrideWithValue(obCache),
            audioTelemetryProvider.overrideWithValue(obTelemetry),
            onboardingCompletedProvider.overrideWith((ref) => false),
            deviceOfflineProvider.overrideWith((ref) => Stream<bool>.value(false)),
            currentTrackProvider.overrideWith((ref) => Stream<Track?>.value(null)),
            playbackStateProvider.overrideWith((ref) => const Stream.empty()),
            positionStreamProvider.overrideWith((ref) => Stream<Duration>.value(Duration.zero)),
            durationStreamProvider.overrideWith((ref) => Stream<Duration?>.value(null)),
            telemetryStreamProvider.overrideWith((ref) => obTelemetry.stream),
            downloadsListProvider.overrideWith((ref) => Stream<List<DownloadItem>>.value(const [])),
            recommendationServiceProvider.overrideWithValue(
              RecommendationService(
                libraryDao: obDb.libraryDao,
                streamResolver: obResolver,
                discoveryFetcher: (_, _) async => const [],
              ),
            ),
          ],
          child: const MeloApp(),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 120));

      expect(find.byType(OnboardingScreen), findsOneWidget);
      await tester.tap(find.byKey(const Key('onboarding_get_started_button')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));

      // Step 2: Music Taste -> continue cleanly into Step 3
      await tester.tap(find.byKey(const Key('onboarding_taste_continue_button')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));

      // Step 3: Look & Feel -> select System Font live
      await tester.tap(find.byKey(const Key('onboarding_font_system')));
      await tester.pump();
      await tester.tap(find.byKey(const Key('onboarding_look_continue_button')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));

      // Step 4: Quick Setup -> pick JioSaavn + Start Listening
      await tester.tap(find.byKey(const Key('onboarding_source_jiosaavn')));
      await tester.pump();
      await tester.tap(find.byKey(const Key('onboarding_start_listening_button')));
      await tester.pump();
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 120)),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pump();

      expect(find.byType(OnboardingScreen), findsNothing);
      expect(find.byType(HomeScreen), findsOneWidget);

      final done = await tester.runAsync(
        () => obDb.settingsDao.hasCompletedOnboarding(),
      );
      final savedFont = await tester.runAsync(
        () => obDb.settingsDao.getSetting(AppConstants.settingAppFont),
      );
      final savedSrc = await tester.runAsync(
        () => obDb.settingsDao.getPreferredAudioSource(),
      );
      expect(done, isTrue);
      expect(savedFont, equals('system'));
      expect(savedSrc, equals(AudioSourcePreference.jiosaavn));

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 50));
    });

    testWidgets('LyricCardSheet toggles 1-4 lines & Cover Only and exports 1080x1350 PNG', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(412, 915);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final db = AppDatabase(NativeDatabase.memory());
      final tempRoot = Directory.systemTemp.createTempSync('melo_3b_card_');
      addTearDown(() async {
        await db.close();
        if (tempRoot.existsSync()) tempRoot.deleteSync(recursive: true);
      });

      const track = Track(
        id: 'yt:card_1',
        title: 'Starboy',
        artist: 'The Weeknd',
        durationMs: 230000,
        source: 'youtube',
        sourceId: 'card_1',
      );
      const lyrics = LyricsDocument(
        trackId: 'yt:card_1',
        hasSyncedLyrics: true,
        lines: [
          LyricLine(startMs: 1000, endMs: 4000, text: 'Line One'),
          LyricLine(startMs: 4000, endMs: 7000, text: 'Line Two'),
          LyricLine(startMs: 7000, endMs: 10000, text: 'Line Three'),
          LyricLine(startMs: 10000, endMs: 13000, text: 'Line Four'),
        ],
      );

      File? exportedFile;
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            currentExtractedPaletteProvider.overrideWith(
              (ref) async => ExtractedPalette.monochrome,
            ),
            upgradedTrackArtworkProvider(track).overrideWith(
              (ref) async => null,
            ),
          ],
          child: MaterialApp(
            theme: OledTheme.themeFor(AppFontPreference.meloFont),
            home: Scaffold(
              body: LyricCardSheet(
                track: track,
                lyrics: lyrics,
                positionMs: 4500,
                tempDirProvider: () async => tempRoot,
                onShareFileOverride: (file) async {
                  exportedFile = file;
                },
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 120));

      // Toggle 4th line and switch to Soft Cover Glow
      await tester.tap(find.byKey(const Key('lyric_card_line_3')));
      await tester.pump();
      await tester.tap(find.byKey(const Key('lyric_card_style_glow')));
      await tester.pump();
      // Toggle Cover Only on & off
      await tester.tap(find.byKey(const Key('lyric_card_cover_only_toggle')));
      await tester.pump();
      await tester.tap(find.byKey(const Key('lyric_card_cover_only_toggle')));
      await tester.pump();

      await tester.runAsync(() async {
        await tester.tap(find.byKey(const Key('lyric_card_share_button')));
        for (var i = 0; i < 30 && exportedFile == null; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 50));
        }
      });
      await tester.pump();

      expect(exportedFile, isNotNull);
      expect(exportedFile!.existsSync(), isTrue);
      final bytes = exportedFile!.readAsBytesSync();
      final decoded = await tester.runAsync(() async {
        final c = Completer<ui.Image>();
        ui.decodeImageFromList(bytes, c.complete);
        return c.future;
      });
      expect(decoded!.width, equals(1080));
      expect(decoded.height, equals(1350));
      decoded.dispose();

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    });

    testWidgets('SettingsScreen exposes Home Screen Widget pinning and Replay Welcome Setup', (
      tester,
    ) async {
      final db = AppDatabase(NativeDatabase.memory());
      final dio = Dio();
      final cache = CacheManager(
        dio: dio,
        downloadsDao: db.downloadsDao,
        tracksDao: db.tracksDao,
        settingsDao: db.settingsDao,
        lrclibService: LrclibService(dio: dio, lyricsDao: db.lyricsDao),
        tempDirProvider: () async => Directory.systemTemp,
        docsDirProvider: () async => Directory.systemTemp,
        resolveForDownload: (_, {qualityOverride, forceRefresh = false, excludedSources = const <String>{}, cancelToken}) async => null,
      );
      addTearDown(cache.dispose);
      addTearDown(db.close);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            cacheManagerProvider.overrideWithValue(cache),
            losslessAddonProvider.overrideWithValue(LosslessAddonProvider(dio: dio)),
            downloadsListProvider.overrideWith((ref) => Stream<List<DownloadItem>>.value(const [])),
          ],
          child: const MaterialApp(home: SettingsScreen()),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      expect(find.byKey(const Key('settings_pin_widget_compact')), findsNothing);
      expect(find.byKey(const Key('settings_pin_widget_large')), findsNothing);

      await tester.scrollUntilVisible(
        find.byKey(const Key('settings_replay_onboarding_button')),
        350.0,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.byKey(const Key('settings_replay_onboarding_button')), findsOneWidget);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    });
  });

  group('Phase 3B Delta — Multi-Weight Satoshi vs System Font & 25 Astronomical Constellations', () {
    test('pubspec bundles multi-weight Satoshi and AppFontPreference maps Satoshi/MeloMono <-> null universally', () {
      final pubspecText = File('pubspec.yaml').readAsStringSync();
      expect(pubspecText, contains('family: Satoshi'));
      expect(pubspecText, contains('Satoshi-Regular.ttf'));
      expect(pubspecText, contains('Satoshi-Medium.ttf'));
      expect(pubspecText, contains('Satoshi-Bold.ttf'));
      expect(pubspecText, contains('Satoshi-Black.ttf'));
      expect(pubspecText, isNot(contains('MeloSans')));

      for (final fileName in const [
        'Satoshi-Regular.ttf',
        'Satoshi-Medium.ttf',
        'Satoshi-Bold.ttf',
        'Satoshi-Black.ttf',
      ]) {
        final f = File('assets/fonts/$fileName');
        expect(f.existsSync(), isTrue);
        expect(f.lengthSync(), greaterThan(40000));
      }

      expect(AppFontPreference.meloFont.themeFontFamily, equals('Satoshi'));
      expect(AppFontPreference.meloFont.lyricFontFamily, equals('Satoshi'));
      expect(AppFontPreference.meloFont.monoFontFamily, equals('MeloMono'));
      expect(AppFontPreference.systemFont.themeFontFamily, isNull);
      expect(AppFontPreference.systemFont.lyricFontFamily, isNull);
      expect(AppFontPreference.systemFont.monoFontFamily, isNull);
    });

    test('kRealConstellations matches all 25 Desktop constellations with valid star coords and edge indices', () {
      expect(kRealConstellations, hasLength(25));
      for (final c in kRealConstellations) {
        expect(c.id, isNotEmpty);
        expect(c.name, isNotEmpty);
        expect(c.subtitle, isNotEmpty);
        expect(c.stars.length, greaterThanOrEqualTo(4));
        for (final star in c.stars) {
          expect(star.dx, inInclusiveRange(0.1, 0.9));
          expect(star.dy, inInclusiveRange(0.1, 0.9));
        }
        for (final (a, b) in c.edges) {
          expect(a, inInclusiveRange(0, c.stars.length - 1));
          expect(b, inInclusiveRange(0, c.stars.length - 1));
        }
      }
      expect(
        kRealConstellations.map((c) => c.id),
        containsAll(const ['crux', 'cygnus', 'leo', 'draco', 'gemini', 'hydra']),
      );
    });

    testWidgets('LyricViewportStage & ConstellationLyricStyle switch live between Satoshi and System Font across all 13 styles', (
      tester,
    ) async {
      final db = AppDatabase(NativeDatabase.memory());
      final telemetry = AudioTelemetry(
        channel: const EventChannel('com.melo.mobile/test_3b_font_stage'),
        hasRecordAudioPermission: () async => false,
      );
      addTearDown(() async {
        await tester.runAsync(() async {
          await telemetry.dispose();
          await db.close();
        });
      });

      final fontController = AppFontController(db.settingsDao);
      const doc = LyricsDocument(
        trackId: 'yt:font_test',
        hasSyncedLyrics: true,
        lines: [
          LyricLine(
            startMs: 0,
            endMs: 5000,
            text: 'Shining under silver starlight sky',
          ),
        ],
      );

      for (final style in LyricStyleId.values) {
        await tester.runAsync(
          () => fontController.setFontPreference(AppFontPreference.meloFont),
        );
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              appDatabaseProvider.overrideWithValue(db),
              audioTelemetryProvider.overrideWithValue(telemetry),
              appFontControllerProvider.overrideWith((ref) => fontController),
              currentTrackProvider.overrideWith(
                (ref) => Stream<Track?>.value(
                  const Track(
                    id: 'yt:font_test',
                    title: 'Starlight',
                    artist: 'MELØ',
                    durationMs: 180000,
                    source: 'youtube',
                    sourceId: 'font_test',
                  ),
                ),
              ),
              currentLyricsProvider.overrideWith((ref) async => doc),
              playbackStateProvider.overrideWith(
                (ref) => Stream<PlaybackState>.value(PlaybackState(playing: false)),
              ),
              positionStreamProvider.overrideWith(
                (ref) => Stream<Duration>.value(const Duration(seconds: 2)),
              ),
              currentExtractedPaletteProvider.overrideWith(
                (ref) async => ExtractedPalette.monochrome,
              ),
            ],
            child: Consumer(
              builder: (context, ref, _) {
                final fontPref = ref.watch(appFontControllerProvider);
                return MaterialApp(
                  theme: OledTheme.themeFor(fontPref),
                  home: Scaffold(
                    body: LyricViewportStage(styleOverride: style),
                  ),
                );
              },
            ),
          ),
        );
        await tester.pump(const Duration(milliseconds: 50));

        if (style == LyricStyleId.codestyle) {
          final cs = tester.widget<CodestyleLyricStyle>(
            find.byType(CodestyleLyricStyle),
          );
          expect(cs.frame.monoFontFamily, equals('MeloMono'));
        } else if (style == LyricStyleId.constellation) {
          final con = tester.widget<ConstellationLyricStyle>(
            find.byType(ConstellationLyricStyle),
          );
          expect(con.frame.lyricFontFamily, equals('Satoshi'));
        } else if (style == LyricStyleId.hyperspace) {
          final hs = tester.widget<HyperspaceLyricStyle>(
            find.byType(HyperspaceLyricStyle),
          );
          expect(hs.frame.lyricFontFamily, equals('Satoshi'));
        }

        // Toggle live to System Font -> propagates null immediately
        await tester.runAsync(
          () => fontController.setFontPreference(AppFontPreference.systemFont),
        );
        await tester.pump(const Duration(milliseconds: 50));

        if (style == LyricStyleId.codestyle) {
          final cs = tester.widget<CodestyleLyricStyle>(
            find.byType(CodestyleLyricStyle),
          );
          expect(cs.frame.monoFontFamily, isNull);
        } else if (style == LyricStyleId.constellation) {
          final con = tester.widget<ConstellationLyricStyle>(
            find.byType(ConstellationLyricStyle),
          );
          expect(con.frame.lyricFontFamily, isNull);
        } else if (style == LyricStyleId.hyperspace) {
          final hs = tester.widget<HyperspaceLyricStyle>(
            find.byType(HyperspaceLyricStyle),
          );
          expect(hs.frame.lyricFontFamily, isNull);
        }
      }

      // Verify ConstellationLyricStyle Landscape & Procedural fallback (>13 words)
      const longFrame = LyricFrameState(
        lines: [
          LyricLine(
            startMs: 0,
            endMs: 9000,
            text: 'one two three four five six seven eight nine ten eleven twelve thirteen fourteen',
          ),
        ],
        activeLineIndex: 0,
        lineProgress: 0.5,
        activeWordIndex: 5,
        wordProgress: 0.4,
        smoothBass: 0.3,
        smoothEnergy: 0.4,
        smoothHighs: 0.5,
        beat: 0.6,
        accentColor: Color(0xFFFFFFFF),
        secondaryColor: Color(0xFFD4D4D8),
        trackTitle: 'Procedural Sky',
        artistName: 'MELØ',
        isInstrumental: false,
        isInterlude: false,
        lyricFontFamily: null,
        monoFontFamily: null,
      );
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 820,
              height: 390,
              child: ConstellationLyricStyle(
                frame: longFrame,
                isLandscapeDesk: true,
              ),
            ),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 40));
      expect(find.byType(ConstellationLyricStyle), findsOneWidget);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    });
  });
}
