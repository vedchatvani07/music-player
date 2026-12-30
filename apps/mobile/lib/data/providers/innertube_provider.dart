import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';

import '../models/track.dart';
import 'audio_provider.dart';
import 'ipv4_network_memory.dart';
import 'po_token_service.dart';
import 'remote_client_config.dart';

typedef InnerTubeByteProbe = Future<bool> Function(
  String url,
  Map<String, String> headers,
  CancelToken? cancelToken,
);

/// Pure Dart YouTube InnerTube music search and audio-only stream resolver.
class InnerTubeProvider implements AudioSourceProvider {
  InnerTubeProvider({
    Dio? dio,
    Dio? probeDio,
    Dio? ipv4Dio,
    bool verifyStreamBytes = true,
    bool? fetchVisitorData,
    InnerTubeByteProbe? byteProbe,
    this.clientConfig,
    this.poTokenService,
    this.clientConfigLoader,
    Ipv4NetworkMemory? ipv4Memory,
  }) : _dio = dio ?? _createDio(),
       _customProbeDio = probeDio,
       _customIpv4Dio = ipv4Dio,
       _hasExplicitDio = dio != null,
       _byteVerificationEnabled = verifyStreamBytes,
       _fetchVisitorData = fetchVisitorData ?? (dio == null),
       _customByteProbe = byteProbe,
       _ipv4Memory = ipv4Memory ?? Ipv4NetworkMemory();

  static const String _searchUrl =
      'https://music.youtube.com/youtubei/v1/search';
  static const String _nextUrl =
      'https://music.youtube.com/youtubei/v1/next';
  static const String _browseUrl =
      'https://music.youtube.com/youtubei/v1/browse';
  static const String _playerUrl =
      'https://www.youtube.com/youtubei/v1/player?prettyPrint=false';
  static const String _visitorIdUrl =
      'https://www.youtube.com/youtubei/v1/visitor_id?prettyPrint=false';
  static const String _songsFilterParams =
      'Eg-KAQwIARAAGAAgACgAMABqChAEEAMQCRAFEAo=';
  static const Duration _visitorDataTtl = Duration(minutes: 30);
  static const Duration _perClientTimeout = Duration(milliseconds: 3500);
  @visibleForTesting
  static Duration get perClientTimeoutForTests => _perClientTimeout;
  static const Duration _clientCooldownDuration = Duration(minutes: 10);
  static const int _consecutiveFailuresForCooldown = 2;
  static const Set<String> _rotatingPlayabilityStatuses = {
    'UNPLAYABLE',
    'LOGIN_REQUIRED',
    'SABR_ONLY',
  };

  static Dio _createDio() => Dio(
    BaseOptions(
      connectTimeout: const Duration(milliseconds: 3500),
      receiveTimeout: const Duration(milliseconds: 3500),
    ),
  );
  static const Duration _byteProbeTimeout = Duration(milliseconds: 2000);
  static const int _authBoundaryOffset = 1048576; // 1 MiB
  static const int _authProbeBytes = 16384; // 16 KiB
  static const int _authBoundaryEnd = _authBoundaryOffset + _authProbeBytes - 1;
  static const int _minLengthForBoundaryProbe = 1064960;
  static const int _maxTrackDurationMs = 900 * 1000;
  static const List<String> _versionAllowKeywords = [
    'cover',
    'remix',
    'lofi',
    'lo-fi',
    'unplugged',
  ];

  Dio _dio;
  final Dio? _customProbeDio;
  final Dio? _customIpv4Dio;
  Dio? _forcedIpv4Dio;
  final bool _hasExplicitDio;
  final bool _byteVerificationEnabled;
  final bool _fetchVisitorData;
  final InnerTubeByteProbe? _customByteProbe;
  final Ipv4NetworkMemory _ipv4Memory;
  final RemoteClientConfig? clientConfig;
  final PoTokenService? poTokenService;
  final Future<RemoteClientConfig> Function()? clientConfigLoader;
  RemoteClientConfig? _resolvedClientConfig;

  String? _lastWorkingClientName;
  DateTime? _lastWorkingClientVerifiedAt;
  static const Duration _stickyProbeSkipWindow = Duration(minutes: 2);
  String? _cachedVisitorData;
  DateTime? _visitorDataFetchedAt;
  String? _lastRequestFailureKind;
  int? _lastProbeRefusedCode;
  bool _lastFailureWasNetwork = false;

  Dio _getForcedIpv4Dio() {
    if (_customIpv4Dio != null) return _customIpv4Dio;
    if (_hasExplicitDio) return _dio;
    return _forcedIpv4Dio ??= Ipv4NetworkMemory.createForcedIpv4Dio(
      connectTimeout: _perClientTimeout,
      receiveTimeout: _perClientTimeout,
    );
  }

  /// True when the most recent resolution failed because of a pure network or
  /// timeout error (not an upstream rejection such as HTTP 403/429).
  bool get lastResolveFailureWasNetwork => _lastFailureWasNetwork;
  final Map<String, DateTime> _clientCooldownUntil = <String, DateTime>{};
  final Map<String, int> _clientConsecutiveFailures = <String, int>{};

  /// Per-client health circuit breaker: after 2 consecutive 403/429/SABR/timeout
  /// failures, puts only that client on a 10-minute cooldown and clears stale
  /// session/token state so subsequent tracks skip it in 0 ms.
  void _markClientCooldown(String clientName) {
    final nextCount = (_clientConsecutiveFailures[clientName] ?? 0) + 1;
    _clientConsecutiveFailures[clientName] = nextCount;
    if (nextCount >= _consecutiveFailuresForCooldown) {
      _clientCooldownUntil[clientName] = DateTime.now().add(
        _clientCooldownDuration,
      );
      _clientConsecutiveFailures[clientName] = 0;
      if (_lastWorkingClientName == clientName) {
        _lastWorkingClientName = null;
    _lastWorkingClientVerifiedAt = null;
      }
      if (clientName == 'MWEB') {
        final po = poTokenService;
        if (po != null) {
          unawaited(po.clearCache());
        }
      }
    }
  }

  void _markClientSuccess(String clientName) {
    _clientConsecutiveFailures.remove(clientName);
    _clientCooldownUntil.remove(clientName);
    _lastWorkingClientName = clientName;
    _lastWorkingClientVerifiedAt = DateTime.now();
  }

  bool _isClientOnCooldown(String clientName) {
    final until = _clientCooldownUntil[clientName];
    if (until == null) return false;
    if (DateTime.now().isBefore(until)) return true;
    _clientCooldownUntil.remove(clientName);
    return false;
  }

  @visibleForTesting
  bool isClientOnCooldownForTest(String clientName) =>
      _isClientOnCooldown(clientName);

  /// Clears all per-client cooldowns immediately (explicit Retry / tap).
  void clearCooldowns() {
    _clientCooldownUntil.clear();
    _clientConsecutiveFailures.clear();
  }

  /// Closes all keep-alive sockets, evicts cached visitor/session state, and
  /// clears temporary client cooldowns so the next request opens fresh.
  void resetNetworkTransport() {
    if (!_hasExplicitDio) {
      try {
        _dio.close(force: true);
      } catch (_) {}
      _dio = _createDio();
    }
    try {
      _forcedIpv4Dio?.close(force: true);
    } catch (_) {}
    _forcedIpv4Dio = null;
    _cachedVisitorData = null;
    _visitorDataFetchedAt = null;
    _lastWorkingClientName = null;
    _lastWorkingClientVerifiedAt = null;
    _lastRequestFailureKind = null;
    _lastProbeRefusedCode = null;
    _lastFailureWasNetwork = false;
    _resolvedClientConfig = null;
    _clientCooldownUntil.clear();
    _clientConsecutiveFailures.clear();
    final po = poTokenService;
    if (po != null) {
      unawaited(po.clearCache());
    }
  }

  /// Name of the most recently verified InnerTube client (for sticky priority).
  String? get lastWorkingClientName => _lastWorkingClientName;

  @override
  String get sourceKey => 'youtube';

  @override
  Future<List<Track>> search(
    String query, {
    int limit = 20,
    CancelToken? cancelToken,
  }) async {
    final trimmed = query.trim();
    if (trimmed.isEmpty) return const [];

    final qLower = trimmed.toLowerCase();
    final allowsUgc = _versionAllowKeywords.any(qLower.contains);

    final filtered = await _executeSearchRequest(
      trimmed,
      limit: limit,
      params: _songsFilterParams,
      allowsUgc: allowsUgc,
      cancelToken: cancelToken,
    );
    if (filtered.isNotEmpty || (cancelToken?.isCancelled ?? false)) {
      return filtered;
    }

    // Fallback to unfiltered Music search if Songs-tab filter returned nothing.
    return _executeSearchRequest(
      trimmed,
      limit: limit,
      params: null,
      allowsUgc: true,
      cancelToken: cancelToken,
    );
  }

  /// Searches YouTube Music's `Songs` tab (`ATV` studio tracks only) and
  /// automatically falls back to an unfiltered non-UGC query if YouTube
  /// Music returns fewer than 3 tracks for a niche or regional query.
  Future<List<Track>> searchStudioAudio(
    String query, {
    int limit = 10,
    CancelToken? cancelToken,
  }) => searchStudioAudioRegional(
    query,
    limit: limit,
    cancelToken: cancelToken,
  );

  /// Region-scoped studio audio search allowing per-request `gl` / `hl`
  /// without mutating shared client state.
  Future<List<Track>> searchStudioAudioRegional(
    String query, {
    int limit = 10,
    CancelToken? cancelToken,
    String gl = 'US',
    String hl = 'en',
  }) async {
    final trimmed = query.trim();
    if (trimmed.isEmpty) return const [];
    final filtered = await _executeSearchRequest(
      trimmed,
      limit: limit,
      params: _songsFilterParams,
      allowsUgc: false,
      cancelToken: cancelToken,
      gl: gl,
      hl: hl,
    );
    if (filtered.length >= 3 || (cancelToken?.isCancelled ?? false)) {
      return filtered;
    }
    final unfiltered = await _executeSearchRequest(
      trimmed,
      limit: limit,
      params: null,
      allowsUgc: false,
      cancelToken: cancelToken,
      gl: gl,
      hl: hl,
    );
    if (filtered.isEmpty) return unfiltered;
    final merged = <Track>[...filtered];
    final seenIds = {
      for (final t in filtered) t.sourceId.isNotEmpty ? t.sourceId : t.id,
    };
    for (final track in unfiltered) {
      if (merged.length >= limit) break;
      final key = track.sourceId.isNotEmpty ? track.sourceId : track.id;
      if (seenIds.add(key)) {
        merged.add(track);
      }
    }
    return merged;
  }

  Future<List<Track>> _executeSearchRequest(
    String query, {
    required int limit,
    required String? params,
    required bool allowsUgc,
    CancelToken? cancelToken,
    String gl = 'US',
    String hl = 'en',
  }) async {
    try {
      final response = await _dio.post<Map<String, dynamic>>(
        _searchUrl,
        cancelToken: cancelToken,
        options: Options(
          sendTimeout: const Duration(seconds: 8),
          receiveTimeout: const Duration(seconds: 8),
          headers: const {
            'Content-Type': 'application/json',
            'Origin': 'https://music.youtube.com',
            'Referer': 'https://music.youtube.com/',
            'User-Agent':
                'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36',
            'X-YouTube-Client-Name': '67',
            'X-YouTube-Client-Version': '1.20250101.01.00',
          },
        ),
        data: {
          'context': {
            'client': {
              'clientName': 'WEB_REMIX',
              'clientVersion': '1.20250101.01.00',
              'hl': hl,
              'gl': gl,
            },
          },
          'query': query,
          'params': ?params,
        },
      );

      final root = response.data;
      if (root == null) return const [];

      final results = <Track>[];
      final seenVideoIds = <String>{};
      _collectMusicItems(
        root,
        results,
        seenVideoIds,
        limit,
        allowsUgc: allowsUgc,
      );
      return results;
    } on DioException {
      return const [];
    } catch (_) {
      return const [];
    }
  }

  @override
  Future<ResolvedStream?> resolveStream(
    Track track, {
    required AudioQualityPreset quality,
    CancelToken? cancelToken,
  }) async {
    final videoId = track.sourceId.trim();
    if (videoId.isEmpty) return null;
    _lastFailureWasNetwork = false;
    _lastRequestFailureKind = null;

    final config = await _effectiveClientConfig();
    final catalog = _clientCatalog();
    final baseClients = <_PlayerClientContext>[
      for (final name in config.clientPriority)
        if (catalog.containsKey(name)) catalog[name]!,
      for (final entry in catalog.entries)
        if (!config.clientPriority.contains(entry.key) &&
            RemoteClientConfig.defaultClientPriority.contains(entry.key))
          entry.value,
    ];

    final mwebClient = catalog['MWEB']!;
    final allowPoToken = config.poTokenMode != PoTokenMode.off;
    final preferMweb = config.poTokenMode == PoTokenMode.preferMweb;

    final nonMwebBase = baseClients
        .where((c) => c.clientName != 'MWEB')
        .toList(growable: false);
    final healthyNonMweb = nonMwebBase
        .where((c) => !_isClientOnCooldown(c.clientName))
        .toList(growable: false);
    final usableNonMweb = healthyNonMweb.isEmpty
        ? nonMwebBase
        : healthyNonMweb;
    final stickyName = _lastWorkingClientName;
    final orderedNonMweb = stickyName == null
        ? usableNonMweb
        : <_PlayerClientContext>[
            ...usableNonMweb.where((c) => c.clientName == stickyName),
            ...usableNonMweb.where((c) => c.clientName != stickyName),
          ];

    final visitorData = await _getVisitorData(cancelToken: cancelToken);
    String? poToken;
    if (allowPoToken && preferMweb && !_isClientOnCooldown('MWEB')) {
      poToken = await _resolvePoToken(
        visitorData: visitorData,
        videoId: videoId,
      );
    }

    var sawRefusal403404410 = false;
    final preferIpv4Initially = await _ipv4Memory.shouldPreferIpv4();

    Future<ResolvedStream?> runPass({
      required bool forceIpv4,
      String? visitorOverride,
    }) async {
      final activeDio = forceIpv4 ? _getForcedIpv4Dio() : _dio;

      Future<ResolvedStream?> tryClient(
        _PlayerClientContext client, {
        String? vData,
        String? token,
      }) async {
        if (cancelToken?.isCancelled ?? false) return null;
        _lastRequestFailureKind = null;
        _lastProbeRefusedCode = null;
        final stream = await _requestPlayerFormats(
          videoId: videoId,
          quality: quality,
          client: client,
          visitorData: vData,
          poToken: token,
          dioOverride: activeDio,
          cancelToken: cancelToken,
        );
        if (stream != null) {
          _lastWorkingClientName = client.clientName;
          _markClientSuccess(client.clientName);
          _lastFailureWasNetwork = false;
        } else {
          final kind = _lastRequestFailureKind;
          final probeCode = _lastProbeRefusedCode;
          if (kind == 'http_403' ||
              kind == 'http_404' ||
              kind == 'http_410' ||
              probeCode == 403 ||
              probeCode == 404 ||
              probeCode == 410) {
            sawRefusal403404410 = true;
          }
        }
        return stream;
      }

      if (preferMweb && !_isClientOnCooldown(mwebClient.clientName)) {
        final stream = await tryClient(
          mwebClient,
          vData: visitorOverride,
          token: poToken,
        );
        if (stream != null) return stream;
        _maybeRotateClientOnFailure(mwebClient);
      }

      var sawTokenWorthyFailure = false;
      for (final client in orderedNonMweb) {
        if (_isClientOnCooldown(client.clientName)) continue;
        final stream = await tryClient(client, vData: visitorOverride);
        if (stream != null) return stream;
        final kind = _lastRequestFailureKind;
        if (kind == 'http_403' ||
            kind == 'http_410' ||
            kind == 'http_429' ||
            _lastProbeRefusedCode == 403 ||
            _lastProbeRefusedCode == 410 ||
            _rotatingPlayabilityStatuses.contains(kind)) {
          sawTokenWorthyFailure = true;
        }
        _maybeRotateClientOnFailure(client);
      }

      // Lazy WebView PO token path: only when primary non-PO clients hit 403 /
      // UNPLAYABLE and MWEB is not cooled down, warm/mint with 1.5s cap.
      if (allowPoToken &&
          !preferMweb &&
          sawTokenWorthyFailure &&
          !_isClientOnCooldown(mwebClient.clientName)) {
        poToken ??= await _resolvePoToken(
          visitorData: visitorOverride,
          videoId: videoId,
        );
        if (poToken != null && poToken!.isNotEmpty) {
          final stream = await tryClient(
            mwebClient,
            vData: visitorOverride,
            token: poToken,
          );
          if (stream != null) return stream;
          _maybeRotateClientOnFailure(mwebClient);
        }
      }
      return null;
    }

    final pass1 = await runPass(
      forceIpv4: preferIpv4Initially,
      visitorOverride: visitorData,
    );
    if (pass1 != null) return pass1;

    // On 403/404/410 refusal on dual-stack, remember this network's IPv4
    // affinity and immediately retry once forcing IPv4 lookup.
    if (!preferIpv4Initially &&
        sawRefusal403404410 &&
        !(cancelToken?.isCancelled ?? false)) {
      await _ipv4Memory.markCurrentNetworkIpv4();
      final ipv4Retry = await runPass(
        forceIpv4: true,
        visitorOverride: visitorData,
      );
      if (ipv4Retry != null) return ipv4Retry;
    }

    // If stale visitorData caused a 403 across clients, clear it and try once more without visitorData.
    if (visitorData != null && visitorData.isNotEmpty) {
      _cachedVisitorData = null;
      _visitorDataFetchedAt = null;
      final passNoVisitor = await runPass(
        forceIpv4: preferIpv4Initially || sawRefusal403404410,
        visitorOverride: null,
      );
      if (passNoVisitor != null) return passNoVisitor;
    }

    return null;
  }

  Future<RemoteClientConfig> _effectiveClientConfig() async {
    if (clientConfig != null) return clientConfig!;
    final cached = _resolvedClientConfig;
    if (cached != null) return cached;
    RemoteClientConfig config = RemoteClientConfig.defaults;
    final loader = clientConfigLoader;
    if (loader != null) {
      try {
        config = await loader().timeout(const Duration(seconds: 2));
      } catch (_) {
        config = RemoteClientConfig.defaults;
      }
    }
    _resolvedClientConfig = config;
    return config;
  }

  Future<String?> _resolvePoToken({
    required String? visitorData,
    required String videoId,
  }) async {
    final service = poTokenService;
    if (service == null) return null;
    try {
      return await service
          .getOrMintGvsToken(
            visitorData: visitorData ?? '',
            videoId: videoId,
          )
          .timeout(const Duration(milliseconds: 1500));
    } catch (_) {
      return null;
    }
  }

  static Map<String, _PlayerClientContext> _clientCatalog() {
    return const <String, _PlayerClientContext>{
      'VISIONOS': _PlayerClientContext(
        clientId: '101',
        clientName: 'VISIONOS',
        clientVersion: '0.1',
        userAgent:
            'Mozilla/5.0 (VisionOS; Vision; Apple Vision Pro) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/1.0 Mobile/21N307 Safari/604.1',
        deviceMake: 'Apple',
        deviceModel: 'Apple Vision Pro',
        osName: 'visionOS',
        osVersion: '1.0',
      ),
      'IOS': _PlayerClientContext(
        clientId: '5',
        clientName: 'IOS',
        clientVersion: '20.10.4',
        userAgent:
            'com.google.ios.youtube/20.10.4 (iPhone16,2; U; CPU iPhone OS 18_3_2 like Mac OS X; en_US)',
        osName: 'iPhone',
        osVersion: '18.3.2.22D82',
        deviceMake: 'Apple',
        deviceModel: 'iPhone16,2',
      ),
      'TVHTML5_SIMPLY_EMBEDDED_PLAYER': _PlayerClientContext(
        clientId: '85',
        clientName: 'TVHTML5_SIMPLY_EMBEDDED_PLAYER',
        clientVersion: '2.0',
        userAgent:
            'Mozilla/5.0 (PlayStation 4 5.05) AppleWebKit/601.2 (KHTML, like Gecko)',
        osName: 'PlayStation',
        osVersion: '5.05',
        embedUrl: 'https://www.youtube.com/',
      ),
      'ANDROID_VR': _PlayerClientContext(
        clientId: '28',
        clientName: 'ANDROID_VR',
        clientVersion: '1.61.48',
        userAgent:
            'com.google.android.apps.youtube.vr.oculus/1.61.48 (Linux; U; Android 12L; Quest 3 Build/SQ3A.220605.009.A1)',
        androidSdkVersion: 32,
        deviceMake: 'Oculus',
        deviceModel: 'Quest 3',
        osName: 'Android',
        osVersion: '12L',
      ),
      'ANDROID_MUSIC': _PlayerClientContext(
        clientId: '21',
        clientName: 'ANDROID_MUSIC',
        clientVersion: '7.29.52',
        userAgent:
            'com.google.android.apps.youtube.music/7.29.52 (Linux; U; Android 13; en_US) gzip',
        androidSdkVersion: 33,
        osName: 'Android',
        osVersion: '13',
      ),
      'MWEB': _PlayerClientContext(
        clientId: '2',
        clientName: 'MWEB',
        clientVersion: '2.20250101.01.00',
        userAgent:
            'Mozilla/5.0 (Linux; Android 13; Pixel 7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Mobile Safari/537.36',
        osName: 'Android',
        osVersion: '13',
      ),
      'WEB_SAFARI': _PlayerClientContext(
        clientId: '1',
        clientName: 'WEB',
        clientVersion: '2.20250101.01.00',
        userAgent:
            'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.5 Safari/605.1.15',
        osName: 'Macintosh',
        osVersion: '10_15_7',
      ),
      'WEB_EMBEDDED_PLAYER': _PlayerClientContext(
        clientId: '56',
        clientName: 'WEB_EMBEDDED_PLAYER',
        clientVersion: '1.20250101.01.00',
        userAgent:
            'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36',
        osName: 'Windows',
        osVersion: '10.0',
        embedUrl: 'https://www.youtube.com/',
      ),
      'WEB_REMIX': _PlayerClientContext(
        clientId: '67',
        clientName: 'WEB_REMIX',
        clientVersion: '1.20250101.01.00',
        userAgent:
            'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36',
        osName: 'Windows',
        osVersion: '10.0',
      ),
    };
  }

  void _maybeRotateClientOnFailure(_PlayerClientContext client) {
    final kind = _lastRequestFailureKind;
    if (kind == null) return;
    if (kind == 'http_403' ||
        kind == 'http_410' ||
        kind == 'http_429' ||
        kind == 'network_timeout' ||
        kind == 'SABR_ONLY' ||
        _rotatingPlayabilityStatuses.contains(kind)) {
      _markClientCooldown(client.clientName);
    }
  }

  static bool _isNetworkDioFailure(DioException e) {
    switch (e.type) {
      case DioExceptionType.connectionTimeout:
      case DioExceptionType.sendTimeout:
      case DioExceptionType.receiveTimeout:
      case DioExceptionType.connectionError:
        return true;
      case DioExceptionType.unknown:
        final inner = e.error;
        return inner is TimeoutException ||
            inner is SocketException ||
            (inner?.toString().toLowerCase().contains('timeout') ?? false);
      default:
        return false;
    }
  }

  Future<String?> _getVisitorData({CancelToken? cancelToken}) async {
    if (!_fetchVisitorData) return null;
    final cached = _cachedVisitorData;
    final fetchedAt = _visitorDataFetchedAt;
    if (cached != null &&
        fetchedAt != null &&
        DateTime.now().difference(fetchedAt) < _visitorDataTtl) {
      return cached;
    }

    try {
      final response = await _dio
          .post<Map<String, dynamic>>(
            _visitorIdUrl,
            cancelToken: cancelToken,
            options: Options(
              sendTimeout: _byteProbeTimeout,
              receiveTimeout: _byteProbeTimeout,
              headers: const {
                'Content-Type': 'application/json',
                'User-Agent':
                    'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36',
              },
            ),
            data: const {
              'context': {
                'client': {
                  'clientName': 'WEB',
                  'clientVersion': '2.20240101.00.00',
                  'hl': 'en',
                  'gl': 'US',
                },
              },
            },
          )
          .timeout(_byteProbeTimeout);

      final responseContext =
          response.data?['responseContext'] as Map<String, dynamic>?;
      final token = (responseContext?['visitorData'] as String?)?.trim();
      if (token != null && token.isNotEmpty) {
        _cachedVisitorData = token;
        _visitorDataFetchedAt = DateTime.now();
        return token;
      }
    } catch (_) {
      // Anonymous visitorData is best-effort; remaining clients handle fallback cleanly.
    }
    return null;
  }

  Future<ResolvedStream?> _requestPlayerFormats({
    required String videoId,
    required AudioQualityPreset quality,
    required _PlayerClientContext client,
    String? visitorData,
    String? poToken,
    Dio? dioOverride,
    CancelToken? cancelToken,
  }) async {
    final activeDio = dioOverride ?? _dio;
    try {
      final headers = <String, String>{
        'Content-Type': 'application/json',
        'User-Agent': client.userAgent,
        'X-YouTube-Client-Name': client.clientId,
        'X-YouTube-Client-Version': client.clientVersion,
        'Origin': 'https://www.youtube.com',
      };
      if (visitorData != null && visitorData.isNotEmpty) {
        headers['X-Goog-Visitor-Id'] = visitorData;
      }

      final response = await activeDio
          .post<Map<String, dynamic>>(
            _playerUrl,
            cancelToken: cancelToken,
            options: Options(
              headers: headers,
              sendTimeout: _perClientTimeout,
              receiveTimeout: _perClientTimeout,
            ),
            data: {
          'videoId': videoId,
          'contentCheckOk': true,
          'racyCheckOk': true,
          'playbackContext': {
            'contentPlaybackContext': {'signatureTimestamp': 19800},
          },
          'context': {
            'client': {
              'clientName': client.clientName,
              'clientVersion': client.clientVersion,
              'hl': 'en',
              'gl': 'US',
              if (visitorData != null && visitorData.isNotEmpty)
                'visitorData': visitorData,
              if (client.androidSdkVersion != null)
                'androidSdkVersion': client.androidSdkVersion,
              'osName': client.osName,
              'osVersion': client.osVersion,
              if (client.deviceMake != null) 'deviceMake': client.deviceMake,
              if (client.deviceModel != null) 'deviceModel': client.deviceModel,
            },
            if (client.embedUrl != null)
              'thirdParty': {'embedUrl': client.embedUrl},
          },
          if (poToken != null &&
              poToken.isNotEmpty &&
              client.clientName == 'MWEB')
            'serviceIntegrityDimensions': {'poToken': poToken},
        },
      ).timeout(_perClientTimeout);

      final data = response.data;
      if (data == null) return null;

      final playabilityStatus =
          (data['playabilityStatus'] as Map<String, dynamic>?)?['status']
              as String?;
      if (playabilityStatus != null && playabilityStatus != 'OK') {
        _lastRequestFailureKind = playabilityStatus;
        return null;
      }

      final streamingData = data['streamingData'] as Map<String, dynamic>?;
      final rawAdaptive = streamingData?['adaptiveFormats'] as List<dynamic>?;
      final rawFormats =
          (rawAdaptive != null && rawAdaptive.isNotEmpty)
              ? rawAdaptive
              : (streamingData?['formats'] as List<dynamic>?);
      if (rawFormats == null || rawFormats.isEmpty) return null;

      final audioFormats = <_AdaptiveAudioFormat>[];
      for (final item in rawFormats) {
        if (item is! Map<String, dynamic>) continue;
        final mime = (item['mimeType'] as String? ?? '').toLowerCase();
        final url = (item['url'] as String? ?? '').trim();
        if (url.isEmpty) continue;
        final isAudio =
            mime.startsWith('audio/') || item['audioQuality'] != null;
        if (!isAudio && rawAdaptive != null && rawAdaptive.isNotEmpty) {
          continue;
        }

        final itag = (item['itag'] as num?)?.toInt() ?? 0;
        final bitrate = (item['bitrate'] as num?)?.toInt() ?? 0;
        final contentLength =
            int.tryParse('${item['contentLength'] ?? ''}') ?? 0;
        audioFormats.add(
          _AdaptiveAudioFormat(
            itag: itag,
            url: url,
            mimeType: mime,
            bitrate: bitrate,
            contentLength: contentLength,
          ),
        );
      }

      if (audioFormats.isEmpty) {
        final hasSabr = (streamingData?['serverAbrStreamingUrl'] as String?)
                ?.trim()
                .isNotEmpty ??
            false;
        if (hasSabr) {
          _lastRequestFailureKind = 'SABR_ONLY';
        }
        return null;
      }

      final orderedFormats = _orderFormats(audioFormats, quality);
      for (final selected in orderedFormats) {
        if (cancelToken?.isCancelled ?? false) return null;

        var streamUrl = selected.url;
        if (poToken != null &&
            poToken.isNotEmpty &&
            client.clientName == 'MWEB' &&
            _isGoogleVideoUrl(streamUrl)) {
          final parsedStream = Uri.tryParse(streamUrl);
          final urlClient =
              parsedStream?.queryParameters['c']?.trim().toUpperCase() ?? '';
          // Strictly attach PO token only when URL client matches MWEB to avoid 403 mismatch.
          if ((urlClient.isEmpty || urlClient == 'MWEB') &&
              !(parsedStream?.queryParameters.containsKey('pot') ?? true)) {
            streamUrl = '$streamUrl&pot=${Uri.encodeQueryComponent(poToken)}';
          }
        }

        final streamHeaders = <String, String>{'User-Agent': client.userAgent};
        final stickyVerifiedRecently =
            client.clientName == _lastWorkingClientName &&
            selected.contentLength > 0 &&
            _lastWorkingClientVerifiedAt != null &&
            DateTime.now().difference(_lastWorkingClientVerifiedAt!) <
                _stickyProbeSkipWindow;
        if (_byteVerificationEnabled &&
            _isGoogleVideoUrl(streamUrl) &&
            !stickyVerifiedRecently) {
          final verified = await _verifyAudioBytes(
            url: streamUrl,
            headers: streamHeaders,
            clientName: client.clientName,
            itag: selected.itag,
            contentLength: selected.contentLength,
            dioOverride: activeDio,
            cancelToken: cancelToken,
          );
          if (!verified) {
            continue;
          }
        }

        final formatExt =
            selected.mimeType.contains('webm') ||
                    selected.mimeType.contains('opus') ||
                    selected.itag == 251 ||
                    selected.itag == 250 ||
                    selected.itag == 249
                ? 'opus'
                : 'm4a';
        final expiresAt = parseExpiryFromStreamUrl(streamUrl);

        return ResolvedStream(
          uri: streamUrl,
          isLocal: false,
          format: formatExt,
          bitrateKbps: (selected.bitrate / 1000).round().clamp(32, 512),
          expiresAt: expiresAt,
          headers: streamHeaders,
          source: sourceKey,
          contentLengthBytes: selected.contentLength,
        );
      }

      return null;
    } on DioException catch (e) {
      if (CancelToken.isCancel(e)) rethrow;
      if (_isNetworkDioFailure(e)) {
        _lastRequestFailureKind = 'network_timeout';
        _lastFailureWasNetwork = true;
        return null;
      }
      final status = e.response?.statusCode;
      if (status == 403 || status == 404 || status == 410 || status == 429) {
        _lastRequestFailureKind = 'http_$status';
      }
      return null;
    } on TimeoutException {
      _lastRequestFailureKind = 'network_timeout';
      _lastFailureWasNetwork = true;
      return null;
    } on SocketException {
      _lastRequestFailureKind = 'network_error';
      _lastFailureWasNetwork = true;
      return null;
    } catch (_) {
      return null;
    }
  }

  bool _isGoogleVideoUrl(String url) {
    final host = Uri.tryParse(url)?.host.toLowerCase() ?? '';
    return host.contains('googlevideo.com');
  }

  Future<bool> _verifyAudioBytes({
    required String url,
    required Map<String, String> headers,
    required String clientName,
    required int itag,
    int contentLength = 0,
    Dio? dioOverride,
    CancelToken? cancelToken,
  }) async {
    final customProbe = _customByteProbe;
    if (customProbe != null) {
      return customProbe(url, headers, cancelToken);
    }

    final dio = _customProbeDio ?? dioOverride ?? _dio;
    final useHeadFallback =
        contentLength > 0 && contentLength < _minLengthForBoundaryProbe;
    final primaryRange = useHeadFallback
        ? 'bytes=0-${_authProbeBytes - 1}'
        : 'bytes=$_authBoundaryOffset-$_authBoundaryEnd';

    Future<(int status, String contentType)> runRangeProbe(String range) async {
      final probeHeaders = Map<String, String>.from(headers)
        ..['Range'] = range;
      final response = await dio
          .get<ResponseBody>(
            url,
            cancelToken: cancelToken,
            options: Options(
              responseType: ResponseType.stream,
              headers: probeHeaders,
              followRedirects: true,
              sendTimeout: _byteProbeTimeout,
              receiveTimeout: _byteProbeTimeout,
              validateStatus: (status) => status != null && status < 500,
            ),
          )
          .timeout(_byteProbeTimeout);

      try {
        final sub = response.data?.stream.listen((_) {});
        await sub?.cancel();
      } catch (_) {}

      final code = response.statusCode ?? 0;
      final ct =
          response.headers.value(Headers.contentTypeHeader)?.toLowerCase() ??
          '';
      return (code, ct);
    }

    try {
      var (code, ct) = await runRangeProbe(primaryRange);
      if (code == 416 && !useHeadFallback) {
        (code, ct) = await runRangeProbe('bytes=0-${_authProbeBytes - 1}');
      }
      if (code == 403 || code == 404 || code == 410) {
        _lastProbeRefusedCode = code;
      }
      final validMediaType =
          ct.isEmpty ||
          ct.startsWith('audio/') ||
          ct.contains('video/webm') ||
          ct.contains('application/octet-stream');
      final ok = (code == 200 || code == 206) && validMediaType;
      if (!ok && kDebugMode) {
        debugPrint(
          '[InnerTube] Byte probe rejected client=$clientName itag=$itag range=$primaryRange status=$code contentType=$ct',
        );
      }
      return ok;
    } on DioException catch (e) {
      if (CancelToken.isCancel(e)) rethrow;
      final status = e.response?.statusCode;
      if (status == 403 || status == 404 || status == 410) {
        _lastProbeRefusedCode = status;
      }
      if (kDebugMode) {
        debugPrint(
          '[InnerTube] Byte probe failed client=$clientName itag=$itag status=$status error=$e',
        );
      }
      return false;
    } catch (e) {
      if (kDebugMode) {
        debugPrint(
          '[InnerTube] Byte probe error client=$clientName itag=$itag error=$e',
        );
      }
      return false;
    }
  }

  List<_AdaptiveAudioFormat> _orderFormats(
    List<_AdaptiveAudioFormat> formats,
    AudioQualityPreset quality,
  ) {
    // WebM/Opus (itag 251) is explicitly ranked above m4a/AAC (itag 140)
    // whenever the active client returns it. Clients without WebM fall back to
    // 140 / remaining formats cleanly.
    final preferredItags = switch (quality) {
      AudioQualityPreset.lossless ||
      AudioQualityPreset.high ||
      AudioQualityPreset.balanced => const [251, 140, 250, 249, 139],
      AudioQualityPreset.dataSaver => const [139, 251, 140, 250, 249],
    };

    final ordered = <_AdaptiveAudioFormat>[];
    final usedIndices = <int>{};

    for (final itag in preferredItags) {
      for (var i = 0; i < formats.length; i++) {
        if (!usedIndices.contains(i) && formats[i].itag == itag) {
          usedIndices.add(i);
          ordered.add(formats[i]);
        }
      }
    }

    final remaining = <_AdaptiveAudioFormat>[
      for (var i = 0; i < formats.length; i++)
        if (!usedIndices.contains(i)) formats[i],
    ]..sort((a, b) => a.bitrate.compareTo(b.bitrate));

    if (quality == AudioQualityPreset.dataSaver) {
      ordered.addAll(remaining);
    } else {
      ordered.addAll(remaining.reversed);
    }
    return ordered;
  }

  /// Extracts `expire=<unixSeconds>` query parameter if present on the stream URL.
  static DateTime? parseExpiryFromStreamUrl(String streamUrl) {
    final uri = Uri.tryParse(streamUrl);
    final raw = uri?.queryParameters['expire'];
    if (raw == null || raw.isEmpty) return null;
    final seconds = int.tryParse(raw);
    if (seconds == null || seconds <= 0) return null;
    return DateTime.fromMillisecondsSinceEpoch(seconds * 1000, isUtc: true);
  }

  void _collectMusicItems(
    dynamic node,
    List<Track> out,
    Set<String> seenIds,
    int limit, {
    required bool allowsUgc,
  }) {
    if (out.length >= limit || node == null) return;
    if (node is List) {
      for (final item in node) {
        _collectMusicItems(
          item,
          out,
          seenIds,
          limit,
          allowsUgc: allowsUgc,
        );
        if (out.length >= limit) return;
      }
      return;
    }
    if (node is! Map<String, dynamic>) return;

    final renderer = node['musicResponsiveListItemRenderer'];
    if (renderer is Map<String, dynamic>) {
      final parsed = _parseListItemRenderer(renderer, allowsUgc: allowsUgc);
      if (parsed != null && seenIds.add(parsed.sourceId)) {
        out.add(parsed);
        if (out.length >= limit) return;
      }
    }

    for (final value in node.values) {
      _collectMusicItems(value, out, seenIds, limit, allowsUgc: allowsUgc);
      if (out.length >= limit) return;
    }
  }

  Track? _parseListItemRenderer(
    Map<String, dynamic> renderer, {
    required bool allowsUgc,
  }) {
    final overlayWatchEndpoint =
        (((renderer['overlay'] as Map<String, dynamic>?)?[
                    'musicItemThumbnailOverlayRenderer']
                as Map<String, dynamic>?)?['content']
            as Map<String, dynamic>?)?['musicPlayButtonRenderer']?[
            'playNavigationEndpoint']?['watchEndpoint'] as Map<String, dynamic>?;
    final videoId =
        (renderer['playlistItemData'] as Map<String, dynamic>?)?['videoId']
            as String? ??
        overlayWatchEndpoint?['videoId'] as String?;

    if (videoId == null || videoId.trim().isEmpty) return null;

    final musicVideoType =
        ((overlayWatchEndpoint?['watchEndpointMusicSupportedConfigs']
                    as Map<String, dynamic>?)?['watchEndpointMusicConfig']
                as Map<String, dynamic>?)?['musicVideoType']
            as String?;
    if (!allowsUgc && musicVideoType == 'MUSIC_VIDEO_TYPE_UGC') {
      return null;
    }

    final flexColumns = renderer['flexColumns'] as List<dynamic>? ?? const [];
    final title = _extractColumnText(flexColumns.elementAtOrNull(0));
    if (title.isEmpty) return null;

    final metaRuns = _extractColumnRuns(flexColumns.elementAtOrNull(1));
    var artist = '';
    String? album;
    String? albumId;
    int? releaseYear;
    var durationMs = 0;

    for (final run in metaRuns) {
      final text = (run['text'] as String? ?? '').trim();
      if (text.isEmpty || text == '•' || text == '&') continue;
      if (text.toLowerCase() == 'song' || text.toLowerCase() == 'video') {
        continue;
      }
      final parsedDuration = _parseDurationTextMs(text);
      if (parsedDuration != null) {
        durationMs = parsedDuration;
        continue;
      }
      final yearMatch = RegExp(r'\b(19\d{2}|20\d{2})\b').firstMatch(text);
      if (yearMatch != null) {
        releaseYear ??= int.tryParse(yearMatch.group(1)!);
        if (text.replaceAll(yearMatch.group(0)!, '').trim().isEmpty) {
          continue;
        }
      }
      final browseEndpoint =
          (run['navigationEndpoint'] as Map<String, dynamic>?)?['browseEndpoint']
              as Map<String, dynamic>?;
      final pageType =
          (((browseEndpoint?['browseEndpointContextSupportedConfigs']
                  as Map<String, dynamic>?))?['browseEndpointContextMusicConfig']
              as Map<String, dynamic>?)?['pageType'] as String?;
      if (pageType == 'MUSIC_PAGE_TYPE_ALBUM') {
        album ??= text;
        final rawAlbumId = browseEndpoint?['browseId']?.toString() ?? '';
        if (rawAlbumId.isNotEmpty) albumId ??= rawAlbumId;
      } else if (artist.isEmpty) {
        artist = text;
      } else if (album == null && !text.contains('views') && !text.contains('plays')) {
        album = text;
      }
    }

    if (durationMs == 0) {
      final fixedColumns = renderer['fixedColumns'] as List<dynamic>? ?? const [];
      for (final col in fixedColumns.whereType<Map<String, dynamic>>()) {
        final fixedRuns =
            ((col['musicResponsiveListItemFixedColumnRenderer']
                    as Map<String, dynamic>?)?['text']
                as Map<String, dynamic>?)?['runs'] as List<dynamic>? ??
            const [];
        final fixedText = fixedRuns
            .whereType<Map<String, dynamic>>()
            .map((r) => r['text'] as String? ?? '')
            .join()
            .trim();
        final parsed = _parseDurationTextMs(fixedText);
        if (parsed != null) {
          durationMs = parsed;
          break;
        }
      }
    }

    if (artist.isEmpty) artist = 'Unknown Artist';

    final thumbs =
        (((renderer['thumbnail'] as Map<String, dynamic>?)?[
                    'musicThumbnailRenderer']
                as Map<String, dynamic>?)?['thumbnail']
            as Map<String, dynamic>?)?['thumbnails'] as List<dynamic>? ??
        (((renderer['thumbnailRenderer'] as Map<String, dynamic>?)?[
                    'musicThumbnailRenderer']
                as Map<String, dynamic>?)?['thumbnail']
            as Map<String, dynamic>?)?['thumbnails'] as List<dynamic>? ??
        ((renderer['thumbnail'] as Map<String, dynamic>?)?['thumbnails']
            as List<dynamic>?);
    String? rawThumb;
    if (thumbs != null && thumbs.isNotEmpty) {
      rawThumb = (thumbs.last as Map<String, dynamic>?)?['url'] as String?;
    }
    final artworkUrl = rawThumb != null ? _upgradeArtworkUrl(rawThumb) : null;

    if (durationMs > _maxTrackDurationMs) return null;

    return Track(
      id: 'yt:$videoId',
      title: title,
      artist: artist,
      album: album,
      durationMs: durationMs,
      artworkUrl: artworkUrl,
      source: sourceKey,
      sourceId: videoId,
      releaseYear: releaseYear,
      albumId: albumId,
    );
  }

  String _extractColumnText(dynamic col) {
    final runs = _extractColumnRuns(col);
    return runs.map((r) => r['text'] as String? ?? '').join().trim();
  }

  List<Map<String, dynamic>> _extractColumnRuns(dynamic col) {
    if (col is! Map<String, dynamic>) return const [];
    final renderer = col['musicResponsiveListItemFlexColumnRenderer'];
    if (renderer is! Map<String, dynamic>) return const [];
    final runs = (renderer['text'] as Map<String, dynamic>?)?['runs'];
    if (runs is! List) return const [];
    return runs.whereType<Map<String, dynamic>>().toList(growable: false);
  }

  static int? _parseDurationTextMs(String text) {
    final match = RegExp(r'^(\d{1,2}):(\d{2})(?::(\d{2}))?$').firstMatch(text);
    if (match == null) return null;
    final a = int.parse(match.group(1)!);
    final b = int.parse(match.group(2)!);
    final c = match.group(3) != null ? int.parse(match.group(3)!) : null;
    final totalSeconds = c != null ? (a * 3600 + b * 60 + c) : (a * 60 + b);
    return totalSeconds * 1000;
  }

  static final RegExp _bareVideoIdRegex = RegExp(r'^[a-zA-Z0-9_-]{11}$');
  static final RegExp _nonYtSourcePrefixRegex = RegExp(
    r'^(?:js|dz|sc|sp|it|local|addon):',
    caseSensitive: false,
  );

  /// Strips YouTube source prefixes (`yt:`, `ytm:`, `yt-`, `youtube:`) and
  /// watch/short URLs, returning the clean video ID string (or `null` if empty
  /// or prefixed with a non-YouTube provider like `js:`).
  static String? stripSourcePrefix(String? raw) {
    if (raw == null) return null;
    var candidate = raw.trim();
    if (candidate.isEmpty) return null;
    if (_nonYtSourcePrefixRegex.hasMatch(candidate)) return null;
    for (final prefix in const ['ytm:', 'yt:', 'yt-', 'youtube:']) {
      if (candidate.toLowerCase().startsWith(prefix)) {
        candidate = candidate.substring(prefix.length).trim();
      }
    }
    final uri = Uri.tryParse(candidate);
    if (uri != null && uri.hasScheme) {
      final vParam = uri.queryParameters['v']?.trim();
      if (vParam != null && vParam.isNotEmpty) {
        return vParam;
      }
      if (uri.pathSegments.isNotEmpty) {
        final lastSeg = uri.pathSegments.last.trim();
        if (lastSeg.isNotEmpty) return lastSeg;
      }
    }
    return candidate.isEmpty ? null : candidate;
  }

  /// Extracts a strictly valid 11-character bare YouTube video ID from prefixed
  /// IDs (`yt:abc...`, `ytm:abc...`) or watch/short URLs.
  static String? extractBareVideoId(String? raw) {
    final cleaned = stripSourcePrefix(raw);
    if (cleaned == null) return null;
    return _bareVideoIdRegex.hasMatch(cleaned) ? cleaned : null;
  }

  /// Fetches unauthenticated YouTube Music Song / Album Radio tracks via
  /// `youtubei/v1/next` (`RDAMVM<videoId>` or continuation token).
  Future<({List<Track> tracks, String? continuationToken})> fetchRadioMix({
    required String videoId,
    String? playlistId,
    String? continuation,
    CancelToken? cancelToken,
  }) async {
    final cleanVideoId = stripSourcePrefix(videoId) ?? '';
    final cleanContinuation = continuation?.trim() ?? '';
    if (cleanVideoId.isEmpty && cleanContinuation.isEmpty) {
      return (tracks: const <Track>[], continuationToken: null);
    }

    var normalizedPlaylistId = playlistId?.trim() ?? '';
    if (normalizedPlaylistId.startsWith('RDAMVM')) {
      final plVideo = stripSourcePrefix(normalizedPlaylistId.substring(6));
      normalizedPlaylistId = plVideo != null ? 'RDAMVM$plVideo' : '';
    }
    if (normalizedPlaylistId.isEmpty && cleanVideoId.isNotEmpty) {
      normalizedPlaylistId = 'RDAMVM$cleanVideoId';
    }

    try {
      final body = <String, dynamic>{
        'context': {
          'client': {
            'clientName': 'WEB_REMIX',
            'clientVersion': '1.20250101.01.00',
            'hl': 'en',
            'gl': 'US',
          },
        },
        if (cleanContinuation.isNotEmpty)
          'continuation': cleanContinuation
        else ...{
          'videoId': cleanVideoId,
          'playlistId': normalizedPlaylistId,
          'isAudioOnly': true,
          'enablePersistentPlaylistPanel': true,
          'tunerSettingValue': 'AUTOMIX_SETTING_NORMAL',
        },
      };

      final response = await _dio.post<Map<String, dynamic>>(
        _nextUrl,
        cancelToken: cancelToken,
        options: Options(
          headers: const {
            'Content-Type': 'application/json',
            'Origin': 'https://music.youtube.com',
            'Referer': 'https://music.youtube.com/',
            'User-Agent':
                'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36',
            'X-YouTube-Client-Name': '67',
            'X-YouTube-Client-Version': '1.20250101.01.00',
          },
        ),
        data: body,
      );

      final root = response.data;
      if (root == null) {
        return (tracks: const <Track>[], continuationToken: null);
      }

      final tracks = <Track>[];
      final seenIds = <String>{};
      String? nextContinuation;

      void walkPanel(dynamic node) {
        if (node is List) {
          for (final item in node) {
            walkPanel(item);
          }
          return;
        }
        if (node is! Map<String, dynamic>) return;

        final panelVideo = node['playlistPanelVideoRenderer'];
        if (panelVideo is Map<String, dynamic>) {
          final parsed = _parsePlaylistPanelVideo(panelVideo);
          if (parsed != null && seenIds.add(parsed.id)) {
            tracks.add(parsed);
          }
        }

        final nextRadio = node['nextRadioContinuationData'];
        if (nextRadio is Map<String, dynamic>) {
          final tok = nextRadio['continuation'] as String?;
          if (tok != null && tok.isNotEmpty) nextContinuation ??= tok;
        }
        final nextCont = node['nextContinuationData'];
        if (nextCont is Map<String, dynamic>) {
          final tok = nextCont['continuation'] as String?;
          if (tok != null && tok.isNotEmpty) nextContinuation ??= tok;
        }
        final contCmd = node['continuationCommand'];
        if (contCmd is Map<String, dynamic>) {
          final tok = contCmd['token'] as String?;
          if (tok != null && tok.isNotEmpty) nextContinuation ??= tok;
        }

        for (final val in node.values) {
          if (val is Map<String, dynamic> || val is List) {
            walkPanel(val);
          }
        }
      }

      walkPanel(root);
      return (tracks: tracks, continuationToken: nextContinuation);
    } on DioException {
      return (tracks: const <Track>[], continuationToken: null);
    } catch (_) {
      return (tracks: const <Track>[], continuationToken: null);
    }
  }

  /// Tier 4 Lyrics Waterfall: queries YouTube Music `next` for an `MPLYt_...`
  /// lyrics browseId and then fetches `browse` for timed (`timedLyricsModel`)
  /// or plain (`musicDescriptionShelfRenderer`) lyrics.
  Future<({String? syncedLrc, String? plainLyrics, String? submitterName})?>
  fetchNativeLyrics(String videoId, {CancelToken? cancelToken}) async {
    final cleanVideoId = stripSourcePrefix(videoId);
    if (cleanVideoId == null || cleanVideoId.isEmpty) return null;

    const webRemixHeaders = <String, String>{
      'Content-Type': 'application/json',
      'Origin': 'https://music.youtube.com',
      'Referer': 'https://music.youtube.com/',
      'User-Agent':
          'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36',
      'X-YouTube-Client-Name': '67',
      'X-YouTube-Client-Version': '1.20250101.01.00',
    };
    const webRemixClient = <String, dynamic>{
      'clientName': 'WEB_REMIX',
      'clientVersion': '1.20250101.01.00',
      'hl': 'en',
      'gl': 'US',
    };

    try {
      final nextRes = await _dio
          .post<Map<String, dynamic>>(
            _nextUrl,
            cancelToken: cancelToken,
            options: Options(
              headers: webRemixHeaders,
              sendTimeout: const Duration(milliseconds: 4000),
              receiveTimeout: const Duration(milliseconds: 4000),
            ),
            data: <String, dynamic>{
              'context': {'client': webRemixClient},
              'videoId': cleanVideoId,
              'isAudioOnly': true,
            },
          )
          .timeout(const Duration(milliseconds: 4200));

      final nextRoot = nextRes.data;
      if (nextRoot == null) return null;

      String? browseId;
      void findLyricsBrowseId(dynamic node) {
        if (browseId != null) return;
        if (node is List) {
          for (final item in node) {
            findLyricsBrowseId(item);
            if (browseId != null) return;
          }
          return;
        }
        if (node is! Map<String, dynamic>) return;
        final rawId = node['browseId']?.toString();
        if (rawId != null && rawId.startsWith('MPLYt')) {
          browseId = rawId;
          return;
        }
        for (final val in node.values) {
          if (val is Map<String, dynamic> || val is List) {
            findLyricsBrowseId(val);
            if (browseId != null) return;
          }
        }
      }

      findLyricsBrowseId(nextRoot);
      final targetBrowseId = browseId;
      if (targetBrowseId == null || targetBrowseId.isEmpty) return null;

      final browseRes = await _dio
          .post<Map<String, dynamic>>(
            _browseUrl,
            cancelToken: cancelToken,
            options: Options(
              headers: webRemixHeaders,
              sendTimeout: const Duration(milliseconds: 4000),
              receiveTimeout: const Duration(milliseconds: 4000),
            ),
            data: <String, dynamic>{
              'context': {'client': webRemixClient},
              'browseId': targetBrowseId,
            },
          )
          .timeout(const Duration(milliseconds: 4200));

      final browseRoot = browseRes.data;
      if (browseRoot == null) return null;

      final timedLrc = <String>[];
      String? plainDescription;
      String? footerSource;

      String formatLrcMs(int ms) {
        final safe = ms < 0 ? 0 : ms;
        final centis = (safe / 10).round();
        final mm = (centis ~/ 6000).toString().padLeft(2, '0');
        final ss = ((centis % 6000) ~/ 100).toString().padLeft(2, '0');
        final cc = (centis % 100).toString().padLeft(2, '0');
        return '[$mm:$ss.$cc]';
      }

      String runsText(dynamic obj) {
        if (obj is! Map<String, dynamic>) return '';
        final runs = obj['runs'];
        if (runs is! List) return '';
        return runs
            .whereType<Map<String, dynamic>>()
            .map((r) => r['text']?.toString() ?? '')
            .join()
            .trim();
      }

      void walkBrowse(dynamic node) {
        if (node is List) {
          for (final item in node) {
            walkBrowse(item);
          }
          return;
        }
        if (node is! Map<String, dynamic>) return;

        final timedData = node['timedLyricsData'];
        if (timedData is List && timedLrc.isEmpty) {
          for (final entry in timedData) {
            if (entry is! Map<String, dynamic>) continue;
            final line = (entry['lyricLine'] ?? '').toString().trim();
            final cue = entry['cueRange'] as Map<String, dynamic>?;
            final startMs =
                int.tryParse(cue?['startTimeMilliseconds']?.toString() ?? '');
            if (line.isNotEmpty && startMs != null && startMs >= 0) {
              timedLrc.add('${formatLrcMs(startMs)}$line');
            }
          }
        }

        final descShelf = node['musicDescriptionShelfRenderer'];
        if (descShelf is Map<String, dynamic>) {
          final text = runsText(descShelf['description']);
          if (text.isNotEmpty && (plainDescription == null || plainDescription!.isEmpty)) {
            plainDescription = text;
          }
          final footer = runsText(descShelf['footer']);
          if (footer.isNotEmpty && footer.toLowerCase().contains('source:')) {
            footerSource = footer.replaceFirst(RegExp(r'^Source:\s*', caseSensitive: false), '').trim();
          }
        }

        final sourceText = node['sourceMessage'] ?? node['footer'];
        if (sourceText is Map<String, dynamic> && footerSource == null) {
          final text = runsText(sourceText);
          if (text.isNotEmpty && text.toLowerCase().contains('source:')) {
            footerSource = text.replaceFirst(RegExp(r'^Source:\s*', caseSensitive: false), '').trim();
          }
        }

        for (final val in node.values) {
          if (val is Map<String, dynamic> || val is List) {
            walkBrowse(val);
          }
        }
      }

      walkBrowse(browseRoot);
      if (timedLrc.isNotEmpty) {
        final plainFromTimed = timedLrc
            .map((l) => l.replaceFirst(RegExp(r'^\[\d+:\d+\.\d+\]'), '').trim())
            .where((l) => l.isNotEmpty)
            .join('\n');
        return (
          syncedLrc: timedLrc.join('\n'),
          plainLyrics: plainDescription ?? (plainFromTimed.isEmpty ? null : plainFromTimed),
          submitterName: footerSource,
        );
      }
      if (plainDescription != null && plainDescription!.trim().isNotEmpty) {
        return (
          syncedLrc: null,
          plainLyrics: plainDescription!.trim(),
          submitterName: footerSource,
        );
      }
      return null;
    } catch (_) {
      return null;
    }
  }

  /// Tier 4 Lyrics Waterfall: fetches creator-uploaded manual YouTube captions
  /// (`timedtext` JSON3) strictly skipping auto-generated `kind == "asr"` tracks.
  Future<({String? syncedLrc, String? plainLyrics})?>
  fetchManualTimedTextLyrics(
    String videoId, {
    CancelToken? cancelToken,
  }) async {
    final cleanVideoId = stripSourcePrefix(videoId);
    if (cleanVideoId == null || cleanVideoId.isEmpty) return null;

    String formatLrcMs(int ms) {
      final safe = ms < 0 ? 0 : ms;
      final centis = (safe / 10).round();
      final mm = (centis ~/ 6000).toString().padLeft(2, '0');
      final ss = ((centis % 6000) ~/ 100).toString().padLeft(2, '0');
      final cc = (centis % 100).toString().padLeft(2, '0');
      return '[$mm:$ss.$cc]';
    }

    try {
      final res = await _dio
          .post<Map<String, dynamic>>(
            _playerUrl,
            cancelToken: cancelToken,
            options: Options(
              sendTimeout: const Duration(milliseconds: 3500),
              receiveTimeout: const Duration(milliseconds: 3500),
              headers: const {
                'Content-Type': 'application/json',
                'User-Agent':
                    'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36',
              },
            ),
            data: <String, dynamic>{
              'videoId': cleanVideoId,
              'contentCheckOk': true,
              'racyCheckOk': true,
              'context': const {
                'client': {
                  'clientName': 'WEB',
                  'clientVersion': '2.20250101.01.00',
                  'hl': 'en',
                  'gl': 'US',
                },
              },
            },
          )
          .timeout(const Duration(milliseconds: 3500));

      final tracks =
          ((res.data?['captions'] as Map<String, dynamic>?)?[
                  'playerCaptionsTracklistRenderer']
              as Map<String, dynamic>?)?['captionTracks'] as List<dynamic>?;
      if (tracks == null || tracks.isEmpty) return null;

      Map<String, dynamic>? chosen;
      for (final raw in tracks) {
        if (raw is! Map<String, dynamic>) continue;
        final kind = (raw['kind'] as String? ?? '').trim().toLowerCase();
        // Strictly skip auto-generated ASR captions.
        if (kind == 'asr') continue;
        final baseUrl = (raw['baseUrl'] as String? ?? '').trim();
        if (baseUrl.isEmpty) continue;
        final lang = (raw['languageCode'] as String? ?? '').toLowerCase();
        if (lang.startsWith('en')) {
          chosen = raw;
          break;
        }
        chosen ??= raw;
      }
      if (chosen == null) return null;

      var captionUrl = (chosen['baseUrl'] as String).trim();
      if (!captionUrl.contains('fmt=')) {
        captionUrl = '$captionUrl${captionUrl.contains('?') ? '&' : '?'}fmt=json3';
      }

      final capRes = await _dio
          .get<Map<String, dynamic>>(
            captionUrl,
            cancelToken: cancelToken,
            options: Options(
              sendTimeout: const Duration(milliseconds: 3500),
              receiveTimeout: const Duration(milliseconds: 3500),
            ),
          )
          .timeout(const Duration(milliseconds: 3500));
      final events = capRes.data?['events'] as List<dynamic>?;
      if (events == null || events.isEmpty) return null;

      final lrcLines = <String>[];
      final plainLines = <String>[];
      for (final ev in events) {
        if (ev is! Map<String, dynamic>) continue;
        final segs = ev['segs'] as List<dynamic>?;
        if (segs == null || segs.isEmpty) continue;
        final text = segs
            .whereType<Map<String, dynamic>>()
            .map((s) => (s['utf8'] ?? '').toString())
            .join()
            .replaceAll('\n', ' ')
            .replaceAll(RegExp(r'\s+'), ' ')
            .trim();
        if (text.isEmpty || text == '♪') continue;
        final startMs = (ev['tStartMs'] as num?)?.toInt() ?? -1;
        plainLines.add(text);
        if (startMs >= 0) {
          lrcLines.add('${formatLrcMs(startMs)}$text');
        }
      }
      if (lrcLines.length >= 4) {
        return (syncedLrc: lrcLines.join('\n'), plainLyrics: plainLines.join('\n'));
      }
      if (plainLines.length >= 4) {
        return (syncedLrc: null, plainLyrics: plainLines.join('\n'));
      }
      return null;
    } catch (_) {
      return null;
    }
  }

  Track? _parsePlaylistPanelVideo(Map<String, dynamic> renderer) {
    final videoId = renderer['videoId'] as String?;
    if (videoId == null || videoId.isEmpty) return null;

    final watchEndpoint =
        (renderer['navigationEndpoint'] as Map<String, dynamic>?)?[
                'watchEndpoint']
            as Map<String, dynamic>?;
    final musicVideoType =
        ((watchEndpoint?['watchEndpointMusicSupportedConfigs']
                    as Map<String, dynamic>?)?['watchEndpointMusicConfig']
                as Map<String, dynamic>?)?['musicVideoType']
            as String?;
    // Strictly reject UGC, OMV music videos, and privately owned uploads in Radio.
    if (musicVideoType != null && musicVideoType != 'MUSIC_VIDEO_TYPE_ATV') {
      return null;
    }

    String extractRunsText(dynamic obj) {
      if (obj is! Map<String, dynamic>) return '';
      final runs = obj['runs'];
      if (runs is! List) return '';
      return runs
          .whereType<Map<String, dynamic>>()
          .map((r) => r['text'] as String? ?? '')
          .join()
          .trim();
    }

    final title = extractRunsText(renderer['title']);
    if (title.isEmpty) return null;

    var artist = extractRunsText(renderer['longBylineText']);
    if (artist.isEmpty) {
      artist = extractRunsText(renderer['shortBylineText']);
    }
    if (artist.contains(' • ')) {
      artist = artist.split(' • ').first.trim();
    }
    if (artist.isEmpty) artist = 'Unknown Artist';

    final lengthStr = extractRunsText(renderer['lengthText']);
    final durationMs = _parseDurationTextMs(lengthStr) ?? 0;

    String? artworkUrl;
    var hasVideoFrameThumb = false;
    final thumbs =
        (renderer['thumbnail'] as Map<String, dynamic>?)?['thumbnails'];
    if (thumbs is List && thumbs.isNotEmpty) {
      final last = thumbs.last;
      if (last is Map<String, dynamic>) {
        final rawUrl = last['url'] as String?;
        if (rawUrl != null && rawUrl.isNotEmpty) {
          final lower = rawUrl.toLowerCase();
          if (lower.contains('ytimg.com') || lower.contains('img.youtube.com')) {
            hasVideoFrameThumb = true;
          } else {
            artworkUrl = _upgradeArtworkUrl(rawUrl);
          }
        }
      }
    }
    if (musicVideoType == null && hasVideoFrameThumb) {
      return null;
    }

    return Track(
      id: 'yt:$videoId',
      title: title,
      artist: artist,
      durationMs: durationMs,
      artworkUrl: artworkUrl,
      source: sourceKey,
      sourceId: videoId,
    );
  }

  /// Browses a YouTube Music album id (`MPREb_...`) and extracts its release
  /// year from header / description metadata. Returns null cleanly on failure.
  Future<int?> fetchAlbumReleaseYear(
    String albumId, {
    CancelToken? cancelToken,
  }) async {
    final cleanId = albumId.trim();
    if (cleanId.isEmpty) return null;
    try {
      final response = await _dio
          .post<Map<String, dynamic>>(
            _browseUrl,
            cancelToken: cancelToken,
            options: Options(
              headers: const {
                'Content-Type': 'application/json',
                'Origin': 'https://music.youtube.com',
                'Referer': 'https://music.youtube.com/',
                'User-Agent':
                    'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36',
                'X-YouTube-Client-Name': '67',
                'X-YouTube-Client-Version': '1.20250101.01.00',
              },
              sendTimeout: _perClientTimeout,
              receiveTimeout: _perClientTimeout,
            ),
            data: <String, dynamic>{
              'context': {
                'client': {
                  'clientName': 'WEB_REMIX',
                  'clientVersion': '1.20250101.01.00',
                  'hl': 'en',
                  'gl': 'US',
                },
              },
              'browseId': cleanId,
            },
          )
          .timeout(_perClientTimeout);
      return _extractYearFromJson(response.data);
    } catch (_) {
      return null;
    }
  }

  /// Searches YouTube Music songs for [title] / [artist] and returns the
  /// inline release year reported by InnerTube metadata, if present.
  Future<int?> lookupTrackReleaseYear({
    required String title,
    required String artist,
    String gl = 'US',
    String hl = 'en',
    CancelToken? cancelToken,
  }) async {
    try {
      final results = await searchStudioAudioRegional(
        '$title $artist',
        limit: 8,
        gl: gl,
        hl: hl,
        cancelToken: cancelToken,
      );
      final normTitle = title.trim().toLowerCase();
      for (final track in results) {
        final year = track.releaseYear;
        if (year == null) continue;
        final t = track.title.trim().toLowerCase();
        if (t == normTitle || t.contains(normTitle) || normTitle.contains(t)) {
          return year;
        }
      }
      for (final track in results) {
        if (track.releaseYear != null) return track.releaseYear;
      }
    } catch (_) {}
    return null;
  }

  static int? _extractYearFromJson(dynamic node) {
    if (node == null) return null;
    if (node is List) {
      for (final item in node) {
        final found = _extractYearFromJson(item);
        if (found != null) return found;
      }
      return null;
    }
    if (node is! Map<String, dynamic>) return null;
    // Prefer explicit metadata fields first.
    for (final key in const [
      'releaseDate',
      'release_year',
      'year',
      'publishDate',
    ]) {
      final raw = node[key];
      if (raw is Map<String, dynamic>) {
        final y = int.tryParse((raw['year'] ?? '').toString());
        if (y != null && y >= 1900 && y <= 2029) return y;
      } else if (raw is String && raw.length >= 4) {
        final y = int.tryParse(raw.substring(0, 4));
        if (y != null && y >= 1900 && y <= 2029) return y;
      }
    }
    final runs = node['runs'];
    if (runs is List) {
      final joined = runs
          .whereType<Map<String, dynamic>>()
          .map((r) => r['text']?.toString() ?? '')
          .join(' ');
      final match = RegExp(r'\b(19\d{2}|20\d{2})\b').firstMatch(joined);
      if (match != null) return int.tryParse(match.group(1)!);
    }
    for (final value in node.values) {
      final found = _extractYearFromJson(value);
      if (found != null) return found;
    }
    return null;
  }

  /// Discovery Paradise helper: fetches YouTube Music Moods & Genres buckets
  /// via `browseId: 'FEmusic_moods_and_genres'`.
  Future<List<({String title, String? browseId, String? params})>>
  fetchMoodsAndGenres({CancelToken? cancelToken}) async {
    try {
      final resp = await _dio
          .post<Map<String, dynamic>>(
            _browseUrl,
            cancelToken: cancelToken,
            options: Options(
              sendTimeout: const Duration(milliseconds: 3500),
              receiveTimeout: const Duration(milliseconds: 3500),
              headers: const {
                'Content-Type': 'application/json',
                'Origin': 'https://music.youtube.com',
                'Referer': 'https://music.youtube.com/',
                'User-Agent':
                    'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36',
                'X-YouTube-Client-Name': '67',
                'X-YouTube-Client-Version': '1.20250101.01.00',
              },
            ),
            data: const {
              'context': {
                'client': {
                  'clientName': 'WEB_REMIX',
                  'clientVersion': '1.20250101.01.00',
                  'hl': 'en',
                  'gl': 'US',
                },
              },
              'browseId': 'FEmusic_moods_and_genres',
            },
          )
          .timeout(const Duration(milliseconds: 3500));

      final out = <({String title, String? browseId, String? params})>[];
      final seen = <String>{};
      void walk(dynamic node) {
        if (node is List) {
          for (final item in node) {
            walk(item);
          }
          return;
        }
        if (node is! Map<String, dynamic>) return;
        final btn = node['musicNavigationButtonRenderer'];
        if (btn is Map<String, dynamic>) {
          final runs =
              (btn['buttonText'] as Map<String, dynamic>?)?['runs'] as List?;
          final title = runs
              ?.whereType<Map<String, dynamic>>()
              .map((r) => r['text']?.toString() ?? '')
              .join()
              .trim();
          final ep =
              (btn['clickCommand'] as Map<String, dynamic>?)?['browseEndpoint']
                  as Map<String, dynamic>?;
          final browseId = ep?['browseId']?.toString();
          final params = ep?['params']?.toString();
          if (title != null && title.isNotEmpty && seen.add(title.toLowerCase())) {
            out.add((title: title, browseId: browseId, params: params));
          }
        }
        for (final val in node.values) {
          if (val is Map<String, dynamic> || val is List) walk(val);
        }
      }

      walk(resp.data);
      return out;
    } catch (_) {
      return const [];
    }
  }

  /// Discovery Paradise helper: fetches an artist's albums, EPs, singles, and
  /// related artist names via YouTube Music `browse`.
  Future<({
    String? browseId,
    List<String> albumBrowseIds,
    List<String> relatedArtists,
    List<Track> tracks,
  })>
  fetchArtistDiscography(
    String artistBrowseIdOrName, {
    CancelToken? cancelToken,
  }) async {
    final cleanInput = artistBrowseIdOrName.trim();
    if (cleanInput.isEmpty) {
      return (
        browseId: null,
        albumBrowseIds: const <String>[],
        relatedArtists: const <String>[],
        tracks: const <Track>[],
      );
    }

    const headers = <String, String>{
      'Content-Type': 'application/json',
      'Origin': 'https://music.youtube.com',
      'Referer': 'https://music.youtube.com/',
      'User-Agent':
          'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36',
      'X-YouTube-Client-Name': '67',
      'X-YouTube-Client-Version': '1.20250101.01.00',
    };
    const clientCtx = <String, dynamic>{
      'clientName': 'WEB_REMIX',
      'clientVersion': '1.20250101.01.00',
      'hl': 'en',
      'gl': 'US',
    };

    try {
      String? artistBrowseId =
          cleanInput.startsWith('UC') ? cleanInput : null;
      if (artistBrowseId == null) {
        final searchRes = await _dio
            .post<Map<String, dynamic>>(
              _searchUrl,
              cancelToken: cancelToken,
              options: Options(
                headers: headers,
                sendTimeout: const Duration(milliseconds: 3500),
                receiveTimeout: const Duration(milliseconds: 3500),
              ),
              data: <String, dynamic>{
                'context': {'client': clientCtx},
                'query': cleanInput,
                'params': 'EgWKAQIgAWoKEAkQBRAKEAMQBA==',
              },
            )
            .timeout(const Duration(milliseconds: 3500));
        void findArtistId(dynamic node) {
          if (artistBrowseId != null) return;
          if (node is List) {
            for (final item in node) {
              findArtistId(item);
              if (artistBrowseId != null) return;
            }
            return;
          }
          if (node is! Map<String, dynamic>) return;
          final ep = node['browseEndpoint'];
          if (ep is Map<String, dynamic>) {
            final id = ep['browseId']?.toString() ?? '';
            if (id.startsWith('UC')) {
              artistBrowseId = id;
              return;
            }
          }
          for (final v in node.values) {
            if (v is Map<String, dynamic> || v is List) {
              findArtistId(v);
              if (artistBrowseId != null) return;
            }
          }
        }

        findArtistId(searchRes.data);
      }

      if (artistBrowseId == null) {
        return (
          browseId: null,
          albumBrowseIds: const <String>[],
          relatedArtists: const <String>[],
          tracks: const <Track>[],
        );
      }

      final browseRes = await _dio
          .post<Map<String, dynamic>>(
            _browseUrl,
            cancelToken: cancelToken,
            options: Options(
              headers: headers,
              sendTimeout: const Duration(milliseconds: 3500),
              receiveTimeout: const Duration(milliseconds: 3500),
            ),
            data: <String, dynamic>{
              'context': {'client': clientCtx},
              'browseId': artistBrowseId,
            },
          )
          .timeout(const Duration(milliseconds: 3500));

      final albumIds = <String>[];
      final seenAlbums = <String>{};
      final related = <String>[];
      final seenRelated = <String>{};
      final tracks = <Track>[];
      final seenTracks = <String>{};

      void walkArtist(dynamic node) {
        if (node is List) {
          for (final item in node) {
            walkArtist(item);
          }
          return;
        }
        if (node is! Map<String, dynamic>) return;

        final twoRow = node['musicTwoRowItemRenderer'];
        if (twoRow is Map<String, dynamic>) {
          final navEp =
              (twoRow['navigationEndpoint'] as Map<String, dynamic>?)?[
                  'browseEndpoint']
                  as Map<String, dynamic>?;
          final bId = navEp?['browseId']?.toString() ?? '';
          final runs =
              (twoRow['title'] as Map<String, dynamic>?)?['runs'] as List?;
          final title = runs
              ?.whereType<Map<String, dynamic>>()
              .map((r) => r['text']?.toString() ?? '')
              .join()
              .trim();
          if (bId.startsWith('MPREb_') && seenAlbums.add(bId)) {
            albumIds.add(bId);
          } else if (bId.startsWith('UC') &&
              title != null &&
              title.isNotEmpty &&
              seenRelated.add(title.toLowerCase())) {
            related.add(title);
          }
        }

        final item = node['musicResponsiveListItemRenderer'];
        if (item is Map<String, dynamic>) {
          final parsed = _parseListItemRenderer(item, allowsUgc: false);
          if (parsed != null && seenTracks.add(parsed.sourceId)) {
            tracks.add(parsed);
          }
        }

        for (final v in node.values) {
          if (v is Map<String, dynamic> || v is List) walkArtist(v);
        }
      }

      walkArtist(browseRes.data);
      return (
        browseId: artistBrowseId,
        albumBrowseIds: albumIds,
        relatedArtists: related,
        tracks: tracks,
      );
    } catch (_) {
      return (
        browseId: null,
        albumBrowseIds: const <String>[],
        relatedArtists: const <String>[],
        tracks: const <Track>[],
      );
    }
  }

  /// Discovery Paradise helper: fetches sonic rabbit-hole related tracks for [videoId].
  Future<List<Track>> fetchRelatedTracks(
    String videoId, {
    int limit = 20,
    CancelToken? cancelToken,
  }) async {
    final mix = await fetchRadioMix(
      videoId: videoId,
      cancelToken: cancelToken,
    );
    if (mix.tracks.length <= limit) return mix.tracks;
    return mix.tracks.take(limit).toList(growable: false);
  }

  static String _upgradeArtworkUrl(String url) {
    var normalized = url.trim();
    if (normalized.startsWith('//')) {
      normalized = 'https:$normalized';
    }
    if (normalized.contains('googleusercontent.com') ||
        normalized.contains('ggpht.com')) {
      normalized = normalized
          .replaceAll(RegExp(r'=w\d+-h\d+[^&\s]*'), '=w544-h544-l90-rj')
          .replaceAll(RegExp(r'=s\d+[^&\s]*'), '=s544-c');
    }
    return normalized;
  }
}

class _PlayerClientContext {
  const _PlayerClientContext({
    required this.clientId,
    required this.clientName,
    required this.clientVersion,
    required this.userAgent,
    required this.osName,
    required this.osVersion,
    this.androidSdkVersion,
    this.deviceMake,
    this.deviceModel,
    this.embedUrl,
  });

  final String clientId;
  final String clientName;
  final String clientVersion;
  final String userAgent;
  final String osName;
  final String osVersion;
  final int? androidSdkVersion;
  final String? deviceMake;
  final String? deviceModel;
  final String? embedUrl;
}

class _AdaptiveAudioFormat {
  const _AdaptiveAudioFormat({
    required this.itag,
    required this.url,
    required this.mimeType,
    required this.bitrate,
    this.contentLength = 0,
  });

  final int itag;
  final String url;
  final String mimeType;
  final int bitrate;
  final int contentLength;
}
