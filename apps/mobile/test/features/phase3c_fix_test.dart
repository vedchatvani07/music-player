import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mobile/core/recommendations/clean_track_filter.dart';
import 'package:mobile/core/recommendations/radio_service.dart';
import 'package:mobile/core/recommendations/recommendation_engine.dart';
import 'package:mobile/core/services/artwork_upgrade_service.dart';
import 'package:mobile/core/utils/track_normalization.dart';
import 'package:mobile/data/db/app_database.dart';
import 'package:mobile/data/models/track.dart';
import 'package:mobile/data/providers/innertube_provider.dart';
import 'package:mobile/data/providers/jiosaavn_provider.dart';
import 'package:mobile/data/providers/stream_resolver.dart';
import 'package:mobile/data/services/recommendation_service.dart';
import 'package:mobile/widgets/track_artwork.dart';

class _RouteMockAdapter implements HttpClientAdapter {
  _RouteMockAdapter(this.handler);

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

ResponseBody _jsonResponse(Object data, {int statusCode = 200}) {
  return ResponseBody.fromString(
    jsonEncode(data),
    statusCode,
    headers: const {
      Headers.contentTypeHeader: ['application/json; charset=utf-8'],
    },
  );
}

class _SpyRadioInnerTube extends InnerTubeProvider {
  _SpyRadioInnerTube({
    this.mixTracks = const [],
  }) : super(dio: Dio(), verifyStreamBytes: false, fetchVisitorData: false);

  final List<Track> mixTracks;
  int radioMixCalls = 0;

  @override
  Future<List<Track>> searchStudioAudio(
    String query, {
    int limit = 10,
    CancelToken? cancelToken,
  }) async => const [];

  @override
  Future<({List<Track> tracks, String? continuationToken})> fetchRadioMix({
    required String videoId,
    String? playlistId,
    String? continuation,
    CancelToken? cancelToken,
  }) async {
    radioMixCalls++;
    return (tracks: mixTracks, continuationToken: 'next_tok');
  }
}

class _ThrowingSearchStreamResolver extends StreamResolver {
  _ThrowingSearchStreamResolver(AppDatabase db)
    : super(
        downloadsDao: db.downloadsDao,
        tracksDao: db.tracksDao,
        settingsDao: db.settingsDao,
        providers: const [],
      );

  @override
  Future<List<Track>> searchAll(
    String query, {
    int limitPerProvider = 12,
    CancelToken? cancelToken,
  }) {
    throw StateError('Raw artist search fallback must never be invoked by RadioService');
  }
}

void main() {
  group('Phase 3C-Fix — Official Square Album Art Guard', () {
    test('detects and rejects 16:9 i.ytimg.com frames across curated lists, DAO, and ArtworkUpgradeService', () async {
      expect(
        ArtworkUpgradeService.isVideoFrameThumbnail(
          'https://i.ytimg.com/vi/abc123/hqdefault.jpg',
        ),
        isTrue,
      );
      expect(
        ArtworkUpgradeService.isVideoFrameThumbnail(
          'https://img.youtube.com/vi/abc123/maxresdefault.jpg',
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
          'https://lh3.googleusercontent.com/cover=w544-h544-l90-rj',
        ),
        isTrue,
      );

      for (final track in RecommendationService.curatedStarterTracks) {
        expect(
          ArtworkUpgradeService.isVideoFrameThumbnail(track.artworkUrl),
          isFalse,
          reason: 'Starter track ${track.title} must never use 16:9 i.ytimg.com art',
        );
      }
      for (final entry in OnboardingTasteCatalog.artistsByLanguage.entries) {
        for (final artist in entry.value) {
          expect(
            ArtworkUpgradeService.isVideoFrameThumbnail(artist.artworkUrl),
            isFalse,
            reason: 'Onboarding artist ${artist.name} must never use 16:9 i.ytimg.com art',
          );
        }
      }

      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);

      // Drift must refuse persisting 16:9 video frames and preserve square covers.
      const badArtTrack = Track(
        id: 'yt:bad1',
        title: 'Starboy',
        artist: 'The Weeknd',
        durationMs: 230000,
        artworkUrl: 'https://i.ytimg.com/vi/bad1/hqdefault.jpg',
        source: 'youtube',
        sourceId: 'bad1',
      );
      await db.tracksDao.upsertTrack(badArtTrack);
      final readBack = await db.tracksDao.getTrackById('yt:bad1');
      expect(readBack?.artworkUrl, isNull);

      final service = ArtworkUpgradeService(
        dio: Dio()
          ..httpClientAdapter = _RouteMockAdapter((options) async {
            if (options.uri.host.contains('itunes.apple.com')) {
              return _jsonResponse({
                'results': [
                  {
                    'trackName': 'Starboy',
                    'artistName': 'The Weeknd',
                    'artworkUrl100':
                        'https://is1-ssl.mzstatic.com/image/thumb/starboy/100x100bb.jpg',
                  },
                ],
              });
            }
            return _jsonResponse({}, statusCode: 404);
          }),
        tracksDao: db.tracksDao,
      );

      final upgraded = await service.upgradeArtworkForTrack(badArtTrack);
      expect(
        upgraded,
        equals('https://is1-ssl.mzstatic.com/image/thumb/starboy/1200x1200bb.jpg'),
      );
      final afterUpgrade = await db.tracksDao.getTrackById('yt:bad1');
      expect(afterUpgrade?.artworkUrl, equals(upgraded));
    });

    testWidgets('TrackArtwork hides 16:9 i.ytimg.com frame when requireSquareArtwork=true', (tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: TrackArtwork(
              artworkUrl: 'https://i.ytimg.com/vi/xyz/hqdefault.jpg',
              size: 80,
              radius: 12,
              requireSquareArtwork: true,
            ),
          ),
        ),
      );
      expect(find.byType(Image), findsNothing);
      expect(find.byIcon(Icons.music_note_rounded), findsOneWidget);
    });
  });

  group('Phase 3C-Fix — Ultra-Strict Studio Filter & 4-Tier Song Radio', () {
    test('CleanTrackFilter blocks fan/aggregator channels and expanded junk titles while sparing studio Maroon 5', () {
      const fanUploader = Track(
        id: 'yt:u1',
        title: 'Kesariya Full Song',
        artist: 'Prit Patel 3',
        durationMs: 250000,
        artworkUrl: 'https://i.ytimg.com/vi/u1/hqdefault.jpg',
        source: 'youtube',
        sourceId: 'u1',
      );
      const latestChannel = Track(
        id: 'yt:u2',
        title: 'Love Story',
        artist: 'Latest Songs 2025',
        durationMs: 210000,
        artworkUrl: 'https://lh3.googleusercontent.com/l=w544-h544-l90-rj',
        source: 'youtube',
        sourceId: 'u2',
      );
      const unplugged = Track(
        id: 'yt:u3',
        title: 'Tum Hi Ho (Unplugged Concert)',
        artist: 'Arijit Singh',
        durationMs: 230000,
        artworkUrl: 'https://lh3.googleusercontent.com/u=w544-h544-l90-rj',
        source: 'youtube',
        sourceId: 'u3',
      );
      const studioMaroon5 = Track(
        id: 'yt:m5',
        title: 'Payphone',
        artist: 'Maroon 5',
        durationMs: 231000,
        artworkUrl: 'https://lh3.googleusercontent.com/m5=w544-h544-l90-rj',
        source: 'youtube',
        sourceId: 'm5',
      );

      expect(CleanTrackFilter.isStudioCandidate(fanUploader), isFalse);
      expect(CleanTrackFilter.isStudioCandidate(latestChannel), isFalse);
      expect(CleanTrackFilter.isStudioCandidate(unplugged), isFalse);
      expect(CleanTrackFilter.isStudioCandidate(studioMaroon5), isTrue);
    });

    test('InnerTubeProvider.fetchRadioMix drops OMV/UGC/PRIVATELY_OWNED items and keeps ATV only', () async {
      final dio = Dio()
        ..httpClientAdapter = _RouteMockAdapter((options) async {
          return _jsonResponse({
            'contents': {
              'singleColumnMusicWatchNextResultsRenderer': {
                'tabbedRenderer': {
                  'watchNextTabbedResultsRenderer': {
                    'tabs': [
                      {
                        'tabRenderer': {
                          'content': {
                            'musicQueueRenderer': {
                              'content': {
                                'playlistPanelRenderer': {
                                  'contents': [
                                    {
                                      'playlistPanelVideoRenderer': {
                                        'videoId': 'atv_1',
                                        'title': {
                                          'runs': [
                                            {'text': 'After Hours'},
                                          ],
                                        },
                                        'shortBylineText': {
                                          'runs': [
                                            {'text': 'The Weeknd'},
                                          ],
                                        },
                                        'lengthText': {
                                          'runs': [
                                            {'text': '6:01'},
                                          ],
                                        },
                                        'thumbnail': {
                                          'thumbnails': [
                                            {
                                              'url':
                                                  'https://lh3.googleusercontent.com/atv1=w120-h120-l90-rj',
                                            },
                                          ],
                                        },
                                        'navigationEndpoint': {
                                          'watchEndpoint': {
                                            'watchEndpointMusicSupportedConfigs': {
                                              'watchEndpointMusicConfig': {
                                                'musicVideoType':
                                                    'MUSIC_VIDEO_TYPE_ATV',
                                              },
                                            },
                                          },
                                        },
                                      },
                                    },
                                    {
                                      'playlistPanelVideoRenderer': {
                                        'videoId': 'omv_2',
                                        'title': {
                                          'runs': [
                                            {'text': 'After Hours Music Video'},
                                          ],
                                        },
                                        'shortBylineText': {
                                          'runs': [
                                            {'text': 'The Weeknd'},
                                          ],
                                        },
                                        'lengthText': {
                                          'runs': [
                                            {'text': '6:01'},
                                          ],
                                        },
                                        'navigationEndpoint': {
                                          'watchEndpoint': {
                                            'watchEndpointMusicSupportedConfigs': {
                                              'watchEndpointMusicConfig': {
                                                'musicVideoType':
                                                    'MUSIC_VIDEO_TYPE_OMV',
                                              },
                                            },
                                          },
                                        },
                                      },
                                    },
                                    {
                                      'playlistPanelVideoRenderer': {
                                        'videoId': 'ugc_3',
                                        'title': {
                                          'runs': [
                                            {'text': 'Fan Reaction Clip'},
                                          ],
                                        },
                                        'shortBylineText': {
                                          'runs': [
                                            {'text': 'Prit Patel 3'},
                                          ],
                                        },
                                        'navigationEndpoint': {
                                          'watchEndpoint': {
                                            'watchEndpointMusicSupportedConfigs': {
                                              'watchEndpointMusicConfig': {
                                                'musicVideoType':
                                                    'MUSIC_VIDEO_TYPE_UGC',
                                              },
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
                        },
                      },
                    ],
                  },
                },
              },
            },
          });
        });

      final provider = InnerTubeProvider(
        dio: dio,
        verifyStreamBytes: false,
        fetchVisitorData: false,
      );
      final res = await provider.fetchRadioMix(videoId: 'seed1');
      expect(res.tracks.length, equals(1));
      expect(res.tracks.single.sourceId, equals('atv_1'));
      expect(
        res.tracks.single.artworkUrl,
        equals('https://lh3.googleusercontent.com/atv1=w544-h544-l90-rj'),
      );
    });

    test('RadioService uses JioSaavn & Deezer tiers + co-listening fallback without ever calling raw artist search', () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final engine = RecommendationEngine(db: db, libraryDao: db.libraryDao);
      addTearDown(engine.dispose);

      const seedTrack = Track(
        id: 'sp:seed_hindi',
        title: 'Kesariya',
        artist: 'Arijit Singh',
        durationMs: 268000,
        artworkUrl: 'https://lh3.googleusercontent.com/seed=w544-h544-l90-rj',
        source: 'youtube',
        sourceId: 'seed_hindi',
      );

      final spyYt = _SpyRadioInnerTube(
        mixTracks: const [
          Track(
            id: 'yt:m1',
            title: 'Shayad',
            artist: 'Pritam',
            durationMs: 247000,
            artworkUrl: 'https://lh3.googleusercontent.com/m1=w544-h544-l90-rj',
            source: 'youtube',
            sourceId: 'm1',
          ),
        ],
      );

      final jioDio = Dio()
        ..httpClientAdapter = _RouteMockAdapter((options) async {
          final call = options.queryParameters['__call'] as String? ?? '';
          if (call == 'search.getResults') {
            return _jsonResponse({
              'results': [
                {
                  'id': 'js_seed_1',
                  'title': 'Kesariya',
                  'subtitle': 'Arijit Singh',
                  'image': 'https://c.saavncdn.com/111/k-150x150.jpg',
                  'more_info': {'duration': '268'},
                },
              ],
            });
          }
          if (call == 'reco.getreco') {
            return _jsonResponse([
              {
                'id': 'js_rec_1',
                'title': 'Apna Bana Le',
                'subtitle': 'Sachin-Jigar',
                'image': 'https://c.saavncdn.com/222/a-150x150.jpg',
                'more_info': {'duration': '261'},
              },
              {
                'id': 'js_rec_2',
                'title': 'Agar Tum Saath Ho',
                'subtitle': 'Alka Yagnik',
                'image': 'https://c.saavncdn.com/333/t-150x150.jpg',
                'more_info': {'duration': '341'},
              },
            ]);
          }
          if (call == 'webradio.createEntityStation') {
            return _jsonResponse({'stationid': 'st_hindi_1'});
          }
          if (call == 'webradio.getSong') {
            return _jsonResponse({
              '0': {
                'song': {
                  'id': 'js_st_1',
                  'title': 'Kalank',
                  'subtitle': 'Arijit Singh',
                  'image': 'https://c.saavncdn.com/444/kal-150x150.jpg',
                  'more_info': {'duration': '311'},
                },
              },
            });
          }
          return _jsonResponse({}, statusCode: 404);
        });

      final deezerDio = Dio()
        ..httpClientAdapter = _RouteMockAdapter((options) async {
          if (options.uri.path.contains('/search/track')) {
            return _jsonResponse({
              'data': [
                {
                  'id': 99,
                  'title': 'Kesariya',
                  'artist': {'id': 404, 'name': 'Arijit Singh'},
                },
              ],
            });
          }
          if (options.uri.path.contains('/artist/404/radio')) {
            return _jsonResponse({
              'data': [
                {
                  'id': 501,
                  'title': 'Hawayein',
                  'duration': 290,
                  'artist': {'name': 'Pritam'},
                  'album': {
                    'title': 'Jab Harry Met Sejal',
                    'cover_xl': 'https://cdn-images.dzcdn.net/images/cover/h/1000x1000.jpg',
                  },
                },
              ],
            });
          }
          return _jsonResponse({'data': []});
        });

      final service = RadioService(
        innerTube: spyYt,
        jioSaavn: JioSaavnProvider(dio: jioDio),
        dio: deezerDio,
        streamResolver: _ThrowingSearchStreamResolver(db),
        libraryDao: db.libraryDao,
        engine: engine,
      );

      final result = await service.startRadioMix(seedTrack, limit: 12);
      expect(spyYt.radioMixCalls, equals(1));
      final titles = result.tracks.map((t) => t.title).toSet();
      expect(titles, containsAll(['Shayad', 'Apna Bana Le', 'Agar Tum Saath Ho', 'Kalank', 'Hawayein']));
    });
  });

  group('Phase 3C-Fix — Zero-Clone Home, Thresholded Favorite Artists & Co-Listening Graph', () {
    test('Cold start has EMPTY recentlyPlayed and zero cross-shelf clones; 1 play does NOT qualify Favorite Artists', () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final engine = RecommendationEngine(db: db, libraryDao: db.libraryDao);
      addTearDown(engine.dispose);
      final resolver = StreamResolver(
        downloadsDao: db.downloadsDao,
        tracksDao: db.tracksDao,
        settingsDao: db.settingsDao,
        providers: const [],
      );
      final rec = RecommendationService(
        libraryDao: db.libraryDao,
        streamResolver: resolver,
        engine: engine,
        discoveryFetcher: (_, _) async => const [
          Track(
            id: 'yt:d1',
            title: 'Save Your Tears',
            artist: 'The Weeknd',
            durationMs: 215000,
            artworkUrl: 'https://lh3.googleusercontent.com/d1=w544-h544-l90-rj',
            source: 'youtube',
            sourceId: 'd1',
          ),
          Track(
            id: 'yt:d2',
            title: 'Levitating',
            artist: 'Dua Lipa',
            durationMs: 203000,
            artworkUrl: 'https://lh3.googleusercontent.com/d2=w544-h544-l90-rj',
            source: 'youtube',
            sourceId: 'd2',
          ),
          Track(
            id: 'yt:d3',
            title: 'Channa Mereya',
            artist: 'Arijit Singh',
            durationMs: 289000,
            artworkUrl: 'https://lh3.googleusercontent.com/d3=w544-h544-l90-rj',
            source: 'youtube',
            sourceId: 'd3',
          ),
        ],
      );

      // 1. Brand new cold start: Recently Played is strictly empty!
      final coldFeed = await rec.buildHomeFeed(allowNetwork: true);
      expect(coldFeed.recentlyPlayed, isEmpty);
      expect(coldFeed.quickPicks, isNotEmpty);

      // Verify zero duplicate normalizedTrackKeys across ALL Home shelves.
      void assertZeroClones(HomeFeedData feed) {
        final seen = <String>{};
        final all = <Track>[
          ...feed.recentlyPlayed,
          ...feed.quickPicks,
          ...feed.heavyRotation,
          ...feed.quickResume,
          ...feed.topPicks,
          ...feed.freshFinds,
          for (final s in feed.artistShelves) ...s.tracks,
        ];
        for (final t in all) {
          final k = normalizedTrackKey(t);
          expect(
            seen.add(k),
            isTrue,
            reason: 'Track "${t.title}" duplicated across Home shelves',
          );
        }
      }

      assertZeroClones(coldFeed);

      // 2. Single play (1 completed play) NEVER qualifies an artist into Favorite Artists
      const singlePlayTrack = Track(
        id: 'yt:one_off',
        title: 'One Hit Song',
        artist: 'One Time Artist',
        durationMs: 200000,
        artworkUrl: 'https://lh3.googleusercontent.com/one=w544-h544-l90-rj',
        source: 'youtube',
        sourceId: 'one_off',
      );
      await engine.recordPlaybackEngagement(
        singlePlayTrack,
        playedMs: 195000,
        durationMs: 200000,
        timestamp: DateTime(2026, 12, 12, 12, 0),
      );
      expect(await engine.getQualifiedFavoriteArtists(), isEmpty);

      // 3. >= 3 completed plays across >= 2 distinct calendar days qualifies The Weeknd!
      const weekndTrack = Track(
        id: 'yt:wk1',
        title: 'After Hours',
        artist: 'The Weeknd',
        durationMs: 360000,
        artworkUrl: 'https://lh3.googleusercontent.com/wk=w544-h544-l90-rj',
        source: 'youtube',
        sourceId: 'wk1',
      );
      await engine.recordPlaybackEngagement(
        weekndTrack,
        playedMs: 350000,
        durationMs: 360000,
        timestamp: DateTime(2026, 12, 11, 20, 0),
      );
      await engine.recordPlaybackEngagement(
        weekndTrack,
        playedMs: 350000,
        durationMs: 360000,
        timestamp: DateTime(2026, 12, 12, 10, 0),
      );
      await engine.recordPlaybackEngagement(
        weekndTrack,
        playedMs: 350000,
        durationMs: 360000,
        timestamp: DateTime(2026, 12, 12, 14, 0),
      );

      final qualified = await engine.getQualifiedFavoriteArtists();
      expect(qualified.map((a) => a.canonicalKey), equals(['weeknd']));

      // Verify history + non-cloning after playing
      await db.tracksDao.upsertTracks([singlePlayTrack, weekndTrack]);
      await db.libraryDao.recordHistory(trackId: singlePlayTrack.id, playedDurationMs: 195000);
      await db.libraryDao.recordHistory(trackId: weekndTrack.id, playedDurationMs: 350000);
      await db.libraryDao.recordHistory(trackId: weekndTrack.id, playedDurationMs: 350000);

      rec.invalidateCache();
      final warmFeed = await rec.buildHomeFeed(allowNetwork: true);
      expect(warmFeed.recentlyPlayed, isNotEmpty);
      assertZeroClones(warmFeed);
    });

    test('Co-listening graph links consecutive completed tracks and weakens on quick skip; signal weights updated', () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final engine = RecommendationEngine(db: db, libraryDao: db.libraryDao);
      addTearDown(engine.dispose);

      expect(RecommendationEngine.weightQuickSkip, equals(-2.5));
      expect(RecommendationEngine.weightPartialPlay, equals(0.5));
      expect(RecommendationEngine.weightDismissedTrack, equals(-15.0));

      const trackA = Track(
        id: 'yt:a',
        title: 'Midnight City',
        artist: 'M83',
        durationMs: 243000,
        artworkUrl: 'https://lh3.googleusercontent.com/a=w544-h544-l90-rj',
        source: 'youtube',
        sourceId: 'a',
      );
      const trackB = Track(
        id: 'yt:b',
        title: 'Nightcall',
        artist: 'Kavinsky',
        durationMs: 258000,
        artworkUrl: 'https://lh3.googleusercontent.com/b=w544-h544-l90-rj',
        source: 'youtube',
        sourceId: 'b',
      );
      const trackC = Track(
        id: 'yt:c',
        title: 'Loud Dubstep',
        artist: 'Noise Maker',
        durationMs: 200000,
        artworkUrl: 'https://lh3.googleusercontent.com/c=w544-h544-l90-rj',
        source: 'youtube',
        sourceId: 'c',
      );

      final t0 = DateTime(2026, 12, 14, 21, 0);
      await engine.recordPlaybackEngagement(
        trackA,
        playedMs: 240000,
        durationMs: 243000,
        timestamp: t0,
      );
      // Partial play check (50%) -> +0.5
      final partialW = await engine.recordPlaybackEngagement(
        trackC,
        playedMs: 100000,
        durationMs: 200000,
        timestamp: t0.add(const Duration(minutes: 2)),
      );
      expect(partialW, equals(0.5));

      // Complete Track B within 15 minutes of Track A -> links A <-> B
      await engine.recordPlaybackEngagement(
        trackB,
        playedMs: 250000,
        durationMs: 258000,
        timestamp: t0.add(const Duration(minutes: 5)),
      );

      final neighborsA = await engine.getCoListeningNeighbors(trackA);
      expect(neighborsA.map((t) => t.title), contains('Nightcall'));

      // Quick skip Track C right after Track B -> decrements B -> C edge
      final skipW = await engine.recordPlaybackEngagement(
        trackC,
        playedMs: 8000,
        durationMs: 200000,
        timestamp: t0.add(const Duration(minutes: 6)),
      );
      expect(skipW, equals(-2.5));

      final affinityAfterSkip = await engine.getCoListeningAffinityMap(trackB);
      expect(affinityAfterSkip[normalizedTrackKey(trackC)] ?? 0.0, equals(0.0));
      expect(affinityAfterSkip[normalizedTrackKey(trackA)], greaterThan(0.0));
    });
  });
}
