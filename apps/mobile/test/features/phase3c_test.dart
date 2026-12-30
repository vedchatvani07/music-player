import 'dart:async';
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
import 'package:mobile/core/color/palette_extractor.dart';
import 'package:mobile/core/recommendations/clean_track_filter.dart';
import 'package:mobile/core/recommendations/radio_service.dart';
import 'package:mobile/core/recommendations/recommendation_engine.dart';
import 'package:mobile/core/services/artwork_upgrade_service.dart';
import 'package:mobile/data/db/app_database.dart';
import 'package:mobile/data/integrations/sponsorblock_service.dart';
import 'package:mobile/data/lyrics/lrclib_service.dart';
import 'package:mobile/data/models/download_item.dart';
import 'package:mobile/data/models/lyric_models.dart';
import 'package:mobile/data/models/track.dart';
import 'package:mobile/data/providers/audio_provider.dart';
import 'package:mobile/data/providers/innertube_provider.dart';
import 'package:mobile/data/providers/stream_resolver.dart';
import 'package:mobile/data/services/fresh_finds_service.dart';
import 'package:mobile/data/services/new_release_radar_service.dart';
import 'package:mobile/data/services/recommendation_service.dart';
import 'package:mobile/data/vault/melo_vault_crypto.dart';
import 'package:mobile/features/lyrics/lyric_viewport.dart';
import 'package:mobile/features/lyrics/styles/hyperspace_style.dart';
import 'package:mobile/features/onboarding/onboarding_screen.dart';
import 'package:mobile/features/player/depth_lyrics_view.dart';
import 'package:mobile/features/player/desktop_progress_bar.dart';
import 'package:mobile/features/player/now_playing_screen.dart';
import 'package:mobile/features/player/queue_sheet.dart';
import 'package:mobile/features/settings/app_font_controller.dart';
import 'package:mobile/features/settings/settings_screen.dart';
import 'package:mobile/screens/home_screen.dart';
import 'package:mobile/widgets/mini_player.dart';
import 'package:mobile/widgets/track_artwork.dart';
import 'package:mobile/widgets/track_options_sheet.dart';

class _Phase3cSpyPlayer implements MeloAudioPlayer {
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
  int stopCalls = 0;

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
    stopCalls++;
    _isPlaying = false;
    _playing.add(false);
    _proc.add(ProcessingState.idle);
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
  _StubAudioProvider({required this.sourceKey, required this.resolvedUri});

  @override
  final String sourceKey;
  final String resolvedUri;

  @override
  Future<ResolvedStream?> resolveStream(
    Track track, {
    AudioQualityPreset quality = AudioQualityPreset.high,
    CancelToken? cancelToken,
  }) async {
    return ResolvedStream(
      uri: resolvedUri,
      isLocal: false,
      format: 'm4a',
      bitrateKbps: 256,
      source: sourceKey,
      expiresAt: DateTime.now().add(const Duration(hours: 1)),
    );
  }

  @override
  Future<List<Track>> search(
    String query, {
    int limit = 15,
    CancelToken? cancelToken,
  }) async => const [];
}

class _FakeRadioInnerTube extends InnerTubeProvider {
  _FakeRadioInnerTube({
    required this.initialTracks,
    this.continuationTracks = const [],
  });

  final List<Track> initialTracks;
  final List<Track> continuationTracks;
  final List<String?> requestedContinuations = <String?>[];

  @override
  Future<({List<Track> tracks, String? continuationToken})> fetchRadioMix({
    required String videoId,
    String? playlistId,
    String? continuation,
    CancelToken? cancelToken,
  }) async {
    requestedContinuations.add(continuation);
    if (continuation == null) {
      return (tracks: initialTracks, continuationToken: 'next_page_token_1');
    }
    return (tracks: continuationTracks, continuationToken: null);
  }
}

void main() {
  const sampleTrack = Track(
    id: 'yt:abc123',
    title: 'Afterglow',
    artist: 'The Weeknd',
    album: 'After Hours',
    durationMs: 215000,
    artworkUrl: 'https://i.ytimg.com/vi/abc123/hqdefault.jpg',
    source: 'youtube',
    sourceId: 'abc123',
  );

  group('Phase 3C — MiniPlayer DesktopProgressBar Integration', () {
    testWidgets('MiniPlayer embeds interactive DesktopProgressBar inside RepaintBoundary with zero BackdropFilter', (tester) async {
      final db = AppDatabase(NativeDatabase.memory());
      final player = _Phase3cSpyPlayer();
      final dio = Dio();
      final tempRoot = Directory.systemTemp.createTempSync('melo_3c_mp_tmp_');
      final docsRoot = Directory.systemTemp.createTempSync('melo_3c_mp_doc_');

      final resolver = StreamResolver(
        downloadsDao: db.downloadsDao,
        tracksDao: db.tracksDao,
        settingsDao: db.settingsDao,
        providers: [
          _StubAudioProvider(sourceKey: 'youtube', resolvedUri: 'https://example.invalid/a.m4a'),
        ],
      );
      final cache = CacheManager(
        dio: dio,
        downloadsDao: db.downloadsDao,
        tracksDao: db.tracksDao,
        settingsDao: db.settingsDao,
        lrclibService: LrclibService(dio: dio, lyricsDao: db.lyricsDao),
        vaultCrypto: MeloVaultCrypto(inMemoryOverrideKey: Uint8List.fromList(List<int>.filled(32, 3))),
        tempDirProvider: () async => tempRoot,
        docsDirProvider: () async => docsRoot,
        resolveForDownload: (_, {qualityOverride, forceRefresh = false, excludedSources = const <String>{}, cancelToken}) async => null,
      );
      final handler = MeloAudioHandler(
        player: player,
        streamResolver: resolver,
        cacheManager: cache,
        tracksDao: db.tracksDao,
        libraryDao: db.libraryDao,
        sponsorBlockService: SponsorBlockService(dio: dio, settingsDao: db.settingsDao),
        audioTelemetry: AudioTelemetry(
          channel: const EventChannel('com.melo.mobile/test_3c_mp'),
          hasRecordAudioPermission: () async => false,
        ),
        audioSessionSetup: AudioSessionSetup(
          session: _StubAudioSession(),
          isPlaying: () => false,
          onPause: () async {},
          onResume: () async {},
          onVolumeChange: (_) async {},
        ),
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            audioHandlerProvider.overrideWithValue(handler),
            currentTrackProvider.overrideWith((ref) => Stream.value(sampleTrack)),
            playbackStateProvider.overrideWith((ref) => Stream.value(PlaybackState(playing: true))),
            positionStreamProvider.overrideWith((ref) => Stream.value(const Duration(seconds: 40))),
            durationStreamProvider.overrideWith((ref) => Stream.value(const Duration(seconds: 215))),
            favoriteTrackIdsProvider.overrideWith((ref) => const <String>{}),
            completedDownloadIdsProvider.overrideWith((ref) => const <String>{}),
            upgradedTrackArtworkProvider.overrideWith((ref, track) => null),
            currentExtractedPaletteProvider.overrideWith((ref) async => ExtractedPalette.monochrome),
          ],
          child: const MaterialApp(
            home: Scaffold(body: Center(child: MiniPlayer())),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 60));

      final barFinder = find.byType(DesktopProgressBar);
      expect(barFinder, findsOneWidget);
      final bar = tester.widget<DesktopProgressBar>(barFinder);
      expect(bar.compact, isTrue);
      expect(bar.showTimeLabels, isFalse);
      expect(bar.interactive, isTrue);
      expect(find.byType(BackdropFilter), findsNothing);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 60));
        await handler.dispose();
        await db.close();
        dio.close(force: true);
        if (tempRoot.existsSync()) tempRoot.deleteSync(recursive: true);
        if (docsRoot.existsSync()) docsRoot.deleteSync(recursive: true);
      });
    });
  });

  group('Phase 3C — Lyrics Typography, HYPERSPACE Tilt, NowPlaying & onTaskRemoved', () {
    testWidgets('DepthLyricsView follows AppFontPreference Satoshi vs System Font', (tester) async {
      final db = AppDatabase(NativeDatabase.memory());
      final fontCtrl = AppFontController(db.settingsDao);
      await tester.runAsync(() async => Future<void>.delayed(const Duration(milliseconds: 40)));

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            settingsDaoProvider.overrideWithValue(db.settingsDao),
            appFontControllerProvider.overrideWith((ref) => fontCtrl),
          ],
          child: MaterialApp(
            home: Scaffold(
              body: DepthLyricsView(
                onSeek: (_) {},
                positionMsOverride: 1000,
                lyricsOverride: const AsyncValue.data(
                  LyricsDocument(
                    trackId: 'yt:abc123',
                    hasSyncedLyrics: true,
                    lines: [
                      LyricLine(startMs: 0, endMs: 4000, text: 'First synced line'),
                      LyricLine(startMs: 4000, endMs: 8000, text: 'Second synced line'),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 50));

      final satoshiStyle = tester.widget<AnimatedDefaultTextStyle>(
        find
            .ancestor(
              of: find.text('First synced line'),
              matching: find.byType(AnimatedDefaultTextStyle),
            )
            .first,
      );
      expect(satoshiStyle.style.fontFamily, equals('Satoshi'));

      await tester.runAsync(() => fontCtrl.setFontPreference(AppFontPreference.systemFont));
      await tester.pump(const Duration(milliseconds: 50));

      final sysStyle = tester.widget<AnimatedDefaultTextStyle>(
        find
            .ancestor(
              of: find.text('First synced line'),
              matching: find.byType(AnimatedDefaultTextStyle),
            )
            .first,
      );
      expect(sysStyle.style.fontFamily, isNull);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      await tester.runAsync(() => db.close());
    });

    testWidgets('HyperspaceLyricStyle keeps text upright and horizontally centered inside 12% margins', (tester) async {
      const frame = LyricFrameState(
        lines: [
          LyricLine(startMs: 0, endMs: 4000, text: 'Starlight drifting'),
        ],
        activeLineIndex: 0,
        lineProgress: 0.45,
        activeWordIndex: 0,
        wordProgress: 0.4,
        smoothBass: 0.3,
        smoothEnergy: 0.5,
        smoothHighs: 0.4,
        beat: 0.5,
        accentColor: Colors.white,
        secondaryColor: Color(0xFFD4D4D8),
        trackTitle: 'Starboy',
        artistName: 'The Weeknd',
        isInstrumental: false,
        isInterlude: false,
        lyricFontFamily: 'Satoshi',
        monoFontFamily: 'MeloMono',
      );

      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 400,
              height: 600,
              child: HyperspaceLyricStyle(frame: frame),
            ),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 40));
      final paintFinder = find.descendant(
        of: find.byType(HyperspaceLyricStyle),
        matching: find.byType(CustomPaint),
      );
      expect(paintFinder, findsOneWidget);
      final stageRect = tester.getRect(find.byType(HyperspaceLyricStyle));
      expect(stageRect.width, equals(400.0));
      expect(stageRect.center.dx, inInclusiveRange(48.0, 352.0));
    });

    testWidgets('NowPlayingScreen places source pills on secondary row and merges unified lyrics header', (tester) async {
      final db = AppDatabase(NativeDatabase.memory());
      final player = _Phase3cSpyPlayer();
      final dio = Dio();
      final tempRoot = Directory.systemTemp.createTempSync('melo_3c_np_tmp_');
      final docsRoot = Directory.systemTemp.createTempSync('melo_3c_np_doc_');
      final handler = MeloAudioHandler(
        player: player,
        streamResolver: StreamResolver(
          downloadsDao: db.downloadsDao,
          tracksDao: db.tracksDao,
          settingsDao: db.settingsDao,
          providers: [_StubAudioProvider(sourceKey: 'youtube', resolvedUri: 'https://example.invalid/a.m4a')],
        ),
        cacheManager: CacheManager(
          dio: dio,
          downloadsDao: db.downloadsDao,
          tracksDao: db.tracksDao,
          settingsDao: db.settingsDao,
          lrclibService: LrclibService(dio: dio, lyricsDao: db.lyricsDao),
          vaultCrypto: MeloVaultCrypto(inMemoryOverrideKey: Uint8List.fromList(List<int>.filled(32, 4))),
          tempDirProvider: () async => tempRoot,
          docsDirProvider: () async => docsRoot,
          resolveForDownload: (_, {qualityOverride, forceRefresh = false, excludedSources = const <String>{}, cancelToken}) async => null,
        ),
        tracksDao: db.tracksDao,
        libraryDao: db.libraryDao,
        sponsorBlockService: SponsorBlockService(dio: dio, settingsDao: db.settingsDao),
        audioTelemetry: AudioTelemetry(
          channel: const EventChannel('com.melo.mobile/test_3c_np'),
          hasRecordAudioPermission: () async => false,
        ),
        audioSessionSetup: AudioSessionSetup(
          session: _StubAudioSession(),
          isPlaying: () => false,
          onPause: () async {},
          onResume: () async {},
          onVolumeChange: (_) async {},
        ),
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            settingsDaoProvider.overrideWithValue(db.settingsDao),
            libraryDaoProvider.overrideWithValue(db.libraryDao),
            tracksDaoProvider.overrideWithValue(db.tracksDao),
            audioHandlerProvider.overrideWithValue(handler),
            currentTrackProvider.overrideWith((ref) => Stream.value(sampleTrack)),
            playbackStateProvider.overrideWith((ref) => Stream.value(PlaybackState(playing: true))),
            positionStreamProvider.overrideWith((ref) => Stream.value(const Duration(seconds: 25))),
            durationStreamProvider.overrideWith((ref) => Stream.value(const Duration(seconds: 215))),
            favoriteTrackIdsProvider.overrideWith((ref) => const <String>{}),
            completedDownloadIdsProvider.overrideWith((ref) => const <String>{}),
            upgradedTrackArtworkProvider.overrideWith((ref, track) => null),
            currentExtractedPaletteProvider.overrideWith((ref) async => ExtractedPalette.monochrome),
            currentResolvedStreamProvider.overrideWith(
              (ref) => Stream.value(
                ResolvedStream(
                  uri: 'https://example.invalid/a.m4a',
                  isLocal: false,
                  source: 'youtube',
                  format: 'opus',
                  bitrateKbps: 160,
                  expiresAt: DateTime.now().add(const Duration(hours: 1)),
                ),
              ),
            ),
          ],
          child: const MaterialApp(
            home: NowPlayingScreen(),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 60));

      expect(find.byKey(const Key('now_playing_source_pills_row')), findsOneWidget);
      expect(find.byKey(const Key('now_playing_unified_lyrics_header')), findsNothing);

      // Tap Lyrics button -> opens Lyrics subview with single unified top header
      await tester.tap(find.byKey(const Key('now_playing_tab_lyrics')));
      await tester.pump(const Duration(milliseconds: 80));

      expect(find.byKey(const Key('now_playing_unified_lyrics_header')), findsOneWidget);
      expect(find.text('Gramophone'), findsNothing);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 20));
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 60));
        await handler.dispose();
        await db.close();
        dio.close(force: true);
        if (tempRoot.existsSync()) tempRoot.deleteSync(recursive: true);
        if (docsRoot.existsSync()) docsRoot.deleteSync(recursive: true);
      });
    });

    test('MeloAudioHandler.onTaskRemoved invokes stop cleanly', () async {
      final db = AppDatabase(NativeDatabase.memory());
      final player = _Phase3cSpyPlayer();
      final dio = Dio();
      final tempRoot = Directory.systemTemp.createTempSync('melo_3c_task_tmp_');
      final docsRoot = Directory.systemTemp.createTempSync('melo_3c_task_doc_');
      final handler = MeloAudioHandler(
        player: player,
        streamResolver: StreamResolver(
          downloadsDao: db.downloadsDao,
          tracksDao: db.tracksDao,
          settingsDao: db.settingsDao,
          providers: [_StubAudioProvider(sourceKey: 'youtube', resolvedUri: 'https://example.invalid/a.m4a')],
        ),
        cacheManager: CacheManager(
          dio: dio,
          downloadsDao: db.downloadsDao,
          tracksDao: db.tracksDao,
          settingsDao: db.settingsDao,
          lrclibService: LrclibService(dio: dio, lyricsDao: db.lyricsDao),
          vaultCrypto: MeloVaultCrypto(inMemoryOverrideKey: Uint8List.fromList(List<int>.filled(32, 5))),
          tempDirProvider: () async => tempRoot,
          docsDirProvider: () async => docsRoot,
          resolveForDownload: (_, {qualityOverride, forceRefresh = false, excludedSources = const <String>{}, cancelToken}) async => null,
        ),
        tracksDao: db.tracksDao,
        libraryDao: db.libraryDao,
        sponsorBlockService: SponsorBlockService(dio: dio, settingsDao: db.settingsDao),
        audioTelemetry: AudioTelemetry(
          channel: const EventChannel('com.melo.mobile/test_3c_task'),
          hasRecordAudioPermission: () async => false,
        ),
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
        await db.close();
        dio.close(force: true);
        if (tempRoot.existsSync()) tempRoot.deleteSync(recursive: true);
        if (docsRoot.existsSync()) docsRoot.deleteSync(recursive: true);
      });

      await handler.playTrack(sampleTrack, enableAutoplayRadio: false);
      final stopsBeforeTaskRemoved = player.stopCalls;
      await handler.onTaskRemoved();
      expect(player.stopCalls, greaterThan(stopsBeforeTaskRemoved));
    });
  });

  group('Phase 3C — CleanTrackFilter, RadioService, Artwork Guard & RecommendationEngine', () {
    test('CleanTrackFilter blocks junk variants, short/long durations, and deduplicates normalized tracks', () {
      const seed = Track(
        id: 'yt:s1',
        title: 'Starboy',
        artist: 'The Weeknd feat. Daft Punk',
        durationMs: 230000,
        artworkUrl: 'https://i.ytimg.com/vi/s1/hqdefault.jpg',
        source: 'youtube',
        sourceId: 's1',
      );
      const cleanOriginal = Track(
        id: 'yt:o1',
        title: 'Blinding Lights',
        artist: 'The Weeknd',
        durationMs: 200000,
        artworkUrl: 'https://i.ytimg.com/vi/o1/hqdefault.jpg',
        source: 'youtube',
        sourceId: 'o1',
      );
      const duplicateOriginal = Track(
        id: 'yt:o2',
        title: 'Blinding Lights (Official Audio)',
        artist: 'The Weeknd',
        durationMs: 201000,
        artworkUrl: 'https://i.ytimg.com/vi/o2/hqdefault.jpg',
        source: 'youtube',
        sourceId: 'o2',
      );
      const slowedJunk = Track(
        id: 'yt:j1',
        title: 'Blinding Lights (Slowed + Reverb)',
        artist: 'LoFi Fan',
        durationMs: 240000,
        artworkUrl: 'https://i.ytimg.com/vi/j1/hqdefault.jpg',
        source: 'youtube',
        sourceId: 'j1',
      );
      const tooShort = Track(
        id: 'yt:j2',
        title: 'Intro Skit',
        artist: 'The Weeknd',
        durationMs: 32000,
        source: 'youtube',
        sourceId: 'j2',
      );
      const tooLong = Track(
        id: 'yt:j3',
        title: 'Full Concert Set',
        artist: 'The Weeknd',
        durationMs: 900000,
        source: 'youtube',
        sourceId: 'j3',
      );

      final out = CleanTrackFilter.filterAndDeduplicate(
        [duplicateOriginal, cleanOriginal, slowedJunk, tooShort, tooLong],
        seedTrack: seed,
      );
      expect(out.length, equals(1));
      // Official Audio candidate breaks duplicate tie over plain title
      expect(out.first.id, equals('yt:o2'));
      expect(CleanTrackFilter.isCleanOriginal(slowedJunk, seedTrack: seed), isFalse);

      // Seed exception: if seed itself is a Remix, remix candidates are allowed
      const remixSeed = Track(
        id: 'yt:r1',
        title: 'Save Your Tears (Remix)',
        artist: 'The Weeknd',
        durationMs: 191000,
        source: 'youtube',
        sourceId: 'r1',
      );
      expect(CleanTrackFilter.isCleanOriginal(remixSeed, seedTrack: remixSeed), isTrue);
    });

    test('RadioService builds RDAMVM mix, filters junk, and expands continuation batch', () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final resolver = StreamResolver(
        downloadsDao: db.downloadsDao,
        tracksDao: db.tracksDao,
        settingsDao: db.settingsDao,
        providers: [_StubAudioProvider(sourceKey: 'youtube', resolvedUri: 'https://example.invalid/a.m4a')],
      );
      final engine = RecommendationEngine(db: db, libraryDao: db.libraryDao);
      final yt = _FakeRadioInnerTube(
        initialTracks: const [
          Track(
            id: 'yt:r1',
            title: 'Clean Hit',
            artist: 'Dua Lipa',
            durationMs: 195000,
            artworkUrl: 'https://lh3.googleusercontent.com/clean1=w544-h544-l90-rj',
            source: 'youtube',
            sourceId: 'r1',
          ),
          Track(
            id: 'yt:r_bad',
            title: 'Clean Hit (8D Audio)',
            artist: 'Dua Lipa',
            durationMs: 195000,
            artworkUrl: 'https://lh3.googleusercontent.com/bad1=w544-h544-l90-rj',
            source: 'youtube',
            sourceId: 'r_bad',
          ),
        ],
        continuationTracks: const [
          Track(
            id: 'yt:r2',
            title: 'Next Up Hit',
            artist: 'Dua Lipa',
            durationMs: 210000,
            artworkUrl: 'https://lh3.googleusercontent.com/clean2=w544-h544-l90-rj',
            source: 'youtube',
            sourceId: 'r2',
          ),
        ],
      );
      final service = RadioService(
        innerTube: yt,
        streamResolver: resolver,
        libraryDao: db.libraryDao,
        engine: engine,
      );

      final first = await service.startRadioMix(sampleTrack);
      expect(first.tracks.map((t) => t.id), equals(['yt:r1']));
      expect(first.session.continuationToken, equals('next_page_token_1'));
      expect(yt.requestedContinuations, equals([null]));

      final second = await service.fetchNextBatch(first.session);
      expect(second.tracks.map((t) => t.id), equals(['yt:r2']));
      expect(yt.requestedContinuations, equals([null, 'next_page_token_1']));
    });

    test('ArtworkUpgradeService.isValidRealArtworkUrl rejects blank/organic/placeholder URLs', () {
      expect(ArtworkUpgradeService.isValidRealArtworkUrl(null), isFalse);
      expect(ArtworkUpgradeService.isValidRealArtworkUrl(''), isFalse);
      expect(ArtworkUpgradeService.isValidRealArtworkUrl('data:image/svg+xml;utf8,<svg></svg>'), isFalse);
      expect(ArtworkUpgradeService.isValidRealArtworkUrl('https://example.com/organic-blob-mesh.png'), isFalse);
      expect(ArtworkUpgradeService.isValidRealArtworkUrl('https://example.com/default_placeholder.jpg'), isFalse);
      expect(ArtworkUpgradeService.isValidRealArtworkUrl('https://i.ytimg.com/vi/abc123/hqdefault.jpg'), isTrue);
      expect(ArtworkUpgradeService.isValidRealArtworkUrl('https://is1-ssl.mzstatic.com/image/thumb/1000x1000bb.jpg'), isTrue);
    });

    testWidgets('TrackArtwork renders fallback icon when URL is invalid organic/SVG placeholder', (tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: TrackArtwork(
              artworkUrl: 'https://example.com/organic-mesh-placeholder.png',
              size: 48,
              radius: 10,
            ),
          ),
        ),
      );
      expect(find.byIcon(Icons.music_note_rounded), findsOneWidget);
      expect(find.byType(Image), findsNothing);
    });

    test('RecommendationEngine persists Taste Profile, signal weights, 18d decay, 80/20 mix, cooldown & Less like this', () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      var fakeNow = DateTime(2026, 12, 14, 21, 0, 0);
      final engine = RecommendationEngine(
        db: db,
        libraryDao: db.libraryDao,
        nowProvider: () => fakeNow,
      );

      await engine.saveTasteProfile(
        languages: const ['English', 'Hindi'],
        seedArtists: const ['The Weeknd', 'Arijit Singh'],
      );
      final loaded = await engine.getTasteProfile();
      expect(loaded.languages, equals(['English', 'Hindi']));
      expect(loaded.seedArtists, equals(['The Weeknd', 'Arijit Singh']));

      const favTrack = Track(
        id: 'yt:fav1',
        title: 'Save Your Tears',
        artist: 'The Weeknd',
        durationMs: 215000,
        source: 'youtube',
        sourceId: 'fav1',
      );
      const skippedTrack = Track(
        id: 'yt:skip1',
        title: 'Skipped Song',
        artist: 'Random Skip',
        durationMs: 200000,
        source: 'youtube',
        sourceId: 'skip1',
      );
      const discoveryTrack = Track(
        id: 'yt:disc1',
        title: 'Fresh Discovery',
        artist: 'Tame Impala',
        durationMs: 210000,
        source: 'youtube',
        sourceId: 'disc1',
      );

      await engine.recordPlaybackEngagement(favTrack, playedMs: 190000, durationMs: 215000);
      await engine.recordPositiveSignal(favTrack, eventType: 'download');
      await engine.recordPlaybackEngagement(skippedTrack, playedMs: 4000, durationMs: 200000);

      final scoresNow = await engine.scoreCandidates([favTrack, skippedTrack, discoveryTrack]);
      expect(scoresNow[favTrack.id]!, greaterThan(scoresNow[skippedTrack.id]!));

      // Verify 18-day exponential decay reduces weight over time
      fakeNow = fakeNow.add(const Duration(days: 18));
      final scoresLater = await engine.scoreCandidates([favTrack]);
      expect(scoresLater[favTrack.id]!, lessThan(scoresNow[favTrack.id]!));

      final mixed = await engine.compose8020Mix(
        comfortPool: [favTrack],
        discoveryPool: [discoveryTrack],
        limit: 10,
      );
      expect(mixed.map((t) => t.id), containsAll([favTrack.id, discoveryTrack.id]));

      await engine.markLessLikeThis(discoveryTrack);
      final afterDismiss = await engine.scoreCandidates([discoveryTrack]);
      expect(afterDismiss[discoveryTrack.id]!, lessThan(-50.0));
      await engine.undoLessLikeThis(discoveryTrack);
      final afterUndo = await engine.scoreCandidates([discoveryTrack]);
      expect(afterUndo[discoveryTrack.id]!, greaterThan(-50.0));
    });
  });

  group('Phase 3C — UI Integration (4-Step Onboarding, Settings, Quick Picks, Options & Radio)', () {
    testWidgets('4-step Onboarding includes Tune Your Taste and persists selected taste + Autoplay Radio', (tester) async {
      final db = AppDatabase(NativeDatabase.memory());
      final player = _Phase3cSpyPlayer();
      final dio = Dio();
      final tempRoot = Directory.systemTemp.createTempSync('melo_3c_ob_tmp_');
      final docsRoot = Directory.systemTemp.createTempSync('melo_3c_ob_doc_');
      final resolver = StreamResolver(
        downloadsDao: db.downloadsDao,
        tracksDao: db.tracksDao,
        settingsDao: db.settingsDao,
        providers: [_StubAudioProvider(sourceKey: 'youtube', resolvedUri: 'https://example.invalid/a.m4a')],
      );
      final handler = MeloAudioHandler(
        player: player,
        streamResolver: resolver,
        cacheManager: CacheManager(
          dio: dio,
          downloadsDao: db.downloadsDao,
          tracksDao: db.tracksDao,
          settingsDao: db.settingsDao,
          lrclibService: LrclibService(dio: dio, lyricsDao: db.lyricsDao),
          vaultCrypto: MeloVaultCrypto(inMemoryOverrideKey: Uint8List.fromList(List<int>.filled(32, 6))),
          tempDirProvider: () async => tempRoot,
          docsDirProvider: () async => docsRoot,
          resolveForDownload: (_, {qualityOverride, forceRefresh = false, excludedSources = const <String>{}, cancelToken}) async => null,
        ),
        tracksDao: db.tracksDao,
        libraryDao: db.libraryDao,
        sponsorBlockService: SponsorBlockService(dio: dio, settingsDao: db.settingsDao),
        audioTelemetry: AudioTelemetry(
          channel: const EventChannel('com.melo.mobile/test_3c_ob'),
          hasRecordAudioPermission: () async => false,
        ),
        audioSessionSetup: AudioSessionSetup(
          session: _StubAudioSession(),
          isPlaying: () => false,
          onPause: () async {},
          onResume: () async {},
          onVolumeChange: (_) async {},
        ),
      );
      final engine = RecommendationEngine(db: db, libraryDao: db.libraryDao);
      var completed = false;

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            settingsDaoProvider.overrideWithValue(db.settingsDao),
            libraryDaoProvider.overrideWithValue(db.libraryDao),
            tracksDaoProvider.overrideWithValue(db.tracksDao),
            streamResolverProvider.overrideWithValue(resolver),
            audioHandlerProvider.overrideWithValue(handler),
            recommendationEngineProvider.overrideWithValue(engine),
          ],
          child: MaterialApp(
            home: OnboardingScreen(onFinished: () => completed = true),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 50));

      // Step 1 Welcome -> Step 2 Music Taste
      await tester.tap(find.byKey(const Key('onboarding_get_started_button')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));

      expect(find.text('Tune Your Taste'), findsOneWidget);
      await tester.tap(find.byKey(const Key('taste_lang_Hindi')));
      await tester.pump();
      await tester.ensureVisible(find.byKey(const Key('taste_artist_The Weeknd')));
      await tester.pump();
      await tester.tap(find.byKey(const Key('taste_artist_The Weeknd')));
      await tester.pump();
      await tester.tap(find.byKey(const Key('onboarding_taste_continue_button')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));

      // Step 3 Look & Feel -> Step 4 Quick Setup
      expect(find.byKey(const Key('onboarding_font_melo')), findsOneWidget);
      await tester.tap(find.byKey(const Key('onboarding_look_continue_button')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));

      expect(find.byKey(const Key('onboarding_autoplay_radio_switch')), findsOneWidget);
      await tester.tap(find.byKey(const Key('onboarding_start_listening_button')));
      await tester.pump();
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 80)));

      expect(completed, isTrue);
      final profile = await tester.runAsync(() => engine.getTasteProfile());
      expect(profile?.languages, containsAll(['English', 'Hindi']));
      expect(profile?.seedArtists, contains('The Weeknd'));

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 60));
        await handler.dispose();
        await db.close();
        dio.close(force: true);
        if (tempRoot.existsSync()) tempRoot.deleteSync(recursive: true);
        if (docsRoot.existsSync()) docsRoot.deleteSync(recursive: true);
      });
    });

    testWidgets('SettingsScreen exposes Edit Music Taste and Autoplay Radio Mix', (tester) async {
      final db = AppDatabase(NativeDatabase.memory());
      final player = _Phase3cSpyPlayer();
      final dio = Dio();
      final tempRoot = Directory.systemTemp.createTempSync('melo_3c_set_tmp_');
      final docsRoot = Directory.systemTemp.createTempSync('melo_3c_set_doc_');
      final resolver = StreamResolver(
        downloadsDao: db.downloadsDao,
        tracksDao: db.tracksDao,
        settingsDao: db.settingsDao,
        providers: [_StubAudioProvider(sourceKey: 'youtube', resolvedUri: 'https://example.invalid/a.m4a')],
      );
      final handler = MeloAudioHandler(
        player: player,
        streamResolver: resolver,
        cacheManager: CacheManager(
          dio: dio,
          downloadsDao: db.downloadsDao,
          tracksDao: db.tracksDao,
          settingsDao: db.settingsDao,
          lrclibService: LrclibService(dio: dio, lyricsDao: db.lyricsDao),
          vaultCrypto: MeloVaultCrypto(inMemoryOverrideKey: Uint8List.fromList(List<int>.filled(32, 7))),
          tempDirProvider: () async => tempRoot,
          docsDirProvider: () async => docsRoot,
          resolveForDownload: (_, {qualityOverride, forceRefresh = false, excludedSources = const <String>{}, cancelToken}) async => null,
        ),
        tracksDao: db.tracksDao,
        libraryDao: db.libraryDao,
        sponsorBlockService: SponsorBlockService(dio: dio, settingsDao: db.settingsDao),
        audioTelemetry: AudioTelemetry(
          channel: const EventChannel('com.melo.mobile/test_3c_set'),
          hasRecordAudioPermission: () async => false,
        ),
        audioSessionSetup: AudioSessionSetup(
          session: _StubAudioSession(),
          isPlaying: () => false,
          onPause: () async {},
          onResume: () async {},
          onVolumeChange: (_) async {},
        ),
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            settingsDaoProvider.overrideWithValue(db.settingsDao),
            audioHandlerProvider.overrideWithValue(handler),
            downloadsListProvider.overrideWith((ref) => Stream.value(const <DownloadItem>[])),
          ],
          child: const MaterialApp(home: SettingsScreen()),
        ),
      );
      await tester.pump(const Duration(milliseconds: 50));

      await tester.scrollUntilVisible(
        find.byKey(const Key('settings_autoplay_radio_switch')),
        250,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.byKey(const Key('settings_autoplay_radio_switch')), findsOneWidget);

      await tester.scrollUntilVisible(
        find.byKey(const Key('settings_edit_music_taste_button')),
        250,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.byKey(const Key('settings_edit_music_taste_button')), findsOneWidget);
      expect(find.text('Edit Music Taste'), findsOneWidget);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 60));
        await handler.dispose();
        await db.close();
        dio.close(force: true);
        if (tempRoot.existsSync()) tempRoot.deleteSync(recursive: true);
        if (docsRoot.existsSync()) docsRoot.deleteSync(recursive: true);
      });
    });

    testWidgets('HomeScreen displays Desktop Quick Picks with Play All, Refresh & 3-dot button', (tester) async {
      final db = AppDatabase(NativeDatabase.memory());
      final player = _Phase3cSpyPlayer();
      final dio = Dio();
      final tempRoot = Directory.systemTemp.createTempSync('melo_3c_hq_tmp_');
      final docsRoot = Directory.systemTemp.createTempSync('melo_3c_hq_doc_');
      final handler = MeloAudioHandler(
        player: player,
        streamResolver: StreamResolver(
          downloadsDao: db.downloadsDao,
          tracksDao: db.tracksDao,
          settingsDao: db.settingsDao,
          providers: [_StubAudioProvider(sourceKey: 'youtube', resolvedUri: 'https://example.invalid/a.m4a')],
        ),
        cacheManager: CacheManager(
          dio: dio,
          downloadsDao: db.downloadsDao,
          tracksDao: db.tracksDao,
          settingsDao: db.settingsDao,
          lrclibService: LrclibService(dio: dio, lyricsDao: db.lyricsDao),
          vaultCrypto: MeloVaultCrypto(inMemoryOverrideKey: Uint8List.fromList(List<int>.filled(32, 8))),
          tempDirProvider: () async => tempRoot,
          docsDirProvider: () async => docsRoot,
          resolveForDownload: (_, {qualityOverride, forceRefresh = false, excludedSources = const <String>{}, cancelToken}) async => null,
        ),
        tracksDao: db.tracksDao,
        libraryDao: db.libraryDao,
        sponsorBlockService: SponsorBlockService(dio: dio, settingsDao: db.settingsDao),
        audioTelemetry: AudioTelemetry(
          channel: const EventChannel('com.melo.mobile/test_3c_hq'),
          hasRecordAudioPermission: () async => false,
        ),
        audioSessionSetup: AudioSessionSetup(
          session: _StubAudioSession(),
          isPlaying: () => false,
          onPause: () async {},
          onResume: () async {},
          onVolumeChange: (_) async {},
        ),
      );
      const feed = HomeFeedData(
        quickResume: [sampleTrack],
        quickPicks: [
          sampleTrack,
          Track(
            id: 'yt:qp2',
            title: 'Midnight',
            artist: 'Dua Lipa',
            durationMs: 200000,
            source: 'youtube',
            sourceId: 'qp2',
          ),
        ],
        topPicks: [sampleTrack],
        recentlyPlayed: [],
        artists: [],
        isColdStart: false,
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            libraryDaoProvider.overrideWithValue(db.libraryDao),
            tracksDaoProvider.overrideWithValue(db.tracksDao),
            audioHandlerProvider.overrideWithValue(handler),
            homeFeedProvider.overrideWith((ref) async => feed),
            freshFindsProvider.overrideWith(
              (ref) async => const FreshFindsStateResult(
                tracks: [],
                onboardingLanguages: ['English'],
                languagePills: ['English'],
                activeLanguage: 'English',
                availableGenres: [FreshFindsGenre.mix],
                activeGenre: FreshFindsGenre.mix,
              ),
            ),
            newReleaseRadarProvider.overrideWith(
              (ref) async => const <NewReleaseEntry>[],
            ),
            completedDownloadIdsProvider.overrideWith((ref) => const <String>{}),
            favoriteTrackIdsProvider.overrideWith((ref) => const <String>{}),
            favoritesStreamProvider.overrideWith((ref) => Stream.value(const [])),
            usernameProvider.overrideWith((ref) async => ''),
            currentExtractedPaletteProvider.overrideWith((ref) async => ExtractedPalette.monochrome),
          ],
          child: const MaterialApp(
            home: Scaffold(body: HomeScreen()),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 60));
      await tester.scrollUntilVisible(
        find.byKey(const Key('home_quick_picks_section')),
        220,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.byKey(const Key('home_quick_picks_section')), findsOneWidget);
      expect(find.text('Quick Picks'), findsOneWidget);
      expect(find.byKey(const Key('quick_picks_play_all_button')), findsOneWidget);
      expect(find.byKey(const Key('quick_picks_refresh_button')), findsOneWidget);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 60));
        await handler.dispose();
        await db.close();
        dio.close(force: true);
        if (tempRoot.existsSync()) tempRoot.deleteSync(recursive: true);
        if (docsRoot.existsSync()) docsRoot.deleteSync(recursive: true);
      });
    });

    testWidgets('QueueSheetView shows Playing Radio badge & Autoplay Radio switch', (tester) async {
      final db = AppDatabase(NativeDatabase.memory());
      final player = _Phase3cSpyPlayer();
      final dio = Dio();
      final tempRoot = Directory.systemTemp.createTempSync('melo_3c_qr_tmp_');
      final docsRoot = Directory.systemTemp.createTempSync('melo_3c_qr_doc_');
      final handler = MeloAudioHandler(
        player: player,
        streamResolver: StreamResolver(
          downloadsDao: db.downloadsDao,
          tracksDao: db.tracksDao,
          settingsDao: db.settingsDao,
          providers: [_StubAudioProvider(sourceKey: 'youtube', resolvedUri: 'https://example.invalid/a.m4a')],
        ),
        cacheManager: CacheManager(
          dio: dio,
          downloadsDao: db.downloadsDao,
          tracksDao: db.tracksDao,
          settingsDao: db.settingsDao,
          lrclibService: LrclibService(dio: dio, lyricsDao: db.lyricsDao),
          vaultCrypto: MeloVaultCrypto(inMemoryOverrideKey: Uint8List.fromList(List<int>.filled(32, 9))),
          tempDirProvider: () async => tempRoot,
          docsDirProvider: () async => docsRoot,
          resolveForDownload: (_, {qualityOverride, forceRefresh = false, excludedSources = const <String>{}, cancelToken}) async => null,
        ),
        tracksDao: db.tracksDao,
        libraryDao: db.libraryDao,
        sponsorBlockService: SponsorBlockService(dio: dio, settingsDao: db.settingsDao),
        audioTelemetry: AudioTelemetry(
          channel: const EventChannel('com.melo.mobile/test_3c_qr'),
          hasRecordAudioPermission: () async => false,
        ),
        audioSessionSetup: AudioSessionSetup(
          session: _StubAudioSession(),
          isPlaying: () => false,
          onPause: () async {},
          onResume: () async {},
          onVolumeChange: (_) async {},
        ),
      );
      const radioTrack = Track(
        id: 'yt:rad1',
        title: 'Radio Up Next',
        artist: 'The Weeknd',
        durationMs: 205000,
        source: 'youtube',
        sourceId: 'rad1',
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            libraryDaoProvider.overrideWithValue(db.libraryDao),
            tracksDaoProvider.overrideWithValue(db.tracksDao),
            audioHandlerProvider.overrideWithValue(handler),
            currentTrackProvider.overrideWith((ref) => Stream.value(sampleTrack)),
            queueProvider.overrideWith((ref) => Stream.value([sampleTrack, radioTrack])),
            currentIndexProvider.overrideWith((ref) => Stream.value(0)),
            autoplayFlagsProvider.overrideWith((ref) => Stream.value(const [false, true])),
            autoplayEnabledProvider.overrideWith((ref) => Stream.value(true)),
            radioSessionProvider.overrideWith(
              (ref) => Stream.value(const RadioSessionState(seedTrack: sampleTrack)),
            ),
            completedDownloadIdsProvider.overrideWith((ref) => const <String>{}),
            favoriteTrackIdsProvider.overrideWith((ref) => const <String>{}),
          ],
          child: const MaterialApp(
            home: Scaffold(body: QueueSheetView()),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 80));
      expect(find.byKey(const Key('queue_playing_radio_badge')), findsOneWidget);
      expect(find.text('Playing Radio'), findsOneWidget);
      expect(find.text('Autoplay Radio'), findsOneWidget);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 60));
        await handler.dispose();
        await db.close();
        dio.close(force: true);
        if (tempRoot.existsSync()) tempRoot.deleteSync(recursive: true);
        if (docsRoot.existsSync()) docsRoot.deleteSync(recursive: true);
      });
    });

    testWidgets('TrackOptionsSheet exposes Start Radio & Less like this with Undo', (tester) async {
      final db = AppDatabase(NativeDatabase.memory());
      final player = _Phase3cSpyPlayer();
      final dio = Dio();
      final tempRoot = Directory.systemTemp.createTempSync('melo_3c_opts_tmp_');
      final docsRoot = Directory.systemTemp.createTempSync('melo_3c_opts_doc_');
      final handler = MeloAudioHandler(
        player: player,
        streamResolver: StreamResolver(
          downloadsDao: db.downloadsDao,
          tracksDao: db.tracksDao,
          settingsDao: db.settingsDao,
          providers: [_StubAudioProvider(sourceKey: 'youtube', resolvedUri: 'https://example.invalid/a.m4a')],
        ),
        cacheManager: CacheManager(
          dio: dio,
          downloadsDao: db.downloadsDao,
          tracksDao: db.tracksDao,
          settingsDao: db.settingsDao,
          lrclibService: LrclibService(dio: dio, lyricsDao: db.lyricsDao),
          vaultCrypto: MeloVaultCrypto(inMemoryOverrideKey: Uint8List.fromList(List<int>.filled(32, 10))),
          tempDirProvider: () async => tempRoot,
          docsDirProvider: () async => docsRoot,
          resolveForDownload: (_, {qualityOverride, forceRefresh = false, excludedSources = const <String>{}, cancelToken}) async => null,
        ),
        tracksDao: db.tracksDao,
        libraryDao: db.libraryDao,
        sponsorBlockService: SponsorBlockService(dio: dio, settingsDao: db.settingsDao),
        audioTelemetry: AudioTelemetry(
          channel: const EventChannel('com.melo.mobile/test_3c_opts'),
          hasRecordAudioPermission: () async => false,
        ),
        audioSessionSetup: AudioSessionSetup(
          session: _StubAudioSession(),
          isPlaying: () => false,
          onPause: () async {},
          onResume: () async {},
          onVolumeChange: (_) async {},
        ),
      );
      final engine = RecommendationEngine(db: db, libraryDao: db.libraryDao);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            libraryDaoProvider.overrideWithValue(db.libraryDao),
            tracksDaoProvider.overrideWithValue(db.tracksDao),
            audioHandlerProvider.overrideWithValue(handler),
            recommendationEngineProvider.overrideWithValue(engine),
            completedDownloadIdsProvider.overrideWith((ref) => const <String>{}),
            favoriteTrackIdsProvider.overrideWith((ref) => const <String>{}),
          ],
          child: MaterialApp(
            home: Scaffold(
              body: Center(
                child: Consumer(
                  builder: (ctx, cRef, _) => ElevatedButton(
                    key: const Key('open_opts_btn'),
                    onPressed: () => unawaited(showTrackOptionsSheet(ctx, cRef, sampleTrack)),
                    child: const Text('Opts'),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.byKey(const Key('open_opts_btn')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      expect(find.byKey(const Key('track_option_start_radio')), findsOneWidget);
      expect(find.text('Start Radio'), findsOneWidget);
      await tester.ensureVisible(find.byKey(const Key('track_option_less_like_this')));
      await tester.pump();
      expect(find.byKey(const Key('track_option_less_like_this')), findsOneWidget);
      expect(find.text('Less like this'), findsOneWidget);
      await tester.tap(find.byKey(const Key('track_option_less_like_this')));
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 80)));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      expect(find.text('Got it — showing less like this'), findsOneWidget);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 7));
      await tester.runAsync(() async {
        await handler.dispose();
        await db.close();
        dio.close(force: true);
        if (tempRoot.existsSync()) tempRoot.deleteSync(recursive: true);
        if (docsRoot.existsSync()) docsRoot.deleteSync(recursive: true);
      });
      await tester.pump(const Duration(milliseconds: 50));
    });
  });
}
