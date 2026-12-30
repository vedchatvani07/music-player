import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mobile/audio/bounded_queue_planner.dart';
import 'package:mobile/core/audio/audio_output_capabilities.dart';
import 'package:mobile/core/audio/audio_telemetry.dart';
import 'package:mobile/core/recommendations/radio_service.dart';
import 'package:mobile/data/db/app_database.dart';
import 'package:mobile/data/lyrics/lrc_parser.dart';
import 'package:mobile/data/lyrics/lrclib_service.dart';
import 'package:mobile/data/lyrics/ttml_lyrics_parser.dart';
import 'package:mobile/data/models/lyric_models.dart';
import 'package:mobile/data/models/track.dart';
import 'package:mobile/data/providers/audio_provider.dart';
import 'package:mobile/data/providers/innertube_provider.dart';
import 'package:mobile/data/providers/ipv4_network_memory.dart';
import 'package:mobile/data/providers/lossless_addon_provider.dart';
import 'package:mobile/data/providers/opensubsonic_provider.dart';
import 'package:mobile/data/providers/stream_resolver.dart';
import 'package:shared_preferences/shared_preferences.dart';

typedef _AdapterHandler = Future<ResponseBody> Function(
  RequestOptions options,
  Stream<Uint8List>? requestStream,
  Future<void>? cancelFuture,
);

class _MockAdapter implements HttpClientAdapter {
  _MockAdapter(this.handler);

  final _AdapterHandler handler;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) => handler(options, requestStream, cancelFuture);

  @override
  void close({bool force = false}) {}
}

class _DelayedProvider implements AudioSourceProvider {
  _DelayedProvider({
    required this.sourceKey,
    required this.delay,
    this.result,
  });

  @override
  final String sourceKey;
  final Duration delay;
  final ResolvedStream? result;
  int resolveCalls = 0;

  @override
  Future<List<Track>> search(
    String query, {
    int limit = 15,
    CancelToken? cancelToken,
  }) async =>
      result != null
          ? <Track>[
              Track(
                id: '$sourceKey:matched',
                title: query,
                artist: 'Test Artist',
                durationMs: 210000,
                source: sourceKey,
                sourceId: 'matched',
              ),
            ]
          : const [];

  @override
  Future<ResolvedStream?> resolveStream(
    Track track, {
    required AudioQualityPreset quality,
    CancelToken? cancelToken,
  }) async {
    resolveCalls++;
    await Future<void>.delayed(delay);
    if (cancelToken?.isCancelled ?? false) return null;
    return result;
  }
}

ResponseBody _jsonBody(dynamic data, {int status = 200, Map<String, List<String>>? headers}) {
  return ResponseBody.fromString(
    jsonEncode(data),
    status,
    headers: {
      Headers.contentTypeHeader: ['application/json; charset=utf-8'],
      ...?headers,
    },
  );
}

Track _track(
  String id, {
  String title = 'Test Song',
  String artist = 'Test Artist',
  int durationMs = 210000,
  String source = 'youtube',
  String? isrc,
}) {
  return Track(
    id: id,
    title: title,
    artist: artist,
    durationMs: durationMs,
    source: source,
    sourceId: id,
    isrc: isrc,
    artworkUrl: 'https://lh3.googleusercontent.com/sample=w544-h544-l90-rj',
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Pass 1 Task 1 - Auth boundary probe, IPv4 memory & hedged coalesce', () {
    test('IPv4 network-key memory caps at 16 networks and clears after 30m cooldown', () async {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      var now = DateTime.utc(2026, 12, 20, 12, 0);
      var currentNet = 'wifi:HomeNet';

      final mem = Ipv4NetworkMemory(
        networkSignatureResolver: () async => currentNet,
        clock: () => now,
      );

      expect(await mem.shouldPreferIpv4(), isFalse);
      await mem.markCurrentNetworkIpv4();
      expect(await mem.shouldPreferIpv4(), isTrue);

      // Different network starts fresh.
      currentNet = 'wifi:OfficeNet';
      expect(await mem.shouldPreferIpv4(), isFalse);

      // Advance past 30-minute trial cooldown -> HomeNet resets dual-stack trial.
      currentNet = 'wifi:HomeNet';
      now = now.add(const Duration(minutes: 31));
      expect(await mem.shouldPreferIpv4(), isFalse);

      // Eviction cap at 16 networks.
      for (var i = 0; i < 20; i++) {
        currentNet = 'cell:net_$i';
        await mem.markCurrentNetworkIpv4();
      }
      currentNet = 'cell:net_0';
      expect(await mem.shouldPreferIpv4(), isFalse);
      currentNet = 'cell:net_19';
      expect(await mem.shouldPreferIpv4(), isTrue);
    });

    test('InnerTube 1 MiB auth-boundary byte probe sends Range: bytes=1048576-1064959', () async {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      final recordedRanges = <String>[];
      final playerDio = Dio()
        ..httpClientAdapter = _MockAdapter((opts, _, _) async {
          if (opts.uri.toString().contains('/youtubei/v1/player')) {
            return _jsonBody({
              'playabilityStatus': {'status': 'OK'},
              'streamingData': {
                'adaptiveFormats': [
                  {
                    'itag': 251,
                    'url':
                        'https://rr1---sn-sample.googlevideo.com/videoplayback?clen=4200000',
                    'mimeType': 'audio/webm; codecs="opus"',
                    'bitrate': 160000,
                    'contentLength': '4200000',
                  },
                ],
              },
            });
          }
          return _jsonBody({}, status: 404);
        });
      final probeDio = Dio()
        ..httpClientAdapter = _MockAdapter((opts, _, _) async {
          final r = opts.headers['Range']?.toString() ?? '';
          recordedRanges.add(r);
          return ResponseBody.fromBytes(
            Uint8List(16384),
            206,
            headers: {
              Headers.contentTypeHeader: ['audio/webm; codecs="opus"'],
              'content-range': ['bytes 1048576-1064959/4200000'],
            },
          );
        });

      final provider = InnerTubeProvider(
        dio: playerDio,
        probeDio: probeDio,
        verifyStreamBytes: true,
        fetchVisitorData: false,
      );

      final resolved = await provider.resolveStream(
        const Track(
          id: 'youtube:J7p4bzqLvCw',
          title: 'Boundary Song',
          artist: 'Test Artist',
          durationMs: 210000,
          source: 'youtube',
          sourceId: 'J7p4bzqLvCw',
        ),
        quality: AudioQualityPreset.high,
      );

      expect(resolved, isNotNull);
      expect(recordedRanges, contains('bytes=1048576-1064959'));
    });

    test('StreamResolver coalesces duplicate concurrent resolve() and hedges slow primary at 1.5s', () async {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);

      final slowPrimary = _DelayedProvider(
        sourceKey: 'youtube',
        delay: const Duration(milliseconds: 220),
        result: const ResolvedStream(
          uri: 'https://cdn.example/yt_slow.m4a',
          isLocal: false,
          source: 'youtube',
          bitrateKbps: 128,
          format: 'm4a',
        ),
      );
      final fastBackup = _DelayedProvider(
        sourceKey: 'jiosaavn',
        delay: const Duration(milliseconds: 10),
        result: const ResolvedStream(
          uri: 'https://cdn.example/jio_fast.m4a',
          isLocal: false,
          source: 'jiosaavn',
          bitrateKbps: 320,
          format: 'm4a',
        ),
      );

      final resolver = StreamResolver(
        downloadsDao: db.downloadsDao,
        tracksDao: db.tracksDao,
        settingsDao: db.settingsDao,
        providers: [slowPrimary, fastBackup],
        hedgeDelay: const Duration(milliseconds: 40),
      );

      final t = _track('coal_1');
      final results = await Future.wait([
        resolver.resolve(t),
        resolver.resolve(t),
      ]);

      expect(results[0]?.source, 'jiosaavn');
      expect(results[1]?.source, 'jiosaavn');
      expect(slowPrimary.resolveCalls, 1);
      expect(fastBackup.resolveCalls, 1);
    });
  });

  group('Pass 1 Task 2 - Multi-URL Addons, Hardware Gate & OpenSubsonic', () {
    test('Preserves addon URL path prefix, detects BitChord auth 401, and obeys 429 quietUntil', () async {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      var now = DateTime.utc(2026, 12, 20, 12, 0);
      var callCount = 0;

      final dio = Dio()
        ..httpClientAdapter = _MockAdapter((opts, _, _) async {
          callCount++;
          if (opts.uri.toString().contains('/bitchord/manifest.json')) {
            return _jsonBody(
              {'error': 'auth_required'},
              status: 401,
              headers: {
                'www-authenticate': ['BitChord-Attestation realm="addon"'],
              },
            );
          }
          if (opts.uri.toString().contains('/ratelimit/manifest.json')) {
            return _jsonBody({'error': 'too many'}, status: 429);
          }
          return _jsonBody({
            'name': 'HiFi Bridge',
            'version': '1.0.0',
          });
        });

      final addon = LosslessAddonProvider(
        dio: dio,
        clock: () => now,
      );

      expect(
        LosslessAddonProvider.normalizeBaseUrl('https://host.example/s1/manifest.json'),
        'https://host.example/s1',
      );

      final authManifest = await addon.validateConnection('https://host.example/bitchord');
      expect(authManifest?.requiresBitchordAuth, isTrue);

      final limited = await addon.validateConnection('https://host.example/ratelimit');
      expect(limited, isNull);
      final callsAtLimit = callCount;
      // Within shared quiet window: zero network requests sent.
      await addon.validateConnection('https://host.example/ratelimit');
      expect(callCount, callsAtLimit);
    });

    test('LosslessHardwareGate distinguishes LDAC vs AAC & FormatVerification never fakes LOSSLESS', () {
      const ldac = AudioOutputCapabilities(
        supportsLossless: true,
        routeKind: 'bluetooth_a2dp',
        codecName: 'LDAC',
        sampleRateHz: 96000,
      );
      const aac = AudioOutputCapabilities(
        supportsLossless: false,
        routeKind: 'bluetooth_a2dp',
        codecName: 'AAC',
        sampleRateHz: 44100,
      );
      expect(ldac.supportsLossless, isTrue);
      expect(aac.supportsLossless, isFalse);

      const downgraded = ResolvedStream(
        uri: 'https://yt.example/audio.webm',
        isLocal: false,
        source: 'youtube',
        bitrateKbps: 160,
        format: 'opus',
        claimedFormat: 'flac',
      );
      final badge = StreamFormatVerification.evaluate(downgraded);
      expect(badge.badgeLabel.toUpperCase(), isNot(contains('LOSSLESS')));
      expect(badge.badgeLabel.toUpperCase(), isNot(contains('FLAC')));
      expect(badge.wasDowngraded, isTrue);
    });

    test('OpenSubsonic fails over to alternateUrl, computes salted MD5 token & uses format=raw', () async {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      final dio = Dio()
        ..httpClientAdapter = _MockAdapter((opts, _, _) async {
          final uri = opts.uri.toString();
          if (uri.startsWith('https://primary.down.local')) {
            throw DioException.connectionTimeout(
              requestOptions: opts,
              timeout: const Duration(seconds: 2),
            );
          }
          if (uri.contains('/rest/ping.view')) {
            return _jsonBody({
              'subsonic-response': {'status': 'ok', 'version': '1.16.1'},
            });
          }
          if (uri.contains('/rest/getSong.view')) {
            return _jsonBody({
              'subsonic-response': {
                'status': 'ok',
                'song': {'id': 'song_77', 'suffix': 'flac', 'bitRate': 1411},
              },
            });
          }
          return _jsonBody({}, status: 404);
        });

      final provider = OpenSubsonicProvider(dio: dio);
      const cfg = OpenSubsonicConfig(
        primaryUrl: 'https://primary.down.local',
        alternateUrl: 'https://backup.home.local',
        username: 'ved',
        password: 'secret-password',
        enabled: true,
      );
      await provider.saveConfig(cfg);

      final ping = await provider.testConnection(cfg);
      expect(ping.ok, isTrue);
      expect(ping.connectedUrl, 'https://backup.home.local');

      final auth = provider.buildAuthParams(cfg);
      expect(auth['t']?.length, 32);
      expect(auth['s']?.isNotEmpty, isTrue);
      expect(auth['u'], 'ved');

      final stream = await provider.resolveStream(
        const Track(
          id: 'opensubsonic:song_77',
          title: 'Starlight Test',
          artist: 'Artist',
          durationMs: 200000,
          source: 'opensubsonic',
          sourceId: 'song_77',
        ),
        quality: AudioQualityPreset.lossless,
        forDownload: true,
      );
      expect(stream, isNotNull);
      expect(stream!.uri, contains('https://backup.home.local/rest/stream.view'));
      expect(stream.uri, contains('format=raw'));
      expect(stream.isVerifiedLossless, isTrue);
    });
  });

  group('Pass 1 Task 3 - Lyrics Waterfall, TTML Syllables, Duets & Gaps', () {
    test('TTML glues syllables without spaces, flips >=85% right-aligned duets & inserts >=4s gap', () {
      const ttml = '''
<tt xmlns="http://www.w3.org/ns/ttml" xmlns:ttm="http://www.w3.org/ns/ttml#metadata">
  <head>
    <metadata>
      <ttm:agent type="person" xml:id="v2"/>
      <ttm:agent type="person" xml:id="v1"/>
    </metadata>
  </head>
  <body>
    <div>
      <p begin="00:01.000" end="00:03.000" ttm:agent="v1">
        <span begin="00:01.000" end="00:01.400">Hel</span><span begin="00:01.400" end="00:02.000">lo</span>
        <span begin="00:02.100" end="00:02.900">world</span>
        <span ttm:role="x-bg" begin="00:02.200" end="00:02.800">(echo)</span>
      </p>
      <p begin="00:03.200" end="00:05.000" ttm:agent="v1">Second line</p>
      <p begin="00:05.200" end="00:06.500" ttm:agent="v1">Third line</p>
      <p begin="00:06.700" end="00:07.800" ttm:agent="v1">Fourth line</p>
      <p begin="00:08.000" end="00:09.000" ttm:agent="v1">Fifth line</p>
      <p begin="00:09.200" end="00:10.000" ttm:agent="v1">Sixth line</p>
      <p begin="00:15.500" end="00:17.500" ttm:agent="v2">After gap</p>
    </div>
  </body>
</tt>
''';
      final parsed = TtmlLyricsParser.parse(ttml, trackDurationMs: 25000);
      expect(parsed.lines, isNotEmpty);

      final first = parsed.lines.first;
      expect(first.words.first.text, 'Hello');
      expect(first.words.first.syllables.length, 2);
      expect(first.backgroundLine?.text, '(echo)');

      // 6 of 7 lines share primary agent -> flipped so majority sits on left (`start`), guest on right (`end`).
      final afterGap = parsed.lines.last;
      expect(first.alignment, LyricAlignment.start);
      expect(afterGap.alignment, LyricAlignment.end);
      expect(parsed.lines.any((l) => l.isGap), isTrue);
    });

    test('LRC parser splits [bg:...] rows and rejects KuGou instrumental stub', () {
      const kugouStub = '[00:00.00]纯音乐，请欣赏';
      expect(LrcParser.isKuGouInstrumentalNotice(kugouStub), isTrue);

      const lrc = '[00:01.00]Main vocal line\n[00:01.50][bg:Backing vocal]\n[00:02.00]\n[00:07.00]After pause';
      final doc = LrcParser.parse(
        trackId: 't_lrc',
        syncedLrc: lrc,
        trackDurationMs: 25000,
      );
      expect(doc.lines.first.backgroundLine?.text, 'Backing vocal');
      expect(doc.lines.any((l) => l.isGap), isTrue);
    });

    test('Waterfall passes ISRC from BiniLyrics to LrcRed and uses MELO User-Agent on Genius', () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);

      final capturedLrcRedUrls = <String>[];
      String? capturedGeniusUa;
      final dio = Dio()
        ..httpClientAdapter = _MockAdapter((opts, _, _) async {
          final url = opts.uri.toString();
          if (url.contains('lyrics-api.binimum.org')) {
            return _jsonBody({'isrc': 'USRC12345678'});
          }
          if (url.startsWith('https://lrc.red')) {
            capturedLrcRedUrls.add(url);
            return ResponseBody.fromString('', 404);
          }
          if (url.contains('genius.com/api/search/multi')) {
            capturedGeniusUa = opts.headers['User-Agent']?.toString();
            return _jsonBody({
              'response': {
                'sections': [
                  {
                    'type': 'song',
                    'hits': [
                      {
                        'result': {
                          'url': 'https://genius.com/test-lyrics',
                          'path': '/Artist-a-midnight-track-lyrics',
                          'title': 'Midnight Track',
                          'artist_names': 'Artist A',
                        },
                      },
                    ],
                  },
                ],
              },
            });
          }
          if (url.startsWith('https://genius.com/')) {
            return ResponseBody.fromString(
              '<div data-lyrics-container="true">Line one<br/>Line two</div>',
              200,
              headers: {Headers.contentTypeHeader: ['text/html']},
            );
          }
          return _jsonBody({}, status: 404);
        });

      final service = LrclibService(
        dio: dio,
        lyricsDao: db.lyricsDao,
      );

      final doc = await service.getLyrics(
        _track('lyr_1', title: 'Midnight Track', artist: 'Artist A'),
      );

      expect(capturedLrcRedUrls.any((u) => u.contains('USRC12345678')), isTrue);
      expect(capturedGeniusUa, contains('MELO'));
      expect(doc?.plainLyrics, contains('Line one'));
    });
  });

  group('Pass 1 Task 4 - Bounded Queue Windowing & Radio Artist Caps', () {
    test('BoundedQueuePlanner slices 1000-track playlist to WINDOW_AHEAD=25, refills at LOW_WATER=12 & preserves user queue', () {
      final tracks = List<Track>.generate(1000, (i) => _track('q_$i'));
      final flags = List<bool>.filled(1000, false);

      final slice = BoundedQueuePlanner.buildMediaSessionSlice(tracks, 60);
      // 50 history + 1 active + 25 ahead = 76 max
      expect(slice.startIndex, 10);
      expect(slice.endExclusive, 86);
      expect(slice.tracks.length, 76);

      expect(BoundedQueuePlanner.needsRefill(25, 11), isFalse); // 13 ahead >= 12
      expect(BoundedQueuePlanner.needsRefill(25, 12), isFalse); // 12 ahead >= 12
      expect(BoundedQueuePlanner.needsRefill(25, 13), isTrue);  // 11 ahead < 12

      final shuffleRes = BoundedQueuePlanner.shuffleUpcomingPreservingUserQueue(
        tracks: tracks.sublist(0, 20),
        autoplayFlags: flags.sublist(0, 20),
        currentIndex: 2,
        userQueueCount: 3,
      );
      // Pinned user queue indices 3, 4, 5 stay verbatim after active index 2.
      expect(shuffleRes.tracks[3].id, 'q_3');
      expect(shuffleRes.tracks[4].id, 'q_4');
      expect(shuffleRes.tracks[5].id, 'q_5');
    });

    test('Radio batch deduplicates overlapping artist variants and caps at PER_ARTIST=2, SEED=4', () async {
      final candidates = <Track>[
        _track('v1', title: 'Same Track (Official Video)', artist: 'Alpha Artist'),
        _track('a1', title: 'Same Track', artist: 'Alpha Artist, Featured Singer'),
        for (var i = 0; i < 6; i++)
          _track('seed_$i', title: 'Seed Song $i', artist: 'Seed Singer'),
        for (var i = 0; i < 5; i++)
          _track('other_$i', title: 'Other Song $i', artist: 'Guest Singer'),
        for (var i = 0; i < 4; i++)
          _track('fresh_$i', title: 'Fresh Song $i', artist: 'Artist $i'),
      ];

      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final radio = RadioService(
        innerTube: InnerTubeProvider(dio: Dio()),
        libraryDao: db.libraryDao,
      );
      final out = await radio.filterAndRankBatchForTest(
        candidates,
        seedTrack: _track('seed_main', title: 'Main Seed', artist: 'Seed Singer'),
        limit: 20,
      );

      final seedCount = out.where((t) => t.artist == 'Seed Singer').length;
      final guestCount = out.where((t) => t.artist == 'Guest Singer').length;
      final sameTitleCount = out
          .where((t) => t.title.toLowerCase().startsWith('same track'))
          .length;

      expect(seedCount, lessThanOrEqualTo(4));
      expect(guestCount, lessThanOrEqualTo(2));
      expect(sameTitleCount, 1);
    });
  });
}
