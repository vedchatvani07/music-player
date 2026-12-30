import 'dart:async';

import 'package:audio_service/audio_service.dart';
import 'package:dio/dio.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'app.dart';
import 'audio/audio_providers.dart';
import 'audio/audio_service_config.dart';
import 'audio/audio_telemetry.dart';
import 'audio/cache_manager.dart';
import 'audio/melo_audio_handler.dart';
import 'core/constants/app_constants.dart';
import 'core/startup/safe_startup.dart';
import 'data/db/app_database.dart';
import 'data/integrations/sponsorblock_service.dart';
import 'data/lyrics/lrclib_service.dart';
import 'data/providers/lossless_addon_provider.dart';
import 'data/providers/stream_resolver.dart';
import 'data/vault/melo_vault_crypto.dart';
import 'data/vault/melo_vault_server.dart';
import 'features/legal/privacy_policy_screen.dart';
import 'features/share/lyric_card_sheet.dart';
import 'theme/oled_theme.dart';

final SingleFlightGuard<MeloAudioHandler> _audioServiceInitGuard =
    SingleFlightGuard<MeloAudioHandler>();

/// Applies system UI chrome without ever blocking startup. Activity-bound
/// platform calls can hang forever when the engine starts headlessly from
/// `AudioService`, so they are fired and never awaited.
void _applySystemChromeSafely() {
  try {
    unawaited(
      SystemChrome.setEnabledSystemUIMode(
        SystemUiMode.edgeToEdge,
      ).catchError((Object _) {}),
    );
  } catch (_) {}
  try {
    OledTheme.applySystemUiOverlayStyle();
  } catch (_) {}
}

Future<MeloAudioHandler> _initAudioServiceOnce(
  MeloAudioHandler Function() builder,
) {
  return _audioServiceInitGuard.run(
    () => AudioService.init<MeloAudioHandler>(
      builder: builder,
      config: meloAudioServiceConfig,
    ),
  );
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();

  // Never await Activity-bound SystemChrome calls before runApp().
  _applySystemChromeSafely();

  final dio = Dio(
    BaseOptions(
      connectTimeout: AppConstants.defaultNetworkTimeout,
      receiveTimeout: AppConstants.defaultNetworkTimeout,
    ),
  );
  final database = AppDatabase();
  final delegatingLookup = DelegatingStreamCacheLookup();
  final losslessAddon = LosslessAddonProvider(dio: dio);
  final vaultCrypto = MeloVaultCrypto();
  late final CacheManager cacheManager;

  final vaultServer = MeloVaultServer(
    crypto: vaultCrypto,
    resolveVaultFile: (trackId) => cacheManager.findVaultFileForTrack(trackId),
  );

  final streamResolver = StreamResolver(
    downloadsDao: database.downloadsDao,
    tracksDao: database.tracksDao,
    settingsDao: database.settingsDao,
    cacheLookup: delegatingLookup,
    losslessAddon: losslessAddon,
    vaultServer: vaultServer,
  );
  final lrclibService = LrclibService(
    dio: dio,
    lyricsDao: database.lyricsDao,
  );
  cacheManager = CacheManager(
    dio: dio,
    downloadsDao: database.downloadsDao,
    tracksDao: database.tracksDao,
    settingsDao: database.settingsDao,
    lrclibService: lrclibService,
    vaultCrypto: vaultCrypto,
    onAddonUnavailable: streamResolver.markAddonTemporarilyUnavailable,
    resolveForDownload: (
      track, {
      qualityOverride,
      forceRefresh = false,
      excludedSources = const <String>{},
      cancelToken,
    }) {
      return streamResolver.resolve(
        track,
        qualityOverride: qualityOverride,
        forceRefresh: forceRefresh,
        excludedSources: excludedSources,
        forDownload: true,
        cancelToken: cancelToken,
      );
    },
    resolveForDownloadWithSource: (
      track, {
      qualityOverride,
      sourceOverride,
      forceRefresh = false,
      excludedSources = const <String>{},
      cancelToken,
    }) {
      return streamResolver.resolve(
        track,
        qualityOverride: qualityOverride,
        sourceOverride: sourceOverride,
        forceRefresh: forceRefresh,
        excludedSources: excludedSources,
        forDownload: true,
        cancelToken: cancelToken,
      );
    },
  );
  delegatingLookup.delegate = cacheManager;

  await guardedStartupStep<bool>(
    'vaultServer.start',
    () async {
      await vaultServer.start();
      return true;
    },
    fallback: false,
    timeout: const Duration(seconds: 4),
  );

  final sponsorBlockService = SponsorBlockService(
    dio: dio,
    settingsDao: database.settingsDao,
  );
  final audioTelemetry = AudioTelemetry();

  MeloAudioHandler buildAudioHandler() => MeloAudioHandler(
    streamResolver: streamResolver,
    cacheManager: cacheManager,
    tracksDao: database.tracksDao,
    libraryDao: database.libraryDao,
    sponsorBlockService: sponsorBlockService,
    audioTelemetry: audioTelemetry,
  );

  final audioHandler = await guardedStartupStep<MeloAudioHandler>(
    'AudioService.init',
    () => _initAudioServiceOnce(buildAudioHandler),
    fallback: buildAudioHandler(),
    timeout: const Duration(seconds: 6),
  );
  await guardedStartupStep<bool>(
    'audioHandler.initialize',
    () async {
      await audioHandler.initialize();
      return true;
    },
    fallback: false,
    timeout: const Duration(seconds: 5),
  );

  final hasCompletedOnboarding = await guardedStartupStep<bool>(
    'hasCompletedOnboarding',
    () => database.settingsDao.hasCompletedOnboarding(),
    fallback: true,
    timeout: const Duration(seconds: 4),
  );

  SharedPreferences? prefs;
  try {
    prefs = await SharedPreferences.getInstance().timeout(
      const Duration(seconds: 4),
    );
  } catch (_) {
    prefs = null;
  }
  final hasAcceptedPolicy = prefs?.getBool(settingPolicyAcceptedKey) ?? false;

  unawaited(
    Future<void>(() async {
      try {
        await cacheManager.migrateLegacyCacheToVault();
      } catch (_) {}
    }),
  );
  unawaited(pruneShareCardsCache());

  runApp(
    ProviderScope(
      overrides: [
        sharedDioProvider.overrideWithValue(dio),
        appDatabaseProvider.overrideWithValue(database),
        delegatingCacheLookupProvider.overrideWithValue(delegatingLookup),
        losslessAddonProvider.overrideWithValue(losslessAddon),
        meloVaultCryptoProvider.overrideWithValue(vaultCrypto),
        meloVaultServerProvider.overrideWithValue(vaultServer),
        streamResolverProvider.overrideWithValue(streamResolver),
        lrclibServiceProvider.overrideWithValue(lrclibService),
        cacheManagerProvider.overrideWithValue(cacheManager),
        sponsorBlockServiceProvider.overrideWithValue(sponsorBlockService),
        audioTelemetryProvider.overrideWithValue(audioTelemetry),
        audioHandlerProvider.overrideWithValue(audioHandler),
        onboardingCompletedProvider.overrideWith(
          (ref) => hasCompletedOnboarding,
        ),
        policyAcceptedProvider.overrideWith((ref) => hasAcceptedPolicy),
      ],
      child: const MeloApp(),
    ),
  );
}
