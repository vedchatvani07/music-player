import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mobile/data/db/app_database.dart';
import 'package:mobile/data/integrations/spotify_importer.dart';

class _MockSpotifyAdapter implements HttpClientAdapter {
  _MockSpotifyAdapter(this.onFetch);
  final Future<ResponseBody> Function(RequestOptions options) onFetch;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) => onFetch(options);

  @override
  void close({bool force = false}) {}
}

void main() {
  late AppDatabase db;

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
  });

  tearDown(() async {
    await db.close();
  });

  test('extracts playlist IDs cleanly and rejects invalid links with consumer message', () async {
    expect(
      SpotifyImporter.extractPlaylistId(
        'https://open.spotify.com/playlist/37i9dQZF1DXcBWIGoYBM5M?si=xyz',
      ),
      '37i9dQZF1DXcBWIGoYBM5M',
    );
    expect(
      SpotifyImporter.extractPlaylistId(
        'https://open.spotify.com/embed/playlist/37i9dQZF1DX0XUsuxWHRQd',
      ),
      '37i9dQZF1DX0XUsuxWHRQd',
    );
    expect(
      SpotifyImporter.extractPlaylistId('spotify:playlist:37i9dQZF1DX4JAvHpjipBk'),
      '37i9dQZF1DX4JAvHpjipBk',
    );
    expect(SpotifyImporter.extractPlaylistId('https://example.com/nope'), isNull);

    final importer = SpotifyImporter(
      dio: Dio(),
      tracksDao: db.tracksDao,
      libraryDao: db.libraryDao,
    );

    await expectLater(
      () => importer.importPlaylist('not a link'),
      throwsA(
        isA<SpotifyImportException>().having(
          (e) => e.message,
          'message',
          contains('valid Spotify playlist'),
        ),
      ),
    );
  });

  test('parses __NEXT_DATA__ playlist HTML and saves ordered spotify_import placeholders into Drift', () async {
    final nextDataPayload = {
      'props': {
        'pageProps': {
          'state': {
            'data': {
              'entity': {
                'name': 'After Hours Vibes',
                'description': 'Late night synthwave & R&B',
                'coverArt': {
                  'sources': [
                    {'url': 'https://i.scdn.co/image/cover123'},
                  ],
                },
                'trackList': [
                  {
                    'uri': 'spotify:track:sp111',
                    'title': 'Blinding Lights &amp; Neon',
                    'subtitle': 'The Weeknd',
                    'duration': 200000,
                  },
                  {
                    'uri': 'spotify:track:sp222',
                    'title': 'Midnight City',
                    'artists': [
                      {'name': 'M83'},
                    ],
                    'duration': 243000,
                  },
                ],
              },
            },
          },
        },
      },
    };

    final html = '''
<!doctype html>
<html>
  <body>
    <script id="__NEXT_DATA__" type="application/json">${jsonEncode(nextDataPayload)}</script>
  </body>
</html>
''';

    final adapter = _MockSpotifyAdapter((options) async {
      return ResponseBody.fromString(html, 200);
    });

    final importer = SpotifyImporter(
      dio: Dio()..httpClientAdapter = adapter,
      tracksDao: db.tracksDao,
      libraryDao: db.libraryDao,
    );

    final res = await importer.importPlaylist(
      'https://open.spotify.com/playlist/37i9dQZF1DXcBWIGoYBM5M?si=123',
    );

    expect(res.playlistId, 'spotify_pl_37i9dQZF1DXcBWIGoYBM5M');
    expect(res.name, 'After Hours Vibes');
    expect(res.trackCount, 2);
    expect(res.artworkUrl, 'https://i.scdn.co/image/cover123');

    final tracks = await db.libraryDao.getPlaylistTracks(res.playlistId);
    expect(tracks.length, 2);
    expect(tracks[0].title, 'Blinding Lights & Neon');
    expect(tracks[0].artist, 'The Weeknd');
    expect(tracks[0].source, 'spotify_import');
    expect(tracks[0].sourceId, 'sp111');
    expect(tracks[1].title, 'Midnight City');
    expect(tracks[1].artist, 'M83');
    expect(tracks[1].source, 'spotify_import');
  });
}
