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
import 'spotify_import_service.dart';

enum PlaylistImportSource {
  youtubeMusic('YouTube Music'),
  spotify('Spotify'),
  appleMusic('Apple Music');

  const PlaylistImportSource(this.displayLabel);
  final String displayLabel;
}

class ParsedPlaylistLink {
  const ParsedPlaylistLink({
    required this.source,
    required this.entityId,
    required this.normalizedUrl,
    this.isSingleTrack = false,
  });

  final PlaylistImportSource source;
  final String entityId;
  final String normalizedUrl;
  final bool isSingleTrack;
}

class PlaylistImportOutcome {
  const PlaylistImportOutcome({
    required this.source,
    required this.sourceId,
    required this.title,
    required this.tracks,
    required this.matchedCount,
    required this.totalCount,
    required this.addedCount,
    required this.skippedDuplicatesCount,
    required this.isNewPlaylist,
    required this.isSingleTrack,
    this.playlistId,
    this.artworkUrl,
    this.summaryMessage,
  });

  final PlaylistImportSource source;
  final String sourceId;
  final String? playlistId;
  final String title;
  final String? artworkUrl;
  final List<Track> tracks;
  final int matchedCount;
  final int totalCount;
  final int addedCount;
  final int skippedDuplicatesCount;
  final bool isNewPlaylist;
  final bool isSingleTrack;
  final String? summaryMessage;

  String get defaultSummary {
    if (summaryMessage != null && summaryMessage!.isNotEmpty) {
      return summaryMessage!;
    }
    if (isSingleTrack) {
      return '${tracks.length} track ready';
    }
    if (!isNewPlaylist) {
      if (addedCount > 0 && skippedDuplicatesCount > 0) {
        return 'Added $addedCount new tracks ($skippedDuplicatesCount skipped as duplicates)';
      }
      if (addedCount > 0) {
        return 'Added $addedCount new tracks to "$title"';
      }
      return 'All $skippedDuplicatesCount tracks already exist in "$title"';
    }
    return 'Added $addedCount tracks to "$title"';
  }
}

class PlaylistImportException implements Exception {
  const PlaylistImportException(this.message);
  final String message;

  @override
  String toString() => message;
}

/// Unified credential-free multi-source playlist importer mirroring MELØ Desktop:
/// supports **YouTube Music / YouTube**, **Spotify**, and **Apple Music** links,
/// destination selection (New Playlist or existing playlist), and duplicate-safe
/// `"Add new tracks only"` merging.
class PlaylistImportService {
  PlaylistImportService({
    Dio? dio,
    required this._tracksDao,
    required this._libraryDao,
    required this._streamResolver,
    required this._spotifyImporter,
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
  final SpotifyImportService _spotifyImporter;

  static const String _ytmBrowseUrl =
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

  static final RegExp _appleMusicRegex = RegExp(
    r'https?://(?:beta\.)?music\.apple\.com/(?:[a-z]{2}/)?(playlist|album)/[^/\s?#]+/([A-Za-z0-9._-]+)',
    caseSensitive: false,
  );
  static final RegExp _ytListParamRegex = RegExp(
    r'[?&]list=([A-Za-z0-9_-]{6,})',
    caseSensitive: false,
  );
  static final RegExp _ytWatchIdRegex = RegExp(
    r'(?:youtube\.com/watch\?[^#\s]*v=|youtu\.be/)([A-Za-z0-9_-]{11})',
    caseSensitive: false,
  );
  static final RegExp _ytInitialDataRegex = RegExp(
    r'(?:var\s+ytInitialData|window\["ytInitialData"\])\s*=\s*(\{[\s\S]*?\})\s*;',
  );

  /// Detects and normalizes any supported YouTube Music, YouTube, Spotify, or
  /// Apple Music link, or returns `null` if [input] is not a recognized link.
  static ParsedPlaylistLink? parseImportUrl(String input) {
    final trimmed = input.trim();
    if (trimmed.isEmpty) return null;

    final spotify = SpotifyImportService.parseSpotifyLink(trimmed);
    if (spotify != null) {
      return ParsedPlaylistLink(
        source: PlaylistImportSource.spotify,
        entityId: spotify.id,
        normalizedUrl: spotify.webUrl,
        isSingleTrack: spotify.type == SpotifyEntityType.track,
      );
    }

    final appleMatch = _appleMusicRegex.firstMatch(trimmed);
    if (appleMatch != null) {
      return ParsedPlaylistLink(
        source: PlaylistImportSource.appleMusic,
        entityId: appleMatch.group(2)!,
        normalizedUrl: trimmed,
        isSingleTrack: false,
      );
    }

    final lower = trimmed.toLowerCase();
    final isYouTubeHost =
        lower.contains('youtube.com') || lower.contains('youtu.be');
    if (isYouTubeHost || lower.startsWith('list=')) {
      final listMatch = _ytListParamRegex.firstMatch(trimmed);
      if (listMatch != null) {
        final listId = listMatch.group(1)!;
        return ParsedPlaylistLink(
          source: PlaylistImportSource.youtubeMusic,
          entityId: listId,
          normalizedUrl: 'https://music.youtube.com/playlist?list=$listId',
          isSingleTrack: false,
        );
      }
      if (lower.startsWith('list=')) {
        final listId = trimmed.substring('list='.length).trim();
        if (listId.length >= 6) {
          return ParsedPlaylistLink(
            source: PlaylistImportSource.youtubeMusic,
            entityId: listId,
            normalizedUrl: 'https://music.youtube.com/playlist?list=$listId',
            isSingleTrack: false,
          );
        }
      }
      final videoMatch = _ytWatchIdRegex.firstMatch(trimmed);
      if (videoMatch != null) {
        final videoId = videoMatch.group(1)!;
        return ParsedPlaylistLink(
          source: PlaylistImportSource.youtubeMusic,
          entityId: videoId,
          normalizedUrl: 'https://music.youtube.com/watch?v=$videoId',
          isSingleTrack: true,
        );
      }
    }

    return null;
  }

  static PlaylistImportSource? detectSource(String input) =>
      parseImportUrl(input)?.source;

  static bool isSupportedPlaylistUrl(String input) =>
      parseImportUrl(input) != null;

  /// Imports a playlist, album, or track from YouTube Music, YouTube, Spotify,
  /// or Apple Music into either a new playlist or an existing [targetPlaylistId].
  Future<PlaylistImportOutcome> importFromUrl(
    String rawInput, {
    String? targetPlaylistId,
    String? newPlaylistName,
    bool addNewOnly = true,
    void Function(int completed, int total)? onProgress,
    CancelToken? cancelToken,
  }) async {
    final parsed = parseImportUrl(rawInput);
    if (parsed == null) {
      throw const PlaylistImportException(
        'Paste a valid YouTube Music, YouTube, Spotify, or Apple Music link',
      );
    }

    switch (parsed.source) {
      case PlaylistImportSource.spotify:
        return _importSpotify(
          rawInput,
          parsed: parsed,
          targetPlaylistId: targetPlaylistId,
          newPlaylistName: newPlaylistName,
          addNewOnly: addNewOnly,
          onProgress: onProgress,
          cancelToken: cancelToken,
        );
      case PlaylistImportSource.youtubeMusic:
        return _importYouTube(
          parsed: parsed,
          targetPlaylistId: targetPlaylistId,
          newPlaylistName: newPlaylistName,
          addNewOnly: addNewOnly,
          onProgress: onProgress,
          cancelToken: cancelToken,
        );
      case PlaylistImportSource.appleMusic:
        return _importAppleMusic(
          parsed: parsed,
          targetPlaylistId: targetPlaylistId,
          newPlaylistName: newPlaylistName,
          addNewOnly: addNewOnly,
          onProgress: onProgress,
          cancelToken: cancelToken,
        );
    }
  }

  Future<PlaylistImportOutcome> _importSpotify(
    String rawInput, {
    required ParsedPlaylistLink parsed,
    String? targetPlaylistId,
    String? newPlaylistName,
    required bool addNewOnly,
    void Function(int completed, int total)? onProgress,
    CancelToken? cancelToken,
  }) async {
    try {
      final spotifyOutcome = await _spotifyImporter.importFromUrl(
        rawInput,
        persistToPlaylist: false,
        onProgress: onProgress,
        cancelToken: cancelToken,
      );

      return await _persistImportedTracks(
        source: PlaylistImportSource.spotify,
        sourceId: spotifyOutcome.sourceId,
        extractedTitle: spotifyOutcome.title,
        extractedArtwork: spotifyOutcome.artworkUrl,
        creator: spotifyOutcome.creator,
        sourceUrl: parsed.normalizedUrl,
        tracks: spotifyOutcome.tracks,
        matchedCount: spotifyOutcome.matchedCount,
        totalCount: spotifyOutcome.totalCount,
        isSingleTrack: spotifyOutcome.type == SpotifyEntityType.track,
        targetPlaylistId: targetPlaylistId,
        newPlaylistName: newPlaylistName,
        addNewOnly: addNewOnly,
      );
    } on SpotifyServiceException catch (e) {
      throw PlaylistImportException(e.message);
    }
  }

  Future<PlaylistImportOutcome> _importYouTube({
    required ParsedPlaylistLink parsed,
    String? targetPlaylistId,
    String? newPlaylistName,
    required bool addNewOnly,
    void Function(int completed, int total)? onProgress,
    CancelToken? cancelToken,
  }) async {
    if (parsed.isSingleTrack) {
      onProgress?.call(0, 1);
      final candidates = await _streamResolver
          .searchAll(
            'https://www.youtube.com/watch?v=${parsed.entityId}',
            limitPerProvider: 3,
            cancelToken: cancelToken,
          )
          .catchError((_) => const <Track>[]);
      final fallback = Track(
        id: 'yt:${parsed.entityId}',
        title: 'YouTube Track',
        artist: 'YouTube Music',
        durationMs: 0,
        artworkUrl:
            'https://i.ytimg.com/vi/${parsed.entityId}/hqdefault.jpg',
        source: 'youtube',
        sourceId: parsed.entityId,
      );
      final resolved = candidates.isNotEmpty ? candidates.first : fallback;
      onProgress?.call(1, 1);
      return await _persistImportedTracks(
        source: PlaylistImportSource.youtubeMusic,
        sourceId: parsed.entityId,
        extractedTitle: resolved.title,
        extractedArtwork: resolved.artworkUrl,
        sourceUrl: parsed.normalizedUrl,
        tracks: [resolved],
        matchedCount: 1,
        totalCount: 1,
        isSingleTrack: true,
        targetPlaylistId: targetPlaylistId,
        newPlaylistName: newPlaylistName,
        addNewOnly: addNewOnly,
      );
    }

    _ExtractedPlaylistData? extracted = await _fetchYouTubeMusicPlaylist(
      parsed.entityId,
      cancelToken: cancelToken,
    );

    if (extracted == null || extracted.tracks.isEmpty) {
      if (!(cancelToken?.isCancelled ?? false)) {
        extracted = await _fetchYouTubeWebPlaylist(
          parsed.entityId,
          cancelToken: cancelToken,
        );
      }
    }

    if (extracted == null || extracted.tracks.isEmpty) {
      throw const PlaylistImportException(
        'Couldn\'t load this YouTube playlist. Make sure it is public',
      );
    }

    onProgress?.call(extracted.tracks.length, extracted.tracks.length);

    return _persistImportedTracks(
      source: PlaylistImportSource.youtubeMusic,
      sourceId: parsed.entityId,
      extractedTitle: extracted.title,
      extractedArtwork: extracted.artworkUrl,
      creator: extracted.creator,
      sourceUrl: parsed.normalizedUrl,
      tracks: extracted.tracks,
      matchedCount: extracted.tracks.length,
      totalCount: extracted.tracks.length,
      isSingleTrack: false,
      targetPlaylistId: targetPlaylistId,
      newPlaylistName: newPlaylistName,
      addNewOnly: addNewOnly,
    );
  }

  Future<PlaylistImportOutcome> _importAppleMusic({
    required ParsedPlaylistLink parsed,
    String? targetPlaylistId,
    String? newPlaylistName,
    required bool addNewOnly,
    void Function(int completed, int total)? onProgress,
    CancelToken? cancelToken,
  }) async {
    final extracted = await _fetchAppleMusicPage(
      parsed.normalizedUrl,
      cancelToken: cancelToken,
    );

    if (extracted == null || extracted.tracks.isEmpty) {
      throw const PlaylistImportException(
        'Couldn\'t load this Apple Music link. Make sure it is public',
      );
    }

    final total = extracted.tracks.length;
    onProgress?.call(0, total);
    final resolved = await _matchTracksWithWorkers(
      extracted.tracks,
      onProgress: onProgress,
      cancelToken: cancelToken,
    );

    return _persistImportedTracks(
      source: PlaylistImportSource.appleMusic,
      sourceId: parsed.entityId,
      extractedTitle: extracted.title,
      extractedArtwork: extracted.artworkUrl,
      creator: extracted.creator,
      sourceUrl: parsed.normalizedUrl,
      tracks: resolved.tracks,
      matchedCount: resolved.matchedCount,
      totalCount: total,
      isSingleTrack: false,
      targetPlaylistId: targetPlaylistId,
      newPlaylistName: newPlaylistName,
      addNewOnly: addNewOnly,
    );
  }

  Future<({List<Track> tracks, int matchedCount})> _matchTracksWithWorkers(
    List<Track> seeds, {
    void Function(int completed, int total)? onProgress,
    CancelToken? cancelToken,
  }) async {
    final total = seeds.length;
    final out = List<Track>.from(seeds);
    var matchedCount = 0;
    var processedCount = 0;
    var nextIdx = 0;

    Future<void> worker() async {
      while (!(cancelToken?.isCancelled ?? false)) {
        final idx = nextIdx++;
        if (idx >= total) break;
        final seed = seeds[idx];
        try {
          final query = '${seed.title} ${extractPrimaryArtist(seed.artist)}'.trim();
          final candidates = await _streamResolver
              .searchAll(query, limitPerProvider: 5, cancelToken: cancelToken)
              .catchError((_) => const <Track>[]);
          final best = findBestTrackMatch(
            seed,
            candidates,
            maxDurationDeltaMs: 12000,
          );
          if (best != null) {
            out[idx] = best.copyWith(
              artworkUrl:
                  (best.artworkUrl != null && best.artworkUrl!.isNotEmpty)
                      ? best.artworkUrl
                      : seed.artworkUrl,
              album: best.album ?? seed.album,
            );
            matchedCount++;
          }
        } catch (_) {
          // Preserve seed track cleanly if lookup fails.
        } finally {
          processedCount++;
          onProgress?.call(processedCount, total);
        }
      }
    }

    await Future.wait([
      for (var w = 0; w < math.min(3, total); w++) worker(),
    ]);

    if (cancelToken?.isCancelled ?? false) {
      throw const PlaylistImportException('Import canceled');
    }

    return (tracks: out, matchedCount: matchedCount);
  }

  Future<PlaylistImportOutcome> _persistImportedTracks({
    required PlaylistImportSource source,
    required String sourceId,
    required String extractedTitle,
    required String? extractedArtwork,
    String? creator,
    required String sourceUrl,
    required List<Track> tracks,
    required int matchedCount,
    required int totalCount,
    required bool isSingleTrack,
    String? targetPlaylistId,
    String? newPlaylistName,
    required bool addNewOnly,
  }) async {
    // Deduplicate incoming collection while preserving order.
    final incomingUnique = <Track>[];
    final seenIncomingIds = <String>{};
    final seenIncomingKeys = <String>{};
    for (final t in tracks) {
      if (!seenIncomingIds.add(t.id)) continue;
      final key = normalizedTrackKey(t);
      if (key != '::' && !seenIncomingKeys.add(key)) continue;
      incomingUnique.add(t);
    }

    await _tracksDao.upsertTracks(incomingUnique);

    if (isSingleTrack && targetPlaylistId == null) {
      return PlaylistImportOutcome(
        source: source,
        sourceId: sourceId,
        playlistId: null,
        title: extractedTitle,
        artworkUrl: extractedArtwork,
        tracks: incomingUnique,
        matchedCount: matchedCount,
        totalCount: totalCount,
        addedCount: incomingUnique.length,
        skippedDuplicatesCount: 0,
        isNewPlaylist: false,
        isSingleTrack: true,
      );
    }

    final cleanTargetId = targetPlaylistId?.trim();
    if (cleanTargetId != null && cleanTargetId.isNotEmpty) {
      final existingPlaylists = await _libraryDao.watchPlaylists().first;
      String destTitle = extractedTitle;
      for (final p in existingPlaylists) {
        if (p.id == cleanTargetId) {
          destTitle = p.name;
          break;
        }
      }

      final existingTracks = await _libraryDao.getPlaylistTracks(cleanTargetId);
      final existingIds = existingTracks.map((t) => t.id).toSet();
      final existingKeys = existingTracks.map(normalizedTrackKey).toSet();

      final tracksToAdd = <Track>[];
      var skippedDuplicates = 0;

      for (final incoming in incomingUnique) {
        final normKey = normalizedTrackKey(incoming);
        final isDup =
            existingIds.contains(incoming.id) ||
            (normKey != '::' && existingKeys.contains(normKey));
        if (addNewOnly && isDup) {
          skippedDuplicates++;
          continue;
        }
        tracksToAdd.add(incoming);
        existingIds.add(incoming.id);
        if (normKey != '::') existingKeys.add(normKey);
      }

      var pos = existingTracks.length;
      for (final t in tracksToAdd) {
        await _libraryDao.addTrackToPlaylist(
          playlistId: cleanTargetId,
          trackId: t.id,
          position: pos++,
        );
      }

      final summary = tracksToAdd.isNotEmpty && skippedDuplicates > 0
          ? 'Added ${tracksToAdd.length} new tracks ($skippedDuplicates skipped as duplicates)'
          : tracksToAdd.isNotEmpty
              ? 'Added ${tracksToAdd.length} tracks to "$destTitle"'
              : 'All $skippedDuplicates tracks already exist in "$destTitle"';

      return PlaylistImportOutcome(
        source: source,
        sourceId: sourceId,
        playlistId: cleanTargetId,
        title: destTitle,
        artworkUrl: extractedArtwork,
        tracks: tracksToAdd,
        matchedCount: matchedCount,
        totalCount: totalCount,
        addedCount: tracksToAdd.length,
        skippedDuplicatesCount: skippedDuplicates,
        isNewPlaylist: false,
        isSingleTrack: false,
        summaryMessage: summary,
      );
    }

    final finalName =
        (newPlaylistName != null && newPlaylistName.trim().isNotEmpty)
            ? newPlaylistName.trim()
            : extractedTitle;
    final createdId = 'pl_${source.name}_${sourceId}_${DateTime.now().millisecondsSinceEpoch}';

    await _libraryDao.upsertPlaylist(
      id: createdId,
      name: finalName,
      description: creator,
      artworkUrl:
          extractedArtwork ??
          (incomingUnique.isNotEmpty ? incomingUnique.first.artworkUrl : null),
      sourceUrl: sourceUrl,
    );
    await _libraryDao.replacePlaylistTracks(
      playlistId: createdId,
      trackIds: incomingUnique.map((t) => t.id).toList(growable: false),
    );

    return PlaylistImportOutcome(
      source: source,
      sourceId: sourceId,
      playlistId: createdId,
      title: finalName,
      artworkUrl:
          extractedArtwork ??
          (incomingUnique.isNotEmpty ? incomingUnique.first.artworkUrl : null),
      tracks: incomingUnique,
      matchedCount: matchedCount,
      totalCount: totalCount,
      addedCount: incomingUnique.length,
      skippedDuplicatesCount: 0,
      isNewPlaylist: true,
      isSingleTrack: false,
      summaryMessage: 'Added ${incomingUnique.length} tracks to "$finalName"',
    );
  }

  Future<_ExtractedPlaylistData?> _fetchYouTubeMusicPlaylist(
    String listId, {
    CancelToken? cancelToken,
  }) async {
    try {
      final browseId = listId.startsWith('VL') ? listId : 'VL$listId';
      String? playlistTitle;
      String? headerArt;
      final tracks = <Track>[];
      final seenIds = <String>{};
      final seenTokens = <String>{};
      String? continuationToken;

      const maxPages = 50;
      for (var page = 0; page < maxPages; page++) {
        if (cancelToken?.isCancelled ?? false) break;

        final resp = await _dio.post<Map<String, dynamic>>(
          _ytmBrowseUrl,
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
            if (continuationToken == null)
              'browseId': browseId
            else
              'continuation': continuationToken,
          },
        );
        final root = resp.data;
        if (root == null) break;

        final parsed = await _parseYtmBrowsePage(
          root,
          fallbackArtwork: headerArt,
        );
        playlistTitle ??= parsed.title;
        headerArt ??= parsed.artworkUrl;
        for (final t in parsed.tracks) {
          if (seenIds.add(t.id)) {
            tracks.add(t);
          }
        }

        final nextToken = parsed.nextToken;
        if (nextToken == null ||
            nextToken.isEmpty ||
            !seenTokens.add(nextToken)) {
          break;
        }
        continuationToken = nextToken;
      }

      if (tracks.isEmpty) return null;

      return _ExtractedPlaylistData(
        title: (playlistTitle != null && playlistTitle.isNotEmpty)
            ? playlistTitle
            : 'Imported YouTube Playlist',
        artworkUrl: headerArt ?? tracks.first.artworkUrl,
        tracks: tracks,
      );
    } catch (_) {
      return null;
    }
  }

  Future<
    ({
      String? title,
      String? artworkUrl,
      List<Track> tracks,
      String? nextToken,
    })
  >
  _parseYtmBrowsePage(
    Map<String, dynamic> root, {
    String? fallbackArtwork,
  }) async {
    if (root.containsKey('contents') || root.containsKey('continuationContents')) {
      final contents = root['contents'] ?? root['continuationContents'];
      if (contents is Map && contents.length > 2) {
        return Isolate.run(
          () => _parseYtmBrowseRootStatic(
            root,
            fallbackArtwork: fallbackArtwork,
          ),
        );
      }
    }
    return _parseYtmBrowseRootStatic(root, fallbackArtwork: fallbackArtwork);
  }

  static ({
    String? title,
    String? artworkUrl,
    List<Track> tracks,
    String? nextToken,
  })
  _parseYtmBrowseRootStatic(
    Map<String, dynamic> root, {
    String? fallbackArtwork,
  }) {
    String? playlistTitle;
    String? headerArt = fallbackArtwork;
    String? nextToken;
    final tracks = <Track>[];
    final seenIds = <String>{};

    void walk(dynamic node) {
      if (node is List) {
        for (final item in node) {
          walk(item);
        }
        return;
      }
      if (node is! Map) return;
      final map = node.cast<String, dynamic>();

      if (map.containsKey('musicResponsiveHeaderRenderer')) {
        final header =
            (map['musicResponsiveHeaderRenderer'] as Map)
                .cast<String, dynamic>();
        playlistTitle ??= _extractRunsTextStatic(header['title']);
        headerArt ??= _extractThumbnailUrlStatic(header['thumbnail']);
      }
      if (map.containsKey('musicDetailHeaderRenderer')) {
        final header =
            (map['musicDetailHeaderRenderer'] as Map).cast<String, dynamic>();
        playlistTitle ??= _extractRunsTextStatic(header['title']);
        headerArt ??= _extractThumbnailUrlStatic(header['thumbnail']);
      }
      if (map.containsKey('musicEditablePlaylistDetailHeaderRenderer')) {
        final wrapper =
            (map['musicEditablePlaylistDetailHeaderRenderer'] as Map)
                .cast<String, dynamic>();
        final header = wrapper['header'] as Map?;
        if (header != null) walk(header);
      }

      if (map.containsKey('musicResponsiveListItemRenderer')) {
        final t = _parseYtmRowStatic(
          (map['musicResponsiveListItemRenderer'] as Map)
              .cast<String, dynamic>(),
          fallbackArtwork: headerArt,
        );
        if (t != null && seenIds.add(t.id)) {
          tracks.add(t);
        }
      }
      if (map.containsKey('playlistPanelVideoRenderer')) {
        final t = _parsePlaylistPanelVideoStatic(
          (map['playlistPanelVideoRenderer'] as Map).cast<String, dynamic>(),
        );
        if (t != null && seenIds.add(t.id)) {
          tracks.add(t);
        }
      }

      if (nextToken == null) {
        if (map.containsKey('nextContinuationData')) {
          final cont =
              (map['nextContinuationData'] as Map)['continuation'] as String?;
          if (cont != null && cont.trim().isNotEmpty) {
            nextToken = cont.trim();
          }
        } else if (map.containsKey('continuationCommand')) {
          final token =
              (map['continuationCommand'] as Map)['token'] as String?;
          if (token != null && token.trim().isNotEmpty) {
            nextToken = token.trim();
          }
        }
      }

      for (final val in map.values) {
        if (val is Map || val is List) walk(val);
      }
    }

    walk(root);
    return (
      title: playlistTitle,
      artworkUrl: headerArt,
      tracks: tracks,
      nextToken: nextToken,
    );
  }

  Future<_ExtractedPlaylistData?> _fetchYouTubeWebPlaylist(
    String listId, {
    CancelToken? cancelToken,
  }) async {
    try {
      final resp = await _dio.get<String>(
        'https://www.youtube.com/playlist',
        queryParameters: {'list': listId},
        cancelToken: cancelToken,
        options: Options(
          responseType: ResponseType.plain,
          headers: const {
            'User-Agent':
                'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36',
            'Accept-Language': 'en-US,en;q=0.9',
          },
        ),
      );
      final html = resp.data;
      if (html == null || html.isEmpty) return null;

      final firstPage = await Isolate.run(() {
        final match = _ytInitialDataRegex.firstMatch(html);
        if (match == null) return null;
        final decoded = jsonDecode(match.group(1)!);
        if (decoded is! Map) return null;
        return _parseYtWebNodeStatic(decoded.cast<String, dynamic>());
      });

      if (firstPage == null) return null;

      final apiKeyMatch = RegExp(
        r'"INNERTUBE_API_KEY"\s*:\s*"([^"]+)"',
      ).firstMatch(html);
      final apiKey = apiKeyMatch?.group(1);

      var title = firstPage.title;
      var headerArt = firstPage.artworkUrl;
      final tracks = List<Track>.from(firstPage.tracks);
      final seen = tracks.map((t) => t.id).toSet();
      final seenTokens = <String>{};
      var continuationToken = firstPage.nextToken;

      const maxPages = 50;
      for (var page = 1;
          page < maxPages &&
              continuationToken != null &&
              continuationToken.isNotEmpty &&
              seenTokens.add(continuationToken);
          page++) {
        if (cancelToken?.isCancelled ?? false) break;
        final contUrl = apiKey != null && apiKey.isNotEmpty
            ? 'https://www.youtube.com/youtubei/v1/browse?key=$apiKey'
            : 'https://www.youtube.com/youtubei/v1/browse';
        try {
          final contResp = await _dio.post<Map<String, dynamic>>(
            contUrl,
            cancelToken: cancelToken,
            options: Options(
              headers: const {
                'Content-Type': 'application/json',
                'Origin': 'https://www.youtube.com',
                'Referer': 'https://www.youtube.com/',
                'User-Agent':
                    'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36',
              },
            ),
            data: {
              'context': {
                'client': {
                  'clientName': 'WEB',
                  'clientVersion': '2.20250101.01.00',
                  'hl': 'en',
                  'gl': 'US',
                },
              },
              'continuation': continuationToken,
            },
          );
          final root = contResp.data;
          if (root == null) break;
          final parsed = await Isolate.run(() => _parseYtWebNodeStatic(root));
          title ??= parsed.title;
          headerArt ??= parsed.artworkUrl;
          for (final t in parsed.tracks) {
            if (seen.add(t.id)) tracks.add(t);
          }
          continuationToken = parsed.nextToken;
        } catch (_) {
          break;
        }
      }

      if (tracks.isEmpty) return null;

      return _ExtractedPlaylistData(
        title: (title != null && title.isNotEmpty)
            ? decodeHtmlEntities(title)
            : 'Imported YouTube Playlist',
        artworkUrl: headerArt,
        tracks: tracks,
      );
    } catch (_) {
      return null;
    }
  }

  Future<_ExtractedPlaylistData?> _fetchAppleMusicPage(
    String url, {
    CancelToken? cancelToken,
  }) async {
    try {
      String? title;
      String? artwork;
      final tracks = <Track>[];
      final seenKeys = <String>{};
      final visitedUrls = <String>{};
      String? nextUrl = url;

      const maxPages = 50;
      for (var page = 0;
          page < maxPages &&
              nextUrl != null &&
              nextUrl.isNotEmpty &&
              visitedUrls.add(nextUrl);
          page++) {
        if (cancelToken?.isCancelled ?? false) break;

        final resp = await _dio.get<String>(
          nextUrl,
          cancelToken: cancelToken,
          options: Options(
            responseType: ResponseType.plain,
            headers: const {
              'User-Agent':
                  'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36',
              'Accept-Language': 'en-US,en;q=0.9',
            },
          ),
        );
        final html = resp.data;
        if (html == null || html.isEmpty) break;

        final pageOffset = tracks.length;
        final currentBase = nextUrl;
        final parsed = await Isolate.run(
          () => _parseAppleMusicHtmlStatic(
            html,
            baseUrl: currentBase,
            indexOffset: pageOffset,
          ),
        );

        title ??= parsed.title;
        artwork ??= parsed.artworkUrl;
        for (final t in parsed.tracks) {
          final k = normalizedTrackKey(t);
          if (seenKeys.add(k != '::' ? k : t.id)) {
            tracks.add(t);
          }
        }
        nextUrl = parsed.nextUrl;
      }

      if (tracks.isEmpty) return null;
      return _ExtractedPlaylistData(
        title: (title != null && title.isNotEmpty)
            ? title
            : 'Imported Apple Music Playlist',
        artworkUrl: artwork,
        tracks: tracks,
      );
    } catch (_) {
      return null;
    }
  }
}

class _ExtractedPlaylistData {
  const _ExtractedPlaylistData({
    required this.title,
    required this.tracks,
    this.artworkUrl,
  });

  final String title;
  final String? artworkUrl;
  final List<Track> tracks;
  String? get creator => null;
}

final RegExp _durationLabelRegexStatic = RegExp(r'^\d{1,2}:\d{2}(:\d{2})?$');
final RegExp _ldJsonRegexStatic = RegExp(
  r'''<script[^>]*type=["']application/ld\+json["'][^>]*>([\s\S]*?)</script>''',
  caseSensitive: false,
);
final RegExp _appleSerializedRegexStatic = RegExp(
  r'''<script[^>]*id=["']serialized-server-data["'][^>]*>([\s\S]*?)</script>''',
  caseSensitive: false,
);
final RegExp _ogTitleRegexStatic = RegExp(
  r'''<meta[^>]*property=["']og:title["'][^>]*content=["']([^"']+)["']''',
  caseSensitive: false,
);

List<String> _flexColumnRunsStatic(dynamic col) {
  if (col is! Map) return const [];
  final renderer =
      (col['musicResponsiveListItemFlexColumnRenderer'] as Map?) ??
      (col['musicResponsiveListItemFixedColumnRenderer'] as Map?) ??
      col;
  final text = renderer['text'] as Map?;
  final runs = text?['runs'] as List<dynamic>?;
  if (runs == null) return const [];
  return runs
      .whereType<Map>()
      .map((r) => (r['text'] as String? ?? '').trim())
      .where((s) => s.isNotEmpty)
      .toList(growable: false);
}

String? _extractRunsTextStatic(dynamic node) {
  if (node is! Map) return null;
  final simple = (node['simpleText'] as String?)?.trim();
  if (simple != null && simple.isNotEmpty) return simple;
  final runs = node['runs'] as List<dynamic>?;
  if (runs == null || runs.isEmpty) return null;
  final joined = runs
      .whereType<Map>()
      .map((r) => (r['text'] as String? ?? ''))
      .join()
      .trim();
  return joined.isNotEmpty ? joined : null;
}

String? _extractVideoIdStatic(Map<String, dynamic> row) {
  final direct = (row['videoId'] as String?)?.trim();
  if (direct != null && direct.isNotEmpty) return direct;
  final nav = row['navigationEndpoint'] as Map?;
  final watch = nav?['watchEndpoint'] as Map?;
  final watchId = (watch?['videoId'] as String?)?.trim();
  if (watchId != null && watchId.isNotEmpty) return watchId;
  final overlay =
      ((row['overlay'] as Map?)?['musicItemThumbnailOverlayRenderer']
              as Map?)?['content']
          as Map?;
  final play = overlay?['musicPlayButtonRenderer'] as Map?;
  final playNav = play?['playNavigationEndpoint'] as Map?;
  final playWatch = playNav?['watchEndpoint'] as Map?;
  return (playWatch?['videoId'] as String?)?.trim();
}

String? _extractThumbnailUrlStatic(dynamic node) {
  if (node is! Map) return null;
  final map = node.cast<String, dynamic>();
  final list =
      (map['thumbnails'] as List<dynamic>?) ??
      ((map['musicThumbnailRenderer'] as Map?)?['thumbnail']
              as Map?)?['thumbnails']
          as List<dynamic>?;
  if (list == null || list.isEmpty) return null;
  final last = list.last;
  if (last is Map && last['url'] is String) {
    var u = (last['url'] as String).trim();
    if (u.startsWith('//')) u = 'https:$u';
    return u;
  }
  return null;
}

int _parseDurationTextMsStatic(String text) {
  final clean = text.trim();
  if (!_durationLabelRegexStatic.hasMatch(clean)) return 0;
  final parts = clean.split(':').map(int.tryParse).toList(growable: false);
  if (parts.any((p) => p == null)) return 0;
  if (parts.length == 2) {
    return (parts[0]! * 60 + parts[1]!) * 1000;
  }
  if (parts.length == 3) {
    return (parts[0]! * 3600 + parts[1]! * 60 + parts[2]!) * 1000;
  }
  return 0;
}

int _parseIsoDurationMsStatic(String iso) {
  final m = RegExp(r'^PT(?:(\d+)H)?(?:(\d+)M)?(?:(\d+)S)?$').firstMatch(iso);
  if (m == null) return 0;
  final h = int.tryParse(m.group(1) ?? '') ?? 0;
  final min = int.tryParse(m.group(2) ?? '') ?? 0;
  final s = int.tryParse(m.group(3) ?? '') ?? 0;
  return (h * 3600 + min * 60 + s) * 1000;
}

String _shortHashStatic(String input) {
  var hash = 0x811c9dc5;
  for (final code in input.codeUnits) {
    hash ^= code;
    hash = (hash * 0x01000193) & 0xFFFFFFFF;
  }
  return hash.toRadixString(16).padLeft(8, '0');
}

Track? _parseYtmRowStatic(
  Map<String, dynamic> row, {
  String? fallbackArtwork,
}) {
  final flex = row['flexColumns'] as List<dynamic>?;
  if (flex == null || flex.isEmpty) return null;

  final videoId = _extractVideoIdStatic(row);
  if (videoId == null || videoId.isEmpty) return null;

  final col0 = flex.isNotEmpty ? _flexColumnRunsStatic(flex[0]) : <String>[];
  final col1 = flex.length > 1 ? _flexColumnRunsStatic(flex[1]) : <String>[];

  final title = col0.isNotEmpty ? col0.first.trim() : '';
  if (title.isEmpty) return null;

  final artistParts = col1
      .where((s) => s.trim().isNotEmpty && s.trim() != '•')
      .where((s) => !_durationLabelRegexStatic.hasMatch(s.trim()))
      .toList(growable: false);
  final artist = artistParts.isNotEmpty ? artistParts.first : 'YouTube Music';

  var durationMs = 0;
  final fixed = row['fixedColumns'] as List<dynamic>?;
  if (fixed != null && fixed.isNotEmpty) {
    final runs = _flexColumnRunsStatic(fixed.first);
    for (final r in runs) {
      final parsed = _parseDurationTextMsStatic(r);
      if (parsed > 0) {
        durationMs = parsed;
        break;
      }
    }
  }

  final art =
      _extractThumbnailUrlStatic(row['thumbnail']) ??
      fallbackArtwork ??
      'https://i.ytimg.com/vi/$videoId/hqdefault.jpg';

  return Track(
    id: 'yt:$videoId',
    title: decodeHtmlEntities(title),
    artist: decodeHtmlEntities(artist),
    durationMs: durationMs,
    artworkUrl: art,
    source: 'youtube',
    sourceId: videoId,
  );
}

Track? _parsePlaylistPanelVideoStatic(Map<String, dynamic> row) {
  final videoId = (row['videoId'] as String? ?? '').trim();
  final title = _extractRunsTextStatic(row['title']);
  if (videoId.isEmpty || title == null || title.isEmpty) return null;
  final artist =
      _extractRunsTextStatic(row['longBylineText']) ??
      _extractRunsTextStatic(row['shortBylineText']) ??
      'YouTube Music';
  final durText = _extractRunsTextStatic(row['lengthText']) ?? '';
  return Track(
    id: 'yt:$videoId',
    title: decodeHtmlEntities(title),
    artist: decodeHtmlEntities(artist),
    durationMs: _parseDurationTextMsStatic(durText),
    artworkUrl:
        _extractThumbnailUrlStatic(row['thumbnail']) ??
        'https://i.ytimg.com/vi/$videoId/hqdefault.jpg',
    source: 'youtube',
    sourceId: videoId,
  );
}

({
  String? title,
  String? artworkUrl,
  List<Track> tracks,
  String? nextToken,
})
_parseYtWebNodeStatic(Map<String, dynamic> root) {
  String? title;
  String? headerArt;
  String? nextToken;
  final tracks = <Track>[];
  final seen = <String>{};

  void walk(dynamic node) {
    if (node is List) {
      for (final item in node) {
        walk(item);
      }
      return;
    }
    if (node is! Map) return;
    final map = node.cast<String, dynamic>();
    if (map.containsKey('playlistMetadataRenderer')) {
      final meta =
          (map['playlistMetadataRenderer'] as Map).cast<String, dynamic>();
      title ??= (meta['title'] as String?)?.trim();
    }
    if (map.containsKey('playlistHeaderRenderer')) {
      final h = (map['playlistHeaderRenderer'] as Map).cast<String, dynamic>();
      title ??= _extractRunsTextStatic(h['title']);
    }
    if (map.containsKey('playlistVideoRenderer')) {
      final v = (map['playlistVideoRenderer'] as Map).cast<String, dynamic>();
      final videoId = (v['videoId'] as String? ?? '').trim();
      final trackTitle = _extractRunsTextStatic(v['title']);
      final artist =
          _extractRunsTextStatic(v['shortBylineText']) ?? 'YouTube Music';
      final lengthSec = int.tryParse('${v['lengthSeconds'] ?? ''}') ?? 0;
      final thumb =
          _extractThumbnailUrlStatic(v['thumbnail']) ??
          (videoId.isNotEmpty
              ? 'https://i.ytimg.com/vi/$videoId/hqdefault.jpg'
              : null);
      if (videoId.isNotEmpty && trackTitle != null && trackTitle.isNotEmpty) {
        final t = Track(
          id: 'yt:$videoId',
          title: decodeHtmlEntities(trackTitle),
          artist: decodeHtmlEntities(artist),
          durationMs: lengthSec > 0 ? lengthSec * 1000 : 0,
          artworkUrl: thumb,
          source: 'youtube',
          sourceId: videoId,
        );
        if (seen.add(t.id)) tracks.add(t);
        headerArt ??= thumb;
      }
    }
    if (map.containsKey('musicResponsiveListItemRenderer')) {
      final t = _parseYtmRowStatic(
        (map['musicResponsiveListItemRenderer'] as Map).cast<String, dynamic>(),
        fallbackArtwork: headerArt,
      );
      if (t != null && seen.add(t.id)) {
        tracks.add(t);
      }
    }
    if (nextToken == null) {
      if (map.containsKey('continuationCommand')) {
        final tok = (map['continuationCommand'] as Map)['token'] as String?;
        if (tok != null && tok.trim().isNotEmpty) {
          nextToken = tok.trim();
        }
      } else if (map.containsKey('nextContinuationData')) {
        final cont =
            (map['nextContinuationData'] as Map)['continuation'] as String?;
        if (cont != null && cont.trim().isNotEmpty) {
          nextToken = cont.trim();
        }
      }
    }
    for (final val in map.values) {
      if (val is Map || val is List) walk(val);
    }
  }

  walk(root);
  return (
    title: title,
    artworkUrl: headerArt,
    tracks: tracks,
    nextToken: nextToken,
  );
}

({
  String? title,
  String? artworkUrl,
  List<Track> tracks,
  String? nextUrl,
})
_parseAppleMusicHtmlStatic(
  String html, {
  required String baseUrl,
  required int indexOffset,
}) {
  String? title;
  String? artwork;
  String? nextUrl;
  final tracks = <Track>[];

  String? resolveRelUrl(String? raw) {
    final trimmed = raw?.trim() ?? '';
    if (trimmed.isEmpty) return null;
    if (trimmed.startsWith('http://') || trimmed.startsWith('https://')) {
      return trimmed;
    }
    final baseUri = Uri.tryParse(baseUrl);
    if (baseUri == null) return null;
    return baseUri.resolve(trimmed).toString();
  }

  final linkNextMatch = RegExp(
    r'''<link[^>]*rel=["']next["'][^>]*href=["']([^"']+)["']''',
    caseSensitive: false,
  ).firstMatch(html);
  if (linkNextMatch != null) {
    nextUrl = resolveRelUrl(linkNextMatch.group(1));
  }

  for (final match in _ldJsonRegexStatic.allMatches(html)) {
    final raw = match.group(1)?.trim();
    if (raw == null || raw.isEmpty) continue;
    try {
      final parsed = jsonDecode(raw);
      if (parsed is! Map) continue;
      final map = parsed.cast<String, dynamic>();
      final ldName = (map['name'] as String?)?.trim();
      if (ldName != null && ldName.isNotEmpty) {
        title ??= decodeHtmlEntities(ldName);
      }
      final ldImg = map['image'];
      if (ldImg is String && ldImg.isNotEmpty) {
        artwork ??= ldImg;
      }
      final rawTracks = map['track'] as List<dynamic>?;
      if (rawTracks != null) {
        for (var i = 0; i < rawTracks.length; i++) {
          final item = rawTracks[i];
          if (item is! Map) continue;
          final trackMap = item.cast<String, dynamic>();
          final tTitle = decodeHtmlEntities(
            (trackMap['name'] as String? ?? '').trim(),
          );
          if (tTitle.isEmpty) continue;
          var tArtist = 'Unknown Artist';
          final byArtist = trackMap['byArtist'];
          if (byArtist is Map) {
            final n = (byArtist['name'] as String? ?? '').trim();
            if (n.isNotEmpty) tArtist = decodeHtmlEntities(n);
          } else if (byArtist is List && byArtist.isNotEmpty) {
            final names = byArtist
                .whereType<Map>()
                .map(
                  (e) => decodeHtmlEntities((e['name'] as String? ?? '').trim()),
                )
                .where((n) => n.isNotEmpty)
                .toList(growable: false);
            if (names.isNotEmpty) tArtist = names.join(', ');
          }
          final durMs = _parseIsoDurationMsStatic(
            (trackMap['duration'] as String? ?? '').trim(),
          );
          final absIdx = indexOffset + i;
          tracks.add(
            Track(
              id: 'am:${_shortHashStatic('$tTitle::$tArtist::$absIdx')}',
              title: tTitle,
              artist: tArtist,
              durationMs: durMs,
              artworkUrl: artwork,
              source: 'apple_import',
              sourceId: '$absIdx',
            ),
          );
        }
      }
    } catch (_) {}
  }

  final serMatch = _appleSerializedRegexStatic.firstMatch(html);
  if (serMatch != null) {
    try {
      final root = jsonDecode(serMatch.group(1)!.trim());
      void walkSerialized(dynamic node) {
        if (node is List) {
          for (final item in node) {
            walkSerialized(item);
          }
          return;
        }
        if (node is! Map) return;
        final map = node.cast<String, dynamic>();
        if (nextUrl == null && map['next'] is String) {
          nextUrl = resolveRelUrl(map['next'] as String);
        }
        if (tracks.isEmpty || indexOffset > 0) {
          if (map.containsKey('title') &&
              map.containsKey('artistName') &&
              map['title'] is String &&
              map['artistName'] is String) {
            final tTitle = decodeHtmlEntities((map['title'] as String).trim());
            final tArtist = decodeHtmlEntities(
              (map['artistName'] as String).trim(),
            );
            if (tTitle.isNotEmpty && tArtist.isNotEmpty) {
              final durMs = (map['durationInMillis'] as num?)?.toInt() ?? 0;
              String? artUrl;
              final aw = map['artwork'];
              if (aw is Map && aw['url'] is String) {
                artUrl = (aw['url'] as String)
                    .replaceAll('{w}', '500')
                    .replaceAll('{h}', '500')
                    .replaceAll('{f}', 'jpg');
                artwork ??= artUrl;
              }
              final absIdx = indexOffset + tracks.length;
              tracks.add(
                Track(
                  id: 'am:${_shortHashStatic('$tTitle::$tArtist::$absIdx')}',
                  title: tTitle,
                  artist: tArtist,
                  durationMs: durMs,
                  artworkUrl: artUrl ?? artwork,
                  source: 'apple_import',
                  sourceId: '$absIdx',
                ),
              );
            }
          }
        }
        for (final v in map.values) {
          if (v is Map || v is List) walkSerialized(v);
        }
      }

      walkSerialized(root);
    } catch (_) {}
  }

  if (title == null || title.isEmpty) {
    final ogMatch = _ogTitleRegexStatic.firstMatch(html);
    if (ogMatch != null) {
      title = decodeHtmlEntities(
        ogMatch.group(1)!.replaceAll(' - Apple Music', '').trim(),
      );
    }
  }

  return (
    title: title,
    artworkUrl: artwork,
    tracks: tracks,
    nextUrl: nextUrl,
  );
}
