import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';

import '../models/track.dart';
import 'audio_provider.dart';

/// Pure Dart JioSaavn music search and stream resolver with DES-ECB decryption.
class JioSaavnProvider implements AudioSourceProvider {
  JioSaavnProvider({Dio? dio})
    : _hasExplicitDio = dio != null,
      _dio = dio ?? _createDio();

  static Dio _createDio() => Dio(
    BaseOptions(
      connectTimeout: _fastTimeout,
      receiveTimeout: _fastTimeout,
      headers: const {
        'Connection': 'keep-alive',
        'Referer': 'https://www.jiosaavn.com/',
      },
    ),
  );

  static const Duration _fastTimeout = Duration(seconds: 6);
  static const String _streamUserAgent =
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36';
  static const Duration _streamCacheTtl = Duration(minutes: 30);
  static const String _apiUrl = 'https://www.jiosaavn.com/api.php';
  static const String _desKeyAscii = '38346591';
  static const List<String> _bannedVersionKeywords = [
    'cover',
    'instrumental',
    'karaoke',
    'tribute',
    'lofi',
    'lo-fi',
    'slowed',
    'reverb',
    'mashup',
    '8d',
  ];

  final bool _hasExplicitDio;
  Dio _dio;
  final Map<String, _CachedJioSaavnStream> _resolvedCache = {};
  final Map<String, _CachedEncryptedMedia> _searchEncryptedCache = {};

  /// Drops dead keep-alive sockets and evicts all cached stream URLs.
  void resetNetworkTransport() {
    if (!_hasExplicitDio) {
      try {
        _dio.close(force: true);
      } catch (_) {}
      _dio = _createDio();
    }
    _resolvedCache.clear();
    _searchEncryptedCache.clear();
  }

  /// JioSaavn has no provider-wide cooldown; clears transient caches.
  void clearCooldowns() {
    _resolvedCache.clear();
  }

  @override
  String get sourceKey => 'jiosaavn';

  @override
  Future<List<Track>> search(
    String query, {
    int limit = 20,
    CancelToken? cancelToken,
  }) async {
    final trimmed = query.trim();
    if (trimmed.isEmpty) return const [];

    try {
      final response = await _dio.get<dynamic>(
        _apiUrl,
        cancelToken: cancelToken,
        queryParameters: {
          '__call': 'search.getResults',
          'p': 1,
          'n': limit,
          'q': trimmed,
          '_format': 'json',
          '_marker': 0,
          'ctx': 'web6dot0',
          'api_version': 4,
        },
        options: Options(
          headers: const {
            'User-Agent':
                'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36',
            'Referer': 'https://www.jiosaavn.com/',
          },
        ),
      );

      final parsed = _decodeResponseMap(response.data);
      if (parsed == null) return const [];

      final rawResults =
          (parsed['results'] as List<dynamic>?) ??
          (parsed['songs'] as Map<String, dynamic>?)?['data']
              as List<dynamic>? ??
          const [];

      final qLower = trimmed.toLowerCase();
      final allowsVersions = _bannedVersionKeywords.any(qLower.contains);

      final tracks = <Track>[];
      for (final item in rawResults) {
        if (item is! Map<String, dynamic>) continue;
        final track = _parseSongJson(item);
        if (track == null) continue;
        if (!allowsVersions && _isBannedVersion(track)) continue;
        tracks.add(track);
        if (tracks.length >= limit) break;
      }
      return tracks;
    } on DioException {
      return const [];
    } catch (_) {
      return const [];
    }
  }

  /// Fetches similar-song recommendations (`reco.getreco`) for [songId].
  Future<List<Track>> fetchSongRecommendations(
    String songId, {
    int limit = 15,
    CancelToken? cancelToken,
  }) async {
    final cleanId = songId.trim();
    if (cleanId.isEmpty) return const [];
    try {
      final response = await _dio.get<dynamic>(
        _apiUrl,
        cancelToken: cancelToken,
        queryParameters: {
          '__call': 'reco.getreco',
          'api_version': 4,
          '_format': 'json',
          '_marker': 0,
          'ctx': 'web6dot0',
          'pid': cleanId,
        },
        options: Options(
          headers: const {
            'User-Agent':
                'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36',
            'Referer': 'https://www.jiosaavn.com/',
          },
        ),
      );
      return _parseRadioPayload(response.data, limit: limit);
    } on DioException {
      return const [];
    } catch (_) {
      return const [];
    }
  }

  /// Creates an entity radio station from [songId] (`webradio.createEntityStation`)
  /// and fetches the next batch of vibe-matched songs (`webradio.getSong`).
  Future<List<Track>> fetchStationRadio(
    String songId, {
    int limit = 20,
    CancelToken? cancelToken,
  }) async {
    final cleanId = songId.trim();
    if (cleanId.isEmpty) return const [];
    try {
      final createResp = await _dio.get<dynamic>(
        _apiUrl,
        cancelToken: cancelToken,
        queryParameters: {
          '__call': 'webradio.createEntityStation',
          'entity_id': '["$cleanId"]',
          'entity_type': 'queue',
          'api_version': 4,
          '_format': 'json',
          '_marker': 0,
          'ctx': 'web6dot0',
        },
        options: Options(
          headers: const {
            'User-Agent':
                'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36',
            'Referer': 'https://www.jiosaavn.com/',
          },
        ),
      );
      final stationMap = _decodeResponseMap(createResp.data);
      final stationId = (stationMap?['stationid'] as String? ?? '').trim();
      if (stationId.isEmpty) return const [];

      final songsResp = await _dio.get<dynamic>(
        _apiUrl,
        cancelToken: cancelToken,
        queryParameters: {
          '__call': 'webradio.getSong',
          'stationid': stationId,
          'k': limit,
          'next': 1,
          'api_version': 4,
          '_format': 'json',
          '_marker': 0,
          'ctx': 'web6dot0',
        },
        options: Options(
          headers: const {
            'User-Agent':
                'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36',
            'Referer': 'https://www.jiosaavn.com/',
          },
        ),
      );
      return _parseRadioPayload(songsResp.data, limit: limit);
    } on DioException {
      return const [];
    } catch (_) {
      return const [];
    }
  }

  List<Track> _parseRadioPayload(dynamic rawData, {required int limit}) {
    dynamic payload = rawData;
    if (payload is String && payload.trim().isNotEmpty) {
      payload = jsonDecode(payload);
    }
    final rawItems = <Map<String, dynamic>>[];
    if (payload is List) {
      for (final item in payload.whereType<Map>()) {
        final cast = item.cast<String, dynamic>();
        final nestedSong = cast['song'];
        if (nestedSong is Map) {
          rawItems.add(nestedSong.cast<String, dynamic>());
        } else {
          rawItems.add(cast);
        }
      }
    } else if (payload is Map) {
      final map = payload.cast<String, dynamic>();
      final list =
          (map['results'] as List<dynamic>?) ??
          (map['songs'] as List<dynamic>?) ??
          ((map['songs'] as Map<String, dynamic>?)?['data'] as List<dynamic>?);
      if (list != null) {
        for (final item in list.whereType<Map>()) {
          final cast = item.cast<String, dynamic>();
          final nestedSong = cast['song'];
          rawItems.add(
            nestedSong is Map ? nestedSong.cast<String, dynamic>() : cast,
          );
        }
      } else {
        for (final entry in map.entries) {
          if (entry.value is Map) {
            final cast = (entry.value as Map).cast<String, dynamic>();
            final nestedSong = cast['song'];
            rawItems.add(
              nestedSong is Map ? nestedSong.cast<String, dynamic>() : cast,
            );
          }
        }
      }
    }

    final tracks = <Track>[];
    for (final item in rawItems) {
      final track = _parseSongJson(item);
      if (track == null || _isBannedVersion(track)) continue;
      tracks.add(track);
      if (tracks.length >= limit) break;
    }
    return tracks;
  }

  @override
  Future<ResolvedStream?> resolveStream(
    Track track, {
    required AudioQualityPreset quality,
    CancelToken? cancelToken,
  }) async {
    final pid = track.sourceId.trim();
    if (pid.isEmpty) return null;

    final cacheKey = '$pid:${quality.name}';
    final now = DateTime.now();
    final cached = _resolvedCache[cacheKey];
    if (cached != null && now.difference(cached.cachedAt) < _streamCacheTtl) {
      return cached.stream;
    }

    final bitrate = switch (quality) {
      AudioQualityPreset.lossless || AudioQualityPreset.high => 320,
      AudioQualityPreset.balanced => 160,
      AudioQualityPreset.dataSaver => 96,
    };

    // Fast-path: use encrypted_media_url captured during search/recommendation parsing (0ms, no round-trip).
    final preCaptured = _searchEncryptedCache[pid];
    if (preCaptured != null &&
        now.difference(preCaptured.cachedAt) < _streamCacheTtl) {
      final baseUrl = preCaptured.encryptedUrl != null
          ? decryptEncryptedMediaUrl(preCaptured.encryptedUrl!)
          : preCaptured.rawMediaUrl;
      if (baseUrl != null && baseUrl.isNotEmpty) {
        var fastUrl = applyQualitySuffix(baseUrl, quality);
        if (fastUrl.startsWith('http://')) {
          fastUrl = 'https://${fastUrl.substring(7)}';
        }
        if (fastUrl.startsWith('https://')) {
          final stream = ResolvedStream(
            uri: fastUrl,
            isLocal: false,
            format: 'm4a',
            bitrateKbps: bitrate,
            headers: const <String, String>{'User-Agent': _streamUserAgent},
            source: sourceKey,
          );
          _cacheResolvedStream(cacheKey, stream, now);
          return stream;
        }
      }
    }

    try {
      final response = await _dio.get<dynamic>(
        _apiUrl,
        cancelToken: cancelToken,
        queryParameters: {
          '__call': 'song.getDetails',
          'pids': pid,
          '_format': 'json',
          '_marker': 0,
          'ctx': 'web6dot0',
          'api_version': 4,
        },
        options: Options(
          sendTimeout: _fastTimeout,
          receiveTimeout: _fastTimeout,
          headers: const {
            'Referer': 'https://www.jiosaavn.com/',
            'Connection': 'keep-alive',
          },
        ),
      );

      final parsed = _decodeResponseMap(response.data);
      if (parsed == null) return null;

      Map<String, dynamic>? song;
      final songsList = parsed['songs'];
      if (songsList is List && songsList.isNotEmpty && songsList.first is Map) {
        song = (songsList.first as Map).cast<String, dynamic>();
      } else if (parsed[pid] is Map) {
        song = (parsed[pid] as Map).cast<String, dynamic>();
      } else if (parsed['id'] == pid) {
        song = parsed;
      }
      if (song == null) return null;

      final moreInfo = song['more_info'] as Map<String, dynamic>? ?? const {};
      String? resolvedUrl;

      final downloadUrls = moreInfo['downloadUrl'] ?? song['downloadUrl'];
      if (downloadUrls is List && downloadUrls.isNotEmpty) {
        resolvedUrl = _pickFromDownloadUrlList(downloadUrls, quality);
      }

      if (resolvedUrl == null || resolvedUrl.isEmpty) {
        final encrypted =
            (moreInfo['encrypted_media_url'] as String?) ??
            (song['encrypted_media_url'] as String?);
        final rawMediaUrl =
            (moreInfo['media_url'] as String?) ??
            (song['media_url'] as String?);

        final baseUrl = (encrypted != null && encrypted.trim().isNotEmpty)
            ? decryptEncryptedMediaUrl(encrypted.trim())
            : rawMediaUrl?.trim();

        if (baseUrl != null && baseUrl.isNotEmpty) {
          resolvedUrl = applyQualitySuffix(baseUrl, quality);
        }
      }

      if (resolvedUrl == null || resolvedUrl.isEmpty) return null;
      if (resolvedUrl.startsWith('http://')) {
        resolvedUrl = 'https://${resolvedUrl.substring(7)}';
      }
      if (!resolvedUrl.startsWith('https://')) return null;

      final stream = ResolvedStream(
        uri: resolvedUrl,
        isLocal: false,
        format: 'm4a',
        bitrateKbps: bitrate,
        headers: const <String, String>{'User-Agent': _streamUserAgent},
        source: sourceKey,
      );
      _cacheResolvedStream(cacheKey, stream, now);
      return stream;
    } on DioException {
      return null;
    } catch (_) {
      return null;
    }
  }

  void _cacheResolvedStream(
    String key,
    ResolvedStream stream,
    DateTime now,
  ) {
    if (_resolvedCache.length > 200) {
      _resolvedCache.clear();
    }
    _resolvedCache[key] = _CachedJioSaavnStream(stream: stream, cachedAt: now);
  }

  Map<String, dynamic>? _decodeResponseMap(dynamic data) {
    if (data is Map<String, dynamic>) return data;
    if (data is Map) return data.cast<String, dynamic>();
    if (data is String && data.trim().isNotEmpty) {
      final decoded = jsonDecode(data);
      if (decoded is Map<String, dynamic>) return decoded;
      if (decoded is Map) return decoded.cast<String, dynamic>();
    }
    return null;
  }

  Track? _parseSongJson(Map<String, dynamic> item) {
    final id = (item['id'] as String? ?? '').trim();
    final rawTitle = (item['title'] as String? ?? item['song'] as String? ?? '')
        .trim();
    if (id.isEmpty || rawTitle.isEmpty) return null;

    final moreInfo = item['more_info'] as Map<String, dynamic>? ?? const {};
    final artistMap = moreInfo['artistMap'] as Map<String, dynamic>?;
    final primaryArtistsList =
        artistMap?['primary_artists'] as List<dynamic>? ?? const [];

    var rawArtist = (item['subtitle'] as String? ?? '').trim();
    if (rawArtist.isEmpty && primaryArtistsList.isNotEmpty) {
      rawArtist = primaryArtistsList
          .whereType<Map<String, dynamic>>()
          .map((a) => (a['name'] as String? ?? '').trim())
          .where((n) => n.isNotEmpty)
          .join(', ');
    }
    if (rawArtist.isEmpty) {
      rawArtist = (moreInfo['music'] as String? ?? 'Unknown Artist').trim();
    }

    final rawAlbum =
        (moreInfo['album'] as String?) ?? (item['album'] as String?);
    final durationSec =
        int.tryParse('${moreInfo['duration'] ?? item['duration'] ?? 0}') ?? 0;

    final rawImage = (item['image'] as String? ?? '').trim();
    final upgradedImage = rawImage.isNotEmpty ? upgradeArtworkUrl(rawImage) : null;
    final rawLang =
        (item['language'] as String?) ?? (moreInfo['language'] as String?);
    final cleanLang = rawLang?.trim().toLowerCase();

    final encUrl =
        (moreInfo['encrypted_media_url'] as String?) ??
        (item['encrypted_media_url'] as String?);
    final rawMedia =
        (moreInfo['media_url'] as String?) ?? (item['media_url'] as String?);
    if ((encUrl != null && encUrl.trim().isNotEmpty) ||
        (rawMedia != null && rawMedia.trim().isNotEmpty)) {
      if (_searchEncryptedCache.length > 300) {
        _searchEncryptedCache.clear();
      }
      _searchEncryptedCache[id] = _CachedEncryptedMedia(
        encryptedUrl: encUrl?.trim().isNotEmpty == true ? encUrl!.trim() : null,
        rawMediaUrl:
            rawMedia?.trim().isNotEmpty == true ? rawMedia!.trim() : null,
        cachedAt: DateTime.now(),
      );
    }

    return Track(
      id: 'js:$id',
      title: decodeHtmlEntities(rawTitle),
      artist: decodeHtmlEntities(rawArtist),
      album: rawAlbum != null ? decodeHtmlEntities(rawAlbum.trim()) : null,
      durationMs: durationSec * 1000,
      artworkUrl: upgradedImage,
      source: sourceKey,
      sourceId: id,
      language: (cleanLang != null && cleanLang.isNotEmpty) ? cleanLang : null,
    );
  }

  static bool _isBannedVersion(Track track) {
    final haystack =
        '${track.title} ${track.album ?? ''} ${track.artist}'.toLowerCase();
    return _bannedVersionKeywords.any(haystack.contains);
  }

  String? _pickFromDownloadUrlList(
    List<dynamic> urls,
    AudioQualityPreset quality,
  ) {
    final targetKbps = switch (quality) {
      AudioQualityPreset.lossless || AudioQualityPreset.high => '320kbps',
      AudioQualityPreset.balanced => '160kbps',
      AudioQualityPreset.dataSaver => '96kbps',
    };

    String? exact;
    String? highest;
    String? lowest;

    for (final entry in urls) {
      if (entry is! Map) continue;
      final q = (entry['quality'] as String? ?? '').toLowerCase();
      final link = (entry['url'] as String? ?? entry['link'] as String? ?? '')
          .trim();
      if (link.isEmpty) continue;
      lowest ??= link;
      highest = link;
      if (q == targetKbps) exact = link;
    }

    if (exact != null) return exact;
    return quality == AudioQualityPreset.dataSaver ? lowest : highest;
  }

  static String upgradeArtworkUrl(String url) {
    return url
        .replaceAll('50x50', '500x500')
        .replaceAll('150x150', '500x500');
  }

  static String applyQualitySuffix(String url, AudioQualityPreset quality) {
    final suffix = switch (quality) {
      AudioQualityPreset.lossless || AudioQualityPreset.high => '_320.mp4',
      AudioQualityPreset.balanced => '_160.mp4',
      AudioQualityPreset.dataSaver => '_96.mp4',
    };
    return url.replaceAll(RegExp(r'_(?:96|160|320)\.mp4'), suffix);
  }

  /// Pure Dart DES-ECB decryption for JioSaavn's base64 `encrypted_media_url`.
  static String? decryptEncryptedMediaUrl(String base64Cipher) {
    try {
      final cipherBytes = base64Decode(base64Cipher);
      if (cipherBytes.isEmpty || cipherBytes.length % 8 != 0) return null;
      final keyBytes = Uint8List.fromList(utf8.encode(_desKeyAscii));
      final subkeys = _DesEcb.generateSubkeys(keyBytes);
      final out = BytesBuilder(copy: false);
      for (var i = 0; i < cipherBytes.length; i += 8) {
        final block = cipherBytes.sublist(i, i + 8);
        out.add(_DesEcb.decryptBlock(block, subkeys));
      }
      final raw = out.toBytes();
      if (raw.isEmpty) return null;
      // PKCS#5/PKCS#7 unpadding
      final pad = raw.last;
      final end = (pad >= 1 && pad <= 8) ? raw.length - pad : raw.length;
      if (end <= 0) return null;
      return utf8.decode(raw.sublist(0, end), allowMalformed: true).trim();
    } catch (_) {
      return null;
    }
  }
}

/// Minimal pure Dart 64-bit DES-ECB block decryptor (no extra pub dependencies).
abstract final class _DesEcb {
  static const List<int> _ip = [
    58, 50, 42, 34, 26, 18, 10, 2,
    60, 52, 44, 36, 28, 20, 12, 4,
    62, 54, 46, 38, 30, 22, 14, 6,
    64, 56, 48, 40, 32, 24, 16, 8,
    57, 49, 41, 33, 25, 17, 9, 1,
    59, 51, 43, 35, 27, 19, 11, 3,
    61, 53, 45, 37, 29, 21, 13, 5,
    63, 55, 47, 39, 31, 23, 15, 7,
  ];

  static const List<int> _fp = [
    40, 8, 48, 16, 56, 24, 64, 32,
    39, 7, 47, 15, 55, 23, 63, 31,
    38, 6, 46, 14, 54, 22, 62, 30,
    37, 5, 45, 13, 53, 21, 61, 29,
    36, 4, 44, 12, 52, 20, 60, 28,
    35, 3, 43, 11, 51, 19, 59, 27,
    34, 2, 42, 10, 50, 18, 58, 26,
    33, 1, 41, 9, 49, 17, 57, 25,
  ];

  static const List<int> _e = [
    32, 1, 2, 3, 4, 5, 4, 5, 6, 7, 8, 9,
    8, 9, 10, 11, 12, 13, 12, 13, 14, 15, 16, 17,
    16, 17, 18, 19, 20, 21, 20, 21, 22, 23, 24, 25,
    24, 25, 26, 27, 28, 29, 28, 29, 30, 31, 32, 1,
  ];

  static const List<int> _p = [
    16, 7, 20, 21, 29, 12, 28, 17,
    1, 15, 23, 26, 5, 18, 31, 10,
    2, 8, 24, 14, 32, 27, 3, 9,
    19, 13, 30, 6, 22, 11, 4, 25,
  ];

  static const List<int> _pc1 = [
    57, 49, 41, 33, 25, 17, 9, 1, 58, 50, 42, 34, 26, 18,
    10, 2, 59, 51, 43, 35, 27, 19, 11, 3, 60, 52, 44, 36,
    63, 55, 47, 39, 31, 23, 15, 7, 62, 54, 46, 38, 30, 22,
    14, 6, 61, 53, 45, 37, 29, 21, 13, 5, 28, 20, 12, 4,
  ];

  static const List<int> _pc2 = [
    14, 17, 11, 24, 1, 5, 3, 28, 15, 6, 21, 10,
    23, 19, 12, 4, 26, 8, 16, 7, 27, 20, 13, 2,
    41, 52, 31, 37, 47, 55, 30, 40, 51, 45, 33, 48,
    44, 49, 39, 56, 34, 53, 46, 42, 50, 36, 29, 32,
  ];

  static const List<int> _shifts = [
    1, 1, 2, 2, 2, 2, 2, 2, 1, 2, 2, 2, 2, 2, 2, 1,
  ];

  static const List<List<int>> _s = [
    [
      14, 4, 13, 1, 2, 15, 11, 8, 3, 10, 6, 12, 5, 9, 0, 7,
      0, 15, 7, 4, 14, 2, 13, 1, 10, 6, 12, 11, 9, 5, 3, 8,
      4, 1, 14, 8, 13, 6, 2, 11, 15, 12, 9, 7, 3, 10, 5, 0,
      15, 12, 8, 2, 4, 9, 1, 7, 5, 11, 3, 14, 10, 0, 6, 13,
    ],
    [
      15, 1, 8, 14, 6, 11, 3, 4, 9, 7, 2, 13, 12, 0, 5, 10,
      3, 13, 4, 7, 15, 2, 8, 14, 12, 0, 1, 10, 6, 9, 11, 5,
      0, 14, 7, 11, 10, 4, 13, 1, 5, 8, 12, 6, 9, 3, 2, 15,
      13, 8, 10, 1, 3, 15, 4, 2, 11, 6, 7, 12, 0, 5, 14, 9,
    ],
    [
      10, 0, 9, 14, 6, 3, 15, 5, 1, 13, 12, 7, 11, 4, 2, 8,
      13, 7, 0, 9, 3, 4, 6, 10, 2, 8, 5, 14, 12, 11, 15, 1,
      13, 6, 4, 9, 8, 15, 3, 0, 11, 1, 2, 12, 5, 10, 14, 7,
      1, 10, 13, 0, 6, 9, 8, 7, 4, 15, 14, 3, 11, 5, 2, 12,
    ],
    [
      7, 13, 14, 3, 0, 6, 9, 10, 1, 2, 8, 5, 11, 12, 4, 15,
      13, 8, 11, 5, 6, 15, 0, 3, 4, 7, 2, 12, 1, 10, 14, 9,
      10, 6, 9, 0, 12, 11, 7, 13, 15, 1, 3, 14, 5, 2, 8, 4,
      3, 15, 0, 6, 10, 1, 13, 8, 9, 4, 5, 11, 12, 7, 2, 14,
    ],
    [
      2, 12, 4, 1, 7, 10, 11, 6, 8, 5, 3, 15, 13, 0, 14, 9,
      14, 11, 2, 12, 4, 7, 13, 1, 5, 0, 15, 10, 3, 9, 8, 6,
      4, 2, 1, 11, 10, 13, 7, 8, 15, 9, 12, 5, 6, 3, 0, 14,
      11, 8, 12, 7, 1, 14, 2, 13, 6, 15, 0, 9, 10, 4, 5, 3,
    ],
    [
      12, 1, 10, 15, 9, 2, 6, 8, 0, 13, 3, 4, 14, 7, 5, 11,
      10, 15, 4, 2, 7, 12, 9, 5, 6, 1, 13, 14, 0, 11, 3, 8,
      9, 14, 15, 5, 2, 8, 12, 3, 7, 0, 4, 10, 1, 13, 11, 6,
      4, 3, 2, 12, 9, 5, 15, 10, 11, 14, 1, 7, 6, 0, 8, 13,
    ],
    [
      4, 11, 2, 14, 15, 0, 8, 13, 3, 12, 9, 7, 5, 10, 6, 1,
      13, 0, 11, 7, 4, 9, 1, 10, 14, 3, 5, 12, 2, 15, 8, 6,
      1, 4, 11, 13, 12, 3, 7, 14, 10, 15, 6, 8, 0, 5, 9, 2,
      6, 11, 13, 8, 1, 4, 10, 7, 9, 5, 0, 15, 14, 2, 3, 12,
    ],
    [
      13, 2, 8, 4, 6, 15, 11, 1, 10, 9, 3, 14, 5, 0, 12, 7,
      1, 15, 13, 8, 10, 3, 7, 4, 12, 5, 6, 11, 0, 14, 9, 2,
      7, 11, 4, 1, 9, 12, 14, 2, 0, 6, 10, 13, 15, 3, 5, 8,
      2, 1, 14, 7, 4, 10, 8, 13, 15, 12, 9, 0, 3, 5, 6, 11,
    ],
  ];

  static int _getBit(Uint8List data, int bitIndex1Based) {
    final idx = bitIndex1Based - 1;
    return (data[idx >> 3] >> (7 - (idx & 7))) & 1;
  }

  static void _setBit(Uint8List data, int bitIndex1Based, int val) {
    final idx = bitIndex1Based - 1;
    if (val != 0) {
      data[idx >> 3] |= 1 << (7 - (idx & 7));
    } else {
      data[idx >> 3] &= ~(1 << (7 - (idx & 7)));
    }
  }

  static Uint8List _permute(Uint8List input, List<int> table) {
    final out = Uint8List((table.length + 7) >> 3);
    for (var i = 0; i < table.length; i++) {
      _setBit(out, i + 1, _getBit(input, table[i]));
    }
    return out;
  }

  static int _rotl28(int val, int shift) {
    const mask = (1 << 28) - 1;
    return ((val << shift) | (val >> (28 - shift))) & mask;
  }

  static List<Uint8List> generateSubkeys(Uint8List key) {
    final permuted = _permute(key, _pc1);
    var c = 0;
    var d = 0;
    for (var i = 1; i <= 28; i++) {
      c = (c << 1) | _getBit(permuted, i);
      d = (d << 1) | _getBit(permuted, i + 28);
    }

    final subkeys = <Uint8List>[];
    for (var round = 0; round < 16; round++) {
      c = _rotl28(c, _shifts[round]);
      d = _rotl28(d, _shifts[round]);
      final cd = Uint8List(7);
      for (var i = 0; i < 28; i++) {
        _setBit(cd, i + 1, (c >> (27 - i)) & 1);
        _setBit(cd, i + 29, (d >> (27 - i)) & 1);
      }
      subkeys.add(_permute(cd, _pc2));
    }
    return subkeys;
  }

  static Uint8List _feistel(Uint8List r, Uint8List subkey) {
    final expanded = _permute(r, _e);
    for (var i = 0; i < 6; i++) {
      expanded[i] ^= subkey[i];
    }

    final sOut = Uint8List(4);
    for (var box = 0; box < 8; box++) {
      final bitStart = box * 6 + 1;
      final b0 = _getBit(expanded, bitStart);
      final b1 = _getBit(expanded, bitStart + 1);
      final b2 = _getBit(expanded, bitStart + 2);
      final b3 = _getBit(expanded, bitStart + 3);
      final b4 = _getBit(expanded, bitStart + 4);
      final b5 = _getBit(expanded, bitStart + 5);
      final row = (b0 << 1) | b5;
      final col = (b1 << 3) | (b2 << 2) | (b3 << 1) | b4;
      final val = _s[box][row * 16 + col];
      for (var k = 0; k < 4; k++) {
        _setBit(sOut, box * 4 + k + 1, (val >> (3 - k)) & 1);
      }
    }
    return _permute(sOut, _p);
  }

  static Uint8List decryptBlock(List<int> block8, List<Uint8List> subkeys) {
    final ipBlock = _permute(Uint8List.fromList(block8), _ip);
    var l = Uint8List.fromList(ipBlock.sublist(0, 4));
    var r = Uint8List.fromList(ipBlock.sublist(4, 8));

    // Decryption runs subkeys in reverse order (15 -> 0)
    for (var round = 15; round >= 0; round--) {
      final fOut = _feistel(r, subkeys[round]);
      final nextR = Uint8List(4);
      for (var i = 0; i < 4; i++) {
        nextR[i] = l[i] ^ fOut[i];
      }
      l = r;
      r = nextR;
    }

    final combined = Uint8List(8);
    combined.setRange(0, 4, r);
    combined.setRange(4, 8, l);
    return _permute(combined, _fp);
  }
}

class _CachedJioSaavnStream {
  const _CachedJioSaavnStream({required this.stream, required this.cachedAt});

  final ResolvedStream stream;
  final DateTime cachedAt;
}

class _CachedEncryptedMedia {
  const _CachedEncryptedMedia({
    required this.encryptedUrl,
    required this.rawMediaUrl,
    required this.cachedAt,
  });

  final String? encryptedUrl;
  final String? rawMediaUrl;
  final DateTime cachedAt;
}
