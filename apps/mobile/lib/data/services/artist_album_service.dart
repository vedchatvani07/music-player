import 'dart:async';

import 'package:dio/dio.dart';

import '../../core/constants/app_constants.dart';
import '../../core/utils/track_normalization.dart';
import '../models/track.dart';
import '../providers/stream_resolver.dart';

class ArtistSearchHit {
  const ArtistSearchHit({
    required this.id,
    required this.name,
    this.artworkUrl,
  });

  final String id;
  final String name;
  final String? artworkUrl;

  ArtistSearchHit copyWith({String? artworkUrl}) => ArtistSearchHit(
    id: id,
    name: name,
    artworkUrl: artworkUrl ?? this.artworkUrl,
  );
}

class AlbumSearchHit {
  const AlbumSearchHit({
    required this.id,
    required this.title,
    required this.artist,
    this.year,
    this.artworkUrl,
  });

  final String id;
  final String title;
  final String artist;
  final String? year;
  final String? artworkUrl;

  AlbumSearchHit copyWith({String? artworkUrl}) => AlbumSearchHit(
    id: id,
    title: title,
    artist: artist,
    year: year,
    artworkUrl: artworkUrl ?? this.artworkUrl,
  );
}

class RichSearchResult {
  const RichSearchResult({
    this.artists = const [],
    this.albums = const [],
  });

  final List<ArtistSearchHit> artists;
  final List<AlbumSearchHit> albums;
}

class ArtistBrowseData {
  const ArtistBrowseData({
    required this.id,
    required this.name,
    this.artworkUrl,
    this.subtitle,
    this.topSongs = const [],
    this.albums = const [],
  });

  final String id;
  final String name;
  final String? artworkUrl;
  final String? subtitle;
  final List<Track> topSongs;
  final List<AlbumSearchHit> albums;
}

class AlbumBrowseData {
  const AlbumBrowseData({
    required this.id,
    required this.title,
    required this.artist,
    this.artistId,
    this.year,
    this.artworkUrl,
    this.tracks = const [],
  });

  final String id;
  final String title;
  final String artist;
  final String? artistId;
  final String? year;
  final String? artworkUrl;
  final List<Track> tracks;
}

/// Fetches rich YouTube Music search results (Artists & Albums) and browse pages
/// for dedicated Artist and Album screens with clean [StreamResolver] fallback.
class ArtistAlbumService {
  ArtistAlbumService({
    Dio? dio,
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
  final StreamResolver _streamResolver;
  final Map<String, String> _albumCoverCache = <String, String>{};

  static const String _searchUrl =
      'https://music.youtube.com/youtubei/v1/search';
  static const String _browseUrl =
      'https://music.youtube.com/youtubei/v1/browse';

  static const Map<String, String> _webRemixHeaders = {
    'Content-Type': 'application/json',
    'Origin': 'https://music.youtube.com',
    'Referer': 'https://music.youtube.com/',
    'User-Agent':
        'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36',
    'X-YouTube-Client-Name': '67',
    'X-YouTube-Client-Version': '1.20250101.01.00',
  };

  /// Queries YouTube Music's unified search for matching Artists and Albums.
  Future<RichSearchResult> searchArtistsAndAlbums(
    String query, {
    CancelToken? cancelToken,
  }) async {
    final clean = query.trim();
    if (clean.isEmpty) return const RichSearchResult();

    try {
      final resp = await _dio.post<Map<String, dynamic>>(
        _searchUrl,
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
          'query': clean,
        },
      );

      final root = resp.data;
      if (root == null) return const RichSearchResult();

      final artists = <ArtistSearchHit>[];
      final albums = <AlbumSearchHit>[];
      final seenArtists = <String>{};
      final seenAlbums = <String>{};

      _walkRichSearch(
        root,
        artists: artists,
        albums: albums,
        seenArtists: seenArtists,
        seenAlbums: seenAlbums,
      );

      final dedupArtists = deduplicateArtistEntries<ArtistSearchHit>(
        artists,
        nameOf: (a) => a.name,
        artworkOf: (a) => a.artworkUrl,
        onMerge: (winner, loser) {
          final winnerHasArt =
              winner.artworkUrl != null && winner.artworkUrl!.trim().isNotEmpty;
          return ArtistSearchHit(
            id: winner.id,
            name: cleanDisplayArtistName(winner.name),
            artworkUrl: winnerHasArt ? winner.artworkUrl : loser.artworkUrl,
          );
        },
      );

      final dedupAlbums = _deduplicateAlbums(albums);
      for (final alb in dedupAlbums) {
        _rememberAlbumCover(
          id: alb.id,
          title: alb.title,
          artist: alb.artist,
          artworkUrl: alb.artworkUrl,
        );
      }

      return RichSearchResult(
        artists: dedupArtists.take(12).toList(growable: false),
        albums: dedupAlbums.take(12).toList(growable: false),
      );
    } catch (_) {
      return const RichSearchResult();
    }
  }

  /// Loads artist details, top songs, and albums from `browseId` (`UC...`) or name.
  Future<ArtistBrowseData> fetchArtist({
    required String artistIdOrName,
    String? displayNameHint,
    String? artworkHint,
    CancelToken? cancelToken,
  }) async {
    final raw = Uri.decodeComponent(artistIdOrName).trim();
    final fallbackName =
        (displayNameHint != null && displayNameHint.trim().isNotEmpty)
            ? displayNameHint.trim()
            : raw;

    var resolvedId = raw;
    var resolvedName = fallbackName;
    var resolvedArt = artworkHint;

    if (!resolvedId.startsWith('UC')) {
      final searchHit = await searchArtistsAndAlbums(
        resolvedName,
        cancelToken: cancelToken,
      );
      if (searchHit.artists.isNotEmpty) {
        final hit = searchHit.artists.first;
        resolvedId = hit.id;
        resolvedName = hit.name;
        resolvedArt ??= hit.artworkUrl;
      }
    }

    if (resolvedId.startsWith('UC')) {
      try {
        final resp = await _dio.post<Map<String, dynamic>>(
          _browseUrl,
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
            'browseId': resolvedId,
          },
        );

        final root = resp.data;
        if (root != null) {
          final songsEndpoint = _extractTopSongsBrowseEndpoint(root);
          final parsed = _parseArtistBrowse(
            root,
            artistId: resolvedId,
            fallbackName: resolvedName,
            fallbackArt: resolvedArt,
          );
          if (parsed != null &&
              (parsed.topSongs.isNotEmpty || parsed.albums.isNotEmpty)) {
            var expandedSongs = parsed.topSongs;
            if (expandedSongs.length < 15 && songsEndpoint != null) {
              expandedSongs = await _fetchExpandedArtistSongs(
                existing: expandedSongs,
                browseId: songsEndpoint.browseId,
                params: songsEndpoint.params,
                defaultArtist: parsed.name,
                cancelToken: cancelToken,
              );
            }
            final enrichedAlbums = await _fillMissingAlbumCovers(
              parsed.albums,
              artistName: parsed.name,
              topSongs: expandedSongs,
              cancelToken: cancelToken,
            );
            final fallbackAlbumArt = enrichedAlbums
                .map((a) => a.artworkUrl)
                .whereType<String>()
                .firstWhere((u) => u.isNotEmpty, orElse: () => '');
            return ArtistBrowseData(
              id: parsed.id,
              name: parsed.name,
              artworkUrl:
                  (parsed.artworkUrl != null && parsed.artworkUrl!.isNotEmpty)
                      ? parsed.artworkUrl
                      : (fallbackAlbumArt.isNotEmpty ? fallbackAlbumArt : null),
              subtitle: parsed.subtitle,
              topSongs: expandedSongs,
              albums: enrichedAlbums,
            );
          }
        }
      } catch (_) {}
    }

    // Fallback: populate top songs & albums cleanly via StreamResolver search.
    final songs = await _streamResolver
        .searchAll('$resolvedName songs', limitPerProvider: 12, cancelToken: cancelToken)
        .catchError((_) => const <Track>[]);

    final cleanSongs = _deduplicateTracks(songs, limit: 15);
    final albumHits = await searchArtistsAndAlbums(
      resolvedName,
      cancelToken: cancelToken,
    );
    final enrichedAlbums = await _fillMissingAlbumCovers(
      albumHits.albums,
      artistName: resolvedName,
      topSongs: cleanSongs,
      cancelToken: cancelToken,
    );

    return ArtistBrowseData(
      id: resolvedId,
      name: resolvedName,
      artworkUrl:
          resolvedArt ??
          (cleanSongs.isNotEmpty ? cleanSongs.first.artworkUrl : null),
      subtitle: 'Artist',
      topSongs: cleanSongs,
      albums: enrichedAlbums,
    );
  }

  /// Loads album metadata and numbered tracklist from `browseId` (`MPREb...`/`OLAK5...`)
  /// or `title::artist` identifier.
  Future<AlbumBrowseData> fetchAlbum({
    required String albumIdOrKey,
    String? titleHint,
    String? artistHint,
    String? artworkHint,
    CancelToken? cancelToken,
  }) async {
    final raw = Uri.decodeComponent(albumIdOrKey).trim();
    var resolvedTitle =
        (titleHint != null && titleHint.trim().isNotEmpty)
            ? titleHint.trim()
            : raw.split('::').first.trim();
    var resolvedArtist =
        (artistHint != null && artistHint.trim().isNotEmpty)
            ? artistHint.trim()
            : (raw.contains('::') ? raw.split('::').last.trim() : '');
    var resolvedArt =
        _normalizeArtworkUrl(artworkHint) ??
        _lookupCachedAlbumCover(
          id: raw,
          title: resolvedTitle,
          artist: resolvedArtist,
        );
    var browseId = raw;

    if (!browseId.startsWith('MPREb') && !browseId.startsWith('OLAK5')) {
      final query = '$resolvedTitle $resolvedArtist'.trim();
      final hits = await searchArtistsAndAlbums(query, cancelToken: cancelToken);
      if (hits.albums.isNotEmpty) {
        final hit = hits.albums.first;
        browseId = hit.id;
        if (hit.title.isNotEmpty) resolvedTitle = hit.title;
        if (hit.artist.isNotEmpty) resolvedArtist = hit.artist;
        resolvedArt ??= _normalizeArtworkUrl(hit.artworkUrl);
      }
    }

    if (browseId.startsWith('MPREb') || browseId.startsWith('OLAK5')) {
      try {
        final resp = await _dio.post<Map<String, dynamic>>(
          _browseUrl,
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
            'browseId': browseId,
          },
        );

        final root = resp.data;
        if (root != null) {
          final parsed = _parseAlbumBrowse(
            root,
            albumId: browseId,
            fallbackTitle: resolvedTitle,
            fallbackArtist: resolvedArtist,
            fallbackArt: resolvedArt,
          );
          if (parsed != null && parsed.tracks.isNotEmpty) {
            var finalArt = _normalizeArtworkUrl(parsed.artworkUrl) ??
                resolvedArt ??
                _lookupCachedAlbumCover(
                  id: parsed.id,
                  title: parsed.title,
                  artist: parsed.artist,
                ) ??
                parsed.tracks
                    .map((t) => _normalizeArtworkUrl(t.artworkUrl))
                    .whereType<String>()
                    .firstWhere((u) => u.isNotEmpty, orElse: () => '');
            if (finalArt.isEmpty) {
              final resolvedFallback = await _resolveAlbumCoverFallback(
                title: parsed.title,
                artist: parsed.artist,
                cancelToken: cancelToken,
              );
              finalArt = resolvedFallback ?? '';
            }
            final normalizedArt = finalArt.isNotEmpty ? finalArt : null;
            _rememberAlbumCover(
              id: parsed.id,
              title: parsed.title,
              artist: parsed.artist,
              artworkUrl: normalizedArt,
            );
            final patchedTracks = normalizedArt == null
                ? parsed.tracks
                : parsed.tracks
                    .map(
                      (t) => (t.artworkUrl == null || t.artworkUrl!.isEmpty)
                          ? t.copyWith(artworkUrl: normalizedArt)
                          : t,
                    )
                    .toList(growable: false);
            return AlbumBrowseData(
              id: parsed.id,
              title: parsed.title,
              artist: parsed.artist,
              artistId: parsed.artistId,
              year: parsed.year,
              artworkUrl: normalizedArt,
              tracks: patchedTracks,
            );
          }
        }
      } catch (_) {}
    }

    // Fallback: search album + artist cleanly so tracks still load offline/restricted.
    final fallbackQuery = '$resolvedTitle $resolvedArtist'.trim();
    final songs = fallbackQuery.isEmpty
        ? const <Track>[]
        : await _streamResolver
              .searchAll(fallbackQuery, limitPerProvider: 12, cancelToken: cancelToken)
              .catchError((_) => const <Track>[]);

    final tracks = _deduplicateTracks(songs, limit: 15);
    final art =
        resolvedArt ??
        _lookupCachedAlbumCover(
          id: browseId,
          title: resolvedTitle,
          artist: resolvedArtist,
        ) ??
        (tracks.isNotEmpty ? _normalizeArtworkUrl(tracks.first.artworkUrl) : null);
    _rememberAlbumCover(
      id: browseId,
      title: resolvedTitle,
      artist: resolvedArtist,
      artworkUrl: art,
    );
    return AlbumBrowseData(
      id: browseId,
      title: resolvedTitle.isNotEmpty ? resolvedTitle : 'Album',
      artist: resolvedArtist.isNotEmpty
          ? resolvedArtist
          : (tracks.isNotEmpty ? tracks.first.artist : 'Artist'),
      artworkUrl: art,
      tracks: tracks,
    );
  }

  void _walkRichSearch(
    dynamic node, {
    required List<ArtistSearchHit> artists,
    required List<AlbumSearchHit> albums,
    required Set<String> seenArtists,
    required Set<String> seenAlbums,
  }) {
    if (node == null) return;
    if (node is List) {
      for (final item in node) {
        _walkRichSearch(
          item,
          artists: artists,
          albums: albums,
          seenArtists: seenArtists,
          seenAlbums: seenAlbums,
        );
      }
      return;
    }
    if (node is! Map<String, dynamic>) return;

    final listItem = node['musicResponsiveListItemRenderer'];
    if (listItem is Map<String, dynamic>) {
      _parseSearchItem(
        listItem,
        artists: artists,
        albums: albums,
        seenArtists: seenArtists,
        seenAlbums: seenAlbums,
      );
    }

    final cardItem = node['musicCardShelfRenderer'];
    if (cardItem is Map<String, dynamic>) {
      _parseCardShelf(
        cardItem,
        artists: artists,
        albums: albums,
        seenArtists: seenArtists,
        seenAlbums: seenAlbums,
      );
    }

    for (final value in node.values) {
      _walkRichSearch(
        value,
        artists: artists,
        albums: albums,
        seenArtists: seenArtists,
        seenAlbums: seenAlbums,
      );
    }
  }

  void _parseSearchItem(
    Map<String, dynamic> renderer, {
    required List<ArtistSearchHit> artists,
    required List<AlbumSearchHit> albums,
    required Set<String> seenArtists,
    required Set<String> seenAlbums,
  }) {
    final navBrowse =
        (renderer['navigationEndpoint'] as Map<String, dynamic>?)?[
            'browseEndpoint'] as Map<String, dynamic>?;
    final browseId = (navBrowse?['browseId'] as String? ?? '').trim();
    if (browseId.isEmpty) return;

    final pageType =
        ((navBrowse?['browseEndpointContextSupportedConfigs']
                    as Map<String, dynamic>?)?['browseEndpointContextMusicConfig']
                as Map<String, dynamic>?)?['pageType']
            as String?;

    final flexCols = renderer['flexColumns'] as List<dynamic>? ?? const [];
    final title = _extractFlexText(flexCols.elementAtOrNull(0));
    if (title.isEmpty) return;
    final subRuns = _extractFlexRuns(flexCols.elementAtOrNull(1));
    final thumb = _extractRendererThumb(renderer);

    if (pageType == 'MUSIC_PAGE_TYPE_ARTIST' || browseId.startsWith('UC')) {
      if (seenArtists.add(browseId)) {
        artists.add(
          ArtistSearchHit(id: browseId, name: title, artworkUrl: thumb),
        );
      }
    } else if (pageType == 'MUSIC_PAGE_TYPE_ALBUM' ||
        browseId.startsWith('MPREb')) {
      var artistName = '';
      String? year;
      for (final run in subRuns) {
        final t = (run['text'] as String? ?? '').trim();
        if (t.isEmpty || t == '•' || t.toLowerCase() == 'album' || t.toLowerCase() == 'single' || t.toLowerCase() == 'ep') {
          continue;
        }
        if (RegExp(r'^\d{4}$').hasMatch(t)) {
          year ??= t;
        } else if (artistName.isEmpty) {
          artistName = t;
        }
      }
      if (seenAlbums.add(browseId)) {
        albums.add(
          AlbumSearchHit(
            id: browseId,
            title: title,
            artist: artistName.isNotEmpty ? artistName : 'Artist',
            year: year,
            artworkUrl: thumb,
          ),
        );
      }
    }
  }

  void _parseCardShelf(
    Map<String, dynamic> card, {
    required List<ArtistSearchHit> artists,
    required List<AlbumSearchHit> albums,
    required Set<String> seenArtists,
    required Set<String> seenAlbums,
  }) {
    final onTapBrowse =
        (card['onTap'] as Map<String, dynamic>?)?['browseEndpoint']
            as Map<String, dynamic>?;
    final browseId = (onTapBrowse?['browseId'] as String? ?? '').trim();
    if (browseId.isEmpty) return;

    final title = _extractRunsText(
      (card['title'] as Map<String, dynamic>?)?['runs'],
    );
    if (title.isEmpty) return;
    final subtitle = _extractRunsText(
      (card['subtitle'] as Map<String, dynamic>?)?['runs'],
    );
    final thumb = _extractRendererThumb(card);

    if (browseId.startsWith('UC') && seenArtists.add(browseId)) {
      artists.add(
        ArtistSearchHit(id: browseId, name: title, artworkUrl: thumb),
      );
    } else if ((browseId.startsWith('MPREb') || browseId.startsWith('OLAK5')) &&
        seenAlbums.add(browseId)) {
      final parts = subtitle.split('•').map((s) => s.trim()).toList();
      final artist = parts.length > 1 ? parts[1] : 'Artist';
      albums.add(
        AlbumSearchHit(
          id: browseId,
          title: title,
          artist: artist,
          artworkUrl: thumb,
        ),
      );
    }
  }

  ({String browseId, String? params})? _extractTopSongsBrowseEndpoint(
    Map<String, dynamic> root,
  ) {
    ({String browseId, String? params})? result;
    void walk(dynamic node) {
      if (result != null || node == null) return;
      if (node is List) {
        for (final item in node) {
          walk(item);
        }
        return;
      }
      if (node is! Map<String, dynamic>) return;

      final shelf = node['musicShelfRenderer'];
      if (shelf is Map<String, dynamic>) {
        final browseEndpoint =
            (shelf['bottomEndpoint'] as Map<String, dynamic>?)?['browseEndpoint']
                as Map<String, dynamic>?;
        final browseId = (browseEndpoint?['browseId'] as String?)?.trim();
        if (browseId != null && browseId.isNotEmpty) {
          final params = (browseEndpoint?['params'] as String?)?.trim();
          result = (
            browseId: browseId,
            params: (params != null && params.isNotEmpty) ? params : null,
          );
          return;
        }
      }

      for (final value in node.values) {
        walk(value);
      }
    }

    walk(root['contents']);
    return result;
  }

  Future<List<Track>> _fetchExpandedArtistSongs({
    required List<Track> existing,
    required String browseId,
    String? params,
    required String defaultArtist,
    CancelToken? cancelToken,
  }) async {
    final songs = List<Track>.from(existing);
    final seenVideoIds = <String>{for (final t in songs) t.sourceId};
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
        'browseId': browseId,
        if (params != null && params.isNotEmpty) 'params': params,
      };
      final resp = await _dio.post<Map<String, dynamic>>(
        _browseUrl,
        cancelToken: cancelToken,
        options: Options(headers: _webRemixHeaders),
        data: body,
      );
      final root = resp.data;
      if (root == null) return songs;

      void walk(dynamic node) {
        if (songs.length >= 15 || node == null) return;
        if (node is List) {
          for (final item in node) {
            walk(item);
          }
          return;
        }
        if (node is! Map<String, dynamic>) return;

        final listItem = node['musicResponsiveListItemRenderer'];
        if (listItem is Map<String, dynamic>) {
          final track = _parseBrowseTrack(
            listItem,
            defaultArtist: defaultArtist,
          );
          if (track != null && seenVideoIds.add(track.sourceId)) {
            songs.add(track);
          }
        }
        for (final value in node.values) {
          walk(value);
        }
      }

      walk(root['contents']);
    } catch (_) {}
    return songs.take(15).toList(growable: false);
  }

  ArtistBrowseData? _parseArtistBrowse(
    Map<String, dynamic> root, {
    required String artistId,
    required String fallbackName,
    String? fallbackArt,
  }) {
    final header = root['header'] as Map<String, dynamic>?;
    final musicHeader =
        (header?['musicImmersiveHeaderRenderer'] ??
                header?['musicHeaderRenderer'] ??
                header?['musicVisualHeaderRenderer'])
            as Map<String, dynamic>?;

    final name = _extractRunsText(
      (musicHeader?['title'] as Map<String, dynamic>?)?['runs'],
    );
    final headerArt = _extractRendererThumb(musicHeader);
    final songs = <Track>[];
    final albums = <AlbumSearchHit>[];
    final seenVideoIds = <String>{};
    final seenAlbumIds = <String>{};

    void walk(dynamic node) {
      if (node == null) return;
      if (node is List) {
        for (final item in node) {
          walk(item);
        }
        return;
      }
      if (node is! Map<String, dynamic>) return;

      final listItem = node['musicResponsiveListItemRenderer'];
      if (listItem is Map<String, dynamic>) {
        final track = _parseBrowseTrack(
          listItem,
          defaultArtist: name.isNotEmpty ? name : fallbackName,
        );
        if (track != null && seenVideoIds.add(track.sourceId)) {
          songs.add(track);
        }
      }

      final twoRow = node['musicTwoRowItemRenderer'];
      if (twoRow is Map<String, dynamic>) {
        final browseId =
            ((twoRow['navigationEndpoint']
                    as Map<String, dynamic>?)?['browseEndpoint']
                as Map<String, dynamic>?)?['browseId'] as String?;
        if (browseId != null &&
            (browseId.startsWith('MPREb') || browseId.startsWith('OLAK5')) &&
            seenAlbumIds.add(browseId)) {
          final title = _extractRunsText(
            (twoRow['title'] as Map<String, dynamic>?)?['runs'],
          );
          final sub = _extractRunsText(
            (twoRow['subtitle'] as Map<String, dynamic>?)?['runs'],
          );
          final yearMatch = RegExp(r'\b(19|20)\d{2}\b').firstMatch(sub);
          if (title.isNotEmpty) {
            albums.add(
              AlbumSearchHit(
                id: browseId,
                title: title,
                artist: name.isNotEmpty ? name : fallbackName,
                year: yearMatch?.group(0),
                artworkUrl: _extractRendererThumb(twoRow),
              ),
            );
          }
        }
      }

      for (final value in node.values) {
        walk(value);
      }
    }

    walk(root['contents']);

    return ArtistBrowseData(
      id: artistId,
      name: name.isNotEmpty ? name : fallbackName,
      artworkUrl:
          headerArt ??
          fallbackArt ??
          (songs.isNotEmpty ? songs.first.artworkUrl : null),
      subtitle: 'Artist',
      topSongs: songs.take(15).toList(growable: false),
      albums: albums.take(12).toList(growable: false),
    );
  }

  AlbumBrowseData? _parseAlbumBrowse(
    Map<String, dynamic> root, {
    required String albumId,
    required String fallbackTitle,
    required String fallbackArtist,
    String? fallbackArt,
  }) {
    final header = root['header'] as Map<String, dynamic>?;
    final detailHeader =
        (header?['musicDetailHeaderRenderer'] ??
                header?['musicResponsiveHeaderRenderer'])
            as Map<String, dynamic>?;

    final parsedTitle = _extractRunsText(
      (detailHeader?['title'] as Map<String, dynamic>?)?['runs'],
    );
    final title = parsedTitle.isNotEmpty ? parsedTitle : fallbackTitle;
    final art = _extractRendererThumb(detailHeader) ?? fallbackArt;

    final subRuns =
        (detailHeader?['subtitle'] as Map<String, dynamic>?)?['runs']
            as List<dynamic>? ??
        const [];
    var artistName = fallbackArtist;
    String? artistId;
    String? year;
    for (final r in subRuns.whereType<Map<String, dynamic>>()) {
      final text = (r['text'] as String? ?? '').trim();
      if (text.isEmpty || text == '•') continue;
      final browseId =
          ((r['navigationEndpoint'] as Map<String, dynamic>?)?[
                  'browseEndpoint']
              as Map<String, dynamic>?)?['browseId'] as String?;
      if (browseId != null && browseId.startsWith('UC')) {
        artistId = browseId;
        artistName = text;
      } else if (RegExp(r'^\d{4}$').hasMatch(text)) {
        year ??= text;
      } else if (artistName.isEmpty &&
          text.toLowerCase() != 'album' &&
          text.toLowerCase() != 'single' &&
          text.toLowerCase() != 'ep') {
        artistName = text;
      }
    }

    final tracks = <Track>[];
    final seenIds = <String>{};

    void walk(dynamic node) {
      if (node == null) return;
      if (node is List) {
        for (final item in node) {
          walk(item);
        }
        return;
      }
      if (node is! Map<String, dynamic>) return;

      final listItem = node['musicResponsiveListItemRenderer'];
      if (listItem is Map<String, dynamic>) {
        final track = _parseBrowseTrack(
          listItem,
          defaultArtist: artistName.isNotEmpty ? artistName : 'Artist',
          defaultAlbum: title,
          defaultArtwork: art,
        );
        if (track != null && seenIds.add(track.sourceId)) {
          tracks.add(track);
        }
      }
      for (final value in node.values) {
        walk(value);
      }
    }

    walk(root['contents']);

    return AlbumBrowseData(
      id: albumId,
      title: title,
      artist: artistName.isNotEmpty ? artistName : 'Artist',
      artistId: artistId,
      year: year,
      artworkUrl: art,
      tracks: tracks,
    );
  }

  Track? _parseBrowseTrack(
    Map<String, dynamic> renderer, {
    required String defaultArtist,
    String? defaultAlbum,
    String? defaultArtwork,
  }) {
    final watchEndpoint =
        (((renderer['overlay'] as Map<String, dynamic>?)?[
                    'musicItemThumbnailOverlayRenderer']
                as Map<String, dynamic>?)?['content']
            as Map<String, dynamic>?)?['musicPlayButtonRenderer']?[
            'playNavigationEndpoint']?['watchEndpoint'] as Map<String, dynamic>?;
    final videoId =
        (renderer['playlistItemData'] as Map<String, dynamic>?)?['videoId']
            as String? ??
        watchEndpoint?['videoId'] as String?;
    if (videoId == null || videoId.trim().isEmpty) return null;

    final flexCols = renderer['flexColumns'] as List<dynamic>? ?? const [];
    final title = _extractFlexText(flexCols.elementAtOrNull(0));
    if (title.isEmpty) return null;

    final subRuns = _extractFlexRuns(flexCols.elementAtOrNull(1));
    var artist = '';
    var album = defaultAlbum;
    var durationMs = 0;

    for (final run in subRuns) {
      final text = (run['text'] as String? ?? '').trim();
      if (text.isEmpty || text == '•' || text == '&') continue;
      final parsedDur = _parseDurationMs(text);
      if (parsedDur != null) {
        durationMs = parsedDur;
        continue;
      }
      final pageType =
          (((run['navigationEndpoint'] as Map<String, dynamic>?)?[
                      'browseEndpoint']
                  as Map<String, dynamic>?)?['browseEndpointContextSupportedConfigs']
              as Map<String, dynamic>?)?['browseEndpointContextMusicConfig']?[
              'pageType'] as String?;
      if (pageType == 'MUSIC_PAGE_TYPE_ALBUM') {
        album ??= text;
      } else if (artist.isEmpty &&
          !text.contains('plays') &&
          !text.contains('views')) {
        artist = text;
      }
    }

    if (durationMs == 0) {
      final fixedCols = renderer['fixedColumns'] as List<dynamic>? ?? const [];
      for (final col in fixedCols.whereType<Map<String, dynamic>>()) {
        final fixedText = _extractRunsText(
          (col['musicResponsiveListItemFixedColumnRenderer']
                  as Map<String, dynamic>?)?['text']?['runs'],
        );
        final parsed = _parseDurationMs(fixedText);
        if (parsed != null) {
          durationMs = parsed;
          break;
        }
      }
    }

    return Track(
      id: 'yt:$videoId',
      title: title,
      artist: artist.isNotEmpty ? artist : defaultArtist,
      album: album,
      durationMs: durationMs,
      artworkUrl: _extractRendererThumb(renderer) ?? defaultArtwork,
      source: 'youtube',
      sourceId: videoId,
    );
  }

  List<Track> _deduplicateTracks(List<Track> input, {required int limit}) {
    final out = <Track>[];
    final seen = <String>{};
    for (final t in input) {
      if (out.length >= limit) break;
      final k = normalizedTrackKey(t);
      if (k != '::' && seen.add(k)) {
        out.add(t);
      }
    }
    return out;
  }

  List<Map<String, dynamic>> _extractFlexRuns(dynamic col) {
    if (col is! Map<String, dynamic>) return const [];
    final r = col['musicResponsiveListItemFlexColumnRenderer'];
    if (r is! Map<String, dynamic>) return const [];
    final runs = (r['text'] as Map<String, dynamic>?)?['runs'];
    if (runs is! List) return const [];
    return runs.whereType<Map<String, dynamic>>().toList(growable: false);
  }

  String _extractFlexText(dynamic col) => _extractRunsText(
    ((col as Map<String, dynamic>?)?['musicResponsiveListItemFlexColumnRenderer']
            as Map<String, dynamic>?)?['text']?['runs'],
  );

  String _extractRunsText(dynamic runs) {
    if (runs is! List) return '';
    return runs
        .whereType<Map<String, dynamic>>()
        .map((r) => r['text'] as String? ?? '')
        .join()
        .trim();
  }

  String? _extractRendererThumb(Map<String, dynamic>? renderer) {
    if (renderer == null) return null;

    List<dynamic>? extractFromHolder(dynamic holder) {
      if (holder is! Map<String, dynamic>) return null;
      return (((holder['musicThumbnailRenderer'] as Map<String, dynamic>?)?[
                  'thumbnail']
              as Map<String, dynamic>?)?['thumbnails'] as List<dynamic>?) ??
          (((holder['croppedSquareThumbnailRenderer']
                      as Map<String, dynamic>?)?['thumbnail']
                  as Map<String, dynamic>?)?['thumbnails']
              as List<dynamic>?) ??
          ((holder['thumbnail'] as Map<String, dynamic>?)?['thumbnails']
              as List<dynamic>?) ??
          (holder['thumbnails'] as List<dynamic>?);
    }

    final candidateHolders = [
      renderer['thumbnailRenderer'],
      renderer['thumbnail'],
      renderer['foregroundThumbnail'],
      renderer['background'],
      renderer,
    ];

    List<dynamic>? thumbs;
    for (final holder in candidateHolders) {
      thumbs = extractFromHolder(holder);
      if (thumbs != null && thumbs.isNotEmpty) break;
    }

    thumbs ??= _scanNestedThumbnails(renderer, maxDepth: 4);
    if (thumbs == null || thumbs.isEmpty) return null;

    // Pick largest resolution thumbnail available (or last entry).
    String? bestUrl;
    var bestWidth = -1;
    for (final entry in thumbs.whereType<Map<String, dynamic>>()) {
      final url = (entry['url'] as String?)?.trim();
      if (url == null || url.isEmpty) continue;
      final width = (entry['width'] as num?)?.toInt() ?? 0;
      if (width >= bestWidth) {
        bestWidth = width;
        bestUrl = url;
      }
    }
    return _normalizeArtworkUrl(bestUrl);
  }

  List<dynamic>? _scanNestedThumbnails(dynamic node, {required int maxDepth}) {
    if (node == null || maxDepth < 0) return null;
    if (node is List) {
      for (final item in node) {
        final hit = _scanNestedThumbnails(item, maxDepth: maxDepth - 1);
        if (hit != null && hit.isNotEmpty) return hit;
      }
      return null;
    }
    if (node is! Map<String, dynamic>) return null;
    final direct = node['thumbnails'];
    if (direct is List && direct.isNotEmpty) {
      return direct;
    }
    for (final val in node.values) {
      final hit = _scanNestedThumbnails(val, maxDepth: maxDepth - 1);
      if (hit != null && hit.isNotEmpty) return hit;
    }
    return null;
  }

  String? _normalizeArtworkUrl(String? raw) {
    var trimmed = raw?.trim() ?? '';
    if (trimmed.isEmpty) return null;
    final lower = trimmed.toLowerCase();
    if (lower.contains('artist-default') ||
        lower.contains('default-artist') ||
        lower.contains('default_user') ||
        lower.contains('nopicture')) {
      return null;
    }
    if (trimmed.startsWith('//')) {
      trimmed = 'https:$trimmed';
    }
    if (trimmed.contains('googleusercontent.com') ||
        trimmed.contains('ggpht.com')) {
      trimmed = trimmed
          .replaceAll(RegExp(r'=w\d+-h\d+[^&\s]*'), '=w544-h544-l90-rj')
          .replaceAll(RegExp(r'=s\d+[^&\s]*'), '=s544-c');
    }
    return trimmed;
  }

  String _albumCacheKey(String title, String artist) =>
      '${normalizeRecommendationTitle(title)}::${canonicalArtistKey(artist)}';

  void _rememberAlbumCover({
    String? id,
    required String title,
    required String artist,
    required String? artworkUrl,
  }) {
    final norm = _normalizeArtworkUrl(artworkUrl);
    if (norm == null) return;
    if (id != null && id.trim().isNotEmpty) {
      _albumCoverCache[id.trim()] = norm;
    }
    final key = _albumCacheKey(title, artist);
    if (key != '::') {
      _albumCoverCache[key] = norm;
    }
    final titleKey = normalizeRecommendationTitle(title);
    if (titleKey.isNotEmpty) {
      _albumCoverCache.putIfAbsent('title::$titleKey', () => norm);
    }
  }

  String? _lookupCachedAlbumCover({
    String? id,
    required String title,
    required String artist,
  }) {
    if (id != null && id.trim().isNotEmpty) {
      final hit = _albumCoverCache[id.trim()];
      if (hit != null && hit.isNotEmpty) return hit;
    }
    final key = _albumCacheKey(title, artist);
    final byPair = _albumCoverCache[key];
    if (byPair != null && byPair.isNotEmpty) return byPair;
    final titleKey = normalizeRecommendationTitle(title);
    return titleKey.isNotEmpty ? _albumCoverCache['title::$titleKey'] : null;
  }

  List<AlbumSearchHit> _deduplicateAlbums(List<AlbumSearchHit> input) {
    final byKey = <String, AlbumSearchHit>{};
    for (final album in input) {
      final titleNorm = normalizeRecommendationTitle(album.title);
      final artistNorm = canonicalArtistKey(album.artist);
      final key =
          titleNorm.isNotEmpty ? '$titleNorm::$artistNorm' : album.id;
      final normalizedArt = _normalizeArtworkUrl(album.artworkUrl);
      final normalizedHit =
          normalizedArt == album.artworkUrl
              ? album
              : album.copyWith(artworkUrl: normalizedArt);
      final existing = byKey[key];
      if (existing == null) {
        byKey[key] = normalizedHit;
      } else if ((existing.artworkUrl == null || existing.artworkUrl!.isEmpty) &&
          normalizedHit.artworkUrl != null &&
          normalizedHit.artworkUrl!.isNotEmpty) {
        byKey[key] = normalizedHit;
      }
    }
    return byKey.values.toList(growable: false);
  }

  Future<List<AlbumSearchHit>> _fillMissingAlbumCovers(
    List<AlbumSearchHit> albums, {
    required String artistName,
    required List<Track> topSongs,
    CancelToken? cancelToken,
  }) async {
    if (albums.isEmpty) return albums;
    final deduped = _deduplicateAlbums(albums);
    final songArtByAlbum = <String, String>{};
    for (final t in topSongs) {
      final art = _normalizeArtworkUrl(t.artworkUrl);
      final alb = normalizeRecommendationTitle(t.album ?? '');
      if (art != null && alb.isNotEmpty) {
        songArtByAlbum.putIfAbsent(alb, () => art);
      }
    }

    final resolved = List<AlbumSearchHit>.from(deduped);
    final missingIndices = <int>[];

    for (var i = 0; i < resolved.length; i++) {
      final alb = resolved[i];
      var art = _normalizeArtworkUrl(alb.artworkUrl) ??
          _lookupCachedAlbumCover(
            id: alb.id,
            title: alb.title,
            artist: alb.artist.isNotEmpty ? alb.artist : artistName,
          ) ??
          songArtByAlbum[normalizeRecommendationTitle(alb.title)];
      if (art != null && art.isNotEmpty) {
        _rememberAlbumCover(
          id: alb.id,
          title: alb.title,
          artist: alb.artist.isNotEmpty ? alb.artist : artistName,
          artworkUrl: art,
        );
        resolved[i] = alb.copyWith(artworkUrl: art);
      } else if (missingIndices.length < 6) {
        missingIndices.add(i);
      }
    }

    if (missingIndices.isNotEmpty) {
      await Future.wait(
        missingIndices.map((idx) async {
          if (cancelToken?.isCancelled ?? false) return;
          final alb = resolved[idx];
          final fallbackArt = await _resolveAlbumCoverFallback(
            title: alb.title,
            artist: alb.artist.isNotEmpty ? alb.artist : artistName,
            cancelToken: cancelToken,
          );
          if (fallbackArt != null && fallbackArt.isNotEmpty) {
            _rememberAlbumCover(
              id: alb.id,
              title: alb.title,
              artist: alb.artist.isNotEmpty ? alb.artist : artistName,
              artworkUrl: fallbackArt,
            );
            resolved[idx] = alb.copyWith(artworkUrl: fallbackArt);
          }
        }),
      );
    }

    return resolved;
  }

  Future<String?> _resolveAlbumCoverFallback({
    required String title,
    required String artist,
    CancelToken? cancelToken,
  }) async {
    final cleanQuery = '$title ${cleanDisplayArtistName(artist)}'.trim();
    if (cleanQuery.isEmpty) return null;
    try {
      final matches = await _streamResolver
          .searchAll(cleanQuery, limitPerProvider: 3, cancelToken: cancelToken)
          .catchError((_) => const <Track>[]);
      for (final t in matches) {
        final art = _normalizeArtworkUrl(t.artworkUrl);
        if (art != null) return art;
      }
    } catch (_) {}
    return null;
  }

  static int? _parseDurationMs(String text) {
    final match = RegExp(r'^(\d{1,2}):(\d{2})(?::(\d{2}))?$').firstMatch(text);
    if (match == null) return null;
    final a = int.parse(match.group(1)!);
    final b = int.parse(match.group(2)!);
    final c = match.group(3) != null ? int.parse(match.group(3)!) : null;
    final totalSec = c != null ? (a * 3600 + b * 60 + c) : (a * 60 + b);
    return totalSec * 1000;
  }
}
