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
    this.storefront = 'us',
  });

  final PlaylistImportSource source;
  final String entityId;
  final String normalizedUrl;
  final bool isSingleTrack;
  final String storefront;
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
    r'https?://(?:beta\.|geo\.)?music\.apple\.com/(?:([a-z]{2})/)?(playlist|album)/([^/\s?#]+)/([A-Za-z0-9._-]+)',
    caseSensitive: false,
  );
  static const String _appleChromeUserAgent =
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36';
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
      final storefront = (appleMatch.group(1) ?? 'us').toLowerCase();
      final kind = appleMatch.group(2)!.toLowerCase();
      final slug = appleMatch.group(3)!;
      final entityId = appleMatch.group(4)!;
      return ParsedPlaylistLink(
        source: PlaylistImportSource.appleMusic,
        entityId: entityId,
        normalizedUrl:
            'https://music.apple.com/$storefront/$kind/$slug/$entityId',
        isSingleTrack: false,
        storefront: storefront,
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
    final resolvedInput = await _resolveRedirectUrl(rawInput);
    final parsed = parseImportUrl(resolvedInput);
    if (parsed == null) {
      throw const PlaylistImportException(
        'Paste a valid YouTube Music, YouTube, Spotify, or Apple Music link',
      );
    }

    switch (parsed.source) {
      case PlaylistImportSource.spotify:
        return _importSpotify(
          resolvedInput,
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

  /// Follows HTTP redirects (301/302/307/308) so short links like
  /// `spotify.link/...`, `spoti.fi/...`, and Apple share links resolve first.
  Future<String> _resolveRedirectUrl(String raw) async {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return trimmed;
    final lower = trimmed.toLowerCase();
    final isShortLink =
        lower.contains('spotify.link') ||
        lower.contains('spoti.fi') ||
        lower.contains('apple.co/');
    final direct = parseImportUrl(trimmed);
    if (!isShortLink && direct != null) return trimmed;
    try {
      final resp = await _dio.get<String>(
        trimmed,
        options: Options(
          responseType: ResponseType.plain,
          followRedirects: true,
          maxRedirects: 5,
          validateStatus: (s) => s != null && s < 400,
          sendTimeout: const Duration(seconds: 10),
          receiveTimeout: const Duration(seconds: 10),
          headers: const {
            'User-Agent': _appleChromeUserAgent,
          },
        ),
      );
      final finalUri = resp.realUri.toString();
      if (finalUri.isNotEmpty) return finalUri;
    } catch (_) {}
    return trimmed;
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
      parsed,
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

  Future<({List<Track> tracks, int matchedCount, int skippedCount})>
  _matchTracksWithWorkers(
    List<Track> seeds, {
    void Function(int completed, int total)? onProgress,
    CancelToken? cancelToken,
  }) async {
    final total = seeds.length;
    final matched = List<Track>.from(seeds);
    final pending = <Track>[];
    var matchedCount = 0;
    var skippedCount = 0;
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

    Future<void> worker() async {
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
        final seed = seeds[idx];
        var stored = seed;
        try {
          final cleanTitle = _cleanMatchTitle(seed.title);
          final query =
              '${cleanTitle.isEmpty ? seed.title : cleanTitle} ${extractPrimaryArtist(seed.artist)}'
                  .trim();
          final candidates = await _streamResolver
              .searchAll(query, limitPerProvider: 5, cancelToken: cancelToken)
              .timeout(const Duration(seconds: 6))
              .catchError((_) => const <Track>[]);
          final best = findBestTrackMatch(
            seed,
            candidates,
            maxDurationDeltaMs: 15000,
          );
          if (best != null) {
            stored = best.copyWith(
              artworkUrl:
                  (best.artworkUrl != null && best.artworkUrl!.isNotEmpty)
                      ? best.artworkUrl
                      : seed.artworkUrl,
              album: best.album ?? seed.album,
            );
            matchedCount++;
          } else {
            skippedCount++;
          }
        } catch (_) {
          skippedCount++;
        } finally {
          matched[idx] = stored;
          pending.add(stored);
          if (pending.length >= 10) await flushPending();
          processedCount++;
          onProgress?.call(processedCount, total);
        }
      }
    }

    await Future.wait([
      for (var w = 0; w < math.min(2, total); w++) worker(),
    ]);
    await flushPending();

    if (cancelToken?.isCancelled ?? false) {
      throw const PlaylistImportException('Import canceled');
    }

    return (
      tracks: List<Track>.from(matched),
      matchedCount: matchedCount,
      skippedCount: skippedCount,
    );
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

    final unavailable =
        totalCount > matchedCount ? totalCount - matchedCount : 0;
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
      summaryMessage: unavailable > 0
          ? 'Imported ${incomingUnique.length} of $totalCount tracks ($unavailable unavailable)'
          : 'Added ${incomingUnique.length} tracks to "$finalName"',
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
    ParsedPlaylistLink parsed, {
    CancelToken? cancelToken,
  }) async {
    final storefront = parsed.storefront.isEmpty ? 'us' : parsed.storefront;
    final playlistId = parsed.entityId;
    String? title;
    String? artwork;
    List<Track> tracks = const [];
    var html = '';

    try {
      final resp = await _dio.get<String>(
        parsed.normalizedUrl,
        cancelToken: cancelToken,
        options: Options(
          responseType: ResponseType.plain,
          sendTimeout: const Duration(seconds: 10),
          receiveTimeout: const Duration(seconds: 10),
          headers: const {
            'User-Agent': _appleChromeUserAgent,
            'Accept-Language': 'en-US,en;q=0.9',
          },
        ),
      );
      html = resp.data ?? '';
    } catch (_) {
      html = '';
    }
    if (html.isEmpty) return null;

    // Layer 1: recursive serialized-server-data walker.
    try {
      final page = await Isolate.run(() => _parseAppleSsrHtmlStatic(html));
      title = page.title;
      artwork = page.artworkUrl;
      tracks = page.tracks;
      final expected = page.expectedTrackCount;
      final needsAmpApi =
          tracks.length <= 1 ||
          (expected != null && expected > tracks.length);
      if (needsAmpApi) {
        // Layer 2: anonymous web storefront JWT + amp-api pagination.
        final apiTracks = await _fetchAppleMusicAmpApiTracks(
          html: html,
          storefront: storefront,
          playlistId: playlistId,
          cancelToken: cancelToken,
        );
        if (apiTracks != null && apiTracks.isNotEmpty) {
          tracks = apiTracks;
        }
      }
      if (tracks.isEmpty) {
        // Layer 3: JSON-LD fallback (never treat og:title as 1 track).
        tracks = await Isolate.run(
          () => _parseAppleLdJsonTracksStatic(html),
        );
      }
    } catch (_) {}

    if (tracks.isEmpty) return null;
    return _ExtractedPlaylistData(
      title: (title != null && title.isNotEmpty)
          ? title
          : 'Imported Apple Music Playlist',
      artworkUrl: artwork ?? tracks.first.artworkUrl,
      tracks: tracks,
    );
  }

  Future<List<Track>?> _fetchAppleMusicAmpApiTracks({
    required String html,
    required String storefront,
    required String playlistId,
    CancelToken? cancelToken,
  }) async {
    try {
      final jsUrl = _extractAppleJsBundleUrlStatic(html);
      if (jsUrl == null) return null;
      final jsResp = await _dio
          .get<String>(
            jsUrl,
            cancelToken: cancelToken,
            options: Options(
              responseType: ResponseType.plain,
              sendTimeout: const Duration(seconds: 8),
              receiveTimeout: const Duration(seconds: 8),
              headers: const {'User-Agent': _appleChromeUserAgent},
            ),
          )
          .timeout(const Duration(seconds: 8));
      final jwt = _extractAppleJwtStatic(jsResp.data ?? '');
      if (jwt == null) return null;

      final tracks = <Track>[];
      final seenKeys = <String>{};
      String? next =
          'https://amp-api.music.apple.com/v1/catalog/$storefront/playlists/$playlistId/tracks?limit=100';
      for (var page = 0; page < 5 && next != null && next.isNotEmpty; page++) {
        if (cancelToken?.isCancelled ?? false) break;
        final url = next.startsWith('http')
            ? next
            : 'https://amp-api.music.apple.com$next';
        final resp = await _dio
            .get<Map<String, dynamic>>(
              url,
              cancelToken: cancelToken,
              options: Options(
                sendTimeout: const Duration(seconds: 10),
                receiveTimeout: const Duration(seconds: 10),
                headers: {
                  'Authorization': 'Bearer $jwt',
                  'Origin': 'https://music.apple.com',
                  'Referer': 'https://music.apple.com/',
                  'Accept-Language': 'en-US,en;q=0.9',
                  'User-Agent': _appleChromeUserAgent,
                },
              ),
            )
            .timeout(const Duration(seconds: 10));
        final data = resp.data;
        if (data == null) break;
        final items = data['data'];
        if (items is List) {
          for (final item in items) {
            if (item is! Map) continue;
            final attrs = item['attributes'];
            if (attrs is! Map) continue;
            final a = attrs.cast<String, dynamic>();
            final rawTitle = (a['name'] as String? ?? '').trim();
            if (rawTitle.isEmpty) continue;
            final trackTitle = decodeHtmlEntities(rawTitle);
            final trackArtist = decodeHtmlEntities(
              (a['artistName'] as String? ?? 'Unknown Artist').trim(),
            );
            final key =
                '${trackTitle.toLowerCase()}::${trackArtist.toLowerCase()}';
            if (!seenKeys.add(key)) continue;
            final durMs = (a['durationInMillis'] as num?)?.toInt() ?? 0;
            String? artUrl;
            final artworkMap = a['artwork'];
            if (artworkMap is Map && artworkMap['url'] is String) {
              artUrl = (artworkMap['url'] as String)
                  .replaceAll('{w}', '500')
                  .replaceAll('{h}', '500')
                  .replaceAll('{f}', 'jpg');
            }
            final idx = tracks.length;
            tracks.add(
              Track(
                id: 'am:${_shortHashStatic('$trackTitle::$trackArtist::$idx')}',
                title: trackTitle,
                artist: trackArtist,
                durationMs: durMs,
                artworkUrl: artUrl,
                source: 'apple_import',
                sourceId: '$idx',
              ),
            );
          }
        }
        if (tracks.length >= 500) break;
        final rawNext = data['next'];
        next = rawNext is String && rawNext.trim().isNotEmpty
            ? rawNext.trim()
            : null;
      }
      return tracks.isEmpty ? null : tracks;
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

final RegExp _appleJsBundleRegexStatic = RegExp(
  r'''<script[^>]*src=["']([^"']*assets/index[^"']*\.js)["']''',
  caseSensitive: false,
);
final RegExp _appleJwtRegexStatic = RegExp(
  r'eyJhbGciOiJFUzI1NiIs[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+',
);
final RegExp _appleOgImageRegexStatic = RegExp(
  r'''<meta[^>]*property=["']og:image["'][^>]*content=["']([^"']+)["']''',
  caseSensitive: false,
);

class _AppleSsrPage {
  const _AppleSsrPage({
    required this.title,
    required this.artworkUrl,
    required this.tracks,
    required this.expectedTrackCount,
  });

  final String? title;
  final String? artworkUrl;
  final List<Track> tracks;
  final int? expectedTrackCount;
}

_AppleSsrPage _parseAppleSsrHtmlStatic(String html) {
  String? title;
  String? artwork;
  int? expectedCount;
  final tracks = <Track>[];
  final seen = <String>{};

  final ogMatch = _ogTitleRegexStatic.firstMatch(html);
  if (ogMatch != null) {
    final cleaned = ogMatch
        .group(1)!
        .replaceAll(RegExp(r'\s+(?:on|-) Apple Music.*$', caseSensitive: false), '')
        .trim();
    if (cleaned.isNotEmpty) title = decodeHtmlEntities(cleaned);
  }

  String? artworkFrom(dynamic node) {
    if (node is Map) {
      final map = node.cast<String, dynamic>();
      final url = map['url'];
      if (url is String && url.trim().isNotEmpty) {
        return url
            .replaceAll('{w}', '500')
            .replaceAll('{h}', '500')
            .replaceAll('{f}', 'jpg');
      }
    }
    return null;
  }

  void addTrack(String rawTitle, String rawArtist, int durationMs, String? art) {
    final tTitle = decodeHtmlEntities(rawTitle.trim());
    if (tTitle.isEmpty) return;
    final tArtist = decodeHtmlEntities(
      rawArtist.trim().isEmpty ? 'Unknown Artist' : rawArtist.trim(),
    );
    final key = '${tTitle.toLowerCase()}::${tArtist.toLowerCase()}';
    if (!seen.add(key)) return;
    final idx = tracks.length;
    artwork ??= art;
    tracks.add(
      Track(
        id: 'am:${_shortHashStatic('$tTitle::$tArtist::$idx')}',
        title: tTitle,
        artist: tArtist,
        durationMs: durationMs,
        artworkUrl: art ?? artwork,
        source: 'apple_import',
        sourceId: '$idx',
      ),
    );
  }

  String joinLinks(dynamic links, {bool skipBrand = false}) {
    if (links is! List) return '';
    final names = <String>[];
    for (final item in links) {
      if (item is! Map) continue;
      final text = (item['title'] as String? ?? '').trim();
      if (text.isEmpty) continue;
      if (skipBrand &&
          (text.toLowerCase() == 'apple music' ||
              text.toLowerCase() == 'music')) {
        continue;
      }
      names.add(text);
    }
    return names.join(', ');
  }

  void walkSerialized(dynamic node) {
    if (node is List) {
      for (final item in node) {
        walkSerialized(item);
      }
      return;
    }
    if (node is! Map) return;
    final map = node.cast<String, dynamic>();

    for (final key in const [
      'trackCount',
      'itemCount',
      'songCount',
      'totalItems',
      'playlistItemCount',
      'numberOfItems',
    ]) {
      final v = map[key];
      if (v is num) {
        final n = v.toInt();
        if (n > 0 && (expectedCount == null || n > expectedCount!)) {
          expectedCount = n;
        }
      }
    }

    final playlistTitle = map['playlistTitle'];
    if (title == null &&
        playlistTitle is String &&
        playlistTitle.trim().isNotEmpty) {
      title = decodeHtmlEntities(playlistTitle.trim());
    }

    final itemKind = map['itemKind'];
    final descriptor = map['contentDescriptor'];
    final isDescriptorSong =
        descriptor is Map && descriptor['kind'] == 'song';
    final hasDuration =
        map.containsKey('durationInMillis') ||
        map.containsKey('durationMillis') ||
        map.containsKey('duration');
    final hasArtist =
        map['subtitleLinks'] is List || map['artistName'] is String;
    final isTrack =
        itemKind == 'trackLockup' ||
        isDescriptorSong ||
        (map['title'] is String &&
            hasArtist &&
            hasDuration &&
            itemKind != 'playlist');

    if (isTrack) {
      final rawTitle = map['title'] ?? map['name'];
      if (rawTitle is String) {
        var artist = joinLinks(map['subtitleLinks']);
        if (artist.isEmpty && map['artistName'] is String) {
          artist = (map['artistName'] as String).trim();
        }
        if (artist.isEmpty) {
          artist = joinLinks(map['tertiaryLinks'], skipBrand: true);
        }
        var durMs = 0;
        final rawDur =
            map['durationInMillis'] ??
            map['durationMillis'] ??
            map['duration'];
        if (rawDur is num) {
          if (map.containsKey('durationInMillis') ||
              map.containsKey('durationMillis')) {
            durMs = rawDur.toInt();
          } else {
            durMs = rawDur < 36000
                ? (rawDur * 1000).round()
                : rawDur.toInt();
          }
        }
        final art =
            artworkFrom(map['artwork']) ?? artworkFrom(map['artworkUrl']);
        addTrack(rawTitle, artist, durMs, art);
      }
    }

    for (final v in map.values) {
      if (v is Map || v is List) walkSerialized(v);
    }
  }

  for (final match in _appleSerializedRegexStatic.allMatches(html)) {
    final raw = match.group(1)?.trim();
    if (raw == null || raw.isEmpty) continue;
    try {
      walkSerialized(jsonDecode(raw));
    } catch (_) {}
  }

  if (artwork == null) {
    final ogImage = _appleOgImageRegexStatic.firstMatch(html);
    if (ogImage != null) {
      artwork = ogImage.group(1)?.trim();
    }
  }

  return _AppleSsrPage(
    title: title,
    artworkUrl: artwork,
    tracks: tracks,
    expectedTrackCount: expectedCount,
  );
}

List<Track> _parseAppleLdJsonTracksStatic(String html) {
  final tracks = <Track>[];
  final seen = <String>{};

  void collect(dynamic item) {
    if (item is! Map) return;
    final map = item.cast<String, dynamic>();
    final type = (map['@type'] as String? ?? '').toLowerCase();
    if (type == 'musicplaylist') return;
    final rawName = (map['name'] as String? ?? map['title'] as String? ?? '')
        .trim();
    if (rawName.isEmpty) return;
    var artist = 'Unknown Artist';
    final by = map['byArtist'] ?? map['artist'];
    if (by is Map) {
      final n = (by['name'] as String? ?? '').trim();
      if (n.isNotEmpty) artist = n;
    } else if (by is String && by.trim().isNotEmpty) {
      artist = by.trim();
    } else if (by is List) {
      final names = by
          .whereType<Map>()
          .map((e) => (e['name'] as String? ?? '').trim())
          .where((n) => n.isNotEmpty)
          .toList(growable: false);
      if (names.isNotEmpty) artist = names.join(', ');
    }
    var durMs = 0;
    final rawDur = map['duration'] ?? map['durationInMillis'];
    if (rawDur is String) {
      durMs = _parseIsoDurationMsStatic(rawDur);
    } else if (rawDur is num) {
      durMs = rawDur.toInt();
    }
    final title = decodeHtmlEntities(rawName);
    final cleanArtist = decodeHtmlEntities(artist);
    final key = '${title.toLowerCase()}::${cleanArtist.toLowerCase()}';
    if (!seen.add(key)) return;
    final idx = tracks.length;
    tracks.add(
      Track(
        id: 'am:${_shortHashStatic('$title::$cleanArtist::$idx')}',
        title: title,
        artist: cleanArtist,
        durationMs: durMs,
        artworkUrl: null,
        source: 'apple_import',
        sourceId: '$idx',
      ),
    );
  }

  for (final match in _ldJsonRegexStatic.allMatches(html)) {
    final raw = match.group(1)?.trim();
    if (raw == null || raw.isEmpty) continue;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) continue;
      final map = decoded.cast<String, dynamic>();
      final list = map['track'] ?? map['itemListElement'];
      if (list is List) {
        for (final item in list) {
          if (item is Map && item['item'] is Map) {
            collect(item['item']);
          } else {
            collect(item);
          }
        }
      }
    } catch (_) {}
  }
  return tracks;
}

String? _extractAppleJsBundleUrlStatic(String html) {
  for (final m in _appleJsBundleRegexStatic.allMatches(html)) {
    var url = m.group(1)?.trim() ?? '';
    if (url.isEmpty) continue;
    if (url.startsWith('//')) url = 'https:$url';
    if (url.startsWith('/')) url = 'https://music.apple.com$url';
    return url;
  }
  return null;
}

String? _extractAppleJwtStatic(String js) {
  return _appleJwtRegexStatic.firstMatch(js)?.group(0);
}
