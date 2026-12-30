import 'dart:async';
import 'dart:io';

import 'package:audio_service/audio_service.dart';
import 'package:dio/dio.dart';
import 'package:flutter/painting.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/audio/audio_effects_controller.dart';
import '../core/audio/audio_output_capabilities.dart';
import '../core/audio/audio_source_preference.dart';
import '../core/audio/osmosis_transition_engine.dart';
import '../core/color/palette_extractor.dart';
import '../core/constants/app_constants.dart';
import '../core/utils/private_session_state.dart';
import '../core/utils/username_formatter.dart';
import '../core/jam/wavelength_controller.dart';
import '../core/jam/wavelength_models.dart';
import '../core/jam/wavelength_service.dart';
import '../core/recommendations/radio_service.dart';
import '../core/recommendations/recommendation_engine.dart';
import '../core/services/artist_portrait_resolver.dart';
import '../core/services/artwork_upgrade_service.dart';
import '../core/services/app_update_service.dart';
import '../core/social/collab_blend_service.dart';
import '../core/sync/cloud_sync_controller.dart';
import '../core/sync/cloud_sync_models.dart';
import '../core/sync/cloud_sync_service.dart';
import '../core/system/device_health_monitor.dart';
import '../core/system/offline_mode_controller.dart';
import '../features/lyrics/lyric_style_controller.dart';
import '../features/settings/app_font_controller.dart';
import '../features/visualizer/living_cover/living_cover_backdrop_prefs.dart';
import '../widgets/track_artwork.dart';
import '../data/db/app_database.dart';
import '../data/db/daos/discovery_dao.dart';
import '../data/db/daos/downloads_dao.dart';
import '../data/db/daos/library_dao.dart';
import '../data/db/daos/lyrics_dao.dart';
import '../data/db/daos/settings_dao.dart';
import '../data/db/daos/tracks_dao.dart';
import '../data/integrations/sponsorblock_service.dart';
import '../data/integrations/spotify_importer.dart';
import '../data/lyrics/lrclib_service.dart';
import '../data/models/audio_telemetry_frame.dart';
import '../data/models/download_item.dart';
import '../data/models/lyric_models.dart';
import '../data/models/track.dart';
import '../data/providers/audio_provider.dart';
import '../data/providers/bandcamp_provider.dart';
import '../data/providers/innertube_provider.dart';
import '../data/providers/jiosaavn_provider.dart';
import '../data/providers/po_token_service.dart';
import '../data/providers/remote_client_config.dart';
import '../data/providers/local_audio_scanner.dart';
import '../data/providers/lossless_addon_provider.dart';
import '../data/providers/opensubsonic_provider.dart';
import '../data/providers/soundcloud_provider.dart';
import '../data/providers/stream_resolver.dart';
import '../data/services/artist_album_service.dart';
import '../data/services/discovery_language_guard.dart';
import '../data/services/discovery_paradise_service.dart';
import '../data/services/fresh_finds_service.dart';
import '../data/services/playlist_import_service.dart';
import '../data/services/recommendation_service.dart';
import '../data/services/spotify_import_service.dart';
import '../data/vault/melo_vault_backup.dart';
import '../data/vault/melo_vault_crypto.dart';
import '../data/vault/melo_vault_server.dart';
import '../features/player/sleep_timer_controller.dart';
import 'audio_telemetry.dart';
import 'cache_manager.dart';
import 'melo_audio_handler.dart';
import 'solstice_engine.dart';

/// Breaks the circular construction dependency between `StreamResolver` (needs
/// `StreamCacheLookup`) and `CacheManager` (needs a download stream resolver).
class DelegatingStreamCacheLookup implements StreamCacheLookup {
  StreamCacheLookup? delegate;

  @override
  Future<ResolvedStream?> getCachedStream(String trackId) async {
    return delegate?.getCachedStream(trackId);
  }
}

final sharedDioProvider = Provider<Dio>((ref) {
  return Dio(
    BaseOptions(
      connectTimeout: AppConstants.defaultNetworkTimeout,
      receiveTimeout: AppConstants.defaultNetworkTimeout,
    ),
  );
});

final appDatabaseProvider = Provider<AppDatabase>((ref) {
  final db = AppDatabase();
  ref.onDispose(() {
    db.close();
  });
  return db;
});

final tracksDaoProvider = Provider<TracksDao>(
  (ref) => ref.watch(appDatabaseProvider).tracksDao,
);

final downloadsDaoProvider = Provider<DownloadsDao>(
  (ref) => ref.watch(appDatabaseProvider).downloadsDao,
);

final libraryDaoProvider = Provider<LibraryDao>(
  (ref) => ref.watch(appDatabaseProvider).libraryDao,
);

final lyricsDaoProvider = Provider<LyricsDao>(
  (ref) => ref.watch(appDatabaseProvider).lyricsDao,
);

final settingsDaoProvider = Provider<SettingsDao>(
  (ref) => ref.watch(appDatabaseProvider).settingsDao,
);

final poTokenServiceProvider = Provider<PoTokenService>((ref) {
  return PoTokenService();
});

final innerTubeProvider = Provider<InnerTubeProvider>((ref) {
  final settings = ref.watch(settingsDaoProvider);
  return InnerTubeProvider(
    poTokenService: ref.watch(poTokenServiceProvider),
    clientConfigLoader: () async => RemoteClientConfig.parse(
      await settings.getSetting(AppConstants.settingRemoteClientConfig),
    ),
  );
});

final lrclibServiceProvider = Provider<LrclibService>((ref) {
  return LrclibService(
    dio: ref.watch(sharedDioProvider),
    lyricsDao: ref.watch(lyricsDaoProvider),
    innerTubeProvider: ref.watch(innerTubeProvider),
  );
});

final sponsorBlockServiceProvider = Provider<SponsorBlockService>((ref) {
  final service = SponsorBlockService(
    dio: ref.watch(sharedDioProvider),
    settingsDao: ref.watch(settingsDaoProvider),
  );
  ref.onDispose(service.dispose);
  return service;
});

final spotifyImporterProvider = Provider<SpotifyImporter>((ref) {
  return SpotifyImporter(
    dio: ref.watch(sharedDioProvider),
    tracksDao: ref.watch(tracksDaoProvider),
    libraryDao: ref.watch(libraryDaoProvider),
  );
});

final localAudioScannerProvider = Provider<LocalAudioScanner>((ref) {
  return LocalAudioScanner(tracksDao: ref.watch(tracksDaoProvider));
});

final delegatingCacheLookupProvider = Provider<DelegatingStreamCacheLookup>(
  (ref) => DelegatingStreamCacheLookup(),
);

final losslessAddonProvider = Provider<LosslessAddonProvider>((ref) {
  return LosslessAddonProvider();
});

final openSubsonicProvider = Provider<OpenSubsonicProvider>((ref) {
  return OpenSubsonicProvider(dio: ref.watch(sharedDioProvider));
});

final losslessHardwareGateProvider = Provider<LosslessHardwareGate>((ref) {
  return LosslessHardwareGate();
});

final Provider<MeloVaultCrypto> meloVaultCryptoProvider = Provider<MeloVaultCrypto>((ref) {
  return MeloVaultCrypto();
});

final Provider<Future<File?> Function(String)> delegatingVaultFileProvider =
    Provider<Future<File?> Function(String)>((ref) {
  return (trackId) => ref.read(cacheManagerProvider).findVaultFileForTrack(trackId);
});

final Provider<MeloVaultServer> meloVaultServerProvider = Provider<MeloVaultServer>((ref) {
  final crypto = ref.watch(meloVaultCryptoProvider);
  final resolver = ref.watch(delegatingVaultFileProvider);
  final server = MeloVaultServer(
    crypto: crypto,
    resolveVaultFile: resolver,
  );
  ref.onDispose(() {
    unawaited(server.stop());
  });
  return server;
});

final Provider<StreamResolver> streamResolverProvider = Provider<StreamResolver>((ref) {
  return StreamResolver(
    downloadsDao: ref.watch(downloadsDaoProvider),
    tracksDao: ref.watch(tracksDaoProvider),
    settingsDao: ref.watch(settingsDaoProvider),
    cacheLookup: ref.watch(delegatingCacheLookupProvider),
    losslessAddon: ref.watch(losslessAddonProvider),
    openSubsonic: ref.watch(openSubsonicProvider),
    hardwareGate: ref.watch(losslessHardwareGateProvider),
    providers: [
      ref.watch(innerTubeProvider),
      JioSaavnProvider(),
      SoundCloudProvider(settingsDao: ref.watch(settingsDaoProvider)),
      BandcampProvider(),
    ],
    vaultServer: ref.watch(meloVaultServerProvider),
  );
});

final Provider<CacheManager> cacheManagerProvider = Provider<CacheManager>((ref) {
  final resolver = ref.watch(streamResolverProvider);
  final manager = CacheManager(
    dio: ref.watch(sharedDioProvider),
    downloadsDao: ref.watch(downloadsDaoProvider),
    tracksDao: ref.watch(tracksDaoProvider),
    settingsDao: ref.watch(settingsDaoProvider),
    lrclibService: ref.watch(lrclibServiceProvider),
    vaultCrypto: ref.watch(meloVaultCryptoProvider),
    onAddonUnavailable: resolver.markAddonTemporarilyUnavailable,
    resolveForDownload: (
      track, {
      qualityOverride,
      forceRefresh = false,
      excludedSources = const <String>{},
      cancelToken,
    }) {
      return resolver.resolve(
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
      return resolver.resolve(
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
  ref.onDispose(() {
    manager.dispose();
  });
  ref.watch(delegatingCacheLookupProvider).delegate = manager;
  return manager;
});

final meloVaultBackupServiceProvider = Provider<MeloVaultBackupService>((ref) {
  return MeloVaultBackupService(
    crypto: ref.watch(meloVaultCryptoProvider),
    cacheManager: ref.watch(cacheManagerProvider),
    downloadsDao: ref.watch(downloadsDaoProvider),
    libraryDao: ref.watch(libraryDaoProvider),
    tracksDao: ref.watch(tracksDaoProvider),
  );
});

final audioTelemetryProvider = Provider<AudioTelemetry>((ref) {
  final telemetry = AudioTelemetry();
  ref.onDispose(() {
    telemetry.dispose();
  });
  return telemetry;
});

/// Overridden at app startup with the `AudioService.init(...)` singleton instance.
final audioHandlerProvider = Provider<MeloAudioHandler>((ref) {
  throw UnimplementedError(
    'audioHandlerProvider must be overridden during app initialization.',
  );
});

final playbackStateProvider = StreamProvider<PlaybackState>((ref) {
  return ref.watch(audioHandlerProvider).playbackState;
});

final currentTrackProvider = StreamProvider<Track?>((ref) {
  return ref.watch(audioHandlerProvider).currentTrackStream;
});

final queueProvider = StreamProvider<List<Track>>((ref) {
  return ref.watch(audioHandlerProvider).queueTracksStream;
});

final positionStreamProvider = StreamProvider<Duration>((ref) {
  return ref.watch(audioHandlerProvider).positionStream;
});

final durationStreamProvider = StreamProvider<Duration?>((ref) {
  return ref.watch(audioHandlerProvider).durationStream;
});

final telemetryStreamProvider = StreamProvider<AudioTelemetryFrame>((ref) {
  return ref.watch(audioTelemetryProvider).stream;
});

final sponsorSkipStreamProvider = StreamProvider<SponsorSkipDecision>((ref) {
  return ref.watch(audioHandlerProvider).sponsorSkipStream;
});

final playerNoticeStreamProvider = StreamProvider<String>((ref) {
  return ref.watch(audioHandlerProvider).noticeStream;
});

final downloadNoticeStreamProvider = StreamProvider<String>((ref) {
  return ref.watch(cacheManagerProvider).noticeStream;
});

final downloadsListProvider = StreamProvider<List<DownloadItem>>((ref) {
  return ref.watch(downloadsDaoProvider).watchAllDownloads();
});

final completedDownloadIdsProvider = Provider<Set<String>>((ref) {
  final summary = ref.watch(downloadsStorageSummaryProvider).valueOrNull;
  if (summary != null) {
    return summary.downloadedTrackIds;
  }
  final downloads =
      ref.watch(downloadsListProvider).valueOrNull ?? const <DownloadItem>[];
  return downloads
      .where((d) => d.status == DownloadStatus.completed)
      .map((d) => d.trackId)
      .toSet();
});

/// Single authoritative reconciled offline downloads snapshot shared across
/// `Settings -> Storage & Downloads` and `Library -> Downloads (N)` so counts
/// and MB totals match 100% everywhere.
final downloadsStorageSummaryProvider =
    FutureProvider<DownloadsStorageSummary>((ref) async {
      ref.watch(downloadsListProvider);
      final cache = ref.watch(cacheManagerProvider);
      return cache.getUnifiedDownloadsSummary();
    });

/// Granular per-track download state listener keyed by `trackId`.
/// Downloading Track #1 of a 120-song playlist rebuilds ONLY Track #1.
final trackDownloadStateProvider =
    StreamProvider.family<DownloadItem?, String>((ref, trackId) {
      final cache = ref.watch(cacheManagerProvider);
      final notifier = cache.progressNotifierFor(trackId);
      final controller = StreamController<DownloadItem?>();
      if (notifier.value != null) {
        controller.add(notifier.value);
      }
      void listener() {
        if (!controller.isClosed) {
          controller.add(notifier.value);
        }
      }

      notifier.addListener(listener);
      ref.onDispose(() {
        notifier.removeListener(listener);
        unawaited(controller.close());
      });
      return controller.stream;
    });

class LyricsOffsetController extends StateNotifier<Map<String, int>> {
  LyricsOffsetController(this._lyricsDao) : super(const <String, int>{});

  final LyricsDao _lyricsDao;

  int resolveOffset(LyricsDocument? doc) {
    if (doc == null) return 0;
    return state[doc.trackId] ?? doc.offsetMs;
  }

  Future<void> setOffset(String trackId, int offsetMs) async {
    final clamped = offsetMs.clamp(-10000, 10000);
    state = <String, int>{...state, trackId: clamped};
    await _lyricsDao.updateLyricsOffsetMs(trackId, clamped);
  }

  Future<void> nudge(LyricsDocument doc, int deltaMs) async {
    final current = resolveOffset(doc);
    await setOffset(doc.trackId, current + deltaMs);
  }

  Future<void> reset(LyricsDocument doc) async {
    await setOffset(doc.trackId, 0);
  }
}

final lyricsOffsetControllerProvider =
    StateNotifierProvider<LyricsOffsetController, Map<String, int>>((ref) {
      return LyricsOffsetController(ref.watch(lyricsDaoProvider));
    });

final currentLyricsProvider = FutureProvider<LyricsDocument?>((ref) async {
  final track = ref.watch(currentTrackProvider).valueOrNull;
  if (track == null) return null;
  final cancelToken = CancelToken();
  ref.onDispose(() => cancelToken.cancel('Track changed'));
  return ref.watch(lrclibServiceProvider).getLyrics(
    track,
    cancelToken: cancelToken,
  );
});

final recommendationServiceProvider = Provider<RecommendationService>((ref) {
  final engine = ref.watch(recommendationEngineProvider);
  final service = RecommendationService(
    libraryDao: ref.watch(libraryDaoProvider),
    streamResolver: ref.watch(streamResolverProvider),
    engine: engine,
    artworkUpgradeService: ref.watch(artworkUpgradeServiceProvider),
    portraitResolver: ref.watch(artistPortraitResolverProvider),
    dio: ref.watch(sharedDioProvider),
  );
  final sub = engine.onTasteUpdated.listen((_) {
    service.invalidateCache();
  });
  ref.onDispose(() {
    unawaited(sub.cancel());
  });
  return service;
});

final tasteUpdatedStreamProvider = StreamProvider<void>((ref) {
  return ref.watch(recommendationEngineProvider).onTasteUpdated;
});

final hiddenFeedbackProvider = StreamProvider<HiddenFeedbackSnapshot>((ref) {
  return ref.watch(libraryDaoProvider).watchHiddenFeedback();
});

final recentHistoryStreamProvider = StreamProvider<List<Track>>((ref) {
  return ref.watch(libraryDaoProvider).watchRecentHistory(limit: 40);
});

final homeRefreshNonceProvider = StateProvider<int>((ref) => 0);

final freshFindsSelectedLanguageProvider = StateProvider<String?>((ref) => null);

final freshFindsSelectedGenreProvider = StateProvider<FreshFindsGenre>(
  (ref) => FreshFindsGenre.mix,
);

final freshFindsRefreshNonceProvider = StateProvider<int>((ref) => 0);

final libraryMembershipStreamProvider = StreamProvider<void>((ref) {
  return ref.watch(libraryDaoProvider).onLibraryMembershipChanged;
});

final freshFindsServiceProvider = Provider<FreshFindsService>((ref) {
  final engine = ref.watch(recommendationEngineProvider);
  final service = FreshFindsService(
    libraryDao: ref.watch(libraryDaoProvider),
    downloadsDao: ref.watch(downloadsDaoProvider),
    engine: engine,
    innerTube: ref.watch(innerTubeProvider),
    jioSaavn: ref.watch(streamResolverProvider).jioSaavn,
  );
  final sub = engine.onTasteUpdated.listen((_) {
    service.invalidateMemoryCache();
  });
  ref.onDispose(() {
    unawaited(sub.cancel());
  });
  return service;
});

final freshFindsProvider = FutureProvider<FreshFindsStateResult>((ref) async {
  ref.watch(tasteUpdatedStreamProvider);
  ref.watch(libraryMembershipStreamProvider);
  ref.watch(homeRefreshNonceProvider);
  final selectedLang = ref.watch(freshFindsSelectedLanguageProvider);
  final selectedGenre = ref.watch(freshFindsSelectedGenreProvider);
  final refreshNonce = ref.watch(freshFindsRefreshNonceProvider);
  final service = ref.watch(freshFindsServiceProvider);
  final activeCollabs =
      ref.watch(collabPlaylistsProvider).valueOrNull ??
      const <CollabPlaylistDetails>[];
  final cancelToken = CancelToken();
  ref.onDispose(() => cancelToken.cancel('Fresh Finds invalidated'));
  return service.loadFreshFinds(
    requestedLanguage: selectedLang,
    requestedGenre: selectedGenre,
    refreshNonce: refreshNonce,
    activeCollabs: activeCollabs,
    cancelToken: cancelToken,
  );
});

final homeMoodFilterProvider = StateProvider<HomeMoodFilter>(
  (ref) => HomeMoodFilter.all,
);

final homeFeedProvider = FutureProvider<HomeFeedData>((ref) async {
  // Re-evaluate only on explicit negative feedback, explicit taste profile
  // save/cloud pull, mood chip filter change, or manual pull/refresh so playing,
  // skipping, or completing a song never flashes/reloads Home mid-session.
  ref.watch(hiddenFeedbackProvider);
  ref.watch(userTasteProfileProvider);
  final selectedMood = ref.watch(homeMoodFilterProvider);
  final nonce = ref.watch(homeRefreshNonceProvider);
  final service = ref.watch(recommendationServiceProvider);
  final cancelToken = CancelToken();
  ref.onDispose(() => cancelToken.cancel('Home feed refreshed'));
  return service.buildHomeFeed(
    forceRefresh: nonce > 0,
    mood: selectedMood,
    cancelToken: cancelToken,
  );
});

final spotifyImportServiceProvider = Provider<SpotifyImportService>((ref) {
  return SpotifyImportService(
    dio: ref.watch(sharedDioProvider),
    tracksDao: ref.watch(tracksDaoProvider),
    libraryDao: ref.watch(libraryDaoProvider),
    streamResolver: ref.watch(streamResolverProvider),
  );
});

final playlistImportServiceProvider = Provider<PlaylistImportService>((ref) {
  return PlaylistImportService(
    dio: ref.watch(sharedDioProvider),
    tracksDao: ref.watch(tracksDaoProvider),
    libraryDao: ref.watch(libraryDaoProvider),
    streamResolver: ref.watch(streamResolverProvider),
    spotifyImporter: ref.watch(spotifyImportServiceProvider),
  );
});

final artistAlbumServiceProvider = Provider<ArtistAlbumService>((ref) {
  return ArtistAlbumService(
    dio: ref.watch(sharedDioProvider),
    streamResolver: ref.watch(streamResolverProvider),
  );
});

final playlistsStreamProvider = StreamProvider<List<PlaylistRow>>((ref) {
  return ref.watch(libraryDaoProvider).watchPlaylists();
});

final favoritesStreamProvider = StreamProvider<List<Track>>((ref) {
  return ref.watch(libraryDaoProvider).watchFavorites();
});

final favoriteTrackIdsProvider = Provider<Set<String>>((ref) {
  final tracks = ref.watch(favoritesStreamProvider).valueOrNull ?? const <Track>[];
  return tracks.map((t) => t.id).toSet();
});

final favoriteArtistsStreamProvider = StreamProvider<List<LikedArtistEntry>>((
  ref,
) {
  return ref.watch(libraryDaoProvider).watchFavoriteArtists();
});

final favoriteArtistKeysProvider = Provider<Set<String>>((ref) {
  final artists =
      ref.watch(favoriteArtistsStreamProvider).valueOrNull ??
      const <LikedArtistEntry>[];
  return artists.map((a) => a.canonicalKey).toSet();
});

final mostPlayedTracksProvider = StreamProvider<List<Track>>((ref) {
  return ref.watch(libraryDaoProvider).watchMostPlayedTracks(limit: 25);
});

final localTracksStreamProvider = StreamProvider<List<Track>>((ref) {
  return ref.watch(tracksDaoProvider).watchLocalTracks();
});

final downloadedOnlyManualProvider = StateProvider<bool?>((ref) => null);

/// Legacy provider retained only for backward compatibility with older tests;
/// [downloadedOnlyModeProvider] no longer reads raw interface presence.
final deviceOfflineProvider = StreamProvider<bool>((ref) => Stream.value(false));

final offlineModeProvider =
    StateNotifierProvider<OfflineModeController, OfflineModeState>((ref) {
      final settings = ref.watch(settingsDaoProvider);
      return OfflineModeController(settingsDao: settings);
    });

/// Single source of truth for Offline Mode across playback, shuffle, queue
/// building, stream resolution, and UI filtering (depends strictly on
/// validated reachability via [offlineModeProvider], never raw interface state).
final downloadedOnlyModeProvider = Provider<bool>((ref) {
  final manualOverride = ref.watch(downloadedOnlyManualProvider);
  final offlineState = ref.watch(offlineModeProvider);
  final effective =
      (manualOverride ?? offlineState.manualOfflineMode) ||
      offlineState.autoOfflineMode;
  OfflineGuard.setActive(effective);
  return effective;
});

class SolsticeOnlineDataPolicyController
    extends StateNotifier<SolsticeOnlineDataPolicy> {
  SolsticeOnlineDataPolicyController(
    this._settingsDao, {
    void Function(SolsticeOnlineDataPolicy)? onChanged,
  // ignore: prefer_initializing_formals
  }) : _onChanged = onChanged,
       super(SolsticeOnlineDataPolicy.always) {
    unawaited(_load());
  }

  final SettingsDao _settingsDao;
  final void Function(SolsticeOnlineDataPolicy)? _onChanged;
  bool _userChanged = false;

  Future<void> _load() async {
    try {
      final raw = await _settingsDao.getSetting(
        AppConstants.settingSolsticeOnlineDataPolicy,
      );
      if (!mounted || _userChanged) return;
      final loaded = SolsticeOnlineDataPolicy.fromStorage(raw);
      state = loaded;
      _onChanged?.call(loaded);
    } catch (_) {}
  }

  Future<void> setPolicy(SolsticeOnlineDataPolicy policy) async {
    _userChanged = true;
    state = policy;
    _onChanged?.call(policy);
    try {
      await _settingsDao.setSetting(
        AppConstants.settingSolsticeOnlineDataPolicy,
        policy.storageKey,
      );
    } catch (_) {}
  }
}

final solsticeOnlineDataPolicyProvider = StateNotifierProvider<
    SolsticeOnlineDataPolicyController, SolsticeOnlineDataPolicy>((ref) {
  final handler = _tryWatchAudioHandler(ref);
  final settings = ref.watch(settingsDaoProvider);
  return SolsticeOnlineDataPolicyController(
    settings,
    onChanged: (policy) => handler?.setSolsticeOnlineDataPolicy(policy),
  );
});

final recentlyAddedTracksProvider = FutureProvider<List<Track>>((ref) async {
  final favorites = ref.watch(favoritesStreamProvider).valueOrNull ?? const <Track>[];
  final downloads = ref.watch(downloadsListProvider).valueOrNull ?? const <DownloadItem>[];
  final tracksDao = ref.watch(tracksDaoProvider);

  final out = <Track>[];
  final seenIds = <String>{};

  for (final dl in downloads) {
    if (dl.status != DownloadStatus.completed) continue;
    if (!seenIds.add(dl.trackId)) continue;
    final t = await tracksDao.getTrackById(dl.trackId);
    if (t != null) {
      out.add(t);
    }
    if (out.length >= 30) return out;
  }

  for (final fav in favorites) {
    if (seenIds.add(fav.id)) {
      out.add(fav);
    }
    if (out.length >= 30) break;
  }
  return out;
});

enum NowPlayingArtworkMode { cover, gramophone }

class NowPlayingArtworkModeNotifier
    extends StateNotifier<NowPlayingArtworkMode> {
  NowPlayingArtworkModeNotifier(this._settingsDao)
      : super(NowPlayingArtworkMode.cover) {
    unawaited(_loadSaved());
  }

  final SettingsDao _settingsDao;
  bool _userChanged = false;

  Future<void> _loadSaved() async {
    try {
      final raw = await _settingsDao.getSetting(
        AppConstants.settingNowPlayingArtworkMode,
      );
      if (!_userChanged && mounted && raw == 'gramophone') {
        state = NowPlayingArtworkMode.gramophone;
      }
    } catch (_) {}
  }

  Future<void> setMode(NowPlayingArtworkMode mode) async {
    _userChanged = true;
    state = mode;
    try {
      await _settingsDao.setSetting(
        AppConstants.settingNowPlayingArtworkMode,
        mode.name,
      );
    } catch (_) {}
  }

  Future<void> toggle() {
    final next = state == NowPlayingArtworkMode.cover
        ? NowPlayingArtworkMode.gramophone
        : NowPlayingArtworkMode.cover;
    return setMode(next);
  }
}

final nowPlayingArtworkModeProvider = StateNotifierProvider<
  NowPlayingArtworkModeNotifier,
  NowPlayingArtworkMode
>((ref) {
  return NowPlayingArtworkModeNotifier(ref.watch(settingsDaoProvider));
});

final currentIndexProvider = StreamProvider<int>((ref) {
  return ref.watch(audioHandlerProvider).currentIndexStream;
});

final autoplayFlagsProvider = StreamProvider<List<bool>>((ref) {
  return ref.watch(audioHandlerProvider).autoplayFlagsStream;
});

final repeatModeProvider = StreamProvider<MeloRepeatMode>((ref) {
  return ref.watch(audioHandlerProvider).repeatModeStream;
});

final shuffleEnabledProvider = StreamProvider<bool>((ref) {
  return ref.watch(audioHandlerProvider).shuffleStream;
});

final autoplayEnabledProvider = StreamProvider<bool>((ref) {
  return ref.watch(audioHandlerProvider).autoplayEnabledStream;
});

final radioSessionProvider = StreamProvider<RadioSessionState?>((ref) {
  return ref.watch(audioHandlerProvider).radioSessionStream;
});

final radioLoadingProvider = StreamProvider<bool>((ref) {
  final handler = ref.watch(audioHandlerProvider);
  try {
    return handler.radioLoadingStream;
  } catch (_) {
    return Stream<bool>.value(false);
  }
});

final recommendationEngineProvider = Provider<RecommendationEngine>((ref) {
  final engine = RecommendationEngine(
    db: ref.watch(appDatabaseProvider),
    libraryDao: ref.watch(libraryDaoProvider),
  );
  unawaited(engine.bootstrapFromExistingLibrary());
  return engine;
});

final radioServiceProvider = Provider<RadioService>((ref) {
  final resolver = ref.watch(streamResolverProvider);
  return RadioService(
    innerTube: resolver.innerTube,
    jioSaavn: resolver.jioSaavn,
    dio: ref.watch(sharedDioProvider),
    libraryDao: ref.watch(libraryDaoProvider),
    engine: ref.watch(recommendationEngineProvider),
  );
});

final userTasteProfileProvider = FutureProvider<UserTasteProfile>((ref) {
  return ref.watch(recommendationEngineProvider).getTasteProfile();
});

final currentResolvedStreamProvider = StreamProvider<ResolvedStream?>((ref) {
  return ref.watch(audioHandlerProvider).currentResolvedStreamStream;
});

final sleepTimerProvider =
    StateNotifierProvider<SleepTimerController, SleepTimerState>((ref) {
      final handler = ref.watch(audioHandlerProvider);
      final settings = ref.watch(settingsDaoProvider);
      final radioService = ref.watch(radioServiceProvider);
      final recEngine = ref.watch(recommendationEngineProvider);
      final controller = SleepTimerController(
        onPausePlayback: () => handler.pause(),
        onSetVolume: (v) => handler.setVolume(v),
        onReadVolume: () => handler.volume,
        externalStateStream: handler.sleepTimerStream,
        onStartDuration: (mins) => handler.startSleepTimerMinutes(mins),
        onStartEndOfTrack: (secs) =>
            handler.startSleepEndOfTrack(remainingTrackSeconds: secs),
        onAddMinutes: (mins) => handler.addSleepTimerMinutes(mins),
        onCancel: () => handler.cancelSleepTimer(),
      );
      unawaited(
        settings
            .getBoolSetting(
              AppConstants.settingAutoplayRadioEnabled,
              defaultValue: true,
            )
            .then((enabled) => handler.setAutoplayEnabled(enabled)),
      );
      handler.configureRecommendationHooks(
        radioService: radioService,
        recommendationEngine: recEngine,
        onAutoplayChanged: (enabled) => settings.setBoolSetting(
          AppConstants.settingAutoplayRadioEnabled,
          enabled,
        ),
      );
      handler.configureSleepAndAutoplayHooks(
        autoplayFetcher: (seedTrack, excludeIds) async {
          final mix = await radioService.startRadioMix(
            seedTrack,
            extraExcludedKeys: excludeIds,
          );
          final hidden = await ref
              .read(libraryDaoProvider)
              .getHiddenFeedbackSnapshot();
          final filtered = mix.tracks
              .where((t) => !hidden.isTrackHidden(t))
              .toList(growable: false);
          return rankAutoplayCandidatesWithSolsticeAffinity(
            candidates: filtered,
            currentTrack: seedTrack,
            cachedProfiles: handler.cachedSolsticeProfilesSnapshot(),
          );
        },
      );
      return controller;
    });

MeloAudioHandler? _tryWatchAudioHandler(Ref ref) {
  try {
    return ref.watch(audioHandlerProvider);
  } on UnimplementedError {
    return null;
  }
}

final transitionControllerProvider =
    StateNotifierProvider<TransitionController, TransitionPreferences>((ref) {
      final handler = _tryWatchAudioHandler(ref);
      final settings = ref.watch(settingsDaoProvider);
      return TransitionController(
        settings,
        onChanged: (prefs) async => await handler?.setTransitionPreferences(prefs),
      );
    });

final solsticeStatusProvider = StreamProvider<SolsticeTransitionStatus>((
  ref,
) async* {
  final handler = _tryWatchAudioHandler(ref);
  if (handler == null) {
    yield const SolsticeTransitionStatus.analyzing();
    return;
  }
  yield handler.currentSolsticeStatus;
  yield* handler.solsticeStatusStream;
});

final solsticeDiagnosticProvider = Provider<String Function()>((ref) {
  final handler = _tryWatchAudioHandler(ref);
  return () =>
      handler?.solsticeDiagnosticSummary ?? 'gen=0 | result=UNAVAILABLE';
});

final activeSolsticeMixTelemetryProvider =
    StreamProvider<SolsticeMixTelemetry?>((ref) async* {
  final handler = _tryWatchAudioHandler(ref);
  if (handler == null) {
    yield null;
    return;
  }
  yield handler.currentSolsticeMixTelemetry;
  yield* handler.solsticeMixTelemetryStream;
});

final audioEffectsControllerProvider =
    StateNotifierProvider<AudioEffectsController, AudioEffectsState>((ref) {
      final handler = _tryWatchAudioHandler(ref);
      final settings = ref.watch(settingsDaoProvider);
      return AudioEffectsController(
        settings,
        onChanged: (effects) async => await handler?.applyAudioEffects(effects),
      );
    });

final artistPortraitResolverProvider = Provider<ArtistPortraitResolver>((ref) {
  return ArtistPortraitResolver(
    db: ref.watch(appDatabaseProvider),
    dio: ref.watch(sharedDioProvider),
  );
});

final artistPortraitUrlProvider = FutureProvider.family<String?, String>((
  ref,
  artistName,
) async {
  final resolver = ref.watch(artistPortraitResolverProvider);
  final cached = resolver.getCached(artistName);
  if (cached != null) return cached;
  final token = CancelToken();
  ref.onDispose(() => token.cancel('Artist portrait disposed'));
  return resolver.resolvePortrait(artistName, cancelToken: token);
});

final artworkUpgradeServiceProvider = Provider<ArtworkUpgradeService>((ref) {
  final resolver = ref.watch(streamResolverProvider);
  return ArtworkUpgradeService(
    dio: ref.watch(sharedDioProvider),
    tracksDao: ref.watch(tracksDaoProvider),
    squareArtSearchFn: (track, cancelToken) async {
      final query = '${track.title} ${track.artist}'.trim();
      if (query.isEmpty) return null;
      final atvHits = await resolver.innerTube.searchStudioAudio(
        query,
        limit: 3,
        cancelToken: cancelToken,
      );
      for (final hit in atvHits) {
        if (ArtworkUpgradeService.isOfficialSquareArtwork(hit.artworkUrl)) {
          return hit.artworkUrl;
        }
      }
      final jsHits = await resolver.jioSaavn.search(
        query,
        limit: 3,
        cancelToken: cancelToken,
      );
      for (final hit in jsHits) {
        if (ArtworkUpgradeService.isOfficialSquareArtwork(hit.artworkUrl)) {
          return hit.artworkUrl;
        }
      }
      return null;
    },
  );
});

final upgradedTrackArtworkProvider = FutureProvider.family<String?, Track>((
  ref,
  track,
) async {
  final service = ref.watch(artworkUpgradeServiceProvider);
  final immediate = service.getCachedUpgradedUrl(track);
  if (immediate != null) return immediate;

  final token = CancelToken();
  ref.onDispose(() => token.cancel('Artwork provider disposed'));
  return service.upgradeArtworkForTrack(track, cancelToken: token);
});

final currentExtractedPaletteProvider = FutureProvider<ExtractedPalette>((
  ref,
) async {
  final track = ref.watch(currentTrackProvider.select((v) => v.valueOrNull));
  if (track == null) return ExtractedPalette.monochrome;
  final localPath = LocalArtworkIndex.lookup(
    track.id,
    title: track.title,
    artist: track.artist,
  );
  // Instant synchronous cache hit before waiting on any artwork upgrade HTTP call.
  final cached = PaletteExtractor.cachedPalette(
    trackId: track.id,
    artworkUrl: localPath ?? track.artworkUrl,
  );
  if (cached != null) return cached;
  final upgraded = localPath == null
      ? ref.watch(upgradedTrackArtworkProvider(track)).valueOrNull
      : null;
  final artworkUrl = upgraded ?? track.artworkUrl;
  return PaletteExtractor.extractForTrack(
    trackId: track.id,
    localPath: localPath,
    artworkUrl: artworkUrl,
    dio: ref.read(sharedDioProvider),
  );
});

final currentCoverAccentProvider = FutureProvider<Color>((ref) async {
  final palette = await ref.watch(currentExtractedPaletteProvider.future);
  return palette.accent;
});

final currentCoverPaletteProvider = FutureProvider<List<Color>>((ref) async {
  final palette = await ref.watch(currentExtractedPaletteProvider.future);
  return palette.c1ToC5;
});

final appFontControllerProvider =
    StateNotifierProvider<AppFontController, AppFontPreference>((ref) {
      return AppFontController(ref.watch(settingsDaoProvider));
    });

final lyricStyleControllerProvider =
    StateNotifierProvider<LyricStyleController, LyricPreferencesState>((ref) {
      return LyricStyleController(
        ref.watch(settingsDaoProvider),
        ref.watch(lyricsDaoProvider),
        ref.watch(tracksDaoProvider),
      );
    });

final nowPlayingBackdropModeProvider =
    StateNotifierProvider<NowPlayingBackdropNotifier, NowPlayingBackdropMode>((
      ref,
    ) {
      return NowPlayingBackdropNotifier(ref.watch(settingsDaoProvider));
    });

final cinemaBackdropModeProvider =
    StateNotifierProvider<CinemaBackdropNotifier, CinemaBackdropMode>((ref) {
      return CinemaBackdropNotifier(ref.watch(settingsDaoProvider));
    });

class AudioSourceController extends StateNotifier<AudioSourcePreference> {
  AudioSourceController(this._settingsDao)
      : super(AudioSourcePreference.auto) {
    unawaited(_loadSaved());
  }

  final SettingsDao _settingsDao;
  bool _userChanged = false;

  Future<void> _loadSaved() async {
    try {
      final pref = await _settingsDao.getPreferredAudioSource();
      if (!_userChanged && mounted) {
        state = pref;
      }
    } catch (_) {}
  }

  Future<void> setPreferredSource(AudioSourcePreference source) async {
    _userChanged = true;
    state = source;
    try {
      await _settingsDao.setPreferredAudioSource(source);
    } catch (_) {}
  }
}

final audioSourceControllerProvider =
    StateNotifierProvider<AudioSourceController, AudioSourcePreference>((ref) {
      return AudioSourceController(ref.watch(settingsDaoProvider));
    });

/// Overridden at app startup (`main.dart`) from Drift `hasCompletedOnboarding`.
final onboardingCompletedProvider = StateProvider<bool>((ref) => true);

/// Overridden at app startup (`main.dart`) from SharedPreferences `melo_policy_accepted_v1`.
final policyAcceptedProvider = StateProvider<bool>((ref) => true);

final appUpdateServiceProvider = Provider<AppUpdateService>((ref) {
  return AppUpdateService(dio: ref.watch(sharedDioProvider));
});

/// Headless background controller keeping Lock Screen liked state
/// synchronized without triggering UI rebuilds.
final lockScreenLikedSyncProvider = Provider<void>((ref) {
  final handler = _tryWatchAudioHandler(ref);
  if (handler == null) return;

  Track? latestTrack = handler.currentTrack;
  Set<String> favoriteIds = ref.read(favoriteTrackIdsProvider);

  void syncLiked() {
    final track = latestTrack;
    final liked = track != null && favoriteIds.contains(track.id);
    handler.setCurrentTrackLiked(liked);
  }

  syncLiked();

  final trackSub = handler.currentTrackStream.listen((t) {
    latestTrack = t;
    syncLiked();
  });

  ref.listen<Set<String>>(favoriteTrackIdsProvider, (_, next) {
    favoriteIds = next;
    syncLiked();
  });

  ref.onDispose(() {
    unawaited(trackSub.cancel());
  });
});

final wavelengthServiceProvider = Provider<WavelengthService>((ref) {
  final service = WavelengthService();
  ref.onDispose(service.dispose);
  return service;
});

final wavelengthControllerProvider =
    StateNotifierProvider<WavelengthController, WavelengthSessionState>((ref) {
      final service = ref.watch(wavelengthServiceProvider);
      final handler = _tryWatchAudioHandler(ref);
      final settings = ref.watch(settingsDaoProvider);
      RadioService? radio;
      try {
        radio = ref.watch(radioServiceProvider);
      } catch (_) {}
      return WavelengthController(
        service: service,
        audioHandler: handler,
        settingsDao: settings,
        autoplayFetcher: radio == null
            ? null
            : (seed) async {
                final mix = await radio!.startRadioMix(seed);
                return mix.tracks;
              },
      );
    });

final cloudSyncServiceProvider = Provider<CloudSyncService>((ref) {
  return CloudSyncService(
    database: ref.watch(appDatabaseProvider),
  );
});

final collabSyncRevisionProvider = StateProvider<int>((ref) => 0);

final cloudSyncControllerProvider =
    StateNotifierProvider<CloudSyncController, CloudSyncState>((ref) {
      final service = ref.watch(cloudSyncServiceProvider);
      return CloudSyncController(
        service: service,
        onRemoteApplied: (report) {
          if (report.favoritesUpdated) {
            ref.invalidate(favoritesStreamProvider);
          }
          if (report.playlistsUpdated) {
            ref.invalidate(playlistsStreamProvider);
            ref.read(collabSyncRevisionProvider.notifier).state++;
          }
          if (report.artistsUpdated) {
            ref.invalidate(favoriteArtistsStreamProvider);
          }
          if (report.tasteUpdated ||
              report.favoritesUpdated ||
              report.playlistsUpdated ||
              report.artistsUpdated) {
            ref.invalidate(userTasteProfileProvider);
            ref.invalidate(homeFeedProvider);
          }
          if (report.lyricsUpdated) {
            ref.invalidate(lyricStyleControllerProvider);
          }
          if (report.settingsUpdated) {
            ref.invalidate(appFontControllerProvider);
            ref.invalidate(lyricStyleControllerProvider);
            ref.invalidate(nowPlayingBackdropModeProvider);
            ref.invalidate(nowPlayingArtworkModeProvider);
            ref.invalidate(cinemaBackdropModeProvider);
          }
        },
      );
    });

/// Session-scoped Private Session toggle (always defaults false on launch).
final privateSessionProvider = StateProvider<bool>((ref) => false);

/// Formats and exposes the saved user display handle from local settings.
final usernameProvider = FutureProvider<String>((ref) async {
  final settings = ref.watch(settingsDaoProvider);
  final raw = await settings.getSetting(AppConstants.settingUsername);
  if (raw == null || raw.trim().isEmpty) return '';
  return formatUsername(raw);
});

void setPrivateSessionEnabled(WidgetRef ref, bool enabled) {
  PrivateSessionGuard.setActive(enabled);
  ref.read(privateSessionProvider.notifier).state = enabled;
  try {
    ref.read(audioHandlerProvider).setPrivateSession(enabled);
  } catch (_) {}
}

final discoveryDaoProvider = Provider<DiscoveryDao>((ref) {
  return DiscoveryDao(ref.watch(appDatabaseProvider));
});

final discoveryParadiseServiceProvider = Provider<DiscoveryParadiseService>((
  ref,
) {
  final resolver = ref.watch(streamResolverProvider);
  return DiscoveryParadiseService(
    discoveryDao: ref.watch(discoveryDaoProvider),
    innerTube: resolver.innerTube,
    jioSaavn: resolver.jioSaavn,
    dio: ref.watch(sharedDioProvider),
    solsticeProfilesProvider: () {
      try {
        return ref.read(audioHandlerProvider).cachedSolsticeProfilesSnapshot();
      } catch (_) {
        return const {};
      }
    },
  );
});

/// Currently selected branch index in [MeloShell] (`0: Home`, `1: Dig`, `2: Search`, `3: Library`).
final activeShellBranchIndexProvider = StateProvider<int>((ref) => 0);

/// Optional preloaded discovery candidates handed off to the `Dig` Reels tab
/// when tapping `Dig` / `Open in Dig` from Home or Search.
final digSeedCandidatesProvider =
    StateProvider<List<DiscoveryTrackCandidate>?>((ref) => null);

/// Shared reactive query powering both [UnheardDiscoverySection] on Home and
/// [UnheardTunerSheet] so tuning dials updates Home live outside immediately.
final unheardTunerQueryProvider = StateProvider<UnheardTunerQuery>(
  (ref) => const UnheardTunerQuery(
    language: DiscoveryLanguage.any,
    era: DiscoveryEra.any,
    limit: 20,
  ),
);

/// Incremented when the user taps Refresh on Home's Unheard Discovery section.
final unheardRefreshNonceProvider = StateProvider<int>((ref) => 0);

/// When `true`, Home's Unheard Discovery section shows the 7-day cached Weekly crate.
final unheardWeeklyModeProvider = StateProvider<bool>((ref) => false);

/// Live unheard results synced reactively to [unheardTunerQueryProvider] and
/// [unheardRefreshNonceProvider].
final unheardHomeResultsProvider =
    FutureProvider<List<DiscoveryTrackCandidate>>((ref) async {
      final query = ref.watch(unheardTunerQueryProvider);
      final nonce = ref.watch(unheardRefreshNonceProvider);
      final weeklyMode = ref.watch(unheardWeeklyModeProvider);
      final service = ref.watch(discoveryParadiseServiceProvider);
      final token = CancelToken();
      ref.onDispose(() {
        if (!token.isCancelled) token.cancel('Unheard provider disposed');
      });
      if (weeklyMode) {
        return service.getOrRefreshWeeklyFreshCrate(
          language: query.language,
          forceRefresh: nonce > 0,
          cancelToken: token,
        );
      }
      return service.runUnheardTuner(query, cancelToken: token);
    });
