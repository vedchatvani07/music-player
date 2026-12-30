import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mobile/data/db/app_database.dart';
import 'package:mobile/data/lyrics/lrclib_service.dart';
import 'package:mobile/data/models/track.dart';
import 'package:mobile/data/providers/innertube_provider.dart';
import 'package:mobile/data/providers/jiosaavn_provider.dart';
import 'package:mobile/data/providers/soundcloud_provider.dart';

class _ParityMockAdapter implements HttpClientAdapter {
  _ParityMockAdapter(this.onFetch);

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
  test('LrclibService sanitizes noise tags from title and artist before querying /get', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);

    String? requestedTrackName;
    String? requestedArtistName;
    final dio = Dio()
      ..httpClientAdapter = _ParityMockAdapter((options) async {
        if (!options.uri.host.contains('lrclib.net')) {
          return ResponseBody.fromString('not found', 404);
        }
        requestedTrackName = options.queryParameters['track_name'] as String?;
        requestedArtistName = options.queryParameters['artist_name'] as String?;
        return ResponseBody.fromString(
          jsonEncode({
            'syncedLyrics': '[00:05.00]I feel it coming',
            'plainLyrics': 'I feel it coming',
            'instrumental': false,
          }),
          200,
          headers: {
            Headers.contentTypeHeader: [Headers.jsonContentType],
          },
        );
      });

    final service = LrclibService(dio: dio, lyricsDao: db.lyricsDao);
    const noisyTrack = Track(
      id: 'yt:clean_lrc',
      title: 'Starboy (Official Music Video) [Remastered]',
      artist: 'The Weeknd feat. Daft Punk',
      durationMs: 230000,
      source: 'youtube',
      sourceId: 'clean_lrc',
    );
    await db.tracksDao.upsertTrack(noisyTrack);

    final doc = await service.getLyrics(noisyTrack);
    expect(doc?.hasSyncedLyrics, isTrue);
    expect(requestedTrackName, 'Starboy');
    expect(requestedArtistName, 'The Weeknd Daft Punk');
  });

  test('SoundCloudProvider rejects Go+ SNIP tracks and preview-media transcodings', () async {
    final dio = Dio()
      ..httpClientAdapter = _ParityMockAdapter((options) async {
        if (options.path.contains('/search/tracks')) {
          return ResponseBody.fromString(
            jsonEncode({
              'collection': [
                {
                  'id': 1,
                  'title': 'Snippet Track',
                  'policy': 'SNIP',
                  'duration': 30000,
                  'user': {'username': 'Artist'},
                },
                {
                  'id': 2,
                  'title': 'Full Track',
                  'policy': 'ALLOW',
                  'duration': 210000,
                  'user': {'username': 'Artist'},
                },
              ],
            }),
            200,
            headers: {
              Headers.contentTypeHeader: [Headers.jsonContentType],
            },
          );
        }
        if (options.path.endsWith('/tracks/2')) {
          return ResponseBody.fromString(
            jsonEncode({
              'id': 2,
              'policy': 'ALLOW',
              'media': {
                'transcodings': [
                  {
                    'preset': 'mp3_1_0_preview',
                    'url': 'https://api-v2.soundcloud.com/media/preview-media/abc',
                    'format': {'protocol': 'progressive', 'mime_type': 'audio/mpeg'},
                  },
                  {
                    'preset': 'mp3_standard',
                    'url': 'https://api-v2.soundcloud.com/media/full/xyz',
                    'format': {'protocol': 'progressive', 'mime_type': 'audio/mpeg'},
                  },
                ],
              },
            }),
            200,
            headers: {
              Headers.contentTypeHeader: [Headers.jsonContentType],
            },
          );
        }
        return ResponseBody.fromString(
          jsonEncode({'url': 'https://cf-media.sndcdn.com/full_song.mp3'}),
          200,
          headers: {
            Headers.contentTypeHeader: [Headers.jsonContentType],
          },
        );
      });

    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    await db.settingsDao.setSetting(
      'soundcloud_client_id',
      'a1b2c3d4e5f6g7h8i9j0k1l2m3n4o5p6',
    );

    final sc = SoundCloudProvider(dio: dio, settingsDao: db.settingsDao);
    final results = await sc.search('Full Track');
    expect(results.map((t) => t.sourceId), ['2']);

    final stream = await sc.resolveStream(
      results.single,
      quality: AudioQualityPreset.high,
    );
    expect(stream?.uri, 'https://cf-media.sndcdn.com/full_song.mp3');
  });

  test('JioSaavnProvider filters banned cover/lofi/karaoke results unless requested', () async {
    final dio = Dio()
      ..httpClientAdapter = _ParityMockAdapter((options) async {
        expect(options.headers['Referer'], 'https://www.jiosaavn.com/');
        return ResponseBody.fromString(
          jsonEncode({
            'results': [
              {
                'id': 'js_lofi',
                'title': 'Blinding Lights (Slowed + Reverb)',
                'subtitle': 'LoFi Guy',
                'more_info': {'duration': '210', 'album': 'Lofi Beats'},
              },
              {
                'id': 'js_orig',
                'title': 'Blinding Lights',
                'subtitle': 'The Weeknd',
                'more_info': {'duration': '200', 'album': 'After Hours'},
              },
            ],
          }),
          200,
          headers: {
            Headers.contentTypeHeader: [Headers.jsonContentType],
          },
        );
      });

    final jio = JioSaavnProvider(dio: dio);
    final standard = await jio.search('Blinding Lights');
    expect(standard.map((t) => t.sourceId), ['js_orig']);

    final explicitLofi = await jio.search('Blinding Lights slowed');
    expect(explicitLofi.map((t) => t.sourceId), ['js_lofi', 'js_orig']);
  });

  test('InnerTubeProvider sends Desktop client headers, skips non-OK playabilityStatus, and attaches User-Agent', () async {
    final seenClientHeaders = <String?>[];
    final dio = Dio()
      ..httpClientAdapter = _ParityMockAdapter((options) async {
        seenClientHeaders.add(options.headers['X-YouTube-Client-Name'] as String?);
        final clientName =
            ((options.data as Map)['context']['client']['clientName']) as String;
        if (clientName == 'VISIONOS') {
          return ResponseBody.fromString(
            jsonEncode({
              'playabilityStatus': {'status': 'LOGIN_REQUIRED'},
            }),
            200,
            headers: {
              Headers.contentTypeHeader: [Headers.jsonContentType],
            },
          );
        }
        return ResponseBody.fromString(
          jsonEncode({
            'playabilityStatus': {'status': 'OK'},
            'streamingData': {
              'adaptiveFormats': [
                {
                  'itag': 251,
                  'url': 'https://rr1.googlevideo.com/videoplayback?expire=1900000000',
                  'mimeType': 'audio/webm; codecs="opus"',
                  'bitrate': 160000,
                },
              ],
            },
          }),
          200,
          headers: {
            Headers.contentTypeHeader: [Headers.jsonContentType],
          },
        );
      });

    final yt = InnerTubeProvider(dio: dio, verifyStreamBytes: false);
    const track = Track(
      id: 'yt:vid1',
      title: 'Starboy',
      artist: 'The Weeknd',
      durationMs: 230000,
      source: 'youtube',
      sourceId: 'vid1',
    );

    final stream = await yt.resolveStream(
      track,
      quality: AudioQualityPreset.high,
    );
    expect(stream, isNotNull);
    expect(seenClientHeaders, ['101', '5']);
    expect(stream!.headers['User-Agent'], contains('ios.youtube'));
    expect(stream.format, 'opus');
  });

  test('InnerTubeProvider verifies audio bytes via Range GET, skips 403 client, and sticks to working client', () async {
    final seenPlayerClients = <String?>[];
    final probedUrls = <String>[];

    final dio = Dio()
      ..httpClientAdapter = _ParityMockAdapter((options) async {
        if (options.method == 'GET') {
          expect(options.headers['Range'], 'bytes=1048576-1064959');
          expect(options.headers['User-Agent'], isNotNull);
          probedUrls.add(options.uri.toString());
          if (options.uri.toString().contains('c=visionos')) {
            return ResponseBody.fromBytes(const [], 403);
          }
          return ResponseBody.fromBytes(
            Uint8List.fromList([0x4f, 0x67, 0x67, 0x53]),
            206,
            headers: {
              'content-range': ['bytes 1048576-1064959/4000000'],
            },
          );
        }

        final clientId = options.headers['X-YouTube-Client-Name'] as String?;
        seenPlayerClients.add(clientId);
        final clientName =
            ((options.data as Map)['context']['client']['clientName']) as String;
        final tag = clientName == 'VISIONOS' ? 'visionos' : 'ios';
        return ResponseBody.fromString(
          jsonEncode({
            'playabilityStatus': {'status': 'OK'},
            'streamingData': {
              'adaptiveFormats': [
                {
                  'itag': 251,
                  'url':
                      'https://rr1.googlevideo.com/videoplayback?c=$tag&itag=251&expire=1900000000',
                  'mimeType': 'audio/webm; codecs="opus"',
                  'bitrate': 160000,
                },
              ],
            },
          }),
          200,
          headers: {
            Headers.contentTypeHeader: [Headers.jsonContentType],
          },
        );
      });

    final yt = InnerTubeProvider(dio: dio);
    const track1 = Track(
      id: 'yt:J7p4bzqLvCw',
      title: 'Blinding Lights',
      artist: 'The Weeknd',
      durationMs: 202000,
      source: 'youtube',
      sourceId: 'J7p4bzqLvCw',
    );

    final first = await yt.resolveStream(
      track1,
      quality: AudioQualityPreset.high,
    );
    expect(first, isNotNull);
    expect(seenPlayerClients, ['101', '5']);
    expect(probedUrls.length, 2);
    expect(first!.uri, contains('c=ios'));
    expect(first.headers['User-Agent'], contains('ios.youtube'));
    expect(yt.lastWorkingClientName, 'IOS');

    // Subsequent call must try sticky client ('5' / IOS) first in a single player round-trip.
    seenPlayerClients.clear();
    probedUrls.clear();
    const track2 = Track(
      id: 'yt:second',
      title: 'Starboy',
      artist: 'The Weeknd',
      durationMs: 230000,
      source: 'youtube',
      sourceId: 'second_vid',
    );
    final second = await yt.resolveStream(
      track2,
      quality: AudioQualityPreset.high,
    );
    expect(second, isNotNull);
    expect(seenPlayerClients, ['5']);
    expect(probedUrls.length, 1);
  });

  test('InnerTubeProvider falls back from 403 opus itag 251 to verified 206 m4a itag 140 within same client', () async {
    final dio = Dio()
      ..httpClientAdapter = _ParityMockAdapter((options) async {
        if (options.method == 'GET') {
          expect(options.headers['Range'], 'bytes=1048576-1064959');
          if (options.uri.toString().contains('itag=251')) {
            return ResponseBody.fromBytes(const [], 403);
          }
          return ResponseBody.fromBytes(
            Uint8List.fromList([0, 0, 0, 1]),
            206,
            headers: {
              'content-range': ['bytes 1048576-1064959/3500000'],
            },
          );
        }

        return ResponseBody.fromString(
          jsonEncode({
            'playabilityStatus': {'status': 'OK'},
            'streamingData': {
              'adaptiveFormats': [
                {
                  'itag': 251,
                  'url': 'https://rr1.googlevideo.com/videoplayback?itag=251',
                  'mimeType': 'audio/webm; codecs="opus"',
                  'bitrate': 160000,
                },
                {
                  'itag': 140,
                  'url': 'https://rr1.googlevideo.com/videoplayback?itag=140',
                  'mimeType': 'audio/mp4; codecs="mp4a.40.2"',
                  'bitrate': 130000,
                },
              ],
            },
          }),
          200,
          headers: {
            Headers.contentTypeHeader: [Headers.jsonContentType],
          },
        );
      });

    final yt = InnerTubeProvider(dio: dio);
    const track = Track(
      id: 'yt:m4afallback',
      title: 'Test Track',
      artist: 'Artist',
      durationMs: 200000,
      source: 'youtube',
      sourceId: 'm4afallback',
    );

    final stream = await yt.resolveStream(
      track,
      quality: AudioQualityPreset.high,
    );
    expect(stream, isNotNull);
    expect(stream!.format, 'm4a');
    expect(stream.uri, contains('itag=140'));
  });
}
