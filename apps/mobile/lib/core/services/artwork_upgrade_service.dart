import 'dart:collection';

import 'package:dio/dio.dart';

import '../../data/db/daos/tracks_dao.dart';
import '../../data/models/track.dart';
import '../utils/track_normalization.dart';

typedef SquareArtLookupFn =
    Future<String?> Function(Track track, CancelToken? cancelToken);

/// Resolves verified official square album artwork (`lh3.googleusercontent.com`
/// `=w544`/`=w1000`, JioSaavn `500x500`, iTunes `600x600bb`/`1200x1200bb`) with
/// an LRU memory cache and Drift persistence, never promoting 16:9 `i.ytimg.com`
/// video stills as album art.
class ArtworkUpgradeService {
  ArtworkUpgradeService({
    required this._dio,
    required this._tracksDao,
    this.squareArtSearchFn,
    this.maxMemoryCacheEntries = 128,
  });

  final Dio _dio;
  final TracksDao _tracksDao;
  final SquareArtLookupFn? squareArtSearchFn;
  final int maxMemoryCacheEntries;

  final LinkedHashMap<String, String> _memoryCache =
      LinkedHashMap<String, String>();
  final Map<String, Future<String?>> _inFlight =
      <String, Future<String?>>{};

  static final RegExp _sizeSuffixRegex = RegExp(
    r'=(?:w\d+-h\d+|s\d+)[^\s/?#]*$',
    caseSensitive: false,
  );
  static final RegExp _itunesResRegex = RegExp(
    r'\d+x\d+bb',
    caseSensitive: false,
  );
  static final RegExp _saavnResRegex = RegExp(
    r'([_-])(?:50x50|150x150)(\.[a-z]+)$',
    caseSensitive: false,
  );
  static final RegExp _videoFrameHostRegex = RegExp(
    r'(?:^|//)(?:[a-z0-9-]+\.)?(?:i\d*\.ytimg\.com|img\.youtube\.com)/',
    caseSensitive: false,
  );
  static final RegExp _squareMusicHostRegex = RegExp(
    r'(?:lh\d\.googleusercontent\.com|yt\d\.googleusercontent\.com|yt\d\.ggpht\.com|(?:c\.)?saavncdn\.com|mzstatic\.com|dzcdn\.net|scdn\.co|spotifycdn\.com|sndcdn\.com|bcbits\.com|music\.apple\.com)',
    caseSensitive: false,
  );

  /// Synchronous 0ms cache lookup for UI builders before async resolution.
  /// Never returns 16:9 `i.ytimg.com` video stills as album art.
  String? getCachedUpgradedUrl(Track track) {
    final key = _cacheKey(track);
    if (key.isEmpty) return null;
    final hit = _memoryCache.remove(key);
    if (hit != null && isOfficialSquareArtwork(hit)) {
      _memoryCache[key] = hit;
      return hit;
    }
    final existing = track.artworkUrl?.trim() ?? '';
    if (isOfficialSquareArtwork(existing) && isAlreadyHighResUrl(existing)) {
      return upgradeKnownHostResolution(existing);
    }
    return null;
  }

  /// Cleans track title & artist into an iTunes-friendly search key.
  static String cleanArtworkKey(String title, [String? artist]) {
    if (title.trim().isEmpty) return '';
    final cleanTitle = title
        .replaceAll(
          RegExp(
            r'\(.*?\)|\[.*?\]|\b(?:official|music|video|audio|lyric|lyrics|ft\.|feat\.|hd|4k)\b',
            caseSensitive: false,
          ),
          ' ',
        )
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    final cleanArtist = artist == null
        ? ''
        : artist
              .replaceAll(
                RegExp(
                  r'\(.*?\)|\[.*?\]|\b(?:topic|vevo)\b',
                  caseSensitive: false,
                ),
                ' ',
              )
              .replaceAll(RegExp(r'\s+'), ' ')
              .trim();
    return '$cleanTitle $cleanArtist'.toLowerCase().trim();
  }

  /// Returns `true` when [url] is a 16:9 YouTube video thumbnail frame
  /// (`i.ytimg.com`, `img.youtube.com`, `i9.ytimg.com`) rather than square art.
  static bool isVideoFrameThumbnail(String? url) {
    final raw = url?.trim() ?? '';
    if (raw.isEmpty) return false;
    return _videoFrameHostRegex.hasMatch(raw);
  }

  /// Returns `true` when [url] is a valid real artwork URL and NOT a 16:9
  /// YouTube video still (`i.ytimg.com` / `img.youtube.com`).
  static bool isOfficialSquareArtwork(String? url) {
    if (!isValidRealArtworkUrl(url)) return false;
    if (isVideoFrameThumbnail(url)) return false;
    return true;
  }

  static bool isValidRealArtworkUrl(String? url) {
    final raw = url?.trim() ?? '';
    if (raw.isEmpty) return false;
    final lower = raw.toLowerCase();
    if (lower.startsWith('data:') ||
        lower.startsWith('blob:') ||
        lower.contains('organic') ||
        lower.contains('placeholder') ||
        lower.contains('default_cover') ||
        lower.endsWith('.svg')) {
      return false;
    }
    return lower.startsWith('https://') ||
        lower.startsWith('http://') ||
        lower.startsWith('file://') ||
        raw.startsWith('/') ||
        RegExp(r'^[A-Za-z]:\\').hasMatch(raw);
  }

  static bool isAlreadyHighResUrl(String? url) {
    if (!isOfficialSquareArtwork(url)) return false;
    final raw = url!.trim().toLowerCase();
    if (raw.contains('1200x1200') || raw.contains('1000x1000')) return true;
    if (raw.contains('mzstatic.com') &&
        (raw.contains('600x600') ||
            raw.contains('1000x1000') ||
            raw.contains('1200x1200'))) {
      return true;
    }
    if (raw.contains('dzcdn.net') &&
        (raw.contains('500x500') || raw.contains('1000x1000'))) {
      return true;
    }
    if (raw.contains('saavncdn.com') && raw.contains('500x500')) return true;
    if (raw.contains('=w1000') ||
        raw.contains('=s1000') ||
        raw.contains('=w544') ||
        raw.contains('=w400')) {
      return true;
    }
    return false;
  }

  /// Upgrades known CDN dimensions immediately without hitting the network.
  static String upgradeKnownHostResolution(String url) {
    final trimmed = url.trim();
    if (trimmed.isEmpty) return trimmed;
    final lower = trimmed.toLowerCase();
    if (lower.contains('mzstatic.com') && _itunesResRegex.hasMatch(trimmed)) {
      return trimmed.replaceAll(_itunesResRegex, '1200x1200bb');
    }
    if (lower.contains('saavncdn.com') && _saavnResRegex.hasMatch(trimmed)) {
      return trimmed.replaceFirstMapped(
        _saavnResRegex,
        (m) => '${m.group(1) ?? '-'}500x500${m.group(2) ?? '.jpg'}',
      );
    }
    if (lower.contains('lh3.googleusercontent.com') ||
        lower.contains('yt3.googleusercontent.com') ||
        lower.contains('yt3.ggpht.com')) {
      if (_sizeSuffixRegex.hasMatch(trimmed)) {
        return trimmed.replaceFirst(_sizeSuffixRegex, '=w1000-h1000-l90-rj');
      }
      if (!trimmed.contains('=')) {
        return '$trimmed=w1000-h1000-l90-rj';
      }
    }
    return trimmed;
  }

  /// Returns an instant square display URL or asynchronously resolves verified
  /// square album art (`YT Music ATV / JioSaavn -> iTunes -> GoogleUserContent`)
  /// and persists it to Drift, never promoting 16:9 `i.ytimg.com` frames.
  Future<String?> upgradeArtworkForTrack(
    Track track, {
    CancelToken? cancelToken,
  }) async {
    final existing = track.artworkUrl?.trim() ?? '';
    if (isAlreadyHighResUrl(existing)) {
      final upgraded = upgradeKnownHostResolution(existing);
      _putCache(_cacheKey(track), upgraded);
      return upgraded;
    }

    final cacheKey = _cacheKey(track);
    final cached = getCachedUpgradedUrl(track);
    if (cached != null) return cached;

    if (cacheKey.isNotEmpty && _inFlight.containsKey(cacheKey)) {
      return _inFlight[cacheKey];
    }

    final future = _performUpgrade(track, cancelToken: cancelToken);
    if (cacheKey.isNotEmpty) {
      _inFlight[cacheKey] = future;
    }
    try {
      return await future;
    } finally {
      if (cacheKey.isNotEmpty) {
        _inFlight.remove(cacheKey);
      }
    }
  }

  Future<String?> _performUpgrade(
    Track track, {
    CancelToken? cancelToken,
  }) async {
    final existing = track.artworkUrl?.trim() ?? '';
    final existingIsKnownSquareCdn =
        isOfficialSquareArtwork(existing) &&
        _squareMusicHostRegex.hasMatch(existing);
    if (existingIsKnownSquareCdn) {
      final upgraded = upgradeKnownHostResolution(existing);
      _putCache(_cacheKey(track), upgraded);
      if (upgraded != existing) {
        try {
          await _tracksDao.updateArtworkUrl(track.id, upgraded);
        } catch (_) {}
      }
      return upgraded;
    }

    String? upgraded;
    if (squareArtSearchFn != null) {
      try {
        final candidate = await squareArtSearchFn!(track, cancelToken);
        if (isOfficialSquareArtwork(candidate)) {
          upgraded = upgradeKnownHostResolution(candidate!);
        }
      } catch (_) {}
    }

    // iTunes Search API (`1200x1200bb.jpg` official square cover)
    final cleanTerm = cleanArtworkKey(track.title, track.artist);
    if (upgraded == null && cleanTerm.isNotEmpty) {
      upgraded = await _queryItunesArtwork(
        track,
        term: cleanTerm,
        cancelToken: cancelToken,
      );
    }

    if (upgraded == null && isOfficialSquareArtwork(existing)) {
      upgraded = upgradeKnownHostResolution(existing);
    }

    if (upgraded == null || !isOfficialSquareArtwork(upgraded)) {
      return isOfficialSquareArtwork(existing) ? existing : null;
    }

    final cleanResult = upgraded.trim();
    _putCache(_cacheKey(track), cleanResult);

    if (cleanResult != existing) {
      try {
        await _tracksDao.updateArtworkUrl(track.id, cleanResult);
      } catch (_) {}
    }
    return cleanResult;
  }

  Future<String?> _queryItunesArtwork(
    Track track, {
    required String term,
    CancelToken? cancelToken,
  }) async {
    try {
      final resp = await _dio.get<dynamic>(
        'https://itunes.apple.com/search',
        queryParameters: <String, dynamic>{
          'term': term,
          'entity': 'song',
          'limit': 5,
        },
        cancelToken: cancelToken,
        options: Options(
          receiveTimeout: const Duration(milliseconds: 3000),
          sendTimeout: const Duration(milliseconds: 3000),
        ),
      );
      final data = resp.data;
      if (data is! Map) return null;
      final results = data['results'];
      if (results is! List || results.isEmpty) return null;

      final normTitle = normalizeRecommendationTitle(track.title);
      final normArtist = canonicalArtistKey(track.artist);

      Map<dynamic, dynamic>? bestMatch;
      var bestScore = -1.0;

      for (final item in results.whereType<Map<dynamic, dynamic>>()) {
        final art100 = (item['artworkUrl100'] as String? ?? '').trim();
        if (art100.isEmpty) continue;

        final rTitle = normalizeRecommendationTitle(
          item['trackName'] as String? ?? '',
        );
        final rArtist = canonicalArtistKey(
          item['artistName'] as String? ?? '',
        );

        var score = 0.0;
        if (normTitle.isNotEmpty && rTitle == normTitle) {
          score += 3.0;
        } else if (normTitle.isNotEmpty &&
            (rTitle.contains(normTitle) || normTitle.contains(rTitle))) {
          score += 1.8;
        }

        if (normArtist.isNotEmpty && rArtist == normArtist) {
          score += 2.5;
        } else if (normArtist.isNotEmpty &&
            (rArtist.contains(normArtist) || normArtist.contains(rArtist))) {
          score += 1.4;
        }

        if (score > bestScore) {
          bestScore = score;
          bestMatch = item;
        }
      }

      if (bestMatch == null || bestScore < 2.2) return null;
      final artUrl = (bestMatch['artworkUrl100'] as String).trim();
      if (_itunesResRegex.hasMatch(artUrl)) {
        return artUrl.replaceAll(_itunesResRegex, '1200x1200bb');
      }
      return artUrl;
    } catch (_) {
      return null;
    }
  }

  String _cacheKey(Track track) {
    final cleaned = cleanArtworkKey(track.title, track.artist);
    return cleaned.isNotEmpty ? cleaned : track.id;
  }

  void _putCache(String key, String url) {
    if (key.isEmpty || url.isEmpty) return;
    _memoryCache.remove(key);
    _memoryCache[key] = url;
    while (_memoryCache.length > maxMemoryCacheEntries) {
      _memoryCache.remove(_memoryCache.keys.first);
    }
  }
}
