import 'dart:async';
import 'dart:io';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';

import '../../core/audio/audio_source_preference.dart';
import '../../core/constants/app_constants.dart';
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
    List<AudioSourceProvider>? providers,
    Dio? probeDio,
    NetworkTypeCheck? isWifiConnection,
    this._vaultServer,
  }) : _losslessAddon = losslessAddon ?? LosslessAddonProvider(),
       _providers =
           providers ??
           [
             InnerTubeProvider(),
             JioSaavnProvider(),
             SoundCloudProvider(settingsDao: _settingsDao),
             BandcampProvider(),
           ],
       _probeDio =
           probeDio ??
           Dio(
             BaseOptions(
               connectTimeout: _probeTimeout,
               receiveTimeout: _probeTimeout,
               sendTimeout: _probeTimeout,
             ),
           ),
       _isWifiConnection = isWifiConnection ?? _defaultWifiCheck;

  static const Duration _probeTimeout = Duration(milliseconds: 2500);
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
  final List<AudioSourceProvider> _providers;
  final Dio _probeDio;
  final NetworkTypeCheck _isWifiConnection;
  final MeloVaultServer? _vaultServer;
  final Map<String, ({ResolvedStream stream, DateTime expiresAt})>
      _memoryResolvedCache =
      <String, ({ResolvedStream stream, DateTime expiresAt})>{};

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
    final expiry = InnerTubeProvider.parseExpiryFromStreamUrl(stream.uri) ??
        DateTime.now().add(const Duration(minutes: 25));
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

  /// Searches built-in providers concurrently, keeping YouTube Music (#1)
  /// results first and interleaving deduplicated secondary sources below.
  Future<List<Track>> searchAll(
    String query, {
    int limitPerProvider = 12,
    CancelToken? cancelToken,
  }) async {
    final clean = query.trim();
    if (clean.isEmpty) return const [];
    if (cancelToken?.isCancelled ?? false) return const [];

    final orderedProviders = _orderedCoreProviders;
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
          final dedupKey =
              '${normalizeMatchText(track.title)}::${normalizeMatchText(track.artist)}';
          if (seenCanonical.add(dedupKey)) {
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
        final dedupKey =
            '${normalizeMatchText(track.title)}::${normalizeMatchText(track.artist)}';
        if (seenCanonical.add(dedupKey)) {
          merged.add(track);
        }
      }
    }

    return merged;
  }

  /// Resolves [track] to a playable [ResolvedStream] following the waterfall.
  Future<ResolvedStream?> resolve(
    Track track, {
    bool forceRefresh = false,
    AudioQualityPreset? qualityOverride,
    AudioSourcePreference? sourceOverride,
    Set<String> excludedSources = const <String>{},
    CancelToken? cancelToken,
  }) async {
    if (cancelToken?.isCancelled ?? false) return null;

    bool isSourceExcluded(String sourceKey) {
      if (excludedSources.isEmpty) return false;
      if (sourceKey == 'addon' || sourceKey == 'lossless_addon') {
        return excludedSources.contains('lossless_addon') ||
            excludedSources.contains('addon');
      }
      return excludedSources.contains(sourceKey);
    }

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

    final addonEligible =
        (quality == AudioQualityPreset.lossless ||
            preferredSource == AudioSourcePreference.custom) &&
        !isSourceExcluded('lossless_addon') &&
        !_losslessAddon.isOnCooldown();
    final addonUrl = addonEligible ? await _settingsDao.getExternalAddonUrl() : '';
    if (cancelToken?.isCancelled ?? false) return null;
    final memoryCacheKey =
        '${track.id}::${quality.name}::${preferredSource.storageId}::$addonUrl';

    // 2. Tier 1 Smart Stream Cache (skipped when forceRefresh is true or source excluded)
    if (!forceRefresh) {
      final memCached = _getCachedMemoryStream(memoryCacheKey, isSourceExcluded);
      if (memCached != null) {
        final stream = memCached.copyWith(resolvedFromTier: 'memory_cache');
        _logResolved(track, stream, excludedSources);
        return stream;
      }
      final cached = await _cacheLookup.getCachedStream(track.id);
      if (cached != null && !isSourceExcluded(cached.source)) {
        final exists = !cached.isLocal || await File(cached.uri).exists();
        if (exists) {
          final stream = cached.copyWith(resolvedFromTier: 'tier1_cache');
          _logResolved(track, stream, excludedSources);
          return stream;
        }
      }
    }
    if (forceRefresh) {
      _memoryResolvedCache.remove(memoryCacheKey);
    }
    if (cancelToken?.isCancelled ?? false) return null;

    // 4. Optional External Lossless Addon — checked when streaming quality is
    // explicitly `lossless` OR when user chose `Custom Source`, guarded by the
    // 5-minute circuit breaker.
    if (addonEligible && addonUrl.isNotEmpty) {
      final addonStream = await _losslessAddon.resolveTrack(
        track,
        baseUrl: addonUrl,
        quality: quality,
        forceRefresh: forceRefresh,
        cancelToken: cancelToken,
      );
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
        '[StreamResolver] Skipping addon during 5-minute cooldown for trackId=${track.id}',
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
            final direct = await provider.resolveStream(
              directTrack,
              quality: quality,
              cancelToken: cancelToken,
            );
            if (direct != null) {
              final stream = direct.copyWith(resolvedFromTier: 'network');
              _storeMemoryStream(memoryCacheKey, stream);
              _logResolved(track, stream, excludedSources);
              return stream;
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

    final cleanQuery = buildCleanSearchQuery(track);
    final titleOnlyQuery = track.title
        .replaceAll(RegExp(r'\s*[\[(][^\])]*[\])]'), '')
        .trim();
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
        final stream = fallbackStream.copyWith(resolvedFromTier: 'network');
        _storeMemoryStream(memoryCacheKey, stream);
        _logResolved(track, stream, excludedSources);
        return stream;
      }
    }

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
      if (_losslessAddon.isOnCooldown()) return null;
      final hasCustom = await _settingsDao.hasConfiguredCustomSource();
      if (!hasCustom) return null;
      final addonUrl = await _settingsDao.getExternalAddonUrl();
      if (addonUrl.isEmpty) return null;
      final addonStream = await _losslessAddon.resolveTrack(
        track,
        baseUrl: addonUrl,
        quality: quality,
        forceRefresh: true,
        cancelToken: cancelToken,
      );
      return addonStream;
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
      final direct = await provider.resolveStream(
        track,
        quality: quality,
        cancelToken: cancelToken,
      );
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

      // 1. Optional External Lossless Addon (probed whenever URL is configured)
      probeFutures.add(() async {
        if (activeToken.isCancelled) return;
        final addonUrl = await _settingsDao.getExternalAddonUrl();
        if (addonUrl.isEmpty || activeToken.isCancelled) return;
        final resolved = await _losslessAddon.resolveTrack(
          track,
          baseUrl: addonUrl,
          quality: AudioQualityPreset.lossless,
          forceRefresh: true,
          cancelToken: activeToken,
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
          ? await provider.search(cleanQuery, limit: 8, cancelToken: cancelToken)
          : const <Track>[];
      if (candidates.isEmpty &&
          titleOnlyQuery.isNotEmpty &&
          titleOnlyQuery != cleanQuery &&
          !(cancelToken?.isCancelled ?? false)) {
        candidates = await provider.search(
          titleOnlyQuery,
          limit: 8,
          cancelToken: cancelToken,
        );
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

      final stream = await provider.resolveStream(
        match,
        quality: quality,
        cancelToken: cancelToken,
      );
      if (stream == null) {
        if (kDebugMode) {
          debugPrint(
            '[StreamResolver] resolveStream returned null provider=${provider.sourceKey} matchId=${match.sourceId}',
          );
        }
        return null;
      }
      return (match, stream);
    } catch (_) {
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
