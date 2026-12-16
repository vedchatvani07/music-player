import 'dart:convert';

import 'package:dio/dio.dart';

import '../../core/constants/app_constants.dart';
import '../db/daos/library_dao.dart';
import '../db/daos/tracks_dao.dart';
import '../models/track.dart';
import '../providers/audio_provider.dart';

class SpotifyImportException implements Exception {
  const SpotifyImportException(this.message);
  final String message;

  @override
  String toString() => message;
}

class ImportedPlaylistResult {
  const ImportedPlaylistResult({
    required this.playlistId,
    required this.name,
    required this.trackCount,
    this.artworkUrl,
  });

  final String playlistId;
  final String name;
  final int trackCount;
  final String? artworkUrl;
}

/// Auth-free public Spotify playlist importer writing instant `spotify_import`
/// placeholder rows into Drift for lazy playback resolution by `StreamResolver`.
class SpotifyImporter {
  SpotifyImporter({
    Dio? dio,
    required this._tracksDao,
    required this._libraryDao,
  }) : _dio =
           dio ??
           Dio(
             BaseOptions(
               connectTimeout: AppConstants.defaultNetworkTimeout,
               receiveTimeout: AppConstants.defaultNetworkTimeout,
             ),
           );

  final Dio _dio;
  final TracksDao _tracksDao;
  final LibraryDao _libraryDao;

  static final RegExp _urlPlaylistRegex = RegExp(
    r'open\.spotify\.com/(?:embed/)?playlist/([A-Za-z0-9]{10,})',
    caseSensitive: false,
  );
  static final RegExp _uriPlaylistRegex = RegExp(
    r'^spotify:playlist:([A-Za-z0-9]{10,})$',
    caseSensitive: false,
  );
  static final RegExp _nextDataRegex = RegExp(
    r'<script[^>]*id="__NEXT_DATA__"[^>]*>(.*?)</script>',
    dotAll: true,
    caseSensitive: false,
  );

  /// Extracts a Spotify playlist ID from share URLs, embed URLs, or URIs.
  static String? extractPlaylistId(String input) {
    final trimmed = input.trim();
    if (trimmed.isEmpty) return null;

    final uriMatch = _uriPlaylistRegex.firstMatch(trimmed);
    if (uriMatch != null) return uriMatch.group(1);

    final urlMatch = _urlPlaylistRegex.firstMatch(trimmed);
    if (urlMatch != null) return urlMatch.group(1);

    return null;
  }

  /// Imports a public Spotify playlist into Drift immediately without auth.
  Future<ImportedPlaylistResult> importPlaylist(
    String urlOrUri, {
    CancelToken? cancelToken,
  }) async {
    final playlistId = extractPlaylistId(urlOrUri);
    if (playlistId == null) {
      throw const SpotifyImportException(
        'Please paste a valid Spotify playlist link',
      );
    }

    final embedUrl = 'https://open.spotify.com/embed/playlist/$playlistId';
    final pageUrl = 'https://open.spotify.com/playlist/$playlistId';

    _ParsedSpotifyPlaylist? parsed = await _fetchAndParsePage(
      embedUrl,
      cancelToken: cancelToken,
    );

    if (parsed == null || parsed.tracks.isEmpty) {
      if (!(cancelToken?.isCancelled ?? false)) {
        final fallbackParsed = await _fetchAndParsePage(
          pageUrl,
          cancelToken: cancelToken,
        );
        if (fallbackParsed != null && fallbackParsed.tracks.isNotEmpty) {
          parsed = fallbackParsed;
        }
      }
    }

    if (parsed == null || parsed.tracks.isEmpty) {
      throw const SpotifyImportException(
        'Could not load this playlist. Make sure it is set to public',
      );
    }

    final canonicalPlaylistId = 'spotify_pl_$playlistId';

    await _tracksDao.upsertTracks(parsed.tracks);
    await _libraryDao.upsertPlaylist(
      id: canonicalPlaylistId,
      name: parsed.name,
      description: parsed.description,
      artworkUrl: parsed.artworkUrl,
      sourceUrl: pageUrl,
    );
    await _libraryDao.replacePlaylistTracks(
      playlistId: canonicalPlaylistId,
      trackIds: parsed.tracks.map((t) => t.id).toList(growable: false),
    );

    return ImportedPlaylistResult(
      playlistId: canonicalPlaylistId,
      name: parsed.name,
      trackCount: parsed.tracks.length,
      artworkUrl: parsed.artworkUrl,
    );
  }

  Future<_ParsedSpotifyPlaylist?> _fetchAndParsePage(
    String targetUrl, {
    CancelToken? cancelToken,
  }) async {
    try {
      final resp = await _dio.get<String>(
        targetUrl,
        cancelToken: cancelToken,
        options: Options(
          responseType: ResponseType.plain,
          headers: const {
            'User-Agent':
                'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 Chrome/126.0.0.0 Safari/537.36',
            'Accept-Language': 'en-US,en;q=0.9',
          },
        ),
      );

      final html = resp.data;
      if (html == null || html.isEmpty) return null;

      final nextMatch = _nextDataRegex.firstMatch(html);
      if (nextMatch != null) {
        final jsonStr = nextMatch.group(1)?.trim();
        if (jsonStr != null && jsonStr.isNotEmpty) {
          final parsed = _parseNextDataJson(jsonStr);
          if (parsed != null && parsed.tracks.isNotEmpty) {
            return parsed;
          }
        }
      }

      return _parseInitialStateFallback(html);
    } on DioException {
      return null;
    } catch (_) {
      return null;
    }
  }

  _ParsedSpotifyPlaylist? _parseNextDataJson(String rawJson) {
    try {
      final decoded = jsonDecode(rawJson);
      if (decoded is! Map) return null;
      final root = decoded.cast<String, dynamic>();

      final entity =
          (((root['props'] as Map?)?['pageProps'] as Map?)?['state'] as Map?)?[
              'data']?['entity'];
      if (entity is! Map) return null;

      return _extractFromEntityMap(entity.cast<String, dynamic>());
    } catch (_) {
      return null;
    }
  }

  _ParsedSpotifyPlaylist? _parseInitialStateFallback(String html) {
    // Spotify occasionally embeds `initialState` base64 JSON in <script id="initial-state">
    final initMatch = RegExp(
      r'''<script[^>]*id=["']initial-state["'][^>]*>([^<]+)</script>''',
      caseSensitive: false,
    ).firstMatch(html);
    if (initMatch == null) return null;
    try {
      final rawB64 = initMatch.group(1)!.trim();
      final decodedStr = utf8.decode(base64Decode(rawB64));
      final root = jsonDecode(decodedStr);
      if (root is Map<String, dynamic>) {
        final entity = _findEntityWithTrackList(root);
        if (entity != null) return _extractFromEntityMap(entity);
      }
    } catch (_) {}
    return null;
  }

  Map<String, dynamic>? _findEntityWithTrackList(dynamic node) {
    if (node is Map) {
      if (node.containsKey('trackList') && node['trackList'] is List) {
        return node.cast<String, dynamic>();
      }
      for (final val in node.values) {
        final hit = _findEntityWithTrackList(val);
        if (hit != null) return hit;
      }
    } else if (node is List) {
      for (final item in node) {
        final hit = _findEntityWithTrackList(item);
        if (hit != null) return hit;
      }
    }
    return null;
  }

  _ParsedSpotifyPlaylist? _extractFromEntityMap(Map<String, dynamic> entity) {
    final name = decodeHtmlEntities(
      (entity['name'] as String? ?? entity['title'] as String? ?? 'Imported Playlist')
          .trim(),
    );
    final description = (entity['description'] as String?)?.trim();
    final playlistCover = _extractArtwork(entity);

    final rawList = (entity['trackList'] as List<dynamic>?) ??
        ((entity['tracks'] as Map?)?['items'] as List<dynamic>?) ??
        const [];

    final parsedTracks = <Track>[];
    for (var i = 0; i < rawList.length; i++) {
      final rawItem = rawList[i];
      if (rawItem is! Map) continue;
      final item =
          (rawItem['track'] is Map ? rawItem['track'] as Map : rawItem)
              .cast<String, dynamic>();

      final title = decodeHtmlEntities(
        (item['title'] as String? ?? item['name'] as String? ?? '').trim(),
      );
      if (title.isEmpty) continue;

      final artist = _extractArtistString(item);
      final durationMs =
          (item['duration'] as num?)?.toInt() ??
          (item['duration_ms'] as num?)?.toInt() ??
          0;
      final album = _extractAlbumName(item);
      final trackArtwork = _extractArtwork(item) ?? playlistCover;

      final spotifyId = _extractSpotifyTrackId(item, '$title::$artist::$i');
      parsedTracks.add(
        Track(
          id: 'sp:$spotifyId',
          title: title,
          artist: artist,
          album: album,
          durationMs: durationMs,
          artworkUrl: trackArtwork,
          source: 'spotify_import',
          sourceId: spotifyId,
        ),
      );
    }

    if (parsedTracks.isEmpty) return null;
    return _ParsedSpotifyPlaylist(
      name: name,
      description: description,
      artworkUrl: playlistCover,
      tracks: parsedTracks,
    );
  }

  String _extractArtistString(Map<String, dynamic> item) {
    final subtitle = (item['subtitle'] as String? ?? '').trim();
    if (subtitle.isNotEmpty) return decodeHtmlEntities(subtitle);

    final artists = item['artists'] as List<dynamic>?;
    if (artists != null && artists.isNotEmpty) {
      final names = artists
          .whereType<Map>()
          .map((a) => decodeHtmlEntities((a['name'] as String? ?? '').trim()))
          .where((n) => n.isNotEmpty)
          .toList(growable: false);
      if (names.isNotEmpty) return names.join(', ');
    }
    return 'Unknown Artist';
  }

  String? _extractAlbumName(Map<String, dynamic> item) {
    final rawAlbum = item['album'];
    if (rawAlbum is String && rawAlbum.trim().isNotEmpty) {
      return decodeHtmlEntities(rawAlbum.trim());
    }
    if (rawAlbum is Map) {
      final name = (rawAlbum['name'] as String? ?? '').trim();
      if (name.isNotEmpty) return decodeHtmlEntities(name);
    }
    return null;
  }

  String? _extractArtwork(Map<String, dynamic> map) {
    final coverArt = map['coverArt'];
    if (coverArt is Map) {
      final sources = coverArt['sources'] as List<dynamic>?;
      if (sources != null && sources.isNotEmpty) {
        final first = sources.first;
        if (first is Map && first['url'] is String) {
          return first['url'] as String;
        }
      }
    }
    final images = map['images'] as List<dynamic>?;
    if (images != null && images.isNotEmpty) {
      final first = images.first;
      if (first is Map && first['url'] is String) {
        return first['url'] as String;
      }
    }
    final album = map['album'];
    if (album is Map) {
      return _extractArtwork(album.cast<String, dynamic>());
    }
    return null;
  }

  String _extractSpotifyTrackId(Map<String, dynamic> item, String fallbackKey) {
    final uri = (item['uri'] as String? ?? '').trim();
    if (uri.startsWith('spotify:track:')) {
      return uri.substring('spotify:track:'.length);
    }
    final directId = (item['id'] as String? ?? '').trim();
    if (directId.isNotEmpty) return directId;

    // Deterministic FNV-1a 32-bit hex ID fallback
    var hash = 0x811c9dc5;
    for (final code in fallbackKey.codeUnits) {
      hash ^= code;
      hash = (hash * 0x01000193) & 0xFFFFFFFF;
    }
    return hash.toRadixString(16).padLeft(8, '0');
  }
}

class _ParsedSpotifyPlaylist {
  const _ParsedSpotifyPlaylist({
    required this.name,
    required this.tracks,
    this.description,
    this.artworkUrl,
  });

  final String name;
  final String? description;
  final String? artworkUrl;
  final List<Track> tracks;
}
