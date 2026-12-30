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
import 'package:mobile/audio/audio_providers.dart';
import 'package:mobile/audio/audio_session_setup.dart';
import 'package:mobile/audio/audio_telemetry.dart';
import 'package:mobile/audio/cache_manager.dart';
import 'package:mobile/audio/melo_audio_handler.dart';
import 'package:mobile/core/recommendations/clean_track_filter.dart';
import 'package:mobile/core/recommendations/radio_cohort.dart';
import 'package:mobile/core/recommendations/radio_service.dart';
import 'package:mobile/core/recommendations/vibe_steerer.dart';
import 'package:mobile/data/db/app_database.dart';
import 'package:mobile/data/integrations/sponsorblock_service.dart';
import 'package:mobile/data/lyrics/lrclib_service.dart';
import 'package:mobile/data/models/track.dart';
import 'package:mobile/data/providers/audio_provider.dart';
import 'package:mobile/data/providers/innertube_provider.dart';
import 'package:mobile/data/providers/jiosaavn_provider.dart';
import 'package:mobile/data/providers/stream_resolver.dart';
import 'package:mobile/features/player/queue_sheet.dart';
import 'package:mobile/widgets/track_options_sheet.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('VibeSteerer parses "keep it Punjabi but slower and more acoustic" and "switch to 2010s Bollywood party"', () {
    final punjabiAcoustic = VibeSteerer.parse(
      'keep it Punjabi but slower and more acoustic',
    );
    expect(punjabiAcoustic.targetCohort, RadioCohort.punjabi);
    expect(punjabiAcoustic.tempoShift, TempoShift.slower);
    expect(punjabiAcoustic.isAcousticUnplugged, isTrue);
    expect(punjabiAcoustic.subMoodTag, 'acoustic_unplugged');
    expect(
      punjabiAcoustic.formatSummaryPill(),
      'Punjabi · Slower · Acoustic',
    );

    final bollywoodParty = VibeSteerer.parse(
      'switch to 2010s Bollywood party',
    );
    expect(bollywoodParty.targetCohort, RadioCohort.hindiBollywood);
    expect(bollywoodParty.eraHint, '2010s');
    expect(bollywoodParty.targetMood, RadioMoodBucket.partyHype);
    expect(bollywoodParty.tempoShift, TempoShift.faster);
    expect(
      bollywoodParty.formatSummaryPill(),
      'Bollywood · 2010s · Upbeat · Party',
    );

    final relative = VibeSteerer.parse('keep it slower & acoustic');
    expect(relative.targetCohort, isNull);
    expect(relative.keepCurrentCohort, isTrue);
  });

  test('CleanTrackFilter Anti-Dirt rejects Slowed+Reverb, DJ Remix, Mashup, WhatsApp Status, 8D Audio, Jukebox & Fan Covers', () {
    const seed = Track(
      id: 'yt:seed_clean',
      title: 'Softly',
      artist: 'Karan Aujla',
      durationMs: 175000,
      source: 'youtube',
      sourceId: 'seed_clean',
    );

    final dirtyTracks = [
      const Track(
        id: 'yt:d1',
        title: 'Softly (Slowed + Reverb)',
        artist: 'LoFi Vibes',
        durationMs: 210000,
        source: 'youtube',
        sourceId: 'd1',
      ),
      const Track(
        id: 'yt:d2',
        title: 'Softly (DJ Remix)',
        artist: 'DJ Shadow',
        durationMs: 205000,
        source: 'youtube',
        sourceId: 'd2',
      ),
      const Track(
        id: 'yt:d3',
        title: 'Bollywood Mashup 2025',
        artist: 'DJ Chetas',
        durationMs: 320000,
        source: 'youtube',
        sourceId: 'd3',
      ),
      const Track(
        id: 'yt:d4',
        title: 'Punjabi WhatsApp Status',
        artist: 'Status King',
        durationMs: 180000,
        source: 'youtube',
        sourceId: 'd4',
      ),
      const Track(
        id: 'yt:d5',
        title: 'With You (8D Audio)',
        artist: 'Audio 8D',
        durationMs: 180000,
        source: 'youtube',
        sourceId: 'd5',
      ),
      const Track(
        id: 'yt:d6',
        title: 'Full Jukebox (45 min)',
        artist: 'T-Series',
        durationMs: 2700000,
        source: 'youtube',
        sourceId: 'd6',
      ),
      const Track(
        id: 'yt:d7',
        title: 'G.O.A.T. (Acoustic Cover By Fan)',
        artist: 'Alex Covers',
        durationMs: 190000,
        source: 'youtube',
        sourceId: 'd7',
      ),
      const Track(
        id: 'yt:d8',
        title: 'Short Reel Snippet',
        artist: 'Diljit Dosanjh',
        durationMs: 45000,
        source: 'youtube',
        sourceId: 'd8',
      ),
    ];

    for (final bad in dirtyTracks) {
      expect(
        CleanTrackFilter.isCleanOriginal(bad, seedTrack: seed),
        isFalse,
        reason: '${bad.title} must be rejected by Anti-Dirt filter',
      );
    }

    const studioOfficial = Track(
      id: 'js:clean1',
      title: 'With You (From "Two Hearts")',
      artist: 'AP Dhillon',
      durationMs: 170000,
      artworkUrl: 'https://c.saavncdn.com/123/with-you-500x500.jpg',
      source: 'jiosaavn',
      sourceId: 'clean1',
      language: 'punjabi',
    );
    expect(CleanTrackFilter.isCleanOriginal(studioOfficial, seedTrack: seed), isTrue);
    expect(CleanTrackFilter.officialAudioScore(studioOfficial), greaterThan(2.0));
  });

  test('Deep 3-round RadioService expansion returns >= 20 clean Punjabi tracks with zero cross-language bleed', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);

    final innerTube = _DeepMockInnerTube();
    final jioSaavn = _DeepMockJioSaavn();
    final radio = RadioService(
      innerTube: innerTube,
      jioSaavn: jioSaavn,
      dio: Dio()..httpClientAdapter = _OfflineAdapter(),
      libraryDao: db.libraryDao,
    );

    const seed = Track(
      id: 'yt:p_seed_0001',
      title: 'Straight Up',
      artist: 'Karan Aujla',
      durationMs: 185000,
      source: 'youtube',
      sourceId: 'p_seed_0001',
    );

    final mix = await radio.startRadioMix(seed, limit: 26);
    expect(mix.tracks.length, greaterThanOrEqualTo(20));
    expect(
      mix.tracks.every((t) => RadioCohortClassifier.classify(t) == RadioCohort.punjabi),
      isTrue,
    );
    expect(mix.tracks.any((t) => t.artist.contains('Weeknd')), isFalse);
  });

  testWidgets('QueueSheetView uses darkReorderProxyDecorator, shows Vibe Pill, and opens TrackOptionsSheet on long-press', (tester) async {
    final db = AppDatabase(NativeDatabase.memory());
    final player = _MinimalSpyPlayer();
    final dio = Dio();
    final tempRoot = Directory.systemTemp.createTempSync('melo_vibe_tmp_');
    final docsRoot = Directory.systemTemp.createTempSync('melo_vibe_doc_');

    final resolver = StreamResolver(
      downloadsDao: db.downloadsDao,
      tracksDao: db.tracksDao,
      settingsDao: db.settingsDao,
      providers: [_NoopProvider()],
    );
    final cache = CacheManager(
      dio: dio,
      downloadsDao: db.downloadsDao,
      tracksDao: db.tracksDao,
      settingsDao: db.settingsDao,
      lrclibService: LrclibService(dio: dio, lyricsDao: db.lyricsDao),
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
      tempDirProvider: () async => tempRoot,
      docsDirProvider: () async => docsRoot,
    );
    final handler = MeloAudioHandler(
      player: player,
      streamResolver: resolver,
      cacheManager: cache,
      tracksDao: db.tracksDao,
      libraryDao: db.libraryDao,
      sponsorBlockService: SponsorBlockService(
        dio: dio,
        settingsDao: db.settingsDao,
      ),
      audioTelemetry: AudioTelemetry(
        channel: const EventChannel('com.melo.mobile/test_vibe_tel'),
        hasRecordAudioPermission: () async => false,
      ),
      audioSessionSetup: AudioSessionSetup(
        isPlaying: () => false,
        onPause: () async {},
        onResume: () async {},
        onVolumeChange: (_) async {},
      ),
    );

    const activeSong = Track(
      id: 'yt:active_1',
      title: 'Softly',
      artist: 'Karan Aujla',
      durationMs: 175000,
      source: 'youtube',
      sourceId: 'active_1',
    );
    const queuedSong = Track(
      id: 'yt:manual_q',
      title: 'With You',
      artist: 'AP Dhillon',
      durationMs: 165000,
      source: 'youtube',
      sourceId: 'manual_q',
    );
    final activeDirective = VibeSteerer.parse('keep it Punjabi but slower and acoustic');

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          settingsDaoProvider.overrideWithValue(db.settingsDao),
          audioHandlerProvider.overrideWithValue(handler),
          libraryDaoProvider.overrideWithValue(db.libraryDao),
          tracksDaoProvider.overrideWithValue(db.tracksDao),
          downloadsDaoProvider.overrideWithValue(db.downloadsDao),
          upgradedTrackArtworkProvider.overrideWith((ref, track) => null),
          playlistsStreamProvider.overrideWith((_) => Stream.value(const [])),
          downloadsListProvider.overrideWith((_) => Stream.value(const [])),
          currentTrackProvider.overrideWith((_) => Stream.value(activeSong)),
          queueProvider.overrideWith((_) => Stream.value([activeSong, queuedSong])),
          currentIndexProvider.overrideWith((_) => Stream.value(0)),
          autoplayFlagsProvider.overrideWith((_) => Stream.value(const [false, false])),
          autoplayEnabledProvider.overrideWith((_) => Stream.value(true)),
          radioSessionProvider.overrideWith(
            (_) => Stream.value(
              RadioSessionState(
                seedTrack: activeSong,
                vibeDirective: activeDirective,
              ),
            ),
          ),
          completedDownloadIdsProvider.overrideWith((_) => const <String>{}),
          favoriteTrackIdsProvider.overrideWith((_) => const <String>{}),
        ],
        child: const MaterialApp(
          home: Scaffold(body: QueueSheetView()),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 80));

    final reorderList = tester.widget<SliverReorderableList>(
      find.byType(SliverReorderableList),
    );
    expect(reorderList.proxyDecorator, equals(darkReorderProxyDecorator));
    expect(find.byKey(const Key('queue_active_vibe_pill')), findsOneWidget);
    expect(find.textContaining('Punjabi · Slower · Acoustic'), findsOneWidget);

    await tester.longPress(find.text('With You'));
    await tester.pumpAndSettle(const Duration(milliseconds: 250));
    expect(find.text('Play Next'), findsOneWidget);
    expect(find.text('Start Radio'), findsOneWidget);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.runAsync(() async {
      await handler.dispose();
      await db.close();
      dio.close(force: true);
      if (tempRoot.existsSync()) tempRoot.deleteSync(recursive: true);
      if (docsRoot.existsSync()) docsRoot.deleteSync(recursive: true);
    });
  });

  testWidgets('QueueSheetView shows Building Radio mix spinner while radioLoadingProvider is true', (tester) async {
    final dio = Dio()..httpClientAdapter = _OfflineAdapter();
    final tempRoot = Directory.systemTemp.createTempSync('queue_spin_tmp_');
    final docsRoot = Directory.systemTemp.createTempSync('queue_spin_docs_');
    final db = AppDatabase(NativeDatabase.memory());
    final player = _MinimalSpyPlayer();
    final resolver = StreamResolver(
      downloadsDao: db.downloadsDao,
      tracksDao: db.tracksDao,
      settingsDao: db.settingsDao,
      providers: [_NoopProvider()],
    );
    final cache = CacheManager(
      dio: dio,
      downloadsDao: db.downloadsDao,
      tracksDao: db.tracksDao,
      settingsDao: db.settingsDao,
      lrclibService: LrclibService(dio: dio, lyricsDao: db.lyricsDao),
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
      tempDirProvider: () async => tempRoot,
      docsDirProvider: () async => docsRoot,
    );
    final handler = MeloAudioHandler(
      player: player,
      streamResolver: resolver,
      cacheManager: cache,
      tracksDao: db.tracksDao,
      libraryDao: db.libraryDao,
      sponsorBlockService: SponsorBlockService(
        dio: dio,
        settingsDao: db.settingsDao,
      ),
      audioTelemetry: AudioTelemetry(
        channel: const EventChannel('com.melo.mobile/test_spin_tel'),
        hasRecordAudioPermission: () async => false,
      ),
      audioSessionSetup: AudioSessionSetup(
        isPlaying: () => false,
        onPause: () async {},
        onResume: () async {},
        onVolumeChange: (_) async {},
      ),
    );
    const activeSong = Track(
      id: 'yt:active_spin',
      title: 'Softly',
      artist: 'Karan Aujla',
      durationMs: 175000,
      source: 'youtube',
      sourceId: 'active_spin',
    );

    await tester.pumpWidget(
      ProviderScope(
        key: const ValueKey('loading_scope'),
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          settingsDaoProvider.overrideWithValue(db.settingsDao),
          audioHandlerProvider.overrideWithValue(handler),
          libraryDaoProvider.overrideWithValue(db.libraryDao),
          tracksDaoProvider.overrideWithValue(db.tracksDao),
          downloadsDaoProvider.overrideWithValue(db.downloadsDao),
          playlistsStreamProvider.overrideWith((_) => Stream.value(const [])),
          downloadsListProvider.overrideWith((_) => Stream.value(const [])),
          currentTrackProvider.overrideWith((_) => Stream.value(activeSong)),
          queueProvider.overrideWith((_) => Stream.value(const [activeSong])),
          currentIndexProvider.overrideWith((_) => Stream.value(0)),
          autoplayFlagsProvider.overrideWith((_) => Stream.value(const [false])),
          autoplayEnabledProvider.overrideWith((_) => Stream.value(true)),
          radioSessionProvider.overrideWith(
            (_) => Stream.value(const RadioSessionState(seedTrack: activeSong)),
          ),
          radioLoadingProvider.overrideWith((_) => Stream.value(true)),
          completedDownloadIdsProvider.overrideWith((_) => const <String>{}),
          favoriteTrackIdsProvider.overrideWith((_) => const <String>{}),
        ],
        child: const MaterialApp(
          home: Scaffold(body: QueueSheetView()),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 50));

    expect(find.byKey(const Key('queue_radio_loading')), findsOneWidget);
    expect(find.text('Building Radio mix...'), findsOneWidget);
    expect(find.text('Queue is empty'), findsNothing);

    // When loading finishes with 0 upcoming tracks in a Radio session, show
    // error state + Retry button instead of an infinite spinner.
    await tester.pumpWidget(
      ProviderScope(
        key: const ValueKey('error_scope'),
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          settingsDaoProvider.overrideWithValue(db.settingsDao),
          audioHandlerProvider.overrideWithValue(handler),
          libraryDaoProvider.overrideWithValue(db.libraryDao),
          tracksDaoProvider.overrideWithValue(db.tracksDao),
          downloadsDaoProvider.overrideWithValue(db.downloadsDao),
          playlistsStreamProvider.overrideWith((_) => Stream.value(const [])),
          downloadsListProvider.overrideWith((_) => Stream.value(const [])),
          currentTrackProvider.overrideWith((_) => Stream.value(activeSong)),
          queueProvider.overrideWith((_) => Stream.value(const [activeSong])),
          currentIndexProvider.overrideWith((_) => Stream.value(0)),
          autoplayFlagsProvider.overrideWith((_) => Stream.value(const [false])),
          autoplayEnabledProvider.overrideWith((_) => Stream.value(true)),
          radioSessionProvider.overrideWith(
            (_) => Stream.value(const RadioSessionState(seedTrack: activeSong)),
          ),
          radioLoadingProvider.overrideWith((_) => Stream.value(false)),
          completedDownloadIdsProvider.overrideWith((_) => const <String>{}),
          favoriteTrackIdsProvider.overrideWith((_) => const <String>{}),
        ],
        child: const MaterialApp(
          home: Scaffold(body: QueueSheetView()),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 50));

    expect(find.byKey(const Key('queue_radio_loading')), findsNothing);
    expect(find.byKey(const Key('queue_radio_error')), findsOneWidget);
    expect(find.text("Couldn't load Radio tracks"), findsOneWidget);
    expect(find.byKey(const Key('queue_radio_retry')), findsOneWidget);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.runAsync(() async {
      await handler.dispose();
      await db.close();
      dio.close(force: true);
      if (tempRoot.existsSync()) tempRoot.deleteSync(recursive: true);
      if (docsRoot.existsSync()) docsRoot.deleteSync(recursive: true);
    });
  });
}

class _OfflineAdapter implements HttpClientAdapter {
  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<dynamic>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    throw DioException.connectionError(
      requestOptions: options,
      reason: 'Offline',
    );
  }

  @override
  void close({bool force = false}) {}
}

class _DeepMockInnerTube extends InnerTubeProvider {
  _DeepMockInnerTube()
    : super(
        dio: Dio()..httpClientAdapter = _OfflineAdapter(),
        verifyStreamBytes: false,
        fetchVisitorData: false,
      );

  @override
  Future<({List<Track> tracks, String? continuationToken})> fetchRadioMix({
    required String videoId,
    String? playlistId,
    String? continuation,
    CancelToken? cancelToken,
  }) async {
    if (continuation == 'page_2') {
      return (
        tracks: [
          for (var i = 20; i < 28; i++)
            Track(
              id: 'yt:pun_$i',
              title: 'Punjabi Cont $i',
              artist: 'AP Dhillon',
              durationMs: 185000,
              source: 'youtube',
              sourceId: 'pun_c_$i',
            ),
        ],
        continuationToken: null,
      );
    }
    if (videoId == 'p_seed_0001') {
      return (
        tracks: [
          const Track(
            id: 'yt:weeknd_bleed',
            title: 'Blinding Lights',
            artist: 'The Weeknd',
            durationMs: 200000,
            source: 'youtube',
            sourceId: 'wknd_01',
          ),
          const Track(
            id: 'yt:dirty_remix',
            title: 'Softly (DJ Remix)',
            artist: 'Karan Aujla',
            durationMs: 200000,
            source: 'youtube',
            sourceId: 'drt_01',
          ),
          for (var i = 1; i <= 10; i++)
            Track(
              id: 'yt:pun_r1_$i',
              title: 'G.O.A.T. Hit $i',
              artist: switch (i) {
                1 => 'Diljit Dosanjh',
                2 => 'Karan Aujla',
                3 => 'Shubh',
                4 => 'AP Dhillon',
                5 => 'Harrdy Sandhu',
                6 => 'Ammy Virk',
                7 => 'Jass Manak',
                8 => 'Arjan Dhillon',
                9 => 'Gippy Grewal',
                _ => 'B Praak',
              },
              durationMs: 185000,
              source: 'youtube',
              sourceId: 'pun_r1_$i',
            ),
        ],
        continuationToken: 'page_2',
      );
    }
    return (
      tracks: [
        for (var i = 1; i <= 6; i++)
          Track(
            id: 'yt:hop_${videoId}_$i',
            title: 'Bhangra Wave $videoId $i',
            artist: i.isEven ? 'Sidhu Moose Wala' : 'Diljit Dosanjh',
            durationMs: 195000,
            source: 'youtube',
            sourceId: 'hop_${videoId}_$i',
          ),
      ],
      continuationToken: null,
    );
  }

  @override
  Future<List<Track>> searchStudioAudio(
    String query, {
    int limit = 10,
    CancelToken? cancelToken,
  }) async {
    return [
      for (var i = 1; i <= 8; i++)
        Track(
          id: 'yt:srch_${query.hashCode}_$i',
          title: 'Brown Anthem $i',
          artist: switch (i) {
            1 => 'Guru Randhawa',
            2 => 'Parmish Verma',
            3 => 'Garry Sandhu',
            4 => 'Jordan Sandhu',
            5 => 'Kulwinder Billa',
            6 => 'Satinder Sartaaj',
            7 => 'Ninja',
            _ => 'Tarsem Jassar',
          },
          durationMs: 190000,
          source: 'youtube',
          sourceId: 'srch_${query.hashCode}_$i',
        ),
    ];
  }
}

class _DeepMockJioSaavn extends JioSaavnProvider {
  _DeepMockJioSaavn()
    : super(dio: Dio()..httpClientAdapter = _OfflineAdapter());

  @override
  Future<List<Track>> search(
    String query, {
    int limit = 20,
    CancelToken? cancelToken,
  }) async {
    return [
      for (var i = 1; i <= 6; i++)
        Track(
          id: 'js:pun_q_$i',
          title: 'Patiala Peg Vibe $i',
          artist: switch (i) {
            1 => 'Mankirt Aulakh',
            2 => 'Babbu Maan',
            3 => 'Sunanda Sharma',
            4 => 'Nimrat Khaira',
            5 => 'Ranjit Bawa',
            _ => 'Jazz Dhami',
          },
          durationMs: 188000,
          source: 'jiosaavn',
          sourceId: 'pun_q_$i',
          language: 'punjabi',
        ),
    ];
  }

  @override
  Future<List<Track>> fetchSongRecommendations(
    String songId, {
    int limit = 15,
    CancelToken? cancelToken,
  }) async {
    return [
      for (var i = 1; i <= 4; i++)
        Track(
          id: 'js:rec_${songId}_$i',
          title: 'Jio Punjabi Flow $i',
          artist: i.isEven ? 'AP Dhillon' : 'Shubh',
          durationMs: 178000,
          source: 'jiosaavn',
          sourceId: 'rec_${songId}_$i',
          language: 'punjabi',
        ),
    ];
  }

  @override
  Future<List<Track>> fetchStationRadio(
    String songId, {
    int limit = 20,
    CancelToken? cancelToken,
  }) async => const [];
}

class _NoopProvider implements AudioSourceProvider {
  @override
  String get sourceKey => 'youtube';
  @override
  Future<ResolvedStream?> resolveStream(
    Track track, {
    AudioQualityPreset quality = AudioQualityPreset.high,
    CancelToken? cancelToken,
  }) async => null;
  @override
  Future<List<Track>> search(
    String query, {
    int limit = 20,
    CancelToken? cancelToken,
  }) async => const [];
}

class _MinimalSpyPlayer implements MeloAudioPlayer {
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
  ProcessingState get processingState => ProcessingState.ready;
  @override
  Duration get position => Duration.zero;
  @override
  Duration get bufferedPosition => Duration.zero;
  @override
  Duration? get duration => const Duration(minutes: 3);
  @override
  double get speed => 1.0;
  @override
  int? get androidAudioSessionId => null;
  @override
  Future<Duration?> setResolvedSource(
    ResolvedStream stream, {
    required MediaItem mediaItem,
    Duration initialPosition = Duration.zero,
  }) async => duration;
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
