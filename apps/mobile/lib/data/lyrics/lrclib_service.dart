import 'package:dio/dio.dart';

import '../db/daos/lyrics_dao.dart';
import '../models/lyric_models.dart';
import '../models/track.dart';
import '../providers/innertube_provider.dart';
import 'lrc_parser.dart';
import 'lyrics_normalizer.dart';

/// Backwards-compatible alias for the upgraded 4-tier lyrics client.
typedef LyricsService = LrclibService;

class _LyricsCandidate {
  const _LyricsCandidate({
    this.syncedLrc,
    this.plainLyrics,
    this.isInstrumental = false,
    required this.source,
    this.submitterName,
    this.sourceUrl,
    this.etag,
  });

  final String? syncedLrc;
  final String? plainLyrics;
  final bool isInstrumental;
  final String source;
  final String? submitterName;
  final String? sourceUrl;
  final String? etag;

  bool get hasSynced => syncedLrc != null && syncedLrc!.trim().isNotEmpty;
  bool get hasPlain => plainLyrics != null && plainLyrics!.trim().isNotEmpty;
  bool get isUsable => isInstrumental || hasSynced || hasPlain;
}

/// 4-Tier Indie Lyrics Waterfall & Cache-First Client:
///   0. Local SQLite (`lyrics_cache`) + 10-minute in-memory negative cache
///   1. LRCLIB (`/api/get` -> `/api/search`)
///   2. Unison Indie API (`?v=<videoId>` / `?song=&artist=`, LRC/TTML/Plain + ETag)
///   3. SimpMusic Lyrics API (`/v1/<videoId>` -> `/v1/search`, max 25 req/60s)
///   4. YouTube Music Native (`next` -> `MPLYt_...` `browse`)
class LrclibService {
  LrclibService({
    Dio? dio,
    required this._lyricsDao,
    this._innerTubeProvider,
    SlidingWindowRateLimiter? simpMusicLimiter,
    DateTime Function()? clock,
  }) : _dio =
           dio ??
           Dio(
             BaseOptions(
               connectTimeout: const Duration(milliseconds: 3500),
               receiveTimeout: const Duration(milliseconds: 3500),
             ),
           ),
       _simpMusicLimiter =
           simpMusicLimiter ??
           SlidingWindowRateLimiter(
             maxRequests: 25,
             window: const Duration(seconds: 60),
             clock: clock,
           ),
       _clock = clock ?? DateTime.now;

  static const String _lrclibBaseUrl = 'https://lrclib.net/api';
  static const String _unisonBaseUrl = 'https://unison.mrbot.uk/api/lyrics';
  static const String _simpMusicBaseUrl = 'https://api-lyrics.simpmusic.org/v1';
  static const String userAgentHeader =
      'MELO/1.1.3 (https://github.com/vedchatvani07/music-player)';
  static const Duration _tierTimeout = Duration(milliseconds: 3500);
  static const Duration _negativeCacheTtl = Duration(minutes: 10);

  /// Cleans bracketed/video noise before looking up lyrics across all tiers.
  static String sanitizeForLookup(String text) =>
      LyricsNormalizer.normalizeLookupTitle(text);

  final Dio _dio;
  final LyricsDao _lyricsDao;
  final InnerTubeProvider? _innerTubeProvider;
  final SlidingWindowRateLimiter _simpMusicLimiter;
  final DateTime Function() _clock;
  final Map<String, DateTime> _negativeCache = <String, DateTime>{};

  bool _isNegativeCached(String trackId) {
    final ts = _negativeCache[trackId];
    if (ts == null) return false;
    if (_clock().difference(ts) > _negativeCacheTtl) {
      _negativeCache.remove(trackId);
      return false;
    }
    return true;
  }

  void clearNegativeCache([String? trackId]) {
    if (trackId == null) {
      _negativeCache.clear();
    } else {
      _negativeCache.remove(trackId);
    }
  }

  String? _extractYoutubeVideoId(Track track) {
    final src = track.source.toLowerCase();
    final raw = track.sourceId.trim().isNotEmpty
        ? track.sourceId.trim()
        : track.id.trim();
    final cleaned = raw.startsWith('yt:') ? raw.substring(3) : raw;
    if (src == 'youtube' || track.id.startsWith('yt:')) {
      if (RegExp(r'^[A-Za-z0-9_-]{11}$').hasMatch(cleaned)) {
        return cleaned;
      }
    }
    return null;
  }

  LyricsDocument _buildDocument(
    Track track, {
    required String? syncedLrc,
    required String? plainLyrics,
    required bool isInstrumental,
    String? source,
    String? submitterName,
    String? sourceUrl,
    String? etag,
    int offsetMs = 0,
  }) {
    final parsed = LrcParser.parse(
      trackId: track.id,
      syncedLrc: syncedLrc,
      plainLyrics: plainLyrics,
      isInstrumentalFlag: isInstrumental,
      trackDurationMs: track.durationMs,
    );
    return parsed.copyWith(
      source: source,
      submitterName: submitterName,
      sourceUrl: sourceUrl,
      etag: etag,
      offsetMs: offsetMs,
    );
  }

  /// Fetches lyrics cache-first across the 4-tier waterfall; returns `null` if
  /// unavailable everywhere (cached only in RAM for 10 minutes, never SQLite).
  Future<LyricsDocument?> getLyrics(
    Track track, {
    CancelToken? cancelToken,
  }) async {
    final cached = await _lyricsDao.getCachedLyricsExtended(track.id);
    if (cached != null) {
      final hasSynced =
          cached.syncedLrc != null && cached.syncedLrc!.trim().isNotEmpty;
      final hasPlain =
          cached.plainLyrics != null && cached.plainLyrics!.trim().isNotEmpty;
      if (cached.isInstrumental || hasSynced || hasPlain) {
        return _buildDocument(
          track,
          syncedLrc: cached.syncedLrc,
          plainLyrics: cached.plainLyrics,
          isInstrumental: cached.isInstrumental,
          source: cached.source,
          submitterName: cached.submitterName,
          sourceUrl: cached.sourceUrl,
          etag: cached.etag,
          offsetMs: cached.offsetMs,
        );
      }
    }

    if (cancelToken?.isCancelled ?? false) return null;
    if (_isNegativeCached(track.id)) return null;

    _LyricsCandidate? bestPlainFallback;

    // Tier 1: LRCLIB
    final t1 = await _fetchTier1Lrclib(track, cancelToken: cancelToken);
    if (t1 != null) {
      if (t1.isInstrumental || t1.hasSynced) {
        return _persistAndReturn(track, t1, existingOffset: cached?.offsetMs);
      }
      if (t1.hasPlain) {
        bestPlainFallback = t1;
      }
    }
    if (cancelToken?.isCancelled ?? false) return null;

    // Tier 2: Unison Indie API (upgrades plain-only or resolves missing)
    final t2 = await _fetchTier2Unison(
      track,
      cachedEtag: cached?.etag,
      cancelToken: cancelToken,
    );
    if (t2 != null) {
      if (t2.isInstrumental || t2.hasSynced) {
        return _persistAndReturn(track, t2, existingOffset: cached?.offsetMs);
      }
      if (t2.hasPlain && bestPlainFallback == null) {
        bestPlainFallback = t2;
      }
    }
    if (cancelToken?.isCancelled ?? false) return null;

    // Tier 3: SimpMusic Lyrics API
    final t3 = await _fetchTier3SimpMusic(track, cancelToken: cancelToken);
    if (t3 != null) {
      if (t3.isInstrumental || t3.hasSynced) {
        return _persistAndReturn(track, t3, existingOffset: cached?.offsetMs);
      }
      if (t3.hasPlain && bestPlainFallback == null) {
        bestPlainFallback = t3;
      }
    }
    if (cancelToken?.isCancelled ?? false) return null;

    // Tier 4: YouTube Music Native (`next` -> `MPLYt_...` `browse`)
    final ytId = _extractYoutubeVideoId(track);
    if (_innerTubeProvider != null && ytId != null) {
      try {
        final nativeRes = await _innerTubeProvider
            .fetchNativeLyrics(ytId, cancelToken: cancelToken)
            .timeout(const Duration(milliseconds: 4200));
        if (nativeRes != null) {
          final hasSynced =
              nativeRes.syncedLrc != null && nativeRes.syncedLrc!.trim().isNotEmpty;
          final hasPlain =
              nativeRes.plainLyrics != null &&
              nativeRes.plainLyrics!.trim().isNotEmpty;
          if (hasSynced || (hasPlain && bestPlainFallback == null)) {
            final t4 = _LyricsCandidate(
              syncedLrc: nativeRes.syncedLrc,
              plainLyrics: nativeRes.plainLyrics,
              source: 'youtube_music',
              submitterName: nativeRes.submitterName,
            );
            if (t4.hasSynced) {
              return await _persistAndReturn(
                track,
                t4,
                existingOffset: cached?.offsetMs,
              );
            }
            bestPlainFallback ??= t4;
          }
        }
      } catch (_) {}
    }

    if (bestPlainFallback != null) {
      return _persistAndReturn(
        track,
        bestPlainFallback,
        existingOffset: cached?.offsetMs,
      );
    }

    // Do NOT persist misses in SQLite — record short-lived negative RAM cache.
    _negativeCache[track.id] = _clock();
    return null;
  }

  Future<LyricsDocument> _persistAndReturn(
    Track track,
    _LyricsCandidate candidate, {
    int? existingOffset,
  }) async {
    _negativeCache.remove(track.id);
    try {
      await _lyricsDao.saveLyricsCacheExtended(
        trackId: track.id,
        syncedLrc: candidate.syncedLrc,
        plainLyrics: candidate.plainLyrics,
        isInstrumental: candidate.isInstrumental,
        source: candidate.source,
        submitterName: candidate.submitterName,
        sourceUrl: candidate.sourceUrl,
        etag: candidate.etag,
        offsetMs: existingOffset,
      );
    } catch (_) {
      // Preserve in-memory return even if track row is not yet in `tracks` table.
    }
    return _buildDocument(
      track,
      syncedLrc: candidate.syncedLrc,
      plainLyrics: candidate.plainLyrics,
      isInstrumental: candidate.isInstrumental,
      source: candidate.source,
      submitterName: candidate.submitterName,
      sourceUrl: candidate.sourceUrl,
      etag: candidate.etag,
      offsetMs: existingOffset ?? 0,
    );
  }

  // ── Tier 1: LRCLIB ────────────────────────────────────────────────────────

  Future<_LyricsCandidate?> _fetchTier1Lrclib(
    Track track, {
    CancelToken? cancelToken,
  }) async {
    final exact = await _fetchLrclibExact(track, cancelToken: cancelToken);
    if (exact != null && (exact.isInstrumental || exact.hasSynced)) {
      return exact;
    }
    if (cancelToken?.isCancelled ?? false) return exact;
    final searched = await _fetchLrclibSearchFallback(
      track,
      cancelToken: cancelToken,
    );
    if (searched != null && (searched.isInstrumental || searched.hasSynced)) {
      return searched;
    }
    return exact ?? searched;
  }

  Future<_LyricsCandidate?> _fetchLrclibExact(
    Track track, {
    CancelToken? cancelToken,
  }) async {
    final cleanTitle = LyricsNormalizer.normalizeLookupTitle(track.title);
    final cleanArtist = LyricsNormalizer.extractPrimaryArtist(track.artist);
    final durationSeconds = track.durationMs > 0
        ? (track.durationMs / 1000).round()
        : null;

    try {
      final resp = await _dio
          .get<Map<String, dynamic>>(
            '$_lrclibBaseUrl/get',
            cancelToken: cancelToken,
            queryParameters: {
              'track_name': cleanTitle,
              'artist_name': cleanArtist,
              if (track.album != null && track.album!.trim().isNotEmpty)
                'album_name': track.album!.trim(),
              'duration': ?durationSeconds,
            },
            options: Options(
              headers: const {'User-Agent': userAgentHeader},
              sendTimeout: _tierTimeout,
              receiveTimeout: _tierTimeout,
            ),
          )
          .timeout(_tierTimeout);
      final data = resp.data;
      if (data == null) return null;

      final candTitle = data['trackName']?.toString() ?? data['name']?.toString();
      final candArtist = data['artistName']?.toString();
      final candDurSec = (data['duration'] as num?)?.round();
      if (candTitle != null &&
          candTitle.isNotEmpty &&
          !LyricsNormalizer.isStrictLyricsMatch(
            targetTitle: track.title,
            targetArtist: track.artist,
            targetDurationMs: track.durationMs,
            candidateTitle: candTitle,
            candidateArtist: candArtist ?? '',
            candidateDurationSec: candDurSec,
          )) {
        return null;
      }

      final cand = _LyricsCandidate(
        syncedLrc: data['syncedLyrics'] as String?,
        plainLyrics: data['plainLyrics'] as String?,
        isInstrumental: data['instrumental'] as bool? ?? false,
        source: 'lrclib',
      );
      return cand.isUsable ? cand : null;
    } on DioException {
      return null;
    } catch (_) {
      return null;
    }
  }

  Future<_LyricsCandidate?> _fetchLrclibSearchFallback(
    Track track, {
    CancelToken? cancelToken,
  }) async {
    final cleanTitle = LyricsNormalizer.normalizeLookupTitle(track.title);
    final cleanArtist = LyricsNormalizer.extractPrimaryArtist(track.artist);
    final query = '$cleanTitle $cleanArtist'.trim();
    if (query.isEmpty) return null;

    try {
      final resp = await _dio
          .get<List<dynamic>>(
            '$_lrclibBaseUrl/search',
            cancelToken: cancelToken,
            queryParameters: {'q': query},
            options: Options(
              headers: const {'User-Agent': userAgentHeader},
              sendTimeout: _tierTimeout,
              receiveTimeout: _tierTimeout,
            ),
          )
          .timeout(_tierTimeout);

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
        final candTitle =
            (item['trackName'] ?? item['name'] ?? '').toString().trim();
        final candArtist = (item['artistName'] ?? '').toString().trim();
        final itemDur = (item['duration'] as num?)?.toDouble();

        if (!LyricsNormalizer.isStrictLyricsMatch(
          targetTitle: track.title,
          targetArtist: track.artist,
          targetDurationMs: track.durationMs,
          candidateTitle: candTitle.isEmpty ? cleanTitle : candTitle,
          candidateArtist: candArtist,
          candidateDurationSec: itemDur?.round(),
        )) {
          continue;
        }

        final delta = (targetSec != null && itemDur != null && itemDur > 0)
            ? (targetSec - itemDur).abs()
            : 0.0;
        final synced = item['syncedLyrics'] as String?;
        final hasSynced = synced != null && synced.trim().isNotEmpty;
        final isInstr = item['instrumental'] as bool? ?? false;

        if (hasSynced || isInstr) {
          if (delta < bestSyncedDelta) {
            bestSyncedDelta = delta;
            bestSynced = item;
          }
        } else {
          final plain = item['plainLyrics'] as String?;
          if (plain != null && plain.trim().isNotEmpty && delta < bestUnsyncedDelta) {
            bestUnsyncedDelta = delta;
            bestUnsynced = item;
          }
        }
      }

      final chosen = bestSynced ?? bestUnsynced;
      if (chosen == null) return null;
      final cand = _LyricsCandidate(
        syncedLrc: chosen['syncedLyrics'] as String?,
        plainLyrics: chosen['plainLyrics'] as String?,
        isInstrumental: chosen['instrumental'] as bool? ?? false,
        source: 'lrclib',
      );
      return cand.isUsable ? cand : null;
    } on DioException {
      return null;
    } catch (_) {
      return null;
    }
  }

  // ── Tier 2: Unison Indie API ──────────────────────────────────────────────

  Future<_LyricsCandidate?> _fetchTier2Unison(
    Track track, {
    String? cachedEtag,
    CancelToken? cancelToken,
  }) async {
    final ytId = _extractYoutubeVideoId(track);
    if (ytId != null) {
      final byVideo = await _queryUnison(
        queryParameters: {'v': ytId},
        track: track,
        cachedEtag: cachedEtag,
        enforceStrictMetadata: false,
        cancelToken: cancelToken,
      );
      if (byVideo != null && byVideo.isUsable) {
        return byVideo;
      }
    }

    if (cancelToken?.isCancelled ?? false) return null;
    final cleanTitle = LyricsNormalizer.normalizeLookupTitle(track.title);
    final cleanArtist = LyricsNormalizer.extractPrimaryArtist(track.artist);
    if (cleanTitle.isEmpty) return null;

    return _queryUnison(
      queryParameters: {
        'song': cleanTitle,
        if (cleanArtist.isNotEmpty) 'artist': cleanArtist,
      },
      track: track,
      cachedEtag: cachedEtag,
      enforceStrictMetadata: true,
      cancelToken: cancelToken,
    );
  }

  Future<_LyricsCandidate?> _queryUnison({
    required Map<String, dynamic> queryParameters,
    required Track track,
    required bool enforceStrictMetadata,
    String? cachedEtag,
    CancelToken? cancelToken,
  }) async {
    try {
      final headers = <String, String>{
        'User-Agent': userAgentHeader,
        if (cachedEtag != null && cachedEtag.trim().isNotEmpty)
          'If-None-Match': cachedEtag.trim(),
      };
      final resp = await _dio
          .get<dynamic>(
            _unisonBaseUrl,
            cancelToken: cancelToken,
            queryParameters: queryParameters,
            options: Options(
              headers: headers,
              sendTimeout: _tierTimeout,
              receiveTimeout: _tierTimeout,
              validateStatus: (code) =>
                  code != null && ((code >= 200 && code < 300) || code == 304),
            ),
          )
          .timeout(_tierTimeout);

      if (resp.statusCode == 304) return null;
      final body = resp.data;
      if (body is! Map) return null;
      final root = body.cast<String, dynamic>();
      final payload =
          (root['data'] is Map
              ? (root['data'] as Map).cast<String, dynamic>()
              : root);

      final candTitle =
          (payload['song'] ?? payload['title'] ?? payload['trackName'])
              ?.toString() ??
          '';
      final candArtist =
          (payload['artist'] ?? payload['artistName'])?.toString() ?? '';
      final candDurSec = (payload['duration'] as num?)?.round();
      final candDurMs = (payload['durationMs'] as num?)?.round();

      if (enforceStrictMetadata && candTitle.isNotEmpty) {
        if (!LyricsNormalizer.isStrictLyricsMatch(
          targetTitle: track.title,
          targetArtist: track.artist,
          targetDurationMs: track.durationMs,
          candidateTitle: candTitle,
          candidateArtist: candArtist,
          candidateDurationSec: candDurSec,
          candidateDurationMs: candDurMs,
        )) {
          return null;
        }
      } else if (track.durationMs > 0 &&
          ((candDurMs != null && candDurMs > 0) ||
              (candDurSec != null && candDurSec > 0))) {
        final effectiveCandMs = candDurMs ?? (candDurSec! * 1000);
        if ((track.durationMs - effectiveCandMs).abs() > 4000) {
          return null;
        }
      }

      final etag = resp.headers.value('etag') ?? payload['etag']?.toString();
      final submitterName =
          (payload['submitterName'] ??
                  payload['submitter'] ??
                  payload['contributor'] ??
                  payload['author'])
              ?.toString()
              .trim();
      final sourceUrl =
          (payload['sourceUrl'] ?? payload['url'])?.toString().trim();

      String? syncedLrc =
          (payload['lrc'] ?? payload['syncedLyrics'])?.toString();
      String? plainLyrics =
          (payload['plain'] ?? payload['plainLyrics'])?.toString();
      final ttmlRaw = payload['ttml']?.toString();
      final genericRaw = (payload['lyrics'] ?? payload['content'])?.toString();
      final format = payload['format']?.toString().toLowerCase() ?? '';

      if ((syncedLrc == null || syncedLrc.trim().isEmpty) &&
          (ttmlRaw != null && ttmlRaw.trim().isNotEmpty ||
              format == 'ttml' ||
              (genericRaw != null &&
                  (genericRaw.contains('<p ') || genericRaw.contains('<tt'))))) {
        final parsedTtml = TtmlParser.parse(ttmlRaw ?? genericRaw ?? '');
        syncedLrc = parsedTtml.syncedLrc;
        plainLyrics ??= parsedTtml.plainText;
      } else if ((syncedLrc == null || syncedLrc.trim().isEmpty) &&
          genericRaw != null &&
          genericRaw.trim().isNotEmpty) {
        if (format == 'lrc' ||
            RegExp(r'\[\d{1,2}:\d{2}(?:\.\d{1,3})?\]').hasMatch(genericRaw)) {
          syncedLrc = genericRaw;
        } else {
          plainLyrics ??= genericRaw;
        }
      }

      final cand = _LyricsCandidate(
        syncedLrc: (syncedLrc != null && syncedLrc.trim().isNotEmpty)
            ? syncedLrc
            : null,
        plainLyrics: (plainLyrics != null && plainLyrics.trim().isNotEmpty)
            ? plainLyrics
            : null,
        isInstrumental: payload['instrumental'] == true,
        source: 'unison',
        submitterName:
            submitterName != null && submitterName.isNotEmpty
                ? submitterName
                : null,
        sourceUrl:
            sourceUrl != null && sourceUrl.isNotEmpty
                ? sourceUrl
                : 'https://unison.mrbot.uk',
        etag: etag,
      );
      return cand.isUsable ? cand : null;
    } on DioException {
      return null;
    } catch (_) {
      return null;
    }
  }

  // ── Tier 3: SimpMusic Lyrics API ──────────────────────────────────────────

  Future<_LyricsCandidate?> _fetchTier3SimpMusic(
    Track track, {
    CancelToken? cancelToken,
  }) async {
    final ytId = _extractYoutubeVideoId(track);
    if (ytId != null && _simpMusicLimiter.tryAcquire()) {
      final byId = await _querySimpMusic(
        '$_simpMusicBaseUrl/$ytId',
        track: track,
        enforceStrictMetadata: false,
        cancelToken: cancelToken,
      );
      if (byId != null && byId.isUsable) {
        return byId;
      }
    }

    if (cancelToken?.isCancelled ?? false) return null;
    final cleanTitle = LyricsNormalizer.normalizeLookupTitle(track.title);
    final cleanArtist = LyricsNormalizer.extractPrimaryArtist(track.artist);
    final q = '$cleanTitle $cleanArtist'.trim();
    if (q.isEmpty) return null;

    if (!_simpMusicLimiter.tryAcquire()) {
      return null;
    }

    return _querySimpMusic(
      '$_simpMusicBaseUrl/search',
      queryParameters: {'q': q, 'limit': 5},
      track: track,
      enforceStrictMetadata: true,
      cancelToken: cancelToken,
    );
  }

  Future<_LyricsCandidate?> _querySimpMusic(
    String url, {
    Map<String, dynamic>? queryParameters,
    required Track track,
    required bool enforceStrictMetadata,
    CancelToken? cancelToken,
  }) async {
    try {
      final resp = await _dio
          .get<dynamic>(
            url,
            cancelToken: cancelToken,
            queryParameters: queryParameters,
            options: Options(
              headers: const {'User-Agent': userAgentHeader},
              sendTimeout: _tierTimeout,
              receiveTimeout: _tierTimeout,
            ),
          )
          .timeout(_tierTimeout);
      final root = resp.data;
      if (root == null) return null;

      final items = <Map<String, dynamic>>[];
      if (root is List) {
        for (final entry in root) {
          if (entry is Map) items.add(entry.cast<String, dynamic>());
        }
      } else if (root is Map) {
        final map = root.cast<String, dynamic>();
        final data = map['data'];
        if (data is List) {
          for (final entry in data) {
            if (entry is Map) items.add(entry.cast<String, dynamic>());
          }
        } else if (data is Map) {
          items.add(data.cast<String, dynamic>());
        } else {
          items.add(map);
        }
      }
      if (items.isEmpty) return null;

      _LyricsCandidate? bestSynced;
      _LyricsCandidate? bestPlain;

      for (final item in items) {
        final candTitle =
            (item['songTitle'] ?? item['title'] ?? item['trackName'] ?? '')
                .toString()
                .trim();
        final candArtist =
            (item['artistName'] ?? item['artist'] ?? '').toString().trim();
        final candDurSec =
            (item['durationSeconds'] as num?)?.round() ??
            (item['duration'] as num?)?.round();
        final candDurMs = (item['durationMs'] as num?)?.round();

        if (enforceStrictMetadata && candTitle.isNotEmpty) {
          if (!LyricsNormalizer.isStrictLyricsMatch(
            targetTitle: track.title,
            targetArtist: track.artist,
            targetDurationMs: track.durationMs,
            candidateTitle: candTitle,
            candidateArtist: candArtist,
            candidateDurationSec: candDurSec,
            candidateDurationMs: candDurMs,
          )) {
            continue;
          }
        } else if (track.durationMs > 0 &&
            ((candDurMs != null && candDurMs > 0) ||
                (candDurSec != null && candDurSec > 0))) {
          final effectiveMs = candDurMs ?? (candDurSec! * 1000);
          if ((track.durationMs - effectiveMs).abs() > 4000) {
            continue;
          }
        }

        final syncedRaw =
            (item['syncedLyrics'] ?? item['richSyncLyrics'] ?? item['lrc'])
                ?.toString();
        final plainRaw =
            (item['plainLyrics'] ?? item['plainLyric'] ?? item['lyrics'])
                ?.toString();
        final hasSynced = syncedRaw != null && syncedRaw.trim().isNotEmpty;
        final hasPlain = plainRaw != null && plainRaw.trim().isNotEmpty;
        if (!hasSynced && !hasPlain) continue;

        final cand = _LyricsCandidate(
          syncedLrc: hasSynced ? syncedRaw : null,
          plainLyrics: hasPlain ? plainRaw : null,
          source: 'simpmusic',
          submitterName: item['contributor']?.toString().trim(),
          sourceUrl: 'https://simpmusic.org',
        );
        if (hasSynced && bestSynced == null) {
          bestSynced = cand;
          break;
        } else if (!hasSynced && bestPlain == null) {
          bestPlain = cand;
        }
      }

      return bestSynced ?? bestPlain;
    } on DioException {
      return null;
    } catch (_) {
      return null;
    }
  }
}
