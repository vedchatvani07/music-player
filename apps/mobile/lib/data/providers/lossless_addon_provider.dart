import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';

import '../../core/constants/app_constants.dart';
import '../models/track.dart';
import 'audio_provider.dart';

class AddonManifest {
  const AddonManifest({
    required this.name,
    this.version,
    this.description,
  });

  final String name;
  final String? version;
  final String? description;
}

class _CachedAddonEntry {
  const _CachedAddonEntry({
    required this.stream,
    required this.expiresAt,
  });

  final ResolvedStream stream;
  final DateTime expiresAt;
}

/// Optional external Lossless Audio Source with Desktop contract parity:
/// - `/manifest.json` health check
/// - `/search?q=<cleanTitle primaryArtist>&quality=<LOSSLESS|HIGH>`
/// - `/stream/<id>` supporting both JSON stream payloads and direct/redirect audio streams
/// - 15-minute in-memory stream cache, strict 3000ms hard timeout, silent fallback.
class LosslessAddonProvider {
  LosslessAddonProvider({Dio? dio})
    : _dio =
          dio ??
          Dio(
            BaseOptions(
              connectTimeout: AppConstants.losslessAddonTimeout,
              receiveTimeout: AppConstants.losslessAddonTimeout,
              sendTimeout: AppConstants.losslessAddonTimeout,
            ),
          );

  static const Duration _streamCacheTtl = Duration(minutes: 15);
  static const Duration validationTimeout = Duration(milliseconds: 8000);
  static const Duration cooldownDuration = Duration(minutes: 5);
  static const int maxConsecutiveFailures = 2;

  final Dio _dio;
  final Map<String, _CachedAddonEntry> _streamCache = {};
  DateTime? _cooldownUntil;
  int _consecutiveFailures = 0;

  void clearCache() {
    _streamCache.clear();
    _cooldownUntil = null;
    _consecutiveFailures = 0;
  }

  /// Marks the external addon temporarily unavailable (5-minute cooldown)
  /// after upstream failures or timeouts.
  void markTemporarilyUnavailable({DateTime? now}) {
    _cooldownUntil = (now ?? DateTime.now()).add(cooldownDuration);
  }

  /// Records a failed/timed-out request; trips the 5-minute circuit breaker
  /// once [maxConsecutiveFailures] consecutive failures occur.
  void recordFailure({DateTime? now}) {
    _consecutiveFailures++;
    if (_consecutiveFailures >= maxConsecutiveFailures) {
      markTemporarilyUnavailable(now: now);
    }
  }

  void clearCooldown() {
    _cooldownUntil = null;
    _consecutiveFailures = 0;
  }

  @visibleForTesting
  int get consecutiveFailures => _consecutiveFailures;

  bool isOnCooldown({DateTime? now}) {
    final until = _cooldownUntil;
    if (until == null) return false;
    final current = now ?? DateTime.now();
    if (current.isBefore(until)) return true;
    _cooldownUntil = null;
    return false;
  }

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
    return trimmed.replaceAll(RegExp(r'/+$'), '');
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

  /// Validates `<baseUrl>/manifest.json` using [validationTimeout] (8000ms)
  /// so cold serverless functions succeed cleanly on manual Save & Check.
  Future<AddonManifest?> validateConnection(
    String rawBaseUrl, {
    CancelToken? cancelToken,
  }) async {
    final baseUrl = normalizeBaseUrl(rawBaseUrl);
    if (baseUrl == null) return null;

    try {
      final response = await _dio
          .get<dynamic>(
            '$baseUrl/manifest.json',
            cancelToken: cancelToken,
            options: Options(
              sendTimeout: validationTimeout,
              receiveTimeout: validationTimeout,
            ),
          )
          .timeout(validationTimeout);

      final data = _asMap(response.data);
      if (data == null) return null;
      final name = (data['name'] as String? ?? '').trim();
      final version = (data['version'] as String?)?.trim();
      if (name.isEmpty && (version == null || version.isEmpty)) {
        return null;
      }

      clearCooldown();
      return AddonManifest(
        name: name.isEmpty ? AppConstants.copyExternalAudioSource : name,
        version: version,
        description: (data['description'] as String?)?.trim(),
      );
    } catch (_) {
      return null;
    }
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
    if (isOnCooldown()) return null;
    if (cancelToken?.isCancelled ?? false) return null;

    final query = buildSearchQuery(track);
    if (query.isEmpty) return null;

    final qualityParam = quality == AudioQualityPreset.lossless
        ? 'LOSSLESS'
        : 'HIGH';
    final cacheKey = '$normalizedBase::$qualityParam::${query.toLowerCase()}';
    if (!forceRefresh) {
      final cached = _streamCache[cacheKey];
      if (cached != null && DateTime.now().isBefore(cached.expiresAt)) {
        return cached.stream;
      }
    }

    try {
      final searchResp = await _dio
          .get<dynamic>(
            '$normalizedBase/search',
            cancelToken: cancelToken,
            queryParameters: {'q': query, 'quality': qualityParam},
            options: Options(
              sendTimeout: AppConstants.losslessAddonTimeout,
              receiveTimeout: AppConstants.losslessAddonTimeout,
              validateStatus: (status) => status != null && status < 500,
            ),
          )
          .timeout(AppConstants.losslessAddonTimeout);

      final searchStatus = searchResp.statusCode ?? 0;
      if (searchStatus < 200 || searchStatus >= 300) {
        recordFailure();
        return null;
      }

      final candidates = _parseSearchResults(searchResp.data);
      if (candidates.isEmpty) return null;

      final matched =
          findBestTrackMatch(track, candidates, maxDurationDeltaMs: 8000) ??
          (candidates.every((c) => c.durationMs <= 0)
              ? candidates.first
              : null);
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
              sendTimeout: AppConstants.losslessAddonTimeout,
              receiveTimeout: AppConstants.losslessAddonTimeout,
              validateStatus: (status) => status != null && status < 500,
            ),
          )
          .timeout(AppConstants.losslessAddonTimeout);

      final streamStatus = streamResp.statusCode ?? 0;
      if (streamStatus < 200 || streamStatus >= 300) {
        await _drainSilently(streamResp.data);
        recordFailure();
        return null;
      }

      final contentType =
          streamResp.headers.value(Headers.contentTypeHeader)?.toLowerCase() ??
          '';

      String? streamUrl;
      var format = 'flac';
      var bitrateKbps = qualityParam == 'LOSSLESS' ? 1411 : 320;
      var headers = const <String, String>{};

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
          format =
              (streamMap['format'] as String? ?? 'flac').trim().toLowerCase();
          bitrateKbps =
              (streamMap['bitrateKbps'] as num? ?? streamMap['bitrate'] as num?)
                  ?.toInt() ??
              bitrateKbps;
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
        // Direct binary/redirect audio endpoint: cancel body drain immediately
        // and play directly from resolved URL without buffering bytes in RAM.
        await _drainSilently(streamResp.data);
        final realUri = streamResp.realUri.toString();
        streamUrl = realUri.isNotEmpty ? realUri : streamEndpoint;
        format = _inferFormatFromContentType(contentType);
      }

      if (streamUrl == null || streamUrl.isEmpty) {
        recordFailure();
        return null;
      }
      if (streamUrl.startsWith('/')) {
        streamUrl = '$normalizedBase$streamUrl';
      }

      clearCooldown();
      final resolved = ResolvedStream(
        uri: streamUrl,
        isLocal: false,
        format: format.isEmpty ? 'flac' : format,
        bitrateKbps: bitrateKbps,
        source: 'addon',
        headers: headers,
        resolvedFromTier: 'addon',
      );
      _streamCache[cacheKey] = _CachedAddonEntry(
        stream: resolved,
        expiresAt: DateTime.now().add(_streamCacheTtl),
      );
      return resolved;
    } catch (_) {
      recordFailure();
      // Hard silent fallback guarantee: never surface addon timeouts/errors to UI.
      return null;
    }
  }

  Future<String> _readStreamAsText(ResponseBody? body) async {
    if (body == null) return '';
    final builder = BytesBuilder(copy: false);
    // Cap JSON/text reads at 512 KB so unexpected binary responses never OOM.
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
