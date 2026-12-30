import 'dart:async';
import 'dart:io';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';

import '../../core/audio/audio_output_capabilities.dart';
import '../../core/audio/audio_source_preference.dart';
import '../../core/constants/app_constants.dart';
import '../../core/system/offline_mode_controller.dart';
import '../../core/utils/track_normalization.dart';
import '../db/daos/downloads_dao.dart';
import '../db/daos/settings_dao.dart';
import '../db/daos/tracks_dao.dart';
import '../models/download_source_option.dart';
import '../models/track.dart';
import '../vault/melo_vault_crypto.dart';
import '../vault/melo_vault_server.dart';
import 'audio_provider.dart';
import 'bandcamp_provider.dart';
import 'innertube_provider.dart';
import 'jiosaavn_provider.dart';
import 'lossless_addon_provider.dart';
import 'opensubsonic_provider.dart';
import 'soundcloud_provider.dart';

typedef NetworkTypeCheck = Future<bool> Function();

/// Unified playback waterfall, multi-source search coordinator, and live
/// download-source reachability prober.
///
/// Lookup priority on `resolve()`:
/// 1. Tier 2 Permanent Offline Vault (Drift `Downloads` + file on disk)
/// 2. Tier 1 Smart Stream Cache (bypassed when `forceRefresh == true`)
/// 3. Local Scanned File (`track.source == 'local'` + file exists)
/// 4. Optional External Lossless Addon (ONLY when streaming quality is explicitly `lossless`)
/// 5. Built-in Pure Dart Core: YouTube Music (#1) -> JioSaavn (#2) -> SoundCloud (#3) -> Bandcamp (#4)
class StreamResolver {
  StreamResolver({
    required this._downloadsDao,
    required this._tracksDao,
    required this._settingsDao,
    this._cacheLookup = const NoOpStreamCacheLookup(),
    LosslessAddonProvider? losslessAddon,
    OpenSubsonicProvider? openSubsonic,
    LosslessHardwareGate? hardwareGate,
    List<AudioSourceProvider>? providers,
    Dio? probeDio,
    NetworkTypeCheck? isWifiConnection,
    bool Function()? isOfflineMode,
    this._hedgeDelay = const Duration(milliseconds: 1200),
    this._vaultServer,
  }) : _losslessAddon = losslessAddon ?? LosslessAddonProvider(),
       _openSubsonic = openSubsonic ?? OpenSubsonicProvider(),
       _hardwareGate = hardwareGate ?? LosslessHardwareGate(),
       _providers =
           providers ??
           [
             InnerTubeProvider(),
             JioSaavnProvider(),
             SoundCloudProvider(settingsDao: _settingsDao),
             BandcampProvider(),
           ],
       _probeDio = probeDio ?? _createProbeDio(),
       _isWifiConnection = isWifiConnection ?? _defaultWifiCheck,
       _isOfflineMode = isOfflineMode ?? (() => OfflineGuard.isActive);

  static const Duration _probeTimeout = Duration(milliseconds: 2000);
  static Dio _createProbeDio() => Dio(
    BaseOptions(
      connectTimeout: _probeTimeout,
      receiveTimeout: _probeTimeout,
      sendTimeout: _probeTimeout,
    ),
  );
  static const List<String> _corePriorityOrder = [
    'youtube',
    'jiosaavn',
    'soundcloud',
    'bandcamp',
  ];
  static final RegExp _contentRangeTotalRegex = RegExp(
    r'bytes\s+\d+-\d+/(\d+)',
    caseSensitive: false,
  );

  final DownloadsDao _downloadsDao;
  final TracksDao _tracksDao;
  final SettingsDao _settingsDao;
  final StreamCacheLookup _cacheLookup;
  final LosslessAddonProvider _losslessAddon;
  final OpenSubsonicProvider _openSubsonic;
  final LosslessHardwareGate _hardwareGate;
  final Duration _hedgeDelay;
  final List<AudioSourceProvider> _providers;
  Dio _probeDio;
  final NetworkTypeCheck _isWifiConnection;
  final bool Function() _isOfflineMode;
  final MeloVaultServer? _vaultServer;
  final Map<String, ({ResolvedStream stream, DateTime expiresAt})>
      _memoryResolvedCache =
      <String, ({ResolvedStream stream, DateTime expiresAt})>{};
  final Map<String, Future<ResolvedStream?>> _inFlightResolves =
      <String, Future<ResolvedStream?>>{};
  static const Duration _providerTimeout = Duration(milliseconds: 4000);
  @visibleForTesting
  Duration get providerResolutionTimeout => _providerTimeout;
  static const Duration _maxStreamUrlTtl = Duration(minutes: 15);
  int _consecutiveTransportFailures = 0;
  bool _lastFailureWasNetwork = false;

  /// True when the most recent resolve failed because of a network timeout or
  /// connectivity error rather than true upstream unavailability.
  bool get lastResolutionWasNetworkFailure => _lastFailureWasNetwork;

  static bool _isNetworkException(Object error) {
    if (error is TimeoutException || error is SocketException) return true;
    if (error is DioException) {
      switch (error.type) {
        case DioExceptionType.connectionTimeout:
        case DioExceptionType.sendTimeout:
        case DioExceptionType.receiveTimeout:
        case DioExceptionType.connectionError:
          return true;
        case DioExceptionType.unknown:
          final inner = error.error;
          if (inner is TimeoutException || inner is SocketException) return true;
          break;
        default:
          break;
      }
    }
    final text = error.toString().toLowerCase();
    return text.contains('timeout') ||
        text.contains('socketexception') ||
        text.contains('connectionerror') ||
        text.contains('failed host lookup');
  }

  static bool _providerReportedNetworkFailure(AudioSourceProvider provider) {
    if (provider is InnerTubeProvider) return provider.lastResolveFailureWasNetwork;
    return false;
  }

  /// Evicts all cached stream URLs (memory cache) for [trackId].
  void evictTrack(String trackId) {
    _memoryResolvedCache.removeWhere((k, _) => k.startsWith('$trackId::'));
  }

  /// Clears all provider cooldowns immediately (explicit Retry / track tap).
  void clearAllCooldowns({bool preserveAddonCooldown = false}) {
    if (!preserveAddonCooldown) {
      _losslessAddon.clearCooldown();
    }
    for (final provider in _providers) {
      _clearProviderCooldowns(provider);
    }
  }

  static void _resetProviderTransport(AudioSourceProvider provider) {
    if (provider is InnerTubeProvider) {
      provider.resetNetworkTransport();
    } else if (provider is JioSaavnProvider) {
      provider.resetNetworkTransport();
    } else if (provider is SoundCloudProvider) {
      provider.resetNetworkTransport();
    }
  }

  static void _clearProviderCooldowns(AudioSourceProvider provider) {
    if (provider is InnerTubeProvider) {
      provider.clearCooldowns();
    } else if (provider is JioSaavnProvider) {
      provider.clearCooldowns();
    } else if (provider is SoundCloudProvider) {
      provider.clearCooldowns();
    }
  }

  /// Software reset of all dead keep-alive sockets, cached URLs, and session
  /// state across the resolver and every stream provider.
  Future<void> resetNetworkTransport() async {
    _memoryResolvedCache.clear();
    _consecutiveTransportFailures = 0;
    _lastFailureWasNetwork = false;
    for (final provider in _providers) {
      _resetProviderTransport(provider);
    }
    _losslessAddon.resetNetworkTransport();
    _inFlightResolves.clear();
    try {
      _probeDio.close(force: true);
    } catch (_) {}
    _probeDio = _createProbeDio();
  }

  void _recordTransportFailure() {
    _consecutiveTransportFailures++;
    if (_consecutiveTransportFailures >= 2) {
      unawaited(resetNetworkTransport());
    }
  }

  void _recordTransportSuccess() {
    _consecutiveTransportFailures = 0;
  }

  /// Exposes the configured [InnerTubeProvider] for radio / browse calls.
  InnerTubeProvider get innerTube =>
      _providers.whereType<InnerTubeProvider>().firstOrNull ??
      InnerTubeProvider();

  /// Exposes the configured [JioSaavnProvider] for radio / recommendations.
  JioSaavnProvider get jioSaavn =>
      _providers.whereType<JioSaavnProvider>().firstOrNull ??
      JioSaavnProvider();

  /// Marks the external lossless addon temporarily unavailable for 5 minutes.
  void markAddonTemporarilyUnavailable({DateTime? now}) {
    _losslessAddon.markTemporarilyUnavailable(now: now);
    if (kDebugMode) {
      debugPrint(
        '[StreamResolver] Addon entered 5-minute cooldown after upstream error',
      );
    }
  }

  /// Clears any active addon cooldown (called when user saves/checks URL).
  void clearAddonCooldown() => _losslessAddon.clearCooldown();

  bool get isAddonOnCooldown => _losslessAddon.isOnCooldown();

  /// Silently warms the in-memory stream URL cache for upcoming tracks (such as
  /// the next song in a Wavelength queue) so track switches start immediately.
  Future<void> preResolve(Track track, {CancelToken? cancelToken}) async {
    try {
      await resolve(track, cancelToken: cancelToken);
    } catch (_) {}
  }

  ResolvedStream? _getCachedMemoryStream(
    String cacheKey,
    bool Function(String sourceKey) isSourceExcluded,
  ) {
    final entry = _memoryResolvedCache[cacheKey];
    if (entry == null) return null;
    if (DateTime.now().isAfter(entry.expiresAt) ||
        isSourceExcluded(entry.stream.source)) {
      _memoryResolvedCache.remove(cacheKey);
      return null;
    }
    return entry.stream;
  }

  void _storeMemoryStream(String cacheKey, ResolvedStream stream) {
    if (stream.isLocal || stream.uri.trim().isEmpty) return;
    if (_memoryResolvedCache.length >= 24) {
      _memoryResolvedCache.remove(_memoryResolvedCache.keys.first);
    }
    final now = DateTime.now();
    var expiry = now.add(_maxStreamUrlTtl);
    final parsedExpiry = InnerTubeProvider.parseExpiryFromStreamUrl(stream.uri);
    if (parsedExpiry != null && parsedExpiry.isBefore(expiry)) {
      expiry = parsedExpiry;
    }
    _memoryResolvedCache[cacheKey] = (stream: stream, expiresAt: expiry);
  }

  static Future<bool> _defaultWifiCheck() async {
    try {
      final results = await Connectivity().checkConnectivity();
      return results.contains(ConnectivityResult.wifi) ||
          results.contains(ConnectivityResult.ethernet);
    } catch (_) {
      return true;
    }
  }

  List<AudioSourceProvider> get _orderedCoreProviders {
    final byKey = <String, AudioSourceProvider>{
      for (final p in _providers) p.sourceKey: p,
    };
    final ordered = <AudioSourceProvider>[];
    for (final key in _corePriorityOrder) {
      final provider = byKey.remove(key);
      if (provider != null) ordered.add(provider);
    }
    ordered.addAll(byKey.values);
    return ordered;
  }

  List<AudioSourceProvider> _orderedProvidersFor(AudioSourcePreference pref) {
    final base = _orderedCoreProviders;
    if (pref == AudioSourcePreference.youtubeMusic ||
        pref == AudioSourcePreference.jiosaavn) {
      final preferredKey = pref.storageId;
      final prioritized = <AudioSourceProvider>[
        ...base.where((p) => p.sourceKey == preferredKey),
        ...base.where((p) => p.sourceKey != preferredKey),
      ];
      return prioritized;
    }
    return base;
  }

  /// Determines the active quality preset based on Wi-Fi vs Cellular settings.
  Future<AudioQualityPreset> getActiveQualityPreset() async {
    final isWifi = await _isWifiConnection();
    final key = isWifi
        ? AppConstants.settingWifiQuality
        : AppConstants.settingCellularQuality;
    final defaultPreset = isWifi
        ? AudioQualityPreset.high.storageKey
        : AudioQualityPreset.balanced.storageKey;
    final saved = await _settingsDao.getSetting(key);
    return AudioQualityPreset.fromString(saved ?? defaultPreset);
  }

  /// Searches built-in providers concurrently (plus configured OpenSubsonic),
  /// keeping YouTube Music (#1) results first and interleaving deduplicated secondary sources below.
  Future<List<Track>> searchAll(
    String query, {
    int limitPerProvider = 12,
    CancelToken? cancelToken,
  }) async {
    final clean = query.trim();
    if (clean.isEmpty) return const [];
    if (cancelToken?.isCancelled ?? false) return const [];

    if (_isOfflineMode()) {
      final lower = clean.toLowerCase();
      final allTracks = await _tracksDao.getAllTracks();
      final completed = await _downloadsDao.watchCompletedDownloads().first;
      final completedIds = completed.map((d) => d.trackId).toSet();
      return allTracks
          .where((t) {
            final isPlayableOffline =
                t.source == 'local' || completedIds.contains(t.id);
            if (!isPlayableOffline) return false;
            return t.title.toLowerCase().contains(lower) ||
                t.artist.toLowerCase().contains(lower) ||
                (t.album?.toLowerCase().contains(lower) ?? false);
          })
          .take(limitPerProvider)
          .toList(growable: false);
    }

    final subConfig = await _openSubsonic.loadConfig();
    final orderedProviders = <AudioSourceProvider>[
      ..._orderedCoreProviders,
      if (subConfig.isConfigured) _openSubsonic,
    ];
    final buckets = await Future.wait<List<Track>>([
      for (final provider in orderedProviders)
        provider
            .search(clean, limit: limitPerProvider, cancelToken: cancelToken)
            .catchError((_) => const <Track>[]),
    ]);

    if (cancelToken?.isCancelled ?? false) return const [];

    if (kDebugMode) {
      final counts = <String, int>{
        for (var i = 0; i < orderedProviders.length; i++)
          orderedProviders[i].sourceKey: buckets[i].length,
      };
      debugPrint(
        '[StreamResolver] searchAll query="$clean" counts=$counts',
      );
    }

    final merged = <Track>[];
    final seenCanonical = <String>{};

    // 1. Primary source first: YouTube Music results appear at the top.
    final secondaryBuckets = <List<Track>>[];
    for (var i = 0; i < orderedProviders.length; i++) {
      final key = orderedProviders[i].sourceKey;
      final list = buckets[i];
      if (key == 'youtube') {
        for (final track in list) {
          final dedupKey = canonicalTrackLookupKey(track.title, track.artist);
          if (seenCanonical.add(dedupKey.isEmpty ? track.id : dedupKey)) {
            merged.add(track);
          }
        }
      } else {
        secondaryBuckets.add(list);
      }
    }

    // 2. Interleave secondary sources (JioSaavn -> SoundCloud -> Bandcamp) below.
    final maxSecondaryLen = secondaryBuckets.fold<int>(
      0,
      (prev, list) => list.length > prev ? list.length : prev,
    );
    for (var i = 0; i < maxSecondaryLen; i++) {
      for (final list in secondaryBuckets) {
        if (i >= list.length) continue;
        final track = list[i];
        final dedupKey = canonicalTrackLookupKey(track.title, track.artist);
        if (seenCanonical.add(dedupKey.isEmpty ? track.id : dedupKey)) {
          merged.add(track);
        }
      }
    }

    return merged;
  }

  /// Resolves [track] to a playable [ResolvedStream] following the waterfall.
  /// Concurrent calls for the same trackId share one in-flight future.
  Future<ResolvedStream?> resolve(
    Track track, {
    bool forceRefresh = false,
    AudioQualityPreset? qualityOverride,
    AudioSourcePreference? sourceOverride,
    Set<String> excludedSources = const <String>{},
    bool forDownload = false,
    CancelToken? cancelToken,
  }) {
    final dedupeKey = track.id;
    final canDedupe =
        !forceRefresh &&
        excludedSources.isEmpty &&
        sourceOverride == null &&
        qualityOverride == null &&
        !forDownload;
    if (canDedupe) {
      final existing = _inFlightResolves[dedupeKey];
      if (existing != null) return existing;
    }
    final future = _resolveTrack(
      track,
      forceRefresh: forceRefresh,
      qualityOverride: qualityOverride,
      sourceOverride: sourceOverride,
      excludedSources: excludedSources,
      forDownload: forDownload,
      cancelToken: cancelToken,
    );
    if (!canDedupe) return future;
    _inFlightResolves[dedupeKey] = future;
    return future.whenComplete(() {
      if (identical(_inFlightResolves[dedupeKey], future)) {
        _inFlightResolves.remove(dedupeKey);
      }
    });
  }

  Future<ResolvedStream?> _resolveTrack(
    Track track, {
    bool forceRefresh = false,
    AudioQualityPreset? qualityOverride,
    AudioSourcePreference? sourceOverride,
    Set<String> excludedSources = const <String>{},
    bool forDownload = false,
    CancelToken? cancelToken,
  }) async {
    if (cancelToken?.isCancelled ?? false) return null;
    _lastFailureWasNetwork = false;

    bool isSourceExcluded(String sourceKey) {
      if (excludedSources.isEmpty) return false;
      if (sourceKey == 'addon' || sourceKey == 'lossless_addon') {
        return excludedSources.contains('lossless_addon') ||
            excludedSources.contains('addon');
      }
      return excludedSources.contains(sourceKey);
    }

    // 0. TRUE 0ms IN-MEMORY LOCAL-FIRST FAST PATH (BEFORE offline flag,
    // connectivity probe, PoTokenMinter, metadata refresh, or any HTTP call).
    final fastHit = LocalAudioIndex.lookupEntry(track);
    if (fastHit != null && fastHit.filePath.isNotEmpty) {
      final fastFile = File(fastHit.filePath);
      if (await fastFile.exists()) {
        final isEncryptedVault =
            fastHit.filePath.toLowerCase().endsWith('.melo') ||
            await MeloVaultCrypto.isMeloFile(fastFile);
        if (isEncryptedVault) {
          if (_vaultServer != null) {
            final vaultUri = await _vaultServer.ensureTrackStreamUri(
              fastHit.trackId,
            );
            final header = await MeloVaultCrypto.readHeader(fastFile);
            final stream = ResolvedStream(
              uri: vaultUri.toString(),
              isLocal: true,
              format: header?.format ?? 'm4a',
              bitrateKbps: 320,
              source: track.source,
              resolvedFromTier: 'tier2_download',
            );
            _logResolved(track, stream, excludedSources);
            return stream;
          } else if (_isOfflineMode()) {
            _lastFailureWasNetwork = false;
            return null;
          }
        } else {
          final ext = fastHit.filePath.split('.').last.toLowerCase();
          final stream = ResolvedStream(
            uri: fastHit.filePath,
            isLocal: true,
            format: ext.isEmpty ? 'm4a' : ext,
            bitrateKbps: 320,
            source: track.source,
            resolvedFromTier: 'tier2_download',
          );
          _logResolved(track, stream, excludedSources);
          return stream;
        }
      }
    }
    if (cancelToken?.isCancelled ?? false) return null;

    // 1. Tier 2 Permanent Offline Vault
    final completedDownload = await _downloadsDao.getCompletedDownload(track.id);
    if (completedDownload != null && completedDownload.filePath.isNotEmpty) {
      final dlFile = File(completedDownload.filePath);
      if (await dlFile.exists()) {
        final isEncryptedVault =
            completedDownload.filePath.toLowerCase().endsWith('.melo') ||
            await MeloVaultCrypto.isMeloFile(dlFile);
        if (isEncryptedVault) {
          if (_vaultServer != null) {
            final vaultUri = await _vaultServer.ensureTrackStreamUri(track.id);
            final header = await MeloVaultCrypto.readHeader(dlFile);
            final stream = ResolvedStream(
              uri: vaultUri.toString(),
              isLocal: true,
              format: header?.format ?? completedDownload.format,
              bitrateKbps: 320,
              source: track.source,
              resolvedFromTier: 'tier2_download',
            );
            _logResolved(track, stream, excludedSources);
            return stream;
          } else if (_isOfflineMode()) {
            _lastFailureWasNetwork = false;
            return null;
          }
        } else {
          final stream = ResolvedStream(
            uri: completedDownload.filePath,
            isLocal: true,
            format: completedDownload.format,
            bitrateKbps: 320,
            source: track.source,
            resolvedFromTier: 'tier2_download',
          );
          _logResolved(track, stream, excludedSources);
          return stream;
        }
      }
    }
    if (cancelToken?.isCancelled ?? false) return null;

    // 3. Local Scanned File
    if (track.source == 'local' &&
        track.localPath != null &&
        track.localPath!.isNotEmpty) {
      if (await File(track.localPath!).exists()) {
        final ext = track.localPath!.split('.').last.toLowerCase();
        final stream = ResolvedStream(
          uri: track.localPath!,
          isLocal: true,
          format: ext.isEmpty ? 'mp3' : ext,
          bitrateKbps: 320,
          source: 'local',
          resolvedFromTier: 'local',
        );
        _logResolved(track, stream, excludedSources);
        return stream;
      }
    }
    if (cancelToken?.isCancelled ?? false) return null;

    final quality = qualityOverride ?? await getActiveQualityPreset();
    if (cancelToken?.isCancelled ?? false) return null;
    final preferredSource =
        sourceOverride ?? await _settingsDao.getPreferredAudioSource();
    if (cancelToken?.isCancelled ?? false) return null;

    // Evaluate hardware capability before pulling heavy lossless FLAC/ALAC streams.
    final hwEval = (quality == AudioQualityPreset.lossless ||
            preferredSource == AudioSourcePreference.custom) &&
        !forDownload
        ? await _hardwareGate.evaluateLosslessRequest()
        : (
            allowed: true,
            capabilities: const AudioOutputCapabilities.capableDefault(),
            gateEnabled: false,
          );
    final losslessHardwareAllowed = forDownload || hwEval.allowed;

    final effectiveAddonQuality =
        quality == AudioQualityPreset.lossless && !losslessHardwareAllowed
            ? AudioQualityPreset.high
            : quality;

    final addonEligible =
        (quality == AudioQualityPreset.lossless ||
            preferredSource == AudioSourcePreference.custom) &&
        (losslessHardwareAllowed ||
            preferredSource == AudioSourcePreference.custom) &&
        !isSourceExcluded('lossless_addon') &&
        !_losslessAddon.isOnCooldown();

    final legacyExplicit = await _settingsDao.getExternalAddonUrl();
    final hasPersistedAddons = addonEligible
        ? await _losslessAddon.hasPersistedAddonList()
        : false;
    final addons = addonEligible
        ? await _losslessAddon.loadAddonsWithLegacyMigration(
            legacySavedUrl: legacyExplicit,
          )
        : const <LosslessAddonEntry>[];
    final subConfig = await _openSubsonic.loadConfig();
    if (cancelToken?.isCancelled ?? false) return null;
    final addonSignature = addons
        .where((a) => a.enabled && !a.requiresBitchordAuth)
        .map((a) => a.url)
        .join(',');
    final memoryCacheKey =
        '${track.id}::${effectiveAddonQuality.name}::${preferredSource.storageId}::$addonSignature::${subConfig.enabled}';

    // 2. Tier 1 Smart Stream Cache (checked before remote memory cache so newly
    // finished local files are preferred over earlier pre-resolved HTTP URLs,
    // and always consulted when offline even if forceRefresh was requested).
    if (!forceRefresh || _isOfflineMode()) {
      final cached = await _cacheLookup.getCachedStream(track.id);
      if (cached != null && !isSourceExcluded(cached.source)) {
        final exists = !cached.isLocal || await File(cached.uri).exists();
        if (exists) {
          final stream = cached.copyWith(resolvedFromTier: 'tier1_cache');
          _logResolved(track, stream, excludedSources);
          return stream;
        }
      }
      if (!_isOfflineMode()) {
        final memCached =
            _getCachedMemoryStream(memoryCacheKey, isSourceExcluded);
        if (memCached != null) {
          final stream = memCached.copyWith(resolvedFromTier: 'memory_cache');
          _logResolved(track, stream, excludedSources);
          return stream;
        }
      }
    }
    if (forceRefresh) {
      _memoryResolvedCache.remove(memoryCacheKey);
    }
    if (cancelToken?.isCancelled ?? false) return null;
    if (_isOfflineMode()) {
      return null;
    }

    // 4A. OpenSubsonic direct track (or configured custom OpenSubsonic server)
    if (subConfig.isConfigured &&
        !isSourceExcluded('opensubsonic') &&
        (track.source == 'opensubsonic' ||
            preferredSource == AudioSourcePreference.custom ||
            (quality == AudioQualityPreset.lossless &&
                losslessHardwareAllowed))) {
      final subStream = await _openSubsonic.resolveStream(
        track,
        quality: effectiveAddonQuality,
        cancelToken: cancelToken,
        forDownload: forDownload,
      );
      if (subStream != null) {
        _storeMemoryStream(memoryCacheKey, subStream);
        _logResolved(track, subStream, excludedSources);
        return subStream;
      }
    }
    if (cancelToken?.isCancelled ?? false) return null;

    // 4B. Optional Multi-URL External Lossless Addons
    if (addonEligible) {
      ResolvedStream? addonStream;
      if (addons.isNotEmpty) {
        addonStream = await _losslessAddon.resolveAcrossAddons(
          track,
          quality: effectiveAddonQuality,
          forceRefresh: forceRefresh,
          cancelToken: cancelToken,
        );
      } else if (!hasPersistedAddons && legacyExplicit.trim().isNotEmpty) {
        addonStream = await _losslessAddon.resolveTrack(
          track,
          baseUrl: legacyExplicit.trim(),
          quality: effectiveAddonQuality,
          forceRefresh: forceRefresh,
          cancelToken: cancelToken,
        );
      }
      if (addonStream != null) {
        _storeMemoryStream(memoryCacheKey, addonStream);
        _logResolved(track, addonStream, excludedSources);
        return addonStream;
      }
    } else if (kDebugMode &&
        (quality == AudioQualityPreset.lossless ||
            preferredSource == AudioSourcePreference.custom) &&
        _losslessAddon.isOnCooldown()) {
      debugPrint(
        '[StreamResolver] Skipping addon during cooldown for trackId=${track.id}',
      );
    }
    if (cancelToken?.isCancelled ?? false) return null;

    // 5. Built-in Pure Dart Core honoring Preferred Audio Source priority.
    // Extract canonical 11-char YouTube videoId when present so YouTube tracks
    // exhaust ALL InnerTube clients by exact videoId before any fallback.
    final rawSourceBare = track.sourceId.trim().contains(':')
        ? track.sourceId.trim().split(':').last.trim()
        : track.sourceId.trim();
    final isExactYoutubeTrack =
        track.source == 'youtube' ||
        (track.source != 'jiosaavn' &&
            track.source != 'soundcloud' &&
            track.source != 'bandcamp' &&
            RegExp(r'^[A-Za-z0-9_-]{11}$').hasMatch(rawSourceBare));

    final orderedProviders = _orderedProvidersFor(preferredSource);
    final preferExplicitBuiltIn =
        preferredSource == AudioSourcePreference.youtubeMusic ||
        preferredSource == AudioSourcePreference.jiosaavn;
    final skipDirectMismatch =
        preferExplicitBuiltIn &&
        track.source != preferredSource.storageId &&
        !(preferredSource == AudioSourcePreference.youtubeMusic &&
            isExactYoutubeTrack);

    final cleanQuery = buildCleanSearchQuery(track);
    final titleOnlyQuery = track.title
        .replaceAll(RegExp(r'\s*[\[(][^\])]*[\])]'), '')
        .trim();

    if (!skipDirectMismatch &&
        track.source != 'spotify_import' &&
        rawSourceBare.isNotEmpty) {
      final targetSourceKey = isExactYoutubeTrack ? 'youtube' : track.source;
      if (!isSourceExcluded(targetSourceKey)) {
        final directTrack = isExactYoutubeTrack &&
                (track.source != 'youtube' || track.sourceId != rawSourceBare)
            ? track.copyWith(source: 'youtube', sourceId: rawSourceBare)
            : track;
        for (final provider in orderedProviders) {
          if (provider.sourceKey == targetSourceKey) {
            final direct = await _hedgedResolveDirect(
              primaryProvider: provider,
              directTrack: directTrack,
              backupProviders: [
                for (final p in orderedProviders)
                  if (p.sourceKey != provider.sourceKey &&
                      !isSourceExcluded(p.sourceKey))
                    p,
              ],
              originalTrack: track,
              cleanQuery: cleanQuery,
              titleOnlyQuery: titleOnlyQuery,
              quality: quality,
              cancelToken: cancelToken,
            );
            if (direct != null) {
              _recordTransportSuccess();
              _lastFailureWasNetwork = false;
              final stream = direct.copyWith(resolvedFromTier: 'network');
              _storeMemoryStream(memoryCacheKey, stream);
              _logResolved(track, stream, excludedSources);
              return stream;
            }
            if (_providerReportedNetworkFailure(provider)) {
              _lastFailureWasNetwork = true;
            }
            if (kDebugMode) {
              debugPrint(
                '[StreamResolver] Direct provider=${provider.sourceKey} returned null for trackId=${track.id}',
              );
            }
            break;
          }
        }
      }
    }
    if (cancelToken?.isCancelled ?? false) return null;

    if (cleanQuery.isEmpty && titleOnlyQuery.isEmpty) return null;

    for (final provider in orderedProviders) {
      if (isSourceExcluded(provider.sourceKey)) continue;
      if (cancelToken?.isCancelled ?? false) return null;

      final matchAndStream = await _resolveViaProviderSearch(
        provider,
        track: track,
        cleanQuery: cleanQuery,
        titleOnlyQuery: titleOnlyQuery,
        quality: quality,
        cancelToken: cancelToken,
      );
      if (matchAndStream != null) {
        final match = matchAndStream.$1;
        final fallbackStream = matchAndStream.$2;
        if (track.source == 'spotify_import') {
          await _tracksDao.updateResolvedSource(
            trackId: track.id,
            source: match.source,
            sourceId: match.sourceId,
            artworkUrl: match.artworkUrl,
          );
        }
        _recordTransportSuccess();
        _lastFailureWasNetwork = false;
        final stream = fallbackStream.copyWith(resolvedFromTier: 'network');
        _storeMemoryStream(memoryCacheKey, stream);
        _logResolved(track, stream, excludedSources);
        return stream;
      }
      if (_providerReportedNetworkFailure(provider)) {
        _lastFailureWasNetwork = true;
      }
    }

    final failedDueToNetwork = _lastFailureWasNetwork;
    _recordTransportFailure();
    // A transport reset on the 2nd failure clears cached state; keep the
    // failure classification for the caller's accurate user notice.
    _lastFailureWasNetwork = failedDueToNetwork;
    if (kDebugMode) {
      debugPrint(
        '[StreamResolver] Unresolved trackId=${track.id} excluded=$excludedSources',
      );
    }
    return null;
  }

  /// Strictly resolves [track] from the requested [source] (for mid-song live
  /// source swaps via `AudioSourceSheet`).
  Future<ResolvedStream?> resolveForSource(
    Track track,
    AudioSourcePreference source, {
    AudioQualityPreset? qualityOverride,
    CancelToken? cancelToken,
  }) async {
    if (cancelToken?.isCancelled ?? false) return null;
    if (source == AudioSourcePreference.auto) {
      return resolve(
        track,
        forceRefresh: true,
        qualityOverride: qualityOverride,
        sourceOverride: AudioSourcePreference.auto,
        cancelToken: cancelToken,
      );
    }

    final quality = qualityOverride ?? await getActiveQualityPreset();
    if (cancelToken?.isCancelled ?? false) return null;

    if (source == AudioSourcePreference.custom) {
      final subConfig = await _openSubsonic.loadConfig();
      if (subConfig.isConfigured) {
        final subStream = await _openSubsonic.resolveStream(
          track,
          quality: quality,
          cancelToken: cancelToken,
        );
        if (subStream != null) return subStream;
      }
      if (_losslessAddon.isOnCooldown()) return null;
      final legacyExplicit = await _settingsDao.getExternalAddonUrl();
      final hasPersistedAddons = await _losslessAddon.hasPersistedAddonList();
      final addons = await _losslessAddon.loadAddonsWithLegacyMigration(
        legacySavedUrl: legacyExplicit,
      );
      if (addons.isNotEmpty) {
        final hit = await _losslessAddon.resolveAcrossAddons(
          track,
          quality: quality,
          forceRefresh: true,
          cancelToken: cancelToken,
        );
        if (hit != null) return hit;
      }
      if (!hasPersistedAddons && legacyExplicit.trim().isNotEmpty) {
        return _losslessAddon.resolveTrack(
          track,
          baseUrl: legacyExplicit.trim(),
          quality: quality,
          forceRefresh: true,
          cancelToken: cancelToken,
        );
      }
      return null;
    }

    AudioSourceProvider? provider;
    for (final p in _providers) {
      if (p.sourceKey == source.storageId) {
        provider = p;
        break;
      }
    }
    if (provider == null) return null;

    if (track.source == provider.sourceKey && track.sourceId.isNotEmpty) {
      ResolvedStream? direct;
      try {
        direct = await provider
            .resolveStream(
              track,
              quality: quality,
              cancelToken: cancelToken,
            )
            .timeout(_providerTimeout);
      } catch (_) {
        direct = null;
      }
      if (direct != null) {
        return direct.copyWith(resolvedFromTier: 'network');
      }
    }

    final cleanQuery = buildCleanSearchQuery(track);
    final titleOnlyQuery = track.title
        .replaceAll(RegExp(r'\s*[\[(][^\])]*[\])]'), '')
        .trim();
    if (cleanQuery.isEmpty && titleOnlyQuery.isEmpty) return null;

    final matchAndStream = await _resolveViaProviderSearch(
      provider,
      track: track,
      cleanQuery: cleanQuery,
      titleOnlyQuery: titleOnlyQuery,
      quality: quality,
      cancelToken: cancelToken,
    );
    return matchAndStream?.$2.copyWith(resolvedFromTier: 'network');
  }

  /// Concurrently probes all configured sources (Lossless Addon if non-empty,
  /// YouTube, JioSaavn, SoundCloud, Bandcamp) and yields ONLY streams verified
  /// reachable (HTTP 200/206) as they complete.
  Stream<DownloadSourceOption> probeDownloadSources(
    Track track, {
    CancelToken? cancelToken,
  }) {
    final controller = StreamController<DownloadSourceOption>.broadcast();
    final activeToken = cancelToken ?? CancelToken();

    Future<void> runAllProbes() async {
      final cleanQuery = buildCleanSearchQuery(track);
      final titleOnlyQuery = track.title
          .replaceAll(RegExp(r'\s*[\[(][^\])]*[\])]'), '')
          .trim();

      final probeFutures = <Future<void>>[];

      Future<void> emitVerified(DownloadSourceOption option) async {
        if (!controller.isClosed && !activeToken.isCancelled) {
          controller.add(option);
        }
      }

      // 1. Optional Multi-URL External Lossless Addons
      probeFutures.add(() async {
        if (activeToken.isCancelled) return;
        final legacyExplicit = await _settingsDao.getExternalAddonUrl();
        final hasPersistedAddons = await _losslessAddon.hasPersistedAddonList();
        final addons = await _losslessAddon.loadAddonsWithLegacyMigration(
          legacySavedUrl: legacyExplicit,
        );
        ResolvedStream? resolved;
        if (addons.isNotEmpty) {
          resolved = await _losslessAddon.resolveAcrossAddons(
            track,
            quality: AudioQualityPreset.lossless,
            forceRefresh: true,
            cancelToken: activeToken,
          );
        } else if (!hasPersistedAddons && legacyExplicit.trim().isNotEmpty) {
          resolved = await _losslessAddon.resolveTrack(
            track,
            baseUrl: legacyExplicit.trim(),
            quality: AudioQualityPreset.lossless,
            forceRefresh: true,
            cancelToken: activeToken,
          );
        }
        if (resolved == null || activeToken.isCancelled) return;
        final reach = await _verifyStreamReachable(
          resolved,
          cancelToken: activeToken,
        );
        if (reach == null || activeToken.isCancelled) return;
        final fmtUpper = resolved.format.toUpperCase();
        await emitVerified(
          DownloadSourceOption(
            sourceId: 'addon',
            displayName: 'Lossless',
            qualityLabel: resolved.format == 'flac'
                ? 'FLAC • Lossless'
                : '$fmtUpper • Lossless',
            sizeBytes: reach.sizeBytes,
            stream: resolved,
            sortPriority: 500,
          ),
        );
      }());

      // 1B. Optional OpenSubsonic Server (always raw original file for downloads)
      probeFutures.add(() async {
        if (activeToken.isCancelled) return;
        final subConfig = await _openSubsonic.loadConfig();
        if (!subConfig.isConfigured || activeToken.isCancelled) return;
        final resolved = await _openSubsonic.resolveStream(
          track,
          quality: AudioQualityPreset.lossless,
          cancelToken: activeToken,
          forDownload: true,
        );
        if (resolved == null || activeToken.isCancelled) return;
        final reach = await _verifyStreamReachable(
          resolved,
          cancelToken: activeToken,
        );
        if (reach == null || activeToken.isCancelled) return;
        final fmtUpper = resolved.format.toUpperCase();
        await emitVerified(
          DownloadSourceOption(
            sourceId: 'opensubsonic',
            displayName: 'OpenSubsonic',
            qualityLabel: '$fmtUpper • Raw Server File',
            sizeBytes: reach.sizeBytes,
            stream: resolved,
            sortPriority: 480,
          ),
        );
      }());

      // 2. All core providers concurrently (YouTube, JioSaavn, SoundCloud, Bandcamp, ...)
      for (final provider in _orderedCoreProviders) {
        probeFutures.add(() async {
          if (activeToken.isCancelled) return;
          ResolvedStream? resolved;
          if (provider.sourceKey == track.source && track.sourceId.isNotEmpty) {
            resolved = await provider.resolveStream(
              track,
              quality: AudioQualityPreset.high,
              cancelToken: activeToken,
            );
          }
          if (resolved == null &&
              !(activeToken.isCancelled) &&
              (cleanQuery.isNotEmpty || titleOnlyQuery.isNotEmpty)) {
            final viaSearch = await _resolveViaProviderSearch(
              provider,
              track: track,
              cleanQuery: cleanQuery,
              titleOnlyQuery: titleOnlyQuery,
              quality: AudioQualityPreset.high,
              cancelToken: activeToken,
            );
            resolved = viaSearch?.$2;
          }
          if (resolved == null || activeToken.isCancelled) return;

          final reach = await _verifyStreamReachable(
            resolved,
            cancelToken: activeToken,
          );
          if (reach == null || activeToken.isCancelled) return;

          await emitVerified(_buildCoreSourceOption(provider.sourceKey, resolved, reach.sizeBytes));
        }());
      }

      try {
        await Future.wait(probeFutures);
      } finally {
        if (!controller.isClosed) {
          await controller.close();
        }
      }
    }

    unawaited(runAllProbes());
    return controller.stream;
  }

  Future<(Track, ResolvedStream)?> _resolveViaProviderSearch(
    AudioSourceProvider provider, {
    required Track track,
    required String cleanQuery,
    required String titleOnlyQuery,
    required AudioQualityPreset quality,
    CancelToken? cancelToken,
  }) async {
    try {
      var candidates = cleanQuery.isNotEmpty
          ? await provider
                .search(cleanQuery, limit: 8, cancelToken: cancelToken)
                .timeout(_providerTimeout)
          : const <Track>[];
      if (candidates.isEmpty &&
          titleOnlyQuery.isNotEmpty &&
          titleOnlyQuery != cleanQuery &&
          !(cancelToken?.isCancelled ?? false)) {
        candidates = await provider
            .search(
              titleOnlyQuery,
              limit: 8,
              cancelToken: cancelToken,
            )
            .timeout(_providerTimeout);
      }

      if (candidates.isEmpty) {
        if (kDebugMode) {
          debugPrint(
            '[StreamResolver] Search provider=${provider.sourceKey} returned 0 candidates for trackId=${track.id}',
          );
        }
        return null;
      }

      final match = findBestTrackMatch(
        track,
        candidates,
        maxDurationDeltaMs: 10000,
      );
      if (match == null) {
        if (kDebugMode) {
          debugPrint(
            '[StreamResolver] Match rejected (${candidates.length} candidates) provider=${provider.sourceKey} for trackId=${track.id}',
          );
        }
        return null;
      }

      final stream = await provider
          .resolveStream(
            match,
            quality: quality,
            cancelToken: cancelToken,
          )
          .timeout(_providerTimeout);
      if (stream == null) {
        if (kDebugMode) {
          debugPrint(
            '[StreamResolver] resolveStream returned null provider=${provider.sourceKey} matchId=${match.sourceId}',
          );
        }
        return null;
      }
      return (match, stream);
    } catch (e) {
      if (_isNetworkException(e)) _lastFailureWasNetwork = true;
      if (_providerReportedNetworkFailure(provider)) {
        _lastFailureWasNetwork = true;
      }
      return null;
    }
  }

  Future<_ReachabilityResult?> _verifyStreamReachable(
    ResolvedStream stream, {
    CancelToken? cancelToken,
  }) async {
    if (stream.isLocal) {
      final f = File(stream.uri);
      if (!await f.exists()) return null;
      return _ReachabilityResult(sizeBytes: await f.length());
    }

    try {
      final probeHeaders = Map<String, String>.from(stream.headers)
        ..['Range'] = 'bytes=0-1023';
      final response = await _probeDio
          .get<ResponseBody>(
            stream.uri,
            cancelToken: cancelToken,
            options: Options(
              responseType: ResponseType.stream,
              headers: probeHeaders,
              followRedirects: true,
              sendTimeout: _probeTimeout,
              receiveTimeout: _probeTimeout,
              validateStatus: (status) => status != null && status < 500,
            ),
          )
          .timeout(_probeTimeout);

      try {
        final sub = response.data?.stream.listen((_) {});
        await sub?.cancel();
      } catch (_) {}

      final code = response.statusCode ?? 0;
      if (code == 206) {
        final contentRange = response.headers.value('content-range') ?? '';
        final match = _contentRangeTotalRegex.firstMatch(contentRange);
        final parsed = int.tryParse(match?.group(1) ?? '');
        return _ReachabilityResult(
          sizeBytes: parsed != null && parsed > 0 ? parsed : null,
        );
      }
      if (code == 200) {
        final len = int.tryParse(
          response.headers.value(Headers.contentLengthHeader) ?? '',
        );
        return _ReachabilityResult(
          sizeBytes: len != null && len > 0 ? len : null,
        );
      }

      if (code == 416) {
        // Retry with a plain byte GET (never HEAD-only) in case the stream < 1 KB or rejects Range.
        final fullResp = await _probeDio
            .get<ResponseBody>(
              stream.uri,
              cancelToken: cancelToken,
              options: Options(
                responseType: ResponseType.stream,
                headers: stream.headers,
                followRedirects: true,
                sendTimeout: _probeTimeout,
                receiveTimeout: _probeTimeout,
                validateStatus: (status) => status != null && status < 500,
              ),
            )
            .timeout(_probeTimeout);
        try {
          final sub = fullResp.data?.stream.listen((_) {});
          await sub?.cancel();
        } catch (_) {}
        final fullCode = fullResp.statusCode ?? 0;
        if (fullCode == 200 || fullCode == 206) {
          final len = int.tryParse(
            fullResp.headers.value(Headers.contentLengthHeader) ?? '',
          );
          return _ReachabilityResult(
            sizeBytes: len != null && len > 0 ? len : null,
          );
        }
      }

      return null;
    } catch (_) {
      return null;
    }
  }

  DownloadSourceOption _buildCoreSourceOption(
    String sourceKey,
    ResolvedStream stream,
    int? sizeBytes,
  ) {
    return switch (sourceKey) {
      'youtube' => DownloadSourceOption(
        sourceId: 'youtube',
        displayName: 'YouTube',
        qualityLabel: stream.format == 'opus' ? 'Opus • High' : 'M4A • High',
        sizeBytes: sizeBytes,
        stream: stream,
        sortPriority: 400,
      ),
      'jiosaavn' => DownloadSourceOption(
        sourceId: 'jiosaavn',
        displayName: 'JioSaavn',
        qualityLabel: 'M4A • ${stream.bitrateKbps} kbps',
        sizeBytes: sizeBytes,
        stream: stream,
        sortPriority: 300,
      ),
      'soundcloud' => DownloadSourceOption(
        sourceId: 'soundcloud',
        displayName: 'SoundCloud',
        qualityLabel: '${stream.format.toUpperCase()} • ${stream.bitrateKbps} kbps',
        sizeBytes: sizeBytes,
        stream: stream,
        sortPriority: 200,
      ),
      'bandcamp' => DownloadSourceOption(
        sourceId: 'bandcamp',
        displayName: 'Bandcamp',
        qualityLabel: 'MP3 • 128 kbps',
        sizeBytes: sizeBytes,
        stream: stream,
        sortPriority: 100,
      ),
      _ => DownloadSourceOption(
        sourceId: sourceKey,
        displayName: sourceKey,
        qualityLabel: '${stream.format.toUpperCase()} • ${stream.bitrateKbps} kbps',
        sizeBytes: sizeBytes,
        stream: stream,
        sortPriority: 50,
      ),
    };
  }

  /// Races [primaryProvider] with a `1500ms` slow-start hedged backup
  /// attempt across [backupProviders], cancelling whichever loses.
  Future<ResolvedStream?> _hedgedResolveDirect({
    required AudioSourceProvider primaryProvider,
    required Track directTrack,
    required List<AudioSourceProvider> backupProviders,
    required Track originalTrack,
    required String cleanQuery,
    required String titleOnlyQuery,
    required AudioQualityPreset quality,
    CancelToken? cancelToken,
  }) async {
    final primaryCancel = CancelToken();
    final backupCancel = CancelToken();
    cancelToken?.whenCancel.then((_) {
      if (!primaryCancel.isCancelled) primaryCancel.cancel('parent_cancelled');
      if (!backupCancel.isCancelled) backupCancel.cancel('parent_cancelled');
    });

    final winner = Completer<ResolvedStream?>();
    var primaryDone = false;
    var backupStarted = false;
    var backupDone = backupProviders.isEmpty ||
        (cleanQuery.isEmpty && titleOnlyQuery.isEmpty);

    void tryCompleteWithNullIfBothDone() {
      if (!winner.isCompleted && primaryDone && backupDone) {
        winner.complete(null);
      }
    }

    Future<void> runBackup() async {
      if (backupStarted || winner.isCompleted || backupDone) return;
      backupStarted = true;
      try {
        for (final backup in backupProviders) {
          if (backupCancel.isCancelled || winner.isCompleted) break;
          final hit = await _resolveViaProviderSearch(
            backup,
            track: originalTrack,
            cleanQuery: cleanQuery,
            titleOnlyQuery: titleOnlyQuery,
            quality: quality,
            cancelToken: backupCancel,
          );
          if (hit != null && !winner.isCompleted) {
            if (!primaryCancel.isCancelled) {
              primaryCancel.cancel('hedged_backup_won');
            }
            winner.complete(hit.$2);
            return;
          }
        }
      } catch (_) {
      } finally {
        backupDone = true;
        tryCompleteWithNullIfBothDone();
      }
    }

    final hedgeTimer = _hedgeDelay > Duration.zero && !backupDone
        ? Timer(_hedgeDelay, () {
            if (!winner.isCompleted && !(cancelToken?.isCancelled ?? false)) {
              unawaited(runBackup());
            }
          })
        : null;

    unawaited(() async {
      try {
        final res = await primaryProvider
            .resolveStream(
              directTrack,
              quality: quality,
              cancelToken: primaryCancel,
            )
            .timeout(_providerTimeout);
        if (res != null && !winner.isCompleted) {
          hedgeTimer?.cancel();
          if (!backupCancel.isCancelled) {
            backupCancel.cancel('primary_won');
          }
          winner.complete(res);
          return;
        }
      } catch (e) {
        if (!CancelToken.isCancel(
          e is DioException ? e : DioException(requestOptions: RequestOptions()),
        )) {
          if (_isNetworkException(e)) _lastFailureWasNetwork = true;
        }
      } finally {
        hedgeTimer?.cancel();
        primaryDone = true;
        if (!winner.isCompleted && !backupStarted && !backupDone) {
          unawaited(runBackup());
        } else {
          tryCompleteWithNullIfBothDone();
        }
      }
    }());

    return winner.future;
  }

  void _logResolved(
    Track track,
    ResolvedStream stream,
    Set<String> excludedSources,
  ) {
    if (!kDebugMode) return;
    debugPrint(
      '[StreamResolver] trackId=${track.id} source=${stream.source} tier=${stream.resolvedFromTier} format=${stream.format} isLocal=${stream.isLocal} excluded=$excludedSources',
    );
  }
}

class _ReachabilityResult {
  const _ReachabilityResult({this.sizeBytes});
  final int? sizeBytes;
}
