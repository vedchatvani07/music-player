import 'dart:async';
import 'dart:convert';
import 'dart:isolate';
import 'dart:math' as math;

import 'package:dio/dio.dart';

import '../../core/constants/app_constants.dart';
import '../../core/utils/track_normalization.dart';
import '../db/daos/library_dao.dart';
import '../db/daos/tracks_dao.dart';
import '../models/track.dart';
import '../providers/audio_provider.dart';
import '../providers/stream_resolver.dart';

enum SpotifyEntityType { playlist, album, track }

class ParsedSpotifyLink {
  const ParsedSpotifyLink({
    required this.type,
    required this.id,
  });

  final SpotifyEntityType type;
  final String id;

  String get webUrl => 'https://open.spotify.com/${type.name}/$id';
  String get embedUrl => 'https://open.spotify.com/embed/${type.name}/$id';
}

class SpotifyImportOutcome {
  const SpotifyImportOutcome({
    required this.type,
    required this.sourceId,
    required this.title,
    required this.tracks,
    required this.matchedCount,
    required this.totalCount,
    this.playlistId,
    this.artworkUrl,
    this.creator,
  });

  final SpotifyEntityType type;
  final String sourceId;
  final String? playlistId;
  final String title;
  final String? artworkUrl;
  final String? creator;
  final List<Track> tracks;
  final int matchedCount;
  final int totalCount;
}

class SpotifyServiceException implements Exception {
  const SpotifyServiceException(this.message);
  final String message;

  @override
  String toString() => message;
}

/// Credential-free Spotify Playlist, Album, and Track importer parsing public
/// embed/oEmbed metadata, matching tracks via [StreamResolver] (max 3 workers),
/// and persisting collections in [TracksDao] + [LibraryDao].
class SpotifyImportService {
  SpotifyImportService({
    Dio? dio,
    required this._tracksDao,
    required this._libraryDao,
    required this._streamResolver,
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
  final StreamResolver _streamResolver;

  static final RegExp _urlRegex = RegExp(
    r'open\.spotify\.com/(?:intl-[a-z-]+/)?(?:embed/)?(playlist|album|track)/([A-Za-z0-9]{10,})',
    caseSensitive: false,
  );
  static final RegExp _uriRegex = RegExp(
    r'^spotify:(playlist|album|track):([A-Za-z0-9]{10,})$',
    caseSensitive: false,
  );
  static final RegExp _nextDataRegex = RegExp(
    r'<script[^>]*id="__NEXT_DATA__"[^>]*>(.*?)</script>',
    dotAll: true,
    caseSensitive: false,
  );
  static final RegExp _initialStateRegex = RegExp(
    r'''<script[^>]*id=["']initial-state["'][^>]*>([^<]+)</script>''',
    caseSensitive: false,
  );

  static ParsedSpotifyLink? parseSpotifyLink(String input) {
    final trimmed = input.trim();
    if (trimmed.isEmpty) return null;

    final uriMatch = _uriRegex.firstMatch(trimmed);
    if (uriMatch != null) {
      return ParsedSpotifyLink(
        type: _parseType(uriMatch.group(1)!),
        id: uriMatch.group(2)!,
      );
    }

    final urlMatch = _urlRegex.firstMatch(trimmed);
    if (urlMatch != null) {
      return ParsedSpotifyLink(
        type: _parseType(urlMatch.group(1)!),
        id: urlMatch.group(2)!,
      );
    }
    return null;
  }

  static bool isSpotifyUrl(String input) => parseSpotifyLink(input) != null;

  static SpotifyEntityType _parseType(String raw) {
    switch (raw.toLowerCase()) {
      case 'album':
        return SpotifyEntityType.album;
      case 'track':
        return SpotifyEntityType.track;
      default:
        return SpotifyEntityType.playlist;
    }
  }

  /// Imports a public Spotify playlist, album, or track, matching tracks against
  /// MELØ's audio providers with bounded concurrency (3 workers).
  Future<SpotifyImportOutcome> importFromUrl(
    String rawInput, {
    bool persistToPlaylist = true,
    void Function(int completed, int total)? onProgress,
    CancelToken? cancelToken,
  }) async {
    var link = parseSpotifyLink(rawInput);
    final lowerInput = rawInput.toLowerCase();
    if (link == null ||
        lowerInput.contains('spotify.link') ||
        lowerInput.contains('spoti.fi')) {
      final resolved = await _resolveRedirectInput(
        rawInput,
        cancelToken: cancelToken,
      );
      if (resolved != null) {
        link = parseSpotifyLink(resolved) ?? link;
      }
    }
    if (link == null) {
      throw const SpotifyServiceException(
        'Please paste a valid Spotify link',
      );
    }

    _ExtractedEntity? extracted = await _fetchEmbedOrPage(
      link.embedUrl,
      link.type,
      cancelToken: cancelToken,
    );

    final needsMore =
        extracted == null ||
        extracted.tracks.isEmpty ||
        (link.type != SpotifyEntityType.track &&
            extracted.tracks.length <= 1);
    if (needsMore && !(cancelToken?.isCancelled ?? false)) {
      final pageExtracted = await _fetchEmbedOrPage(
        link.webUrl,
        link.type,
        cancelToken: cancelToken,
      );
      if (pageExtracted != null &&
          pageExtracted.tracks.length > (extracted?.tracks.length ?? 0)) {
        extracted = pageExtracted;
      }
    }

    if (extracted == null || extracted.tracks.isEmpty) {
      if (!(cancelToken?.isCancelled ?? false)) {
        extracted = await _fetchOembedFallback(
          link,
          cancelToken: cancelToken,
        );
      }
    }

    if (extracted == null || extracted.tracks.isEmpty) {
      throw SpotifyServiceException(
        link.type == SpotifyEntityType.track
            ? 'Couldn\'t load this Spotify link. Make sure it is public'
            : "Couldn't read tracks — make sure the playlist is set to Public",
      );
    }
    if (link.type != SpotifyEntityType.track &&
        extracted.tracks.length <= 1) {
      throw const SpotifyServiceException(
        "Couldn't read tracks — make sure the playlist is set to Public",
      );
    }

    final total = extracted.tracks.length;
    onProgress?.call(0, total);

    final seeds = extracted.tracks;
    final matched = List<Track?>.filled(total, null);
    final pending = <Track>[];
    var matchedCount = 0;
    var processedCount = 0;
    var nextIdx = 0;
    var lastDispatchMs = 0;

    Future<void> flushPending() async {
      if (pending.isEmpty) return;
      final chunk = List<Track>.from(pending);
      pending.clear();
      try {
        await _tracksDao.upsertTracks(chunk);
      } catch (_) {}
    }

    Future<void> matchWorker() async {
      while (!(cancelToken?.isCancelled ?? false)) {
        final idx = nextIdx++;
        if (idx >= total) break;
        final nowMs = DateTime.now().millisecondsSinceEpoch;
        if (lastDispatchMs != 0) {
          final wait = 200 - (nowMs - lastDispatchMs);
          if (wait > 0) {
            await Future<void>.delayed(Duration(milliseconds: wait));
          }
        }
        lastDispatchMs = DateTime.now().millisecondsSinceEpoch;
        if (idx >= total) break;
        final seedTrack = seeds[idx];
        var storedTrack = seedTrack;
        try {
          final cleanTitle = _cleanMatchTitle(seedTrack.title);
          final query =
              '${cleanTitle.isEmpty ? seedTrack.title : cleanTitle} ${extractPrimaryArtist(seedTrack.artist)}'
                  .trim();
          final candidates = await _streamResolver
              .searchAll(query, limitPerProvider: 5, cancelToken: cancelToken)
              .timeout(const Duration(seconds: 6))
              .catchError((_) => const <Track>[]);
          final best = findBestTrackMatch(
            seedTrack,
            candidates,
            maxDurationDeltaMs: 15000,
          );
          if (best != null) {
            storedTrack = best.copyWith(
              artworkUrl:
                  (best.artworkUrl != null && best.artworkUrl!.isNotEmpty)
                      ? best.artworkUrl
                      : seedTrack.artworkUrl,
              album: best.album ?? seedTrack.album,
            );
            matchedCount++;
          }
        } catch (_) {
          // Keep sp: placeholder so import never drops tracks or stalls.
        } finally {
          matched[idx] = storedTrack;
          pending.add(storedTrack);
          if (pending.length >= 10) await flushPending();
          processedCount++;
          onProgress?.call(processedCount, total);
        }
      }
    }

    final workerCount = math.min(2, total);
    await Future.wait([
      for (var w = 0; w < workerCount; w++) matchWorker(),
    ]);
    await flushPending();

    if (cancelToken?.isCancelled ?? false) {
      throw const SpotifyServiceException('Import canceled');
    }

    // Deduplicate matched tracks while preserving order.
    final deduped = <Track>[];
    final seenIds = <String>{};
    for (final t in matched) {
      if (t != null && seenIds.add(t.id)) {
        deduped.add(t);
      }
    }

    await _tracksDao.upsertTracks(deduped);

    String? playlistId;
    if (persistToPlaylist &&
        (link.type == SpotifyEntityType.playlist ||
            link.type == SpotifyEntityType.album)) {
      playlistId = 'spotify_${link.type.name}_${link.id}';
      await _libraryDao.upsertPlaylist(
        id: playlistId,
        name: extracted.title,
        description: extracted.creator,
        artworkUrl: extracted.artworkUrl,
        sourceUrl: link.webUrl,
      );
      await _libraryDao.replacePlaylistTracks(
        playlistId: playlistId,
        trackIds: deduped.map((t) => t.id).toList(growable: false),
      );
    }

    return SpotifyImportOutcome(
      type: link.type,
      sourceId: link.id,
      playlistId: playlistId,
      title: extracted.title,
      artworkUrl: extracted.artworkUrl,
      creator: extracted.creator,
      tracks: deduped,
      matchedCount: matchedCount,
      totalCount: total,
    );
  }

  Future<String?> _resolveRedirectInput(
    String raw, {
    CancelToken? cancelToken,
  }) async {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return null;
    try {
      final resp = await _dio.get<String>(
        trimmed,
        cancelToken: cancelToken,
        options: Options(
          responseType: ResponseType.plain,
          followRedirects: true,
          maxRedirects: 5,
          validateStatus: (s) => s != null && s < 400,
          sendTimeout: const Duration(seconds: 10),
          receiveTimeout: const Duration(seconds: 10),
          headers: const {
            'User-Agent':
                'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36',
          },
        ),
      );
      final finalUri = resp.realUri.toString();
      return finalUri.isEmpty ? null : finalUri;
    } catch (_) {
      return null;
    }
  }

  static String _cleanMatchTitle(String raw) {
    return raw
        .replaceAll(RegExp(r'\(feat\.?[^)]*\)', caseSensitive: false), ' ')
        .replaceAll(RegExp(r'\[feat\.?[^\]]*\]', caseSensitive: false), ' ')
        .replaceAll(RegExp(r'\[From\s+"[^\]]*\]', caseSensitive: false), ' ')
        .replaceAll(RegExp(r'\(From\s+"[^)]*\)', caseSensitive: false), ' ')
        .replaceAll(
          RegExp(r'\s*-\s*remaster(?:ed)?.*$', caseSensitive: false),
          '',
        )
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
  }

  Future<_ExtractedEntity?> _fetchEmbedOrPage(
    String targetUrl,
    SpotifyEntityType type, {
    CancelToken? cancelToken,
  }) async {
    try {
      final resp = await _dio.get<String>(
        targetUrl,
        cancelToken: cancelToken,
        options: Options(
          responseType: ResponseType.plain,
          sendTimeout: const Duration(seconds: 10),
          receiveTimeout: const Duration(seconds: 10),
          headers: const {
            'User-Agent':
                'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36',
            'Accept-Language': 'en-US,en;q=0.9',
          },
        ),
      );

      final html = resp.data;
      if (html == null || html.isEmpty) return null;

      for (final nextMatch in _nextDataRegex.allMatches(html)) {
        final jsonStr = nextMatch.group(1)?.trim();
        if (jsonStr == null || jsonStr.isEmpty) continue;
        final parsed = await _parseNextDataAsync(
          jsonStr,
          type,
          linkId: null,
        );
        if (parsed != null && parsed.tracks.isNotEmpty) {
          return await _paginateRemainingSpotifyTracks(
            parsed,
            cancelToken: cancelToken,
          );
        }
      }

      // Layer 2: recursively search any embedded JSON script for trackList.
      final fallbackJson = await _parseEmbeddedJsonTracks(html, type);
      if (fallbackJson != null && fallbackJson.tracks.isNotEmpty) {
        return await _paginateRemainingSpotifyTracks(
          fallbackJson,
          cancelToken: cancelToken,
        );
      }

      final initMatch = _initialStateRegex.firstMatch(html);
      if (initMatch != null) {
        try {
          final decoded = utf8.decode(base64Decode(initMatch.group(1)!.trim()));
          final parsed = await _parseInitialStateAsync(decoded, type);
          if (parsed != null && parsed.tracks.isNotEmpty) {
            return await _paginateRemainingSpotifyTracks(
              parsed,
              cancelToken: cancelToken,
            );
          }
        } catch (_) {}
      }
    } catch (_) {}
    return null;
  }

  static final RegExp _jsonScriptRegex = RegExp(
    r'''<script[^>]*type=["']application/json["'][^>]*>([\s\S]*?)</script>''',
    caseSensitive: false,
  );

  Future<_ExtractedEntity?> _parseEmbeddedJsonTracks(
    String html,
    SpotifyEntityType type,
  ) async {
    for (final match in _jsonScriptRegex.allMatches(html)) {
      final raw = match.group(1)?.trim();
      if (raw == null || raw.isEmpty || raw.length > 4000000) continue;
      try {
        final decoded = jsonDecode(raw);
        final entity = _findEntityMap(decoded);
        if (entity == null) continue;
        final parsed = _extractEntity(entity, type);
        if (parsed != null && parsed.tracks.isNotEmpty) return parsed;
      } catch (_) {}
    }
    return null;
  }

  Future<_ExtractedEntity?> _fetchOembedFallback(
    ParsedSpotifyLink link, {
    CancelToken? cancelToken,
  }) async {
    try {
      final resp = await _dio.get<Map<String, dynamic>>(
        'https://open.spotify.com/oembed',
        queryParameters: {'url': link.webUrl},
        cancelToken: cancelToken,
      );
      final data = resp.data;
      if (data == null) return null;
      final title = decodeHtmlEntities(
        (data['title'] as String? ?? '').trim(),
      );
      if (title.isEmpty) return null;
      final thumb = (data['thumbnail_url'] as String?)?.trim();
      final author = decodeHtmlEntities(
        (data['author_name'] as String? ?? '').trim(),
      );

      if (link.type == SpotifyEntityType.track) {
        return _ExtractedEntity(
          title: title,
          artworkUrl: thumb,
          creator: author.isNotEmpty ? author : null,
          tracks: [
            Track(
              id: 'sp:${link.id}',
              title: title,
              artist: author.isNotEmpty ? author : 'Unknown Artist',
              durationMs: 0,
              artworkUrl: thumb,
              source: 'spotify_import',
              sourceId: link.id,
            ),
          ],
        );
      }
    } catch (_) {}
    return null;
  }

  Future<_ExtractedEntity> _paginateRemainingSpotifyTracks(
    _ExtractedEntity seed, {
    CancelToken? cancelToken,
  }) async {
    var nextUrl = seed.nextUrl;
    if (nextUrl == null || nextUrl.isEmpty) return seed;

    final allTracks = List<Track>.from(seed.tracks);
    final seenIds = allTracks.map((t) => t.id).toSet();
    final visitedUrls = <String>{};

    const maxPages = 50;
    for (var page = 0;
        page < maxPages &&
            nextUrl != null &&
            nextUrl.isNotEmpty &&
            visitedUrls.add(nextUrl);
        page++) {
      if (cancelToken?.isCancelled ?? false) break;
      try {
        final resp = await _dio.get<dynamic>(
          nextUrl,
          cancelToken: cancelToken,
          options: Options(
            headers: {
              'User-Agent':
                  'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 Chrome/131.0.0.0 Safari/537.36',
              'Accept-Language': 'en-US,en;q=0.9',
              if (seed.accessToken != null && seed.accessToken!.isNotEmpty)
                'Authorization': 'Bearer ${seed.accessToken}',
            },
          ),
        );
        final raw = resp.data;
        final Map<String, dynamic>? pageMap = raw is Map<String, dynamic>
            ? raw
            : (raw is Map
                ? raw.cast<String, dynamic>()
                : (raw is String && raw.trim().isNotEmpty
                    ? (jsonDecode(raw) as Map?)?.cast<String, dynamic>()
                    : null));
        if (pageMap == null) break;

        final rawItems =
            (pageMap['items'] as List<dynamic>?) ??
            (pageMap['trackList'] as List<dynamic>?) ??
            const <dynamic>[];
        if (rawItems.isEmpty) break;

        for (var i = 0; i < rawItems.length; i++) {
          final rawItem = rawItems[i];
          if (rawItem is! Map) continue;
          final item =
              (rawItem['track'] is Map ? rawItem['track'] as Map : rawItem)
                  .cast<String, dynamic>();
          final track = _parseTrackItem(
            item,
            fallbackArtwork: seed.artworkUrl,
            index: allTracks.length + i,
          );
          if (track != null && seenIds.add(track.id)) {
            allTracks.add(track);
          }
        }
        nextUrl = (pageMap['next'] as String?)?.trim();
      } catch (_) {
        break;
      }
    }

    return _ExtractedEntity(
      title: seed.title,
      artworkUrl: seed.artworkUrl,
      creator: seed.creator,
      tracks: allTracks,
    );
  }

  Future<_ExtractedEntity?> _parseNextDataAsync(
    String rawJson,
    SpotifyEntityType type, {
    String? linkId,
  }) async {
    if (rawJson.length > 16384) {
      return Isolate.run(() => _parseNextData(rawJson, type));
    }
    return _parseNextData(rawJson, type);
  }

  Future<_ExtractedEntity?> _parseInitialStateAsync(
    String rawJson,
    SpotifyEntityType type,
  ) async {
    _ExtractedEntity? decode() {
      try {
        final root = jsonDecode(rawJson);
        if (root is! Map) return null;
        final entity = _findEntityMap(root.cast<String, dynamic>());
        if (entity == null) return null;
        return _extractEntity(entity, type);
      } catch (_) {
        return null;
      }
    }

    if (rawJson.length > 16384) {
      return Isolate.run(decode);
    }
    return decode();
  }

  static _ExtractedEntity? _parseNextData(
    String rawJson,
    SpotifyEntityType type,
  ) {
    try {
      final root = jsonDecode(rawJson);
      if (root is! Map) return null;
      final rootMap = root.cast<String, dynamic>();
      final pageProps = rootMap['props'] is Map
          ? (rootMap['props'] as Map)['pageProps'] as Map?
          : null;
      final state = pageProps?['state'] as Map?;
      final session =
          ((state?['settings'] as Map?)?['session'] as Map?) ??
          (pageProps?['session'] as Map?);
      final accessToken = (session?['accessToken'] as String?)?.trim();
      final entity =
          (state?['data'] as Map?)?['entity'] ??
          pageProps?['resource'] ??
          _findEntityMap(rootMap);
      if (entity is! Map) return null;
      return _extractEntity(
        entity.cast<String, dynamic>(),
        type,
        accessToken: accessToken,
      );
    } catch (_) {
      return null;
    }
  }

  static Map<String, dynamic>? _findEntityMap(dynamic node) {
    if (node is Map) {
      if (node.containsKey('trackList') ||
          (node.containsKey('name') && node.containsKey('artists'))) {
        return node.cast<String, dynamic>();
      }
      for (final val in node.values) {
        final hit = _findEntityMap(val);
        if (hit != null) return hit;
      }
    } else if (node is List) {
      for (final item in node) {
        final hit = _findEntityMap(item);
        if (hit != null) return hit;
      }
    }
    return null;
  }

  static _ExtractedEntity? _extractEntity(
    Map<String, dynamic> entity,
    SpotifyEntityType type, {
    String? accessToken,
  }) {
    final collectionTitle = decodeHtmlEntities(
      (entity['name'] as String? ?? entity['title'] as String? ?? '').trim(),
    );
    final artwork = _extractArtwork(entity);
    final creator = _extractCreator(entity);

    final tracksObj = entity['tracks'] is Map ? entity['tracks'] as Map : null;
    final rawList = (entity['trackList'] as List<dynamic>?) ??
        (tracksObj?['items'] as List<dynamic>?);
    final nextUrl =
        ((tracksObj?['next'] ?? entity['next']) as String?)?.trim();

    final parsedTracks = <Track>[];
    if (rawList != null && rawList.isNotEmpty) {
      for (var i = 0; i < rawList.length; i++) {
        final rawItem = rawList[i];
        if (rawItem is! Map) continue;
        final item =
            (rawItem['track'] is Map ? rawItem['track'] as Map : rawItem)
                .cast<String, dynamic>();
        final track = _parseTrackItem(
          item,
          fallbackAlbum: type == SpotifyEntityType.album ? collectionTitle : null,
          fallbackArtwork: artwork,
          index: i,
        );
        if (track != null) parsedTracks.add(track);
      }
    } else if (type == SpotifyEntityType.track) {
      final single = _parseTrackItem(
        entity,
        fallbackArtwork: artwork,
        index: 0,
      );
      if (single != null) parsedTracks.add(single);
    }

    if (parsedTracks.isEmpty) return null;
    return _ExtractedEntity(
      title: collectionTitle.isNotEmpty
          ? collectionTitle
          : parsedTracks.first.title,
      artworkUrl: artwork ?? parsedTracks.first.artworkUrl,
      creator: creator,
      tracks: parsedTracks,
      nextUrl: nextUrl,
      accessToken: accessToken,
    );
  }

  static Track? _parseTrackItem(
    Map<String, dynamic> item, {
    String? fallbackAlbum,
    String? fallbackArtwork,
    required int index,
  }) {
    final title = decodeHtmlEntities(
      (item['title'] as String? ?? item['name'] as String? ?? '').trim(),
    );
    if (title.isEmpty) return null;

    final artist = _extractArtists(item);
    final durationMs =
        (item['duration'] as num?)?.toInt() ??
        (item['duration_ms'] as num?)?.toInt() ??
        0;
    final album = _extractAlbumName(item) ?? fallbackAlbum;
    final art = _extractArtwork(item) ?? fallbackArtwork;
    final sid = _extractSpotifyId(item, '$title::$artist::$index');

    return Track(
      id: 'sp:$sid',
      title: title,
      artist: artist,
      album: album,
      durationMs: durationMs,
      artworkUrl: art,
      source: 'spotify_import',
      sourceId: sid,
    );
  }

  static String? _extractCreator(Map<String, dynamic> entity) {
    final subtitle = (entity['subtitle'] as String? ?? '').trim();
    if (subtitle.isNotEmpty) return decodeHtmlEntities(subtitle);
    final artists = entity['artists'] as List<dynamic>?;
    if (artists != null && artists.isNotEmpty) {
      final names = artists
          .whereType<Map>()
          .map((a) => decodeHtmlEntities((a['name'] as String? ?? '').trim()))
          .where((n) => n.isNotEmpty)
          .toList(growable: false);
      if (names.isNotEmpty) return names.join(', ');
    }
    return (entity['description'] as String?)?.trim();
  }

  static String _extractArtists(Map<String, dynamic> item) {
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

  static String? _extractAlbumName(Map<String, dynamic> item) {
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

  static String? _extractArtwork(Map<String, dynamic> map) {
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
    final visualIdentity = map['visualIdentity'];
    if (visualIdentity is Map) {
      final square = visualIdentity['squareCoverImage'];
      if (square is Map) {
        final image = square['image'] as Map?;
        final sources = image?['sources'] as List<dynamic>?;
        if (sources != null && sources.isNotEmpty) {
          final first = sources.first;
          if (first is Map && first['url'] is String) {
            return first['url'] as String;
          }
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

  static String _extractSpotifyId(Map<String, dynamic> item, String fallbackKey) {
    final uri = (item['uri'] as String? ?? '').trim();
    if (uri.startsWith('spotify:track:')) {
      return uri.substring('spotify:track:'.length);
    }
    final directId = (item['id'] as String? ?? '').trim();
    if (directId.isNotEmpty) return directId;

    var hash = 0x811c9dc5;
    for (final code in fallbackKey.codeUnits) {
      hash ^= code;
      hash = (hash * 0x01000193) & 0xFFFFFFFF;
    }
    return hash.toRadixString(16).padLeft(8, '0');
  }
}

class _ExtractedEntity {
  const _ExtractedEntity({
    required this.title,
    required this.tracks,
    this.artworkUrl,
    this.creator,
    this.nextUrl,
    this.accessToken,
  });

  final String title;
  final String? artworkUrl;
  final String? creator;
  final List<Track> tracks;
  final String? nextUrl;
  final String? accessToken;
}
