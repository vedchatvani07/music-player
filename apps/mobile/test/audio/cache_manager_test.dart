import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mobile/audio/cache_manager.dart';
import 'package:mobile/core/constants/app_constants.dart';
import 'package:mobile/core/utils/formatters.dart';
import 'package:mobile/data/db/app_database.dart';
import 'package:mobile/data/lyrics/lrclib_service.dart';
import 'package:mobile/data/models/download_item.dart';
import 'package:mobile/data/models/track.dart';
import 'package:path/path.dart' as p;

class _FakeCacheHttpAdapter implements HttpClientAdapter {
  _FakeCacheHttpAdapter(this.onFetch);

  final Future<ResponseBody> Function(RequestOptions options) onFetch;
  final List<RequestOptions> requests = [];

  static bool _isLyricsProviderHost(String host) =>
      host.contains('lrclib.net') ||
      host.contains('unison.mrbot.uk') ||
      host.contains('unison.boidu.dev') ||
      host.contains('simpmusic.org') ||
      host.contains('binimum.org') ||
      host.contains('lrc.red') ||
      host.contains('lyricsplus') ||
      host.contains('lyrics-plus-backend') ||
      host.contains('kugou.com') ||
      host.contains('genius.com');

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) {
    // Lyrics waterfall (LRCLIB -> Unison -> SimpMusic) runs after download;
    // keep download assertions focused on audio/artwork HTTP requests.
    if (_isLyricsProviderHost(options.uri.host)) {
      return Future<ResponseBody>.value(
        ResponseBody.fromString('{}', 404),
      );
    }
    requests.add(options);
    return onFetch(options);
  }

  @override
  void close({bool force = false}) {}
}

void main() {
  late AppDatabase db;
  late Directory tempRoot;
  late Directory docsRoot;

  Track makeTrack(String id, String title) => Track(
    id: id,
    title: title,
    artist: 'Test Artist',
    durationMs: 180000,
    artworkUrl: 'https://art.example/$id.jpg',
    source: 'youtube',
    sourceId: id,
  );

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    tempRoot = await Directory.systemTemp.createTemp('melo_cache_temp_');
    docsRoot = await Directory.systemTemp.createTemp('melo_cache_docs_');
  });

  tearDown(() async {
    await db.close();
    if (await tempRoot.exists()) await tempRoot.delete(recursive: true);
    if (await docsRoot.exists()) await docsRoot.delete(recursive: true);
  });

  test('Tier 1 getCachedStream hits when present and misses cleanly when absent', () async {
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

    expect(await manager.getCachedStream('yt:missing'), isNull);

    final cacheDir = await manager.getStreamCacheDir();
    final stem = MeloFormatters.sanitizeFileName('yt:hit1');
    final cachedFile = File(p.join(cacheDir.path, '$stem.m4a'));
    await cachedFile.writeAsBytes(Uint8List.fromList([1, 2, 3, 4]));

    final resolved = await manager.getCachedStream('yt:hit1');
    expect(resolved, isNotNull);
    expect(resolved!.isLocal, isTrue);
    expect(resolved.uri, cachedFile.path);
    expect(resolved.format, 'm4a');
    expect(resolved.resolvedFromTier, 'tier1_cache');
  });

  test('LRU eviction deletes oldest files over cap while strictly protecting active and next queued tracks', () async {
    await db.settingsDao.setIntSetting(AppConstants.settingStreamCacheMaxMb, 1);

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

    final cacheDir = await manager.getStreamCacheDir();
    final activeFile = File(p.join(cacheDir.path, '${MeloFormatters.sanitizeFileName('yt:active')}.m4a'));
    final nextFile = File(p.join(cacheDir.path, '${MeloFormatters.sanitizeFileName('yt:next')}.m4a'));
    final oldVictimFile = File(p.join(cacheDir.path, '${MeloFormatters.sanitizeFileName('yt:victim')}.m4a'));

    // Write 400 KB each (~1.2 MB total > 1 MB cap)
    final chunk = Uint8List(400 * 1024);
    await activeFile.writeAsBytes(chunk);
    await nextFile.writeAsBytes(chunk);
    await oldVictimFile.writeAsBytes(chunk);

    // Make active and next look older than victim to prove explicit protection
    final now = DateTime.now();
    await activeFile.setLastModified(now.subtract(const Duration(minutes: 30)));
    await nextFile.setLastModified(now.subtract(const Duration(minutes: 20)));
    await oldVictimFile.setLastModified(now.subtract(const Duration(minutes: 10)));

    manager.setProtectedTracks(
      activeTrackId: 'yt:active',
      nextTrackId: 'yt:next',
    );

    await manager.evictLruIfNeeded();

    expect(await activeFile.exists(), isTrue);
    expect(await nextFile.exists(), isTrue);
    expect(await oldVictimFile.exists(), isFalse);
    expect(await manager.getStreamCacheSizeBytes(), lessThanOrEqualTo(1024 * 1024));
  });

  test('Tier 1 -> Tier 2 zero-redownload shortcut moves cached audio, bundles artwork/lyrics, and marks completed', () async {
    final track = makeTrack('yt:shortcut', 'Midnight City');
    await db.tracksDao.upsertTrack(track);
    await db.lyricsDao.saveLyricsCache(
      trackId: track.id,
      syncedLrc: '[00:05.00]Waiting in a car',
      plainLyrics: 'Waiting in a car',
    );

    var audioHttpCalls = 0;
    final adapter = _FakeCacheHttpAdapter((options) async {
      if (options.path.contains('art.example')) {
        return ResponseBody.fromBytes(Uint8List.fromList([9, 8, 7]), 200);
      }
      audioHttpCalls++;
      return ResponseBody.fromBytes(Uint8List.fromList([1, 2, 3]), 200);
    });

    final dio = Dio()..httpClientAdapter = adapter;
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
      }) async {
        fail('resolveForDownload should not be called during Tier 1 -> Tier 2 shortcut');
      },
      tempDirProvider: () async => tempRoot,
      docsDirProvider: () async => docsRoot,
      freeSpaceBytesProvider: () async => 2 * 1024 * 1024 * 1024,
    );

    // Pre-populate Tier 1 cache + artwork
    final cacheDir = await manager.getStreamCacheDir();
    final stem = MeloFormatters.sanitizeFileName(track.id);
    final cachedAudio = File(p.join(cacheDir.path, '$stem.opus'));
    await cachedAudio.writeAsBytes(Uint8List.fromList([11, 22, 33, 44]));

    final res = await manager.enqueueDownload(track);
    expect(res.accepted, isTrue);
    expect(res.movedFromCache, isTrue);
    expect(audioHttpCalls, 0);

    // Original Tier 1 audio file moved out, Tier 2 files populated
    expect(await cachedAudio.exists(), isFalse);
    final dlRow = await db.downloadsDao.getCompletedDownload(track.id);
    expect(dlRow, isNotNull);
    expect(dlRow!.format, 'opus');
    expect(dlRow.sizeBytes, 4);
    expect(await File(dlRow.filePath).exists(), isTrue);
    expect(dlRow.artworkPath, isNotNull);
    expect(await File(dlRow.artworkPath!).exists(), isTrue);

    final lyricsDir = await manager.getDownloadsLyricsDir();
    final lrcFile = File(p.join(lyricsDir.path, '$stem.lrc'));
    expect(await lrcFile.exists(), isTrue);
    expect(await lrcFile.readAsString(), '[00:05.00]Waiting in a car');
  });

  test('enforces max 2 concurrent downloads while queuing the 3rd until a slot frees', () async {
    final t1 = makeTrack('yt:c1', 'Track 1');
    final t2 = makeTrack('yt:c2', 'Track 2');
    final t3 = makeTrack('yt:c3', 'Track 3');

    final gate1 = Completer<void>();
    final gate2 = Completer<void>();
    final startedIds = <String>[];

    final adapter = _FakeCacheHttpAdapter((options) async {
      return ResponseBody.fromBytes(Uint8List.fromList([1, 2, 3, 4]), 200);
    });
    final dio = Dio()..httpClientAdapter = adapter;
    final lrclib = LrclibService(dio: dio, lyricsDao: db.lyricsDao);

    final manager = CacheManager(
      dio: dio,
      downloadsDao: db.downloadsDao,
      tracksDao: db.tracksDao,
      settingsDao: db.settingsDao,
      lrclibService: lrclib,
      resolveForDownload: (
        track, {
        qualityOverride,
        forceRefresh = false,
        excludedSources = const <String>{},
        cancelToken,
      }) async {
        startedIds.add(track.id);
        if (track.id == t1.id) await gate1.future;
        if (track.id == t2.id) await gate2.future;
        return ResolvedStream(
          uri: 'https://cdn.example/${track.id}.m4a',
          isLocal: false,
          format: 'm4a',
          bitrateKbps: 160,
          source: 'youtube',
        );
      },
      tempDirProvider: () async => tempRoot,
      docsDirProvider: () async => docsRoot,
    );

    await manager.enqueueDownload(t1);
    await manager.enqueueDownload(t2);
    await manager.enqueueDownload(t3);

    // Yield microtasks so workers 1 & 2 start
    await Future<void>.delayed(const Duration(milliseconds: 30));

    expect(manager.activeDownloadCount, 2);
    expect(manager.queuedDownloadCount, 1);
    expect(startedIds, [t1.id, t2.id]);
    expect((await db.downloadsDao.getDownload(t3.id))?.status, DownloadStatus.queued);

    gate1.complete();
    gate2.complete();
    await manager.waitForIdleDownloads();

    expect((await db.downloadsDao.getCompletedDownload(t1.id))?.isCompleted, isTrue);
    expect((await db.downloadsDao.getCompletedDownload(t2.id))?.isCompleted, isTrue);
    expect((await db.downloadsDao.getCompletedDownload(t3.id))?.isCompleted, isTrue);
  });

  test('pause and resume preserves .part bytes, sends HTTP Range header, and completes on 206', () async {
    final track = makeTrack('yt:resume', 'Resumable Track');
    await db.tracksDao.upsertTrack(track);

    final observedRanges = <String?>[];
    final adapter = _FakeCacheHttpAdapter((options) async {
      if (!options.uri.host.contains('cdn.example')) {
        return ResponseBody.fromString(jsonEncode({}), 404);
      }
      observedRanges.add(options.headers['Range'] as String?);
      return ResponseBody.fromBytes(
        Uint8List.fromList([50, 60, 70]),
        206,
        headers: {
          Headers.contentLengthHeader: ['3'],
        },
      );
    });
    final dio = Dio()..httpClientAdapter = adapter;
    final lrclib = LrclibService(dio: dio, lyricsDao: db.lyricsDao);
    final manager = CacheManager(
      dio: dio,
      downloadsDao: db.downloadsDao,
      tracksDao: db.tracksDao,
      settingsDao: db.settingsDao,
      lrclibService: lrclib,
      resolveForDownload: (
        t, {
        qualityOverride,
        forceRefresh = false,
        excludedSources = const <String>{},
        cancelToken,
      }) async => const ResolvedStream(
            uri: 'https://cdn.example/audio.m4a',
            isLocal: false,
            format: 'm4a',
            bitrateKbps: 160,
            source: 'youtube',
          ),
      tempDirProvider: () async => tempRoot,
      docsDirProvider: () async => docsRoot,
    );

    // Seed partial `.part` file & paused DB state simulating an interrupted download
    final audioDir = await manager.getDownloadsAudioDir();
    final stem = MeloFormatters.sanitizeFileName(track.id);
    final partFile = File(p.join(audioDir.path, '$stem.m4a.part'));
    await partFile.writeAsBytes(Uint8List.fromList([10, 20, 30, 40]));

    await db.downloadsDao.upsertDownload(
      DownloadItem(
        trackId: track.id,
        filePath: p.join(audioDir.path, '$stem.m4a'),
        format: 'm4a',
        sizeBytes: 4,
        status: DownloadStatus.paused,
        progress: 0.5,
        downloadedAt: DateTime(2026, 12, 9),
      ),
    );

    await manager.resumeDownload(track.id);
    await manager.waitForIdleDownloads();

    expect(observedRanges, ['bytes=4-']);
    final completed = await db.downloadsDao.getCompletedDownload(track.id);
    expect(completed, isNotNull);
    expect(completed!.sizeBytes, 7);
    final bytes = await File(completed.filePath).readAsBytes();
    expect(bytes, [10, 20, 30, 40, 50, 60, 70]);
  });

  test('refuses download cleanly with consumer notice when free space < 200 MB', () async {
    final track = makeTrack('yt:lowspace', 'Low Storage Song');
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
      freeSpaceBytesProvider: () async => 50 * 1024 * 1024, // 50 MB < 200 MB guard
    );

    final res = await manager.enqueueDownload(track);
    expect(res.accepted, isFalse);
    expect(res.notice, AppConstants.copyLowStorageNotice);
    expect(await db.downloadsDao.getDownload(track.id), isNull);
  });

  test('parallel Range downloader transfers >= 3 MB in concurrent HTTP 206 chunks with exact byte integrity and cleans .part.meta', () async {
    final track = makeTrack('yt:parallel', 'Parallel FLAC Track');
    await db.tracksDao.upsertTrack(track);

    const payloadSize = 3400000; // ~3.24 MB -> 3 chunks at 1.5 MB chunk size
    final sourceBytes = Uint8List.fromList(
      List<int>.generate(payloadSize, (i) => (i * 31 + 7) & 0xFF),
    );

    final chunkRanges = <String>[];
    var inFlightChunks = 0;
    var maxConcurrentChunks = 0;

    final adapter = _FakeCacheHttpAdapter((options) async {
      if (!options.uri.host.contains('cdn.example')) {
        return ResponseBody.fromString(jsonEncode({}), 404);
      }
      if (options.method == 'HEAD') {
        return ResponseBody.fromString(
          '',
          200,
          headers: {
            'accept-ranges': ['bytes'],
            Headers.contentLengthHeader: ['$payloadSize'],
          },
        );
      }

      final range = options.headers['Range'] as String? ?? '';
      chunkRanges.add(range);
      final match = RegExp(r'bytes=(\d+)-(\d+)').firstMatch(range);
      if (match == null) {
        return ResponseBody.fromBytes(sourceBytes, 200);
      }

      inFlightChunks++;
      if (inFlightChunks > maxConcurrentChunks) {
        maxConcurrentChunks = inFlightChunks;
      }
      await Future<void>.delayed(const Duration(milliseconds: 20));
      inFlightChunks--;

      final start = int.parse(match.group(1)!);
      final end = int.parse(match.group(2)!);
      final slice = sourceBytes.sublist(start, end + 1);
      return ResponseBody.fromBytes(
        slice,
        206,
        headers: {
          'content-range': ['bytes $start-$end/$payloadSize'],
          Headers.contentLengthHeader: ['${slice.length}'],
        },
      );
    });

    final dio = Dio()..httpClientAdapter = adapter;
    final lrclib = LrclibService(dio: dio, lyricsDao: db.lyricsDao);
    final manager = CacheManager(
      dio: dio,
      downloadsDao: db.downloadsDao,
      tracksDao: db.tracksDao,
      settingsDao: db.settingsDao,
      lrclibService: lrclib,
      resolveForDownload: (
        t, {
        qualityOverride,
        forceRefresh = false,
        excludedSources = const <String>{},
        cancelToken,
      }) async => const ResolvedStream(
            uri: 'https://cdn.example/lossless.flac',
            isLocal: false,
            format: 'flac',
            bitrateKbps: 1411,
            source: 'addon',
          ),
      tempDirProvider: () async => tempRoot,
      docsDirProvider: () async => docsRoot,
    );

    final enqueue = await manager.enqueueDownload(track);
    expect(enqueue.accepted, isTrue);
    await manager.waitForIdleDownloads();

    expect(chunkRanges.length, 3);
    expect(maxConcurrentChunks, greaterThanOrEqualTo(2));

    final completed = await db.downloadsDao.getCompletedDownload(track.id);
    expect(completed, isNotNull);
    expect(completed!.sizeBytes, payloadSize);

    final outBytes = await File(completed.filePath).readAsBytes();
    expect(outBytes, equals(sourceBytes));
    expect(
      await File('${completed.filePath}.part.meta').exists(),
      isFalse,
    );
  });

  test('parallel Range downloader falls back gracefully to single-stream HTTP 200 when server omits range support', () async {
    final track = makeTrack('yt:fallback200', 'Single Stream FLAC');
    await db.tracksDao.upsertTrack(track);

    const payloadSize = 2600000; // > 2 MB threshold
    final sourceBytes = Uint8List.fromList(
      List<int>.generate(payloadSize, (i) => (i * 17 + 3) & 0xFF),
    );
    var fullGetCount = 0;

    final adapter = _FakeCacheHttpAdapter((options) async {
      if (!options.uri.host.contains('cdn.example')) {
        return ResponseBody.fromString(jsonEncode({}), 404);
      }
      if (options.method == 'HEAD') {
        return ResponseBody.fromString(
          '',
          200,
          headers: {
            'accept-ranges': ['none'],
            Headers.contentLengthHeader: ['$payloadSize'],
          },
        );
      }
      fullGetCount++;
      return ResponseBody.fromBytes(
        sourceBytes,
        200,
        headers: {
          Headers.contentLengthHeader: ['$payloadSize'],
        },
      );
    });

    final dio = Dio()..httpClientAdapter = adapter;
    final lrclib = LrclibService(dio: dio, lyricsDao: db.lyricsDao);
    final manager = CacheManager(
      dio: dio,
      downloadsDao: db.downloadsDao,
      tracksDao: db.tracksDao,
      settingsDao: db.settingsDao,
      lrclibService: lrclib,
      resolveForDownload: (
        t, {
        qualityOverride,
        forceRefresh = false,
        excludedSources = const <String>{},
        cancelToken,
      }) async => const ResolvedStream(
            uri: 'https://cdn.example/no_range.flac',
            isLocal: false,
            format: 'flac',
            bitrateKbps: 1411,
            source: 'addon',
          ),
      tempDirProvider: () async => tempRoot,
      docsDirProvider: () async => docsRoot,
    );

    await manager.enqueueDownload(track);
    await manager.waitForIdleDownloads();

    expect(fullGetCount, 1);
    final completed = await db.downloadsDao.getCompletedDownload(track.id);
    expect(completed, isNotNull);
    expect(await File(completed!.filePath).readAsBytes(), equals(sourceBytes));
  });

  test('pause and resume on chunked >= 3 MB download skips completed chunks and preserves exact bytes', () async {
    final track = makeTrack('yt:chunkresume', 'Resumable Chunked Track');
    await db.tracksDao.upsertTrack(track);

    const payloadSize = 3400000;
    final sourceBytes = Uint8List.fromList(
      List<int>.generate(payloadSize, (i) => (i * 43 + 11) & 0xFF),
    );

    final chunk0Done = Completer<void>();
    final requestedRanges = <String>[];
    var pausePhase = true;

    final adapter = _FakeCacheHttpAdapter((options) async {
      if (!options.uri.host.contains('cdn.example')) {
        return ResponseBody.fromString(jsonEncode({}), 404);
      }
      if (options.method == 'HEAD') {
        return ResponseBody.fromString(
          '',
          200,
          headers: {
            'accept-ranges': ['bytes'],
            Headers.contentLengthHeader: ['$payloadSize'],
          },
        );
      }
      final range = options.headers['Range'] as String? ?? '';
      requestedRanges.add(range);
      final match = RegExp(r'bytes=(\d+)-(\d+)').firstMatch(range)!;
      final start = int.parse(match.group(1)!);
      final end = int.parse(match.group(2)!);
      final slice = sourceBytes.sublist(start, end + 1);

      if (pausePhase && start == 0) {
        // Chunk 0 completes immediately; other chunks stay stalled long enough for pause.
        scheduleMicrotask(() {
          if (!chunk0Done.isCompleted) chunk0Done.complete();
        });
        return ResponseBody.fromBytes(
          slice,
          206,
          headers: {
            'content-range': ['bytes $start-$end/$payloadSize'],
            Headers.contentLengthHeader: ['${slice.length}'],
          },
        );
      }

      if (pausePhase && start > 0) {
        final ctrl = StreamController<Uint8List>();
        // Delay chunk 1/2 until cancelled by pauseDownload
        Timer(const Duration(seconds: 5), () {
          if (!ctrl.isClosed) ctrl.close();
        });
        return ResponseBody(
          ctrl.stream,
          206,
          headers: {
            'content-range': ['bytes $start-$end/$payloadSize'],
            Headers.contentLengthHeader: ['${slice.length}'],
          },
        );
      }

      return ResponseBody.fromBytes(
        slice,
        206,
        headers: {
          'content-range': ['bytes $start-$end/$payloadSize'],
          Headers.contentLengthHeader: ['${slice.length}'],
        },
      );
    });

    final dio = Dio()..httpClientAdapter = adapter;
    final lrclib = LrclibService(dio: dio, lyricsDao: db.lyricsDao);
    final manager = CacheManager(
      dio: dio,
      downloadsDao: db.downloadsDao,
      tracksDao: db.tracksDao,
      settingsDao: db.settingsDao,
      lrclibService: lrclib,
      resolveForDownload: (
        t, {
        qualityOverride,
        forceRefresh = false,
        excludedSources = const <String>{},
        cancelToken,
      }) async => const ResolvedStream(
            uri: 'https://cdn.example/chunked.flac',
            isLocal: false,
            format: 'flac',
            bitrateKbps: 1411,
            source: 'addon',
          ),
      tempDirProvider: () async => tempRoot,
      docsDirProvider: () async => docsRoot,
    );

    await manager.enqueueDownload(track);
    await chunk0Done.future;
    await Future<void>.delayed(const Duration(milliseconds: 25));

    await manager.pauseDownload(track.id);
    await manager.waitForIdleDownloads();

    final audioDir = await manager.getDownloadsAudioDir();
    final stem = MeloFormatters.sanitizeFileName(track.id);
    final metaFile = File(p.join(audioDir.path, '$stem.flac.part.meta'));
    expect(await metaFile.exists(), isTrue);
    final metaJson = jsonDecode(await metaFile.readAsString()) as Map;
    expect(metaJson['completedChunks'], contains(0));

    // Resume: chunk 0 must NOT be requested again!
    pausePhase = false;
    requestedRanges.clear();
    await manager.resumeDownload(track.id);
    await manager.waitForIdleDownloads();

    final maxChunk0End = math.min(
      CacheManager.parallelChunkSizeBytes - 1,
      payloadSize - 1,
    );
    expect(
      requestedRanges,
      isNot(contains('bytes=0-$maxChunk0End')),
    );

    final completed = await db.downloadsDao.getCompletedDownload(track.id);
    expect(completed, isNotNull);
    expect(await File(completed!.filePath).readAsBytes(), equals(sourceBytes));
    expect(await metaFile.exists(), isFalse);
  });

  test('forwards ResolvedStream headers on download requests and cascades on HTTP 401', () async {
    final track = makeTrack('yt:dl401', 'Fallback Download Track');
    await db.tracksDao.upsertTrack(track);

    final observedUserAgents = <String?>[];
    final excludedCalls = <Set<String>>[];
    final fallbackBytes = Uint8List.fromList([9, 8, 7, 6, 5, 4]);

    final adapter = _FakeCacheHttpAdapter((options) async {
      final host = options.uri.host;
      if (!host.contains('monochrome.st') && !host.contains('yt.example')) {
        return ResponseBody.fromString(jsonEncode({}), 404);
      }
      observedUserAgents.add(options.headers['User-Agent'] as String?);
      if (options.uri.toString().contains('monochrome.st')) {
        return ResponseBody.fromString('{"error":"SESSION_REQUIRED"}', 401);
      }
      return ResponseBody.fromBytes(
        fallbackBytes,
        200,
        headers: {
          Headers.contentLengthHeader: ['${fallbackBytes.length}'],
        },
      );
    });

    final dio = Dio()..httpClientAdapter = adapter;
    final lrclib = LrclibService(dio: dio, lyricsDao: db.lyricsDao);
    final manager = CacheManager(
      dio: dio,
      downloadsDao: db.downloadsDao,
      tracksDao: db.tracksDao,
      settingsDao: db.settingsDao,
      lrclibService: lrclib,
      resolveForDownload: (
        t, {
        qualityOverride,
        forceRefresh = false,
        excludedSources = const <String>{},
        cancelToken,
      }) async {
        excludedCalls.add(Set<String>.from(excludedSources));
        if (!excludedSources.contains('lossless_addon') &&
            !excludedSources.contains('addon')) {
          return const ResolvedStream(
            uri: 'https://tracks.monochrome.st/track/123',
            isLocal: false,
            format: 'flac',
            bitrateKbps: 1411,
            headers: {'User-Agent': 'AddonAgent/1.0'},
            source: 'addon',
          );
        }
        return const ResolvedStream(
          uri: 'https://yt.example/fallback.opus',
          isLocal: false,
          format: 'opus',
          bitrateKbps: 160,
          headers: {'User-Agent': 'VisionOS-Agent/1.0'},
          source: 'youtube',
        );
      },
      tempDirProvider: () async => tempRoot,
      docsDirProvider: () async => docsRoot,
    );

    await manager.enqueueDownload(track);
    await manager.waitForIdleDownloads();

    expect(excludedCalls.length, 2);
    expect(excludedCalls.last, containsAll(['addon', 'lossless_addon']));
    expect(observedUserAgents, contains('AddonAgent/1.0'));
    expect(observedUserAgents, contains('VisionOS-Agent/1.0'));

    final completed = await db.downloadsDao.getCompletedDownload(track.id);
    expect(completed, isNotNull);
    expect(completed!.format, 'opus');
    expect(await File(completed.filePath).readAsBytes(), equals(fallbackBytes));
  });

  test('enqueueDownload with preferredStream downloads directly from chosen source without invoking default resolver', () async {
    final track = makeTrack('yt:chosen', 'Chosen Stream Track');
    await db.tracksDao.upsertTrack(track);

    final chosenBytes = Uint8List.fromList([11, 22, 33, 44, 55, 66]);
    String? requestedUri;
    String? requestedUa;

    final adapter = _FakeCacheHttpAdapter((options) async {
      if (!options.uri.host.contains('jio.chosen.example')) {
        return ResponseBody.fromString(jsonEncode({}), 404);
      }
      requestedUri = options.uri.toString();
      requestedUa = options.headers['User-Agent'] as String?;
      return ResponseBody.fromBytes(
        chosenBytes,
        200,
        headers: {
          Headers.contentLengthHeader: ['${chosenBytes.length}'],
        },
      );
    });

    final dio = Dio()..httpClientAdapter = adapter;
    final lrclib = LrclibService(dio: dio, lyricsDao: db.lyricsDao);
    var defaultResolverCalled = false;
    final manager = CacheManager(
      dio: dio,
      downloadsDao: db.downloadsDao,
      tracksDao: db.tracksDao,
      settingsDao: db.settingsDao,
      lrclibService: lrclib,
      resolveForDownload: (
        t, {
        qualityOverride,
        forceRefresh = false,
        excludedSources = const <String>{},
        cancelToken,
      }) async {
        defaultResolverCalled = true;
        return null;
      },
      tempDirProvider: () async => tempRoot,
      docsDirProvider: () async => docsRoot,
    );

    // Even if Tier 1 cache has another file, preferredStream bypasses Tier 1 shortcut
    final cacheDir = await manager.getStreamCacheDir();
    final stem = MeloFormatters.sanitizeFileName(track.id);
    await File(p.join(cacheDir.path, '$stem.opus')).writeAsBytes([1, 2, 3]);

    const chosenStream = ResolvedStream(
      uri: 'https://jio.chosen.example/320.mp4',
      isLocal: false,
      format: 'm4a',
      bitrateKbps: 320,
      headers: {'User-Agent': 'ChosenPicker/1.0'},
      source: 'jiosaavn',
    );

    final enqueue = await manager.enqueueDownload(
      track,
      preferredStream: chosenStream,
    );
    expect(enqueue.accepted, isTrue);
    await manager.waitForIdleDownloads();

    expect(defaultResolverCalled, isFalse);
    expect(requestedUri, 'https://jio.chosen.example/320.mp4');
    expect(requestedUa, 'ChosenPicker/1.0');

    final completed = await db.downloadsDao.getCompletedDownload(track.id);
    expect(completed, isNotNull);
    expect(completed!.format, 'm4a');
    expect(await File(completed.filePath).readAsBytes(), equals(chosenBytes));
  });

  test(
    'parallel chunk 0 HTTP 403 error cleans .part/.part.meta and falls back to single-stream download',
    () async {
      final track = makeTrack('dl:chunkfail', 'Chunk Fallback Track')
          .copyWith(source: 'addon');
      const payloadSize = 3200000; // >= parallelThresholdBytes (3 MB)
      final expectedBytes = Uint8List.fromList(
        List<int>.generate(payloadSize, (i) => (i * 13 + 7) % 251),
      );

      var sawRange403 = false;
      var fullStreamRequested = false;

      final adapter = _FakeCacheHttpAdapter((options) async {
        final path = options.uri.path;
        if (path.endsWith('.jpg')) {
          return ResponseBody.fromBytes(const [1, 2, 3], 200);
        }
        if (options.method == 'HEAD') {
          return ResponseBody.fromBytes(
            const [],
            200,
            headers: {
              Headers.contentLengthHeader: ['$payloadSize'],
              'accept-ranges': ['bytes'],
            },
          );
        }

        final range = options.headers['Range'] as String?;
        if (range != null && range.startsWith('bytes=0-')) {
          sawRange403 = true;
          return ResponseBody.fromBytes(const [], 403);
        }
        if (range != null) {
          return ResponseBody.fromBytes(const [], 403);
        }

        fullStreamRequested = true;
        return ResponseBody.fromBytes(
          expectedBytes,
          200,
          headers: {
            Headers.contentLengthHeader: ['$payloadSize'],
          },
        );
      });

      final dio = Dio()..httpClientAdapter = adapter;
      final lrclib = LrclibService(dio: dio, lyricsDao: db.lyricsDao);
      final manager = CacheManager(
        dio: dio,
        downloadsDao: db.downloadsDao,
        tracksDao: db.tracksDao,
        settingsDao: db.settingsDao,
        lrclibService: lrclib,
        resolveForDownload: (
          t, {
          qualityOverride,
          forceRefresh = false,
          excludedSources = const <String>{},
          cancelToken,
        }) async => const ResolvedStream(
          uri: 'https://cdn.example/fallback_single.flac',
          isLocal: false,
          format: 'flac',
          bitrateKbps: 1411,
          source: 'addon',
        ),
        tempDirProvider: () async => tempRoot,
        docsDirProvider: () async => docsRoot,
      );

      final enqueue = await manager.enqueueDownload(track);
      expect(enqueue.accepted, isTrue);
      await manager.waitForIdleDownloads();

      expect(sawRange403, isTrue);
      expect(fullStreamRequested, isTrue);

      final completed = await db.downloadsDao.getCompletedDownload(track.id);
      expect(completed, isNotNull);
      expect(await File(completed!.filePath).readAsBytes(), equals(expectedBytes));

      final downloadsDir = await manager.getDownloadsAudioDir();
      final stem = MeloFormatters.sanitizeFileName(track.id);
      expect(
        await File(p.join(downloadsDir.path, '$stem.flac.part')).exists(),
        isFalse,
      );
      expect(
        await File(p.join(downloadsDir.path, '$stem.flac.part.meta')).exists(),
        isFalse,
      );
    },
  );

  test(
    'YouTube googlevideo.com preferredStream downloads cleanly via single stream without Range chunks',
    () async {
      final track = makeTrack('yt:gv123', 'YouTube Opus Track');
      const payloadSize = 3150000; // > 3 MB so non-YT would trigger parallel chunks
      final expectedBytes = Uint8List.fromList(
        List<int>.generate(payloadSize, (i) => (i * 29 + 3) % 251),
      );

      var sawHeadProbe = false;
      var sawRangeHeader = false;
      var requestedUrl = '';

      final adapter = _FakeCacheHttpAdapter((options) async {
        final path = options.uri.path;
        if (options.uri.host.contains('lrclib.net')) {
          return ResponseBody.fromBytes(utf8.encode('[]'), 200);
        }
        if (path.endsWith('.jpg')) {
          return ResponseBody.fromBytes(const [9, 8, 7], 200);
        }
        if (options.method == 'HEAD') {
          sawHeadProbe = true;
        }
        if (options.headers.containsKey('Range')) {
          sawRangeHeader = true;
          return ResponseBody.fromBytes(const [], 403);
        }
        requestedUrl = options.uri.toString();
        return ResponseBody.fromBytes(
          expectedBytes,
          200,
          headers: {
            Headers.contentLengthHeader: ['$payloadSize'],
          },
        );
      });

      final dio = Dio()..httpClientAdapter = adapter;
      final lrclib = LrclibService(dio: dio, lyricsDao: db.lyricsDao);
      final manager = CacheManager(
        dio: dio,
        downloadsDao: db.downloadsDao,
        tracksDao: db.tracksDao,
        settingsDao: db.settingsDao,
        lrclibService: lrclib,
        resolveForDownload: (
          t, {
          qualityOverride,
          forceRefresh = false,
          excludedSources = const <String>{},
          cancelToken,
        }) async => null,
        tempDirProvider: () async => tempRoot,
        docsDirProvider: () async => docsRoot,
      );

      const youtubeStream = ResolvedStream(
        uri:
            'https://rr1---sn-4g5ednsz.googlevideo.com/videoplayback?itag=251&mime=audio%2Fwebm',
        isLocal: false,
        format: 'opus',
        bitrateKbps: 160,
        source: 'youtube',
      );

      final enqueue = await manager.enqueueDownload(
        track,
        preferredStream: youtubeStream,
      );
      expect(enqueue.accepted, isTrue);
      await manager.waitForIdleDownloads();

      expect(sawHeadProbe, isFalse);
      expect(sawRangeHeader, isFalse);
      expect(requestedUrl, youtubeStream.uri);

      final completed = await db.downloadsDao.getCompletedDownload(track.id);
      expect(completed, isNotNull);
      expect(completed!.format, 'opus');
      expect(await File(completed.filePath).readAsBytes(), equals(expectedBytes));
    },
  );

  test(
    'YouTube googlevideo.com URL with clen downloads via ?range=start-end chunks without HTTP Range headers and preserves exact bytes',
    () async {
      final track = makeTrack('yt:clen', 'YouTube Query Ranged Track');
      const payloadSize = 2600000; // ~2.48 MB -> 3 chunks (1 MB, 1 MB, ~0.48 MB)
      final expectedBytes = Uint8List.fromList(
        List<int>.generate(payloadSize, (i) => (i * 31 + 5) % 251),
      );

      final requestedRangeParams = <String>[];
      var sawHttpRangeHeader = false;

      final adapter = _FakeCacheHttpAdapter((options) async {
        final path = options.uri.path;
        if (options.uri.host.contains('lrclib.net')) {
          return ResponseBody.fromBytes(utf8.encode('[]'), 200);
        }
        if (path.endsWith('.jpg')) {
          return ResponseBody.fromBytes(const [1, 2, 3], 200);
        }
        if (options.headers.containsKey('Range') ||
            options.headers.containsKey('range')) {
          sawHttpRangeHeader = true;
        }
        final rangeParam = options.uri.queryParameters['range'];
        expect(rangeParam, isNotNull);
        requestedRangeParams.add(rangeParam!);

        final parts = rangeParam.split('-');
        final start = int.parse(parts[0]);
        final end = int.parse(parts[1]);
        final slice = expectedBytes.sublist(start, end + 1);
        return ResponseBody.fromBytes(
          slice,
          200,
          headers: {
            Headers.contentLengthHeader: ['${slice.length}'],
          },
        );
      });

      final dio = Dio()..httpClientAdapter = adapter;
      final lrclib = LrclibService(dio: dio, lyricsDao: db.lyricsDao);
      final manager = CacheManager(
        dio: dio,
        downloadsDao: db.downloadsDao,
        tracksDao: db.tracksDao,
        settingsDao: db.settingsDao,
        lrclibService: lrclib,
        resolveForDownload: (
          t, {
          qualityOverride,
          forceRefresh = false,
          excludedSources = const <String>{},
          cancelToken,
        }) async => null,
        tempDirProvider: () async => tempRoot,
        docsDirProvider: () async => docsRoot,
      );

      const youtubeStream = ResolvedStream(
        uri:
            'https://rr2---sn.googlevideo.com/videoplayback?itag=251&clen=$payloadSize',
        isLocal: false,
        format: 'opus',
        bitrateKbps: 160,
        headers: {'User-Agent': 'VisionOS-UA'},
        source: 'youtube',
      );

      final enqueue = await manager.enqueueDownload(
        track,
        preferredStream: youtubeStream,
      );
      expect(enqueue.accepted, isTrue);
      await manager.waitForIdleDownloads();

      expect(sawHttpRangeHeader, isFalse);
      expect(requestedRangeParams.length, 3);
      expect(
        requestedRangeParams,
        containsAll(['0-1048575', '1048576-2097151', '2097152-2599999']),
      );

      final completed = await db.downloadsDao.getCompletedDownload(track.id);
      expect(completed, isNotNull);
      expect(await File(completed!.filePath).readAsBytes(), equals(expectedBytes));
    },
  );

  test(
    'YouTube &range= HTTP 403 error cleans .part and automatically falls back to single-stream download',
    () async {
      final track = makeTrack('yt:range403', 'YouTube Range 403 Fallback');
      const payloadSize = 2200000; // > 1 MB
      final expectedBytes = Uint8List.fromList(
        List<int>.generate(payloadSize, (i) => (i * 19 + 11) % 251),
      );

      var sawRange403 = false;
      var sawSingleStreamSuccess = false;

      final adapter = _FakeCacheHttpAdapter((options) async {
        final path = options.uri.path;
        if (options.uri.host.contains('lrclib.net')) {
          return ResponseBody.fromBytes(utf8.encode('[]'), 200);
        }
        if (path.endsWith('.jpg')) {
          return ResponseBody.fromBytes(const [4, 5, 6], 200);
        }
        if (options.uri.queryParameters.containsKey('range')) {
          sawRange403 = true;
          return ResponseBody.fromBytes(const [], 403);
        }

        sawSingleStreamSuccess = true;
        return ResponseBody.fromBytes(
          expectedBytes,
          200,
          headers: {
            Headers.contentLengthHeader: ['$payloadSize'],
          },
        );
      });

      final dio = Dio()..httpClientAdapter = adapter;
      final lrclib = LrclibService(dio: dio, lyricsDao: db.lyricsDao);
      final manager = CacheManager(
        dio: dio,
        downloadsDao: db.downloadsDao,
        tracksDao: db.tracksDao,
        settingsDao: db.settingsDao,
        lrclibService: lrclib,
        resolveForDownload: (
          t, {
          qualityOverride,
          forceRefresh = false,
          excludedSources = const <String>{},
          cancelToken,
        }) async => null,
        tempDirProvider: () async => tempRoot,
        docsDirProvider: () async => docsRoot,
      );

      const youtubeStream = ResolvedStream(
        uri:
            'https://rr3---sn.googlevideo.com/videoplayback?itag=140&clen=$payloadSize',
        isLocal: false,
        format: 'm4a',
        bitrateKbps: 130,
        headers: {'User-Agent': 'iOS-UA'},
        source: 'youtube',
      );

      final enqueue = await manager.enqueueDownload(
        track,
        preferredStream: youtubeStream,
      );
      expect(enqueue.accepted, isTrue);
      await manager.waitForIdleDownloads();

      expect(sawRange403, isTrue);
      expect(sawSingleStreamSuccess, isTrue);

      final completed = await db.downloadsDao.getCompletedDownload(track.id);
      expect(completed, isNotNull);
      expect(await File(completed!.filePath).readAsBytes(), equals(expectedBytes));

      final downloadsDir = await manager.getDownloadsAudioDir();
      final stem = MeloFormatters.sanitizeFileName(track.id);
      expect(
        await File(p.join(downloadsDir.path, '$stem.m4a.part')).exists(),
        isFalse,
      );
    },
  );
}
