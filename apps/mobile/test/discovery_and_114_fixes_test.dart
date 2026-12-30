import 'dart:io';

import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mobile/audio/cache_manager.dart';
import 'package:mobile/core/utils/track_normalization.dart';
import 'package:mobile/data/db/app_database.dart';
import 'package:mobile/data/lyrics/lrclib_service.dart';
import 'package:mobile/data/models/download_item.dart';
import 'package:mobile/data/models/track.dart';
import 'package:mobile/data/providers/audio_provider.dart';
import 'package:mobile/data/providers/po_token_service.dart';
import 'package:mobile/data/services/discovery_language_guard.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    LocalAudioIndex.clear();
  });

  tearDown(() {
    LocalAudioIndex.clear();
  });

  group('Canonical Unicode keys', () {
    test('preserves Devanagari and Gurmukhi characters with matras', () {
      final hiKey = canonicalTrackLookupKey(
        'केसरिया (Official Video) [4K]',
        'Arijit Singh feat. Pritam',
      );
      expect(hiKey, isNotEmpty);
      expect(hiKey.startsWith('केसरिया|'), isTrue);
      expect(hiKey, contains('arijit singh'));
      expect(hiKey.contains('official'), isFalse);
      expect(hiKey.contains('4k'), isFalse);

      final paKey = canonicalTrackLookupKey(
        'ਪੰਜਾਬੀ (Official Audio)',
        'Diljit Dosanjh ft. Sia',
      );
      expect(paKey, isNotEmpty);
      expect(paKey.startsWith('ਪੰਜਾਬੀ|'), isTrue);
      expect(paKey, contains('diljit dosanjh'));
      expect(paKey.contains('official'), isFalse);
    });
  });

  group('4-layer DiscoveryLanguageGuard with Hinglish preservation', () {
    Track track({
      required String id,
      required String title,
      required String artist,
      String? language,
      String source = 'youtube',
    }) {
      return Track(
        id: id,
        title: title,
        artist: artist,
        durationMs: 210000,
        source: source,
        sourceId: id,
        language: language,
      );
    }

    test('Hindi dial allows Hindi, Devanagari, Hinglish, and bilingual Indian indie/DHH while rejecting pure Western English', () {
      final cases = <Track>[
        track(id: 'hi1', title: 'केसरिया', artist: 'Arijit Singh'),
        track(id: 'hi2', title: 'Tu Hai Kahan', artist: 'AUR'),
        track(id: 'hi3', title: 'Pyaar Ishq', artist: 'Indie Artist'),
        track(id: 'hi4', title: 'Cold/Mess', artist: 'Prateek Kuhad'),
        track(id: 'hi5', title: 'Alag Aasmaan', artist: 'Anuv Jain'),
        track(id: 'hi6', title: 'Nanchaku', artist: 'Seedhe Maut'),
      ];
      for (final t in cases) {
        final verdict = DiscoveryLanguageGuard.classify(t);
        expect(
          DiscoveryLanguageGuard.allows(
            selected: DiscoveryLanguage.hindi,
            verdict: verdict,
            track: t,
          ),
          isTrue,
          reason: 'Expected Hindi dial to allow "${t.title}" by ${t.artist} (got ${verdict.languageClass})',
        );
      }

      final pyaarIshqVerdict = DiscoveryLanguageGuard.classify(
        track(id: 'hi_pyaar', title: 'Pyaar Ishq', artist: 'Indie Artist'),
      );
      expect(
        pyaarIshqVerdict.languageClass,
        isNot(TrackLanguageClass.punjabi),
      );
      expect(
        pyaarIshqVerdict.languageClass,
        isNot(TrackLanguageClass.punjabiMixed),
      );

      for (final western in <Track>[
        track(id: 'en1', title: 'Starboy', artist: 'The Weeknd'),
        track(id: 'en2', title: 'Let It Happen', artist: 'Tame Impala'),
      ]) {
        final verdict = DiscoveryLanguageGuard.classify(western);
        expect(
          DiscoveryLanguageGuard.allows(
            selected: DiscoveryLanguage.hindi,
            verdict: verdict,
            track: western,
          ),
          isFalse,
          reason: 'Expected Hindi dial to reject "${western.title}" by ${western.artist}',
        );
      }
    });

    test('English dial allows pure English including short titles and rejects Hindi/Hinglish/Punjabi', () {
      for (final en in <Track>[
        track(id: 'e1', title: 'Starboy', artist: 'The Weeknd'),
        track(id: 'e2', title: 'Comfortably Numb', artist: 'Pink Floyd'),
      ]) {
        final verdict = DiscoveryLanguageGuard.classify(en);
        expect(
          DiscoveryLanguageGuard.allows(
            selected: DiscoveryLanguage.english,
            verdict: verdict,
            track: en,
          ),
          isTrue,
          reason: 'Expected English dial to allow "${en.title}" (got ${verdict.languageClass}, ${verdict.confidence})',
        );
      }

      for (final nonEn in <Track>[
        track(id: 'ne1', title: 'केसरिया', artist: 'Arijit Singh'),
        track(id: 'ne2', title: 'Tu Hai Kahan', artist: 'AUR'),
        track(id: 'ne3', title: 'Pyaar Ishq', artist: 'Indie Artist'),
        track(id: 'ne4', title: 'Jatt Da Muqabala', artist: 'Sidhu Moose Wala'),
      ]) {
        final verdict = DiscoveryLanguageGuard.classify(nonEn);
        expect(
          DiscoveryLanguageGuard.allows(
            selected: DiscoveryLanguage.english,
            verdict: verdict,
            track: nonEn,
          ),
          isFalse,
          reason: 'Expected English dial to reject "${nonEn.title}" (got ${verdict.languageClass})',
        );
      }
    });

    test('Punjabi dial allows Gurmukhi and Punjabi-mixed tracks and rejects pure English', () {
      for (final pa in <Track>[
        track(id: 'p1', title: 'ਪੰਜਾਬੀ ਗੀਤ', artist: 'Diljit Dosanjh'),
        track(id: 'p2', title: 'Sohniye Kudi Night', artist: 'Indie Artist'),
      ]) {
        final verdict = DiscoveryLanguageGuard.classify(pa);
        expect(
          DiscoveryLanguageGuard.allows(
            selected: DiscoveryLanguage.punjabi,
            verdict: verdict,
            track: pa,
          ),
          isTrue,
          reason: 'Expected Punjabi dial to allow "${pa.title}" (got ${verdict.languageClass})',
        );
      }

      final western = track(id: 'p_en', title: 'Starboy', artist: 'The Weeknd');
      expect(
        DiscoveryLanguageGuard.allows(
          selected: DiscoveryLanguage.punjabi,
          verdict: DiscoveryLanguageGuard.classify(western),
          track: western,
        ),
        isFalse,
      );
    });
  });

  group('Cold PO-Token background warm-up', () {
    test('returns null fast at ~mintTimeout and finishes caching in background', () async {
      var calls = 0;
      final service = PoTokenService(
        mintTimeout: const Duration(milliseconds: 50),
        backgroundMintTimeout: const Duration(seconds: 1),
        nativeInvoker: (visitorData, videoId, timeout) async {
          calls++;
          expect(timeout, const Duration(seconds: 1));
          await Future<void>.delayed(const Duration(milliseconds: 200));
          return <String, dynamic>{
            'gvsPoToken': 'bg_gvs_token_123',
            'contentPoToken': 'bg_content_token_123',
            'visitorData': visitorData,
          };
        },
      );

      final sw = Stopwatch()..start();
      final first = await service.getOrMintTokenResult(
        visitorData: 'vis_1',
        videoId: 'vid_1',
      );
      sw.stop();

      expect(first, isNull);
      expect(sw.elapsedMilliseconds, lessThan(180));
      expect(calls, 1);

      await Future<void>.delayed(const Duration(milliseconds: 260));
      final cached = await service.getCachedToken();
      expect(cached, isNotNull);
      expect(cached!.gvsPoToken, 'bg_gvs_token_123');
    });
  });

  group('Non-destructive [videoId] download re-linking', () {
    test('re-links shifted [videoId] file without deleting row or creating dl_file_ duplicate', () async {
      final db = AppDatabase(NativeDatabase.memory());
      final tempRoot = await Directory.systemTemp.createTemp('melo_114_tmp_');
      final docsRoot = await Directory.systemTemp.createTemp('melo_114_docs_');

      try {
        final dio = Dio();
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
          }) async => null,
          tempDirProvider: () async => tempRoot,
          docsDirProvider: () async => docsRoot,
          legacyTempDirProvider: () async => tempRoot,
        );

        const vid = 'dQw4w9WgXcQ';
        final existingTrack = Track(
          id: 'yt:$vid',
          title: 'Title',
          artist: 'Artist',
          durationMs: 212000,
          source: 'youtube',
          sourceId: vid,
          localPath: p.join(docsRoot.path, 'old_missing', 'Artist - Title.m4a'),
        );
        await db.tracksDao.upsertTrack(existingTrack);
        await db.downloadsDao.upsertDownload(
          DownloadItem(
            trackId: existingTrack.id,
            filePath: existingTrack.localPath!,
            format: 'm4a',
            sizeBytes: 1234,
            status: DownloadStatus.completed,
            progress: 1.0,
            downloadedAt: DateTime.now(),
          ),
        );

        final audioDir = await manager.getDownloadsAudioDir();
        final actualFile = File(p.join(audioDir.path, 'Artist - Title [$vid].m4a'));
        await actualFile.writeAsBytes(List<int>.filled(2048, 7), flush: true);

        await manager.reconcileOfflineDownloads();

        final allDownloads = await db.downloadsDao.getAllDownloads();
        expect(allDownloads.length, 1);
        expect(allDownloads.first.trackId, existingTrack.id);
        expect(allDownloads.first.filePath, actualFile.path);
        expect(
          allDownloads.any((d) => d.trackId.startsWith('dl_file_')),
          isFalse,
        );
        expect(LocalAudioIndex.lookup(existingTrack), actualFile.path);
        expect(LocalAudioIndex.hasLocal(existingTrack), isTrue);

        await manager.dispose();
      } finally {
        await db.close();
        if (await tempRoot.exists()) await tempRoot.delete(recursive: true);
        if (await docsRoot.exists()) await docsRoot.delete(recursive: true);
      }
    });
  });
}
