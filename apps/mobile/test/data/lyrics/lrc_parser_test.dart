import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mobile/data/db/app_database.dart';
import 'package:mobile/data/lyrics/lrc_parser.dart';
import 'package:mobile/data/lyrics/lrclib_service.dart';
import 'package:mobile/data/models/track.dart';

class _MockLrcHttpAdapter implements HttpClientAdapter {
  _MockLrcHttpAdapter(this.onFetch);

  final Future<ResponseBody> Function(RequestOptions options) onFetch;
  int callCount = 0;
  final List<RequestOptions> requests = [];

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) {
    callCount++;
    requests.add(options);
    return onFetch(options);
  }

  @override
  void close({bool force = false}) {}
}

void main() {
  group('LrcParser', () {
    test('parses standard [mm:ss.xx] & [mm:ss.xxx], expands multi-timestamp lines, and sorts chronologically', () {
      const lrc = '''
[ar:The Weeknd]
[00:12.500]Late night drive
[00:05.00][00:25.25]Repeated chorus line
''';

      final doc = LrcParser.parse(
        trackId: 't1',
        syncedLrc: lrc,
        trackDurationMs: 40000,
      );

      expect(doc.hasSyncedLyrics, isTrue);
      expect(doc.isInstrumental, isFalse);
      expect(doc.lines.length, 3);

      expect(doc.lines[0].startMs, 5000);
      expect(doc.lines[0].endMs, 12500);
      expect(doc.lines[0].text, 'Repeated chorus line');

      expect(doc.lines[1].startMs, 12500);
      expect(doc.lines[1].endMs, 25250);
      expect(doc.lines[1].text, 'Late night drive');

      expect(doc.lines[2].startMs, 25250);
      expect(doc.lines[2].endMs, 40000);
      expect(doc.lines[2].text, 'Repeated chorus line');
    });

    test('synthesizes proportional monotonic word timings when only line timestamps exist', () {
      const lrc = '''
[00:10.00]I am supercalifragilistic
[00:14.00]Done
''';

      final doc = LrcParser.parse(
        trackId: 't2',
        syncedLrc: lrc,
        trackDurationMs: 20000,
      );

      final firstLine = doc.lines[0];
      expect(firstLine.words.map((w) => w.text), ['I', 'am', 'supercalifragilistic']);
      expect(firstLine.words.first.startMs, 10000);
      expect(firstLine.words.last.endMs, 14000);

      for (var i = 0; i < firstLine.words.length; i++) {
        final w = firstLine.words[i];
        expect(w.endMs, greaterThan(w.startMs));
        if (i + 1 < firstLine.words.length) {
          expect(w.endMs, firstLine.words[i + 1].startMs);
        }
      }

      // Longer word gets strictly longer duration slice than short "I"
      final shortWordDur = firstLine.words[0].endMs - firstLine.words[0].startMs;
      final longWordDur = firstLine.words[2].endMs - firstLine.words[2].startMs;
      expect(longWordDur, greaterThan(shortWordDur));
    });

    test('parses enhanced <mm:ss.xx> word-level timestamps directly', () {
      const lrc = '''
[00:10.00]<00:10.00>Neon <00:10.60>lights <00:11.40>glow
[00:13.00]Fade
''';

      final doc = LrcParser.parse(
        trackId: 't3',
        syncedLrc: lrc,
        trackDurationMs: 18000,
      );

      final words = doc.lines[0].words;
      expect(words.length, 3);
      expect(words[0].text, 'Neon');
      expect(words[0].startMs, 10000);
      expect(words[0].endMs, 10600);
      expect(words[1].text, 'lights');
      expect(words[1].startMs, 10600);
      expect(words[1].endMs, 11400);
      expect(words[2].text, 'glow');
      expect(words[2].startMs, 11400);
      expect(words[2].endMs, 13000);
    });

    test('detects [instrumental] markers and plain lyrics fallback', () {
      final instrDoc = LrcParser.parse(
        trackId: 't4',
        syncedLrc: '[00:05.00][Instrumental]',
      );
      expect(instrDoc.isInstrumental, isTrue);

      final flagDoc = LrcParser.parse(
        trackId: 't5',
        isInstrumentalFlag: true,
      );
      expect(flagDoc.isInstrumental, isTrue);

      final plainDoc = LrcParser.parse(
        trackId: 't6',
        plainLyrics: 'Verse one\nChorus',
      );
      expect(plainDoc.hasSyncedLyrics, isFalse);
      expect(plainDoc.isInstrumental, isFalse);
      expect(plainDoc.plainLyrics, 'Verse one\nChorus');
    });
  });

  group('LrclibService', () {
    late AppDatabase db;

    const sampleTrack = Track(
      id: 'yt:lrc1',
      title: 'Blinding Lights',
      artist: 'The Weeknd',
      album: 'After Hours',
      durationMs: 200000,
      source: 'youtube',
      sourceId: 'lrc1',
    );

    setUp(() {
      db = AppDatabase(NativeDatabase.memory());
    });

    tearDown(() async {
      await db.close();
    });

    test('serves LyricsCache first with zero HTTP calls', () async {
      await db.tracksDao.upsertTrack(sampleTrack);
      await db.lyricsDao.saveLyricsCache(
        trackId: sampleTrack.id,
        syncedLrc: '[00:08.00]Cached line',
        plainLyrics: 'Cached line',
      );

      final adapter = _MockLrcHttpAdapter((_) async {
        fail('HTTP should not be called when LyricsCache hits');
      });
      final dio = Dio()..httpClientAdapter = adapter;
      final service = LrclibService(dio: dio, lyricsDao: db.lyricsDao);

      final doc = await service.getLyrics(sampleTrack);
      expect(doc, isNotNull);
      expect(doc!.lines.first.text, 'Cached line');
      expect(adapter.callCount, 0);
    });

    test('falls back from 404 /api/get to /api/search within +-4s preferring syncedLyrics and caches result', () async {
      await db.tracksDao.upsertTrack(sampleTrack);

      final adapter = _MockLrcHttpAdapter((options) async {
        if (!options.uri.host.contains('lrclib.net')) {
          return ResponseBody.fromString('Not found', 404);
        }
        expect(options.headers['User-Agent'], LrclibService.userAgentHeader);
        if (options.path.endsWith('/get')) {
          return ResponseBody.fromString(
            jsonEncode({'message': 'Not found'}),
            404,
            headers: {
              Headers.contentTypeHeader: [Headers.jsonContentType],
            },
          );
        }
        return ResponseBody.fromString(
          jsonEncode([
            {
              'id': 1,
              'duration': 210, // +10s outside +-4s tolerance
              'syncedLyrics': '[00:01.00]Wrong song',
            },
            {
              'id': 2,
              'duration': 200, // exact, unsynced only
              'plainLyrics': 'Unsynced text',
            },
            {
              'id': 3,
              'duration': 202, // within +-4s AND synced
              'syncedLyrics': '[00:13.00]I said ooh',
              'plainLyrics': 'I said ooh',
            },
          ]),
          200,
          headers: {
            Headers.contentTypeHeader: [Headers.jsonContentType],
          },
        );
      });

      final dio = Dio()..httpClientAdapter = adapter;
      final service = LrclibService(dio: dio, lyricsDao: db.lyricsDao);

      final doc = await service.getLyrics(sampleTrack);
      expect(doc, isNotNull);
      expect(doc!.hasSyncedLyrics, isTrue);
      expect(doc.lines.first.text, 'I said ooh');
      expect(
        adapter.requests.where((r) => r.uri.host == 'lrclib.net').length,
        2,
      );

      // Verify persisted into Drift LyricsCache
      final cached = await db.lyricsDao.getCachedLyrics(sampleTrack.id);
      expect(cached?.syncedLrc, '[00:13.00]I said ooh');
    });
  });
}
