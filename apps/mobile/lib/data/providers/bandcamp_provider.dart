import 'dart:convert';

import 'package:dio/dio.dart';

import '../models/track.dart';
import 'audio_provider.dart';

/// Pure Dart Bandcamp public track search and direct `mp3-128` stream extractor
/// ported from Desktop's `bandcamp.rs`, capped at a strict 3000ms timeout.
class BandcampProvider implements AudioSourceProvider {
  BandcampProvider({Dio? dio})
    : _dio =
          dio ??
          Dio(
            BaseOptions(
              connectTimeout: _timeout,
              receiveTimeout: _timeout,
              sendTimeout: _timeout,
            ),
          );

  static const Duration _timeout = Duration(milliseconds: 3000);
  static const String _searchUrl = 'https://bandcamp.com/search';
  static const String _userAgent =
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/130.0.0.0 Safari/537.36';

  static final RegExp _searchItemRegex = RegExp(
    r'<li[^>]*class="[^"]*searchresult[^"]*"[^>]*>(.*?)</li>',
    dotAll: true,
    caseSensitive: false,
  );
  static final RegExp _itemUrlRegex = RegExp(
    r'class="itemurl"[^>]*>.*?href="(https?://[^"]+\.bandcamp\.com/track/[^"?]+)',
    dotAll: true,
    caseSensitive: false,
  );
  static final RegExp _anyTrackUrlRegex = RegExp(
    r'''(https?://[a-zA-Z0-9\-_.]+\.bandcamp\.com/track/[a-zA-Z0-9\-_]+)''',
    caseSensitive: false,
  );
  static final RegExp _headingRegex = RegExp(
    r'class="heading"[^>]*>\s*<a[^>]*>(.*?)</a>',
    dotAll: true,
    caseSensitive: false,
  );
  static final RegExp _subheadRegex = RegExp(
    r'class="subhead"[^>]*>(.*?)</div>',
    dotAll: true,
    caseSensitive: false,
  );
  static final RegExp _artRegex = RegExp(
    r'<img[^>]*src="(https?://[^"]+)"',
    caseSensitive: false,
  );
  static final RegExp _tralbumRegex = RegExp(
    r'data-tralbum="([^"]+)"',
    caseSensitive: false,
  );
  static final RegExp _mp3FallbackRegex = RegExp(
    r'"mp3-128"\s*:\s*"(https?:[^"]+)"',
    caseSensitive: false,
  );

  final Dio _dio;

  @override
  String get sourceKey => 'bandcamp';

  @override
  Future<List<Track>> search(
    String query, {
    int limit = 20,
    CancelToken? cancelToken,
  }) async {
    final trimmed = query.trim();
    if (trimmed.isEmpty) return const [];
    if (cancelToken?.isCancelled ?? false) return const [];

    try {
      final resp = await _dio
          .get<String>(
            _searchUrl,
            cancelToken: cancelToken,
            queryParameters: {'q': trimmed, 'item_type': 't'},
            options: Options(
              responseType: ResponseType.plain,
              sendTimeout: _timeout,
              receiveTimeout: _timeout,
              headers: const {'User-Agent': _userAgent},
            ),
          )
          .timeout(_timeout);

      final html = resp.data;
      if (html == null || html.isEmpty) return const [];

      final results = <Track>[];
      final seenUrls = <String>{};

      for (final match in _searchItemRegex.allMatches(html)) {
        if (results.length >= limit) break;
        final block = match.group(1) ?? '';
        final urlMatch =
            _itemUrlRegex.firstMatch(block) ??
            _anyTrackUrlRegex.firstMatch(block);
        final trackUrl = urlMatch?.group(1)?.split('?').first.trim();
        if (trackUrl == null ||
            trackUrl.isEmpty ||
            !seenUrls.add(trackUrl)) {
          continue;
        }

        final rawTitle = _stripHtmlTags(
          _headingRegex.firstMatch(block)?.group(1) ?? '',
        );
        final rawSubhead = _stripHtmlTags(
          _subheadRegex.firstMatch(block)?.group(1) ?? '',
        );
        final artist = _parseArtistFromSubhead(rawSubhead);
        final artUrl = _artRegex.firstMatch(block)?.group(1)?.trim();

        results.add(
          Track(
            id: 'bc:${trackUrl.hashCode.toUnsigned(32).toRadixString(36)}',
            title: rawTitle.isNotEmpty ? decodeHtmlEntities(rawTitle) : trimmed,
            artist: artist.isNotEmpty
                ? decodeHtmlEntities(artist)
                : 'Bandcamp Artist',
            durationMs: 0,
            artworkUrl: artUrl,
            source: sourceKey,
            sourceId: trackUrl,
          ),
        );
      }

      if (results.isEmpty) {
        final fallbackUrl = extractTrackUrl(html);
        if (fallbackUrl != null) {
          results.add(
            Track(
              id: 'bc:${fallbackUrl.hashCode.toUnsigned(32).toRadixString(36)}',
              title: trimmed,
              artist: 'Bandcamp Artist',
              durationMs: 0,
              source: sourceKey,
              sourceId: fallbackUrl,
            ),
          );
        }
      }

      return results;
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
    if (cancelToken?.isCancelled ?? false) return null;

    var trackUrl = track.source == sourceKey && track.sourceId.startsWith('http')
        ? track.sourceId.trim()
        : '';

    if (trackUrl.isEmpty) {
      final matches = await search(
        buildCleanSearchQuery(track),
        limit: 3,
        cancelToken: cancelToken,
      );
      if (matches.isEmpty) return null;
      trackUrl = matches.first.sourceId;
    }

    if (trackUrl.isEmpty || (cancelToken?.isCancelled ?? false)) return null;

    try {
      final resp = await _dio
          .get<String>(
            trackUrl,
            cancelToken: cancelToken,
            options: Options(
              responseType: ResponseType.plain,
              sendTimeout: _timeout,
              receiveTimeout: _timeout,
              headers: const {'User-Agent': _userAgent},
            ),
          )
          .timeout(_timeout);

      final html = resp.data;
      if (html == null || html.isEmpty) return null;

      final streamUrl = extractStreamUrlFromHtml(html);
      if (streamUrl == null || streamUrl.isEmpty) return null;

      return ResolvedStream(
        uri: streamUrl,
        isLocal: false,
        format: 'mp3',
        bitrateKbps: 128,
        headers: const {'User-Agent': _userAgent},
        source: sourceKey,
      );
    } catch (_) {
      return null;
    }
  }

  /// Extracts the first `*.bandcamp.com/track/*` URL matching Desktop's parser.
  static String? extractTrackUrl(String html) {
    final itemMatch = _itemUrlRegex.firstMatch(html);
    if (itemMatch != null) {
      return itemMatch.group(1)?.split('?').first.trim();
    }
    final anyMatch = _anyTrackUrlRegex.firstMatch(html);
    return anyMatch?.group(1)?.split('?').first.trim();
  }

  /// Extracts `mp3-128` direct stream URL from `data-tralbum` JSON or HTML fallback.
  static String? extractStreamUrlFromHtml(String html) {
    final tralbumMatch = _tralbumRegex.firstMatch(html);
    if (tralbumMatch != null) {
      final unescaped = decodeHtmlEntities(tralbumMatch.group(1) ?? '');
      try {
        final decoded = jsonDecode(unescaped);
        if (decoded is Map) {
          final trackInfo = decoded['trackinfo'];
          if (trackInfo is List && trackInfo.isNotEmpty) {
            final first = trackInfo.first;
            if (first is Map) {
              final fileMap = first['file'];
              if (fileMap is Map) {
                final mp3 = (fileMap['mp3-128'] as String? ?? '').trim();
                if (mp3.startsWith('http')) {
                  return mp3;
                }
              }
            }
          }
        }
      } catch (_) {}
    }

    final fallbackMatch = _mp3FallbackRegex.firstMatch(html);
    if (fallbackMatch != null) {
      final rawUrl = fallbackMatch.group(1)!.replaceAll(r'\/', '/').trim();
      if (rawUrl.startsWith('http')) {
        return rawUrl;
      }
    }
    return null;
  }

  static String _stripHtmlTags(String raw) {
    return raw.replaceAll(RegExp(r'<[^>]*>'), ' ').replaceAll(RegExp(r'\s+'), ' ').trim();
  }

  static String _parseArtistFromSubhead(String subhead) {
    final cleaned = subhead.trim();
    final byMatch = RegExp(
      r'^by\s+(.+?)(?:\s+from\s+.+)?$',
      caseSensitive: false,
    ).firstMatch(cleaned);
    if (byMatch != null) {
      return byMatch.group(1)?.trim() ?? '';
    }
    return cleaned;
  }
}
