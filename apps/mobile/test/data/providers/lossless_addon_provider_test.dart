import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mobile/data/models/track.dart';
import 'package:mobile/data/providers/lossless_addon_provider.dart';

class _MockAddonAdapter implements HttpClientAdapter {
  _MockAddonAdapter(this.onFetch);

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
  const sampleTrack = Track(
    id: 'yt:123',
    title: 'Starboy',
    artist: 'The Weeknd',
    durationMs: 230000,
    source: 'youtube',
    sourceId: '123',
  );

  test('validates manifest.json and resolves lossless stream within duration tolerance', () async {
    final adapter = _MockAddonAdapter((options) async {
      if (options.path.endsWith('/manifest.json')) {
        return ResponseBody.fromString(
          jsonEncode({'name': 'Lossless Vault', 'version': '1.0.0'}),
          200,
          headers: {
            Headers.contentTypeHeader: [Headers.jsonContentType],
          },
        );
      }
      if (options.path.endsWith('/search')) {
        return ResponseBody.fromString(
          jsonEncode({
            'results': [
              {
                'id': 'flac-99',
                'title': 'Starboy',
                'artist': 'The Weeknd',
                'durationMs': 231000,
              },
            ],
          }),
          200,
          headers: {
            Headers.contentTypeHeader: [Headers.jsonContentType],
          },
        );
      }
      return ResponseBody.fromString(
        jsonEncode({
          'url': 'https://addon.local/audio/flac-99.flac',
          'format': 'flac',
          'bitrateKbps': 1411,
        }),
        200,
        headers: {
          Headers.contentTypeHeader: [Headers.jsonContentType],
        },
      );
    });

    final dio = Dio()..httpClientAdapter = adapter;
    final provider = LosslessAddonProvider(dio: dio);

    final manifest = await provider.validateConnection('https://addon.local/');
    expect(manifest, isNotNull);
    expect(manifest!.name, 'Lossless Vault');

    final stream = await provider.resolveTrack(
      sampleTrack,
      baseUrl: 'https://addon.local/',
    );
    expect(stream, isNotNull);
    expect(stream!.format, 'flac');
    expect(stream.bitrateKbps, 1411);
    expect(stream.uri, 'https://addon.local/audio/flac-99.flac');
    expect(stream.resolvedFromTier, 'addon');
  });

  test('fails silently (returns null) on empty baseUrl, HTTP 500, and receiveTimeout', () async {
    final dioTimeout = Dio()
      ..httpClientAdapter = _MockAddonAdapter((options) async {
        throw DioException(
          requestOptions: options,
          type: DioExceptionType.receiveTimeout,
        );
      });
    final timeoutProvider = LosslessAddonProvider(dio: dioTimeout);

    expect(
      await timeoutProvider.resolveTrack(sampleTrack, baseUrl: ''),
      isNull,
    );
    expect(
      await timeoutProvider.resolveTrack(
        sampleTrack,
        baseUrl: 'https://slow-addon.local',
      ),
      isNull,
    );

    final dioError = Dio()
      ..httpClientAdapter = _MockAddonAdapter((options) async {
        return ResponseBody.fromString('Server Error', 500);
      });
    final errorProvider = LosslessAddonProvider(dio: dioError);
    expect(
      await errorProvider.validateConnection('https://broken-addon.local'),
      isNull,
    );
    expect(
      await errorProvider.resolveTrack(
        sampleTrack,
        baseUrl: 'https://broken-addon.local',
      ),
      isNull,
    );
  });

  test('cleans query brackets/artists, accepts trackId + direct binary audio stream without buffering', () async {
    String? capturedQuery;
    String? capturedQuality;
    const noisyTrack = Track(
      id: 'yt:noisy',
      title: 'Starboy [Remastered 2024]',
      artist: 'The Weeknd, Daft Punk',
      durationMs: 230000,
      source: 'youtube',
      sourceId: 'noisy',
    );

    final dio = Dio()
      ..httpClientAdapter = _MockAddonAdapter((options) async {
        if (options.path.endsWith('/search')) {
          capturedQuery = options.queryParameters['q'] as String?;
          capturedQuality = options.queryParameters['quality'] as String?;
          return ResponseBody.fromString(
            jsonEncode({
              'tracks': [
                {
                  'trackId': 'tid-77',
                  'title': 'Starboy',
                  'artist': 'The Weeknd',
                },
              ],
            }),
            200,
            headers: {
              Headers.contentTypeHeader: [Headers.jsonContentType],
            },
          );
        }
        return ResponseBody.fromBytes(
          Uint8List.fromList(const [0x66, 0x4C, 0x61, 0x43]),
          200,
          headers: {
            Headers.contentTypeHeader: ['audio/flac'],
          },
        );
      });

    final provider = LosslessAddonProvider(dio: dio);
    final stream = await provider.resolveTrack(
      noisyTrack,
      baseUrl: 'https://addon.local',
      quality: AudioQualityPreset.high,
    );

    expect(capturedQuery, 'Starboy The Weeknd');
    expect(capturedQuality, 'HIGH');
    expect(stream, isNotNull);
    expect(stream!.uri, 'https://addon.local/stream/tid-77');
    expect(stream.format, 'flac');
    expect(stream.bitrateKbps, 320);
  });

  test('returns null cleanly when /stream/<id> responds with HTTP 401 or 403', () async {
    for (final statusCode in [401, 403]) {
      final dio = Dio()
        ..httpClientAdapter = _MockAddonAdapter((options) async {
          if (options.path.endsWith('/search')) {
            return ResponseBody.fromString(
              jsonEncode({
                'tracks': [
                  {
                    'id': 'qobuz_1',
                    'title': 'Starboy',
                    'artist': 'The Weeknd',
                    'duration': 230,
                  },
                ],
              }),
              200,
              headers: {
                Headers.contentTypeHeader: [Headers.jsonContentType],
              },
            );
          }
          return ResponseBody.fromString(
            jsonEncode({'error': 'SESSION_REQUIRED'}),
            statusCode,
            headers: {
              Headers.contentTypeHeader: [Headers.jsonContentType],
            },
          );
        });

      final provider = LosslessAddonProvider(dio: dio);
      final resolved = await provider.resolveTrack(
        sampleTrack,
        baseUrl: 'https://addon.local',
      );
      expect(resolved, isNull);
    }
  });
}
