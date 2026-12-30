import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mobile/app.dart';
import 'package:mobile/audio/audio_providers.dart';
import 'package:mobile/audio/audio_telemetry.dart';
import 'package:mobile/audio/cache_manager.dart';
import 'package:mobile/core/constants/app_constants.dart';
import 'package:mobile/data/db/app_database.dart';
import 'package:mobile/data/lyrics/lrclib_service.dart';
import 'package:mobile/data/models/download_item.dart';
import 'package:mobile/data/models/track.dart';
import 'package:mobile/data/providers/lossless_addon_provider.dart';
import 'package:mobile/data/providers/stream_resolver.dart';
import 'package:mobile/data/services/fresh_finds_service.dart';
import 'package:mobile/data/services/new_release_radar_service.dart';
import 'package:mobile/data/services/recommendation_service.dart';
import 'package:mobile/data/vault/melo_vault_crypto.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _OkManifestAdapter implements HttpClientAdapter {
  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    return ResponseBody.fromString(
      jsonEncode({'name': 'External Source', 'version': '1.0.0'}),
      200,
      headers: {
        Headers.contentTypeHeader: [Headers.jsonContentType],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

void main() {
  late Directory tempRoot;
  late Directory docsRoot;

  setUp(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues(<String, Object>{});
    tempRoot = await Directory.systemTemp.createTemp('melo_boot_tmp_');
    docsRoot = await Directory.systemTemp.createTemp('melo_boot_doc_');
  });

  tearDown(() async {
    if (await tempRoot.exists()) await tempRoot.delete(recursive: true);
    if (await docsRoot.exists()) await docsRoot.delete(recursive: true);
  });

  testWidgets(
    'MeloApp boots on OLED Home, switches to Library, and manages External Audio Source cleanly',
    (tester) async {
      final dio = Dio();
      final db = AppDatabase(NativeDatabase.memory());
      final telemetry = AudioTelemetry(
        channel: const EventChannel('com.melo.mobile/test_widget_telemetry'),
        hasRecordAudioPermission: () async => false,
      );
      final addonProvider = LosslessAddonProvider(
        dio: Dio()..httpClientAdapter = _OkManifestAdapter(),
      );
      final resolver = StreamResolver(
        downloadsDao: db.downloadsDao,
        tracksDao: db.tracksDao,
        settingsDao: db.settingsDao,
        providers: const [],
      );
      final cacheManager = CacheManager(
        dio: dio,
        downloadsDao: db.downloadsDao,
        tracksDao: db.tracksDao,
        settingsDao: db.settingsDao,
        lrclibService: LrclibService(dio: dio, lyricsDao: db.lyricsDao),
        vaultCrypto: MeloVaultCrypto(
          inMemoryOverrideKey: Uint8List.fromList(List<int>.filled(32, 3)),
        ),
        tempDirProvider: () async => tempRoot,
        docsDirProvider: () async => docsRoot,
        resolveForDownload: (
          _, {
          qualityOverride,
          forceRefresh = false,
          excludedSources = const <String>{},
          cancelToken,
        }) async => null,
      );
      addTearDown(() async {
        await cacheManager.dispose();
        await telemetry.dispose();
        await db.close();
      });

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            audioTelemetryProvider.overrideWithValue(telemetry),
            losslessAddonProvider.overrideWithValue(addonProvider),
            cacheManagerProvider.overrideWithValue(cacheManager),
            deviceOfflineProvider.overrideWith((ref) => Stream<bool>.value(false)),
            currentTrackProvider.overrideWith(
              (ref) => Stream<Track?>.value(null),
            ),
            playbackStateProvider.overrideWith((ref) => const Stream.empty()),
            positionStreamProvider.overrideWith(
              (ref) => Stream<Duration>.value(Duration.zero),
            ),
            durationStreamProvider.overrideWith(
              (ref) => Stream<Duration?>.value(null),
            ),
            telemetryStreamProvider.overrideWith((ref) => telemetry.stream),
            sponsorSkipStreamProvider.overrideWith(
              (ref) => const Stream.empty(),
            ),
            playerNoticeStreamProvider.overrideWith(
              (ref) => const Stream.empty(),
            ),
            downloadNoticeStreamProvider.overrideWith(
              (ref) => const Stream.empty(),
            ),
            downloadsListProvider.overrideWith(
              (ref) => Stream<List<DownloadItem>>.value(const []),
            ),
            recommendationServiceProvider.overrideWithValue(
              RecommendationService(
                libraryDao: db.libraryDao,
                streamResolver: resolver,
                discoveryFetcher: (_, _) async => const [],
              ),
            ),
            freshFindsProvider.overrideWith(
              (ref) async => const FreshFindsStateResult(
                tracks: [],
                onboardingLanguages: ['English'],
                languagePills: ['English'],
                activeLanguage: 'English',
                availableGenres: [FreshFindsGenre.mix],
                activeGenre: FreshFindsGenre.mix,
              ),
            ),
            newReleaseRadarProvider.overrideWith(
              (ref) async => const <NewReleaseEntry>[],
            ),
            usernameProvider.overrideWith((ref) async => ''),
          ],
          child: const MeloApp(),
        ),
      );

      await tester.pumpAndSettle();

      // Home tab renders cleanly with Quick Picks & Starter Artists on cold start
      expect(find.text('Quick Picks'), findsOneWidget);
      await tester.scrollUntilVisible(
        find.text('Starter Artists'),
        220.0,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.text('Starter Artists'), findsOneWidget);

      // Navigate to Library tab and open Settings screen via cogwheel button
      await tester.tap(find.text('Library').last);
      await tester.pumpAndSettle();

      expect(find.text(AppConstants.copyLikedSongs), findsOneWidget);
      expect(find.textContaining('Downloads ('), findsOneWidget);

      await tester.tap(find.byKey(const Key('library_settings_button')));
      await tester.pumpAndSettle();

      await tester.scrollUntilVisible(
        find.byKey(const Key('settings_addon_url_input')),
        320.0,
        scrollable: find.descendant(
          of: find.byKey(const Key('settings_screen')),
          matching: find.byType(Scrollable),
        ).first,
      );
      await tester.pumpAndSettle();

      expect(find.text('Lossless Addon Servers'), findsOneWidget);

      await tester.enterText(
        find.byKey(const Key('settings_addon_url_input')),
        AppConstants.defaultExternalAddonUrl,
      );
      await tester.tap(find.byKey(const Key('settings_addon_add_button')));
      await tester.pump();
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 40)),
      );
      await tester.pumpAndSettle();
      expect(find.text('External Source'), findsOneWidget);
      expect(find.text('1 active'), findsOneWidget);

      Navigator.of(
        tester.element(find.text('Lossless Addon Servers').first),
      ).pop();
      await tester.pumpAndSettle();
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 50));
    },
  );
}
