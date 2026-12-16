import 'dart:async';

import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mobile/audio/audio_providers.dart';
import 'package:mobile/audio/cache_manager.dart';
import 'package:mobile/data/db/app_database.dart';
import 'package:mobile/data/lyrics/lrclib_service.dart';
import 'package:mobile/data/models/download_source_option.dart';
import 'package:mobile/data/models/track.dart';
import 'package:mobile/data/providers/stream_resolver.dart';
import 'package:mobile/widgets/download_source_sheet.dart';

class _FakeStreamResolver extends StreamResolver {
  _FakeStreamResolver({
    required super.downloadsDao,
    required super.tracksDao,
    required super.settingsDao,
    required this.onProbe,
  }) : super(providers: const []);

  final Stream<DownloadSourceOption> Function(CancelToken? cancelToken) onProbe;

  @override
  Stream<DownloadSourceOption> probeDownloadSources(
    Track track, {
    CancelToken? cancelToken,
  }) => onProbe(cancelToken);
}

void main() {
  const sampleTrack = Track(
    id: 'yt:sheet1',
    title: 'Starboy',
    artist: 'The Weeknd',
    durationMs: 230000,
    source: 'youtube',
    sourceId: 'vid_sheet1',
  );

  testWidgets('DownloadSourceSheet shows probing state, sorts verified sources by priority, and passes exact chosen stream on tap', (
    tester,
  ) async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);

    final controller = StreamController<DownloadSourceOption>.broadcast();
    final resolver = _FakeStreamResolver(
      downloadsDao: db.downloadsDao,
      tracksDao: db.tracksDao,
      settingsDao: db.settingsDao,
      onProbe: (_) => controller.stream,
    );

    ResolvedStream? chosenStream;

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          streamResolverProvider.overrideWithValue(resolver),
        ],
        child: MaterialApp(
          home: Scaffold(
            body: DownloadSourceSheet(
              track: sampleTrack,
              onSelect: (option) async {
                chosenStream = option.stream;
              },
            ),
          ),
        ),
      ),
    );

    await tester.pump();
    expect(find.text('Choose download source'), findsOneWidget);
    expect(find.text('Checking available sources...'), findsOneWidget);

    // Emit lower-priority JioSaavn first, then higher-priority YouTube
    controller.add(
      const DownloadSourceOption(
        sourceId: 'jiosaavn',
        displayName: 'JioSaavn',
        qualityLabel: 'M4A • 320 kbps',
        sizeBytes: 8400000,
        stream: ResolvedStream(
          uri: 'https://saavn.example/320.mp4',
          isLocal: false,
          format: 'm4a',
          bitrateKbps: 320,
          source: 'jiosaavn',
        ),
        sortPriority: 300,
      ),
    );
    await tester.pump();

    controller.add(
      const DownloadSourceOption(
        sourceId: 'youtube',
        displayName: 'YouTube',
        qualityLabel: 'Opus • High',
        sizeBytes: 4200000,
        stream: ResolvedStream(
          uri: 'https://yt.example/high.opus',
          isLocal: false,
          format: 'opus',
          bitrateKbps: 160,
          source: 'youtube',
        ),
        sortPriority: 400,
      ),
    );
    await controller.close();
    await tester.pumpAndSettle();

    expect(find.text('Checking available sources...'), findsNothing);
    expect(find.text('YouTube'), findsOneWidget);
    expect(find.text('JioSaavn'), findsOneWidget);
    expect(find.text('Opus • High'), findsOneWidget);
    expect(find.text('M4A • 320 kbps'), findsOneWidget);

    // Verify YouTube appears above JioSaavn (higher sortPriority)
    final ytTop = tester.getTopLeft(find.text('YouTube')).dy;
    final jioTop = tester.getTopLeft(find.text('JioSaavn')).dy;
    expect(ytTop, lessThan(jioTop));

    await tester.tap(find.text('JioSaavn'));
    await tester.pumpAndSettle();
    expect(chosenStream?.uri, 'https://saavn.example/320.mp4');
    expect(chosenStream?.source, 'jiosaavn');
  });

  testWidgets('DownloadSourceSheet shows consumer empty state when zero sources verify reachable', (
    tester,
  ) async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);

    final resolver = _FakeStreamResolver(
      downloadsDao: db.downloadsDao,
      tracksDao: db.tracksDao,
      settingsDao: db.settingsDao,
      onProbe: (_) => const Stream<DownloadSourceOption>.empty(),
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          streamResolverProvider.overrideWithValue(resolver),
        ],
        child: MaterialApp(
          home: Scaffold(
            body: DownloadSourceSheet(
              track: sampleTrack,
              onSelect: (_) async {},
            ),
          ),
        ),
      ),
    );

    await tester.pumpAndSettle();
    expect(
      find.text('No downloadable sources found for this track'),
      findsOneWidget,
    );
  });

  testWidgets('showDownloadSourceSheet enqueues chosen preferredStream directly on CacheManager', (
    tester,
  ) async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);

    final dio = Dio();
    final resolver = _FakeStreamResolver(
      downloadsDao: db.downloadsDao,
      tracksDao: db.tracksDao,
      settingsDao: db.settingsDao,
      onProbe: (_) => Stream<DownloadSourceOption>.fromIterable([
        const DownloadSourceOption(
          sourceId: 'bandcamp',
          displayName: 'Bandcamp',
          qualityLabel: 'MP3 • 128 kbps',
          sizeBytes: 3100000,
          stream: ResolvedStream(
            uri: 'https://bcbits.example/track.mp3',
            isLocal: false,
            format: 'mp3',
            bitrateKbps: 128,
            source: 'bandcamp',
          ),
          sortPriority: 100,
        ),
      ]),
    );

    final mockCache = _SpyCacheManager(
      dio: dio,
      downloadsDao: db.downloadsDao,
      tracksDao: db.tracksDao,
      settingsDao: db.settingsDao,
      lrclibService: LrclibService(dio: dio, lyricsDao: db.lyricsDao),
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          streamResolverProvider.overrideWithValue(resolver),
          cacheManagerProvider.overrideWithValue(mockCache),
        ],
        child: MaterialApp(
          home: Scaffold(
            body: Consumer(
              builder: (context, ref, _) => FilledButton(
                onPressed: () =>
                    unawaited(showDownloadSourceSheet(context, ref, sampleTrack)),
                child: const Text('Open Picker'),
              ),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('Open Picker'));
    await tester.pumpAndSettle();

    expect(find.text('Bandcamp'), findsOneWidget);
    await tester.tap(find.text('Bandcamp'));
    await tester.pumpAndSettle();

    expect(
      mockCache.capturedPreferredStream?.uri,
      'https://bcbits.example/track.mp3',
    );
    expect(find.text('Downloading from Bandcamp...'), findsOneWidget);
  });
}

class _SpyCacheManager extends CacheManager {
  _SpyCacheManager({
    required super.dio,
    required super.downloadsDao,
    required super.tracksDao,
    required super.settingsDao,
    required super.lrclibService,
  }) : super(
          resolveForDownload: (
            _, {
            qualityOverride,
            forceRefresh = false,
            excludedSources = const <String>{},
            cancelToken,
          }) async => null,
        );

  ResolvedStream? capturedPreferredStream;

  @override
  Future<DownloadEnqueueResult> enqueueDownload(
    Track track, {
    AudioQualityPreset? quality,
    ResolvedStream? preferredStream,
  }) async {
    capturedPreferredStream = preferredStream;
    return const DownloadEnqueueResult(accepted: true);
  }
}
