import 'dart:async';
import 'dart:convert';
import 'dart:io';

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
import 'package:mobile/core/services/artwork_upgrade_service.dart';
import 'package:mobile/data/db/app_database.dart';
import 'package:mobile/data/integrations/sponsorblock_service.dart';
import 'package:mobile/data/lyrics/lrclib_service.dart';
import 'package:mobile/data/models/lyric_models.dart';
import 'package:mobile/data/models/track.dart';
import 'package:mobile/data/providers/audio_provider.dart';
import 'package:mobile/data/providers/stream_resolver.dart';
import 'package:mobile/data/vault/melo_vault_backup.dart';
import 'package:mobile/data/vault/melo_vault_crypto.dart';
import 'package:mobile/features/player/depth_lyrics_view.dart';
import 'package:mobile/features/player/now_playing_screen.dart';
import 'package:mobile/features/player/sleep_timer_sheet.dart';
import 'package:mobile/theme/oled_theme.dart';
import 'package:path/path.dart' as p;

class _Step2gDeck implements MeloAudioPlayer {
  final _events = StreamController<PlaybackEvent>.broadcast();
  final _errors = StreamController<PlayerException>.broadcast();
  final _positions = StreamController<Duration>.broadcast();
  final _durations = StreamController<Duration?>.broadcast();
  final _playing = StreamController<bool>.broadcast();
  final _proc = StreamController<ProcessingState>.broadcast();
  final _sessions = StreamController<int?>.broadcast();

  bool _isPlaying = false;
  Duration _position = Duration.zero;
  Duration? _duration = const Duration(minutes: 4);
  double currentVolume = 1.0;
  final List<double> volumeLog = [];
  int pauseCalls = 0;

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
  Duration get bufferedPosition => _duration ?? Duration.zero;
  @override
  Duration? get duration => _duration;
  @override
  double get speed => 1.0;
  @override
  int? get androidAudioSessionId => null;

  @override
  Future<Duration?> setResolvedSource(
    ResolvedStream stream, {
    required MediaItem mediaItem,
    Duration initialPosition = Duration.zero,
  }) async {
    _position = initialPosition;
    _duration = mediaItem.duration ?? const Duration(minutes: 4);
    _durations.add(_duration);
    return _duration;
  }

  @override
  Future<void> play() async {
    _isPlaying = true;
    _playing.add(true);
  }

  @override
  Future<void> pause() async {
    pauseCalls++;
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
  Future<void> setVolume(double volume) async {
    currentVolume = volume;
    volumeLog.add(volume);
  }

  @override
  Future<void> setSpeed(double speed) async {}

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

class _MapHttpAdapter implements HttpClientAdapter {
  _MapHttpAdapter(this.onFetch);
  final Future<ResponseBody> Function(RequestOptions options) onFetch;
  int calls = 0;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) {
    calls++;
    return onFetch(options);
  }

  @override
  void close({bool force = false}) {}
}

class _MapProvider implements AudioSourceProvider {
  _MapProvider(this.streamsById);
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

  group('Foreground Sleep Timer & Custom Minutes', () {
    late AppDatabase db;
    late Directory tempDir;
    late Directory docsDir;
    late _Step2gDeck deck;
    late DateTime fakeNow;
    late MeloAudioHandler handler;

    setUp(() async {
      db = AppDatabase(NativeDatabase.memory());
      tempDir = await Directory.systemTemp.createTemp('melo_2g_st_t_');
      docsDir = await Directory.systemTemp.createTemp('melo_2g_st_d_');
      deck = _Step2gDeck();
      fakeNow = DateTime(2026, 12, 12, 22, 0, 0);

      final resolver = StreamResolver(
        downloadsDao: db.downloadsDao,
        tracksDao: db.tracksDao,
        settingsDao: db.settingsDao,
        providers: [
          _MapProvider({
            'yt:sleep1': const ResolvedStream(
              uri: '/tmp/sleep1.opus',
              isLocal: true,
              format: 'opus',
              bitrateKbps: 160,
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
        player: deck,
        streamResolver: resolver,
        cacheManager: cache,
        tracksDao: db.tracksDao,
        libraryDao: db.libraryDao,
        sponsorBlockService: SponsorBlockService(
          dio: Dio(),
          settingsDao: db.settingsDao,
        ),
        audioTelemetry: AudioTelemetry(
          channel: const EventChannel('com.melo.mobile/step2g_sleep_tel'),
          hasRecordAudioPermission: () async => false,
        ),
        audioSessionSetup: AudioSessionSetup(
          session: _StubAudioSession(),
          isPlaying: () => deck.playing,
          onPause: () => handler.pause(),
          onResume: () => handler.play(),
          onVolumeChange: (v) => handler.setVolume(v),
        ),
        nowProvider: () => fakeNow,
      );
      await handler.initialize();
      await handler.playTrack(
        const Track(
          id: 'yt:sleep1',
          title: 'Night Drive',
          artist: 'Artist',
          durationMs: 240000,
          source: 'youtube',
          sourceId: 'sleep1',
        ),
      );
    });

    tearDown(() async {
      await handler.dispose();
      await db.close();
      if (await tempDir.exists()) await tempDir.delete(recursive: true);
      if (await docsDir.exists()) await docsDir.delete(recursive: true);
    });

    test('Wall-clock deadline fades volume smoothly 1.0 -> 0.0, pauses, and restores volume', () async {
      handler.startSleepTimerSeconds(10, fadeOutSeconds: 5);
      expect(handler.sleepTimerState.isActive, isTrue);

      // Advance wall clock by 7s -> 3s left (inside 5s fade window -> ~0.6 vol)
      fakeNow = fakeNow.add(const Duration(seconds: 7));
      await handler.evaluateSleepTimerNow();
      expect(handler.sleepTimerState.isFadingOut, isTrue);
      expect(deck.currentVolume, closeTo(0.6, 0.01));

      // Advance to 9s elapsed -> 1s left (~0.2 vol)
      fakeNow = fakeNow.add(const Duration(seconds: 2));
      await handler.evaluateSleepTimerNow();
      expect(deck.currentVolume, closeTo(0.2, 0.01));

      // Advance past deadline -> hits 0.0, pauses playback, restores 1.0, clears timer!
      fakeNow = fakeNow.add(const Duration(seconds: 2));
      await handler.evaluateSleepTimerNow();
      expect(deck.playing, isFalse);
      expect(deck.pauseCalls, greaterThanOrEqualTo(1));
      expect(handler.volume, closeTo(1.0, 0.001));
      expect(deck.currentVolume, closeTo(1.0, 0.001));
      expect(handler.sleepTimerState.isActive, isFalse);
      expect(handler.currentTrack?.id, 'yt:sleep1');
    });

    testWidgets('SleepTimerSheet Custom minutes input configures foreground sleep timer', (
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
          ],
          child: MaterialApp(
            theme: OledTheme.darkTheme,
            home: Builder(
              builder: (context) => Scaffold(
                body: Center(
                  child: FilledButton(
                    key: const Key('open_sleep_sheet_btn'),
                    onPressed: () => unawaited(showSleepTimerSheet(context)),
                    child: const Text('Open'),
                  ),
                ),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.byKey(const Key('open_sleep_sheet_btn')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      await tester.tap(find.byKey(const Key('sleep_timer_custom_tile')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));

      await tester.enterText(
        find.byKey(const Key('sleep_custom_minutes_input')),
        '42',
      );
      await tester.pump();

      await tester.ensureVisible(
        find.byKey(const Key('sleep_custom_start_button')),
      );
      await tester.pump();
      await tester.tap(find.byKey(const Key('sleep_custom_start_button')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      expect(handler.sleepTimerState.isActive, isTrue);
      expect(handler.sleepTimerState.totalSeconds, 42 * 60);

      await tester.runAsync(() => handler.cancelSleepTimer());
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 50));
    });
  });

  group('Encryption OFF across Downloads & MELO_Backup Export/Restore', () {
    late AppDatabase db;
    late Directory tempDir;
    late Directory docsDir;
    late Directory backupRoot;

    setUp(() async {
      db = AppDatabase(NativeDatabase.memory());
      tempDir = await Directory.systemTemp.createTemp('melo_2g_bak_t_');
      docsDir = await Directory.systemTemp.createTemp('melo_2g_bak_d_');
      backupRoot = await Directory.systemTemp.createTemp('melo_2g_bak_r_');
    });

    tearDown(() async {
      await db.close();
      if (await tempDir.exists()) await tempDir.delete(recursive: true);
      if (await docsDir.exists()) await docsDir.delete(recursive: true);
      if (await backupRoot.exists()) await backupRoot.delete(recursive: true);
    });

    test('Encryption OFF writes plain <Artist - Title.opus> in both downloads and backup without .melo', () async {
      final crypto = MeloVaultCrypto(
        inMemoryOverrideKey: Uint8List.fromList(List<int>.generate(32, (i) => i + 5)),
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
      final backupService = MeloVaultBackupService(
        crypto: crypto,
        cacheManager: cache,
        downloadsDao: db.downloadsDao,
        libraryDao: db.libraryDao,
        tracksDao: db.tracksDao,
        backupRootProvider: () async => backupRoot,
      );

      // Encryption OFF
      await cache.setEncryptDownloadsEnabled(false);

      const track = Track(
        id: 'yt:plain_exp_1',
        title: 'Save Your Tears',
        artist: 'The Weeknd',
        durationMs: 215000,
        source: 'youtube',
        sourceId: 'plain_exp_1',
      );
      final streamCacheDir = await cache.getStreamCacheDir();
      await File(
        p.join(streamCacheDir.path, 'yt_plain_exp_1.opus'),
      ).writeAsBytes(List<int>.filled(2048, 77));

      final dlRes = await cache.enqueueDownload(track);
      expect(dlRes.accepted, isTrue);

      final result = await backupService.exportOfflineBackup(
        now: DateTime(2026, 12, 12),
      );
      expect(result.trackCount, 1);

      final plainBackupFile = File(
        p.join(result.backupDir.path, 'audio', 'The Weeknd - Save Your Tears.opus'),
      );
      expect(await plainBackupFile.exists(), isTrue);
      expect(await MeloVaultCrypto.isMeloFile(plainBackupFile), isFalse);
      expect(
        await Directory(p.join(result.backupDir.path, 'vault')).exists(),
        isFalse,
      );

      final manifest =
          jsonDecode(
            await File(p.join(result.backupDir.path, 'manifest.json')).readAsString(),
          ) as Map<String, dynamic>;
      final entry = (manifest['vaultFiles'] as List<dynamic>).single
          as Map<String, dynamic>;
      expect(entry['encrypted'], isFalse);
      expect(entry['fileName'], 'The Weeknd - Save Your Tears.opus');

      // Wipe download record + restore while encryption stays OFF -> plain restored cleanly!
      await cache.deleteDownload(track.id);
      final restoreRes = await backupService.restoreOfflineBackup(result.backupDir);
      expect(restoreRes.restoredTracks, 1);
      final restoredDl = await db.downloadsDao.getCompletedDownload(track.id);
      expect(restoredDl, isNotNull);
      expect(p.basename(restoredDl!.filePath), 'The Weeknd - Save Your Tears.opus');
    });
  });

  group('ArtworkUpgradeService HD scraper & fallback chain', () {
    test('Upgrades iTunes 100x100bb -> 1200x1200bb, caches in LRU, and persists into Drift', () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);

      const track = Track(
        id: 'yt:art_test_1',
        title: 'Starboy (Official Video)',
        artist: 'The Weeknd',
        durationMs: 230000,
        artworkUrl: 'https://i.ytimg.com/vi/art_test_1/hqdefault.jpg',
        source: 'youtube',
        sourceId: 'art_test_1',
      );
      await db.tracksDao.upsertTrack(track);

      final adapter = _MapHttpAdapter((opts) async {
        expect(opts.uri.host, 'itunes.apple.com');
        return ResponseBody.fromString(
          jsonEncode({
            'results': [
              {
                'trackName': 'Starboy',
                'artistName': 'The Weeknd',
                'artworkUrl100':
                    'https://is1-ssl.mzstatic.com/image/thumb/Music125/v4/xx/100x100bb.jpg',
              },
            ],
          }),
          200,
          headers: {
            Headers.contentTypeHeader: [Headers.jsonContentType],
          },
        );
      });
      final service = ArtworkUpgradeService(
        dio: Dio()..httpClientAdapter = adapter,
        tracksDao: db.tracksDao,
      );

      final first = await service.upgradeArtworkForTrack(track);
      expect(
        first,
        'https://is1-ssl.mzstatic.com/image/thumb/Music125/v4/xx/1200x1200bb.jpg',
      );
      expect(adapter.calls, 1);

      // Persisted into Drift
      final persisted = await db.tracksDao.getTrackById(track.id);
      expect(persisted?.artworkUrl, first);

      // Second call hits LRU memory cache (zero extra HTTP requests!)
      final second = await service.upgradeArtworkForTrack(track);
      expect(second, first);
      expect(adapter.calls, 1);

      // googleusercontent direct host upgrade
      expect(
        ArtworkUpgradeService.upgradeKnownHostResolution(
          'https://lh3.googleusercontent.com/abc123=w120-h120-l90-rj',
        ),
        'https://lh3.googleusercontent.com/abc123=w1000-h1000-l90-rj',
      );
    });
  });

  group('DepthLyricsView initial mid-song snap & 100% reliable Sync + Audio Quality Pill', () {
    late AppDatabase db;
    late Directory tempDir;
    late Directory docsDir;
    late _Step2gDeck deck;
    late CacheManager cache;
    late StreamResolver resolver;
    late AudioTelemetry telemetry;
    late MeloAudioHandler handler;
    const qualTrack = Track(
      id: 'yt:qual1',
      title: 'Blinding Lights',
      artist: 'The Weeknd',
      durationMs: 200000,
      source: 'youtube',
      sourceId: 'qual1',
    );

    setUp(() async {
      db = AppDatabase(NativeDatabase.memory());
      tempDir = await Directory.systemTemp.createTemp('melo_2g_np_t_');
      docsDir = await Directory.systemTemp.createTemp('melo_2g_np_d_');
      deck = _Step2gDeck();
      final vaultCrypto = MeloVaultCrypto(
        inMemoryOverrideKey: Uint8List.fromList(List<int>.filled(32, 9)),
      );
      cache = CacheManager(
        dio: Dio(),
        downloadsDao: db.downloadsDao,
        tracksDao: db.tracksDao,
        settingsDao: db.settingsDao,
        lrclibService: LrclibService(dio: Dio(), lyricsDao: db.lyricsDao),
        vaultCrypto: vaultCrypto,
        tempDirProvider: () async => tempDir,
        docsDirProvider: () async => docsDir,
        resolveForDownload: (_, {qualityOverride, forceRefresh = false, excludedSources = const {}, cancelToken}) async => null,
      );
      resolver = StreamResolver(
        downloadsDao: db.downloadsDao,
        tracksDao: db.tracksDao,
        settingsDao: db.settingsDao,
        providers: [
          _MapProvider({
            qualTrack.id: const ResolvedStream(
              uri: '/tmp/qual1.opus',
              isLocal: true,
              format: 'opus',
              bitrateKbps: 160,
              source: 'cache',
            ),
          }),
        ],
      );
      telemetry = AudioTelemetry(
        channel: const EventChannel('com.melo.mobile/step2g_np_tel'),
        hasRecordAudioPermission: () async => false,
      );
      handler = MeloAudioHandler(
        player: deck,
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
      await handler.playTrack(qualTrack);
    });

    tearDown(() async {
      await handler.dispose();
      await telemetry.dispose();
      await db.close();
      if (await tempDir.exists()) await tempDir.delete(recursive: true);
      if (await docsDir.exists()) await docsDir.delete(recursive: true);
    });

    testWidgets('Opens directly on mid-song activeLineIndex and Sync scrolls cleanly back from offset 0.0', (
      tester,
    ) async {
      final lines = List<LyricLine>.generate(
        35,
        (i) => LyricLine(
          startMs: i * 3000,
          endMs: (i + 1) * 3000,
          text: 'Lyric line number $i for depth sync test',
        ),
      );
      final doc = LyricsDocument(
        trackId: 'yt:lyrics_snap',
        hasSyncedLyrics: true,
        lines: lines,
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: OledTheme.darkTheme,
          home: Scaffold(
            body: DepthLyricsView(
              lyricsOverride: AsyncValue.data(doc),
              positionMsOverride: 25 * 3000 + 500, // line 25 active
              onSeek: (_) {},
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      final scrollFinder = find.byKey(const Key('depth_lyrics_scroll_view'));
      final scrollView = tester.widget<SingleChildScrollView>(scrollFinder);
      final controller = scrollView.controller!;
      expect(controller.offset, greaterThan(150.0));

      // User scrolls manually all the way back to offset 0.0 -> Sync pill appears
      await tester.drag(scrollFinder, const Offset(0, 350));
      await tester.pump();
      controller.jumpTo(0.0);
      await tester.pump(const Duration(milliseconds: 50));

      expect(find.byKey(const Key('lyrics_sync_pill')), findsOneWidget);
      expect(controller.offset, 0.0);

      // Tap Sync pill -> returns directly to active line 25!
      await tester.tap(find.byKey(const Key('lyrics_sync_pill')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 20));
      await tester.pump(const Duration(milliseconds: 450));

      expect(find.byKey(const Key('lyrics_sync_pill')), findsNothing);
      expect(controller.offset, greaterThan(150.0));

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 50));
    });

    testWidgets('NowPlayingScreen shows subtle Audio Quality Pill for active stream', (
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
            upgradedTrackArtworkProvider(qualTrack).overrideWith((_) async => null),
            currentLyricsProvider.overrideWith(
              (_) async => const LyricsDocument(trackId: 'yt:qual1'),
            ),
          ],
          child: MaterialApp(
            theme: OledTheme.darkTheme,
            home: const NowPlayingScreen(),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 80));

      expect(find.byKey(const Key('now_playing_quality_pill')), findsOneWidget);
      expect(find.text('OPUS • LOCAL'), findsOneWidget);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 50));
    });
  });
}
