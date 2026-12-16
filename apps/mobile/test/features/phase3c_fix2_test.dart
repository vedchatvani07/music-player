import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mobile/core/recommendations/recommendation_engine.dart';
import 'package:mobile/core/services/artist_portrait_resolver.dart';
import 'package:mobile/core/services/artwork_upgrade_service.dart';
import 'package:mobile/core/utils/track_normalization.dart';
import 'package:mobile/data/db/app_database.dart';
import 'package:mobile/data/models/track.dart';
import 'package:mobile/data/providers/innertube_provider.dart';
import 'package:mobile/data/providers/jiosaavn_provider.dart';
import 'package:mobile/data/providers/stream_resolver.dart';
import 'package:mobile/data/services/recommendation_service.dart';
import 'package:mobile/widgets/track_artwork.dart';

class _Phase3cFix2MockAdapter implements HttpClientAdapter {
  _Phase3cFix2MockAdapter(this.handler);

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

ResponseBody _jsonBody(Object data, {int statusCode = 200}) {
  return ResponseBody.fromString(
    jsonEncode(data),
    statusCode,
    headers: const {
      Headers.contentTypeHeader: ['application/json; charset=utf-8'],
    },
  );
}

Track _studioTrack(
  String id,
  String title,
  String artist, {
  String artHost = 'https://lh3.googleusercontent.com',
}) {
  return Track(
    id: id,
    title: title,
    artist: artist,
    durationMs: 205000,
    artworkUrl: '$artHost/${id.replaceAll(':', '_')}=w544-h544-l90-rj',
    source: id.startsWith('js:') ? 'jiosaavn' : 'youtube',
    sourceId: id.contains(':') ? id.split(':').last : id,
  );
}

void main() {
  group('Phase 3C-Fix2 — Onboarding Taste -> Live Quick Picks & Real User Artists', () {
    test(
      'Selected Onboarding artists & languages drive 12-16 unique Quick Picks, distinct Top Picks, real artists shelf, and randomize on Refresh',
      () async {
        final db = AppDatabase(NativeDatabase.memory());
        addTearDown(db.close);
        final engine = RecommendationEngine(db: db, libraryDao: db.libraryDao);
        addTearDown(engine.dispose);

        await engine.saveTasteProfile(
          languages: ['English', 'Hindi'],
          seedArtists: ['21 Savage', 'Metro Boomin', 'Arijit Singh', 'The Weeknd'],
        );

        final mockDio = Dio()
          ..httpClientAdapter = _Phase3cFix2MockAdapter((options) async {
            final uri = options.uri;
            // Artist portrait lookup (Deezer)
            if (uri.host == 'api.deezer.com' && uri.path == '/search/artist') {
              final q = (uri.queryParameters['q'] ?? '').toString();
              final slug = q.toLowerCase().replaceAll(' ', '_');
              return _jsonBody({
                'data': [
                  {
                    'id': 77,
                    'name': q,
                    'picture_xl':
                        'https://cdn-images.dzcdn.net/images/artist/$slug/1000x1000-000000-80-0-0.jpg',
                  },
                ],
              });
            }
            return _jsonBody({}, statusCode: 404);
          });

        final portraitResolver = ArtistPortraitResolver(db: db, dio: mockDio);
        final resolver = StreamResolver(
          downloadsDao: db.downloadsDao,
          tracksDao: db.tracksDao,
          settingsDao: db.settingsDao,
          providers: const [],
        );

        // Rich 28-track live candidate pool from the user's selected artists & languages.
        final liveCandidates = <Track>[
          for (var i = 1; i <= 7; i++)
            _studioTrack('yt:sav_$i', 'Savage Track $i', '21 Savage'),
          for (var i = 1; i <= 7; i++)
            _studioTrack('yt:met_$i', 'Heroes Track $i', 'Metro Boomin'),
          for (var i = 1; i <= 7; i++)
            _studioTrack('js:arj_$i', 'Soulful Melody $i', 'Arijit Singh'),
          for (var i = 1; i <= 7; i++)
            _studioTrack('yt:wk_$i', 'Afterglow Cut $i', 'The Weeknd'),
        ];

        final rec = RecommendationService(
          libraryDao: db.libraryDao,
          streamResolver: resolver,
          engine: engine,
          portraitResolver: portraitResolver,
          dio: mockDio,
          random: math.Random(42),
          discoveryFetcher: (_, _) async => liveCandidates,
        );

        final feed = await rec.buildHomeFeed(allowNetwork: true);

        // Quick Picks must hold 12-16 unique studio tracks (never 1 track)
        expect(feed.quickPicks.length, inInclusiveRange(12, 16));
        // Top Picks holds distinct non-overlapping tracks (zero clones)
        expect(feed.topPicks.length, inInclusiveRange(6, 10));

        // Zero hardcoded unpicked starter tracks ('Kesariya' / 'Lover' / 'Shape of You' / 'Get Lucky')
        final allVisible = [...feed.quickPicks, ...feed.topPicks];
        final allTitles = allVisible.map((t) => t.title).toSet();
        expect(allTitles, isNot(contains('Kesariya')));
        expect(allTitles, isNot(contains('Lover')));
        expect(allTitles, isNot(contains('Shape of You')));
        expect(allTitles, isNot(contains('Get Lucky')));

        // Zero cross-shelf overlap
        final seenKeys = <String>{};
        for (final t in [...feed.recentlyPlayed, ...feed.quickPicks, ...feed.topPicks, ...feed.freshFinds]) {
          expect(seenKeys.add(normalizedTrackKey(t)), isTrue);
        }

        // Home Artists shelf displays user's chosen artists (isStarter=false), never unchosen starters!
        final artistNames = feed.artists.map((a) => a.name).toSet();
        expect(
          artistNames,
          containsAll(['21 Savage', 'Metro Boomin', 'Arijit Singh', 'The Weeknd']),
        );
        expect(artistNames, isNot(contains('Daft Punk')));
        expect(artistNames, isNot(contains('Diljit Dosanjh')));
        expect(feed.artists.every((a) => !a.isStarter), isTrue);
        expect(
          feed.artists.every(
            (a) => ArtworkUpgradeService.isOfficialSquareArtwork(a.artworkUrl),
          ),
          isTrue,
        );

        // Refresh randomizes Quick Picks ordering across user's artists
        final firstOrder = feed.quickPicks.map((t) => t.id).toList();
        rec.invalidateCache();
        final refreshed = await rec.buildHomeFeed(forceRefresh: true, allowNetwork: true);
        expect(refreshed.quickPicks.length, inInclusiveRange(12, 16));
        final refreshedOrder = refreshed.quickPicks.map((t) => t.id).toList();
        expect(refreshedOrder, isNot(equals(firstOrder)));
      },
    );

    test(
      'Multi-source _fetchCandidatesForSeeds combines YT studio audio, JioSaavn Hindi, and Deezer fallback automatically',
      () async {
        final db = AppDatabase(NativeDatabase.memory());
        addTearDown(db.close);
        final engine = RecommendationEngine(db: db, libraryDao: db.libraryDao);
        addTearDown(engine.dispose);
        await engine.saveTasteProfile(
          languages: ['Hindi'],
          seedArtists: ['Metro Boomin', 'Arijit Singh'],
        );

        final yt = _StubInnerTube([
          _studioTrack('yt:mb1', 'Superhero', 'Metro Boomin'),
        ]);
        final jioDio = Dio()
          ..httpClientAdapter = _Phase3cFix2MockAdapter((options) async {
            if (options.queryParameters['__call'] == 'search.getResults') {
              return _jsonBody({
                'results': [
                  {
                    'id': 'js_a1',
                    'title': 'Tum Hi Ho',
                    'subtitle': 'Arijit Singh',
                    'image': 'https://c.saavncdn.com/101/t-150x150.jpg',
                    'more_info': {'duration': '262'},
                  },
                ],
              });
            }
            return _jsonBody({});
          });

        final deezerDio = Dio()
          ..httpClientAdapter = _Phase3cFix2MockAdapter((options) async {
            if (options.uri.path == '/search/artist') {
              return _jsonBody({
                'data': [
                  {
                    'id': 900,
                    'name': 'Metro Boomin',
                    'picture_xl': 'https://cdn-images.dzcdn.net/images/artist/mb/1000x1000.jpg',
                  },
                ],
              });
            }
            if (options.uri.path == '/artist/900/top') {
              return _jsonBody({
                'data': [
                  for (var i = 1; i <= 8; i++)
                    {
                      'id': 3000 + i,
                      'title': 'Metro Deep Cut $i',
                      'duration': 200,
                      'artist': {'name': 'Metro Boomin'},
                      'album': {
                        'title': 'Not All Heroes',
                        'cover_xl': 'https://cdn-images.dzcdn.net/images/cover/mb$i/1000x1000.jpg',
                      },
                    },
                ],
              });
            }
            return _jsonBody({'data': []});
          });

        final resolver = StreamResolver(
          downloadsDao: db.downloadsDao,
          tracksDao: db.tracksDao,
          settingsDao: db.settingsDao,
          providers: [yt, JioSaavnProvider(dio: jioDio)],
        );

        final rec = RecommendationService(
          libraryDao: db.libraryDao,
          streamResolver: resolver,
          engine: engine,
          dio: deezerDio,
        );

        final feed = await rec.buildHomeFeed(allowNetwork: true);
        final allTitles = [...feed.quickPicks, ...feed.topPicks].map((t) => t.title).toSet();
        expect(allTitles, contains('Superhero'));
        expect(allTitles, contains('Tum Hi Ho'));
        expect(allTitles, contains('Metro Deep Cut 1'));
      },
    );
  });

  group('Phase 3C-Fix2 — ArtistPortraitResolver & Artwork Whitelist', () {
    test('whitelists square artist & album CDNs while continuing to reject 16:9 i.ytimg.com stills', () {
      expect(
        ArtworkUpgradeService.isOfficialSquareArtwork(
          'https://yt3.ggpht.com/abc=s400-c',
        ),
        isTrue,
      );
      expect(
        ArtworkUpgradeService.isOfficialSquareArtwork(
          'https://yt3.googleusercontent.com/xyz=w400-h400-p-l90-rj',
        ),
        isTrue,
      );
      expect(
        ArtworkUpgradeService.isOfficialSquareArtwork(
          'https://lh3.googleusercontent.com/qrs=w544-h544-l90-rj',
        ),
        isTrue,
      );
      expect(
        ArtworkUpgradeService.isOfficialSquareArtwork(
          'https://cdn-images.dzcdn.net/images/artist/a/1000x1000-000000-80-0-0.jpg',
        ),
        isTrue,
      );
      expect(
        ArtworkUpgradeService.isOfficialSquareArtwork(
          'https://c.saavncdn.com/111/art-500x500.jpg',
        ),
        isTrue,
      );
      expect(
        ArtworkUpgradeService.isOfficialSquareArtwork(
          'https://is1-ssl.mzstatic.com/image/thumb/1000x1000bb.jpg',
        ),
        isTrue,
      );
      expect(
        ArtworkUpgradeService.isOfficialSquareArtwork(
          'https://i.ytimg.com/vi/abc123/hqdefault.jpg',
        ),
        isFalse,
      );
      expect(
        ArtworkUpgradeService.isOfficialSquareArtwork(
          'https://i9.ytimg.com/vi/abc123/mqdefault.jpg',
        ),
        isFalse,
      );
    });

    test('ArtistPortraitResolver falls back YT Music -> Deezer -> JioSaavn and persists in Drift cache', () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);

      var networkHits = 0;
      final dio = Dio()
        ..httpClientAdapter = _Phase3cFix2MockAdapter((options) async {
          networkHits++;
          final uri = options.uri;
          if (uri.host == 'music.youtube.com') {
            final q = (options.data as Map)['query'] as String? ?? '';
            if (q == '21 Savage') {
              return _jsonBody({
                'contents': {
                  'tabbedSearchResultsRenderer': {
                    'tabs': [
                      {
                        'tabRenderer': {
                          'content': {
                            'musicShelfRenderer': {
                              'contents': [
                                {
                                  'musicResponsiveListItemRenderer': {
                                    'flexColumns': [
                                      {
                                        'musicResponsiveListItemFlexColumnRenderer': {
                                          'text': {
                                            'runs': [
                                              {'text': '21 Savage'},
                                            ],
                                          },
                                        },
                                      },
                                    ],
                                    'thumbnail': {
                                      'musicThumbnailRenderer': {
                                        'thumbnail': {
                                          'thumbnails': [
                                            {
                                              'url':
                                                  'https://lh3.googleusercontent.com/21sav=w120-h120-p-l90-rj',
                                            },
                                          ],
                                        },
                                      },
                                    },
                                  },
                                },
                              ],
                            },
                          },
                        },
                      },
                    ],
                  },
                },
              });
            }
            return _jsonBody({});
          }
          if (uri.host == 'api.deezer.com') {
            final q = uri.queryParameters['q'] ?? '';
            if (q == 'Metro Boomin') {
              return _jsonBody({
                'data': [
                  {
                    'name': 'Metro Boomin',
                    'picture_xl': 'https://cdn-images.dzcdn.net/images/artist/mb/1000x1000.jpg',
                  },
                ],
              });
            }
            // Skip blank Deezer silhouette on Arijit Singh so JioSaavn runs!
            return _jsonBody({
              'data': [
                {
                  'name': 'Arijit Singh',
                  'picture_xl': 'https://e-cdns-images.dzcdn.net/images/artist//1000x1000.jpg',
                },
              ],
            });
          }
          if (uri.host == 'www.jiosaavn.com') {
            return _jsonBody({
              'results': [
                {
                  'name': 'Arijit Singh',
                  'image': 'https://c.saavncdn.com/artists/Arijit_Singh_150x150.jpg',
                },
              ],
            });
          }
          return _jsonBody({});
        });

      final portraitResolver = ArtistPortraitResolver(db: db, dio: dio);

      final savage = await portraitResolver.resolvePortrait('21 Savage');
      expect(savage, equals('https://lh3.googleusercontent.com/21sav=w400-h400-p-l90-rj'));

      final metro = await portraitResolver.resolvePortrait('Metro Boomin');
      expect(metro, equals('https://cdn-images.dzcdn.net/images/artist/mb/1000x1000.jpg'));

      final arijit = await portraitResolver.resolvePortrait('Arijit Singh');
      expect(arijit, equals('https://c.saavncdn.com/artists/Arijit_Singh_500x500.jpg'));

      final hitsAfterFirstPass = networkHits;
      // Second lookup uses in-memory cache; fresh instance hits SQLite cache with 0 network calls!
      final freshInstance = ArtistPortraitResolver(db: db, dio: dio);
      expect(await freshInstance.resolvePortrait('21 Savage'), equals(savage));
      expect(await freshInstance.resolvePortrait('Metro Boomin'), equals(metro));
      expect(await freshInstance.resolvePortrait('Arijit Singh'), equals(arijit));
      expect(networkHits, equals(hitsAfterFirstPass));
    });

    testWidgets('Circular TrackArtwork displays clean initials monogram while loading/offline', (tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: TrackArtwork(
              artworkUrl: null,
              size: 88,
              radius: 44,
              isCircular: true,
              requireSquareArtwork: true,
              placeholderText: 'Metro Boomin',
            ),
          ),
        ),
      );
      expect(find.text('MB'), findsOneWidget);
      expect(find.byIcon(Icons.person_rounded), findsNothing);
    });
  });
}

class _StubInnerTube extends InnerTubeProvider {
  _StubInnerTube(this.hits)
    : super(dio: Dio(), verifyStreamBytes: false, fetchVisitorData: false);

  final List<Track> hits;

  @override
  Future<List<Track>> searchStudioAudio(
    String query, {
    int limit = 10,
    CancelToken? cancelToken,
  }) async {
    return hits
        .where((t) => query.toLowerCase().contains(t.artist.toLowerCase()))
        .take(limit)
        .toList(growable: false);
  }
}
