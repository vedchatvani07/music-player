import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mobile/audio/audio_providers.dart';
import 'package:mobile/data/db/app_database.dart';
import 'package:mobile/data/models/track.dart';
import 'package:mobile/data/providers/audio_provider.dart';
import 'package:mobile/data/providers/stream_resolver.dart';
import 'package:mobile/data/services/playlist_import_service.dart';
import 'package:mobile/data/services/spotify_import_service.dart';
import 'package:mobile/theme/oled_theme.dart';
import 'package:mobile/widgets/spotify_import_sheet.dart';

class _StubProvider implements AudioSourceProvider {
  const _StubProvider(this.tracks);

  final List<Track> tracks;

  @override
  String get sourceKey => 'youtube';

  @override
  Future<List<Track>> search(
    String query, {
    int limit = 20,
    CancelToken? cancelToken,
  }) async {
    final lower = query.toLowerCase();
    return tracks
        .where(
          (t) =>
              lower.contains(t.title.toLowerCase()) ||
              t.title.toLowerCase().contains(lower),
        )
        .toList(growable: false);
  }

  @override
  Future<ResolvedStream?> resolveStream(
    Track track, {
    required AudioQualityPreset quality,
    CancelToken? cancelToken,
  }) async => null;
}

class _MultiSourceMockAdapter implements HttpClientAdapter {
  @override
  void close({bool force = false}) {}

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    final url = options.uri.toString();

    if (url.contains('music.youtube.com/youtubei/v1/browse')) {
      final body = {
        'header': {
          'musicResponsiveHeaderRenderer': {
            'title': {
              'runs': [
                {'text': 'Night Drive YT'},
              ],
            },
          },
        },
        'contents': {
          'twoColumnBrowseResultsRenderer': {
            'secondaryContents': {
              'sectionListRenderer': {
                'contents': [
                  {
                    'musicPlaylistShelfRenderer': {
                      'contents': [
                        {
                          'musicResponsiveListItemRenderer': {
                            'playlistItemData': {'videoId': 'vid_yt_111'},
                            'navigationEndpoint': {
                              'watchEndpoint': {'videoId': 'vid_yt_111'},
                            },
                            'flexColumns': [
                              {
                                'musicResponsiveListItemFlexColumnRenderer': {
                                  'text': {
                                    'runs': [
                                      {'text': 'Midnight Rain'},
                                    ],
                                  },
                                },
                              },
                              {
                                'musicResponsiveListItemFlexColumnRenderer': {
                                  'text': {
                                    'runs': [
                                      {'text': 'Taylor Swift'},
                                    ],
                                  },
                                },
                              },
                            ],
                          },
                        },
                        {
                          'musicResponsiveListItemRenderer': {
                            'playlistItemData': {'videoId': 'vid_yt_222'},
                            'navigationEndpoint': {
                              'watchEndpoint': {'videoId': 'vid_yt_222'},
                            },
                            'flexColumns': [
                              {
                                'musicResponsiveListItemFlexColumnRenderer': {
                                  'text': {
                                    'runs': [
                                      {'text': 'Fresh Synth Song'},
                                    ],
                                  },
                                },
                              },
                              {
                                'musicResponsiveListItemFlexColumnRenderer': {
                                  'text': {
                                    'runs': [
                                      {'text': 'Kavinsky'},
                                    ],
                                  },
                                },
                              },
                            ],
                          },
                        },
                      ],
                    },
                  },
                ],
              },
            },
          },
        },
      };
      return ResponseBody.fromString(
        jsonEncode(body),
        200,
        headers: {
          Headers.contentTypeHeader: ['application/json'],
        },
      );
    }

    if (url.contains('music.apple.com')) {
      final ld = {
        '@type': 'MusicPlaylist',
        'name': 'Apple Essentials',
        'track': [
          {
            'name': 'Blinding Lights',
            'byArtist': {'name': 'The Weeknd'},
            'duration': 'PT3M20S',
          },
        ],
      };
      final html =
          '<html><head><script type="application/ld+json">${jsonEncode(ld)}</script></head></html>';
      return ResponseBody.fromString(
        html,
        200,
        headers: {
          Headers.contentTypeHeader: ['text/html'],
        },
      );
    }

    return ResponseBody.fromString('Not Found', 404);
  }
}

void main() {
  late AppDatabase db;
  late StreamResolver resolver;
  late PlaylistImportService importer;

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    final dio = Dio()..httpClientAdapter = _MultiSourceMockAdapter();
    resolver = StreamResolver(
      downloadsDao: db.downloadsDao,
      tracksDao: db.tracksDao,
      settingsDao: db.settingsDao,
      providers: const [
        _StubProvider([
          Track(
            id: 'yt:bl1',
            title: 'Blinding Lights',
            artist: 'The Weeknd',
            durationMs: 200000,
            source: 'youtube',
            sourceId: 'bl1',
          ),
        ]),
      ],
    );
    final spotify = SpotifyImportService(
      dio: dio,
      tracksDao: db.tracksDao,
      libraryDao: db.libraryDao,
      streamResolver: resolver,
    );
    importer = PlaylistImportService(
      dio: dio,
      tracksDao: db.tracksDao,
      libraryDao: db.libraryDao,
      streamResolver: resolver,
      spotifyImporter: spotify,
    );
  });

  tearDown(() async {
    await db.close();
  });

  test('PlaylistImportService detects YouTube Music, Spotify, and Apple Music URLs', () {
    expect(
      PlaylistImportService.detectSource(
        'https://music.youtube.com/playlist?list=PL1234567890',
      ),
      PlaylistImportSource.youtubeMusic,
    );
    expect(
      PlaylistImportService.detectSource(
        'https://www.youtube.com/watch?v=abcDEF12345&list=PL1234567890',
      ),
      PlaylistImportSource.youtubeMusic,
    );
    expect(
      PlaylistImportService.detectSource(
        'https://open.spotify.com/playlist/37i9dQZF1DXcBWIGoYBM5M',
      ),
      PlaylistImportSource.spotify,
    );
    expect(
      PlaylistImportService.detectSource(
        'https://music.apple.com/us/playlist/today-hits/pl.f4d106fed2bd41149aaacabb233eb5eb',
      ),
      PlaylistImportSource.appleMusic,
    );
    expect(PlaylistImportService.detectSource('random search query'), isNull);
  });

  test('Imports YouTube Music playlist into existing playlist with Add new tracks only deduplication', () async {
    const existingTrack = Track(
      id: 'js:existing_midnight',
      title: 'Midnight Rain',
      artist: 'Taylor Swift',
      durationMs: 174000,
      source: 'jiosaavn',
      sourceId: 'existing_midnight',
    );
    await db.tracksDao.upsertTrack(existingTrack);
    await db.libraryDao.upsertPlaylist(id: 'pl_target', name: 'My Mix');
    await db.libraryDao.addTrackToPlaylist(
      playlistId: 'pl_target',
      trackId: existingTrack.id,
    );

    final outcome = await importer.importFromUrl(
      'https://music.youtube.com/playlist?list=PLnightdrive123',
      targetPlaylistId: 'pl_target',
      addNewOnly: true,
    );

    expect(outcome.addedCount, 1);
    expect(outcome.skippedDuplicatesCount, 1);
    expect(
      outcome.defaultSummary,
      'Added 1 new tracks (1 skipped as duplicates)',
    );

    final finalTracks = await db.libraryDao.getPlaylistTracks('pl_target');
    expect(finalTracks.length, 2);
    expect(finalTracks.first.id, existingTrack.id);
    expect(finalTracks.last.title, 'Fresh Synth Song');
  });

  test('Parses Apple Music JSON-LD playlist and matches tracks into a custom named playlist', () async {
    final outcome = await importer.importFromUrl(
      'https://music.apple.com/us/playlist/pop-hits/pl.123456',
      newPlaylistName: 'Apple Imports',
    );

    expect(outcome.source, PlaylistImportSource.appleMusic);
    expect(outcome.title, 'Apple Imports');
    expect(outcome.tracks.length, 1);
    expect(outcome.tracks.first.id, 'yt:bl1');
  });

  testWidgets('ImportPlaylistSheet shows live source pill, Destination selector, and Add new tracks only toggle', (
    tester,
  ) async {
    await tester.runAsync(() async {
      await db.libraryDao.upsertPlaylist(id: 'pl_existing', name: 'Chill Mix');
    });

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          playlistImportServiceProvider.overrideWithValue(importer),
        ],
        child: MaterialApp(
          theme: OledTheme.darkTheme,
          home: Scaffold(
            body: Builder(
              builder: (context) => Consumer(
                builder: (context, ref, _) {
                  return Center(
                    child: FilledButton(
                      onPressed: () => unawaited(
                        showImportPlaylistSheet(
                          context,
                          ref,
                          targetPlaylistId: 'pl_existing',
                          targetPlaylistName: 'Chill Mix',
                        ),
                      ),
                      child: const Text('Open Import'),
                    ),
                  );
                },
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('Open Import'));
    await tester.pumpAndSettle();

    // Target playlist shows "Add new tracks only" toggle on by default
    expect(find.text('Add new tracks only'), findsOneWidget);

    // Entering an Apple Music URL displays the Apple Music source pill
    await tester.enterText(
      find.byType(TextField).first,
      'https://music.apple.com/us/playlist/chill/pl.1234',
    );
    await tester.pump();
    expect(find.byKey(const Key('import_source_pill')), findsOneWidget);
    expect(find.text('Apple Music'), findsOneWidget);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 50));
  });

  test('Paginates >100 YouTube Music tracks via continuation and merges only new tracks into existing playlist', () async {
    final dio = Dio()..httpClientAdapter = _Paginated120Adapter();
    final resolverPaginated = StreamResolver(
      downloadsDao: db.downloadsDao,
      tracksDao: db.tracksDao,
      settingsDao: db.settingsDao,
      providers: const [],
    );
    final spotifyPaginated = SpotifyImportService(
      dio: dio,
      tracksDao: db.tracksDao,
      libraryDao: db.libraryDao,
      streamResolver: resolverPaginated,
    );
    final paginatedImporter = PlaylistImportService(
      dio: dio,
      tracksDao: db.tracksDao,
      libraryDao: db.libraryDao,
      streamResolver: resolverPaginated,
      spotifyImporter: spotifyPaginated,
    );

    // Seed an existing playlist with the first 100 tracks.
    final seedTracks = [
      for (var i = 0; i < 100; i++)
        Track(
          id: 'yt:pg_vid_$i',
          title: 'Paginated Track $i',
          artist: 'Artist ${i % 10}',
          durationMs: 180000,
          source: 'youtube',
          sourceId: 'pg_vid_$i',
        ),
    ];
    await db.tracksDao.upsertTracks(seedTracks);
    await db.libraryDao.upsertPlaylist(id: 'pl_100', name: '100+ Mix');
    await db.libraryDao.replacePlaylistTracks(
      playlistId: 'pl_100',
      trackIds: seedTracks.map((t) => t.id).toList(growable: false),
    );

    final outcome = await paginatedImporter.importFromUrl(
      'https://music.youtube.com/playlist?list=PLpaginated120',
      targetPlaylistId: 'pl_100',
      addNewOnly: true,
    );

    expect(outcome.totalCount, 120);
    expect(outcome.skippedDuplicatesCount, 100);
    expect(outcome.addedCount, 20);
    final stored = await db.libraryDao.getPlaylistTracks('pl_100');
    expect(stored.length, 120);
  });

  test('Paginates >100 Spotify tracks via next pagination URL', () async {
    final dio = Dio()..httpClientAdapter = _Paginated120Adapter();
    final resolverPaginated = StreamResolver(
      downloadsDao: db.downloadsDao,
      tracksDao: db.tracksDao,
      settingsDao: db.settingsDao,
      providers: const [],
    );
    final spotifyPaginated = SpotifyImportService(
      dio: dio,
      tracksDao: db.tracksDao,
      libraryDao: db.libraryDao,
      streamResolver: resolverPaginated,
    );
    final outcome = await spotifyPaginated.importFromUrl(
      'https://open.spotify.com/playlist/37i9dQZF1DX4JAvHpjipBk',
    );
    expect(outcome.totalCount, 120);
    expect(outcome.tracks.length, 120);
  });
}

class _Paginated120Adapter implements HttpClientAdapter {
  @override
  void close({bool force = false}) {}

  Map<String, dynamic> _ytmRow(int idx) => {
    'musicResponsiveListItemRenderer': {
      'playlistItemData': {'videoId': 'pg_vid_$idx'},
      'navigationEndpoint': {
        'watchEndpoint': {'videoId': 'pg_vid_$idx'},
      },
      'flexColumns': [
        {
          'musicResponsiveListItemFlexColumnRenderer': {
            'text': {
              'runs': [
                {'text': 'Paginated Track $idx'},
              ],
            },
          },
        },
        {
          'musicResponsiveListItemFlexColumnRenderer': {
            'text': {
              'runs': [
                {'text': 'Artist ${idx % 10}'},
              ],
            },
          },
        },
      ],
    },
  };

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    final url = options.uri.toString();
    if (url.contains('music.youtube.com/youtubei/v1/browse')) {
      final body = options.data is Map ? options.data as Map : const {};
      final cont = body['continuation'] as String?;
      if (cont == 'page_2_token') {
        final page2 = {
          'continuationContents': {
            'musicPlaylistShelfContinuation': {
              'contents': [for (var i = 100; i < 120; i++) _ytmRow(i)],
            },
          },
        };
        return ResponseBody.fromString(
          jsonEncode(page2),
          200,
          headers: {
            Headers.contentTypeHeader: ['application/json'],
          },
        );
      }

      final page1 = {
        'header': {
          'musicResponsiveHeaderRenderer': {
            'title': {
              'runs': [
                {'text': 'Mega 120 Playlist'},
              ],
            },
          },
        },
        'contents': {
          'musicPlaylistShelfRenderer': {
            'contents': [
              for (var i = 0; i < 100; i++) _ytmRow(i),
              {
                'continuationItemRenderer': {
                  'continuationEndpoint': {
                    'continuationCommand': {'token': 'page_2_token'},
                  },
                },
              },
            ],
          },
        },
      };
      return ResponseBody.fromString(
        jsonEncode(page1),
        200,
        headers: {
          Headers.contentTypeHeader: ['application/json'],
        },
      );
    }

    if (url.contains('open.spotify.com/embed/')) {
      final doc = {
        'props': {
          'pageProps': {
            'state': {
              'data': {
                'entity': {
                  'name': 'Spotify 120',
                  'tracks': {
                    'items': [
                      for (var i = 0; i < 100; i++)
                        {
                          'id': 'sp_id_$i',
                          'name': 'Sp Track $i',
                          'artists': [
                            {'name': 'Sp Artist ${i % 10}'},
                          ],
                          'duration_ms': 190000,
                        },
                    ],
                    'next':
                        'https://api.spotify.com/v1/playlists/mega/tracks?offset=100&limit=100',
                  },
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

    if (url.contains('api.spotify.com/v1/playlists/mega/tracks')) {
      final page2 = {
        'items': [
          for (var i = 100; i < 120; i++)
            {
              'track': {
                'id': 'sp_id_$i',
                'name': 'Sp Track $i',
                'artists': [
                  {'name': 'Sp Artist ${i % 10}'},
                ],
                'duration_ms': 190000,
              },
            },
        ],
        'next': null,
      };
      return ResponseBody.fromString(
        jsonEncode(page2),
        200,
        headers: {
          Headers.contentTypeHeader: ['application/json'],
        },
      );
    }

    return ResponseBody.fromString('Not Found', 404);
  }
}
