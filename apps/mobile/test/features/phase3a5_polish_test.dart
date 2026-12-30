import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:audio_service/audio_service.dart';
import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mobile/audio/audio_providers.dart';
import 'package:mobile/audio/cache_manager.dart';
import 'package:mobile/audio/melo_audio_handler.dart';
import 'package:mobile/core/color/palette_extractor.dart';
import 'package:mobile/core/constants/app_constants.dart';
import 'package:mobile/core/utils/formatters.dart';
import 'package:mobile/data/db/app_database.dart';
import 'package:mobile/data/db/daos/library_dao.dart';
import 'package:mobile/data/lyrics/lrclib_service.dart';
import 'package:mobile/data/models/audio_telemetry_frame.dart';
import 'package:mobile/data/models/download_item.dart';
import 'package:mobile/data/models/download_source_option.dart';
import 'package:mobile/data/models/lyric_models.dart';
import 'package:mobile/data/models/track.dart';
import 'package:mobile/data/providers/lossless_addon_provider.dart';
import 'package:mobile/data/providers/stream_resolver.dart';
import 'package:mobile/data/services/artist_album_service.dart';
import 'package:mobile/data/services/fresh_finds_service.dart';
import 'package:mobile/data/services/new_release_radar_service.dart';
import 'package:mobile/data/services/recommendation_service.dart';
import 'package:mobile/data/vault/melo_vault_crypto.dart';
import 'package:mobile/features/lyrics/lyric_style_id.dart';
import 'package:mobile/features/lyrics/lyric_viewport.dart';
import 'package:mobile/features/lyrics/styles/branches_style.dart';
import 'package:mobile/features/lyrics/styles/hyperspace_style.dart';
import 'package:mobile/features/lyrics/styles/lyric_styles_registry.dart';
import 'package:mobile/features/settings/app_font_controller.dart';
import 'package:mobile/features/settings/settings_screen.dart';
import 'package:mobile/features/visualizer/living_cover/living_cover_view.dart';
import 'package:mobile/screens/artist_screen.dart';
import 'package:mobile/screens/home_screen.dart';
import 'package:mobile/screens/library_screen.dart';
import 'package:mobile/theme/oled_theme.dart';
import 'package:mobile/widgets/glass_nav_bar.dart';
import 'package:mobile/widgets/mini_player.dart';
import 'package:mobile/widgets/track_options_sheet.dart';
import 'package:path/path.dart' as p;

class _FakePhase3a5AudioHandler extends BaseAudioHandler
    implements MeloAudioHandler {
  @override
  Future<void> play() async {}

  @override
  Future<void> pause() async {}

  @override
  Future<void> skipToNext() async {}

  @override
  Future<void> skipToPrevious() async {}

  @override
  Future<void> seek(Duration position) async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakePhase3a5ArtistService extends ArtistAlbumService {
  _FakePhase3a5ArtistService({required super.streamResolver})
    : super(dio: Dio());

  @override
  Future<ArtistBrowseData> fetchArtist({
    required String artistIdOrName,
    String? displayNameHint,
    String? artworkHint,
    CancelToken? cancelToken,
  }) async {
    return ArtistBrowseData(
      id: 'artist_p3a5',
      name: 'The Weeknd',
      subtitle: 'Artist',
      topSongs: [
        for (var i = 1; i <= 15; i++)
          Track(
            id: 'yt:p3a5_$i',
            title: 'Song Track $i',
            artist: 'The Weeknd',
            durationMs: i.isOdd ? 0 : 215000,
            source: 'youtube',
            sourceId: 'p3a5_$i',
          ),
      ],
      albums: const [],
    );
  }
}

class _FakeProbeStreamResolver extends StreamResolver {
  _FakeProbeStreamResolver({
    required super.downloadsDao,
    required super.tracksDao,
    required super.settingsDao,
    required this.optionStreamFactory,
  }) : super(providers: const []);

  final Stream<DownloadSourceOption> Function(Track track) optionStreamFactory;

  @override
  Stream<DownloadSourceOption> probeDownloadSources(
    Track track, {
    CancelToken? cancelToken,
  }) =>
      optionStreamFactory(track);
}

Future<ui.Image> _buildTestCoverImage() {
  final pixels = Uint8List(4 * 4 * 4);
  for (var i = 0; i < pixels.length; i += 4) {
    pixels[i] = 225;
    pixels[i + 1] = 29;
    pixels[i + 2] = 72;
    pixels[i + 3] = 255;
  }
  final completer = Completer<ui.Image>();
  ui.decodeImageFromPixels(
    pixels,
    4,
    4,
    ui.PixelFormat.rgba8888,
    completer.complete,
  );
  return completer.future;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Phase 3A-5 — AURØ Removal, Zero Shaders & Zero BackdropFilter', () {
    test('repository artifacts verify zero AURØ, zero Ink-in-Water, zero shaders, pure MainActivity', () {
      expect(Directory('lib/features/auro').existsSync(), isFalse);
      expect(Directory('shaders').existsSync(), isFalse);
      expect(
        File('lib/features/lyrics/styles/ink_in_water_style.dart').existsSync(),
        isFalse,
      );

      final pubspecText = File('pubspec.yaml').readAsStringSync();
      expect(pubspecText, isNot(contains('shaders:')));
      expect(pubspecText, isNot(contains('.frag')));
      expect(pubspecText, contains('Satoshi'));
      expect(pubspecText, contains('MeloMono'));

      final mainKt = File(
        'android/app/src/main/kotlin/com/melo/mobile/MainActivity.kt',
      ).readAsStringSync();
      expect(mainKt, contains('AudioServiceActivity'));
      expect(mainKt, isNot(contains('Visualizer')));
      expect(mainKt, isNot(contains('audiofx')));

      expect(LyricStyleId.values, hasLength(13));
      expect(kAllLyricStyleDescriptors, hasLength(13));
      expect(
        kAllLyricStyleDescriptors.any((d) => d.name == 'Ink in Water'),
        isFalse,
      );
      expect(
        LyricStyleId.sanitize('ink_water'),
        equals(LyricStyleId.nativeDesign),
      );
      expect(
        LyricStyleId.sanitize('inkInWater'),
        equals(LyricStyleId.nativeDesign),
      );
    });

    testWidgets('MiniPlayer & GlassNavBar render zero BackdropFilter and crisp 2px progress bar', (
      tester,
    ) async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final fakeHandler = _FakePhase3a5AudioHandler();
      const track = Track(
        id: 'yt:mini_1',
        title: 'After Hours',
        artist: 'The Weeknd',
        durationMs: 215000,
        source: 'youtube',
        sourceId: 'mini_1',
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            audioHandlerProvider.overrideWithValue(fakeHandler),
            currentTrackProvider.overrideWith(
              (ref) => Stream<Track?>.value(track),
            ),
            playbackStateProvider.overrideWith(
              (ref) => Stream<PlaybackState>.value(PlaybackState(playing: true)),
            ),
            positionStreamProvider.overrideWith(
              (ref) => Stream<Duration>.value(const Duration(seconds: 40)),
            ),
            durationStreamProvider.overrideWith(
              (ref) => Stream<Duration?>.value(const Duration(seconds: 215)),
            ),
            favoritesStreamProvider.overrideWith(
              (ref) => Stream<List<Track>>.value(const []),
            ),
            currentCoverAccentProvider.overrideWith(
              (ref) async => Colors.white,
            ),
            upgradedTrackArtworkProvider(track).overrideWith(
              (ref) async => null,
            ),
          ],
          child: MaterialApp(
            theme: OledTheme.themeFor(AppFontPreference.meloFont),
            home: Scaffold(
              body: const SizedBox.expand(),
              bottomNavigationBar: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const MiniPlayer(),
                  GlassNavBar(
                    currentIndex: 0,
                    onSelectBranch: (_) {},
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 280));

      expect(find.byType(BackdropFilter), findsNothing);
      expect(find.byKey(const Key('mini_player_progress_bar')), findsOneWidget);
      expect(find.text('After Hours'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    });
  });

  group('Phase 3A-5 — SettingsScreen, Font Toggle & Cogwheel Entry', () {
    testWidgets('SettingsScreen back button pops cleanly and AppFontPreference toggles live', (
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
        vaultCrypto: MeloVaultCrypto(
          inMemoryOverrideKey: Uint8List.fromList(List<int>.filled(32, 3)),
        ),
        tempDirProvider: () async => Directory.systemTemp,
        docsDirProvider: () async => Directory.systemTemp,
        resolveForDownload: (
          _, {
          qualityOverride,
          forceRefresh = false,
          excludedSources = const <String>{},
          cancelToken,
        }) async => null,
      );
      addTearDown(cache.dispose);
      addTearDown(db.close);

      expect(
        OledTheme.themeFor(AppFontPreference.meloFont).textTheme.bodyMedium?.fontFamily,
        equals('Satoshi'),
      );
      expect(
        OledTheme.themeFor(AppFontPreference.systemFont).textTheme.bodyMedium?.fontFamily,
        isNull,
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            cacheManagerProvider.overrideWithValue(cache),
            losslessAddonProvider.overrideWithValue(
              LosslessAddonProvider(dio: dio),
            ),
            downloadsListProvider.overrideWith(
              (ref) => Stream<List<DownloadItem>>.value(const []),
            ),
          ],
          child: Consumer(
            builder: (context, ref, _) {
              final fontPref = ref.watch(appFontControllerProvider);
              return MaterialApp(
                theme: OledTheme.themeFor(fontPref),
                home: Builder(
                  builder: (navCtx) => Scaffold(
                    body: ElevatedButton(
                      onPressed: () => unawaited(showSettingsScreen(navCtx)),
                      child: const Text('Open Settings'),
                    ),
                  ),
                ),
              );
            },
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 120));

      await tester.tap(find.text('Open Settings'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));

      expect(find.byKey(const Key('settings_screen')), findsOneWidget);
      expect(find.byKey(const Key('settings_back_button')), findsOneWidget);
      expect(find.byKey(const Key('settings_font_melo')), findsOneWidget);
      expect(find.byKey(const Key('settings_font_system')), findsOneWidget);

      await tester.tap(find.byKey(const Key('settings_font_system')));
      await tester.pump();
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump(const Duration(milliseconds: 250));

      final persisted = await tester.runAsync(
        () => db.settingsDao.getSetting(AppConstants.settingAppFont),
      );
      expect(persisted, equals('system'));

      for (final banned in const [
        'Vault',
        'SQLite',
        'Drift',
        'Shader',
        'Impeller',
        'Telemetry',
        'InnerTube',
      ]) {
        expect(find.textContaining(banned), findsNothing);
      }

      await tester.tap(find.byKey(const Key('settings_back_button')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pump();
      expect(find.byKey(const Key('settings_screen')), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 50));
    });

    testWidgets('Home and Library expose cogwheel Settings triggers', (
      tester,
    ) async {
      final db = AppDatabase(NativeDatabase.memory());
      final dio = Dio();
      final resolver = StreamResolver(
        downloadsDao: db.downloadsDao,
        tracksDao: db.tracksDao,
        settingsDao: db.settingsDao,
        providers: const [],
      );
      final cache = CacheManager(
        dio: dio,
        downloadsDao: db.downloadsDao,
        tracksDao: db.tracksDao,
        settingsDao: db.settingsDao,
        lrclibService: LrclibService(dio: dio, lyricsDao: db.lyricsDao),
        vaultCrypto: MeloVaultCrypto(
          inMemoryOverrideKey: Uint8List.fromList(List<int>.filled(32, 4)),
        ),
        tempDirProvider: () async => Directory.systemTemp,
        docsDirProvider: () async => Directory.systemTemp,
        resolveForDownload: (_, {qualityOverride, forceRefresh = false, excludedSources = const <String>{}, cancelToken}) async => null,
      );
      final recService = RecommendationService(
        libraryDao: db.libraryDao,
        streamResolver: resolver,
        discoveryFetcher: (_, _) async => const [],
      );
      addTearDown(cache.dispose);
      addTearDown(db.close);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            cacheManagerProvider.overrideWithValue(cache),
            streamResolverProvider.overrideWithValue(resolver),
            recommendationServiceProvider.overrideWithValue(recService),
            currentTrackProvider.overrideWith((ref) => Stream<Track?>.value(null)),
            playbackStateProvider.overrideWith((ref) => Stream<PlaybackState>.value(PlaybackState())),
            downloadsListProvider.overrideWith((ref) => Stream<List<DownloadItem>>.value(const [])),
            playlistsStreamProvider.overrideWith((ref) => Stream.value(const [])),
            favoritesStreamProvider.overrideWith((ref) => Stream.value(const [])),
            favoriteArtistKeysProvider.overrideWithValue(const <String>{}),
            hiddenFeedbackProvider.overrideWith(
              (ref) => Stream.value(const HiddenFeedbackSnapshot()),
            ),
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
            usernameProvider.overrideWith((ref) async => ''),
          ],
          child: const MaterialApp(
            home: Column(
              children: [
                Expanded(child: HomeScreen()),
                Expanded(child: LibraryScreen()),
              ],
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));

      expect(find.byKey(const Key('home_settings_button')), findsOneWidget);
      expect(find.byKey(const Key('library_settings_button')), findsOneWidget);
      expect(find.byIcon(Icons.settings_rounded), findsAtLeastNWidgets(2));
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 50));
    });
  });

  group('Phase 3A-5 — Artist 0:00 Fix, Living Cover & Lyric Styles', () {
    test('MeloFormatters.formatArtistSubtitle omits 0:00 cleanly', () {
      expect(MeloFormatters.formatArtistSubtitle('The Weeknd', 0), 'The Weeknd');
      expect(MeloFormatters.formatArtistSubtitle('The Weeknd', -5), 'The Weeknd');
      expect(
        MeloFormatters.formatArtistSubtitle('The Weeknd', 215000),
        'The Weeknd · 3:35',
      );
    });

    testWidgets('ArtistScreen hides 0:00 durations and renders 15 Top Songs across 3 carousel pages', (
      tester,
    ) async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final resolver = StreamResolver(
        downloadsDao: db.downloadsDao,
        tracksDao: db.tracksDao,
        settingsDao: db.settingsDao,
        providers: const [],
      );
      final fakeHandler = _FakePhase3a5AudioHandler();
      final fakeArtistService = _FakePhase3a5ArtistService(streamResolver: resolver);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            streamResolverProvider.overrideWithValue(resolver),
            artistAlbumServiceProvider.overrideWithValue(fakeArtistService),
            audioHandlerProvider.overrideWithValue(fakeHandler),
            currentTrackProvider.overrideWith((ref) => Stream<Track?>.value(null)),
            playbackStateProvider.overrideWith((ref) => Stream<PlaybackState>.value(PlaybackState())),
            downloadsListProvider.overrideWith((ref) => Stream<List<DownloadItem>>.value(const [])),
            favoriteArtistsStreamProvider.overrideWith((ref) => Stream.value(const [])),
          ],
          child: const MaterialApp(
            home: ArtistScreen(
              artistId: 'artist_p3a5',
              artistName: 'The Weeknd',
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));

      expect(find.textContaining('0:00'), findsNothing);
      expect(find.text('The Weeknd · 3:35'), findsWidgets);
      expect(find.byKey(const Key('artist_top_songs_pager')), findsOneWidget);
      expect(find.byKey(const Key('artist_top_songs_dots')), findsOneWidget);

      await tester.drag(
        find.byKey(const Key('artist_top_songs_pager')),
        const Offset(-380, 0),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.text('Song Track 6'), findsOneWidget);

      await tester.drag(
        find.byKey(const Key('artist_top_songs_pager')),
        const Offset(-380, 0),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.text('Song Track 15'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 50));
    });

    testWidgets('LivingCoverView, Branches & HYPERSPACE render cleanly with zero ShaderMask', (
      tester,
    ) async {
      final img = await tester.runAsync(_buildTestCoverImage);
      addTearDown(() => img?.dispose());

      const palette = ExtractedPalette(
        accent: Color(0xFFE11D48),
        secondary: Color(0xFF2563EB),
        c1ToC5: [
          Color(0xFF7F1D1D),
          Color(0xFF991B1B),
          Color(0xFF1E3A8A),
          Color(0xFF312E81),
          Color(0xFF4C1D95),
        ],
        isMonochrome: false,
      );
      const telemetryFrame = AudioTelemetryFrame(
        rawBass: 0.65,
        rawEnergy: 0.7,
        smoothBass: 0.6,
        smoothEnergy: 0.65,
        beat: 0.7,
        isPlaying: true,
        timestampMs: 1000,
      );

      // Living Cover Portrait & Landscape
      for (final size in const [Size(390, 844), Size(844, 390)]) {
        await tester.pumpWidget(
          ProviderScope(
            child: MaterialApp(
              home: Scaffold(
                backgroundColor: Colors.black,
                body: SizedBox(
                  width: size.width,
                  height: size.height,
                  child: LivingCoverView(
                    artworkImageOverride: img,
                    paletteOverride: palette,
                    telemetryOverride: telemetryFrame,
                    isPlayingOverride: true,
                    blurOnDecode: false,
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pump(const Duration(milliseconds: 50));
        expect(find.byType(ShaderMask), findsNothing);
        expect(find.byType(LivingCoverView), findsOneWidget);
      }

      const frame = LyricFrameState(
        lines: [
          LyricLine(
            startMs: 1000,
            endMs: 5000,
            text: 'Blinding lights at midnight',
            words: [
              LyricWord(text: 'Blinding', startMs: 1000, endMs: 1900),
              LyricWord(text: 'lights', startMs: 1900, endMs: 2800),
              LyricWord(text: 'at', startMs: 2800, endMs: 3600),
              LyricWord(text: 'midnight', startMs: 3600, endMs: 5000),
            ],
          ),
        ],
        activeLineIndex: 0,
        lineProgress: 0.5,
        activeWordIndex: 1,
        wordProgress: 0.5,
        smoothBass: 0.6,
        smoothEnergy: 0.7,
        smoothHighs: 0.5,
        beat: 0.7,
        accentColor: Color(0xFF60A5FA),
        secondaryColor: Color(0xFFA78BFA),
        trackTitle: 'Blinding Lights',
        artistName: 'The Weeknd',
        isInstrumental: false,
        isInterlude: false,
        positionMs: 2200,
        isPlaying: true,
        elapsedSeconds: 1.5,
      );

      for (final widget in const [
        BranchesLyricStyle(frame: frame),
        HyperspaceLyricStyle(frame: frame),
      ]) {
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              backgroundColor: Colors.black,
              body: SizedBox(width: 400, height: 640, child: widget),
            ),
          ),
        );
        await tester.pump(const Duration(milliseconds: 60));
        expect(tester.takeException(), isNull);
      }
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    });

    testWidgets('TrackOptionsSheet triggers Download cleanly without WidgetRef disposal error', (
      tester,
    ) async {
      final db = AppDatabase(NativeDatabase.memory());
      late Directory tempRoot;
      late Directory docsRoot;
      late File sourceAudio;
      await tester.runAsync(() async {
        tempRoot = await Directory.systemTemp.createTemp('melo_3a5_dl_tmp_');
        docsRoot = await Directory.systemTemp.createTemp('melo_3a5_dl_doc_');
        sourceAudio = File(p.join(tempRoot.path, 'sample.m4a'));
        await sourceAudio.writeAsBytes(List<int>.filled(4096, 7));
      });

      final dio = Dio();
      final fakeResolver = _FakeProbeStreamResolver(
        downloadsDao: db.downloadsDao,
        tracksDao: db.tracksDao,
        settingsDao: db.settingsDao,
        optionStreamFactory: (t) => Stream<DownloadSourceOption>.value(
          DownloadSourceOption(
            sourceId: 'youtube',
            displayName: 'YouTube',
            qualityLabel: 'AAC · ~128 kbps',
            sizeBytes: 4096,
            sortPriority: 100,
            stream: ResolvedStream(
              uri: sourceAudio.path,
              isLocal: true,
              format: 'm4a',
              bitrateKbps: 128,
              source: 'youtube',
              expiresAt: DateTime.now().add(const Duration(hours: 1)),
            ),
          ),
        ),
      );
      final cache = CacheManager(
        dio: dio,
        downloadsDao: db.downloadsDao,
        tracksDao: db.tracksDao,
        settingsDao: db.settingsDao,
        lrclibService: LrclibService(dio: dio, lyricsDao: db.lyricsDao),
        vaultCrypto: MeloVaultCrypto(
          inMemoryOverrideKey: Uint8List.fromList(List<int>.filled(32, 6)),
        ),
        tempDirProvider: () async => tempRoot,
        docsDirProvider: () async => docsRoot,
        resolveForDownload: (
          t, {
          qualityOverride,
          forceRefresh = false,
          excludedSources = const <String>{},
          cancelToken,
        }) async {
          return ResolvedStream(
            uri: sourceAudio.path,
            isLocal: true,
            format: 'm4a',
            bitrateKbps: 128,
            source: 'youtube',
            expiresAt: DateTime.now().add(const Duration(hours: 1)),
          );
        },
      );
      addTearDown(cache.dispose);
      addTearDown(db.close);
      addTearDown(() {
        if (tempRoot.existsSync()) tempRoot.deleteSync(recursive: true);
        if (docsRoot.existsSync()) docsRoot.deleteSync(recursive: true);
      });

      const track = Track(
        id: 'yt:dl_test_1',
        title: 'Starboy',
        artist: 'The Weeknd',
        durationMs: 230000,
        source: 'youtube',
        sourceId: 'dl_test_1',
      );
      await db.tracksDao.upsertTrack(track);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            streamResolverProvider.overrideWithValue(fakeResolver),
            cacheManagerProvider.overrideWithValue(cache),
            downloadsListProvider.overrideWith(
              (ref) => db.downloadsDao.watchAllDownloads(),
            ),
            favoritesStreamProvider.overrideWith(
              (ref) => Stream.value(const <Track>[]),
            ),
          ],
          child: MaterialApp(
            home: Scaffold(
              body: Consumer(
                builder: (context, ref, _) => ElevatedButton(
                  onPressed: () => unawaited(
                    showTrackOptionsSheet(context, ref, track),
                  ),
                  child: const Text('More Options'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 120));

      await tester.tap(find.text('More Options'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));

      expect(find.byKey(const Key('track_option_download')), findsOneWidget);
      await tester.ensureVisible(find.byKey(const Key('track_option_download')));
      await tester.pump();
      await tester.tap(find.byKey(const Key('track_option_download')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));

      // Verify no "ref after widget was disposed" crash and source sheet opens
      expect(tester.takeException(), isNull);
      expect(find.text('Choose download source'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 50));
    });
  });
}
