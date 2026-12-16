import 'dart:collection';
import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:drift/drift.dart' show Variable;

import '../../data/db/app_database.dart';
import '../constants/app_constants.dart';
import '../utils/track_normalization.dart';
import 'artwork_upgrade_service.dart';

/// Resolves and caches verified circular-friendly artist portrait photos
/// across YouTube Music (`WEB_REMIX` Artists), Deezer public Artist API, and
/// JioSaavn Artist Search, persisting valid URLs in SQLite (`artist_portraits`)
/// and never storing 16:9 `i.ytimg.com` video stills.
class ArtistPortraitResolver {
  ArtistPortraitResolver({
    this.db,
    Dio? dio,
    DateTime Function()? nowProvider,
    this.maxMemoryEntries = 160,
  }) : _dio =
           dio ??
           Dio(
             BaseOptions(
               connectTimeout: AppConstants.defaultNetworkTimeout,
               receiveTimeout: const Duration(seconds: 4),
             ),
           ),
       _nowProvider = nowProvider ?? DateTime.now;

  final AppDatabase? db;
  final Dio _dio;
  final DateTime Function() _nowProvider;
  final int maxMemoryEntries;

  final LinkedHashMap<String, String> _memoryCache =
      LinkedHashMap<String, String>();
  final Map<String, Future<String?>> _inFlight =
      <String, Future<String?>>{};

  static const String _ytSearchUrl =
      'https://music.youtube.com/youtubei/v1/search';
  static const String _ytArtistsFilterParams = 'EgWKAQIgAWoKEAMQBBAJEAoQBQ%3D%3D';
  static const Duration _cacheTtl = Duration(days: 14);
  static const Map<String, String> _webRemixHeaders = {
    'Content-Type': 'application/json',
    'Origin': 'https://music.youtube.com',
    'Referer': 'https://music.youtube.com/',
    'User-Agent':
        'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36',
    'X-YouTube-Client-Name': '67',
    'X-YouTube-Client-Version': '1.20250101.01.00',
  };

  /// Instant 0ms in-memory lookup for UI avatar builders.
  String? getCached(String artistName) {
    final key = canonicalArtistKey(artistName);
    if (key.isEmpty) return null;
    final hit = _memoryCache.remove(key);
    if (hit != null && ArtworkUpgradeService.isOfficialSquareArtwork(hit)) {
      _memoryCache[key] = hit;
      return hit;
    }
    return null;
  }

  /// Resolves a verified square/portrait photo URL for [artistName] via
  /// Memory Cache -> SQLite (`artist_portraits`) -> YT Music Artists -> Deezer
  /// -> JioSaavn.
  Future<String?> resolvePortrait(
    String artistName, {
    CancelToken? cancelToken,
  }) async {
    final cleanName = cleanDisplayArtistName(artistName);
    final key = canonicalArtistKey(
      cleanName.isNotEmpty ? cleanName : artistName,
    );
    if (key.isEmpty) return null;

    final mem = getCached(artistName);
    if (mem != null) return mem;

    final inflight = _inFlight[key];
    if (inflight != null) return inflight;

    final future = _resolveInternal(
      cleanName.isNotEmpty ? cleanName : artistName.trim(),
      key,
      cancelToken: cancelToken,
    );
    _inFlight[key] = future;
    try {
      return await future;
    } finally {
      _inFlight.remove(key);
    }
  }

  /// Warms and returns a map of `canonicalArtistKey -> portraitUrl` for all
  /// requested [artistNames] with bounded concurrency.
  Future<Map<String, String>> resolveBatch(
    Iterable<String> artistNames, {
    int maxConcurrent = 4,
    CancelToken? cancelToken,
  }) async {
    final uniqueByKey = <String, String>{};
    for (final raw in artistNames) {
      final cleaned = cleanDisplayArtistName(raw);
      final name = cleaned.isNotEmpty ? cleaned : raw.trim();
      final key = canonicalArtistKey(name);
      if (key.isNotEmpty) {
        uniqueByKey.putIfAbsent(key, () => name);
      }
    }
    if (uniqueByKey.isEmpty) return const <String, String>{};

    final out = <String, String>{};
    final queue = uniqueByKey.entries.toList(growable: false);
    var cursor = 0;

    Future<void> worker() async {
      while (cursor < queue.length && !(cancelToken?.isCancelled ?? false)) {
        final item = queue[cursor++];
        final url = await resolvePortrait(
          item.value,
          cancelToken: cancelToken,
        );
        if (url != null && url.isNotEmpty) {
          out[item.key] = url;
        }
      }
    }

    final workers = List<Future<void>>.generate(
      maxConcurrent.clamp(1, queue.length),
      (_) => worker(),
    );
    await Future.wait(workers);
    return out;
  }

  Future<String?> _resolveInternal(
    String artistName,
    String canonicalKey, {
    CancelToken? cancelToken,
  }) async {
    // 1. SQLite cache lookup
    final database = db;
    if (database != null) {
      try {
        final row = await database.customSelect(
          'SELECT artwork_url, updated_at FROM artist_portraits WHERE canonical_key = ?',
          variables: [Variable<String>(canonicalKey)],
        ).getSingleOrNull();
        if (row != null) {
          final cachedUrl = row.read<String>('artwork_url').trim();
          final updatedAt = row.read<int>('updated_at');
          final age = _nowProvider().millisecondsSinceEpoch - updatedAt;
          if (age < _cacheTtl.inMilliseconds &&
              ArtworkUpgradeService.isOfficialSquareArtwork(cachedUrl)) {
            _putMemory(canonicalKey, cachedUrl);
            return cachedUrl;
          }
        }
      } catch (_) {}
    }

    if (cancelToken?.isCancelled ?? false) return null;

    // 2. Live waterfall: YT Music Artist Search -> Deezer -> JioSaavn
    String? resolved = await _queryYouTubeMusicArtist(
      artistName,
      canonicalKey,
      cancelToken: cancelToken,
    );
    resolved ??= await _queryDeezerArtist(
      artistName,
      canonicalKey,
      cancelToken: cancelToken,
    );
    resolved ??= await _queryJioSaavnArtist(
      artistName,
      canonicalKey,
      cancelToken: cancelToken,
    );

    if (resolved == null ||
        !ArtworkUpgradeService.isOfficialSquareArtwork(resolved)) {
      return null;
    }

    _putMemory(canonicalKey, resolved);
    if (database != null) {
      try {
        await database.customStatement(
          '''
          INSERT OR REPLACE INTO artist_portraits
            (canonical_key, artist_name, artwork_url, updated_at)
          VALUES (?, ?, ?, ?)
          ''',
          [
            canonicalKey,
            artistName,
            resolved,
            _nowProvider().millisecondsSinceEpoch,
          ],
        );
      } catch (_) {}
    }
    return resolved;
  }

  Future<String?> _queryYouTubeMusicArtist(
    String artistName,
    String canonicalKey, {
    CancelToken? cancelToken,
  }) async {
    try {
      final resp = await _dio.post<dynamic>(
        _ytSearchUrl,
        cancelToken: cancelToken,
        options: Options(headers: _webRemixHeaders),
        data: {
          'context': {
            'client': {
              'clientName': 'WEB_REMIX',
              'clientVersion': '1.20250101.01.00',
              'hl': 'en',
              'gl': 'US',
            },
          },
          'query': artistName,
          'params': Uri.decodeComponent(_ytArtistsFilterParams),
        },
      );
      final root = _asMap(resp.data);
      if (root == null) return null;

      String? firstFallbackThumb;
      String? exactMatchThumb;

      void walk(dynamic node) {
        if (exactMatchThumb != null || node == null) return;
        if (node is List) {
          for (final item in node) {
            walk(item);
            if (exactMatchThumb != null) return;
          }
          return;
        }
        if (node is! Map) return;

        final renderer = _asMap(node['musicResponsiveListItemRenderer']);
        if (renderer != null) {
          final thumbs = _extractRendererThumbnails(renderer);
          final candidateUrl = _pickBestPortraitThumb(thumbs);
          if (candidateUrl != null) {
            firstFallbackThumb ??= candidateUrl;
            final title = _extractFirstColumnText(renderer);
            if (isNearDuplicateArtistKey(
              canonicalArtistKey(title),
              canonicalKey,
            )) {
              exactMatchThumb = candidateUrl;
              return;
            }
          }
        }

        for (final value in node.values) {
          walk(value);
          if (exactMatchThumb != null) return;
        }
      }

      walk(root);
      return exactMatchThumb ?? firstFallbackThumb;
    } catch (_) {
      return null;
    }
  }

  Future<String?> _queryDeezerArtist(
    String artistName,
    String canonicalKey, {
    CancelToken? cancelToken,
  }) async {
    try {
      final resp = await _dio.get<dynamic>(
        'https://api.deezer.com/search/artist',
        queryParameters: {'q': artistName, 'limit': 3},
        cancelToken: cancelToken,
        options: Options(receiveTimeout: const Duration(seconds: 4)),
      );
      final map = _asMap(resp.data);
      final data = map?['data'] as List<dynamic>? ?? const [];
      if (data.isEmpty) return null;

      Map<dynamic, dynamic>? chosen;
      for (final item in data.whereType<Map>()) {
        final name = (item['name'] as String? ?? '').trim();
        if (isNearDuplicateArtistKey(canonicalArtistKey(name), canonicalKey)) {
          chosen = item;
          break;
        }
        chosen ??= item;
      }
      if (chosen == null) return null;

      final candidates = [
        chosen['picture_xl'] as String?,
        chosen['picture_big'] as String?,
        chosen['picture_medium'] as String?,
      ];
      for (final raw in candidates) {
        final clean = raw?.trim() ?? '';
        if (clean.isEmpty) continue;
        // Skip Deezer's blank default silhouette URL (`.../artist//...`)
        if (clean.contains('/artist//') ||
            clean.contains('d41d8cd98f00b204e9800998ecf8427e')) {
          continue;
        }
        if (ArtworkUpgradeService.isOfficialSquareArtwork(clean)) {
          return clean;
        }
      }
      return null;
    } catch (_) {
      return null;
    }
  }

  Future<String?> _queryJioSaavnArtist(
    String artistName,
    String canonicalKey, {
    CancelToken? cancelToken,
  }) async {
    try {
      final resp = await _dio.get<dynamic>(
        'https://www.jiosaavn.com/api.php',
        cancelToken: cancelToken,
        queryParameters: {
          '__call': 'search.getArtistResults',
          'q': artistName,
          'p': 1,
          'n': 3,
          '_format': 'json',
          '_marker': 0,
          'ctx': 'web6dot0',
          'api_version': 4,
        },
        options: Options(
          receiveTimeout: const Duration(seconds: 4),
          headers: const {
            'User-Agent':
                'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36',
            'Referer': 'https://www.jiosaavn.com/',
          },
        ),
      );
      final map = _asMap(resp.data);
      final results = map?['results'] as List<dynamic>? ?? const [];
      if (results.isEmpty) return null;

      Map<dynamic, dynamic>? chosen;
      for (final item in results.whereType<Map>()) {
        final name = (item['name'] as String? ?? '').trim();
        if (isNearDuplicateArtistKey(canonicalArtistKey(name), canonicalKey)) {
          chosen = item;
          break;
        }
        chosen ??= item;
      }
      final rawImage = (chosen?['image'] as String? ?? '').trim();
      if (rawImage.isEmpty) return null;
      final upgraded = ArtworkUpgradeService.upgradeKnownHostResolution(rawImage);
      return ArtworkUpgradeService.isOfficialSquareArtwork(upgraded)
          ? upgraded
          : null;
    } catch (_) {
      return null;
    }
  }

  List<dynamic> _extractRendererThumbnails(Map<String, dynamic> renderer) {
    final t1 =
        ((_asMap(renderer['thumbnail'])?['musicThumbnailRenderer']
                as Map<String, dynamic>?)?['thumbnail']
            as Map<String, dynamic>?)?['thumbnails'];
    if (t1 is List) return t1;
    final t2 = _asMap(renderer['thumbnail'])?['thumbnails'];
    if (t2 is List) return t2;
    return const [];
  }

  String? _pickBestPortraitThumb(List<dynamic> thumbs) {
    for (var i = thumbs.length - 1; i >= 0; i--) {
      final entry = thumbs[i];
      if (entry is! Map) continue;
      final url = (entry['url'] as String? ?? '').trim();
      if (url.isEmpty) continue;
      final normalized = url.startsWith('//') ? 'https:$url' : url;
      if (ArtworkUpgradeService.isVideoFrameThumbnail(normalized)) continue;
      final lower = normalized.toLowerCase();
      if (lower.contains('googleusercontent.com') ||
          lower.contains('yt3.ggpht.com')) {
        final upgraded = normalized
            .replaceAll(RegExp(r'=w\d+-h\d+[^&\s]*'), '=w400-h400-p-l90-rj')
            .replaceAll(RegExp(r'=s\d+[^&\s]*'), '=s400-c');
        if (ArtworkUpgradeService.isOfficialSquareArtwork(upgraded)) {
          return upgraded;
        }
      }
      if (ArtworkUpgradeService.isOfficialSquareArtwork(normalized)) {
        return normalized;
      }
    }
    return null;
  }

  String _extractFirstColumnText(Map<String, dynamic> renderer) {
    final cols = renderer['flexColumns'] as List<dynamic>? ?? const [];
    if (cols.isEmpty) return '';
    final first = _asMap(cols.first);
    final flex = _asMap(first?['musicResponsiveListItemFlexColumnRenderer']);
    final runs = _asMap(flex?['text'])?['runs'] as List<dynamic>? ?? const [];
    return runs
        .whereType<Map>()
        .map((r) => r['text'] as String? ?? '')
        .join()
        .trim();
  }

  Map<String, dynamic>? _asMap(dynamic data) {
    if (data is Map<String, dynamic>) return data;
    if (data is Map) return data.cast<String, dynamic>();
    if (data is String && data.trim().isNotEmpty) {
      final decoded = jsonDecode(data);
      if (decoded is Map<String, dynamic>) return decoded;
      if (decoded is Map) return decoded.cast<String, dynamic>();
    }
    return null;
  }

  void _putMemory(String key, String url) {
    _memoryCache.remove(key);
    _memoryCache[key] = url;
    while (_memoryCache.length > maxMemoryEntries) {
      _memoryCache.remove(_memoryCache.keys.first);
    }
  }
}
