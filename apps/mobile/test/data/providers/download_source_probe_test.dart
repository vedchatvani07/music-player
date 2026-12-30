import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:mobile/data/db/app_database.dart';
import 'package:mobile/data/models/download_source_option.dart';
import 'package:mobile/data/models/track.dart';
import 'package:mobile/data/providers/audio_provider.dart';
import 'package:mobile/data/providers/bandcamp_provider.dart';
import 'package:mobile/data/providers/lossless_addon_provider.dart';
import 'package:mobile/data/providers/stream_resolver.dart';

class _ProbeMockAdapter implements HttpClientAdapter {
  _ProbeMockAdapter(this.onFetch);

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

class _StubSourceProvider implements AudioSourceProvider {
  _StubSourceProvider({
    required this.sourceKey,
    this.searchResults = const [],
    this.streamResult,
  });

  @override
  final String sourceKey;
  final List<Track> searchResults;
  final ResolvedStream? streamResult;

  @override
  Future<List<Track>> search(
    String query, {
    int limit = 20,
    CancelToken? cancelToken,
  }) async => searchResults;

  @override
  Future<ResolvedStream?> resolveStream(
    Track track, {
    required AudioQualityPreset quality,
    CancelToken? cancelToken,
  }) async => streamResult;
}

void main() {
  late AppDatabase db;

  const targetTrack = Track(
    id: 'yt:probe1',
    title: 'Midnight City',
    artist: 'M83',
    durationMs: 243000,
    source: 'youtube',
    sourceId: 'yt_probe_1',
  );

  setUp(() {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues(<String, Object>{});
    db = AppDatabase(NativeDatabase.memory());
  });

  tearDown(() async {
    await db.close();
  });

  test('BandcampProvider extracts track URLs and mp3-128 stream URL from data-tralbum HTML', () async {
    const searchHtml = '''
      <ul class="result-items">
        <li class="searchresult track">
          <div class="heading"><a href="https://m83.bandcamp.com/track/midnight-city">Midnight City</a></div>
          <div class="subhead">by M83</div>
          <div class="itemurl"><a href="https://m83.bandcamp.com/track/midnight-city?from=search">https://m83.bandcamp.com/track/midnight-city</a></div>
        </li>
      </ul>
    ''';
    const trackHtml = '''
      <div data-tralbum="{&quot;trackinfo&quot;:[{&quot;file&quot;:{&quot;mp3-128&quot;:&quot;https://t4.bcbits.com/stream/abc/mp3-128/999?token=1&quot;}}]}"></div>
    ''';

    final dio = Dio()
      ..httpClientAdapter = _ProbeMockAdapter((options) async {
        if (options.uri.path == '/search') {
          return ResponseBody.fromString(searchHtml, 200);
        }
        return ResponseBody.fromString(trackHtml, 200);
      });

    final bc = BandcampProvider(dio: dio);
    final hits = await bc.search('Midnight City M83');
    expect(hits, hasLength(1));
    expect(hits.single.source, 'bandcamp');
    expect(hits.single.sourceId, 'https://m83.bandcamp.com/track/midnight-city');

    final stream = await bc.resolveStream(
      hits.single,
      quality: AudioQualityPreset.high,
    );
    expect(stream, isNotNull);
    expect(
      stream!.uri,
      'https://t4.bcbits.com/stream/abc/mp3-128/999?token=1',
    );
    expect(stream.format, 'mp3');
    expect(stream.bitrateKbps, 128);
  });

  test('probeDownloadSources emits ONLY live reachable (200/206) sources with accurate sizes and drops 401/missing sources', () async {
    final addonDio = Dio()
      ..httpClientAdapter = _ProbeMockAdapter((options) async {
        if (options.path.endsWith('/search')) {
          return ResponseBody.fromString(
            jsonEncode({
              'results': [
                {
                  'id': 'lossless_1',
                  'title': 'Midnight City',
                  'artist': 'M83',
                  'durationMs': 243000,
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
            'url': 'https://tracks.monochrome.st/track/lossless_1',
            'format': 'flac',
            'bitrateKbps': 1411,
          }),
          200,
          headers: {
            Headers.contentTypeHeader: [Headers.jsonContentType],
          },
        );
      });

    final probeDio = Dio()
      ..httpClientAdapter = _ProbeMockAdapter((options) async {
        final uri = options.uri.toString();
        if (uri.contains('monochrome.st')) {
          return ResponseBody.fromString('{"error":"SESSION_REQUIRED"}', 401);
        }
        if (uri.contains('saavncdn.example')) {
          return ResponseBody.fromBytes(
            Uint8List.fromList([0]),
            206,
            headers: {
              'content-range': ['bytes 0-0/8400000'],
              Headers.contentLengthHeader: ['1'],
            },
          );
        }
        if (uri.contains('googlevideo.example')) {
          return ResponseBody.fromBytes(
            Uint8List.fromList([1]),
            200,
            headers: {
              Headers.contentLengthHeader: ['4200000'],
            },
          );
        }
        if (uri.contains('bcbits.example')) {
          return ResponseBody.fromBytes(
            Uint8List.fromList([2]),
            200,
            headers: {
              Headers.contentLengthHeader: ['3100000'],
            },
          );
        }
        return ResponseBody.fromString('not found', 404);
      });

    final yt = _StubSourceProvider(
      sourceKey: 'youtube',
      streamResult: const ResolvedStream(
        uri: 'https://googlevideo.example/audio.opus',
        isLocal: false,
        format: 'opus',
        bitrateKbps: 160,
        source: 'youtube',
      ),
    );
    final jio = _StubSourceProvider(
      sourceKey: 'jiosaavn',
      searchResults: const [
        Track(
          id: 'js:1',
          title: 'Midnight City',
          artist: 'M83',
          durationMs: 243000,
          source: 'jiosaavn',
          sourceId: 'js1',
        ),
      ],
      streamResult: const ResolvedStream(
        uri: 'https://saavncdn.example/320.mp4',
        isLocal: false,
        format: 'm4a',
        bitrateKbps: 320,
        source: 'jiosaavn',
      ),
    );
    final sc = _StubSourceProvider(
      sourceKey: 'soundcloud',
      searchResults: const [],
      streamResult: null,
    );
    final bc = _StubSourceProvider(
      sourceKey: 'bandcamp',
      searchResults: const [
        Track(
          id: 'bc:1',
          title: 'Midnight City',
          artist: 'M83',
          durationMs: 243000,
          source: 'bandcamp',
          sourceId: 'https://m83.bandcamp.com/track/midnight-city',
        ),
      ],
      streamResult: const ResolvedStream(
        uri: 'https://bcbits.example/128.mp3',
        isLocal: false,
        format: 'mp3',
        bitrateKbps: 128,
        source: 'bandcamp',
      ),
    );

    final resolver = StreamResolver(
      downloadsDao: db.downloadsDao,
      tracksDao: db.tracksDao,
      settingsDao: db.settingsDao,
      losslessAddon: LosslessAddonProvider(dio: addonDio),
      providers: [yt, jio, sc, bc],
      probeDio: probeDio,
    );

    final options = await resolver.probeDownloadSources(targetTrack).toList();
    options.sort((a, b) => b.sortPriority.compareTo(a.sortPriority));

    expect(
      options.map((o) => o.sourceId),
      ['youtube', 'jiosaavn', 'bandcamp'],
    );
    expect(options[0].displayName, 'YouTube');
    expect(options[0].sizeBytes, 4200000);
    expect(options[1].displayName, 'JioSaavn');
    expect(options[1].sizeBytes, 8400000);
    expect(options[2].displayName, 'Bandcamp');
    expect(options[2].sizeBytes, 3100000);
  });

  test('probeDownloadSources respects CancelToken cancellation cleanly', () async {
    final token = CancelToken();
    final resolver = StreamResolver(
      downloadsDao: db.downloadsDao,
      tracksDao: db.tracksDao,
      settingsDao: db.settingsDao,
      providers: [
        _DelayedProvider(
          sourceKey: 'youtube',
          delay: const Duration(milliseconds: 200),
          streamResult: const ResolvedStream(
            uri: 'https://yt.example/late.opus',
            isLocal: false,
            format: 'opus',
            bitrateKbps: 160,
            source: 'youtube',
          ),
        ),
      ],
      probeDio: Dio()
        ..httpClientAdapter = _ProbeMockAdapter(
          (options) async => ResponseBody.fromBytes(Uint8List(1), 200),
        ),
    );

    await db.settingsDao.setExternalAddonUrl('');
    final collected = <DownloadSourceOption>[];
    final sub = resolver
        .probeDownloadSources(targetTrack, cancelToken: token)
        .listen(collected.add);

    await Future<void>.delayed(const Duration(milliseconds: 20));
    token.cancel('Sheet dismissed');
    await sub.asFuture<void>();
    await sub.cancel();

    expect(collected, isEmpty);
  });

  test('probeDownloadSources uses Range bytes=0-1023 GET (never HEAD) and drops HTTP 403 sources', () async {
    final observedMethods = <String>[];
    final observedRanges = <String?>[];
    final observedUas = <String?>[];

    final resolver = StreamResolver(
      downloadsDao: db.downloadsDao,
      tracksDao: db.tracksDao,
      settingsDao: db.settingsDao,
      providers: [
        _StubSourceProvider(
          sourceKey: 'youtube',
          streamResult: const ResolvedStream(
            uri: 'https://rr1.googlevideo.com/videoplayback?ok=0',
            isLocal: false,
            format: 'opus',
            bitrateKbps: 160,
            headers: {'User-Agent': 'VisionOS-UA'},
            source: 'youtube',
          ),
        ),
        _StubSourceProvider(
          sourceKey: 'jiosaavn',
          searchResults: const [
            Track(
              id: 'js:1',
              title: 'Midnight City',
              artist: 'M83',
              durationMs: 243000,
              source: 'jiosaavn',
              sourceId: 'js1',
            ),
          ],
          streamResult: const ResolvedStream(
            uri: 'https://saavncdn.example/320.mp4',
            isLocal: false,
            format: 'm4a',
            bitrateKbps: 320,
            headers: {'User-Agent': 'Jio-UA'},
            source: 'jiosaavn',
          ),
        ),
      ],
      probeDio: Dio()
        ..httpClientAdapter = _ProbeMockAdapter((options) async {
          observedMethods.add(options.method);
          observedRanges.add(options.headers['Range'] as String?);
          observedUas.add(options.headers['User-Agent'] as String?);
          if (options.uri.host.contains('googlevideo.com')) {
            return ResponseBody.fromBytes(const [], 403);
          }
          return ResponseBody.fromBytes(
            Uint8List.fromList([1, 2, 3, 4]),
            206,
            headers: {
              'content-range': ['bytes 0-1023/6400000'],
            },
          );
        }),
    );

    await db.settingsDao.setExternalAddonUrl('');
    final options = await resolver.probeDownloadSources(targetTrack).toList();

    expect(observedMethods, everyElement('GET'));
    expect(observedRanges, everyElement('bytes=0-1023'));
    expect(observedUas, containsAll(['VisionOS-UA', 'Jio-UA']));
    expect(options.map((o) => o.sourceId), ['jiosaavn']);
    expect(options.single.sizeBytes, 6400000);
  });
}

class _DelayedProvider implements AudioSourceProvider {
  _DelayedProvider({
    required this.sourceKey,
    required this.delay,
    required this.streamResult,
  });

  @override
  final String sourceKey;
  final Duration delay;
  final ResolvedStream streamResult;

  @override
  Future<List<Track>> search(
    String query, {
    int limit = 20,
    CancelToken? cancelToken,
  }) async => const [];

  @override
  Future<ResolvedStream?> resolveStream(
    Track track, {
    required AudioQualityPreset quality,
    CancelToken? cancelToken,
  }) async {
    await Future<void>.delayed(delay);
    if (cancelToken?.isCancelled ?? false) return null;
    return streamResult;
  }
}
