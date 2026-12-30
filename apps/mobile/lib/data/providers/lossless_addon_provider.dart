import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../core/constants/app_constants.dart';
import '../models/track.dart';
import 'audio_provider.dart';

class AddonManifest {
  const AddonManifest({
    required this.name,
    this.id,
    this.version,
    this.description,
    this.requiresBitchordAuth = false,
    this.errorNotice,
  });

  final String name;
  final String? id;
  final String? version;
  final String? description;
  final bool requiresBitchordAuth;
  final String? errorNotice;
}

/// One locally persisted user-configured lossless audio addon server.
@immutable
class LosslessAddonEntry {
  const LosslessAddonEntry({
    required this.id,
    required this.url,
    this.name = '',
    this.enabled = true,
    this.priority = 0,
    this.requiresBitchordAuth = false,
    this.lastNotice,
  });

  final String id;
  final String url;
  final String name;
  final bool enabled;
  final int priority;
  final bool requiresBitchordAuth;
  final String? lastNotice;

  LosslessAddonEntry copyWith({
    String? id,
    String? url,
    String? name,
    bool? enabled,
    int? priority,
    bool? requiresBitchordAuth,
    String? lastNotice,
    bool clearNotice = false,
  }) {
    return LosslessAddonEntry(
      id: id ?? this.id,
      url: url ?? this.url,
      name: name ?? this.name,
      enabled: enabled ?? this.enabled,
      priority: priority ?? this.priority,
      requiresBitchordAuth: requiresBitchordAuth ?? this.requiresBitchordAuth,
      lastNotice: clearNotice ? null : (lastNotice ?? this.lastNotice),
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    'id': id,
    'url': url,
    'name': name,
    'enabled': enabled,
    'priority': priority,
    'requiresBitchordAuth': requiresBitchordAuth,
    if (lastNotice != null) 'lastNotice': lastNotice,
  };

  factory LosslessAddonEntry.fromJson(Map<String, dynamic> json) {
    return LosslessAddonEntry(
      id: (json['id'] as String? ?? '').trim(),
      url: (json['url'] as String? ?? '').trim(),
      name: (json['name'] as String? ?? '').trim(),
      enabled: json['enabled'] != false,
      priority: (json['priority'] as num?)?.toInt() ?? 0,
      requiresBitchordAuth: json['requiresBitchordAuth'] == true,
      lastNotice: (json['lastNotice'] as String?)?.trim(),
    );
  }
}

class _CachedAddonEntry {
  const _CachedAddonEntry({
    required this.stream,
    required this.expiresAt,
  });

  final ResolvedStream stream;
  final DateTime expiresAt;
}

class _AddonInstanceState {
  DateTime? quietUntil;
  int backoffMs = 500;
  int consecutiveFailures = 0;
  bool requiresBitchordAuth = false;
  final Map<String, Future<dynamic>> inFlight = <String, Future<dynamic>>{};

  bool isQuiet({DateTime? now}) {
    final until = quietUntil;
    if (until == null) return false;
    final current = now ?? DateTime.now();
    if (current.isBefore(until)) return true;
    quietUntil = null;
    return false;
  }

  void recordRateLimit({int? retryAfterSeconds, DateTime? now}) {
    final current = now ?? DateTime.now();
    final stepMs = backoffMs.clamp(500, 8000);
    final delayMs = retryAfterSeconds != null && retryAfterSeconds > 0
        ? (retryAfterSeconds * 1000).clamp(stepMs, 30000)
        : stepMs;
    quietUntil = current.add(Duration(milliseconds: delayMs));
    backoffMs = (stepMs * 2).clamp(500, 8000);
  }

  void resetSuccess() {
    quietUntil = null;
    backoffMs = 500;
    consecutiveFailures = 0;
  }
}

/// Multi-URL BitChord/BeatBoss-compatible external Lossless Addon Manager:
/// - Persists multiple custom HTTP addon URLs locally in `SharedPreferences`
///   (preserving path prefixes/tokens such as `/s1`)
/// - Auto-populates manifest names + health checks `/manifest.json`
/// - Detects `bitchordAuth` / `HTTP 401 WWW-Authenticate: BitChord`
/// - Per-instance shared `HTTP 429` quiet window (`500ms -> 8s` backoff) +
///   in-flight request coalescing + `45s` call timeout
/// - Strict ISRC / normalized title + lead artist + duration matching
///   rejecting live/remix/instrumental mismatches
class LosslessAddonProvider {
  LosslessAddonProvider({
    Dio? dio,
    Future<SharedPreferences> Function()? prefsFactory,
    DateTime Function()? clock,
  }) : _hasExplicitDio = dio != null,
       _dio =
           dio ??
           Dio(
             BaseOptions(
               connectTimeout: const Duration(seconds: 8),
               receiveTimeout: AppConstants.losslessAddonCallTimeout,
               sendTimeout: const Duration(seconds: 8),
             ),
           ),
       _prefsFactory = prefsFactory ?? SharedPreferences.getInstance,
       _clock = clock ?? DateTime.now;

  static const String prefsKeyAddons = 'melo_lossless_addons_v1';
  static const String bitchordAuthNotice =
      'Requires official BitChord client attestation — not compatible';
  static const Duration _streamCacheTtl = Duration(minutes: 15);
  static const Duration validationTimeout = Duration(seconds: 12);
  static const Duration callTimeout = Duration(seconds: 45);
  static const Duration cooldownDuration = Duration(seconds: 45);
  static const int maxConsecutiveFailures = 2;

  static final RegExp _versionMismatchRegex = RegExp(
    r'\b(live|remix|instrumental|karaoke|slowed|reverb|sped\s*up|acoustic|unplugged)\b',
    caseSensitive: false,
  );

  final bool _hasExplicitDio;
  Dio _dio;
  final Future<SharedPreferences> Function() _prefsFactory;
  final DateTime Function() _clock;
  final Map<String, _CachedAddonEntry> _streamCache = {};
  final Map<String, _AddonInstanceState> _instanceStates = {};

  DateTime? _cooldownUntil;
  int _consecutiveFailures = 0;

  _AddonInstanceState _stateFor(String normalizedBase) =>
      _instanceStates.putIfAbsent(normalizedBase, _AddonInstanceState.new);

  /// Drops dead keep-alive sockets and evicts all cached stream URLs.
  void resetNetworkTransport() {
    if (!_hasExplicitDio) {
      try {
        _dio.close(force: true);
      } catch (_) {}
      _dio = Dio(
        BaseOptions(
          connectTimeout: const Duration(seconds: 8),
          receiveTimeout: AppConstants.losslessAddonCallTimeout,
          sendTimeout: const Duration(seconds: 8),
        ),
      );
    }
    clearCache();
  }

  void clearCache() {
    _streamCache.clear();
    _instanceStates.clear();
    _cooldownUntil = null;
    _consecutiveFailures = 0;
  }

  /// Marks the external addon tier temporarily unavailable (`45s` cooldown)
  /// after upstream failures or timeouts.
  void markTemporarilyUnavailable({DateTime? now}) {
    _cooldownUntil = (now ?? _clock()).add(cooldownDuration);
  }

  void recordFailure({DateTime? now}) {
    _consecutiveFailures++;
    if (_consecutiveFailures >= maxConsecutiveFailures) {
      markTemporarilyUnavailable(now: now);
    }
  }

  void clearCooldown() {
    _cooldownUntil = null;
    _consecutiveFailures = 0;
    for (final state in _instanceStates.values) {
      state.resetSuccess();
    }
  }

  @visibleForTesting
  int get consecutiveFailures => _consecutiveFailures;

  bool isOnCooldown({DateTime? now}) {
    final until = _cooldownUntil;
    if (until == null) return false;
    final current = now ?? _clock();
    if (current.isBefore(until)) return true;
    _cooldownUntil = null;
    return false;
  }

  /// Normalizes base URL while strictly preserving path prefixes/tokens (e.g.
  /// `https://host.example/s1/` -> `https://host.example/s1`), stripping only
  /// an explicit `/manifest.json` suffix and trailing slashes.
  static String? normalizeBaseUrl(String? raw) {
    final trimmed = raw?.trim() ?? '';
    if (trimmed.isEmpty) return null;
    if (!trimmed.startsWith('http://') && !trimmed.startsWith('https://')) {
      return null;
    }
    final uri = Uri.tryParse(trimmed);
    if (uri == null || uri.host.isEmpty) {
      return null;
    }
    var cleaned = trimmed.replaceAll(RegExp(r'/+$'), '');
    if (cleaned.toLowerCase().endsWith('/manifest.json')) {
      cleaned = cleaned.substring(0, cleaned.length - '/manifest.json'.length);
      cleaned = cleaned.replaceAll(RegExp(r'/+$'), '');
    }
    return cleaned.isEmpty ? null : cleaned;
  }

  /// Whether the multi-URL addon list key has been initialized in prefs.
  Future<bool> hasPersistedAddonList() async {
    try {
      final prefs = await _prefsFactory();
      return prefs.containsKey(prefsKeyAddons);
    } catch (_) {
      return false;
    }
  }

  /// Loads locally persisted multi-URL addons sorted by `priority` ascending.
  Future<List<LosslessAddonEntry>> loadAddons() async {
    try {
      final prefs = await _prefsFactory();
      final raw = prefs.getString(prefsKeyAddons);
      if (raw == null || raw.trim().isEmpty) return const [];
      final decoded = jsonDecode(raw);
      if (decoded is! List) return const [];
      final entries = <LosslessAddonEntry>[];
      for (final item in decoded) {
        if (item is! Map) continue;
        final parsed = LosslessAddonEntry.fromJson(item.cast<String, dynamic>());
        if (normalizeBaseUrl(parsed.url) == null) continue;
        entries.add(parsed);
      }
      entries.sort((a, b) => a.priority.compareTo(b.priority));
      return List<LosslessAddonEntry>.unmodifiable([
        for (var i = 0; i < entries.length; i++) entries[i].copyWith(priority: i),
      ]);
    } catch (_) {
      return const [];
    }
  }

  Future<void> saveAddons(List<LosslessAddonEntry> entries) async {
    final normalized = <LosslessAddonEntry>[
      for (var i = 0; i < entries.length; i++)
        if (normalizeBaseUrl(entries[i].url) != null)
          entries[i].copyWith(
            url: normalizeBaseUrl(entries[i].url)!,
            priority: i,
          ),
    ];
    try {
      final prefs = await _prefsFactory();
      await prefs.setString(
        prefsKeyAddons,
        jsonEncode([for (final e in normalized) e.toJson()]),
      );
    } catch (_) {}
  }

  /// Migrates an explicitly saved legacy single addon URL once when the
  /// multi-addon list has not been initialized yet.
  Future<List<LosslessAddonEntry>> loadAddonsWithLegacyMigration({
    String? legacySavedUrl,
  }) async {
    try {
      final prefs = await _prefsFactory();
      if (prefs.containsKey(prefsKeyAddons)) {
        return await loadAddons();
      }
      final cleanLegacy = normalizeBaseUrl(legacySavedUrl);
      if (cleanLegacy != null &&
          cleanLegacy != AppConstants.defaultExternalAddonUrl) {
        final migrated = <LosslessAddonEntry>[
          LosslessAddonEntry(
            id: 'addon_migrated_1',
            url: cleanLegacy,
            name: Uri.tryParse(cleanLegacy)?.host ?? 'Custom Addon',
            enabled: true,
            priority: 0,
          ),
        ];
        await saveAddons(migrated);
        return migrated;
      }
      return const [];
    } catch (_) {
      return const [];
    }
  }

  /// Builds Desktop-matched search query: strips `[...]` suffixes from title
  /// and takes primary artist before `,`, `&`, or `/`.
  static String buildSearchQuery(Track track) {
    final cleanTitle = track.title
        .replaceAll(RegExp(r'\s*\[[^\]]*\]'), '')
        .trim();
    final primaryArtist = track.artist.split(RegExp(r'[,&/]')).first.trim();
    return '$cleanTitle $primaryArtist'.trim();
  }

  Future<T> _coalesce<T>(
    _AddonInstanceState state,
    String key,
    Future<T> Function() run,
  ) {
    final existing = state.inFlight[key];
    if (existing != null) {
      return existing as Future<T>;
    }
    final future = run().whenComplete(() {
      state.inFlight.remove(key);
    });
    state.inFlight[key] = future;
    return future;
  }

  bool _isBitchordUnauthorized(int status, Headers headers) {
    if (status != 401) return false;
    final authHeader =
        headers.value('www-authenticate')?.toLowerCase() ?? '';
    return authHeader.contains('bitchord');
  }

  void _handleHttpStatus(
    _AddonInstanceState state,
    int status,
    Headers headers,
  ) {
    if (_isBitchordUnauthorized(status, headers)) {
      state.requiresBitchordAuth = true;
      return;
    }
    if (status == 429) {
      final retrySec = int.tryParse(headers.value('retry-after') ?? '');
      state.recordRateLimit(retryAfterSeconds: retrySec, now: _clock());
    }
  }

  /// Validates `<baseUrl>/manifest.json` using [validationTimeout] while
  /// preserving any URL path prefix and detecting `bitchordAuth`.
  Future<AddonManifest?> validateConnection(
    String rawBaseUrl, {
    CancelToken? cancelToken,
  }) async {
    final baseUrl = normalizeBaseUrl(rawBaseUrl);
    if (baseUrl == null) return null;
    final state = _stateFor(baseUrl);
    if (state.isQuiet(now: _clock())) return null;

    return _coalesce<AddonManifest?>(state, 'manifest', () async {
      try {
        final response = await _dio
            .get<dynamic>(
              '$baseUrl/manifest.json',
              cancelToken: cancelToken,
              options: Options(
                sendTimeout: validationTimeout,
                receiveTimeout: validationTimeout,
                validateStatus: (s) => s != null && s < 500,
              ),
            )
            .timeout(validationTimeout);

        final status = response.statusCode ?? 0;
        _handleHttpStatus(state, status, response.headers);

        if (_isBitchordUnauthorized(status, response.headers)) {
          return const AddonManifest(
            name: 'BitChord Attested Addon',
            requiresBitchordAuth: true,
            errorNotice: bitchordAuthNotice,
          );
        }
        if (status < 200 || status >= 300) {
          return null;
        }

        final data = _asMap(response.data);
        if (data == null) return null;
        final name = (data['name'] as String? ?? '').trim();
        final id = (data['id'] as String?)?.trim();
        final version = (data['version'] as String?)?.trim();
        final requiresAuth =
            data['bitchordAuth'] == true || data['authRequired'] == true;
        if (requiresAuth) {
          state.requiresBitchordAuth = true;
          return AddonManifest(
            name: name.isEmpty ? 'BitChord Attested Addon' : name,
            id: id,
            version: version,
            description: (data['description'] as String?)?.trim(),
            requiresBitchordAuth: true,
            errorNotice: bitchordAuthNotice,
          );
        }

        if (name.isEmpty && (version == null || version.isEmpty)) {
          return null;
        }

        state.resetSuccess();
        clearCooldown();
        return AddonManifest(
          name: name.isEmpty ? AppConstants.copyExternalAudioSource : name,
          id: id,
          version: version,
          description: (data['description'] as String?)?.trim(),
        );
      } catch (_) {
        return null;
      }
    });
  }

  /// Resolves [track] across all enabled user-configured addons ordered by priority.
  Future<ResolvedStream?> resolveAcrossAddons(
    Track track, {
    required AudioQualityPreset quality,
    bool forceRefresh = false,
    CancelToken? cancelToken,
  }) async {
    final addons = await loadAddons();
    if (addons.isEmpty) return null;
    for (final addon in addons) {
      if (!addon.enabled || addon.requiresBitchordAuth) continue;
      if (cancelToken?.isCancelled ?? false) return null;
      final hit = await resolveTrack(
        track,
        baseUrl: addon.url,
        quality: quality,
        forceRefresh: forceRefresh,
        cancelToken: cancelToken,
      );
      if (hit != null) return hit;
    }
    return null;
  }

  /// Queries `<baseUrl>/search?q=...&quality=<LOSSLESS|HIGH>` then `<baseUrl>/stream/<id>`.
  Future<ResolvedStream?> resolveTrack(
    Track track, {
    required String baseUrl,
    AudioQualityPreset quality = AudioQualityPreset.lossless,
    bool forceRefresh = false,
    CancelToken? cancelToken,
  }) async {
    final normalizedBase = normalizeBaseUrl(baseUrl);
    if (normalizedBase == null) return null;
    if (isOnCooldown(now: _clock())) return null;
    final state = _stateFor(normalizedBase);
    if (state.requiresBitchordAuth || state.isQuiet(now: _clock())) {
      return null;
    }
    if (cancelToken?.isCancelled ?? false) return null;

    final query = buildSearchQuery(track);
    if (query.isEmpty) return null;

    final qualityParam = quality == AudioQualityPreset.lossless
        ? 'LOSSLESS'
        : 'HIGH';
    final cacheKey = '$normalizedBase::$qualityParam::${query.toLowerCase()}';
    if (!forceRefresh) {
      final cached = _streamCache[cacheKey];
      if (cached != null && _clock().isBefore(cached.expiresAt)) {
        return cached.stream;
      }
    }

    return _coalesce<ResolvedStream?>(state, 'resolve::$cacheKey', () async {
      if (state.requiresBitchordAuth || state.isQuiet(now: _clock())) {
        return null;
      }
      try {
        final searchParams = <String, dynamic>{
          'q': query,
          'quality': qualityParam,
          if (track.isrc != null && track.isrc!.trim().isNotEmpty)
            'isrc': track.isrc!.trim(),
        };
        final searchResp = await _dio
            .get<dynamic>(
              '$normalizedBase/search',
              cancelToken: cancelToken,
              queryParameters: searchParams,
              options: Options(
                sendTimeout: const Duration(seconds: 10),
                receiveTimeout: callTimeout,
                validateStatus: (status) => status != null && status < 500,
              ),
            )
            .timeout(callTimeout);

        final searchStatus = searchResp.statusCode ?? 0;
        _handleHttpStatus(state, searchStatus, searchResp.headers);
        if (state.requiresBitchordAuth || state.isQuiet(now: _clock())) {
          return null;
        }
        if (searchStatus < 200 || searchStatus >= 300) {
          recordFailure(now: _clock());
          return null;
        }

        final candidates = _parseSearchResults(searchResp.data);
        if (candidates.isEmpty) return null;

        final matched = _selectBestMatch(track, candidates);
        if (matched == null || matched.sourceId.isEmpty) return null;
        if (cancelToken?.isCancelled ?? false) return null;

        final encodedId = Uri.encodeComponent(matched.sourceId);
        final streamEndpoint = '$normalizedBase/stream/$encodedId';
        final streamResp = await _dio
            .get<ResponseBody>(
              streamEndpoint,
              cancelToken: cancelToken,
              options: Options(
                responseType: ResponseType.stream,
                sendTimeout: const Duration(seconds: 10),
                receiveTimeout: callTimeout,
                validateStatus: (status) => status != null && status < 500,
              ),
            )
            .timeout(callTimeout);

        final streamStatus = streamResp.statusCode ?? 0;
        _handleHttpStatus(state, streamStatus, streamResp.headers);
        if (streamStatus < 200 || streamStatus >= 300) {
          await _drainSilently(streamResp.data);
          if (streamStatus != 429 && !state.requiresBitchordAuth) {
            recordFailure(now: _clock());
          }
          return null;
        }

        final contentType =
            streamResp.headers.value(Headers.contentTypeHeader)?.toLowerCase() ??
            '';

        String? streamUrl;
        var format = 'flac';
        var claimedFormat = 'flac';
        var bitrateKbps = qualityParam == 'LOSSLESS' ? 1411 : 320;
        var headers = const <String, String>{};
        int? sampleRateHz;
        int? bitDepth;
        int? channels;

        if (contentType.contains('application/json') ||
            contentType.contains('text/plain') ||
            contentType.isEmpty) {
          final rawText = await _readStreamAsText(streamResp.data);
          final streamMap = _asMap(rawText);
          if (streamMap != null) {
            streamUrl =
                (streamMap['url'] as String? ??
                        streamMap['streamUrl'] as String? ??
                        streamMap['stream'] as String? ??
                        '')
                    .trim();
            final rawFmt = (streamMap['format'] as String? ?? 'flac')
                .trim()
                .toLowerCase();
            format = rawFmt.isEmpty ? 'flac' : rawFmt;
            claimedFormat =
                (streamMap['mimeType'] as String?)?.toLowerCase().contains('flac') ==
                        true
                    ? 'flac'
                    : format;
            bitrateKbps =
                (streamMap['bitrateKbps'] as num? ?? streamMap['bitrate'] as num?)
                    ?.toInt() ??
                bitrateKbps;
            sampleRateHz = (streamMap['sampleRateHz'] as num? ??
                    streamMap['sampleRate'] as num?)
                ?.toInt();
            bitDepth = (streamMap['bitDepth'] as num?)?.toInt();
            channels = (streamMap['channels'] as num?)?.toInt();
            final rawHeaders = streamMap['headers'];
            if (rawHeaders is Map) {
              headers = rawHeaders.map(
                (k, v) => MapEntry(k.toString(), v.toString()),
              );
            }
          } else {
            final trimmed = rawText.trim();
            if (trimmed.startsWith('http://') ||
                trimmed.startsWith('https://')) {
              streamUrl = trimmed;
            }
          }
        } else {
          await _drainSilently(streamResp.data);
          final realUri = streamResp.realUri.toString();
          streamUrl = realUri.isNotEmpty ? realUri : streamEndpoint;
          format = _inferFormatFromContentType(contentType);
          claimedFormat = format;
        }

        if (streamUrl == null || streamUrl.isEmpty) {
          recordFailure(now: _clock());
          return null;
        }
        if (streamUrl.startsWith('/')) {
          streamUrl = '$normalizedBase$streamUrl';
        }

        state.resetSuccess();
        clearCooldown();
        final resolved = ResolvedStream(
          uri: streamUrl,
          isLocal: false,
          format: format,
          bitrateKbps: bitrateKbps,
          source: 'addon',
          headers: headers,
          resolvedFromTier: 'addon',
          claimedFormat: claimedFormat,
          claimedBitrateKbps: bitrateKbps,
          sampleRateHz: sampleRateHz,
          bitDepth: bitDepth,
          channels: channels,
        );
        _streamCache[cacheKey] = _CachedAddonEntry(
          stream: resolved,
          expiresAt: _clock().add(_streamCacheTtl),
        );
        return resolved;
      } catch (_) {
        recordFailure(now: _clock());
        return null;
      }
    });
  }

  Track? _selectBestMatch(Track target, List<Track> candidates) {
    final cleanTargetIsrc = target.isrc?.trim().toUpperCase();
    final filtered = candidates
        .where((cand) => !_hasVersionMismatch(target.title, cand.title))
        .toList(growable: false);
    final pool = filtered.isNotEmpty ? filtered : candidates;

    if (cleanTargetIsrc != null && cleanTargetIsrc.isNotEmpty) {
      for (final cand in pool) {
        if (cand.isrc?.trim().toUpperCase() == cleanTargetIsrc) {
          return cand;
        }
      }
    }

    return findBestTrackMatch(target, pool, maxDurationDeltaMs: 8000) ??
        (pool.every((c) => c.durationMs <= 0) ? pool.first : null);
  }

  bool _hasVersionMismatch(String targetTitle, String candidateTitle) {
    final targetFlags = _versionMismatchRegex
        .allMatches(targetTitle.toLowerCase())
        .map((m) => m.group(1)!.replaceAll(RegExp(r'\s+'), ''))
        .toSet();
    final candFlags = _versionMismatchRegex
        .allMatches(candidateTitle.toLowerCase())
        .map((m) => m.group(1)!.replaceAll(RegExp(r'\s+'), ''))
        .toSet();
    for (final flag in candFlags) {
      if (!targetFlags.contains(flag)) {
        return true;
      }
    }
    return false;
  }

  Future<String> _readStreamAsText(ResponseBody? body) async {
    if (body == null) return '';
    final builder = BytesBuilder(copy: false);
    const maxBytes = 512 * 1024;
    await for (final chunk in body.stream) {
      if (builder.length + chunk.length > maxBytes) {
        break;
      }
      builder.add(chunk);
    }
    return utf8.decode(builder.toBytes(), allowMalformed: true);
  }

  Future<void> _drainSilently(ResponseBody? body) async {
    if (body == null) return;
    try {
      final sub = body.stream.listen((_) {});
      await sub.cancel();
    } catch (_) {}
  }

  String _inferFormatFromContentType(String contentType) {
    if (contentType.contains('flac')) return 'flac';
    if (contentType.contains('mpeg') || contentType.contains('mp3')) {
      return 'mp3';
    }
    if (contentType.contains('mp4') || contentType.contains('aac')) {
      return 'm4a';
    }
    if (contentType.contains('opus') || contentType.contains('ogg')) {
      return 'opus';
    }
    return 'flac';
  }

  List<Track> _parseSearchResults(dynamic payload) {
    List<dynamic> list;
    if (payload is List) {
      list = payload;
    } else {
      final map = _asMap(payload);
      if (map == null) return const [];
      final nested =
          (map['results'] as List<dynamic>?) ??
          (map['tracks'] as List<dynamic>?) ??
          (map['data'] as List<dynamic>?);
      if (nested != null) {
        list = nested;
      } else if (map['id'] != null || map['trackId'] != null) {
        list = [map];
      } else {
        list = const [];
      }
    }

    final tracks = <Track>[];
    for (final item in list) {
      final m = _asMap(item);
      if (m == null) continue;
      final id = '${m['id'] ?? m['trackId'] ?? ''}'.trim();
      final title = (m['title'] as String? ?? '').trim();
      final artist = (m['artist'] as String? ?? '').trim();
      if (id.isEmpty || title.isEmpty) continue;

      final durationMs =
          (m['durationMs'] as num?)?.toInt() ??
          (((m['duration'] as num?)?.toInt() ?? 0) * 1000);

      tracks.add(
        Track(
          id: 'addon:$id',
          title: title,
          artist: artist.isEmpty ? 'Unknown Artist' : artist,
          album: (m['album'] as String?)?.trim(),
          durationMs: durationMs,
          artworkUrl:
              (m['artworkUrl'] as String? ?? m['thumbnail'] as String?)?.trim(),
          source: 'addon',
          sourceId: id,
          isrc: (m['isrc'] as String?)?.trim(),
        ),
      );
    }
    return tracks;
  }

  Map<String, dynamic>? _asMap(dynamic value) {
    if (value is Map<String, dynamic>) return value;
    if (value is Map) return value.cast<String, dynamic>();
    if (value is String && value.trim().isNotEmpty) {
      try {
        final decoded = jsonDecode(value);
        if (decoded is Map<String, dynamic>) return decoded;
        if (decoded is Map) return decoded.cast<String, dynamic>();
      } catch (_) {
        return null;
      }
    }
    return null;
  }
}
