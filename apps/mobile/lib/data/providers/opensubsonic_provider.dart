import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:pointycastle/digests/md5.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/track.dart';
import 'audio_provider.dart';

/// Persisted OpenSubsonic server configuration (Navidrome, Jellyfin, hifi).
class OpenSubsonicConfig {
  const OpenSubsonicConfig({
    this.primaryUrl = '',
    this.alternateUrl = '',
    this.username = '',
    this.password = '',
    this.enabled = false,
  });

  final String primaryUrl;
  final String alternateUrl;
  final String username;
  final String password;
  final bool enabled;

  bool get isConfigured =>
      enabled &&
      normalizeServerUrl(primaryUrl) != null &&
      username.trim().isNotEmpty &&
      password.isNotEmpty;

  static String? normalizeServerUrl(String? raw) {
    final clean = (raw ?? '').trim();
    if (clean.isEmpty) return null;
    if (!clean.startsWith('http://') && !clean.startsWith('https://')) {
      return null;
    }
    final uri = Uri.tryParse(clean);
    if (uri == null || uri.host.isEmpty) return null;
    return clean.replaceAll(RegExp(r'/+$'), '');
  }

  List<String> get orderedServerUrls {
    final urls = <String>[];
    final p = normalizeServerUrl(primaryUrl);
    final a = normalizeServerUrl(alternateUrl);
    if (p != null) urls.add(p);
    if (a != null && a != p) urls.add(a);
    return urls;
  }

  OpenSubsonicConfig copyWith({
    String? primaryUrl,
    String? alternateUrl,
    String? username,
    String? password,
    bool? enabled,
  }) {
    return OpenSubsonicConfig(
      primaryUrl: primaryUrl ?? this.primaryUrl,
      alternateUrl: alternateUrl ?? this.alternateUrl,
      username: username ?? this.username,
      password: password ?? this.password,
      enabled: enabled ?? this.enabled,
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    'primaryUrl': primaryUrl,
    'alternateUrl': alternateUrl,
    'username': username,
    'password': password,
    'enabled': enabled,
  };

  factory OpenSubsonicConfig.fromJson(Map<String, dynamic> json) {
    return OpenSubsonicConfig(
      primaryUrl: (json['primaryUrl'] as String? ?? '').trim(),
      alternateUrl: (json['alternateUrl'] as String? ?? '').trim(),
      username: (json['username'] as String? ?? '').trim(),
      password: json['password'] as String? ?? '',
      enabled: json['enabled'] == true,
    );
  }
}

class OpenSubsonicTestResult {
  const OpenSubsonicTestResult({
    required this.ok,
    this.connectedUrl,
    this.serverVersion,
    this.type,
    this.error,
  });

  final bool ok;
  final String? connectedUrl;
  final String? serverVersion;
  final String? type;
  final String? error;
}

/// Clean-room OpenSubsonic client supporting Navidrome, Jellyfin, and `hifi`
/// personal servers:
/// - Primary + Alternate server URL automatic failover (LAN IP <-> Tailscale)
/// - Live URL editing without clearing credentials
/// - Standard Subsonic salted MD5 auth (`t=md5(password+salt)&s=salt&v=1.16.1&c=MELO&f=json`)
/// - Raw original file default (`format=raw`) on downloads to prevent broken transcode streams
class OpenSubsonicProvider implements AudioSourceProvider {
  OpenSubsonicProvider({
    Dio? dio,
    Future<SharedPreferences> Function()? prefsFactory,
  }) : _dio =
           dio ??
           Dio(
             BaseOptions(
               connectTimeout: const Duration(seconds: 6),
               receiveTimeout: const Duration(seconds: 12),
               sendTimeout: const Duration(seconds: 6),
             ),
           ),
       _prefsFactory = prefsFactory ?? SharedPreferences.getInstance;

  static const String prefsKey = 'melo_opensubsonic_config_v1';
  static const String apiVersion = '1.16.1';
  static const String clientName = 'MELO';
  static const Duration _pingTimeout = Duration(seconds: 5);
  static const Duration _requestTimeout = Duration(seconds: 8);

  final Dio _dio;
  final Future<SharedPreferences> Function() _prefsFactory;
  final math.Random _rng = math.Random();
  String? _lastReachableUrl;

  @override
  String get sourceKey => 'opensubsonic';

  Future<OpenSubsonicConfig> loadConfig() async {
    try {
      final prefs = await _prefsFactory();
      final raw = prefs.getString(prefsKey);
      if (raw == null || raw.trim().isEmpty) {
        return const OpenSubsonicConfig();
      }
      final decoded = jsonDecode(raw);
      if (decoded is Map) {
        return OpenSubsonicConfig.fromJson(decoded.cast<String, dynamic>());
      }
    } catch (_) {}
    return const OpenSubsonicConfig();
  }

  Future<void> saveConfig(OpenSubsonicConfig config) async {
    _lastReachableUrl = null;
    try {
      final prefs = await _prefsFactory();
      await prefs.setString(prefsKey, jsonEncode(config.toJson()));
    } catch (_) {}
  }

  /// Computes Subsonic salted MD5 authentication parameters (`t`, `s`, `v`, `c`, `f`).
  Map<String, String> buildAuthParams(OpenSubsonicConfig config) {
    final salt = List<int>.generate(8, (_) => _rng.nextInt(256))
        .map((b) => b.toRadixString(16).padLeft(2, '0'))
        .join();
    final digestBytes = MD5Digest().process(
      Uint8List.fromList(utf8.encode('${config.password}$salt')),
    );
    final tokenHex = digestBytes
        .map((b) => b.toRadixString(16).padLeft(2, '0'))
        .join();
    return <String, String>{
      'u': config.username.trim(),
      't': tokenHex,
      's': salt,
      'v': apiVersion,
      'c': clientName,
      'f': 'json',
    };
  }

  List<String> _candidateUrls(OpenSubsonicConfig config) {
    final urls = config.orderedServerUrls;
    final sticky = _lastReachableUrl;
    if (sticky == null || !urls.contains(sticky)) return urls;
    return <String>[sticky, ...urls.where((u) => u != sticky)];
  }

  Future<OpenSubsonicTestResult> testConnection([
    OpenSubsonicConfig? overrideConfig,
  ]) async {
    final config = overrideConfig ?? await loadConfig();
    final urls = config.orderedServerUrls;
    if (urls.isEmpty || config.username.trim().isEmpty || config.password.isEmpty) {
      return const OpenSubsonicTestResult(
        ok: false,
        error: 'Enter server address, username, and password.',
      );
    }

    String? lastError;
    for (final base in urls) {
      try {
        final resp = await _dio
            .get<dynamic>(
              '$base/rest/ping.view',
              queryParameters: buildAuthParams(config),
              options: Options(
                sendTimeout: _pingTimeout,
                receiveTimeout: _pingTimeout,
                validateStatus: (s) => s != null && s < 500,
              ),
            )
            .timeout(_pingTimeout);

        final map = _asSubsonicEnvelope(resp.data);
        if (map == null) {
          lastError = 'Invalid server response ($base)';
          continue;
        }
        if (map['status'] == 'ok') {
          _lastReachableUrl = base;
          return OpenSubsonicTestResult(
            ok: true,
            connectedUrl: base,
            serverVersion: (map['serverVersion'] ?? map['version'])?.toString(),
            type: map['type']?.toString(),
          );
        }
        final err = map['error'] as Map?;
        lastError =
            err?['message']?.toString() ?? 'Authentication or server error';
      } catch (e) {
        lastError = 'Unreachable ($base)';
      }
    }

    return OpenSubsonicTestResult(
      ok: false,
      error: lastError ?? 'Could not connect to server.',
    );
  }

  @override
  Future<List<Track>> search(
    String query, {
    int limit = 15,
    CancelToken? cancelToken,
  }) async {
    final config = await loadConfig();
    if (!config.isConfigured) return const [];
    final clean = query.trim();
    if (clean.isEmpty) return const [];

    for (final base in _candidateUrls(config)) {
      if (cancelToken?.isCancelled ?? false) return const [];
      try {
        final params = <String, dynamic>{
          ...buildAuthParams(config),
          'query': clean,
          'songCount': limit,
          'artistCount': 0,
          'albumCount': 0,
        };
        final resp = await _dio
            .get<dynamic>(
              '$base/rest/search3.view',
              queryParameters: params,
              cancelToken: cancelToken,
              options: Options(
                sendTimeout: _requestTimeout,
                receiveTimeout: _requestTimeout,
                validateStatus: (s) => s != null && s < 500,
              ),
            )
            .timeout(_requestTimeout);
        final sub = _asSubsonicEnvelope(resp.data);
        if (sub == null || sub['status'] != 'ok') continue;
        _lastReachableUrl = base;
        final searchResult3 = sub['searchResult3'];
        if (searchResult3 is! Map) continue;
        final rawSongs = searchResult3['song'];
        if (rawSongs is! List) return const [];

        final out = <Track>[];
        for (final item in rawSongs) {
          if (item is! Map) continue;
          final m = item.cast<String, dynamic>();
          final id = '${m['id'] ?? ''}'.trim();
          final title = (m['title'] as String? ?? '').trim();
          if (id.isEmpty || title.isEmpty) continue;
          final artist = (m['artist'] as String? ?? 'Unknown Artist').trim();
          final durationSec = (m['duration'] as num?)?.toInt() ?? 0;
          final coverId = (m['coverArt'] ?? '').toString().trim();
          String? coverUrl;
          if (coverId.isNotEmpty) {
            final artUri = Uri.parse('$base/rest/getCoverArt.view').replace(
              queryParameters: <String, String>{
                ...buildAuthParams(config),
                'id': coverId,
                'size': '600',
              },
            );
            coverUrl = artUri.toString();
          }
          out.add(
            Track(
              id: 'opensubsonic:$id',
              title: title,
              artist: artist.isEmpty ? 'Unknown Artist' : artist,
              album: (m['album'] as String?)?.trim(),
              durationMs: durationSec > 0 ? durationSec * 1000 : 0,
              artworkUrl: coverUrl,
              source: 'opensubsonic',
              sourceId: id,
            ),
          );
        }
        return out;
      } catch (_) {}
    }
    return const [];
  }

  /// Resolves a direct stream URL with salted Subsonic auth parameters.
  /// Defaults to `format=raw` when [forDownload] is true or [quality] is lossless.
  @override
  Future<ResolvedStream?> resolveStream(
    Track track, {
    required AudioQualityPreset quality,
    CancelToken? cancelToken,
    bool forDownload = false,
  }) async {
    final config = await loadConfig();
    if (!config.isConfigured) return null;

    var songId = track.source == 'opensubsonic' ? track.sourceId.trim() : '';
    var claimedFormat = 'flac';
    var claimedBitrate = 1411;

    if (songId.isEmpty) {
      final cleanQuery = buildCleanSearchQuery(track);
      if (cleanQuery.isEmpty) return null;
      final candidates = await search(
        cleanQuery,
        limit: 10,
        cancelToken: cancelToken,
      );
      final best = findBestTrackMatch(track, candidates, maxDurationDeltaMs: 8000);
      if (best == null || best.sourceId.isEmpty) return null;
      songId = best.sourceId;
    }

    final urls = _candidateUrls(config);
    for (final base in urls) {
      if (cancelToken?.isCancelled ?? false) return null;
      // Optional song info lookup to read suffix/bitrate/samplingRate if supported.
      try {
        final infoResp = await _dio
            .get<dynamic>(
              '$base/rest/getSong.view',
              queryParameters: <String, String>{
                ...buildAuthParams(config),
                'id': songId,
              },
              cancelToken: cancelToken,
              options: Options(
                sendTimeout: _pingTimeout,
                receiveTimeout: _pingTimeout,
                validateStatus: (s) => s != null && s < 500,
              ),
            )
            .timeout(_pingTimeout);
        final sub = _asSubsonicEnvelope(infoResp.data);
        if (sub == null || sub['status'] != 'ok') continue;
        _lastReachableUrl = base;
        final song = (sub['song'] as Map?)?.cast<String, dynamic>();
        if (song != null) {
          final suffix = (song['suffix'] as String? ?? '').trim().toLowerCase();
          if (suffix.isNotEmpty) claimedFormat = suffix;
          final br = (song['bitRate'] as num?)?.toInt();
          if (br != null && br > 0) claimedBitrate = br;
        }
      } catch (_) {
        continue;
      }

      final useRaw = forDownload || quality == AudioQualityPreset.lossless;
      final streamQuery = <String, String>{
        ...buildAuthParams(config),
        'id': songId,
        if (useRaw) 'format': 'raw',
        if (!useRaw && quality == AudioQualityPreset.balanced)
          'maxBitRate': '192',
        if (!useRaw && quality == AudioQualityPreset.dataSaver)
          'maxBitRate': '128',
      };
      final streamUri = Uri.parse(
        '$base/rest/stream.view',
      ).replace(queryParameters: streamQuery);

      return ResolvedStream(
        uri: streamUri.toString(),
        isLocal: false,
        format: claimedFormat,
        bitrateKbps: claimedBitrate,
        source: sourceKey,
        resolvedFromTier: 'opensubsonic',
        claimedFormat: claimedFormat,
        claimedBitrateKbps: claimedBitrate,
      );
    }
    return null;
  }

  Map<String, dynamic>? _asSubsonicEnvelope(dynamic payload) {
    Map<String, dynamic>? root;
    if (payload is Map<String, dynamic>) {
      root = payload;
    } else if (payload is Map) {
      root = payload.cast<String, dynamic>();
    } else if (payload is String && payload.trim().isNotEmpty) {
      try {
        final decoded = jsonDecode(payload);
        if (decoded is Map) root = decoded.cast<String, dynamic>();
      } catch (_) {}
    }
    final inner = root?['subsonic-response'];
    if (inner is Map<String, dynamic>) return inner;
    if (inner is Map) return inner.cast<String, dynamic>();
    return null;
  }
}
