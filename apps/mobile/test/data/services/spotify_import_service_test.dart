import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mobile/data/db/app_database.dart';
import 'package:mobile/data/models/track.dart';
import 'package:mobile/data/providers/audio_provider.dart';
import 'package:mobile/data/providers/stream_resolver.dart';
import 'package:mobile/data/services/spotify_import_service.dart';

class _FakeMatchProvider implements AudioSourceProvider {
  _FakeMatchProvider({
    required this.sourceKey,
    required this.tracksByQuery,
  });

  @override
  final String sourceKey;
  final Map<String, List<Track>> tracksByQuery;

  int activeConcurrentCalls = 0;
  int maxObservedConcurrentCalls = 0;

  @override
  Future<List<Track>> search(
    String query, {
    int limit = 20,
    CancelToken? cancelToken,
  }) async {
    activeConcurrentCalls++;
    if (activeConcurrentCalls > maxObservedConcurrentCalls) {
      maxObservedConcurrentCalls = activeConcurrentCalls;
    }
    try {
      await Future<void>.delayed(const Duration(milliseconds: 15));
      final lower = query.toLowerCase();
      for (final entry in tracksByQuery.entries) {
        if (lower.contains(entry.key.toLowerCase())) {
          return entry.value;
        }
      }
      return const [];
    } finally {
      activeConcurrentCalls--;
    }
  }

  @override
  Future<ResolvedStream?> resolveStream(
    Track track, {
    required AudioQualityPreset quality,
    CancelToken? cancelToken,
  }) async => null;
}

class _StubHtmlDioAdapter implements HttpClientAdapter {
  _StubHtmlDioAdapter(this._responder);

  final Future<ResponseBody> Function(RequestOptions options) _responder;

  @override
  void close({bool force = false}) {}

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) => _responder(options);
}

String _wrapNextDataHtml(Map<String, dynamic> entity) {
  final doc = {
    'props': {
      'pageProps': {
        'state': {
          'data': {'entity': entity},
        },
      },
    },
  };
  return '''
<!doctype html>
<html>
  <head><title>Spotify Embed</title></head>
  <body>
    <script id="__NEXT_DATA__" type="application/json">${jsonEncode(doc)}</script>
  </body>
</html>
''';
}

void main() {
  late AppDatabase db;

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
  });

  tearDown(() async {
    await db.close();
  });

  test('parseSpotifyLink & isSpotifyUrl handle playlist, intl album, track, and URI links', () {
    final playlist = SpotifyImportService.parseSpotifyLink(
      'https://open.spotify.com/playlist/37i9dQZF1DXcBWIGoYBM5M?si=abc123',
    );
    expect(playlist, isNotNull);
    expect(playlist!.type, SpotifyEntityType.playlist);
    expect(playlist.id, '37i9dQZF1DXcBWIGoYBM5M');

    final album = SpotifyImportService.parseSpotifyLink(
      'https://open.spotify.com/intl-in/album/4yP0hdKOZPNshxUOjY0cZj',
    );
    expect(album, isNotNull);
    expect(album!.type, SpotifyEntityType.album);
    expect(album.id, '4yP0hdKOZPNshxUOjY0cZj');

    final track = SpotifyImportService.parseSpotifyLink(
      'https://open.spotify.com/track/0VjIjW4GlUZAMYd2vXMi3b',
    );
    expect(track, isNotNull);
    expect(track!.type, SpotifyEntityType.track);
    expect(track.id, '0VjIjW4GlUZAMYd2vXMi3b');

    final uri = SpotifyImportService.parseSpotifyLink(
      'spotify:track:7MXVkk9YMctZqd1Srtv4MB',
    );
    expect(uri, isNotNull);
    expect(uri!.type, SpotifyEntityType.track);
    expect(uri.id, '7MXVkk9YMctZqd1Srtv4MB');

    expect(
      SpotifyImportService.isSpotifyUrl(
        'https://open.spotify.com/playlist/37i9dQZF1DXcBWIGoYBM5M',
      ),
      isTrue,
    );
    expect(SpotifyImportService.isSpotifyUrl('Blinding Lights'), isFalse);
  });

  test('imports playlist via mocked embed __NEXT_DATA__, matches bounded concurrently, and persists to Drift', () async {
    final fakeYt = _FakeMatchProvider(
      sourceKey: 'youtube',
      tracksByQuery: {
        'Blinding Lights': const [
          Track(
            id: 'yt:blinding_1',
            title: 'Blinding Lights',
            artist: 'The Weeknd',
            durationMs: 200000,
            artworkUrl: 'https://img.example/bl.jpg',
            source: 'youtube',
            sourceId: 'blinding_1',
          ),
        ],
        'Starboy': const [
          Track(
            id: 'yt:starboy_1',
            title: 'Starboy',
            artist: 'The Weeknd',
            durationMs: 230000,
            artworkUrl: 'https://img.example/sb.jpg',
            source: 'youtube',
            sourceId: 'starboy_1',
          ),
        ],
        'Die For You': const [
          Track(
            id: 'yt:dfy_1',
            title: 'Die For You',
            artist: 'The Weeknd',
            durationMs: 260000,
            source: 'youtube',
            sourceId: 'dfy_1',
          ),
        ],
        'Save Your Tears': const [
          Track(
            id: 'yt:syt_1',
            title: 'Save Your Tears',
            artist: 'The Weeknd',
            durationMs: 215000,
            source: 'youtube',
            sourceId: 'syt_1',
          ),
        ],
      },
    );

    final resolver = StreamResolver(
      downloadsDao: db.downloadsDao,
      tracksDao: db.tracksDao,
      settingsDao: db.settingsDao,
      providers: [fakeYt],
    );

    final embedHtml = _wrapNextDataHtml({
      'name': 'Late Night Drive',
      'subtitle': 'MELO Curator',
      'coverArt': {
        'sources': [
          {'url': 'https://i.scdn.co/image/cover.jpg'},
        ],
      },
      'trackList': [
        {
          'uri': 'spotify:track:0VjIjW4GlUZAMYd2vXMi3b',
          'title': 'Blinding Lights',
          'subtitle': 'The Weeknd',
          'duration': 200040,
        },
        {
          'uri': 'spotify:track:7MXVkk9YMctZqd1Srtv4MB',
          'title': 'Starboy',
          'subtitle': 'The Weeknd',
          'duration': 230453,
        },
        {
          'uri': 'spotify:track:2LBqCSwhJGcFQeTHMVGwy3',
          'title': 'Die For You',
          'subtitle': 'The Weeknd',
          'duration': 260253,
        },
        {
          'uri': 'spotify:track:5QO79kh1waicV47BqGRL3g',
          'title': 'Save Your Tears',
          'subtitle': 'The Weeknd',
          'duration': 215626,
        },
      ],
    });

    final dio = Dio()
      ..httpClientAdapter = _StubHtmlDioAdapter((options) async {
        return ResponseBody.fromString(
          embedHtml,
          200,
          headers: {
            Headers.contentTypeHeader: ['text/html'],
          },
        );
      });

    final service = SpotifyImportService(
      dio: dio,
      tracksDao: db.tracksDao,
      libraryDao: db.libraryDao,
      streamResolver: resolver,
    );

    final progressEvents = <(int, int)>[];
    final outcome = await service.importFromUrl(
      'https://open.spotify.com/playlist/37i9dQZF1DXcBWIGoYBM5M',
      onProgress: (done, total) => progressEvents.add((done, total)),
    );

    expect(outcome.title, 'Late Night Drive');
    expect(outcome.type, SpotifyEntityType.playlist);
    expect(outcome.playlistId, 'spotify_playlist_37i9dQZF1DXcBWIGoYBM5M');
    expect(outcome.totalCount, 4);
    expect(outcome.matchedCount, 4);
    expect(outcome.tracks.first.id, 'yt:blinding_1');
    expect(fakeYt.maxObservedConcurrentCalls, lessThanOrEqualTo(3));
    expect(progressEvents.first, (0, 4));
    expect(progressEvents.last, (4, 4));

    final playlists = await db.libraryDao.watchPlaylists().first;
    expect(playlists.length, 1);
    expect(playlists.first.name, 'Late Night Drive');

    final storedTracks = await db.libraryDao
        .watchPlaylistTracks(outcome.playlistId!)
        .first;
    expect(storedTracks.length, 4);
    expect(storedTracks.map((t) => t.id), contains('yt:starboy_1'));
  });

  test('imports album & single track links appropriately', () async {
    final fakeYt = _FakeMatchProvider(
      sourceKey: 'youtube',
      tracksByQuery: {
        'Midnight City': const [
          Track(
            id: 'yt:mc_1',
            title: 'Midnight City',
            artist: 'M83',
            durationMs: 243000,
            source: 'youtube',
            sourceId: 'mc_1',
          ),
        ],
      },
    );
    final resolver = StreamResolver(
      downloadsDao: db.downloadsDao,
      tracksDao: db.tracksDao,
      settingsDao: db.settingsDao,
      providers: [fakeYt],
    );

    final trackHtml = _wrapNextDataHtml({
      'name': 'Midnight City',
      'artists': [
        {'name': 'M83'},
      ],
      'duration': 243959,
    });

    final dio = Dio()
      ..httpClientAdapter = _StubHtmlDioAdapter((options) async {
        return ResponseBody.fromString(
          trackHtml,
          200,
          headers: {
            Headers.contentTypeHeader: ['text/html'],
          },
        );
      });

    final service = SpotifyImportService(
      dio: dio,
      tracksDao: db.tracksDao,
      libraryDao: db.libraryDao,
      streamResolver: resolver,
    );

    final outcome = await service.importFromUrl(
      'https://open.spotify.com/track/6GyFP1nfCDB8lbD2bG0Hq9',
    );
    expect(outcome.type, SpotifyEntityType.track);
    expect(outcome.playlistId, isNull);
    expect(outcome.matchedCount, 1);
    expect(outcome.tracks.single.id, 'yt:mc_1');
  });
}
