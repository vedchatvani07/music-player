import 'dart:async';

import 'package:audio_service/audio_service.dart';
import 'package:dio/dio.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'app.dart';
import 'features/legal/privacy_policy_screen.dart';
import 'audio/audio_providers.dart';
import 'audio/audio_telemetry.dart';
import 'audio/cache_manager.dart';
import 'audio/melo_audio_handler.dart';
import 'core/constants/app_constants.dart';
import 'core/theme/oled_tokens.dart';
import 'data/db/app_database.dart';
import 'data/integrations/sponsorblock_service.dart';
import 'data/lyrics/lrclib_service.dart';
import 'data/providers/lossless_addon_provider.dart';
import 'data/providers/stream_resolver.dart';
import 'data/vault/melo_vault_crypto.dart';
import 'data/vault/melo_vault_server.dart';
import 'features/share/lyric_card_sheet.dart';
import 'theme/oled_theme.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();

  await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
  OledTheme.applySystemUiOverlayStyle();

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
        cancelToken: cancelToken,
      );
    },
  );
  delegatingLookup.delegate = cacheManager;
  await vaultServer.start();

  final sponsorBlockService = SponsorBlockService(
    dio: dio,
    settingsDao: database.settingsDao,
  );
  final audioTelemetry = AudioTelemetry();

  final audioHandler = await AudioService.init<MeloAudioHandler>(
    builder: () => MeloAudioHandler(
      streamResolver: streamResolver,
      cacheManager: cacheManager,
      tracksDao: database.tracksDao,
      libraryDao: database.libraryDao,
      sponsorBlockService: sponsorBlockService,
      audioTelemetry: audioTelemetry,
    ),
    config: const AudioServiceConfig(
      androidNotificationChannelId: 'com.melo.mobile.channel.audio',
      androidNotificationChannelName: 'MELØ Playback',
      androidNotificationChannelDescription: 'Music playback controls',
      androidNotificationIcon: 'drawable/ic_stat_melo',
      androidNotificationOngoing: true,
      androidStopForegroundOnPause: true,
      androidNotificationClickStartsActivity: true,
      androidShowNotificationBadge: false,
      notificationColor: OledTokens.oledBlack,
    ),
  );
  await audioHandler.initialize();
  final hasCompletedOnboarding =
      await database.settingsDao.hasCompletedOnboarding();
  final prefs = await SharedPreferences.getInstance();
  final hasAcceptedPolicy = prefs.getBool(settingPolicyAcceptedKey) ?? false;
  unawaited(cacheManager.migrateLegacyCacheToVault());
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
        policyAcceptedProvider.overrideWith(
          (ref) => hasAcceptedPolicy,
        ),
      ],
      child: const MeloApp(),
    ),
  );
}
