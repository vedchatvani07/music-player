import 'dart:async';
import 'dart:convert';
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
import 'package:mobile/data/integrations/sponsorblock_service.dart';
import 'package:mobile/data/lyrics/lrclib_service.dart';
import 'package:mobile/data/models/download_item.dart';
import 'package:mobile/data/models/lyric_models.dart';
import 'package:mobile/data/models/track.dart';
import 'package:mobile/data/providers/audio_provider.dart';
import 'package:mobile/data/providers/stream_resolver.dart';
import 'package:mobile/data/services/artist_album_service.dart';
import 'package:mobile/data/services/recommendation_service.dart';
import 'package:mobile/data/services/fresh_finds_service.dart';
import 'package:mobile/data/services/new_release_radar_service.dart';
import 'package:mobile/data/services/spotify_import_service.dart';
import 'package:mobile/screens/album_screen.dart';
import 'package:mobile/screens/artist_screen.dart';
import 'package:mobile/screens/search_screen.dart';
import 'package:mobile/theme/oled_theme.dart';
import 'package:shared_preferences/shared_preferences.dart';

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

class _StubHtmlDioAdapter implements HttpClientAdapter {
  @override
  void close({bool force = false}) {}

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    final doc = {
      'props': {
        'pageProps': {
          'state': {
            'data': {
              'entity': {
                'name': 'Late Night Drive',
                'trackList': [
                  {
                    'uri': 'spotify:track:0VjIjW4GlUZAMYd2vXMi3b',
                    'title': 'YouTube Horizon',
                    'subtitle': 'The Weeknd',
                    'duration': 210000,
                  },
                  {
                    'uri': 'spotify:track:2SecondTrack00000000000',
                    'title': 'JioSaavn Pulse',
                    'subtitle': 'The Weeknd',
                    'duration': 205000,
                  },
                ],
              },
            },
          },
        },
      },
    };
    return ResponseBody.fromString(
      '<script id="__NEXT_DATA__" type="application/json">${jsonEncode(doc)}</script>',
      200,
      headers: {
        Headers.contentTypeHeader: ['text/html'],
      },
    );
  }
}

class _BrowseMockAdapter implements HttpClientAdapter {
  @override
  void close({bool force = false}) {}

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    final data = options.data is Map ? options.data as Map : const {};
    final browseId = data['browseId'] as String?;

    Map<String, dynamic> payload;
    if (browseId == 'UCweeknd_test') {
      payload = {
        'header': {
          'musicImmersiveHeaderRenderer': {
            'title': {
              'runs': [
                {'text': 'The Weeknd'},
              ],
            },
            'thumbnail': {
              'musicThumbnailRenderer': {
                'thumbnail': {
                  'thumbnails': [
                    {'url': '//lh3.googleusercontent.com/artist_wk=s120', 'width': 120},
                  ],
                },
              },
            },
          },
        },
        'contents': {
          'musicTwoRowItemRenderer_holder': [
            {
              'musicTwoRowItemRenderer': {
                'title': {
                  'runs': [
                    {'text': 'After Hours'},
                  ],
                },
                'subtitle': {
                  'runs': [
                    {'text': 'Album · 2020'},
                  ],
                },
                'thumbnailRenderer': {
                  'musicThumbnailRenderer': {
                    'thumbnail': {
                      'thumbnails': [
                        {
                          'url': '//lh3.googleusercontent.com/afterhours=w120-h120-l90-rj',
                          'width': 120,
                        },
                      ],
                    },
                  },
                },
                'navigationEndpoint': {
                  'browseEndpoint': {'browseId': 'MPREb_after_hours'},
                },
              },
            },
            {
              'musicTwoRowItemRenderer': {
                'title': {
                  'runs': [
                    {'text': 'Starboy'},
                  ],
                },
                'subtitle': {
                  'runs': [
                    {'text': 'Album · 2016'},
                  ],
                },
                'navigationEndpoint': {
                  'browseEndpoint': {'browseId': 'MPREb_starboy_no_thumb'},
                },
              },
            },
          ],
        },
      };
    } else if (browseId == 'MPREb_after_hours') {
      payload = {
        'header': {
          'musicDetailHeaderRenderer': {
            'title': {
              'runs': [
                {'text': 'After Hours'},
              ],
            },
            'subtitle': {
              'runs': [
                {'text': 'Album'},
                {'text': '2020'},
              ],
            },
          },
        },
        'contents': {
          'items': [
            {
              'musicResponsiveListItemRenderer': {
                'playlistItemData': {'videoId': 'ah_track_1'},
                'flexColumns': [
                  {
                    'musicResponsiveListItemFlexColumnRenderer': {
                      'text': {
                        'runs': [
                          {'text': 'Alone Again'},
                        ],
                      },
                    },
                  },
                ],
              },
            },
          ],
        },
      };
    } else {
      payload = const <String, dynamic>{};
    }

    return ResponseBody.fromString(
      jsonEncode(payload),
      200,
      headers: {
        Headers.contentTypeHeader: ['application/json'],
      },
    );
  }
}

class _StubSourceProvider implements AudioSourceProvider {
  const _StubSourceProvider(this.sourceKey, this.results);

  @override
  final String sourceKey;
  final List<Track> results;

  @override
  Future<List<Track>> search(
    String query, {
    int limit = 20,
    CancelToken? cancelToken,
  }) async => results;

  @override
  Future<ResolvedStream?> resolveStream(
    Track track, {
    required AudioQualityPreset quality,
    CancelToken? cancelToken,
  }) async => null;
}

class _FakeArtistAlbumService extends ArtistAlbumService {
  _FakeArtistAlbumService({required super.streamResolver}) : super(dio: Dio());

  @override
  Future<RichSearchResult> searchArtistsAndAlbums(
    String query, {
    CancelToken? cancelToken,
  }) async {
    return const RichSearchResult(
      artists: [
        ArtistSearchHit(
          id: 'artist_weeknd',
          name: 'The Weeknd',
          artworkUrl: 'https://img.example/weeknd.jpg',
        ),
        ArtistSearchHit(id: 'artist_weeknd_topic', name: 'The Weeknd - Topic'),
        ArtistSearchHit(id: 'artist_weekend_clone', name: 'Weekend'),
      ],
      albums: [
        AlbumSearchHit(
          id: 'album_after_hours',
          title: 'After Hours',
          artist: 'The Weeknd',
          year: '2020',
          artworkUrl: 'https://img.example/after_hours.jpg',
        ),
      ],
    );
  }

  @override
  Future<ArtistBrowseData> fetchArtist({
    required String artistIdOrName,
    String? displayNameHint,
    String? artworkHint,
    CancelToken? cancelToken,
  }) async {
    return const ArtistBrowseData(
      id: 'artist_weeknd',
      name: 'The Weeknd',
      subtitle: 'Artist',
      topSongs: [
        Track(
          id: 'yt:top_1',
          title: 'Blinding Lights',
          artist: 'The Weeknd',
          durationMs: 200000,
          source: 'youtube',
          sourceId: 'top_1',
        ),
      ],
      albums: [
        AlbumSearchHit(
          id: 'album_after_hours',
          title: 'After Hours',
          artist: 'The Weeknd',
          year: '2020',
        ),
      ],
    );
  }

  @override
  Future<AlbumBrowseData> fetchAlbum({
    required String albumIdOrKey,
    String? titleHint,
    String? artistHint,
    String? artworkHint,
    CancelToken? cancelToken,
  }) async {
    return const AlbumBrowseData(
      id: 'album_after_hours',
      title: 'After Hours',
      artist: 'The Weeknd',
      artistId: 'artist_weeknd',
      year: '2020',
      tracks: [
        Track(
          id: 'yt:alb_1',
          title: 'Alone Again',
          artist: 'The Weeknd',
          album: 'After Hours',
          durationMs: 250000,
          source: 'youtube',
          sourceId: 'alb_1',
        ),
        Track(
          id: 'yt:alb_2',
          title: 'Too Late',
          artist: 'The Weeknd',
          album: 'After Hours',
          durationMs: 239000,
          source: 'youtube',
          sourceId: 'alb_2',
        ),
      ],
    );
  }
}

void main() {
  late AppDatabase db;
  late Directory tempRoot;
  late Directory docsRoot;
  late AudioTelemetry telemetry;
  late StreamResolver resolver;
  late _SpyHandler handler;
  late CacheManager cache;

  setUp(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues(<String, Object>{});
    db = AppDatabase(NativeDatabase.memory());
    final dio = Dio();
    tempRoot = await Directory.systemTemp.createTemp('melo_search_temp_');
    docsRoot = await Directory.systemTemp.createTemp('melo_search_docs_');
    resolver = StreamResolver(
      downloadsDao: db.downloadsDao,
      tracksDao: db.tracksDao,
      settingsDao: db.settingsDao,
      providers: const [
        _StubSourceProvider('youtube', [
          Track(
            id: 'yt:s1',
            title: 'YouTube Horizon',
            artist: 'The Weeknd',
            durationMs: 210000,
            source: 'youtube',
            sourceId: 's1',
          ),
        ]),
        _StubSourceProvider('jiosaavn', [
          Track(
            id: 'js:s2',
            title: 'JioSaavn Pulse',
            artist: 'The Weeknd',
            durationMs: 205000,
            source: 'jiosaavn',
            sourceId: 's2',
          ),
        ]),
        _StubSourceProvider('soundcloud', [
          Track(
            id: 'sc:s3',
            title: 'SoundCloud Echo',
            artist: 'The Weeknd',
            durationMs: 195000,
            source: 'soundcloud',
            sourceId: 's3',
          ),
        ]),
      ],
    );
    final lrclib = LrclibService(dio: dio, lyricsDao: db.lyricsDao);
    cache = CacheManager(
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
      channel: const EventChannel('com.melo.mobile/search_test_telemetry'),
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
      artistAlbumServiceProvider.overrideWithValue(
        _FakeArtistAlbumService(streamResolver: resolver),
      ),
      spotifyImportServiceProvider.overrideWithValue(
        SpotifyImportService(
          dio: Dio()..httpClientAdapter = _StubHtmlDioAdapter(),
          tracksDao: db.tracksDao,
          libraryDao: db.libraryDao,
          streamResolver: resolver,
        ),
      ),
      recommendationServiceProvider.overrideWithValue(
        RecommendationService(
          libraryDao: db.libraryDao,
          streamResolver: resolver,
          discoveryFetcher: (_, _) async => const [],
        ),
      ),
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
    ];
  }

  testWidgets('SearchScreen filters by category chips (All/Songs/Artists/Albums), saves Recent Searches, and auto-opens SpotifyImportSheet on paste', (
    tester,
  ) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: buildOverrides(),
        child: const MeloApp(),
      ),
    );
    await tester.pumpAndSettle();

    // Open Search tab
    await tester.tap(find.text('Search').last);
    await tester.pumpAndSettle();

    // Submit query
    await tester.enterText(find.byType(TextField), 'weeknd');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();

    // Category filter pills appear
    expect(find.text('All'), findsOneWidget);
    expect(find.text('Songs'), findsWidgets);
    expect(find.text('Artists'), findsWidgets);
    expect(find.text('Albums'), findsWidgets);

    // Default 'All' shows Artists, Albums, and all Songs (scroll vertical list so lower songs render)
    final searchScroll = find
        .descendant(
          of: find.byType(SearchScreen),
          matching: find.byWidgetPredicate(
            (w) => w is Scrollable && w.axisDirection == AxisDirection.down,
          ),
        )
        .first;
    expect(find.text('YouTube Horizon'), findsOneWidget);
    await tester.scrollUntilVisible(
      find.text('SoundCloud Echo'),
      160,
      scrollable: searchScroll,
    );
    expect(find.text('JioSaavn Pulse'), findsOneWidget);
    expect(find.text('SoundCloud Echo'), findsOneWidget);

    // Filter chip: Songs -> hides Artists/Albums cards while keeping all songs visible
    await tester.tap(find.text('Songs').first);
    await tester.pumpAndSettle();
    expect(find.text('YouTube Horizon'), findsOneWidget);
    expect(find.text('JioSaavn Pulse'), findsOneWidget);
    expect(find.text('Album · The Weeknd'), findsNothing);

    // Filter chip: Artists -> shows deduplicated Artist tile, hides Songs & Albums
    await tester.tap(find.text('Artists').first);
    await tester.pumpAndSettle();
    expect(find.text('Artist'), findsOneWidget);
    expect(find.text('The Weeknd'), findsOneWidget);
    expect(find.text('YouTube Horizon'), findsNothing);

    // Filter chip: Albums -> shows 2-column Albums grid, hides Songs & Artists
    await tester.tap(find.text('Albums').first);
    await tester.pumpAndSettle();
    expect(find.text('After Hours'), findsOneWidget);
    expect(find.text('The Weeknd · 2020'), findsOneWidget);
    expect(find.text('YouTube Horizon'), findsNothing);
    expect(find.text('Artist'), findsNothing);

    // Clear search -> Recent Searches displays 'weeknd'
    await tester.tap(find.byIcon(Icons.close_rounded).first);
    await tester.pumpAndSettle();
    expect(find.text('Recent Searches'), findsOneWidget);
    expect(find.text('weeknd'), findsOneWidget);

    // Pasting a Spotify link automatically opens SpotifyImportSheet and imports
    await tester.enterText(
      find.byType(TextField),
      'https://open.spotify.com/playlist/37i9dQZF1DXcBWIGoYBM5M',
    );
    await tester.pumpAndSettle();
    expect(find.text('Paste a public playlist, album, or track link'), findsOneWidget);
    for (var i = 0; i < 8; i++) {
      if (find.text('Open Playlist').evaluate().isNotEmpty) break;
      await tester.pump();
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump(const Duration(milliseconds: 60));
    }
    expect(find.text('Open Playlist'), findsOneWidget);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 1));
  });

  test('ArtistAlbumService extracts thumbnailRenderer album covers, upgrades protocol/size, and resolves missing covers via fallback', () async {
    final browseDio = Dio()
      ..httpClientAdapter = _BrowseMockAdapter();
    final service = ArtistAlbumService(
      dio: browseDio,
      streamResolver: StreamResolver(
        downloadsDao: db.downloadsDao,
        tracksDao: db.tracksDao,
        settingsDao: db.settingsDao,
        providers: const [
          _StubSourceProvider('youtube', [
            Track(
              id: 'yt:sb1',
              title: 'Starboy',
              artist: 'The Weeknd',
              album: 'Starboy',
              artworkUrl: 'https://img.example/starboy_fallback.jpg',
              durationMs: 230000,
              source: 'youtube',
              sourceId: 'sb1',
            ),
          ]),
        ],
      ),
    );

    final artistData = await service.fetchArtist(
      artistIdOrName: 'UCweeknd_test',
      displayNameHint: 'The Weeknd',
    );

    expect(artistData.albums.length, 2);
    expect(
      artistData.albums.first.artworkUrl,
      'https://lh3.googleusercontent.com/afterhours=w544-h544-l90-rj',
    );
    expect(
      artistData.albums.last.artworkUrl,
      'https://img.example/starboy_fallback.jpg',
    );

    final albumData = await service.fetchAlbum(
      albumIdOrKey: 'MPREb_after_hours',
      titleHint: 'After Hours',
      artistHint: 'The Weeknd',
    );
    expect(
      albumData.artworkUrl,
      'https://lh3.googleusercontent.com/afterhours=w544-h544-l90-rj',
    );
  });

  testWidgets('ArtistScreen and AlbumScreen render headers, action buttons, and tracks cleanly', (
    tester,
  ) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: buildOverrides(),
        child: MaterialApp(
          theme: OledTheme.darkTheme,
          home: const ArtistScreen(
            artistId: 'artist_weeknd',
            artistName: 'The Weeknd',
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Artist'), findsOneWidget);
    expect(find.text('The Weeknd'), findsWidgets);
    expect(find.text('Top Songs'), findsOneWidget);
    expect(find.text('Blinding Lights'), findsOneWidget);
    expect(find.text('Albums & Singles'), findsOneWidget);
    expect(find.text('After Hours'), findsOneWidget);

    await tester.tap(find.text('Play').first);
    await tester.pump();
    expect(handler.queuedCalls.length, 1);

    // Switch to AlbumScreen
    await tester.pumpWidget(
      ProviderScope(
        overrides: buildOverrides(),
        child: MaterialApp(
          theme: OledTheme.darkTheme,
          home: const AlbumScreen(
            albumId: 'album_after_hours',
            albumTitle: 'After Hours',
            artistName: 'The Weeknd',
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Album'), findsOneWidget);
    expect(find.text('After Hours'), findsOneWidget);
    expect(find.text('Download Album'), findsOneWidget);
    expect(find.text('Alone Again'), findsOneWidget);
    expect(find.text('Too Late'), findsOneWidget);

    await tester.tap(find.text('Shuffle').first);
    await tester.pump();
    expect(handler.queuedCalls.length, 2);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 1));
  });

  testWidgets('ArtistScreen Like button persists to liked_artists DB and renders Top 15 songs across 3 horizontal 5-row pages', (
    tester,
  ) async {
    final top15Service = _Top15ArtistAlbumService(streamResolver: resolver);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          ...buildOverrides(),
          artistAlbumServiceProvider.overrideWithValue(top15Service),
        ],
        child: MaterialApp(
          theme: OledTheme.darkTheme,
          home: const ArtistScreen(
            artistId: 'artist_weeknd',
            artistName: 'The Weeknd',
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // Like/Following button starts as "Like" and flips to "Liked" in DB
    final likeBtn = find.byKey(const Key('artist_like_button'));
    expect(likeBtn, findsOneWidget);
    expect(find.text('Like'), findsOneWidget);

    await tester.tap(likeBtn);
    await tester.pumpAndSettle();
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.text('Liked'), findsOneWidget);

    final likedInDb = await db.libraryDao.getFavoriteArtists();
    expect(likedInDb.length, 1);
    expect(likedInDb.first.artistName, 'The Weeknd');

    // Horizontal PageView renders page 1 (tracks 1..5), page 2 (tracks 6..10), page 3 (tracks 11..15)
    final pager = find.byKey(const Key('artist_top_songs_pager'));
    expect(pager, findsOneWidget);
    expect(find.byKey(const Key('artist_top_songs_dots')), findsOneWidget);
    expect(find.text('Top Hit 1'), findsOneWidget);
    expect(find.text('Top Hit 5'), findsOneWidget);

    await tester.drag(pager, const Offset(-380, 0));
    await tester.pumpAndSettle();
    expect(find.text('Top Hit 6'), findsOneWidget);

    await tester.drag(pager, const Offset(-380, 0));
    await tester.pumpAndSettle();
    expect(find.text('Top Hit 11'), findsOneWidget);
    expect(find.text('Top Hit 15'), findsOneWidget);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 1));
  });
}

class _Top15ArtistAlbumService extends ArtistAlbumService {
  _Top15ArtistAlbumService({required super.streamResolver}) : super(dio: Dio());

  @override
  Future<ArtistBrowseData> fetchArtist({
    required String artistIdOrName,
    String? displayNameHint,
    String? artworkHint,
    CancelToken? cancelToken,
  }) async {
    return ArtistBrowseData(
      id: 'artist_weeknd',
      name: 'The Weeknd',
      subtitle: 'Artist',
      topSongs: [
        for (var i = 1; i <= 15; i++)
          Track(
            id: 'yt:top15_$i',
            title: 'Top Hit $i',
            artist: 'The Weeknd',
            durationMs: 200000,
            source: 'youtube',
            sourceId: 'top15_$i',
          ),
      ],
      albums: const [],
    );
  }
}
