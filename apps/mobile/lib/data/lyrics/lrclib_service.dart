import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart';

import '../../core/system/offline_mode_controller.dart';
import '../../core/utils/track_normalization.dart';
import '../db/daos/lyrics_dao.dart';
import '../models/lyric_models.dart';
import '../models/track.dart';
import '../providers/audio_provider.dart';
import '../providers/innertube_provider.dart';
import 'embedded_lyrics_reader.dart';
import 'lrc_parser.dart';
import 'lyrics_normalizer.dart';

/// Backwards-compatible alias for the upgraded multi-tier lyrics client.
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

String _normalizeExactArtist(String rawArtist) {
  var clean = rawArtist.trim();
  if (clean.isEmpty) return '';
  clean = clean.replaceAll(
    RegExp(
      r'[\(\[][^)\]]*(?:official|audio|video|visualizer|lyric|lyrics|remaster|remastered|deluxe|explicit|clean|version|edit|hd|4k|uhd|hq|mv|live|radio|mono|stereo|bonus|soundtrack|ost)[^)\]]*[\)\]]',
      caseSensitive: false,
    ),
    ' ',
  );
  clean = clean.replaceAll(
    RegExp(
      r'(?<![A-Za-z])(?:feat\.?|ft\.?|featuring|with)(?![A-Za-z])',
      caseSensitive: false,
    ),
    ' ',
  );
  clean = clean.replaceAll(RegExp(r'\s+'), ' ').trim();
  return clean.isNotEmpty ? clean : rawArtist.trim();
}

/// Multi-Tier Clean-Room Lyrics Waterfall & Cache-First Client:
///   Tier 0 (Offline Instant): `lyrics.lrc` sidecars + embedded tags (MP4/FLAC/ID3)
///   ISRC Pre-Pass: BiniLyrics (`2.5s`) to identify ISRC + direct `lrc.red` TTML
///   Tier 1 (Word/Syllable Sync): LrcRed -> LyricsPlus (6-mirror race w/ sticky `lastGood`) -> Unison
///   Tier 2 (Line Sync): LRCLIB -> KuGou (3-step + instrumental stub filter) -> SimpMusic
///   Tier 3 (Fallback/Plain): YouTube Music -> Genius (`User-Agent: MELO`)
class LrclibService {
  LrclibService({
    Dio? dio,
    required this._lyricsDao,
    this._innerTubeProvider,
    SlidingWindowRateLimiter? simpMusicLimiter,
    DateTime Function()? clock,
    bool Function()? isOfflineMode,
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
       _clock = clock ?? DateTime.now,
       _isOfflineMode = isOfflineMode ?? (() => OfflineGuard.isActive);

  static const String _lrclibBaseUrl = 'https://lrclib.net/api';
  static const String _biniLyricsBaseUrl = 'https://lyrics-api.binimum.org/';
  static const String _lrcRedBaseUrl = 'https://lrc.red';
  static const List<String> _lyricsPlusMirrors = <String>[
    'https://lyricsplus.prjktla.my.id',
    'https://lyricsplus.atomix.one',
    'https://lyricsplus.binimum.org',
    'https://lyricsplus.prjktla.workers.dev',
    'https://lyricsplus-seven.vercel.app',
    'https://lyrics-plus-backend.vercel.app',
  ];
  static const String _unisonBoiduUrl = 'https://unison.boidu.dev/lyrics';
  static const String _unisonBaseUrl = 'https://unison.mrbot.uk/api/lyrics';
  static const String _simpMusicBaseUrl = 'https://api-lyrics.simpmusic.org/v1';
  static const String userAgentHeader =
      'MELO/1.1.3 (https://github.com/vedchatvani07/music-player)';
  static const String _geniusUserAgent = 'MELO';
  static const Duration _tierTimeout = Duration(milliseconds: 3500);
  static const Duration _biniTimeout = Duration(milliseconds: 2500);
  static const Duration _geniusTimeout = Duration(seconds: 8);
  static const Duration _negativeCacheTtl = Duration(minutes: 10);

  /// Cleans bracketed/video noise before looking up lyrics across all tiers.
  static String sanitizeForLookup(String text) =>
      LyricsNormalizer.normalizeLookupTitle(text);

  final Dio _dio;
  final LyricsDao _lyricsDao;
  final InnerTubeProvider? _innerTubeProvider;
  final SlidingWindowRateLimiter _simpMusicLimiter;
  final DateTime Function() _clock;
  final bool Function() _isOfflineMode;
  final Map<String, DateTime> _negativeCache = <String, DateTime>{};
  String? _lastGoodLyricsPlusMirror;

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

  String _normalizedLyricsKey(Track track) =>
      canonicalTrackLookupKey(track.title, track.artist);

  static String _fuzzyCleanTitle(String raw) {
    return raw
        .replaceAll(
          RegExp(
            r'\s*\((?:official\s*(?:video|audio|music\s*video)|lyric\s*video|lyrics|full\s*song|from\s*"[^"]*"|from\s*[^)]*|feat\.?[^)]*|ft\.?[^)]*)\)',
            caseSensitive: false,
          ),
          ' ',
        )
        .replaceAll(RegExp(r'\s*\[[^\]]*\]'), ' ')
        .replaceAll(
          RegExp(
            r'\b(?:feat\.?|ft\.?|acoustic|slowed|reverb)\b',
            caseSensitive: false,
          ),
          ' ',
        )
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
  }

  /// Fetches lyrics cache-first across `offline_lyrics` (0 ms) -> `lyrics_cache` ->
  /// Tier 0 (Embedded/Sidecar) -> ISRC pre-pass (`BiniLyrics`) ->
  /// Tier 1 (`LrcRed` -> `LyricsPlus` -> `Unison`) ->
  /// Tier 2 (`LRCLIB` exact & fuzzy `±10s` -> `MPLYt` YouTube Music -> `KuGou` -> `SimpMusic`) ->
  /// Tier 3 (YouTube Manual `timedtext` -> JioSaavn `lyrics.getLyrics` -> `Genius`).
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

    final normKey = _normalizedLyricsKey(track);
    final offline = await _lyricsDao.getOfflineLyrics(
      track.id,
      normalizedKey: normKey.isNotEmpty ? normKey : null,
    );
    if (offline != null) {
      final hasSynced =
          offline.syncedLrc != null && offline.syncedLrc!.trim().isNotEmpty;
      final hasPlain =
          offline.plainLyrics != null && offline.plainLyrics!.trim().isNotEmpty;
      if (hasSynced || hasPlain) {
        return _buildDocument(
          track,
          syncedLrc: offline.syncedLrc,
          plainLyrics: offline.plainLyrics,
          isInstrumental: false,
          source: offline.source,
        );
      }
    }

    if (cancelToken?.isCancelled ?? false) return null;

    _LyricsCandidate? bestPlainFallback;

    // Tier 0 (Offline Instant): sidecar lyrics.lrc or embedded MP4/FLAC/ID3 tags
    final embedded = await EmbeddedLyricsReader.readForTrack(track);
    if (embedded != null) {
      final hasSynced =
          embedded.syncedLrc != null && embedded.syncedLrc!.trim().isNotEmpty;
      final hasPlain =
          embedded.plainLyrics != null && embedded.plainLyrics!.trim().isNotEmpty;
      if (hasSynced) {
        return _persistAndReturn(
          track,
          _LyricsCandidate(
            syncedLrc: embedded.syncedLrc,
            source: 'embedded',
          ),
          existingOffset: cached?.offsetMs,
        );
      }
      if (hasPlain) {
        bestPlainFallback = _LyricsCandidate(
          plainLyrics: embedded.plainLyrics,
          source: 'embedded',
        );
      }
    }

    if (cancelToken?.isCancelled ?? false) return null;
    if (_isOfflineMode()) {
      if (bestPlainFallback != null) {
        return _persistAndReturn(
          track,
          bestPlainFallback,
          existingOffset: cached?.offsetMs,
        );
      }
      return null;
    }
    if (_isNegativeCached(track.id)) {
      if (bestPlainFallback != null) {
        return _persistAndReturn(
          track,
          bestPlainFallback,
          existingOffset: cached?.offsetMs,
        );
      }
      return null;
    }

    // ISRC Pre-Pass: BiniLyrics (2.5s timeout)
    var resolvedIsrc = track.isrc?.trim();
    final bini = await _fetchBiniLyrics(
      track,
      isrc: resolvedIsrc,
      cancelToken: cancelToken,
    );
    if (bini.isrc != null && bini.isrc!.isNotEmpty) {
      resolvedIsrc = bini.isrc;
    }
    if (bini.candidate != null && bini.candidate!.hasSynced) {
      return _persistAndReturn(
        track,
        bini.candidate!,
        existingOffset: cached?.offsetMs,
      );
    }
    if (bini.candidate != null &&
        bini.candidate!.hasPlain &&
        bestPlainFallback == null) {
      bestPlainFallback = bini.candidate;
    }
    if (cancelToken?.isCancelled ?? false) return null;

    // Tier 1A: LrcRed (ISRC direct TTML -> /search.json)
    final tLrcRed = await _fetchLrcRed(
      track,
      isrc: resolvedIsrc,
      cancelToken: cancelToken,
    );
    if (tLrcRed != null) {
      if (tLrcRed.hasSynced) {
        return _persistAndReturn(
          track,
          tLrcRed,
          existingOffset: cached?.offsetMs,
        );
      }
      if (tLrcRed.hasPlain && bestPlainFallback == null) {
        bestPlainFallback = tLrcRed;
      }
    }
    if (cancelToken?.isCancelled ?? false) return null;

    // Tier 1B: LyricsPlus (6-mirror concurrent race w/ sticky lastGood)
    final tLyricsPlus = await _fetchLyricsPlus(
      track,
      isrc: resolvedIsrc,
      cancelToken: cancelToken,
    );
    if (tLyricsPlus != null) {
      if (tLyricsPlus.hasSynced) {
        return _persistAndReturn(
          track,
          tLyricsPlus,
          existingOffset: cached?.offsetMs,
        );
      }
      if (tLyricsPlus.hasPlain && bestPlainFallback == null) {
        bestPlainFallback = tLyricsPlus;
      }
    }
    if (cancelToken?.isCancelled ?? false) return null;

    // Tier 1C: Unison (unison.boidu.dev -> unison.mrbot.uk)
    final tUnison = await _fetchTier2Unison(
      track,
      cachedEtag: cached?.etag,
      cancelToken: cancelToken,
    );
    if (tUnison != null) {
      if (tUnison.isInstrumental || tUnison.hasSynced) {
        return _persistAndReturn(
          track,
          tUnison,
          existingOffset: cached?.offsetMs,
        );
      }
      if (tUnison.hasPlain && bestPlainFallback == null) {
        bestPlainFallback = tUnison;
      }
    }
    if (cancelToken?.isCancelled ?? false) return null;

    // Tier 2A: LRCLIB
    final tLrclib = await _fetchTier1Lrclib(track, cancelToken: cancelToken);
    if (tLrclib != null) {
      if (tLrclib.isInstrumental || tLrclib.hasSynced) {
        return _persistAndReturn(
          track,
          tLrclib,
          existingOffset: cached?.offsetMs,
        );
      }
      if (tLrclib.hasPlain && bestPlainFallback == null) {
        bestPlainFallback = tLrclib;
      }
    }
    if (cancelToken?.isCancelled ?? false) return null;

    // Tier 2B (promoted): YouTube Music MPLYt Native (searches YT Music when track is non-YT)
    var ytId = _extractYoutubeVideoId(track);
    if (_innerTubeProvider != null && ytId == null) {
      try {
        final q = '${_fuzzyCleanTitle(track.title)} ${LyricsNormalizer.extractPrimaryArtist(track.artist)}'.trim();
        if (q.isNotEmpty) {
          final ytHits = await _innerTubeProvider
              .search(q, limit: 3, cancelToken: cancelToken)
              .timeout(const Duration(milliseconds: 3000));
          final best = findBestTrackMatch(track, ytHits, maxDurationDeltaMs: 12000);
          if (best != null && best.sourceId.trim().isNotEmpty) {
            ytId = best.sourceId.trim();
          }
        }
      } catch (_) {}
    }
    if (_innerTubeProvider != null && ytId != null) {
      try {
        final nativeRes = await _innerTubeProvider
            .fetchNativeLyrics(ytId, cancelToken: cancelToken)
            .timeout(const Duration(milliseconds: 4200));
        if (nativeRes != null) {
          final hasSynced =
              nativeRes.syncedLrc != null &&
              nativeRes.syncedLrc!.trim().isNotEmpty;
          final hasPlain =
              nativeRes.plainLyrics != null &&
              nativeRes.plainLyrics!.trim().isNotEmpty;
          if (hasSynced || (hasPlain && bestPlainFallback == null)) {
            final tYt = _LyricsCandidate(
              syncedLrc: nativeRes.syncedLrc,
              plainLyrics: nativeRes.plainLyrics,
              source: 'youtube_music',
              submitterName: nativeRes.submitterName,
            );
            if (tYt.hasSynced) {
              return await _persistAndReturn(
                track,
                tYt,
                existingOffset: cached?.offsetMs,
              );
            }
            bestPlainFallback ??= tYt;
          }
        }
      } catch (_) {}
    }
    if (cancelToken?.isCancelled ?? false) return null;

    // Tier 2C: KuGou (3-step search -> lyrics -> Base64 LRC, instrumental guard)
    final tKuGou = await _fetchKuGou(track, cancelToken: cancelToken);
    if (tKuGou != null && tKuGou.hasSynced) {
      return _persistAndReturn(
        track,
        tKuGou,
        existingOffset: cached?.offsetMs,
      );
    }
    if (cancelToken?.isCancelled ?? false) return null;

    // Tier 2D: SimpMusic Lyrics API
    final tSimp = await _fetchTier3SimpMusic(track, cancelToken: cancelToken);
    if (tSimp != null) {
      if (tSimp.isInstrumental || tSimp.hasSynced) {
        return _persistAndReturn(
          track,
          tSimp,
          existingOffset: cached?.offsetMs,
        );
      }
      if (tSimp.hasPlain && bestPlainFallback == null) {
        bestPlainFallback = tSimp;
      }
    }
    if (cancelToken?.isCancelled ?? false) return null;

    // Tier 4: YouTube Manual Captions `timedtext` (skips auto-generated ASR)
    if (_innerTubeProvider != null && ytId != null) {
      try {
        final capRes = await _innerTubeProvider
            .fetchManualTimedTextLyrics(ytId, cancelToken: cancelToken)
            .timeout(const Duration(milliseconds: 3800));
        if (capRes != null) {
          final hasSynced =
              capRes.syncedLrc != null && capRes.syncedLrc!.trim().isNotEmpty;
          final hasPlain =
              capRes.plainLyrics != null && capRes.plainLyrics!.trim().isNotEmpty;
          if (hasSynced) {
            return await _persistAndReturn(
              track,
              _LyricsCandidate(
                syncedLrc: capRes.syncedLrc,
                plainLyrics: capRes.plainLyrics,
                source: 'youtube_captions',
              ),
              existingOffset: cached?.offsetMs,
            );
          }
          if (hasPlain && bestPlainFallback == null) {
            bestPlainFallback = _LyricsCandidate(
              plainLyrics: capRes.plainLyrics,
              source: 'youtube_captions',
            );
          }
        }
      } catch (_) {}
    }
    if (cancelToken?.isCancelled ?? false) return null;

    // Tier 5: JioSaavn `lyrics.getLyrics` plain fallback (direct ID or lightweight search for YT tracks)
    if (bestPlainFallback == null) {
      String? saavnId;
      if (track.source == 'jiosaavn' && track.sourceId.trim().isNotEmpty) {
        saavnId = track.sourceId.trim();
      } else if (track.source != 'jiosaavn') {
        saavnId = await _searchJioSaavnLyricsId(
          track,
          cancelToken: cancelToken,
        );
      }
      if (saavnId != null && saavnId.isNotEmpty) {
        final tSaavn = await _fetchJioSaavnLyrics(
          saavnId,
          cancelToken: cancelToken,
        );
        if (tSaavn != null && tSaavn.hasPlain) {
          bestPlainFallback = tSaavn;
        }
      }
    }
    if (cancelToken?.isCancelled ?? false) return null;

    // Tier 6: Genius plain-text last resort (non-browser User-Agent: MELO)
    if (bestPlainFallback == null) {
      final tGenius = await _fetchGenius(track, cancelToken: cancelToken);
      if (tGenius != null && tGenius.hasPlain) {
        bestPlainFallback = tGenius;
      }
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
      final normKey = _normalizedLyricsKey(track);
      await _lyricsDao.saveOfflineLyrics(
        trackId: track.id,
        normalizedKey: normKey.isNotEmpty ? normKey : null,
        syncedLrc: candidate.syncedLrc,
        plainLyrics: candidate.plainLyrics,
        source: candidate.source,
      );
    } catch (_) {}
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

  // ── ISRC Pre-Pass: BiniLyrics ─────────────────────────────────────────────

  Future<({String? isrc, _LyricsCandidate? candidate})> _fetchBiniLyrics(
    Track track, {
    String? isrc,
    CancelToken? cancelToken,
  }) async {
    final cleanTitle = LyricsNormalizer.normalizeLookupTitle(track.title);
    final cleanArtist = LyricsNormalizer.extractPrimaryArtist(track.artist);
    if (cleanTitle.isEmpty && (isrc == null || isrc.isEmpty)) {
      return (isrc: null, candidate: null);
    }

    try {
      final durationSec = track.durationMs > 0
          ? (track.durationMs / 1000).round()
          : null;
      final resp = await _dio
          .get<dynamic>(
            _biniLyricsBaseUrl,
            cancelToken: cancelToken,
            queryParameters: {
              if (isrc != null && isrc.isNotEmpty) 'isrc': isrc,
              if (cleanTitle.isNotEmpty) 'track': cleanTitle,
              if (cleanArtist.isNotEmpty) 'artist': cleanArtist,
              if (track.album != null && track.album!.trim().isNotEmpty)
                'album': track.album!.trim(),
              if (durationSec != null && durationSec > 0)
                'duration': durationSec,
            },
            options: Options(
              headers: const {'User-Agent': userAgentHeader},
              sendTimeout: _biniTimeout,
              receiveTimeout: _biniTimeout,
              validateStatus: (s) => s != null && s < 500,
            ),
          )
          .timeout(_biniTimeout);
      if ((resp.statusCode ?? 0) < 200 || (resp.statusCode ?? 0) >= 300) {
        return (isrc: null, candidate: null);
      }
      final map = _asMap(resp.data);
      if (map == null) return (isrc: null, candidate: null);

      final foundIsrc = (map['isrc'] as String?)?.trim();
      final ttmlUrl =
          (map['lyricsUrl'] as String? ?? map['ttmlUrl'] as String?)?.trim();
      final inlineTtml = (map['ttml'] as String?)?.trim();
      final inlineLrc = (map['lrc'] as String?)?.trim();

      String? ttmlBody = inlineTtml;
      if ((ttmlBody == null || ttmlBody.isEmpty) &&
          ttmlUrl != null &&
          ttmlUrl.startsWith('http')) {
        try {
          final ttmlResp = await _dio
              .get<String>(
                ttmlUrl,
                cancelToken: cancelToken,
                options: Options(
                  responseType: ResponseType.plain,
                  sendTimeout: _biniTimeout,
                  receiveTimeout: _biniTimeout,
                ),
              )
              .timeout(_biniTimeout);
          if ((ttmlResp.statusCode ?? 0) == 200) {
            ttmlBody = ttmlResp.data?.trim();
          }
        } catch (_) {}
      }

      if (ttmlBody != null &&
          ttmlBody.isNotEmpty &&
          (ttmlBody.contains('<p ') || ttmlBody.contains('<tt'))) {
        return (
          isrc: foundIsrc,
          candidate: _LyricsCandidate(
            syncedLrc: ttmlBody,
            source: 'binilyrics',
            sourceUrl: ttmlUrl ?? _biniLyricsBaseUrl,
          ),
        );
      }
      if (inlineLrc != null &&
          inlineLrc.isNotEmpty &&
          !LrcParser.isKuGouInstrumentalNotice(inlineLrc)) {
        return (
          isrc: foundIsrc,
          candidate: _LyricsCandidate(
            syncedLrc: inlineLrc,
            source: 'binilyrics',
            sourceUrl: _biniLyricsBaseUrl,
          ),
        );
      }
      return (isrc: foundIsrc, candidate: null);
    } catch (_) {
      return (isrc: null, candidate: null);
    }
  }

  // ── Tier 1A: LrcRed ───────────────────────────────────────────────────────

  Future<_LyricsCandidate?> _fetchLrcRed(
    Track track, {
    String? isrc,
    CancelToken? cancelToken,
  }) async {
    final cleanIsrc = isrc?.trim().toUpperCase();
    if (cleanIsrc != null && cleanIsrc.isNotEmpty) {
      try {
        final directUrl = '$_lrcRedBaseUrl/s/$cleanIsrc.ttml';
        final resp = await _dio
            .get<String>(
              directUrl,
              cancelToken: cancelToken,
              options: Options(
                responseType: ResponseType.plain,
                headers: const {'User-Agent': userAgentHeader},
                sendTimeout: _tierTimeout,
                receiveTimeout: _tierTimeout,
                validateStatus: (s) => s != null && s < 500,
              ),
            )
            .timeout(_tierTimeout);
        final body = resp.data?.trim() ?? '';
        if (resp.statusCode == 200 &&
            body.isNotEmpty &&
            (body.contains('<p ') || body.contains('<tt'))) {
          return _LyricsCandidate(
            syncedLrc: body,
            source: 'lrc_red',
            sourceUrl: directUrl,
          );
        }
      } catch (_) {}
    }

    if (cancelToken?.isCancelled ?? false) return null;
    final cleanTitle = LyricsNormalizer.normalizeLookupTitle(track.title);
    final cleanArtist = LyricsNormalizer.extractPrimaryArtist(track.artist);
    final q = '$cleanTitle $cleanArtist'.trim();
    if (q.isEmpty) return null;

    try {
      final resp = await _dio
          .get<dynamic>(
            '$_lrcRedBaseUrl/search.json',
            cancelToken: cancelToken,
            queryParameters: {'q': q},
            options: Options(
              headers: const {'User-Agent': userAgentHeader},
              sendTimeout: _tierTimeout,
              receiveTimeout: _tierTimeout,
              validateStatus: (s) => s != null && s < 500,
            ),
          )
          .timeout(_tierTimeout);
      if ((resp.statusCode ?? 0) != 200) return null;
      final hits = _extractList(resp.data);
      final targetSec = track.durationMs > 0 ? track.durationMs / 1000.0 : null;
      for (final hit in hits) {
        final candTitle =
            (hit['title'] ?? hit['name'] ?? hit['trackName'] ?? '').toString();
        final candArtist =
            (hit['artist'] ?? hit['artistName'] ?? '').toString();
        final candDurSec = (hit['duration'] as num?)?.toDouble();
        if (candDurSec != null && targetSec != null && targetSec > 0) {
          if ((candDurSec - targetSec).abs() > 3.0) continue;
        }
        if (candTitle.isNotEmpty &&
            !LyricsNormalizer.isStrictLyricsMatch(
              targetTitle: track.title,
              targetArtist: track.artist,
              targetDurationMs: track.durationMs,
              candidateTitle: candTitle,
              candidateArtist: candArtist,
              candidateDurationSec: candDurSec?.round(),
            )) {
          continue;
        }
        final ttml = hit['ttml']?.toString().trim();
        final lrc = hit['lrc']?.toString().trim();
        final hitIsrc = (hit['isrc'] as String?)?.trim().toUpperCase();
        String? fetchedTtml = ttml;
        if ((fetchedTtml == null || fetchedTtml.isEmpty) &&
            hitIsrc != null &&
            hitIsrc.isNotEmpty) {
          try {
            final tResp = await _dio
                .get<String>(
                  '$_lrcRedBaseUrl/s/$hitIsrc.ttml',
                  cancelToken: cancelToken,
                  options: Options(
                    responseType: ResponseType.plain,
                    sendTimeout: _tierTimeout,
                    receiveTimeout: _tierTimeout,
                  ),
                )
                .timeout(_tierTimeout);
            if (tResp.statusCode == 200) fetchedTtml = tResp.data?.trim();
          } catch (_) {}
        }
        if (fetchedTtml != null &&
            fetchedTtml.isNotEmpty &&
            (fetchedTtml.contains('<p ') || fetchedTtml.contains('<tt'))) {
          return _LyricsCandidate(
            syncedLrc: fetchedTtml,
            source: 'lrc_red',
            sourceUrl: _lrcRedBaseUrl,
          );
        }
        if (lrc != null && lrc.isNotEmpty) {
          return _LyricsCandidate(
            syncedLrc: lrc,
            source: 'lrc_red',
            sourceUrl: _lrcRedBaseUrl,
          );
        }
      }
    } catch (_) {}
    return null;
  }

  // ── Tier 1B: LyricsPlus (6-Mirror Race w/ Sticky lastGood) ────────────────

  Future<_LyricsCandidate?> _fetchLyricsPlus(
    Track track, {
    String? isrc,
    CancelToken? cancelToken,
  }) async {
    final cleanTitle = LyricsNormalizer.normalizeLookupTitle(track.title);
    final cleanArtist = LyricsNormalizer.extractPrimaryArtist(track.artist);
    if (cleanTitle.isEmpty) return null;

    final durationSec = track.durationMs > 0
        ? (track.durationMs / 1000).round()
        : null;
    final params = <String, dynamic>{
      'title': cleanTitle,
      if (cleanArtist.isNotEmpty) 'artist': cleanArtist,
      if (durationSec != null && durationSec > 0) 'duration': durationSec,
      if (track.album != null && track.album!.trim().isNotEmpty)
        'album': track.album!.trim(),
      if (isrc != null && isrc.isNotEmpty) 'isrc': isrc,
    };

    final sticky = _lastGoodLyricsPlusMirror;
    final mirrors = sticky == null
        ? _lyricsPlusMirrors
        : <String>[sticky, ..._lyricsPlusMirrors.where((m) => m != sticky)];

    final completer = Completer<_LyricsCandidate?>();
    final raceCancel = CancelToken();
    cancelToken?.whenCancel.then((_) {
      if (!raceCancel.isCancelled) raceCancel.cancel('parent_cancelled');
    });

    var remaining = mirrors.length;
    for (final host in mirrors) {
      unawaited(() async {
        try {
          final resp = await _dio
              .get<dynamic>(
                '$host/v2/lyrics/get',
                queryParameters: params,
                cancelToken: raceCancel,
                options: Options(
                  headers: const {'User-Agent': userAgentHeader},
                  sendTimeout: _tierTimeout,
                  receiveTimeout: _tierTimeout,
                  validateStatus: (s) => s != null && s < 500,
                ),
              )
              .timeout(_tierTimeout);
          if ((resp.statusCode ?? 0) == 200) {
            final parsed = _parseLyricsPlusPayload(host, resp.data);
            if (parsed != null && !completer.isCompleted) {
              _lastGoodLyricsPlusMirror = host;
              if (!raceCancel.isCancelled) raceCancel.cancel('winner_found');
              completer.complete(parsed);
              return;
            }
          }
        } catch (_) {
        } finally {
          remaining--;
          if (remaining <= 0 && !completer.isCompleted) {
            completer.complete(null);
          }
        }
      }());
    }

    return completer.future;
  }

  _LyricsCandidate? _parseLyricsPlusPayload(String host, dynamic raw) {
    final map = _asMap(raw);
    if (map == null) return null;

    final ttml = (map['ttml'] as String?)?.trim();
    if (ttml != null &&
        ttml.isNotEmpty &&
        (ttml.contains('<p ') || ttml.contains('<tt'))) {
      return _LyricsCandidate(
        syncedLrc: ttml,
        source: 'lyricsplus',
        sourceUrl: host,
      );
    }

    final lrc = (map['lrc'] as String?)?.trim();
    if (lrc != null && lrc.isNotEmpty) {
      if (LrcParser.isKuGouInstrumentalNotice(lrc)) return null;
      return _LyricsCandidate(
        syncedLrc: lrc,
        source: 'lyricsplus',
        sourceUrl: host,
      );
    }

    final rawLines = map['lyrics'];
    if (rawLines is List && rawLines.isNotEmpty) {
      final enhancedRows = <String>[];
      final plainRows = <String>[];
      for (final entry in rawLines) {
        if (entry is! Map) continue;
        final text = (entry['text'] ?? '').toString().trim();
        if (text.isEmpty) continue;
        plainRows.add(text);
        final timeMs = (entry['time'] as num?)?.toInt();
        if (timeMs != null && timeMs >= 0) {
          final lineTag = _formatLrcStamp(timeMs);
          final syl = entry['syllabus'];
          if (syl is List && syl.isNotEmpty) {
            final sylBuf = StringBuffer(lineTag);
            for (final s in syl) {
              if (s is! Map) continue;
              final stMs = (s['time'] as num?)?.toInt() ?? timeMs;
              final stText = (s['text'] ?? '').toString();
              if (stText.isNotEmpty) {
                sylBuf.write('${_formatWordStamp(stMs)}$stText ');
              }
            }
            enhancedRows.add(sylBuf.toString().trimRight());
          } else {
            enhancedRows.add('$lineTag$text');
          }
        }
      }
      if (enhancedRows.isNotEmpty) {
        final joined = enhancedRows.join('\n');
        if (!LrcParser.isKuGouInstrumentalNotice(joined)) {
          return _LyricsCandidate(
            syncedLrc: joined,
            plainLyrics: plainRows.join('\n'),
            source: 'lyricsplus',
            sourceUrl: host,
          );
        }
      }
    }
    return null;
  }

  static String _formatLrcStamp(int ms) {
    final safe = ms < 0 ? 0 : ms;
    final totalCentis = (safe / 10).round();
    final m = (totalCentis ~/ 6000).toString().padLeft(2, '0');
    final s = ((totalCentis % 6000) ~/ 100).toString().padLeft(2, '0');
    final c = (totalCentis % 100).toString().padLeft(2, '0');
    return '[$m:$s.$c]';
  }

  static String _formatWordStamp(int ms) {
    final safe = ms < 0 ? 0 : ms;
    final totalCentis = (safe / 10).round();
    final m = (totalCentis ~/ 6000).toString().padLeft(2, '0');
    final s = ((totalCentis % 6000) ~/ 100).toString().padLeft(2, '0');
    final c = (totalCentis % 100).toString().padLeft(2, '0');
    return '<$m:$s.$c>';
  }

  // ── Tier 2A: LRCLIB ───────────────────────────────────────────────────────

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
    final cleanArtist = _normalizeExactArtist(track.artist);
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
    final cleanTitle = _fuzzyCleanTitle(LyricsNormalizer.normalizeLookupTitle(track.title));
    final cleanArtist = LyricsNormalizer.extractPrimaryArtist(track.artist);
    if (cleanTitle.isEmpty) return null;

    try {
      final resp = await _dio
          .get<List<dynamic>>(
            '$_lrclibBaseUrl/search',
            cancelToken: cancelToken,
            queryParameters: {
              'track_name': cleanTitle,
              if (cleanArtist.isNotEmpty) 'artist_name': cleanArtist,
            },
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
      final targetNormTitle = cleanTitle.toLowerCase();
      final targetNormArtist = normalizePrimaryArtist(track.artist);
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

        final delta = (targetSec != null && itemDur != null && itemDur > 0)
            ? (targetSec - itemDur).abs()
            : 0.0;
        // Fuzzy ±10s duration tolerance.
        if (targetSec != null && itemDur != null && itemDur > 0 && delta > 10.0) {
          continue;
        }
        final candNormTitle = _fuzzyCleanTitle(candTitle).toLowerCase();
        final candNormArtist = normalizePrimaryArtist(candArtist);
        final titleOk =
            candNormTitle == targetNormTitle ||
            candNormTitle.contains(targetNormTitle) ||
            targetNormTitle.contains(candNormTitle);
        final artistOk =
            targetNormArtist.isEmpty ||
            candNormArtist.isEmpty ||
            candNormArtist.contains(targetNormArtist) ||
            targetNormArtist.contains(candNormArtist);
        if (!titleOk || !artistOk) {
          continue;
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
          final plain = item['plainLyrics'] as String?;
          if (plain != null &&
              plain.trim().isNotEmpty &&
              delta < bestUnsyncedDelta) {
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

  // ── Tier 1C: Unison (unison.boidu.dev + unison.mrbot.uk) ──────────────────

  Future<_LyricsCandidate?> _fetchTier2Unison(
    Track track, {
    String? cachedEtag,
    CancelToken? cancelToken,
  }) async {
    final cleanTitle = LyricsNormalizer.normalizeLookupTitle(track.title);
    final cleanArtist = LyricsNormalizer.extractPrimaryArtist(track.artist);
    final durationSec = track.durationMs > 0
        ? (track.durationMs / 1000).round()
        : null;

    if (cleanTitle.isNotEmpty) {
      final boiduHit = await _queryUnison(
        endpoint: _unisonBoiduUrl,
        queryParameters: {
          'song': cleanTitle,
          if (cleanArtist.isNotEmpty) 'artist': cleanArtist,
          if (track.album != null && track.album!.trim().isNotEmpty)
            'album': track.album!.trim(),
          if (durationSec != null && durationSec > 0) 'duration': durationSec,
        },
        track: track,
        enforceStrictMetadata: true,
        cachedEtag: cachedEtag,
        cancelToken: cancelToken,
      );
      if (boiduHit != null && boiduHit.isUsable) return boiduHit;
    }

    if (cancelToken?.isCancelled ?? false) return null;
    final ytId = _extractYoutubeVideoId(track);
    if (ytId != null) {
      final byVideo = await _queryUnison(
        endpoint: _unisonBaseUrl,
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
    if (cleanTitle.isEmpty) return null;

    return _queryUnison(
      endpoint: _unisonBaseUrl,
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
    String endpoint = _unisonBaseUrl,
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
            endpoint,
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
      final root = _asMap(resp.data);
      if (root == null) return null;
      final payload = (root['data'] is Map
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
        // Keep raw TTML XML so LrcParser delegates to full syllable TtmlLyricsParser.
        syncedLrc = ttmlRaw ?? genericRaw;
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

      if (syncedLrc != null && LrcParser.isKuGouInstrumentalNotice(syncedLrc)) {
        return null;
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
                : endpoint,
        etag: etag,
      );
      return cand.isUsable ? cand : null;
    } on DioException {
      return null;
    } catch (_) {
      return null;
    }
  }

  Future<String?> _searchJioSaavnLyricsId(
    Track track, {
    CancelToken? cancelToken,
  }) async {
    final cleanTitle = _fuzzyCleanTitle(track.title);
    final cleanArtist = LyricsNormalizer.extractPrimaryArtist(track.artist);
    final q = '$cleanTitle $cleanArtist'.trim();
    if (q.isEmpty) return null;
    final targetKey = canonicalTrackLookupKey(track.title, track.artist);
    try {
      final resp = await _dio
          .get<dynamic>(
            'https://www.jiosaavn.com/api.php',
            cancelToken: cancelToken,
            queryParameters: <String, dynamic>{
              '__call': 'search.getResults',
              'ctx': 'web6dot0',
              'api_version': '4',
              '_format': 'json',
              '_marker': '0',
              'n': '3',
              'q': q,
            },
            options: Options(
              headers: const {'User-Agent': userAgentHeader},
              sendTimeout: const Duration(milliseconds: 2500),
              receiveTimeout: const Duration(milliseconds: 2500),
            ),
          )
          .timeout(const Duration(milliseconds: 2500));
      final map = _asMap(resp.data);
      final results = map?['results'] as List<dynamic>? ?? const [];
      for (final raw in results) {
        if (raw is! Map) continue;
        final id = (raw['id'] ?? '').toString().trim();
        if (id.isEmpty) continue;
        final title = decodeHtmlEntities((raw['title'] ?? raw['song'] ?? '').toString());
        final more = raw['more_info'] as Map?;
        final artist = decodeHtmlEntities(
          (raw['subtitle'] ?? more?['singers'] ?? raw['primary_artists'] ?? '')
              .toString(),
        );
        final hasLyrics =
            more?['has_lyrics']?.toString().toLowerCase() == 'true' ||
            raw['has_lyrics']?.toString().toLowerCase() == 'true';
        final candKey = canonicalTrackLookupKey(title, artist);
        final titleOk =
            candKey.isNotEmpty &&
            targetKey.isNotEmpty &&
            candKey.split('|').first == targetKey.split('|').first;
        if (titleOk && hasLyrics) return id;
        if (titleOk) return id;
      }
      return null;
    } catch (_) {
      return null;
    }
  }

  Future<_LyricsCandidate?> _fetchJioSaavnLyrics(
    String lyricsId, {
    CancelToken? cancelToken,
  }) async {
    try {
      final resp = await _dio
          .get<dynamic>(
            'https://www.jiosaavn.com/api.php',
            cancelToken: cancelToken,
            queryParameters: <String, dynamic>{
              '__call': 'lyrics.getLyrics',
              'ctx': 'web6dot0',
              'api_version': '4',
              '_format': 'json',
              '_marker': '0',
              'lyrics_id': lyricsId,
            },
            options: Options(
              headers: const {'User-Agent': userAgentHeader},
              sendTimeout: _tierTimeout,
              receiveTimeout: _tierTimeout,
            ),
          )
          .timeout(_tierTimeout);
      final map = _asMap(resp.data);
      final rawLyrics = (map?['lyrics'] ?? '').toString().trim();
      if (rawLyrics.isEmpty) return null;
      final cleaned = decodeHtmlEntities(
        rawLyrics.replaceAll(RegExp(r'<br\s*/?>', caseSensitive: false), '\n'),
      ).replaceAll(RegExp(r'<[^>]+>'), '').trim();
      if (cleaned.isEmpty) return null;
      return _LyricsCandidate(
        plainLyrics: cleaned,
        source: 'jiosaavn',
      );
    } catch (_) {
      return null;
    }
  }

  // ── Tier 2B: KuGou (3-Step Search -> Lyrics -> Base64 LRC) ────────────────

  Future<_LyricsCandidate?> _fetchKuGou(
    Track track, {
    CancelToken? cancelToken,
  }) async {
    final cleanTitle = LyricsNormalizer.normalizeLookupTitle(track.title);
    final cleanArtist = LyricsNormalizer.extractPrimaryArtist(track.artist);
    if (cleanTitle.isEmpty) return null;
    final keyword = cleanArtist.isNotEmpty
        ? '$cleanTitle - $cleanArtist'
        : cleanTitle;
    final targetSec = track.durationMs > 0 ? (track.durationMs / 1000).round() : 0;

    try {
      // Step 1: Song hash search
      final songResp = await _dio
          .get<dynamic>(
            'https://mobileservice.kugou.com/api/v3/search/song',
            cancelToken: cancelToken,
            queryParameters: {
              'version': '9108',
              'plat': '0',
              'pagesize': '8',
              'showtype': '0',
              'keyword': keyword,
            },
            options: Options(
              sendTimeout: _tierTimeout,
              receiveTimeout: _tierTimeout,
              validateStatus: (s) => s != null && s < 500,
            ),
          )
          .timeout(_tierTimeout);

      final hashes = <String>[];
      final songMap = _asMap(songResp.data);
      final infoList = (songMap?['data'] as Map?)?['info'];
      if (infoList is List) {
        final matched = <({String hash, int delta})>[];
        for (final item in infoList) {
          if (item is! Map) continue;
          final hash = (item['hash'] ?? '').toString().trim();
          final dur = (item['duration'] as num?)?.toInt() ?? 0;
          if (hash.isEmpty) continue;
          if (targetSec > 0 && dur > 0 && (dur - targetSec).abs() > 8) {
            continue;
          }
          matched.add((
            hash: hash,
            delta: targetSec > 0 && dur > 0 ? (dur - targetSec).abs() : 0,
          ));
        }
        matched.sort((a, b) => a.delta.compareTo(b.delta));
        hashes.addAll(matched.map((e) => e.hash));
      }

      // Step 2: Candidate lookup by hash, or keyword fallback
      ({String id, String accesskey})? chosen;
      for (final hash in hashes.take(3)) {
        chosen = await _searchKuGouLyricCandidate(
          hash: hash,
          cancelToken: cancelToken,
        );
        if (chosen != null) break;
      }
      chosen ??= await _searchKuGouLyricCandidate(
        keyword: keyword,
        durationMs: track.durationMs,
        cancelToken: cancelToken,
      );
      if (chosen == null) return null;

      // Step 3: Download Base64 UTF-8 LRC
      final dlResp = await _dio
          .get<dynamic>(
            'https://lyrics.kugou.com/download',
            cancelToken: cancelToken,
            queryParameters: {
              'fmt': 'lrc',
              'charset': 'utf8',
              'client': 'pc',
              'ver': '1',
              'id': chosen.id,
              'accesskey': chosen.accesskey,
            },
            options: Options(
              sendTimeout: _tierTimeout,
              receiveTimeout: _tierTimeout,
            ),
          )
          .timeout(_tierTimeout);
      final dlMap = _asMap(dlResp.data);
      final b64 = (dlMap?['content'] as String?)?.trim();
      if (b64 == null || b64.isEmpty) return null;

      final decoded = utf8.decode(base64.decode(b64), allowMalformed: true);
      final stripped = _stripKuGouCreditLines(decoded);
      if (stripped.isEmpty || LrcParser.isKuGouInstrumentalNotice(stripped)) {
        return null;
      }
      return _LyricsCandidate(
        syncedLrc: stripped,
        source: 'kugou',
        sourceUrl: 'https://lyrics.kugou.com',
      );
    } catch (_) {
      return null;
    }
  }

  Future<({String id, String accesskey})?> _searchKuGouLyricCandidate({
    String? hash,
    String? keyword,
    int durationMs = 0,
    CancelToken? cancelToken,
  }) async {
    try {
      final resp = await _dio
          .get<dynamic>(
            'https://lyrics.kugou.com/search',
            cancelToken: cancelToken,
            queryParameters: {
              'ver': '1',
              'man': 'yes',
              'client': 'pc',
              'hash': ?hash,
              if (hash == null && keyword != null) 'keyword': keyword,
              if (hash == null && durationMs > 0) 'duration': durationMs,
            },
            options: Options(
              sendTimeout: _tierTimeout,
              receiveTimeout: _tierTimeout,
            ),
          )
          .timeout(_tierTimeout);
      final map = _asMap(resp.data);
      final cands = map?['candidates'];
      if (cands is! List || cands.isEmpty) return null;
      final first = cands.first;
      if (first is! Map) return null;
      final id = (first['id'] ?? '').toString().trim();
      final key = (first['accesskey'] ?? '').toString().trim();
      if (id.isEmpty || key.isEmpty) return null;
      return (id: id, accesskey: key);
    } catch (_) {
      return null;
    }
  }

  static final RegExp _kugouStamped = RegExp(r'^\[\d{2}:\d{2}\.\d{2,3}\].*');
  static final RegExp _kugouCredit = RegExp(r'.+\][^\[]+[:：].+');

  static String _stripKuGouCreditLines(String raw) {
    final stamped = raw
        .split(RegExp(r'\r?\n'))
        .map((l) => l.trim())
        .where(_kugouStamped.hasMatch)
        .toList(growable: false);
    if (stamped.isEmpty) return '';
    final headLimit = stamped.length - 1 < 30 ? stamped.length - 1 : 30;
    var headCut = 0;
    for (var i = headLimit; i >= 0; i--) {
      if (_kugouCredit.hasMatch(stamped[i])) {
        headCut = i + 1;
        break;
      }
    }
    final body = stamped.sublist(headCut);
    if (body.isEmpty) return '';
    final tailLimit = body.length - 1 < 30 ? body.length - 1 : 30;
    var tailCut = 0;
    for (var i = 0; i <= tailLimit; i++) {
      if (_kugouCredit.hasMatch(body[body.length - 1 - i])) {
        tailCut = i + 1;
        break;
      }
    }
    return body.sublist(0, body.length - tailCut).join('\n');
  }

  // ── Tier 2C: SimpMusic Lyrics API ─────────────────────────────────────────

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

      final items = _extractList(root);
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
        final syncedDecoded = syncedRaw != null
            ? decodeHtmlEntities(syncedRaw)
            : null;
        final plainDecoded = plainRaw != null
            ? decodeHtmlEntities(plainRaw)
            : null;
        final hasSynced =
            syncedDecoded != null && syncedDecoded.trim().isNotEmpty;
        final hasPlain = plainDecoded != null && plainDecoded.trim().isNotEmpty;
        if (!hasSynced && !hasPlain) continue;

        final cand = _LyricsCandidate(
          syncedLrc: hasSynced ? syncedDecoded : null,
          plainLyrics: hasPlain ? plainDecoded : null,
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

  // ── Tier 3B: Genius Plain-Text Last Resort ────────────────────────────────

  Future<_LyricsCandidate?> _fetchGenius(
    Track track, {
    CancelToken? cancelToken,
  }) async {
    final cleanTitle = LyricsNormalizer.normalizeLookupTitle(track.title);
    final cleanArtist = LyricsNormalizer.extractPrimaryArtist(track.artist);
    final query = '$cleanArtist $cleanTitle'.trim();
    if (query.isEmpty) return null;

    try {
      final searchResp = await _dio
          .get<dynamic>(
            'https://genius.com/api/search/multi',
            cancelToken: cancelToken,
            queryParameters: {'q': query},
            options: Options(
              headers: const {
                'User-Agent': _geniusUserAgent,
                'Accept': 'application/json',
              },
              sendTimeout: const Duration(seconds: 4),
              receiveTimeout: _geniusTimeout,
            ),
          )
          .timeout(_geniusTimeout);

      final root = _asMap(searchResp.data);
      final sections = (root?['response'] as Map?)?['sections'];
      if (sections is! List) return null;
      Map<String, dynamic>? songSection;
      for (final s in sections) {
        if (s is Map && s['type'] == 'song') {
          songSection = s.cast<String, dynamic>();
          break;
        }
      }
      final hits = songSection?['hits'];
      if (hits is! List || hits.isEmpty) return null;

      String? bestUrl;
      var bestScore = 0;
      final normTargetTitle = cleanTitle.toLowerCase();
      final normTargetArtist = cleanArtist.toLowerCase();
      for (final h in hits) {
        if (h is! Map) continue;
        final result = (h['result'] as Map?)?.cast<String, dynamic>();
        if (result == null) continue;
        final t = (result['title'] ?? '').toString().toLowerCase();
        final a = (result['artist_names'] ?? '').toString().toLowerCase();
        final path = (result['path'] ?? '').toString().toLowerCase();
        var score = 0;
        if (t == normTargetTitle) {
          score += 50;
        } else if (t.contains(normTargetTitle) || normTargetTitle.contains(t)) {
          score += 25;
        }
        if (normTargetArtist.isNotEmpty) {
          if (a == normTargetArtist) {
            score += 40;
          } else if (a.contains(normTargetArtist) ||
              normTargetArtist.contains(a)) {
            score += 20;
          }
        }
        if (path.contains('translation') ||
            path.contains('tracklist') ||
            path.contains('album-art')) {
          score -= 40;
        }
        final url = result['url']?.toString().trim();
        if (score > bestScore && url != null && url.startsWith('http')) {
          bestScore = score;
          bestUrl = url;
        }
      }
      if (bestUrl == null) return null;

      final htmlResp = await _dio
          .get<String>(
            bestUrl,
            cancelToken: cancelToken,
            options: Options(
              responseType: ResponseType.plain,
              headers: const {
                'User-Agent': _geniusUserAgent,
                'Accept': 'text/html,application/xhtml+xml,*/*;q=0.8',
              },
              sendTimeout: const Duration(seconds: 4),
              receiveTimeout: _geniusTimeout,
            ),
          )
          .timeout(_geniusTimeout);
      final html = htmlResp.data;
      if (html == null || html.trim().isEmpty) return null;

      final extracted = _extractGeniusLyricsFromHtml(html);
      if (extracted == null || extracted.isEmpty) return null;

      return _LyricsCandidate(
        plainLyrics: extracted,
        source: 'genius',
        sourceUrl: bestUrl,
      );
    } catch (_) {
      return null;
    }
  }

  static String? _extractGeniusLyricsFromHtml(String html) {
    final containerRegex = RegExp(
      r'<div[^>]*data-lyrics-container="true"[^>]*>(.*?)</div>(?=\s*(?:<div[^>]*data-lyrics-container|<div[^>]*class="RightSidebar|<script|$))',
      caseSensitive: false,
      dotAll: true,
    );
    var matches = containerRegex.allMatches(html).toList();
    if (matches.isEmpty) {
      matches = RegExp(
        r'<div[^>]*class="[^"]*\blyrics\b[^"]*"[^>]*>(.*?)</div>',
        caseSensitive: false,
        dotAll: true,
      ).allMatches(html).toList();
    }
    if (matches.isEmpty) return null;

    final buf = StringBuffer();
    for (final m in matches) {
      var chunk = m.group(1) ?? '';
      chunk = chunk
          .replaceAll(
            RegExp(
              r'<(script|style|button|svg)[^>]*>.*?</\1>',
              caseSensitive: false,
              dotAll: true,
            ),
            '',
          )
          .replaceAll(
            RegExp(
              r'<div[^>]*data-exclude-from-selection="true"[^>]*>.*?</div>',
              caseSensitive: false,
              dotAll: true,
            ),
            '',
          )
          .replaceAll(RegExp(r'<br\s*/?>', caseSensitive: false), '\n')
          .replaceAll(RegExp(r'</?p[^>]*>', caseSensitive: false), '\n')
          .replaceAll(RegExp(r'<[^>]+>', dotAll: true), '');
      chunk = decodeHtmlEntities(chunk)
          .replaceAll('\u00A0', ' ')
          .replaceAll('\u200B', '')
          .replaceAll('\uFEFF', '')
          .replaceAll(RegExp(r'\d*You might also like', caseSensitive: false), '')
          .replaceAll(RegExp(r'\d*Embed\s*$', caseSensitive: false), '')
          .trim();
      if (chunk.isNotEmpty) {
        buf.writeln(chunk);
        buf.writeln();
      }
    }
    final cleaned = buf
        .toString()
        .replaceAll(RegExp(r'\n{3,}'), '\n\n')
        .trim();
    return cleaned.isEmpty ? null : cleaned;
  }

  Map<String, dynamic>? _asMap(dynamic raw) {
    if (raw is Map<String, dynamic>) return raw;
    if (raw is Map) return raw.cast<String, dynamic>();
    if (raw is String && raw.trim().isNotEmpty) {
      try {
        final decoded = jsonDecode(raw);
        if (decoded is Map<String, dynamic>) return decoded;
        if (decoded is Map) return decoded.cast<String, dynamic>();
      } catch (_) {}
    }
    return null;
  }

  List<Map<String, dynamic>> _extractList(dynamic root) {
    final items = <Map<String, dynamic>>[];
    if (root is List) {
      for (final entry in root) {
        if (entry is Map) items.add(entry.cast<String, dynamic>());
      }
    } else if (root is Map) {
      final map = root.cast<String, dynamic>();
      final data = map['data'] ?? map['results'] ?? map['hits'];
      if (data is List) {
        for (final entry in data) {
          if (entry is Map) items.add(entry.cast<String, dynamic>());
        }
      } else if (data is Map) {
        items.add(data.cast<String, dynamic>());
      } else {
        items.add(map);
      }
    } else if (root is String && root.trim().isNotEmpty) {
      try {
        return _extractList(jsonDecode(root));
      } catch (_) {}
    }
    return items;
  }
}
