import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mobile/core/constants/app_constants.dart';
import 'package:mobile/data/db/app_database.dart';
import 'package:mobile/data/integrations/sponsorblock_service.dart';
import 'package:mobile/data/models/sponsor_segment.dart';

class _MockSponsorAdapter implements HttpClientAdapter {
  _MockSponsorAdapter(this.onFetch);
  final Future<ResponseBody> Function(RequestOptions options) onFetch;
  int callCount = 0;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) {
    callCount++;
    return onFetch(options);
  }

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

  test('fetches segments, caches in SponsorBlockCache, and serves from cache with 0 HTTP calls', () async {
    final adapter = _MockSponsorAdapter((options) async {
      return ResponseBody.fromString(
        jsonEncode([
          {
            'UUID': 'seg-intro-1',
            'segment': [0.0, 14.5],
            'category': 'intro',
          },
        ]),
        200,
        headers: {
          Headers.contentTypeHeader: [Headers.jsonContentType],
        },
      );
    });

    final service = SponsorBlockService(
      dio: Dio()..httpClientAdapter = adapter,
      settingsDao: db.settingsDao,
    );

    // Off by default until explicitly enabled by user
    expect(await service.fetchSegments('ytVid123'), isEmpty);
    expect(adapter.callCount, 0);

    await db.settingsDao.setBoolSetting(
      AppConstants.settingSponsorBlockEnabled,
      true,
    );

    final first = await service.fetchSegments('ytVid123');
    expect(first.length, 1);
    expect(first.first.uuid, 'seg-intro-1');
    expect(first.first.startMs, 0);
    expect(first.first.endMs, 14500);
    expect(adapter.callCount, 1);

    // Repeat lookup uses 14-day Drift cache with 0 network calls
    final second = await service.fetchSegments('ytVid123');
    expect(second, equals(first));
    expect(adapter.callCount, 1);

    await service.dispose();
  });

  test('HTTP 404 caches empty [] silently and disabled setting skips network cleanly', () async {
    final adapter = _MockSponsorAdapter((options) async {
      return ResponseBody.fromString('Not Found', 404);
    });

    final service = SponsorBlockService(
      dio: Dio()..httpClientAdapter = adapter,
      settingsDao: db.settingsDao,
    );

    await db.settingsDao.setBoolSetting(
      AppConstants.settingSponsorBlockEnabled,
      true,
    );

    final clean = await service.fetchSegments('cleanVid');
    expect(clean, isEmpty);
    expect(adapter.callCount, 1);

    // Repeat 404 lookup hits empty cached row (0 network calls)
    final cachedClean = await service.fetchSegments('cleanVid');
    expect(cachedClean, isEmpty);
    expect(adapter.callCount, 1);

    // Disabled setting returns [] immediately with 0 HTTP calls
    await db.settingsDao.setBoolSetting(
      AppConstants.settingSponsorBlockEnabled,
      false,
    );
    final disabledRes = await service.fetchSegments('anotherVid');
    expect(disabledRes, isEmpty);
    expect(adapter.callCount, 1);

    await service.dispose();
  });

  test('evaluatePosition skips inside [startMs, endMs - 500ms) and undoSkip seeks back without re-skipping', () async {
    final service = SponsorBlockService(
      dio: Dio(),
      settingsDao: db.settingsDao,
    );

    const seg = SponsorSegment(
      uuid: 'seg-nonmusic-1',
      startMs: 5000,
      endMs: 18000,
      category: 'music_offtopic',
    );
    service.resetSession(trackId: 'yt:1', segments: const [seg]);

    // Before segment start -> no skip
    expect(service.evaluatePosition(3000), isNull);

    // Near end (>= endMs - 500ms) -> no skip
    expect(service.evaluatePosition(17600), isNull);

    // Inside segment -> skips to 18000ms
    final decision = service.evaluatePosition(6000);
    expect(decision, isNotNull);
    expect(decision!.targetPositionMs, 18000);
    expect(decision.message, AppConstants.copySponsorBlockSkipped);

    // Already skipped -> does not fire twice
    expect(service.evaluatePosition(8000), isNull);

    // Undo returns startMs (5000ms) and permanently ignores segment for this session
    final undoTarget = service.undoSkip(seg.uuid);
    expect(undoTarget, 5000);
    expect(service.evaluatePosition(5200), isNull);
    expect(service.evaluatePosition(10000), isNull);

    await service.dispose();
  });
}
