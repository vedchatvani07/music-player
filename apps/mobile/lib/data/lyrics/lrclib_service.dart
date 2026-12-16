import 'package:dio/dio.dart';

import '../../core/constants/app_constants.dart';
import '../db/daos/lyrics_dao.dart';
import '../models/lyric_models.dart';
import '../models/track.dart';
import 'lrc_parser.dart';

/// Cache-first LRCLIB client fetching synced LRC or plain lyrics with duration matching.
class LrclibService {
  LrclibService({
    Dio? dio,
    required this._lyricsDao,
  }) : _dio =
           dio ??
           Dio(
             BaseOptions(
               connectTimeout: AppConstants.defaultNetworkTimeout,
               receiveTimeout: AppConstants.defaultNetworkTimeout,
             ),
           );

  static const String _baseUrl = 'https://lrclib.net/api';
  static const String userAgentHeader =
      'MELO-Mobile/1.0.0 (https://github.com/melo-music-player)';

  /// Strips `(Official Video)`, `[Remastered]`, `feat.`/`ft.`, and standalone
  /// video/lyric noise before LRCLIB matching (ported from Desktop).
  static String sanitizeForLookup(String text) {
    final cleaned = text
        .replaceAll(RegExp(r'\(.*?\)'), ' ')
        .replaceAll(RegExp(r'\[.*?\]'), ' ')
        .replaceAll(
          RegExp(
            r'\b(?:official|music|video|audio|lyrics?|ft|feat)\b\.?',
            caseSensitive: false,
          ),
          ' ',
        )
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    return cleaned.isNotEmpty ? cleaned : text.trim();
  }

  final Dio _dio;
  final LyricsDao _lyricsDao;

  /// Fetches lyrics cache-first; returns `null` silently if unavailable or offline.
  Future<LyricsDocument?> getLyrics(
    Track track, {
    CancelToken? cancelToken,
  }) async {
    final cached = await _lyricsDao.getCachedLyrics(track.id);
    if (cached != null) {
      return LrcParser.parse(
        trackId: track.id,
        syncedLrc: cached.syncedLrc,
        plainLyrics: cached.plainLyrics,
        isInstrumentalFlag: cached.isInstrumental,
        trackDurationMs: track.durationMs,
      );
    }

    if (cancelToken?.isCancelled ?? false) return null;

    Map<String, dynamic>? payload = await _fetchExact(
      track,
      cancelToken: cancelToken,
    );

    if (payload == null && !(cancelToken?.isCancelled ?? false)) {
      payload = await _fetchSearchFallback(track, cancelToken: cancelToken);
    }

    if (payload == null) return null;

    final syncedLrc = payload['syncedLyrics'] as String?;
    final plainLyrics = payload['plainLyrics'] as String?;
    final isInstrumental = payload['instrumental'] as bool? ?? false;

    await _lyricsDao.saveLyricsCache(
      trackId: track.id,
      syncedLrc: syncedLrc,
      plainLyrics: plainLyrics,
      isInstrumental: isInstrumental,
    );

    return LrcParser.parse(
      trackId: track.id,
      syncedLrc: syncedLrc,
      plainLyrics: plainLyrics,
      isInstrumentalFlag: isInstrumental,
      trackDurationMs: track.durationMs,
    );
  }

  Future<Map<String, dynamic>?> _fetchExact(
    Track track, {
    CancelToken? cancelToken,
  }) async {
    final cleanTitle = sanitizeForLookup(track.title);
    final cleanArtist = sanitizeForLookup(track.artist);
    final durationSeconds = track.durationMs > 0
        ? (track.durationMs / 1000).round()
        : null;

    try {
      final resp = await _dio.get<Map<String, dynamic>>(
        '$_baseUrl/get',
        cancelToken: cancelToken,
        queryParameters: {
          'track_name': cleanTitle,
          'artist_name': cleanArtist,
          if (track.album != null && track.album!.trim().isNotEmpty)
            'album_name': track.album!.trim(),
          'duration': ?durationSeconds,
        },
        options: Options(headers: const {'User-Agent': userAgentHeader}),
      );
      return resp.data;
    } on DioException {
      return null;
    } catch (_) {
      return null;
    }
  }

  Future<Map<String, dynamic>?> _fetchSearchFallback(
    Track track, {
    CancelToken? cancelToken,
  }) async {
    final cleanTitle = sanitizeForLookup(track.title);
    final cleanArtist = sanitizeForLookup(track.artist);
    final query = '$cleanTitle $cleanArtist'.trim();
    if (query.isEmpty) return null;

    try {
      final resp = await _dio.get<List<dynamic>>(
        '$_baseUrl/search',
        cancelToken: cancelToken,
        queryParameters: {'q': query},
        options: Options(headers: const {'User-Agent': userAgentHeader}),
      );

      final items = resp.data;
      if (items == null || items.isEmpty) return null;

      final targetSec = track.durationMs > 0 ? track.durationMs / 1000.0 : null;
      Map<String, dynamic>? bestSynced;
      var bestSyncedDelta = double.infinity;
      Map<String, dynamic>? bestUnsynced;
      var bestUnsyncedDelta = double.infinity;

      for (final raw in items) {
        if (raw is! Map) continue;
        final item = raw.cast<String, dynamic>();
        final itemDur = (item['duration'] as num?)?.toDouble();
        var delta = 0.0;

        if (targetSec != null && itemDur != null && itemDur > 0) {
          delta = (targetSec - itemDur).abs();
          if (delta > 4.0) continue;
        }

        final synced = item['syncedLyrics'] as String?;
        final hasSynced = synced != null && synced.trim().isNotEmpty;
        final isInstr = item['instrumental'] as bool? ?? false;

        if (hasSynced || isInstr) {
          if (delta < bestSyncedDelta) {
            bestSyncedDelta = delta;
            bestSynced = item;
          }
        } else {
          if (delta < bestUnsyncedDelta) {
            bestUnsyncedDelta = delta;
            bestUnsynced = item;
          }
        }
      }

      return bestSynced ?? bestUnsynced;
    } on DioException {
      return null;
    } catch (_) {
      return null;
    }
  }
}
