import 'dart:io';

import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mobile/audio/cache_manager.dart';
import 'package:mobile/core/utils/formatters.dart';
import 'package:mobile/data/db/app_database.dart';
import 'package:mobile/data/db/daos/discovery_dao.dart';
import 'package:mobile/data/lyrics/lrclib_service.dart';
import 'package:mobile/data/models/download_item.dart';
import 'package:mobile/data/models/lyric_models.dart';
import 'package:mobile/data/models/track.dart';
import 'package:mobile/data/providers/audio_provider.dart';
import 'package:mobile/data/providers/innertube_provider.dart';
import 'package:mobile/data/providers/jiosaavn_provider.dart';
import 'package:mobile/data/services/discovery_language_guard.dart';
import 'package:mobile/data/services/discovery_paradise_service.dart';
import 'package:mobile/features/discovery/dig_chorus_detector.dart';
import 'package:path/path.dart' as p;

class _FakeInnerTube extends Fake implements InnerTubeProvider {}

class _FakeJioSaavn extends Fake implements JioSaavnProvider {}

class _FakeLrclibService extends Fake implements LrclibService {}

void main() {
  group('1.0.0+115 — Cache vs Downloads Dedup', () {
    late Directory tempRoot;
    late Directory docsRoot;
    late AppDatabase db;
    late CacheManager cache;

    setUp(() async {
      tempRoot = await Directory.systemTemp.createTemp('melo_115_cache_');
      docsRoot = await Directory.systemTemp.createTemp('melo_115_docs_');
      db = AppDatabase(NativeDatabase.memory());
      cache = CacheManager(
        dio: Dio(),
        downloadsDao: db.downloadsDao,
        tracksDao: db.tracksDao,
        settingsDao: db.settingsDao,
        lrclibService: _FakeLrclibService(),
        resolveForDownload: (_, {qualityOverride, forceRefresh = false, excludedSources = const {}, cancelToken}) async => null,
        tempDirProvider: () async => tempRoot,
        docsDirProvider: () async => docsRoot,
        legacyTempDirProvider: () async => tempRoot,
      );
      LocalAudioIndex.clear();
    });

    tearDown(() async {
      LocalAudioIndex.clear();
      await cache.dispose();
      await db.close();
      if (await tempRoot.exists()) await tempRoot.delete(recursive: true);
      if (await docsRoot.exists()) await docsRoot.delete(recursive: true);
    });

    test('reconcileOfflineDownloads purges stream_cache copies matching exact or cross-source downloads', () async {
      const ytTrack = Track(
        id: 'yt:abc123',
        title: 'Midnight Echo',
        artist: 'Luna Ray',
        durationMs: 200000,
        source: 'youtube',
        sourceId: 'abc123',
      );
      const jsTrack = Track(
        id: 'js:xyz789',
        title: 'Midnight Echo',
        artist: 'Luna Ray',
        durationMs: 200000,
        source: 'jiosaavn',
        sourceId: 'xyz789',
      );
      const streamOnlyTrack = Track(
        id: 'yt:onlystream',
        title: 'Drift Away',
        artist: 'Solstice Kid',
        durationMs: 180000,
        source: 'youtube',
        sourceId: 'onlystream',
      );
      await db.tracksDao.upsertTracks([ytTrack, jsTrack, streamOnlyTrack]);

      final dlDir = await cache.getDownloadsAudioDir();
      final dlFile = File(p.join(dlDir.path, '${MeloFormatters.sanitizeFileName(ytTrack.id)}.m4a'));
      await dlFile.writeAsBytes(List<int>.filled(1024, 7), flush: true);

      await db.downloadsDao.upsertDownload(
        DownloadItem(
          trackId: ytTrack.id,
          filePath: dlFile.path,
          format: 'm4a',
          sizeBytes: 1024,
          status: DownloadStatus.completed,
          progress: 1.0,
          downloadedAt: DateTime.now(),
        ),
      );

      final cacheDir = await cache.getStreamCacheDir();
      final exactCacheFile = File(p.join(cacheDir.path, '${MeloFormatters.sanitizeFileName(ytTrack.id)}.m4a'));
      final crossSourceCacheFile = File(p.join(cacheDir.path, '${MeloFormatters.sanitizeFileName(jsTrack.id)}.m4a'));
      final keepCacheFile = File(p.join(cacheDir.path, '${MeloFormatters.sanitizeFileName(streamOnlyTrack.id)}.m4a'));
      await exactCacheFile.writeAsBytes(List<int>.filled(512, 1), flush: true);
      await crossSourceCacheFile.writeAsBytes(List<int>.filled(512, 2), flush: true);
      await keepCacheFile.writeAsBytes(List<int>.filled(512, 3), flush: true);

      await cache.reconcileOfflineDownloads();

      expect(await exactCacheFile.exists(), isFalse);
      expect(await crossSourceCacheFile.exists(), isFalse);
      expect(await keepCacheFile.exists(), isTrue);

      // Cross-source track must be refused by cacheStreamInBackground without network hit.
      final refused = await cache.cacheStreamInBackground(
        jsTrack,
        const ResolvedStream(
          uri: 'https://example.invalid/audio.m4a',
          source: 'jiosaavn',
          format: 'm4a',
          bitrateKbps: 320,
          isLocal: false,
        ),
      );
      expect(refused, isNull);
      expect(await crossSourceCacheFile.exists(), isFalse);
    });
  });

  group('1.0.0+115 — DigChorusDetector', () {
    test('detects repeated 2-line chorus stanza in English', () {
      const doc = LyricsDocument(
        trackId: 't_en',
        hasSyncedLyrics: true,
        lines: [
          LyricLine(startMs: 10000, endMs: 14000, text: 'Walking down the quiet street'),
          LyricLine(startMs: 14000, endMs: 18000, text: 'Neon shadows at my feet'),
          LyricLine(startMs: 42000, endMs: 46000, text: 'Hold the night until it breaks!'),
          LyricLine(startMs: 46000, endMs: 50000, text: 'Every echo starts to shake!'),
          LyricLine(startMs: 70000, endMs: 74000, text: 'Another verse goes drifting by'),
          LyricLine(startMs: 74000, endMs: 78000, text: 'Underneath the violet sky'),
          LyricLine(startMs: 98000, endMs: 102000, text: 'Hold the night until it breaks'),
          LyricLine(startMs: 102000, endMs: 106000, text: 'Every echo starts to shake'),
        ],
      );
      final startMs = DigChorusDetector.detectChorusStartMs(
        doc,
        trackDurationMs: 180000,
      );
      expect(startMs, equals(42000));
    });

    test('preserves Devanagari combining matras when matching Hindi chorus stanzas', () {
      const doc = LyricsDocument(
        trackId: 't_hi',
        hasSyncedLyrics: true,
        lines: [
          LyricLine(startMs: 8000, endMs: 12000, text: 'धीमी सी हवा चली है'),
          LyricLine(startMs: 12000, endMs: 16000, text: 'रात अभी ठहरी है'),
          LyricLine(startMs: 36000, endMs: 40000, text: 'मेरी बातें याद रखना,'),
          LyricLine(startMs: 40000, endMs: 44000, text: 'ख़्वाबों में साथ चलना।'),
          LyricLine(startMs: 65000, endMs: 69000, text: 'नया सफ़र शुरू हुआ'),
          LyricLine(startMs: 69000, endMs: 73000, text: 'मन फिर से मुस्कुराया'),
          LyricLine(startMs: 96000, endMs: 100000, text: 'मेरी बातें याद रखना'),
          LyricLine(startMs: 100000, endMs: 104000, text: 'ख़्वाबों में साथ चलना'),
        ],
      );
      final startMs = DigChorusDetector.detectChorusStartMs(
        doc,
        trackDurationMs: 180000,
      );
      expect(startMs, equals(36000));
    });

    test('extractPlainChorusExcerpt prefers repeated stanza over intro verse', () {
      const doc = LyricsDocument(
        trackId: 't_plain',
        plainLyrics: '''
Verse one opens softly
Turning lights down low

We run into the rain
Nothing feels the same
Call my name again

Second verse moves faster
Leaving dust behind

We run into the rain
Nothing feels the same
Call my name again
''',
      );
      final excerpt = DigChorusDetector.extractPlainChorusExcerpt(doc);
      expect(excerpt, equals([
        'We run into the rain',
        'Nothing feels the same',
        'Call my name again',
      ]));
    });
  });

  group('1.0.0+115 — Dig Warm Cache Heard Pruning', () {
    test('getDigWarmCache prunes played and dismissed tracks and filters language', () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final dao = DiscoveryDao(db);
      final service = DiscoveryParadiseService(
        discoveryDao: dao,
        innerTube: _FakeInnerTube(),
        jioSaavn: _FakeJioSaavn(),
      );

      const playedTrack = Track(
        id: 'yt:played1',
        title: 'Played Song',
        artist: 'Artist One',
        durationMs: 200000,
        source: 'youtube',
        sourceId: 'played1',
      );
      const dismissedTrack = Track(
        id: 'yt:dismissed1',
        title: 'Dismissed Song',
        artist: 'Artist Two',
        durationMs: 200000,
        source: 'youtube',
        sourceId: 'dismissed1',
      );
      const freshHindi = Track(
        id: 'js:hi1',
        title: 'Tera Ishq Purana',
        artist: 'Indie Dost',
        durationMs: 210000,
        source: 'jiosaavn',
        sourceId: 'hi1',
        language: 'Hindi',
      );
      const freshEnglish = Track(
        id: 'yt:en1',
        title: 'Electric Lights Tonight',
        artist: 'Night Driver',
        durationMs: 195000,
        source: 'youtube',
        sourceId: 'en1',
        language: 'English',
      );

      await db.tracksDao.upsertTracks([playedTrack, dismissedTrack, freshHindi, freshEnglish]);
      await service.saveDigWarmCache([
        DiscoveryTrackCandidate(
          track: playedTrack,
          reasonTag: 'Fresh pick',
          languageVerdict: DiscoveryLanguageGuard.classify(playedTrack),
        ),
        DiscoveryTrackCandidate(
          track: dismissedTrack,
          reasonTag: 'Fresh pick',
          languageVerdict: DiscoveryLanguageGuard.classify(dismissedTrack),
        ),
        DiscoveryTrackCandidate(
          track: freshHindi,
          reasonTag: 'Hinglish pick',
          languageVerdict: DiscoveryLanguageGuard.classify(freshHindi),
        ),
        DiscoveryTrackCandidate(
          track: freshEnglish,
          reasonTag: 'Fresh pick',
          languageVerdict: DiscoveryLanguageGuard.classify(freshEnglish),
        ),
      ]);

      await db.libraryDao.recordHistory(
        trackId: playedTrack.id,
        playedDurationMs: 60000,
      );
      await dao.dismissTrack(dismissedTrack, reason: 'wrong_language');

      final anyWarm = await service.getDigWarmCache();
      expect(anyWarm.map((e) => e.track.id).toSet(), equals({'js:hi1', 'yt:en1'}));

      final hiWarm = await service.getDigWarmCache(language: DiscoveryLanguage.hindi);
      expect(hiWarm.map((e) => e.track.id).toList(), equals(['js:hi1']));
    });
  });
}
