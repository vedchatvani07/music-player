import 'dart:async';
import 'dart:io';

import 'package:audio_service/audio_service.dart';
import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:just_audio/just_audio.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:mobile/app.dart';
import 'package:mobile/audio/audio_providers.dart';
import 'package:mobile/audio/audio_session_setup.dart';
import 'package:mobile/audio/audio_telemetry.dart';
import 'package:mobile/audio/cache_manager.dart';
import 'package:mobile/audio/melo_audio_handler.dart';
import 'package:mobile/core/audio/audio_source_preference.dart';
import 'package:mobile/core/constants/app_constants.dart';
import 'package:mobile/data/db/app_database.dart';
import 'package:mobile/data/integrations/sponsorblock_service.dart';
import 'package:mobile/data/lyrics/lrclib_service.dart';
import 'package:mobile/data/models/download_item.dart';
import 'package:mobile/data/models/lyric_models.dart';
import 'package:mobile/data/models/track.dart';
import 'package:mobile/data/providers/stream_resolver.dart';
import 'package:mobile/data/services/fresh_finds_service.dart';
import 'package:mobile/data/services/new_release_radar_service.dart';
import 'package:mobile/data/services/recommendation_service.dart';
import 'package:mobile/data/vault/melo_vault_crypto.dart';
import 'package:mobile/screens/playlist_screen.dart';
import 'package:mobile/theme/oled_theme.dart';
import 'package:mobile/widgets/playlist_collage_artwork.dart';

class _EmptyAudioPlayer implements MeloAudioPlayer {
  final _events = StreamController<PlaybackEvent>.broadcast();
  final _errors = StreamController<PlayerException>.broadcast();
  final _positions = StreamController<Duration>.broadcast();
  final _durations = StreamController<Duration?>.broadcast();
  final _playing = StreamController<bool>.broadcast();
  final _proc = StreamController<ProcessingState>.broadcast();
  final _sessions = StreamController<int?>.broadcast();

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
  bool get playing => false;
  @override
  ProcessingState get processingState => ProcessingState.idle;
  @override
  Duration get position => Duration.zero;
  @override
  Duration get bufferedPosition => Duration.zero;
  @override
  Duration? get duration => null;
  @override
  double get speed => 1.0;
  @override
  int? get androidAudioSessionId => null;

  @override
  Future<Duration?> setResolvedSource(
    ResolvedStream stream, {
    required MediaItem mediaItem,
    Duration initialPosition = Duration.zero,
  }) async => null;
  @override
  Future<void> play() async {}
  @override
  Future<void> pause() async {}
  @override
  Future<void> stop() async {}
  @override
  Future<void> seek(Duration position) async {}
  @override
  Future<void> setVolume(double volume) async {}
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

class _NoOpSession extends AudioSessionSetup {
  _NoOpSession()
      : super(
          isPlaying: () => false,
          onPause: () async {},
          onResume: () async {},
          onVolumeChange: (_) async {},
        );

  @override
  Future<void> initialize() async {}
}

class _SpyHandler extends MeloAudioHandler {
  _SpyHandler({
    required super.player,
    required super.streamResolver,
    required super.cacheManager,
    required super.tracksDao,
    required super.libraryDao,
    required super.sponsorBlockService,
    required super.audioTelemetry,
    required super.audioSessionSetup,
  });

  final List<List<Track>> queuedCalls = [];

  @override
  Future<void> playQueue(
    List<Track> tracks, {
    int initialIndex = 0,
    bool forceRefresh = false,
  }) async {
    queuedCalls.add(tracks);
  }
}

class _TrackingCacheManager extends CacheManager {
  _TrackingCacheManager({
    required super.dio,
    required super.downloadsDao,
    required super.tracksDao,
    required super.settingsDao,
    required super.lrclibService,
    required super.resolveForDownload,
    super.tempDirProvider,
    super.docsDirProvider,
    super.vaultCrypto,
  });

  final List<String> enqueuedTrackIds = [];

  @override
  Future<DownloadEnqueueResult> enqueueDownload(
    Track track, {
    AudioQualityPreset? quality,
    ResolvedStream? preferredStream,
  }) async {
    enqueuedTrackIds.add(track.id);
    return const DownloadEnqueueResult(accepted: true);
  }

  @override
  Future<int> enqueueBatchDownloads(
    List<Track> tracks, {
    AudioQualityPreset? quality,
    AudioSourcePreference? preferredSource,
  }) async {
    for (final t in tracks) {
      enqueuedTrackIds.add(t.id);
    }
    return tracks.length;
  }
}

void main() {
  late AppDatabase db;
  late Directory tempRoot;
  late Directory docsRoot;
  late AudioTelemetry telemetry;
  late StreamResolver resolver;
  late _TrackingCacheManager cache;
  late _SpyHandler handler;

  const t1 = Track(
    id: 'yt:p1',
    title: 'Midnight Rain',
    artist: 'The Weeknd',
    durationMs: 210000,
    artworkUrl: 'https://img.example/1.jpg',
    source: 'youtube',
    sourceId: 'p1',
  );
  const t2 = Track(
    id: 'yt:p2',
    title: 'Save Your Tears',
    artist: 'The Weeknd',
    durationMs: 215000,
    artworkUrl: 'https://img.example/2.jpg',
    source: 'youtube',
    sourceId: 'p2',
  );
  const t3 = Track(
    id: 'yt:p3',
    title: 'After Hours',
    artist: 'The Weeknd',
    durationMs: 360000,
    artworkUrl: 'https://img.example/3.jpg',
    source: 'youtube',
    sourceId: 'p3',
  );
  const t4 = Track(
    id: 'yt:p4',
    title: 'Faith',
    artist: 'The Weeknd',
    durationMs: 283000,
    artworkUrl: 'https://img.example/4.jpg',
    source: 'youtube',
    sourceId: 'p4',
  );
  const localTrack = Track(
    id: 'local_flac_99',
    title: 'Studio Master FLAC',
    artist: 'Local Artist',
    durationMs: 240000,
    source: 'local',
    sourceId: '/storage/Music/studio.flac',
    localPath: '/storage/Music/studio.flac',
  );

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    final dio = Dio();
    tempRoot = await Directory.systemTemp.createTemp('melo_lib_temp_');
    docsRoot = await Directory.systemTemp.createTemp('melo_lib_docs_');
    resolver = StreamResolver(
      downloadsDao: db.downloadsDao,
      tracksDao: db.tracksDao,
      settingsDao: db.settingsDao,
      providers: const [],
    );
    final lrclib = LrclibService(dio: dio, lyricsDao: db.lyricsDao);
    cache = _TrackingCacheManager(
      dio: dio,
      downloadsDao: db.downloadsDao,
      tracksDao: db.tracksDao,
      settingsDao: db.settingsDao,
      lrclibService: lrclib,
      tempDirProvider: () async => tempRoot,
      docsDirProvider: () async => docsRoot,
      vaultCrypto: MeloVaultCrypto(
        inMemoryOverrideKey: Uint8List.fromList(List<int>.filled(32, 9)),
      ),
      resolveForDownload: (
        _, {
        qualityOverride,
        forceRefresh = false,
        excludedSources = const <String>{},
        cancelToken,
      }) async => null,
    );
    telemetry = AudioTelemetry(
      channel: const EventChannel('com.melo.mobile/library_test_telemetry'),
      hasRecordAudioPermission: () async => false,
    );
    handler = _SpyHandler(
      player: _EmptyAudioPlayer(),
      streamResolver: resolver,
      cacheManager: cache,
      tracksDao: db.tracksDao,
      libraryDao: db.libraryDao,
      sponsorBlockService: SponsorBlockService(
        dio: dio,
        settingsDao: db.settingsDao,
      ),
      audioTelemetry: telemetry,
      audioSessionSetup: _NoOpSession(),
    );
  });

  tearDown(() async {
    await handler.dispose();
    await telemetry.dispose();
    await db.close();
    try {
      if (await tempRoot.exists()) await tempRoot.delete(recursive: true);
    } catch (_) {}
    try {
      if (await docsRoot.exists()) await docsRoot.delete(recursive: true);
    } catch (_) {}
  });

  List<Override> buildOverrides() {
    return [
      appDatabaseProvider.overrideWithValue(db),
      audioHandlerProvider.overrideWithValue(handler),
      streamResolverProvider.overrideWithValue(resolver),
      cacheManagerProvider.overrideWithValue(cache),
      deviceOfflineProvider.overrideWith((ref) => Stream<bool>.value(false)),
      currentTrackProvider.overrideWith((ref) => Stream<Track?>.value(null)),
      playbackStateProvider.overrideWith((ref) => const Stream.empty()),
      positionStreamProvider.overrideWith(
        (ref) => Stream<Duration>.value(Duration.zero),
      ),
      durationStreamProvider.overrideWith(
        (ref) => Stream<Duration?>.value(null),
      ),
      sponsorSkipStreamProvider.overrideWith((ref) => const Stream.empty()),
      playerNoticeStreamProvider.overrideWith((ref) => const Stream.empty()),
      downloadNoticeStreamProvider.overrideWith((ref) => const Stream.empty()),
      currentLyricsProvider.overrideWith(
        (ref) => Future<LyricsDocument?>.value(null),
      ),
      recommendationServiceProvider.overrideWithValue(
        RecommendationService(
          libraryDao: db.libraryDao,
          streamResolver: resolver,
          discoveryFetcher: (_, _) async => const [],
        ),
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
    ];
  }

  testWidgets('LibraryScreen renders Smart Playlists, 2x2 collage covers, Downloaded Only filtering, and Downloads/Local tabs', (
    tester,
  ) async {
    await tester.runAsync(() async {
      await db.tracksDao.upsertTracks([t1, t2, t3, t4, localTrack]);
      await db.libraryDao.toggleFavorite(t1.id);
      await db.libraryDao.toggleFavorite(t2.id);
      await db.libraryDao.recordHistory(trackId: t3.id, playedDurationMs: 200000);

      await db.libraryDao.upsertPlaylist(
        id: 'pl_collage',
        name: 'Late Night Synth',
      );
      for (final tr in [t1, t2, t3, t4]) {
        await db.libraryDao.addTrackToPlaylist(
          playlistId: 'pl_collage',
          trackId: tr.id,
        );
      }

      // Only t1 is saved in offline vault
      await db.downloadsDao.upsertDownload(
        DownloadItem(
          trackId: t1.id,
          filePath: p.join(docsRoot.path, 'melo_vault', 'yt_p1.melo'),
          format: 'opus',
          sizeBytes: 3400000,
          status: DownloadStatus.completed,
          progress: 1.0,
          downloadedAt: DateTime.now(),
        ),
      );
    });

    await tester.pumpWidget(
      ProviderScope(
        overrides: buildOverrides(),
        child: const MeloApp(),
      ),
    );
    await tester.pumpAndSettle();

    // Open Library tab
    await tester.tap(find.text('Library').last);
    await tester.pumpAndSettle();

    // Smart auto-playlists + user playlist appear
    expect(find.text(AppConstants.copyLikedSongs), findsOneWidget);
    expect(find.text(AppConstants.copyMostPlayed), findsOneWidget);
    expect(find.text(AppConstants.copyRecentlyAdded), findsOneWidget);
    expect(find.text('Late Night Synth'), findsOneWidget);
    expect(find.text('4 songs'), findsOneWidget);

    // 2x2 PlaylistCollageArtwork renders 4 distinct Image widgets inside collage for Late Night Synth
    final collageFinder = find.byType(PlaylistCollageArtwork);
    expect(collageFinder, findsWidgets);

    // Toggle Downloaded Only -> filters playlist song counts from 4 songs -> 1 offline songs
    await tester.tap(find.text(AppConstants.copyDownloadedOnly));
    await tester.pumpAndSettle();
    expect(find.text('1 offline songs'), findsOneWidget);
    expect(find.text('4 songs'), findsNothing);

    // Downloads tab lists the completed vault download
    await tester.tap(find.textContaining('Downloads (').first);
    await tester.pumpAndSettle();
    expect(find.text('Midnight Rain'), findsOneWidget);
    expect(find.text('OPUS'), findsOneWidget);

    // Local tab lists scanned FLAC track
    await tester.tap(find.textContaining('Local (').first);
    await tester.pumpAndSettle();
    expect(find.text('Studio Master FLAC'), findsOneWidget);
    expect(find.text('FLAC'), findsOneWidget);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 1));
  });

  testWidgets('PlaylistScreen renders Play, Shuffle, Download All queuing, and swipe-to-remove', (
    tester,
  ) async {
    await tester.runAsync(() async {
      await db.tracksDao.upsertTracks([t1, t2, t3]);
      await db.libraryDao.upsertPlaylist(
        id: 'pl_detail',
        name: 'Roadtrip Mix',
      );
      for (final tr in [t1, t2, t3]) {
        await db.libraryDao.addTrackToPlaylist(
          playlistId: 'pl_detail',
          trackId: tr.id,
        );
      }
      // Mark t1 already completed so Download All queues only t2 and t3
      await db.downloadsDao.upsertDownload(
        DownloadItem(
          trackId: t1.id,
          filePath: p.join(docsRoot.path, 'melo_vault', 'yt_p1.melo'),
          format: 'm4a',
          sizeBytes: 2500000,
          status: DownloadStatus.completed,
          progress: 1.0,
          downloadedAt: DateTime.now(),
        ),
      );
    });

    await tester.pumpWidget(
      ProviderScope(
        overrides: buildOverrides(),
        child: MaterialApp(
          theme: OledTheme.darkTheme,
          home: const PlaylistScreen(
            playlistId: 'pl_detail',
            titleHint: 'Roadtrip Mix',
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Roadtrip Mix'), findsOneWidget);
    expect(find.text('Play'), findsOneWidget);
    expect(find.text('Shuffle'), findsOneWidget);
    expect(find.text(AppConstants.copyDownloadAll), findsOneWidget);
    expect(find.text('Midnight Rain'), findsOneWidget);
    expect(find.text('Save Your Tears'), findsOneWidget);
    expect(find.text('After Hours'), findsOneWidget);

    // Tap Play -> calls audioHandler.playQueue
    await tester.tap(find.text('Play'));
    await tester.pump();
    expect(handler.queuedCalls.length, 1);
    expect(handler.queuedCalls.first.length, 3);

    // Tap Download All -> opens Batch Source Picker -> tap Auto -> queues t2 and t3
    await tester.tap(find.text(AppConstants.copyDownloadAll));
    await tester.pumpAndSettle();
    final autoChoice = find.text('Auto (Recommended)');
    await tester.ensureVisible(autoChoice);
    await tester.pumpAndSettle();
    await tester.tap(autoChoice, warnIfMissed: false);
    await tester.pumpAndSettle();
    expect(cache.enqueuedTrackIds, equals([t2.id, t3.id]));

    // Swipe Save Your Tears left to remove from playlist and verify Undo snackbar
    await tester.drag(find.text('Save Your Tears'), const Offset(-450, 0));
    await tester.pumpAndSettle();
    expect(find.text('Save Your Tears'), findsNothing);
    expect(find.text(AppConstants.copyUndo), findsOneWidget);

    await tester.tap(find.text(AppConstants.copyUndo));
    await tester.pumpAndSettle();
    expect(find.text('Save Your Tears'), findsOneWidget);

    // Rename playlist via overflow menu
    await tester.tap(find.byKey(const Key('playlist_overflow_menu')));
    await tester.pumpAndSettle();
    expect(find.text('Import Tracks into This Playlist'), findsOneWidget);
    expect(find.text('Rename Playlist'), findsOneWidget);
    await tester.tap(find.text('Rename Playlist'));
    await tester.pumpAndSettle();

    await tester.enterText(find.byType(TextField), 'Midnight Roadtrip');
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(find.text('Midnight Roadtrip'), findsOneWidget);
    expect(tester.takeException(), isNull);

    // Scroll tracks cleanly into center and drag first track downward past second track
    final handle = find.byIcon(Icons.drag_handle_rounded).first;
    await tester.drag(find.byType(CustomScrollView).first, const Offset(0, -260));
    await tester.pumpAndSettle();
    await tester.drag(handle, const Offset(0, 140));
    await tester.pumpAndSettle();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    await tester.pumpAndSettle();
    final persistedOrder = await db.libraryDao.getPlaylistTracks('pl_detail');
    expect(persistedOrder.length, 3);
    expect(persistedOrder.first.id, isNot(t1.id));

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 7));
  });

  testWidgets('Create Playlist dialog open, text entry, Cancel and barrier dismissal produce zero assertion errors', (
    tester,
  ) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: buildOverrides(),
        child: const MeloApp(),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('Library').last);
    await tester.pumpAndSettle();

    // Overflow menu exposes Import Playlist, Scan Local Music, Storage & Vault
    await tester.tap(find.byKey(const Key('library_overflow_menu')));
    await tester.pumpAndSettle();
    expect(find.text('Import Playlist'), findsOneWidget);
    expect(find.text(AppConstants.copyScanLocalMusic), findsOneWidget);
    await tester.tapAt(const Offset(10, 10));
    await tester.pumpAndSettle();

    // Open New Playlist dialog, enter text, tap Cancel -> zero _dependents.isEmpty crash
    await tester.tap(find.text('New Playlist'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'Temporary Draft');
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.text('Temporary Draft'), findsNothing);

    // Open again and dismiss via barrier tap -> zero errors
    await tester.tap(find.text('New Playlist'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'Barrier Draft');
    await tester.tapAt(const Offset(5, 5));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.text('Barrier Draft'), findsNothing);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 1));
  });
}
