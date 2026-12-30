import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mobile/audio/audio_providers.dart';
import 'package:mobile/audio/cache_manager.dart';
import 'package:mobile/core/constants/app_constants.dart';
import 'package:mobile/core/recommendations/recommendation_engine.dart';
import 'package:mobile/core/utils/formatters.dart';
import 'package:mobile/data/db/app_database.dart';
import 'package:mobile/data/lyrics/lrclib_service.dart';
import 'package:mobile/data/models/download_item.dart';
import 'package:mobile/data/models/track.dart';
import 'package:mobile/data/providers/innertube_provider.dart';
import 'package:mobile/data/providers/po_token_service.dart';
import 'package:mobile/data/providers/remote_client_config.dart';
import 'package:mobile/data/services/fresh_finds_service.dart';
import 'package:mobile/data/services/listening_insights_service.dart';
import 'package:mobile/data/services/release_year_cache.dart';
import 'package:mobile/features/insights/listening_insights_screen.dart';
import 'package:mobile/theme/oled_theme.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

class _MockAdapter implements HttpClientAdapter {
  _MockAdapter(this.onFetch);
  final Future<ResponseBody> Function(RequestOptions options) onFetch;
  final List<RequestOptions> requests = [];

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) {
    requests.add(options);
    return onFetch(options);
  }

  @override
  void close({bool force = false}) {}
}

ResponseBody _json(Object body, [int status = 200]) => ResponseBody.fromString(
  jsonEncode(body),
  status,
  headers: {
    Headers.contentTypeHeader: [Headers.jsonContentType],
  },
);

class _FakeInnerTube extends InnerTubeProvider {
  _FakeInnerTube({
    required this.onRegionalSearch,
    this.yearLookup,
    this.albumYearLookup,
  }) : super(verifyStreamBytes: false);

  final Future<List<Track>> Function(String query, String gl, String hl)
  onRegionalSearch;
  final Map<String, int?>? yearLookup;
  final Map<String, int?>? albumYearLookup;
  final List<({String query, String gl, String hl})> calls = [];
  final List<String> albumIds = [];

  @override
  Future<List<Track>> searchStudioAudioRegional(
    String query, {
    int limit = 10,
    CancelToken? cancelToken,
    String gl = 'US',
    String hl = 'en',
  }) async {
    calls.add((query: query, gl: gl, hl: hl));
    return onRegionalSearch(query, gl, hl);
  }

  @override
  Future<int?> fetchAlbumReleaseYear(String albumId, {CancelToken? cancelToken}) async {
    albumIds.add(albumId);
    return albumYearLookup?[albumId];
  }

  @override
  Future<int?> lookupTrackReleaseYear({
    required String title,
    required String artist,
    String gl = 'US',
    String hl = 'en',
    CancelToken? cancelToken,
  }) async {
    return yearLookup?['$artist|$title'] ?? yearLookup?[title];
  }
}

Track _t(
  String id,
  String title,
  String artist, {
  int durationMs = 210000,
  int? releaseYear,
  String? album,
  String? albumId,
}) => Track(
  id: 'yt:$id',
  title: title,
  artist: artist,
  album: album,
  durationMs: durationMs,
  source: 'youtube',
  sourceId: id,
  releaseYear: releaseYear,
  albumId: albumId,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  // ───────────────────────── TASK 1 ─────────────────────────
  group('v1.1.5 Task 1 — Opus priority, PO token, LRU cache', () {
    test('InnerTube prefers itag 251 Opus over 140 m4a and falls back cleanly', () async {
      Future<List<Map<String, dynamic>>> formatsFor(bool includeOpus) async {
        final adapter = _MockAdapter((options) async {
          return _json({
            'playabilityStatus': {'status': 'OK'},
            'streamingData': {
              'adaptiveFormats': [
                if (includeOpus)
                  {
                    'itag': 251,
                    'url':
                        'https://rr1.googlevideo.com/videoplayback?itag=251&expire=1900000000',
                    'mimeType': 'audio/webm; codecs="opus"',
                    'bitrate': 160000,
                  },
                {
                  'itag': 140,
                  'url':
                      'https://rr1.googlevideo.com/videoplayback?itag=140&expire=1900000000',
                  'mimeType': 'audio/mp4; codecs="mp4a.40.2"',
                  'bitrate': 128000,
                },
              ],
            },
          });
        });
        final yt = InnerTubeProvider(
          dio: Dio()..httpClientAdapter = adapter,
          verifyStreamBytes: false,
          fetchVisitorData: false,
        );
        final stream = await yt.resolveStream(
          _t('vid1', 'Song', 'Artist'),
          quality: AudioQualityPreset.high,
        );
        return [
          {
            'format': stream?.format,
            'codec': stream?.codecLabel,
            'uri': stream?.uri,
          },
        ];
      }

      final withOpus = await formatsFor(true);
      expect(withOpus.single['format'], 'opus');
      expect(withOpus.single['codec'], 'OPUS');
      expect(withOpus.single['uri'], contains('itag=251'));

      final withoutOpus = await formatsFor(false);
      expect(withoutOpus.single['format'], 'm4a');
      expect(withoutOpus.single['codec'], 'M4A');
      expect(withoutOpus.single['uri'], contains('itag=140'));
    });

    test('RemoteClientConfig parses poTokenMode and clientPriority backward compatibly', () {
      final legacy = RemoteClientConfig.parse('{"clients":["VISIONOS"]}');
      expect(legacy.poTokenMode, PoTokenMode.lazyOn403);
      expect(legacy.clientPriority, RemoteClientConfig.defaultClientPriority);

      final custom = RemoteClientConfig.parse(
        jsonEncode({
          'poTokenMode': 'prefer_mweb',
          'clientPriority': [
            'mweb',
            'web_safari',
            'tv_samsung',
            'android_vr',
            'web_embedded',
          ],
        }),
      );
      expect(custom.poTokenMode, PoTokenMode.preferMweb);
      expect(custom.clientPriority, [
        'MWEB',
        'WEB_SAFARI',
        'TVHTML5_SIMPLY_EMBEDDED_PLAYER',
        'ANDROID_VR',
        'WEB_EMBEDDED_PLAYER',
      ]);
      expect(PoTokenMode.fromWire('off'), PoTokenMode.off);
    });

    test('PoTokenService caches GVS token for 6h, expires, and degrades cleanly', () async {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      var now = DateTime.utc(2026, 1, 1);
      var mintCalls = 0;
      final service = PoTokenService(
        sharedPreferencesFactory: SharedPreferences.getInstance,
        clock: () => now,
        nativeInvoker: (visitor, video, timeout) async {
          mintCalls++;
          return {
            'integrityToken': 'integrity-$video',
            'gvsPoToken': 'gvs-token-$video',
            'contentPoToken': 'content-token',
            'visitorData': visitor,
          };
        },
      );

      final first = await service.mintToken(visitorData: 'vis', videoId: 'vidA');
      expect(first, isNotNull);
      expect(mintCalls, 1);
      expect(await service.getOrMintGvsToken(visitorData: 'vis', videoId: 'vidB'), 'gvs-token-vidA');
      expect(mintCalls, 1);

      now = now.add(const Duration(hours: 7));
      expect(await service.getCachedToken(), isNull);
      final reMint = await service.getOrMintGvsToken(visitorData: 'vis', videoId: 'vidC');
      expect(reMint, 'gvs-token-vidC');
      expect(mintCalls, 2);

      await service.clearCache();
      expect(await service.getCachedToken(), isNull);

      final failing = PoTokenService(
        sharedPreferencesFactory: SharedPreferences.getInstance,
        nativeInvoker: (visitor, video, timeout) async {
          throw TimeoutException('webview timeout');
        },
      );
      expect(
        await failing.mintToken(visitorData: 'vis', videoId: 'vidX'),
        isNull,
      );
    });

    test('InnerTube lazy_on_403 mints token once, attaches serviceIntegrityDimensions + &pot=', () async {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      var mintCalls = 0;
      final poService = PoTokenService(
        sharedPreferencesFactory: SharedPreferences.getInstance,
        nativeInvoker: (visitor, video, timeout) async {
          mintCalls++;
          return {
            'integrityToken': 'integrity',
            'gvsPoToken': 'gvs-123',
            'contentPoToken': 'content-123',
            'visitorData': visitor,
          };
        },
      );
      final seenClients = <String>[];
      Map<String, dynamic>? mwebBody;
      final adapter = _MockAdapter((options) async {
        final data = options.data as Map<String, dynamic>;
        final client = (data['context'] as Map)['client'] as Map;
        final clientName = client['clientName'].toString();
        seenClients.add(clientName);
        if (clientName == 'MWEB') {
          mwebBody = data;
          return _json({
            'playabilityStatus': {'status': 'OK'},
            'streamingData': {
              'adaptiveFormats': [
                {
                  'itag': 251,
                  'url':
                      'https://rr1.googlevideo.com/videoplayback?itag=251&expire=1900000000',
                  'mimeType': 'audio/webm; codecs="opus"',
                  'bitrate': 160000,
                },
              ],
            },
          });
        }
        return _json({'playabilityStatus': {'status': 'UNPLAYABLE'}});
      });
      final yt = InnerTubeProvider(
        dio: Dio()..httpClientAdapter = adapter,
        verifyStreamBytes: false,
        fetchVisitorData: false,
        poTokenService: poService,
        clientConfig: const RemoteClientConfig(poTokenMode: PoTokenMode.lazyOn403),
      );
      final stream = await yt.resolveStream(
        _t('vid1', 'Song', 'Artist'),
        quality: AudioQualityPreset.high,
      );
      expect(stream, isNotNull);
      expect(stream!.format, 'opus');
      expect(stream.uri, contains('pot=gvs-123'));
      expect(mintCalls, 1);
      expect(mwebBody?['serviceIntegrityDimensions']?['poToken'], 'gvs-123');
      expect(seenClients.last, 'MWEB');

      // Second resolve reuses cached token (no second WebView mint).
      final stream2 = await yt.resolveStream(
        _t('vid2', 'Song 2', 'Artist'),
        quality: AudioQualityPreset.high,
      );
      expect(stream2, isNotNull);
      expect(mintCalls, 1);
    });

    test('InnerTube poTokenMode off never mints; prefer_mweb degrades gracefully on failure', () async {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      var mintCalls = 0;
      final poService = PoTokenService(
        nativeInvoker: (visitor, video, timeout) async {
          mintCalls++;
          throw TimeoutException('5s timeout');
        },
      );
      final seenClients = <String>[];
      final adapter = _MockAdapter((options) async {
        final data = options.data as Map<String, dynamic>;
        final client = (data['context'] as Map)['client'] as Map;
        final name = client['clientName'].toString();
        seenClients.add(name);
        if (name == 'MWEB') {
          return _json({'playabilityStatus': {'status': 'UNPLAYABLE'}});
        }
        return _json({
          'playabilityStatus': {'status': 'OK'},
          'streamingData': {
            'adaptiveFormats': [
              {
                'itag': 140,
                'url':
                    'https://rr1.googlevideo.com/videoplayback?itag=140&expire=1900000000',
                'mimeType': 'audio/mp4; codecs="mp4a.40.2"',
                'bitrate': 128000,
              },
            ],
          },
        });
      });

      final offYt = InnerTubeProvider(
        dio: Dio()..httpClientAdapter = adapter,
        verifyStreamBytes: false,
        fetchVisitorData: false,
        poTokenService: poService,
        clientConfig: const RemoteClientConfig(poTokenMode: PoTokenMode.off),
      );
      final offStream = await offYt.resolveStream(
        _t('vid3', 'Song 3', 'Artist'),
        quality: AudioQualityPreset.high,
      );
      expect(offStream, isNotNull);
      expect(offStream!.format, 'm4a');
      expect(mintCalls, 0);

      seenClients.clear();
      final preferYt = InnerTubeProvider(
        dio: Dio()..httpClientAdapter = adapter,
        verifyStreamBytes: false,
        fetchVisitorData: false,
        poTokenService: poService,
        clientConfig: const RemoteClientConfig(poTokenMode: PoTokenMode.preferMweb),
      );
      final fallback = await preferYt.resolveStream(
        _t('vid4', 'Song 4', 'Artist'),
        quality: AudioQualityPreset.high,
      );
      expect(fallback, isNotNull);
      expect(fallback!.format, 'm4a');
      expect(mintCalls, 1);
      expect(seenClients.first, 'MWEB');
      expect(seenClients.contains('VISIONOS'), isTrue);
    });

    test('Audio LRU cache defaults to 200 MB, enforces cap, and Clear Audio Cache leaves Downloads intact', () async {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      final db = AppDatabase(NativeDatabase.memory());
      final tempRoot = await Directory.systemTemp.createTemp('melo_v115_temp_');
      final docsRoot = await Directory.systemTemp.createTemp('melo_v115_docs_');
      addTearDown(() async {
        await db.close();
        if (await tempRoot.exists()) await tempRoot.delete(recursive: true);
        if (await docsRoot.exists()) await docsRoot.delete(recursive: true);
      });

      final dio = Dio();
      final lrclib = LrclibService(dio: dio, lyricsDao: db.lyricsDao);
      final manager = CacheManager(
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
      expect(await manager.getStreamCacheMaxBytes(), 200 * AppConstants.bytesPerMb);
      expect(AppConstants.streamCacheCapOptionsMb, [0, 100, 200, 500]);

      // Seed a cached stream, a completed download, and offline file.
      final cacheDir = await manager.getStreamCacheDir();
      final cached = File(
        p.join(cacheDir.path, '${MeloFormatters.sanitizeFileName('yt:cache1')}.opus'),
      );
      await cached.writeAsBytes(Uint8List(1024));
      final audioDir = await manager.getDownloadsAudioDir();
      final downloaded = File(
        p.join(audioDir.path, 'Artist - Title [dQw4w9WgXcQ].opus'),
      );
      await downloaded.writeAsBytes(Uint8List(2048));
      final track = _t('dQw4w9WgXcQ', 'Title', 'Artist');
      await db.tracksDao.upsertTrack(track);
      await db.downloadsDao.upsertDownload(
        DownloadItem(
          trackId: track.id,
          filePath: downloaded.path,
          format: 'opus',
          sizeBytes: 2048,
          status: DownloadStatus.completed,
          progress: 1.0,
          downloadedAt: DateTime.now(),
        ),
      );

      // Cap = Off clears stream cache only.
      await db.settingsDao.setIntSetting(AppConstants.settingStreamCacheMaxMb, 0);
      expect(await manager.getStreamCacheMaxBytes(), 0);
      await manager.evictLruIfNeeded();
      expect(await cached.exists(), isFalse);
      expect(await downloaded.exists(), isTrue);
      expect(await db.downloadsDao.getCompletedDownload(track.id), isNotNull);

      // Explicit clear leaves Downloads untouched.
      await cached.writeAsBytes(Uint8List(1024));
      await manager.clearStreamCache();
      expect(await cached.exists(), isFalse);
      expect(await downloaded.exists(), isTrue);
      expect(await manager.getOfflineVaultSizeBytes(), greaterThan(0));
    });
  });

  // ───────────────────────── TASK 2 ─────────────────────────
  group('v1.1.5 Task 2 — Fresh Finds Old Songs strictly pre-2000', () {
    test('text filter rejects modern remake markers and modern years', () {
      final modern = [
        _t('a', 'Lofi Old Song', 'Modern Guy'),
        _t('b', 'Old Song (Slowed + Reverb)', 'Guy'),
        _t('c', 'Old Song Reprise', 'Guy'),
        _t('d', 'Classic Song 2023', 'Guy'),
        _t('e', 'Evergreen', 'Guy', album: 'Hits 2019'),
        _t('f', 'Old Song (2.0)', 'Guy'),
        _t('g', 'Classic Tune (Remix)', 'Guy'),
        _t('h', 'Song (8D Audio)', 'Guy'),
      ];
      for (final track in modern) {
        expect(
          FreshFindsService.passesOldSongsTextFilter(track),
          isFalse,
          reason: '${track.title} / ${track.album}',
        );
      }
      expect(
        FreshFindsService.passesOldSongsTextFilter(
          _t('ok', 'Classic Song', 'Old Artist', album: 'Golden Hits'),
        ),
        isTrue,
      );
    });

    test('Old Songs uses decade queries and rejects verified >= 2000, accepting < 2000 across English + Hindi', () async {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(() => db.close());
      final engine = RecommendationEngine(db: db, libraryDao: db.libraryDao);
      await engine.saveTasteProfile(
        languages: const ['English'],
        seedArtists: const [],
      );

      final fakeYears = {
        'Eighties Artist|Verified 1982': 1982,
        'Nineties Artist|Verified 1995': 1995,
        'Old Artist|Verified 2005': 2005,
        'Old Artist|Verified Bad Year': 2012,
        'Modern Artist|New Classic': 2023,
      };
      final albumYears = {'MPREb_old': 1978, 'MPREb_new': 2004};
      final fakeYt = _FakeInnerTube(
        yearLookup: fakeYears,
        albumYearLookup: albumYears,
        onRegionalSearch: (query, gl, hl) async {
          return [
            _t('inline_old', 'Inline 1975 Classic', 'Classic Artist', releaseYear: 1975),
            _t('inline_new', 'Inline 2001 Modern', 'Modern Artist', releaseYear: 2001),
            _t('album_old', 'Album Old Track', 'Album Artist', albumId: 'MPREb_old'),
            _t('album_new', 'Album New Track', 'Old Artist', albumId: 'MPREb_new'),
            _t('verified_1982', 'Verified 1982', 'Eighties Artist'),
            _t('verified_1995', 'Verified 1995', 'Nineties Artist'),
            _t('verified_2005', 'Verified 2005', 'Old Artist'),
            _t('modern_remake', 'Verified 1980 Lofi Cover', 'Old Artist'),
            _t('modern_rep', 'Classic Song Reprise', 'Modern Artist'),
            _t('year_title', 'Golden Tune 2023', 'Old Artist'),
            _t('search_bad', 'Verified Bad Year', 'Old Artist'),
            _t('search_new', 'New Classic', 'Modern Artist'),
          ];
        },
      );

      final service = FreshFindsService(
        libraryDao: db.libraryDao,
        downloadsDao: db.downloadsDao,
        engine: engine,
        innerTube: fakeYt,
      );

      final result = await service.loadFreshFinds(
        requestedLanguage: 'English',
        requestedGenre: FreshFindsGenre.old,
        forceRefresh: true,
      );
      expect(fakeYt.calls, isNotEmpty);
      expect(fakeYt.calls.every((c) => c.gl == 'US' && c.hl == 'en'), isTrue);
      expect(
        fakeYt.calls.any((c) => c.query.contains('1970s')),
        isTrue,
      );
      expect(
        fakeYt.calls.any((c) => c.query.contains('1980s')),
        isTrue,
      );
      expect(
        fakeYt.calls.any((c) => c.query.contains('1990s')),
        isTrue,
      );

      final ids = result.tracks.map((t) => t.id).toSet();
      expect(ids.containsAll([
        'yt:inline_old',
        'yt:album_old',
        'yt:verified_1982',
        'yt:verified_1995',
      ]), isTrue);
      expect(ids.contains('yt:inline_new'), isFalse);
      expect(ids.contains('yt:album_new'), isFalse);
      expect(ids.contains('yt:verified_2005'), isFalse);
      expect(ids.contains('yt:modern_remake'), isFalse);
      expect(ids.contains('yt:modern_rep'), isFalse);
      expect(ids.contains('yt:year_title'), isFalse);
      expect(ids.contains('yt:search_bad'), isFalse);
      expect(ids.contains('yt:search_new'), isFalse);

      // Local SQLite cache persists verified release years permanently.
      final cache = ReleaseYearCache(db);
      expect(await cache.get(ReleaseYearCache.albumKey('MPREb_old')), 1978);
      expect(await cache.get(ReleaseYearCache.albumKey('MPREb_new')), 2004);
      expect(
        await cache.get(ReleaseYearCache.trackKey('yt:inline_old', 'inline_old')),
        1975,
      );
      expect(
        await cache.get(ReleaseYearCache.trackKey('yt:verified_1982', 'verified_1982')),
        1982,
      );

      // Hindi mode passes gl=IN, hl=en and uses Hindi decade templates.
      final engineHi = RecommendationEngine(db: db, libraryDao: db.libraryDao);
      await engineHi.saveTasteProfile(
        languages: const ['Hindi'],
        seedArtists: const [],
      );
      final fakeHi = _FakeInnerTube(
        yearLookup: {'Hindi Old|Purana Geet': 1988},
        onRegionalSearch: (query, gl, hl) async => [
          _t('hi_old', 'Purana Geet', 'Hindi Old'),
          _t('hi_modern', 'New Bollywood 2022', 'Hindi New', releaseYear: 2022),
          _t('hi_remake', 'Lofi Purana Geet', 'Hindi New'),
        ],
      );
      final hiService = FreshFindsService(
        libraryDao: db.libraryDao,
        downloadsDao: db.downloadsDao,
        engine: engineHi,
        innerTube: fakeHi,
      );
      final hiResult = await hiService.loadFreshFinds(
        requestedLanguage: 'Hindi',
        requestedGenre: FreshFindsGenre.old,
        forceRefresh: true,
      );
      expect(fakeHi.calls.every((c) => c.gl == 'IN' && c.hl == 'en'), isTrue);
      expect(fakeHi.calls.any((c) => c.query.contains('bollywood') || c.query.contains('1970s')), isTrue);
      final hiIds = hiResult.tracks.map((t) => t.id).toSet();
      expect(hiIds.contains('yt:hi_old'), isTrue);
      expect(hiIds.contains('yt:hi_modern'), isFalse);
      expect(hiIds.contains('yt:hi_remake'), isFalse);
    });
  });

  // ───────────────────────── TASK 3 ─────────────────────────
  group('v1.1.5 Task 3 — Portable downloads, manifest, restore', () {
    test('portable filename sanitizes illegal chars, clamps length, keeps [videoId] + extension', () {
      final name = MeloFormatters.buildHumanReadableAudioFileName(
        artist: 'AC/DC: Rock?',
        title: 'Back "In Black" <Live> | ${'x' * 200}',
        ext: 'opus',
        videoId: 'dQw4w9WgXcQ',
      );
      expect(name.endsWith(' [dQw4w9WgXcQ].opus'), isTrue);
      expect(name.contains('/'), isFalse);
      expect(name.contains(':'), isFalse);
      expect(name.contains('?'), isFalse);
      expect(name.length, lessThanOrEqualTo(170));
    });

    testWidgets('download writes portable filename + manifest and scan restores with zero network', (tester) async {
      await tester.runAsync(() async {
        SharedPreferences.setMockInitialValues(<String, Object>{});
        final db = AppDatabase(NativeDatabase.memory());
        final tempRoot = await Directory.systemTemp.createTemp('melo_v115_dl_temp_');
        final docsRoot = await Directory.systemTemp.createTemp('melo_v115_dl_docs_');
        addTearDown(() async {
          await db.close();
          if (await tempRoot.exists()) await tempRoot.delete(recursive: true);
          if (await docsRoot.exists()) await docsRoot.delete(recursive: true);
        });
        await db.settingsDao.setBoolSetting(AppConstants.settingEncryptDownloads, false);

        final dio = Dio()
          ..httpClientAdapter = _MockAdapter((options) async {
            if (options.uri.host.contains('lrclib') ||
                options.uri.host.contains('unison') ||
                options.uri.host.contains('simpmusic')) {
              return ResponseBody.fromString('{}', 404);
            }
            return ResponseBody.fromBytes(Uint8List.fromList([1, 2, 3, 4, 5]), 200);
          });
        final lrclib = LrclibService(dio: dio, lyricsDao: db.lyricsDao);
        var resolveCalls = 0;
        CacheManager makeManager(AppDatabase database) {
          return CacheManager(
            dio: dio,
            downloadsDao: database.downloadsDao,
            tracksDao: database.tracksDao,
            settingsDao: database.settingsDao,
            lrclibService: lrclib,
            resolveForDownload: (
              _, {
              qualityOverride,
              forceRefresh = false,
              excludedSources = const <String>{},
              cancelToken,
            }) async {
              resolveCalls++;
              return const ResolvedStream(
                uri: 'https://rr1.googlevideo.com/videoplayback?itag=251',
                isLocal: false,
                format: 'opus',
                bitrateKbps: 160,
                source: 'youtube',
              );
            },
            tempDirProvider: () async => tempRoot,
            docsDirProvider: () async => docsRoot,
          );
        }

        final manager = makeManager(db);
        final track = Track(
          id: 'yt:dQw4w9WgXcQ',
          title: 'Portable Song',
          artist: 'Test Artist',
          album: 'Classic Album',
          durationMs: 210000,
          source: 'youtube',
          sourceId: 'dQw4w9WgXcQ',
          releaseYear: 1994,
        );
        final enq = await manager.enqueueDownload(track);
        expect(enq.accepted, isTrue);
        await manager.waitForIdleDownloads();
        resolveCalls = 0;

        final completed = await db.downloadsDao.getCompletedDownload(track.id);
        expect(completed, isNotNull);
        expect(completed!.isCompleted, isTrue);
        expect(p.basename(completed.filePath), 'Test Artist - Portable Song [dQw4w9WgXcQ].opus');
        expect(await File(completed.filePath).exists(), isTrue);

        final manifest = await manager.readLibraryManifest();
        expect(manifest.containsKey('dQw4w9WgXcQ'), isTrue);
        final entry = manifest['dQw4w9WgXcQ'] as Map<String, dynamic>;
        expect(entry['title'], 'Portable Song');
        expect(entry['artist'], 'Test Artist');
        expect(entry['codec'], 'opus');
        expect(entry['filename'], 'Test Artist - Portable Song [dQw4w9WgXcQ].opus');
        expect(entry['releaseYear'], 1994);

        // Fresh DB + same docs folder simulates a reinstall / phone switch.
        final db2 = AppDatabase(NativeDatabase.memory());
        addTearDown(() => db2.close());
        // Add a second portable file without manifest entry for fallback parsing.
        final audioDir = await manager.getDownloadsAudioDir();
        final extra = File(
          p.join(audioDir.path, 'Other Artist - Fallback Song [AbCdEfGhIjK].m4a'),
        );
        await extra.writeAsBytes(Uint8List.fromList([9, 8, 7]));

        final manager2 = makeManager(db2);
        final scan1 = await manager2.scanAndRestoreDownloadsFolder();
        expect(scan1.restored, 2);
        expect(scan1.alreadyInLibrary, 0);
        expect(resolveCalls, 0);

        final restoredMain = await db2.downloadsDao.getCompletedDownload('yt:dQw4w9WgXcQ');
        expect(restoredMain, isNotNull);
        expect(restoredMain!.filePath, completed.filePath);
        final extraTrackId = 'yt:AbCdEfGhIjK';
        final restoredExtra = await db2.downloadsDao.getCompletedDownload(extraTrackId);
        expect(restoredExtra, isNotNull);
        expect(restoredExtra!.filePath, extra.path);
        final extraTrack = await db2.tracksDao.getTrackById(extraTrackId);
        expect(extraTrack?.artist, 'Other Artist');
        expect(extraTrack?.title, 'Fallback Song');

        // Re-scan deduplicates and still makes zero network calls.
        final scan2 = await manager2.scanAndRestoreDownloadsFolder();
        expect(scan2.restored, 0);
        expect(scan2.alreadyInLibrary, 2);
        expect(resolveCalls, 0);
      });
    });
  });

  // ───────────────────────── TASK 4 ─────────────────────────
  group('v1.1.5 Task 4 — Listening Insights math', () {
    final now = DateTime(2026, 6, 15, 12);
    PlayEvent ev(
      String id,
      String artist,
      DateTime at, {
      int playedMs = 200000,
      int durationMs = 200000,
      bool skipped = false,
      int? skipPositionMs,
      String? context,
      int? year,
      String? title,
    }) => PlayEvent(
      trackId: id,
      title: title ?? 'Song $id',
      artist: artist,
      playedAt: at,
      playedMs: playedMs,
      durationMs: durationMs,
      skipped: skipped,
      skipPositionMs: skipPositionMs,
      sourceContext: context,
      releaseYear: year,
    );

    test('Shannon entropy bounds + tiers, Gini/Pareto, Lorenz', () {
      final equal = ListeningInsightsMath.compute(
        [
          ev('a', 'A', now.subtract(const Duration(hours: 1))),
          ev('b', 'B', now.subtract(const Duration(hours: 2))),
          ev('c', 'C', now.subtract(const Duration(hours: 3))),
        ],
        timeframe: InsightsTimeframe.d7,
        now: now,
      );
      expect(equal.tasteRangeScore, closeTo(100, 0.01));
      expect(equal.tasteTier, 'Explorer');
      expect(equal.tasteUnlock.unlocked, isTrue);

      final dominant = ListeningInsightsMath.compute(
        [
          for (var i = 0; i < 50; i++)
            ev('a$i', 'A', now.subtract(Duration(minutes: i + 1))),
          ev('b', 'B', now.subtract(const Duration(hours: 2))),
          ev('c', 'C', now.subtract(const Duration(hours: 3))),
          ev('d', 'D', now.subtract(const Duration(hours: 4))),
          ev('e', 'E', now.subtract(const Duration(hours: 5))),
          ev('f', 'F', now.subtract(const Duration(hours: 6))),
        ],
        timeframe: InsightsTimeframe.d7,
        now: now,
      );
      expect(dominant.tasteRangeScore, inInclusiveRange(0, 100));
      expect(dominant.tasteRangeScore, lessThan(35));
      expect(dominant.tasteTier, 'Loyalist');
      expect(dominant.gini, greaterThan(0));
      expect(dominant.gini, inInclusiveRange(0, 1));
      expect(dominant.paretoLabel, contains('Top 1 artists'));
      expect(dominant.paretoSharePct, closeTo(90.9, 0.2));
      expect(dominant.lorenzPoints.first.x, 0);
      expect(dominant.lorenzPoints.last.x, 1);
      expect(dominant.lorenzPoints.last.y, 1);

      final sparse = ListeningInsightsMath.compute(
        [ev('x', 'Solo', now.subtract(const Duration(hours: 1)))],
        timeframe: InsightsTimeframe.d7,
        now: now,
      );
      expect(sparse.tasteUnlock.unlocked, isFalse);
      expect(sparse.innerCircleUnlock.unlocked, isFalse);
      expect(sparse.phaseUnlock.unlocked, isFalse);
      expect(sparse.riseUnlock.unlocked, isFalse);
      expect(sparse.eraUnlock.unlocked, isFalse);
    });

    test('completion %, median skip, never skipped, quick skips', () {
      final plays = <PlayEvent>[
        for (var i = 0; i < 5; i++)
          ev(
            'keeper',
            'Artist',
            now.subtract(Duration(hours: i + 1)),
            playedMs: 100000,
            durationMs: 100000,
            title: 'Keeper',
          ),
        ev(
          'skip1',
          'Artist',
          now.subtract(const Duration(hours: 8)),
          playedMs: 12000,
          durationMs: 100000,
          skipped: true,
          skipPositionMs: 12000,
          title: 'Quick One',
        ),
        ev(
          'skip2',
          'Artist',
          now.subtract(const Duration(hours: 9)),
          playedMs: 24000,
          durationMs: 100000,
          skipped: true,
          skipPositionMs: 24000,
          title: 'Quick Two',
        ),
      ];
      final s = ListeningInsightsMath.compute(
        plays,
        timeframe: InsightsTimeframe.d7,
        now: now,
      );
      // played sum = 500000 + 12000 + 24000 = 536000 / 700000 = 76.57%
      expect(s.weightedCompletionPct, closeTo(76.57, 0.1));
      expect(s.fullListenPct, closeTo(5 * 100 / 7, 0.2));
      expect(s.medianSkipMs, 18000);
      expect(s.neverSkipped.map((e) => e.title), contains('Keeper'));
      expect(s.quickSkips.map((e) => e.title), containsAll(['Quick One', 'Quick Two']));
    });

    test('Phase vs Forever separates flash obsessions from always in rotation', () {
      final plays = <PlayEvent>[
        // Flash: 4 plays in 4 days, ~30 days ago, then zero.
        for (var i = 0; i < 4; i++)
          ev(
            'flash',
            'Flash Artist',
            now.subtract(Duration(days: 30 - i, hours: 1)),
            title: 'Flash Song',
          ),
        // Always: 6 plays across 28 days, max gap 7 days.
        for (var i = 0; i < 6; i++)
          ev(
            'steady',
            'Steady Artist',
            now.subtract(Duration(days: 28 - i * 5, hours: 2)),
            title: 'Steady Song',
          ),
      ];
      final s = ListeningInsightsMath.compute(
        plays,
        timeframe: InsightsTimeframe.d90,
        now: now,
      );
      expect(s.phaseUnlock.unlocked, isTrue);
      expect(s.flashObsessions, contains('Flash Song'));
      expect(s.alwaysInRotation, contains('Steady Song'));
    });

    test('Keeper rate funnel tracks discovery retention', () {
      final plays = <PlayEvent>[
        ev('a', 'Artist A', now.subtract(const Duration(days: 5)), context: 'fresh_finds', title: 'A'),
        ev('a', 'Artist A', now.subtract(const Duration(days: 4)), context: 'library', title: 'A'),
        ev('a', 'Artist A', now.subtract(const Duration(days: 3)), context: 'library', title: 'A'),
        ev('b', 'Artist B', now.subtract(const Duration(days: 3)), context: 'radio', title: 'B'),
        ev('c', 'Artist C', now.subtract(const Duration(days: 2)), context: 'fresh_finds', title: 'C'),
        ev('c', 'Artist C', now.subtract(const Duration(days: 1)), context: 'library', title: 'C'),
      ];
      final s = ListeningInsightsMath.compute(
        plays,
        timeframe: InsightsTimeframe.d7,
        now: now,
      );
      expect(s.keeperCohortSize, 3);
      expect(s.keeperRatePct, closeTo(66.67, 0.2));
      expect(s.keeperFiveRatePct, 0);
      expect(s.keeperUnlock.unlocked, isTrue);
    });

    test('7x24 clock peak window, longest run, avg session', () {
      // Monday 2026-06-15 is 'now' day; construct events at 23:00 / 00:00.
      final day = DateTime(2026, 6, 15);
      final plays = <PlayEvent>[
        ev('a', 'A', day.subtract(const Duration(hours: 1)), playedMs: 300000), // Mon 23:00? now=12 -> use explicit
      ];
      final explicit = <PlayEvent>[
        // Mon 23:57 start -> crosses midnight, within 10 min gaps -> one session
        ev('m1', 'A', DateTime(2026, 6, 15, 23, 57), playedMs: 300000, durationMs: 300000),
        ev('m2', 'A', DateTime(2026, 6, 15, 23, 59), playedMs: 300000, durationMs: 300000),
        // Tue 00:05 within 10 min of m2 end -> same session
        ev('m3', 'B', DateTime(2026, 6, 16, 0, 5), playedMs: 300000, durationMs: 300000),
        // Separate session next day with >10 min gap
        ev('t1', 'A', DateTime(2026, 6, 17, 14, 0), playedMs: 120000, durationMs: 200000, skipped: true, skipPositionMs: 120000),
        // 5 more plays at 15:00 for peak window clarity? keep clock cells verified
      ];
      final s = ListeningInsightsMath.compute(
        explicit,
        timeframe: InsightsTimeframe.allTime,
        now: DateTime(2026, 6, 18, 12),
      );
      expect(plays, isNotEmpty);
      expect(s.clockMatrix[0][23], 2); // Monday 23h
      expect(s.clockMatrix[1][0], 1); // Tuesday 00h
      expect(s.clockMatrix[2][14], 1);
      expect(s.peakWindowLabel, contains('PM'));
      expect(s.longestRunMs, greaterThanOrEqualTo(Duration(minutes: 12).inMilliseconds));
      expect(s.avgSessionTracks, closeTo(2.0, 0.01));
      expect(s.clockUnlock.unlocked, isTrue);
    });

    test('On the Rise period-over-period velocity and Your Eras decades', () {
      final plays = <PlayEvent>[
        // Active window = last 7d (June 8..15); previous = May 31..June 8.
        ev('old', 'Seed', now.subtract(const Duration(days: 20)), year: 1975),
        ev('p1', 'Riser', now.subtract(const Duration(days: 10))),
        ev('p2', 'Riser', now.subtract(const Duration(days: 9))),
        ev('a1', 'Riser', now.subtract(const Duration(days: 5))),
        ev('a2', 'Riser', now.subtract(const Duration(days: 4))),
        ev('a3', 'Riser', now.subtract(const Duration(days: 3))),
        ev('a4', 'Riser', now.subtract(const Duration(days: 2))),
        ev('a5', 'Riser', now.subtract(const Duration(days: 1))),
        ev('c1', 'Cooler', now.subtract(const Duration(days: 10))),
        ev('c2', 'Cooler', now.subtract(const Duration(days: 9))),
        ev('c3', 'Cooler', now.subtract(const Duration(days: 2))),
        ev('y1', 'Era', now.subtract(const Duration(days: 1, hours: 2)), year: 1985),
        ev('y2', 'Era', now.subtract(const Duration(days: 1, hours: 3)), year: 1995),
        ev('y3', 'Era', now.subtract(const Duration(days: 1, hours: 4)), year: 2005),
        ev('y4', 'Era', now.subtract(const Duration(days: 1, hours: 5)), year: 2015),
        ev('y5', 'Era', now.subtract(const Duration(days: 1, hours: 6)), year: 2022),
      ];
      final s = ListeningInsightsMath.compute(
        plays,
        timeframe: InsightsTimeframe.d7,
        now: now,
      );
      expect(s.riseUnlock.unlocked, isTrue);
      final riser = s.risingArtists.firstWhere((a) => a.artist == 'Riser');
      expect(riser.deltaPct, closeTo(150.0, 0.01));
      final cooler = s.coolingArtists.firstWhere((a) => a.artist == 'Cooler');
      expect(cooler.deltaPct, closeTo(-50.0, 0.5));
      expect(s.eraUnlock.unlocked, isTrue);
      expect(s.eraCounts['1980s'], greaterThanOrEqualTo(1));
      expect(s.eraCounts['1990s'], greaterThanOrEqualTo(1));
      expect(s.eraCounts['2000s'], greaterThanOrEqualTo(1));
      expect(s.eraCounts['2010s'], greaterThanOrEqualTo(1));
    });

    test('daily streak counts consecutive local days', () {
      final base = DateTime(2026, 6, 15, 12);
      final plays = [
        ev('1', 'A', base.subtract(const Duration(days: 2))),
        ev('2', 'A', base.subtract(const Duration(days: 1))),
        ev('3', 'A', base),
      ];
      final s = ListeningInsightsMath.compute(
        plays,
        timeframe: InsightsTimeframe.d7,
        now: base,
      );
      expect(s.dailyStreak, 3);
    });

    testWidgets('ListeningInsightsScreen renders cleanly with neutral styling', (tester) async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(() async {
        await tester.runAsync(() => db.close());
      });
      await tester.runAsync(() async {
        final t1 = _t('t1', 'Classic One', 'Artist One');
        await db.tracksDao.upsertTrack(t1);
        for (var i = 0; i < 3; i++) {
          await db.libraryDao.recordHistory(
            trackId: t1.id,
            playedDurationMs: 200000,
            trackDurationMs: 200000,
            playedAtEpochSec:
                DateTime.now().subtract(Duration(days: i)).millisecondsSinceEpoch ~/
                1000,
          );
        }
      });

      await tester.pumpWidget(
        ProviderScope(
          overrides: [appDatabaseProvider.overrideWithValue(db)],
          child: const MaterialApp(home: ListeningInsightsScreen()),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('listening_insights_screen')), findsOneWidget);
      expect(find.text('Listening Insights'), findsOneWidget);
      expect(find.text('7D'), findsOneWidget);
      expect(find.text('30D'), findsOneWidget);
      expect(find.text('90D'), findsOneWidget);
      expect(find.text('All Time'), findsOneWidget);
      expect(find.text('Taste Range'), findsOneWidget);
      expect(find.text('Inner Circle'), findsOneWidget);
      await tester.scrollUntilVisible(
        find.text('Your Eras'),
        500,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.text('Your Eras'), findsOneWidget);
      // Neutral card border styling remains subtle.
      expect(OledTheme.hairlineColor.a, lessThan(1));
    });
  });
}
