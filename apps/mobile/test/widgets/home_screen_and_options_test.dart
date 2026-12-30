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
import 'package:mobile/app.dart';
import 'package:mobile/audio/audio_providers.dart';
import 'package:mobile/audio/audio_session_setup.dart';
import 'package:mobile/audio/audio_telemetry.dart';
import 'package:mobile/audio/cache_manager.dart';
import 'package:mobile/audio/melo_audio_handler.dart';
import 'package:mobile/data/db/app_database.dart';
import 'package:mobile/data/db/daos/library_dao.dart';
import 'package:mobile/data/integrations/sponsorblock_service.dart';
import 'package:mobile/data/lyrics/lrclib_service.dart';
import 'package:mobile/data/models/download_item.dart';
import 'package:mobile/data/models/lyric_models.dart';
import 'package:mobile/data/models/track.dart';
import 'package:mobile/data/providers/stream_resolver.dart';
import 'package:mobile/data/services/fresh_finds_service.dart';
import 'package:mobile/data/services/new_release_radar_service.dart';
import 'package:mobile/data/services/recommendation_service.dart';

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

void main() {
  late AppDatabase db;
  late Directory tempRoot;
  late Directory docsRoot;
  late AudioTelemetry telemetry;
  late MeloAudioHandler handler;
  late RecommendationService recService;

  const sampleHistoryTrack = Track(
    id: 'yt:home_target',
    title: 'Afterglow Unique Song',
    artist: 'The Weeknd',
    album: 'After Hours',
    durationMs: 210000,
    source: 'youtube',
    sourceId: 'home_target',
  );

  const sampleSecondTrack = Track(
    id: 'yt:home_other',
    title: 'Kesariya',
    artist: 'Arijit Singh',
    album: 'Brahmastra',
    durationMs: 268000,
    source: 'youtube',
    sourceId: 'home_other',
  );

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    final dio = Dio();
    tempRoot = await Directory.systemTemp.createTemp('melo_home_temp_');
    docsRoot = await Directory.systemTemp.createTemp('melo_home_docs_');
    final resolver = StreamResolver(
      downloadsDao: db.downloadsDao,
      tracksDao: db.tracksDao,
      settingsDao: db.settingsDao,
      providers: const [],
    );
    final lrclib = LrclibService(dio: dio, lyricsDao: db.lyricsDao);
    final cache = CacheManager(
      dio: dio,
      downloadsDao: db.downloadsDao,
      tracksDao: db.tracksDao,
      settingsDao: db.settingsDao,
      lrclibService: lrclib,
      resolveForDownload: (
        _, {
        qualityOverride,
        forceRefresh = false,
        excludedSources = const <String>{},
        cancelToken,
      }) async => null,
      tempDirProvider: () async => tempRoot,
      docsDirProvider: () async => docsRoot,
    );
    telemetry = AudioTelemetry(
      channel: const EventChannel('com.melo.mobile/home_test_telemetry'),
      hasRecordAudioPermission: () async => false,
    );
    handler = MeloAudioHandler(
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
    recService = RecommendationService(
      libraryDao: db.libraryDao,
      streamResolver: resolver,
      discoveryFetcher: (_, _) async => const [
        Track(
          id: 'yt:disc_1',
          title: 'Save Your Tears',
          artist: 'The Weeknd',
          durationMs: 215000,
          artworkUrl: 'https://lh3.googleusercontent.com/d1=w544-h544-l90-rj',
          source: 'youtube',
          sourceId: 'disc_1',
        ),
        Track(
          id: 'yt:disc_2',
          title: 'In Your Eyes',
          artist: 'The Weeknd',
          durationMs: 237000,
          artworkUrl: 'https://lh3.googleusercontent.com/d2=w544-h544-l90-rj',
          source: 'youtube',
          sourceId: 'disc_2',
        ),
        Track(
          id: 'yt:disc_3',
          title: 'Levitating',
          artist: 'Dua Lipa',
          durationMs: 203000,
          artworkUrl: 'https://lh3.googleusercontent.com/d3=w544-h544-l90-rj',
          source: 'youtube',
          sourceId: 'disc_3',
        ),
      ],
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

  Widget buildApp() {
    return ProviderScope(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        audioHandlerProvider.overrideWithValue(handler),
        recommendationServiceProvider.overrideWithValue(recService),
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
        downloadNoticeStreamProvider.overrideWith(
          (ref) => const Stream.empty(),
        ),
        downloadsListProvider.overrideWith(
          (ref) => Stream<List<DownloadItem>>.value(const []),
        ),
        currentLyricsProvider.overrideWith(
          (ref) => Future<LyricsDocument?>.value(null),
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
      child: const MeloApp(),
    );
  }

  testWidgets(
    'HomeScreen renders all 4 sections with rounded-square art & circular artist avatars, opens TrackOptionsSheet, and hides on Not interested with Undo/Also hide',
    (tester) async {
      const sampleFavTrack = Track(
        id: 'yt:home_target',
        title: 'Afterglow Unique Song',
        artist: 'The Weeknd',
        album: 'After Hours',
        durationMs: 210000,
        artworkUrl: 'https://lh3.googleusercontent.com/afterglow=w544-h544-l90-rj',
        source: 'youtube',
        sourceId: 'home_target',
      );
      await tester.runAsync(() async {
        await db.tracksDao.upsertTracks([sampleFavTrack, sampleSecondTrack]);
        await db.libraryDao.ensureTrackAndToggleFavorite(sampleFavTrack);
        await db.libraryDao.recordHistory(
          trackId: sampleSecondTrack.id,
          playedDurationMs: 200000,
        );
      });

      await tester.pumpWidget(buildApp());
      await tester.pumpAndSettle();

      // Verify Hero card + Home sections are visible
      expect(find.text('HEAVY ROTATION'), findsOneWidget);
      expect(find.text('Play'), findsOneWidget);
      expect(find.text('Quick Resume'), findsOneWidget);

      await tester.scrollUntilVisible(
        find.text('Top Picks for You'),
        220,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.text('Top Picks for You'), findsOneWidget);

      await tester.scrollUntilVisible(
        find.text('Because You Listened to The Weeknd'),
        220,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.text('Because You Listened to The Weeknd'), findsOneWidget);

      await tester.scrollUntilVisible(
        find.text('Recently Played'),
        220,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.text('Recently Played'), findsOneWidget);

      await tester.scrollUntilVisible(
        find.text('Favorite Artists'),
        220,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.text('Favorite Artists'), findsOneWidget);
      // Circular artist avatars use BoxShape.circle placeholders when artworkUrl is null
      final circleContainers = tester.widgetList<Container>(
        find.byWidgetPredicate(
          (w) =>
              w is Container &&
              w.decoration is BoxDecoration &&
              (w.decoration as BoxDecoration).shape == BoxShape.circle,
        ),
      );
      expect(circleContainers.isNotEmpty, isTrue);

      // Scroll back to top and open TrackOptionsSheet for sampleFavTrack via three-dots button in Quick Resume
      await tester.scrollUntilVisible(
        find.text('Quick Resume'),
        -220,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();

      expect(find.text('Afterglow Unique Song'), findsWidgets);
      final quickResumeCard = find.ancestor(
        of: find.text('Afterglow Unique Song').first,
        matching: find.byType(Row),
      ).first;
      await tester.tap(
        find.descendant(
          of: quickResumeCard,
          matching: find.byIcon(Icons.more_vert_rounded),
        ).first,
      );
      await tester.pumpAndSettle();

      expect(find.text('Play Next'), findsOneWidget);
      expect(find.text('Add to Queue'), findsOneWidget);
      expect(find.text('Remove from Liked'), findsOneWidget);
      expect(find.text('Add to Playlist'), findsOneWidget);
      expect(find.text('Go to Artist'), findsOneWidget);
      expect(find.text('Go to Album'), findsOneWidget);
      expect(find.text('Download'), findsOneWidget);
      await tester.ensureVisible(find.text('Not interested'));
      await tester.pumpAndSettle();
      expect(find.text('Not interested'), findsOneWidget);

      // Tap Not interested -> track is removed immediately & snackbar shows Undo + Also hide
      await tester.tap(find.text('Not interested'));
      await tester.pumpAndSettle();
      await tester.pump(const Duration(milliseconds: 50));
      await tester.pumpAndSettle();

      expect(find.text('Afterglow Unique Song'), findsNothing);
      expect(find.text('Hidden from recommendations'), findsOneWidget);
      expect(find.textContaining('Also hide'), findsOneWidget);
      expect(find.text('Undo'), findsOneWidget);

      // Flush SnackBar & Drift StreamQueryStore close timers cleanly before postTest invariants.
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 7));
      await tester.pumpAndSettle();
    },
  );

  test('RecommendationService deduplicates same-artist shelves and enforces artist diversity caps', () {
    final shelves = RecommendationService.deduplicateArtistShelves([
      const ArtistSeededShelf(
        artistName: 'The Weeknd',
        tracks: [sampleHistoryTrack],
      ),
      const ArtistSeededShelf(
        artistName: 'The Weeknd - Topic',
        tracks: [sampleHistoryTrack],
      ),
      const ArtistSeededShelf(
        artistName: 'Arijit Singh',
        tracks: [sampleSecondTrack],
      ),
    ]);

    expect(shelves.length, 2);
    expect(shelves.first.artistName, 'The Weeknd');
    expect(shelves.last.artistName, 'Arijit Singh');

    final historyFlood = [
      for (var i = 0; i < 6; i++)
        Track(
          id: 'yt:wknd_$i',
          title: 'Weeknd Song $i',
          artist: 'The Weeknd',
          durationMs: 200000,
          source: 'youtube',
          sourceId: 'wknd_$i',
        ),
      sampleSecondTrack,
    ];

    final feed = recService.assembleFeedFromInputs(
      history: historyFlood,
      favorites: const [],
      discoveryCandidates: const [
        Track(
          id: 'yt:wknd_disc_1',
          title: 'Take My Breath',
          artist: 'The Weeknd',
          durationMs: 220000,
          artworkUrl: 'https://lh3.googleusercontent.com/w_d1=w544-h544-l90-rj',
          source: 'youtube',
          sourceId: 'wknd_disc_1',
        ),
        Track(
          id: 'yt:wknd_disc_2',
          title: 'Sacrifice',
          artist: 'The Weeknd',
          durationMs: 188000,
          artworkUrl: 'https://lh3.googleusercontent.com/w_d2=w544-h544-l90-rj',
          source: 'youtube',
          sourceId: 'wknd_disc_2',
        ),
      ],
      feedback: const HiddenFeedbackSnapshot(),
    );

    final weekndCountInTopPicks = feed.topPicks
        .where((t) => t.artist.toLowerCase().contains('weeknd'))
        .length;
    expect(weekndCountInTopPicks, lessThanOrEqualTo(2));
    expect(
      feed.artistShelves.where((s) => s.artistName == 'The Weeknd').length,
      1,
    );
  });

  test('Home canonical artist normalization collapses - Topic / VEVO aliases and enforces max 1 card per artist in Top Picks & Quick Resume', () {
    final historyVariants = [
      const Track(
        id: 'yt:w_1',
        title: 'Blinding Lights',
        artist: 'The Weeknd',
        durationMs: 200000,
        source: 'youtube',
        sourceId: 'w_1',
      ),
      const Track(
        id: 'yt:w_2',
        title: 'Save Your Tears',
        artist: 'The Weeknd - Topic',
        durationMs: 215000,
        source: 'youtube',
        sourceId: 'w_2',
      ),
      const Track(
        id: 'yt:w_3',
        title: 'Starboy',
        artist: 'Weeknd VEVO',
        durationMs: 230000,
        source: 'youtube',
        sourceId: 'w_3',
      ),
      const Track(
        id: 'yt:a_1',
        title: 'Tum Hi Ho',
        artist: 'Arijit Singh',
        durationMs: 262000,
        source: 'youtube',
        sourceId: 'a_1',
      ),
    ];

    final feed = recService.assembleFeedFromInputs(
      history: historyVariants,
      favorites: const [],
      discoveryCandidates: const [],
      feedback: const HiddenFeedbackSnapshot(),
    );

    final weekndTopPicks = feed.topPicks
        .where((t) => t.artist.toLowerCase().contains('weeknd'))
        .length;
    final weekndQuickResume = feed.quickResume
        .where((t) => t.artist.toLowerCase().contains('weeknd'))
        .length;
    final weekndArtists = feed.artists
        .where((a) => a.name.toLowerCase().contains('weeknd'))
        .length;

    expect(weekndTopPicks, lessThanOrEqualTo(1));
    expect(weekndQuickResume, lessThanOrEqualTo(1));
    expect(weekndArtists, 1);
  });
}
