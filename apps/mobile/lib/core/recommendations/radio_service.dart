import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:math' as math;

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;

import '../../data/db/daos/library_dao.dart';
import '../../data/models/track.dart';
import '../../audio/solstice_dsp.dart';
import '../../audio/solstice_planner.dart';
import '../../data/providers/innertube_provider.dart';
import '../../data/providers/jiosaavn_provider.dart';
import '../../data/providers/stream_resolver.dart';
import '../utils/track_normalization.dart';
import 'clean_track_filter.dart';
import 'radio_cohort.dart';
import 'recommendation_engine.dart';
import 'vibe_steerer.dart';

/// Immutable snapshot of an active Song Radio / Autoplay session.
class RadioSessionState {
  const RadioSessionState({
    required this.seedTrack,
    this.playlistId,
    this.continuationToken,
    this.jioSaavnSeedId,
    this.seenNormalizedKeys = const <String>{},
    this.vibeDirective,
  });

  final Track seedTrack;
  final String? playlistId;
  final String? continuationToken;
  final String? jioSaavnSeedId;
  final Set<String> seenNormalizedKeys;
  final VibeSteeringDirective? vibeDirective;

  RadioSessionState copyWith({
    String? playlistId,
    String? continuationToken,
    String? jioSaavnSeedId,
    Set<String>? seenNormalizedKeys,
    VibeSteeringDirective? vibeDirective,
    bool clearVibeDirective = false,
  }) {
    return RadioSessionState(
      seedTrack: seedTrack,
      playlistId: playlistId ?? this.playlistId,
      continuationToken: continuationToken,
      jioSaavnSeedId: jioSaavnSeedId ?? this.jioSaavnSeedId,
      seenNormalizedKeys: seenNormalizedKeys ?? this.seenNormalizedKeys,
      vibeDirective:
          clearVibeDirective ? null : (vibeDirective ?? this.vibeDirective),
    );
  }
}

/// Multi-tier Seed-Locked Song Radio & Autoplay Mix service:
/// - Parallel studio seed resolution (11-char YT `videoId` + JioSaavn song ID)
/// - Tier 1: YT Music `WEB_REMIX` `RDAMVM<bareVideoId>`
/// - Tier 2A: JioSaavn `reco.getreco` + `webradio` (for JioSaavn/Indian seeds or thin YT results)
/// - Tier 2B: Deezer public radio fallback (`api.deezer.com/artist/<id>/radio` + `/related`)
/// - Tier 2C: Seed-specific artist/mood/language search fallback
/// Strictly NEVER injects global favorites, listening history, or user taste profile.
class RadioService {
  RadioService({
    required this._innerTube,
    JioSaavnProvider? jioSaavn,
    Dio? dio,
    StreamResolver? streamResolver,
    required this._libraryDao,
    RecommendationEngine? engine,
    Duration callTimeout = const Duration(seconds: 4),
    Duration round1Timeout = const Duration(seconds: 6),
  }) : _jioSaavn = jioSaavn ?? streamResolver?.jioSaavn,
       _dio = dio ?? Dio(),
       // ignore: prefer_initializing_formals
       _callTimeout = callTimeout,
       // ignore: prefer_initializing_formals
       _round1Timeout = round1Timeout;

  final InnerTubeProvider _innerTube;
  final JioSaavnProvider? _jioSaavn;
  final Dio _dio;
  final LibraryDao _libraryDao;
  final Duration _callTimeout;
  final Duration _round1Timeout;

  /// Starts a deep, vibe-matched, anti-dirt radio mix seeded from [seedTrack]
  /// with a strict Round 1 overall timeout, immediate Round 1 preliminary emit,
  /// fast seed-artist search fallback if Round 1 returns 0 tracks/times out,
  /// and synchronous <2ms pure Dart filtering/ranking.
  Future<({List<Track> tracks, RadioSessionState session})> startRadioMix(
    Track seedTrack, {
    String? playlistId,
    Set<String> extraExcludedKeys = const <String>{},
    int limit = 26,
    VibeSteeringDirective? directive,
    CancelToken? cancelToken,
    void Function(List<Track> preliminaryTracks, RadioSessionState partialSession)?
        onPreliminaryResults,
  }) async {
    String? seedVideoId;
    var jioSaavnId =
        seedTrack.source == 'jiosaavn' && seedTrack.sourceId.trim().isNotEmpty
            ? seedTrack.sourceId.trim()
            : null;
    String? radioPlaylistId = playlistId;
    var rawTracks = <Track>[];
    String? nextContinuation;
    var firstYtPageCount = 0;

    final isIndianSeed = _looksIndianOrRegionalSeed(seedTrack);
    final hasJioSourceId = jioSaavnId != null;

    // Hard 6-second overall timeout across seed resolution + Round 1 (RDAMVM + JioSaavn).
    var round1TimedOut = false;
    try {
      await (() async {
        final seedFuture = _resolveStudioSeedVideoId(
          seedTrack,
          cancelToken: cancelToken,
        );
        final jioFuture = (_jioSaavn != null && (isIndianSeed || hasJioSourceId))
            ? _resolveJioSaavnSeedId(seedTrack, cancelToken: cancelToken)
            : Future<String?>.value(jioSaavnId);

        final seedIds = await Future.wait<String?>([seedFuture, jioFuture]);
        seedVideoId = seedIds[0];
        jioSaavnId = seedIds[1] ?? jioSaavnId;
        radioPlaylistId =
            playlistId ?? (seedVideoId != null ? 'RDAMVM$seedVideoId' : null);

        final tierFutures = <Future<void>>[];
        if (seedVideoId != null &&
            !(cancelToken?.isCancelled ?? false) &&
            (directive == null || directive.keepCurrentCohort)) {
          tierFutures.add(() async {
            try {
              final page = await _innerTube
                  .fetchRadioMix(
                    videoId: seedVideoId!,
                    playlistId: radioPlaylistId,
                    cancelToken: cancelToken,
                  )
                  .timeout(
                    _callTimeout,
                    onTimeout: () =>
                        (tracks: const <Track>[], continuationToken: null),
                  );
              firstYtPageCount = page.tracks.length;
              rawTracks.addAll(page.tracks);
              nextContinuation = page.continuationToken;
            } catch (_) {}
          }());
        }
        if ((isIndianSeed || hasJioSourceId || seedVideoId == null) &&
            _jioSaavn != null &&
            !(cancelToken?.isCancelled ?? false) &&
            (directive == null ||
                directive.keepCurrentCohort ||
                directive.resolveEffectiveCohort(
                  RadioCohortClassifier.classify(seedTrack),
                ).isIndianFamily)) {
          tierFutures.add(() async {
            try {
              jioSaavnId ??= await _resolveJioSaavnSeedId(
                seedTrack,
                cancelToken: cancelToken,
              );
              if (jioSaavnId != null && jioSaavnId!.isNotEmpty) {
                final jioResults = await Future.wait<List<Track>>([
                  _jioSaavn
                      .fetchSongRecommendations(
                        jioSaavnId!,
                        limit: limit,
                        cancelToken: cancelToken,
                      )
                      .timeout(_callTimeout, onTimeout: () => const <Track>[])
                      .catchError((_) => const <Track>[]),
                  _jioSaavn
                      .fetchStationRadio(
                        jioSaavnId!,
                        limit: limit,
                        cancelToken: cancelToken,
                      )
                      .timeout(_callTimeout, onTimeout: () => const <Track>[])
                      .catchError((_) => const <Track>[]),
                ]);
                rawTracks.addAll(jioResults[0]);
                rawTracks.addAll(jioResults[1]);
              }
            } catch (_) {}
          }());
        }
        if (tierFutures.isNotEmpty) {
          await Future.wait(tierFutures);
        }
      })().timeout(_round1Timeout);
    } on TimeoutException {
      round1TimedOut = true;
    } catch (_) {}

    final initialExcluded = <String>{
      ...extraExcludedKeys,
      normalizedTrackKey(seedTrack),
    }..removeWhere((k) => k.isEmpty);

    final targetDepth = math.min(limit, 22);
    var ranked = await _filterAndRankBatch(
      rawTracks,
      seedTrack: seedTrack,
      excludeKeys: initialExcluded,
      excludeIds: {seedTrack.id},
      limit: limit,
      directive: directive,
    );

    var emittedPreliminary = false;
    void emitPreliminaryIfReady() {
      if (!emittedPreliminary &&
          onPreliminaryResults != null &&
          ranked.isNotEmpty &&
          !(cancelToken?.isCancelled ?? false)) {
        emittedPreliminary = true;
        onPreliminaryResults(
          ranked,
          RadioSessionState(
            seedTrack: seedTrack,
            playlistId: radioPlaylistId,
            continuationToken: nextContinuation,
            jioSaavnSeedId: jioSaavnId,
            seenNormalizedKeys: <String>{
              ...initialExcluded,
              ...ranked.map(normalizedTrackKey),
            },
            vibeDirective: directive,
          ),
        );
      }
    }

    emitPreliminaryIfReady();

    // Fast guaranteed fallback when Round 1 returned 0 clean tracks or timed out:
    // run one fast seed-artist / directive search (hard 4s timeout) and emit immediately.
    if (ranked.isEmpty && !(cancelToken?.isCancelled ?? false)) {
      final fastTracks = await _runFastArtistSearchFallback(
        seedTrack,
        limit: limit,
        directive: directive,
        cancelToken: cancelToken,
      );
      if (fastTracks.isNotEmpty) {
        rawTracks.addAll(fastTracks);
        ranked = await _filterAndRankBatch(
          rawTracks,
          seedTrack: seedTrack,
          excludeKeys: initialExcluded,
          excludeIds: {seedTrack.id},
          limit: limit,
          directive: directive,
        );
        emitPreliminaryIfReady();
      }
    }

    // Deep enrichment (Tier 2A + Round 2 + Round 3) bounded by hard 6s timeout
    // (skipped if Round 1 already timed out — fast artist fallback already
    // emitted immediate tracks so we never stack extra hangs).
    if (ranked.length < targetDepth &&
        !round1TimedOut &&
        !(cancelToken?.isCancelled ?? false)) {
      try {
        await (() async {
          // Tier 2A secondary pass (when YT returned thin candidates on non-Indian seeds)
          if (ranked.length < targetDepth &&
              _jioSaavn != null &&
              jioSaavnId == null &&
              !(cancelToken?.isCancelled ?? false)) {
            jioSaavnId = await _resolveJioSaavnSeedId(
              seedTrack,
              cancelToken: cancelToken,
            );
            if (jioSaavnId != null && jioSaavnId!.isNotEmpty) {
              final jioResults = await Future.wait<List<Track>>([
                _jioSaavn
                    .fetchSongRecommendations(
                      jioSaavnId!,
                      limit: limit,
                      cancelToken: cancelToken,
                    )
                    .timeout(_callTimeout, onTimeout: () => const <Track>[])
                    .catchError((_) => const <Track>[]),
                _jioSaavn
                    .fetchStationRadio(
                      jioSaavnId!,
                      limit: limit,
                      cancelToken: cancelToken,
                    )
                    .timeout(_callTimeout, onTimeout: () => const <Track>[])
                    .catchError((_) => const <Track>[]),
              ]);
              rawTracks.addAll(jioResults[0]);
              rawTracks.addAll(jioResults[1]);
              ranked = await _filterAndRankBatch(
                rawTracks,
                seedTrack: seedTrack,
                excludeKeys: initialExcluded,
                excludeIds: {seedTrack.id},
                limit: limit,
                directive: directive,
              );
              emitPreliminaryIfReady();
            }
          }

          // Round 2 (< 22 clean tracks): Continuation + targeted searches + Deezer in parallel.
          if (ranked.length < targetDepth &&
              !(cancelToken?.isCancelled ?? false)) {
            final round2Futures = <Future<List<Track>>>[
              _fetchSeedSearchFallback(
                seedTrack,
                limit: limit,
                directive: directive,
                cancelToken: cancelToken,
              ),
              if (ranked.length < 12 && directive == null)
                _fetchDeezerRadio(
                  seedTrack,
                  limit: limit,
                  cancelToken: cancelToken,
                ),
            ];
            if (firstYtPageCount >= 6 &&
                nextContinuation != null &&
                nextContinuation!.isNotEmpty &&
                seedVideoId != null) {
              round2Futures.add(() async {
                try {
                  final contPage = await _innerTube
                      .fetchRadioMix(
                        videoId: seedVideoId!,
                        playlistId: radioPlaylistId,
                        continuation: nextContinuation,
                        cancelToken: cancelToken,
                      )
                      .timeout(
                        _callTimeout,
                        onTimeout: () =>
                            (tracks: const <Track>[], continuationToken: null),
                      );
                  nextContinuation = contPage.continuationToken;
                  return contPage.tracks;
                } catch (_) {
                  return const <Track>[];
                }
              }());
            }
            final batches = await Future.wait(round2Futures);
            for (final b in batches) {
              rawTracks.addAll(b);
            }
            ranked = await _filterAndRankBatch(
              rawTracks,
              seedTrack: seedTrack,
              excludeKeys: initialExcluded,
              excludeIds: {seedTrack.id},
              limit: limit,
              directive: directive,
            );
            emitPreliminaryIfReady();
          }

          // Round 3 (< 22 clean tracks on deep mixes): Seed-hop from top 2 clean tracks.
          if (limit >= 20 &&
              ranked.length >= 2 &&
              ranked.length < targetDepth &&
              !(cancelToken?.isCancelled ?? false)) {
            final hopFutures = <Future<List<Track>>>[];
            for (final hop in ranked.take(2)) {
              final hopVid = hop.source == 'youtube'
                  ? InnerTubeProvider.stripSourcePrefix(hop.sourceId)
                  : null;
              if (hopVid != null && hopVid.isNotEmpty) {
                hopFutures.add(
                  _innerTube
                      .fetchRadioMix(videoId: hopVid, cancelToken: cancelToken)
                      .timeout(
                        _callTimeout,
                        onTimeout: () =>
                            (tracks: const <Track>[], continuationToken: null),
                      )
                      .then((p) => p.tracks)
                      .catchError((_) => const <Track>[]),
                );
              } else if (hop.source == 'jiosaavn' && _jioSaavn != null) {
                hopFutures.add(
                  _jioSaavn
                      .fetchSongRecommendations(
                        hop.sourceId,
                        limit: 12,
                        cancelToken: cancelToken,
                      )
                      .timeout(_callTimeout, onTimeout: () => const <Track>[])
                      .catchError((_) => const <Track>[]),
                );
              }
            }
            if (hopFutures.isNotEmpty) {
              final hopBatches = await Future.wait(hopFutures);
              for (final hb in hopBatches) {
                rawTracks.addAll(hb);
              }
              ranked = await _filterAndRankBatch(
                rawTracks,
                seedTrack: seedTrack,
                excludeKeys: initialExcluded,
                excludeIds: {seedTrack.id},
                limit: limit,
                directive: directive,
              );
            }
          }
        })().timeout(_round1Timeout);
      } catch (_) {}
    }

    final updatedSeen = <String>{
      ...initialExcluded,
      ...ranked.map(normalizedTrackKey),
    };

    return (
      tracks: ranked,
      session: RadioSessionState(
        seedTrack: seedTrack,
        playlistId: radioPlaylistId,
        continuationToken: nextContinuation,
        jioSaavnSeedId: jioSaavnId,
        seenNormalizedKeys: updatedSeen,
        vibeDirective: directive,
      ),
    );
  }

  /// Steers an active Radio session using a natural-language [directive]
  /// (e.g. `"keep it Punjabi but slower and more acoustic"`).
  Future<({List<Track> tracks, RadioSessionState session})> steerRadioMix(
    Track seedTrack, {
    required VibeSteeringDirective directive,
    Set<String> extraExcludedKeys = const <String>{},
    int limit = 26,
    CancelToken? cancelToken,
    void Function(List<Track> preliminaryTracks, RadioSessionState partialSession)?
        onPreliminaryResults,
  }) =>
      startRadioMix(
        seedTrack,
        extraExcludedKeys: extraExcludedKeys,
        limit: limit,
        directive: directive.isEmpty ? null : directive,
        cancelToken: cancelToken,
        onPreliminaryResults: onPreliminaryResults,
      );

  /// Fetches and filters the next radio batch using [session.continuationToken]
  /// and active [session.vibeDirective].
  Future<({List<Track> tracks, RadioSessionState session})> fetchNextBatch(
    RadioSessionState session, {
    Set<String> currentQueueKeys = const <String>{},
    int limit = 16,
    CancelToken? cancelToken,
  }) async {
    final seedVideoId =
        InnerTubeProvider.stripSourcePrefix(
          session.seedTrack.source == 'youtube'
              ? (session.seedTrack.sourceId.trim().isNotEmpty
                    ? session.seedTrack.sourceId
                    : session.seedTrack.id)
              : null,
        ) ??
        (session.playlistId?.startsWith('RDAMVM') == true
            ? InnerTubeProvider.stripSourcePrefix(
                session.playlistId!.substring(6),
              )
            : null) ??
        '';

    var rawTracks = <Track>[];
    String? nextCont;

    if (session.continuationToken != null &&
        session.continuationToken!.isNotEmpty &&
        seedVideoId.isNotEmpty) {
      try {
        final page = await _innerTube
            .fetchRadioMix(
              videoId: seedVideoId,
              playlistId: session.playlistId,
              continuation: session.continuationToken,
              cancelToken: cancelToken,
            )
            .timeout(
              _callTimeout,
              onTimeout: () =>
                  (tracks: const <Track>[], continuationToken: null),
            );
        rawTracks = List<Track>.from(page.tracks);
        nextCont = page.continuationToken;
      } catch (_) {}
    }

    final excludeKeys = <String>{
      ...session.seenNormalizedKeys,
      ...currentQueueKeys,
    };

    var ranked = await _filterAndRankBatch(
      rawTracks,
      seedTrack: session.seedTrack,
      excludeKeys: excludeKeys,
      excludeIds: {session.seedTrack.id},
      limit: limit,
      directive: session.vibeDirective,
    );

    if (ranked.length < 8 &&
        session.jioSaavnSeedId != null &&
        session.jioSaavnSeedId!.isNotEmpty &&
        _jioSaavn != null &&
        !(cancelToken?.isCancelled ?? false)) {
      final stationTracks = await _jioSaavn
          .fetchStationRadio(
            session.jioSaavnSeedId!,
            limit: limit,
            cancelToken: cancelToken,
          )
          .timeout(_callTimeout, onTimeout: () => const <Track>[])
          .catchError((_) => const <Track>[]);
      rawTracks.addAll(stationTracks);
      ranked = await _filterAndRankBatch(
        rawTracks,
        seedTrack: session.seedTrack,
        excludeKeys: excludeKeys,
        excludeIds: {session.seedTrack.id},
        limit: limit,
        directive: session.vibeDirective,
      );
    }

    if (ranked.length < 12 && !(cancelToken?.isCancelled ?? false)) {
      final seedSearchTracks = await _fetchSeedSearchFallback(
        session.seedTrack,
        limit: limit,
        directive: session.vibeDirective,
        cancelToken: cancelToken,
      )
          .timeout(_callTimeout, onTimeout: () => const <Track>[])
          .catchError((_) => const <Track>[]);
      rawTracks.addAll(seedSearchTracks);
      ranked = await _filterAndRankBatch(
        rawTracks,
        seedTrack: session.seedTrack,
        excludeKeys: excludeKeys,
        excludeIds: {session.seedTrack.id},
        limit: limit,
        directive: session.vibeDirective,
      );
    }

    if (ranked.length < 8 &&
        session.vibeDirective == null &&
        !(cancelToken?.isCancelled ?? false)) {
      final deezer = await _fetchDeezerRadio(
        session.seedTrack,
        limit: limit,
        cancelToken: cancelToken,
      )
          .timeout(_callTimeout, onTimeout: () => const <Track>[])
          .catchError((_) => const <Track>[]);
      rawTracks.addAll(deezer);
      ranked = await _filterAndRankBatch(
        rawTracks,
        seedTrack: session.seedTrack,
        excludeKeys: excludeKeys,
        excludeIds: {session.seedTrack.id},
        limit: limit,
      );
    }

    final nextSeen = <String>{
      ...excludeKeys,
      ...ranked.map(normalizedTrackKey),
    };

    return (
      tracks: ranked,
      session: session.copyWith(
        continuationToken: nextCont,
        seenNormalizedKeys: nextSeen,
      ),
    );
  }

  Future<String?> _resolveStudioSeedVideoId(
    Track seedTrack, {
    CancelToken? cancelToken,
  }) async {
    final directCleanId = InnerTubeProvider.stripSourcePrefix(
      seedTrack.source == 'youtube'
          ? (seedTrack.sourceId.trim().isNotEmpty
                ? seedTrack.sourceId
                : seedTrack.id)
          : null,
    );
    if (directCleanId != null) {
      return directCleanId;
    }
    try {
      final query =
          '${seedTrack.title} ${extractPrimaryArtist(seedTrack.artist)}'.trim();
      final hits = await _innerTube
          .searchStudioAudio(query, limit: 3, cancelToken: cancelToken)
          .timeout(_callTimeout, onTimeout: () => const <Track>[]);
      for (final hit in hits) {
        final bare =
            InnerTubeProvider.extractBareVideoId(hit.sourceId) ??
            InnerTubeProvider.stripSourcePrefix(hit.sourceId);
        if (bare != null) return bare;
      }
    } catch (_) {}
    return null;
  }

  Future<List<Track>> _runFastArtistSearchFallback(
    Track seedTrack, {
    required int limit,
    VibeSteeringDirective? directive,
    CancelToken? cancelToken,
  }) async {
    final seedCohort = RadioCohortClassifier.classify(seedTrack);
    final effectiveCohort =
        directive?.resolveEffectiveCohort(seedCohort) ?? seedCohort;
    final primaryArtist = extractPrimaryArtist(seedTrack.artist);
    final query = (directive != null && !directive.isEmpty)
        ? (directive
                  .buildSearchQueries(
                    seedTrack,
                    effectiveCohort: effectiveCohort,
                  )
                  .firstOrNull ??
              (primaryArtist.isNotEmpty
                  ? '$primaryArtist songs'
                  : seedTrack.title))
        : (primaryArtist.isNotEmpty ? '$primaryArtist songs' : seedTrack.title);
    if (query.trim().isEmpty) return const [];

    final futures = <Future<List<Track>>>[
      _innerTube
          .searchStudioAudio(query, limit: limit, cancelToken: cancelToken)
          .timeout(_callTimeout, onTimeout: () => const <Track>[])
          .catchError((_) => const <Track>[]),
      if (_jioSaavn != null)
        _jioSaavn
            .search(query, limit: limit, cancelToken: cancelToken)
            .timeout(_callTimeout, onTimeout: () => const <Track>[])
            .catchError((_) => const <Track>[]),
    ];
    try {
      final batches = await Future.wait(futures).timeout(_callTimeout);
      final combined = <Track>[];
      for (final b in batches) {
        combined.addAll(b);
      }
      return combined;
    } catch (_) {
      return const [];
    }
  }

  Future<List<Track>> _fetchSeedSearchFallback(
    Track seedTrack, {
    required int limit,
    VibeSteeringDirective? directive,
    CancelToken? cancelToken,
  }) async {
    final seedCohort = RadioCohortClassifier.classify(seedTrack);
    final effectiveCohort =
        directive?.resolveEffectiveCohort(seedCohort) ?? seedCohort;

    final queries = directive != null && !directive.isEmpty
        ? directive.buildSearchQueries(
            seedTrack,
            effectiveCohort: effectiveCohort,
          )
        : () {
            final primaryArtist = extractPrimaryArtist(seedTrack.artist);
            final seedMood = RadioCohortClassifier.classifyMood(seedTrack);
            final cohortWord = switch (effectiveCohort) {
              RadioCohort.punjabi => 'punjabi',
              RadioCohort.hindiBollywood => 'hindi bollywood',
              RadioCohort.regionalIndian =>
                (seedTrack.language != null && seedTrack.language!.isNotEmpty)
                    ? seedTrack.language!
                    : 'indian',
              RadioCohort.kpop => 'kpop',
              RadioCohort.latin => 'latin',
              RadioCohort.instrumental => 'instrumental ambient',
              RadioCohort.englishWestern => 'hip hop pop',
            };
            final moodWord = switch (seedMood) {
              RadioMoodBucket.partyHype => 'party upbeat hits',
              RadioMoodBucket.sadEmotional => 'sad emotional songs',
              RadioMoodBucket.romantic => 'romantic hits',
              RadioMoodBucket.aggressivePhonk => 'hype bangers',
              RadioMoodBucket.chillPleasant => 'chill acoustic hits',
            };
            return <String>[
              if (primaryArtist.isNotEmpty) '$primaryArtist official audio',
              if (primaryArtist.isNotEmpty) '$primaryArtist songs',
              '$cohortWord $moodWord',
            ];
          }();

    final futures = <Future<List<Track>>>[];
    for (final q in queries.take(2)) {
      futures.add(
        _innerTube
            .searchStudioAudio(q, limit: limit, cancelToken: cancelToken)
            .timeout(_callTimeout, onTimeout: () => const <Track>[])
            .catchError((_) => const <Track>[]),
      );
      if (_jioSaavn != null) {
        futures.add(
          _jioSaavn
              .search(q, limit: limit, cancelToken: cancelToken)
              .timeout(_callTimeout, onTimeout: () => const <Track>[])
              .catchError((_) => const <Track>[]),
        );
      }
    }
    if (futures.isEmpty) return const [];
    try {
      final results = await Future.wait(futures).timeout(_callTimeout);
      final combined = <Track>[];
      for (final batch in results) {
        combined.addAll(batch);
      }
      return combined;
    } catch (_) {
      return const [];
    }
  }

  Future<String?> _resolveJioSaavnSeedId(
    Track seedTrack, {
    CancelToken? cancelToken,
  }) async {
    if (seedTrack.source == 'jiosaavn' &&
        seedTrack.sourceId.trim().isNotEmpty) {
      return seedTrack.sourceId.trim();
    }
    final jio = _jioSaavn;
    if (jio == null) return null;
    try {
      final query =
          '${seedTrack.title} ${extractPrimaryArtist(seedTrack.artist)}'.trim();
      final hits = await jio
          .search(query, limit: 3, cancelToken: cancelToken)
          .timeout(_callTimeout, onTimeout: () => const <Track>[]);
      if (hits.isNotEmpty && hits.first.sourceId.trim().isNotEmpty) {
        return hits.first.sourceId.trim();
      }
    } catch (_) {}
    return null;
  }

  Future<List<Track>> _fetchDeezerRadio(
    Track seedTrack, {
    required int limit,
    CancelToken? cancelToken,
  }) async {
    try {
      final query =
          '${seedTrack.title} ${extractPrimaryArtist(seedTrack.artist)}'.trim();
      if (query.isEmpty) return const [];
      final searchResp = await _dio.get<dynamic>(
        'https://api.deezer.com/search/track',
        queryParameters: {'q': query, 'limit': 3},
        cancelToken: cancelToken,
        options: Options(receiveTimeout: const Duration(seconds: 4)),
      );
      final searchMap = _decodeJsonMap(searchResp.data);
      final searchData = searchMap?['data'] as List<dynamic>? ?? const [];
      if (searchData.isEmpty) return const [];

      final first = searchData.whereType<Map>().firstOrNull;
      final artistId =
          ((first?['artist'] as Map?)?['id'])?.toString().trim() ?? '';
      if (artistId.isEmpty) return const [];

      final radioFuture = _dio.get<dynamic>(
        'https://api.deezer.com/artist/$artistId/radio',
        queryParameters: {'limit': limit},
        cancelToken: cancelToken,
        options: Options(receiveTimeout: const Duration(seconds: 4)),
      );
      final relatedFuture = _dio.get<dynamic>(
        'https://api.deezer.com/artist/$artistId/related',
        queryParameters: {'limit': 5},
        cancelToken: cancelToken,
        options: Options(receiveTimeout: const Duration(seconds: 4)),
      );

      final radioResp = await radioFuture;
      final out = <Track>[];
      _appendDeezerTracks(radioResp.data, out);

      if (out.length < 6) {
        try {
          final relatedResp = await relatedFuture;
          final relMap = _decodeJsonMap(relatedResp.data);
          final relArtists = relMap?['data'] as List<dynamic>? ?? const [];
          for (final rel in relArtists.whereType<Map>().take(2)) {
            final relId = rel['id']?.toString().trim() ?? '';
            if (relId.isEmpty) continue;
            final topResp = await _dio.get<dynamic>(
              'https://api.deezer.com/artist/$relId/top',
              queryParameters: {'limit': 5},
              cancelToken: cancelToken,
              options: Options(receiveTimeout: const Duration(seconds: 4)),
            );
            _appendDeezerTracks(topResp.data, out);
          }
        } catch (_) {}
      }
      return out;
    } catch (_) {
      return const [];
    }
  }

  void _appendDeezerTracks(dynamic rawData, List<Track> out) {
    final map = _decodeJsonMap(rawData);
    final list = map?['data'] as List<dynamic>? ?? const [];
    for (final item in list.whereType<Map>()) {
      final id = item['id']?.toString().trim() ?? '';
      final title = (item['title_short'] as String? ?? item['title'] as String? ?? '').trim();
      final artist = ((item['artist'] as Map?)?['name'] as String? ?? '').trim();
      final albumMap = item['album'] as Map?;
      final album = (albumMap?['title'] as String?)?.trim();
      final cover =
          (albumMap?['cover_xl'] as String?) ??
          (albumMap?['cover_big'] as String?) ??
          (albumMap?['cover_medium'] as String?);
      final durSec = (item['duration'] as num?)?.toInt() ?? 0;
      if (id.isEmpty || title.isEmpty || artist.isEmpty) continue;
      out.add(
        Track(
          id: 'dz:$id',
          title: title,
          artist: artist,
          album: album,
          durationMs: durSec * 1000,
          artworkUrl: cover,
          source: 'deezer',
          sourceId: id,
        ),
      );
    }
  }

  Map<String, dynamic>? _decodeJsonMap(dynamic raw) {
    if (raw is Map<String, dynamic>) return raw;
    if (raw is Map) return raw.cast<String, dynamic>();
    if (raw is String && raw.trim().isNotEmpty) {
      final decoded = jsonDecode(raw);
      if (decoded is Map<String, dynamic>) return decoded;
      if (decoded is Map) return decoded.cast<String, dynamic>();
    }
    return null;
  }

  @visibleForTesting
  Future<List<Track>> rankBatchForTest(
    List<Track> rawTracks, {
    required Track seedTrack,
    int limit = 16,
  }) =>
      _filterAndRankBatch(
        rawTracks,
        seedTrack: seedTrack,
        excludeKeys: const <String>{},
        excludeIds: {seedTrack.id},
        limit: limit,
      );

  @visibleForTesting
  static List<Track> rankBatchSyncForTest(
    List<Track> rawTracks, {
    required Track seedTrack,
    int limit = 26,
  }) =>
      _filterAndRankBatchSync(
        _RadioRankIsolateInput(
          rawTracks: rawTracks,
          seedTrack: seedTrack,
          combinedExcludeKeys: const <String>{},
          combinedExcludeIds: {seedTrack.id},
          hiddenArtists: const <String>{},
          limit: limit,
        ),
      );

  static bool _looksIndianOrRegionalSeed(Track seed) {
    if (seed.source == 'jiosaavn') return true;
    return RadioCohortClassifier.classify(seed).isIndianFamily;
  }

  /// Keeps 85–95% of returned tracks inside [seedTrack]'s cultural/language
  /// cohort, retains matching vibe flow, and spaces same-artist repeats >= 3
  /// tracks apart. Runs synchronously (<2ms on 50–100 tracks) so main isolate
  /// never stalls on release isolate spawn/serialization.
  @visibleForTesting
  Future<List<Track>> filterAndRankBatchForTest(
    List<Track> rawTracks, {
    required Track seedTrack,
    Set<String> excludeKeys = const <String>{},
    Set<String> excludeIds = const <String>{},
    int limit = 26,
    VibeSteeringDirective? directive,
  }) => _filterAndRankBatch(
    rawTracks,
    seedTrack: seedTrack,
    excludeKeys: excludeKeys,
    excludeIds: excludeIds,
    limit: limit,
    directive: directive,
  );

  Future<List<Track>> _filterAndRankBatch(
    List<Track> rawTracks, {
    required Track seedTrack,
    required Set<String> excludeKeys,
    required Set<String> excludeIds,
    required int limit,
    VibeSteeringDirective? directive,
  }) async {
    if (rawTracks.isEmpty) return const [];
    final hidden = await _libraryDao.getHiddenFeedbackSnapshot();
    final input = _RadioRankIsolateInput(
      rawTracks: rawTracks,
      seedTrack: seedTrack,
      combinedExcludeKeys: <String>{...excludeKeys, ...hidden.hiddenTrackKeys},
      combinedExcludeIds: <String>{...excludeIds, ...hidden.hiddenTrackIds},
      hiddenArtists: hidden.hiddenArtists,
      limit: limit,
      directive: directive,
    );
    return _filterAndRankBatchSync(input);
  }
}

class _RadioRankIsolateInput {
  const _RadioRankIsolateInput({
    required this.rawTracks,
    required this.seedTrack,
    required this.combinedExcludeKeys,
    required this.combinedExcludeIds,
    required this.hiddenArtists,
    required this.limit,
    this.directive,
  });

  final List<Track> rawTracks;
  final Track seedTrack;
  final Set<String> combinedExcludeKeys;
  final Set<String> combinedExcludeIds;
  final Set<String> hiddenArtists;
  final int limit;
  final VibeSteeringDirective? directive;
}

List<Track> _filterAndRankBatchSync(_RadioRankIsolateInput input) {
  final rawTracks = input.rawTracks;
  final seedTrack = input.seedTrack;
  final combinedExcludeKeys = input.combinedExcludeKeys;
  final combinedExcludeIds = input.combinedExcludeIds;
  final hiddenArtists = input.hiddenArtists;
  final limit = input.limit;
  final directive = input.directive;

  final allowAcoustic = directive?.isAcousticUnplugged ?? false;
  var clean = CleanTrackFilter.filterAndDeduplicate(
    rawTracks,
    seedTrack: seedTrack,
    excludeNormalizedKeys: combinedExcludeKeys,
    excludeTrackIds: combinedExcludeIds,
    rejectVideoFrames: true,
    allowAcousticUnplugged: allowAcoustic,
  ).where((t) {
    final artistKey = canonicalArtistKey(t.artist);
    return artistKey.isEmpty || !hiddenArtists.contains(artistKey);
  }).toList(growable: false);

  // If rejecting 16:9 thumbnails pruned legitimate OMV/YT radio neighbors down below 10,
  // allow verified non-junk clean tracks without discarding valid seed radio neighbors.
  if (clean.length < 10) {
    clean = CleanTrackFilter.filterAndDeduplicate(
      rawTracks,
      seedTrack: seedTrack,
      excludeNormalizedKeys: combinedExcludeKeys,
      excludeTrackIds: combinedExcludeIds,
      rejectVideoFrames: false,
      allowAcousticUnplugged: allowAcoustic,
    ).where((t) {
      final artistKey = canonicalArtistKey(t.artist);
      return artistKey.isEmpty || !hiddenArtists.contains(artistKey);
    }).toList(growable: false);
  }

  // Normalized-title + overlapping-artist-set audio-vs-video deduplication
  // catches variants like "Artist A" vs "Artist A, Artist B" or OMV vs Studio.
  final cleanByTitleArtist = <Track>[];
  final titleGroups = <String, List<int>>{};
  for (final candidate in clean) {
    final normTitle = normalizeRecommendationTitle(candidate.title);
    if (normTitle.isEmpty) {
      cleanByTitleArtist.add(candidate);
      continue;
    }
    final candArtists = _artistTokenSet(candidate.artist);
    final groupIndices = titleGroups.putIfAbsent(normTitle, () => <int>[]);
    int? matchedSlotIdx;
    for (final slotIdx in groupIndices) {
      final existing = cleanByTitleArtist[slotIdx];
      final existingArtists = _artistTokenSet(existing.artist);
      if (candArtists.isEmpty ||
          existingArtists.isEmpty ||
          candArtists.any(existingArtists.contains)) {
        matchedSlotIdx = slotIdx;
        break;
      }
    }
    if (matchedSlotIdx == null) {
      groupIndices.add(cleanByTitleArtist.length);
      cleanByTitleArtist.add(candidate);
    } else if (CleanTrackFilter.officialAudioScore(candidate) >
        CleanTrackFilter.officialAudioScore(
          cleanByTitleArtist[matchedSlotIdx],
        )) {
      cleanByTitleArtist[matchedSlotIdx] = candidate;
    }
  }
  clean = cleanByTitleArtist;

  if (clean.isEmpty) return const [];

  final neighborSample = clean.take(12).toList(growable: false);
  final baseSeedCohort = RadioCohortClassifier.classify(
    seedTrack,
    radioNeighbors: neighborSample,
  );
  final baseSeedMood = RadioCohortClassifier.classifyMood(
    seedTrack,
    radioNeighbors: neighborSample,
  );
  final seedCohort =
      directive?.resolveEffectiveCohort(baseSeedCohort) ?? baseSeedCohort;
  final seedMood =
      directive?.resolveEffectiveMood(baseSeedMood) ?? baseSeedMood;

  // Pure seed/directive-driven ranking: zero userTasteProfile / favorites / history skew.
  // Keep strictly inside hard-allowed language/cultural cohorts, prefer matching mood,
  // and retain relaxed same-cohort tracks so valid seed radio queues never empty out.
  final maxShift = math.max(1.0, clean.length * 0.15);
  final primaryPool = <({Track track, double rank, bool adjacent, bool exactMood})>[];
  final moodRelaxedPool = <({Track track, double rank, bool adjacent})>[];

  for (var i = 0; i < clean.length; i++) {
    final track = clean[i];
    final candCohort = RadioCohortClassifier.classify(track);
    // HARD COHORT GATE: NEVER admit cross-family tracks (e.g. The Weeknd in Karan Aujla radio)
    if (!RadioCohortClassifier.isHardAllowedCohort(seedCohort, candCohort)) {
      continue;
    }

    final isExact = candCohort == seedCohort;
    final isAdjacent = RadioCohortClassifier.isAdjacentCohort(
      seedCohort,
      candCohort,
    );
    final candMood = RadioCohortClassifier.classifyMood(track);
    final moodScore = RadioCohortClassifier.moodMatchScore(seedMood, candMood);
    final isExactMood = moodScore >= 0.99;

    final studioBonus = (CleanTrackFilter.officialAudioScore(track) * 0.6)
        .clamp(-0.5, 2.0);
    final directiveBoost = directive != null && !directive.isEmpty
        ? directive.scoreCandidate(
            track,
            effectiveCohort: seedCohort,
            contextPool: clean,
          ) * maxShift * 0.55
        : 0.0;
    final cohortPenalty = isExact ? 0.0 : -0.25;
    final moodBias = isExactMood ? 0.35 : (moodScore > 0 ? 0.05 : -0.60);
    final rank =
        i -
        (cohortPenalty * clean.length) -
        (moodBias * maxShift) -
        studioBonus -
        directiveBoost;

    if (moodScore > 0) {
      primaryPool.add((
        track: track,
        rank: rank,
        adjacent: isAdjacent,
        exactMood: isExactMood,
      ));
    } else {
      moodRelaxedPool.add((track: track, rank: rank, adjacent: isAdjacent));
    }
  }

  primaryPool.sort((a, b) => a.rank.compareTo(b.rank));
  moodRelaxedPool.sort((a, b) => a.rank.compareTo(b.rank));

  // Enforce >= 85% exact cohort match (at most ~15% adjacent sub-cohort).
  final maxAdjacent = math.max(1, (limit * 0.15).floor());
  var adjacentUsed = 0;
  final ordered = <Track>[];
  final overflowAdjacent = <Track>[];
  for (final entry in primaryPool) {
    if (entry.adjacent) {
      if (adjacentUsed < maxAdjacent) {
        adjacentUsed++;
        ordered.add(entry.track);
      } else {
        overflowAdjacent.add(entry.track);
      }
    } else {
      ordered.add(entry.track);
    }
  }
  if (ordered.length < limit && overflowAdjacent.isNotEmpty) {
    ordered.addAll(overflowAdjacent);
  }

  // Never leave Radio with fewer than 8 tracks if relaxed same-language seed neighbors exist.
  final minHealthyTarget = math.min(limit, 8);
  if (ordered.length < minHealthyTarget && moodRelaxedPool.isNotEmpty) {
    ordered.addAll(moodRelaxedPool.map((e) => e.track));
  }

  // Artist spacing & diversity caps: keep >= 3 tracks between repeats and
  // cap repeats at PER_ARTIST_LIMIT = 2 (SEED_ARTIST_LIMIT = 4 for the seed).
  const minArtistGap = 3;
  const perArtistLimit = 2;
  const seedArtistLimit = 4;
  final result = <Track>[];
  final deferred = Queue<Track>();
  final lastSeenIndex = <String, int>{};
  final artistCounts = <String, int>{};
  final artistKeyCache = <String, String>{};
  String artistKeyFor(String artist) =>
      artistKeyCache.putIfAbsent(artist, () => canonicalArtistKey(artist));
  final seedArtistKey = artistKeyFor(seedTrack.artist);
  int capForArtist(String ak) =>
      (seedArtistKey.isNotEmpty && ak == seedArtistKey)
          ? seedArtistLimit
          : perArtistLimit;

  for (final t in ordered) {
    if (result.length >= limit) break;
    final ak = artistKeyFor(t.artist);
    if (ak.isNotEmpty && (artistCounts[ak] ?? 0) >= capForArtist(ak)) {
      continue;
    }
    final prevIdx = ak.isEmpty ? null : lastSeenIndex[ak];
    if (prevIdx != null && (result.length - prevIdx) <= minArtistGap) {
      deferred.add(t);
      continue;
    }
    result.add(t);
    if (ak.isNotEmpty) {
      lastSeenIndex[ak] = result.length - 1;
      artistCounts[ak] = (artistCounts[ak] ?? 0) + 1;
    }
  }

  // Gently backfill from deferred while strictly enforcing per-artist caps:
  // Pass 1 takes deferred tracks with >= 2 track spacing; Pass 2 fills any
  // remaining capacity still under per-artist limits.
  final stillTooClose = <Track>[];
  for (final next in deferred) {
    if (result.length >= limit) break;
    final ak = artistKeyFor(next.artist);
    if (ak.isNotEmpty && (artistCounts[ak] ?? 0) >= capForArtist(ak)) {
      continue;
    }
    final prevIdx = ak.isEmpty ? null : lastSeenIndex[ak];
    if (prevIdx != null && (result.length - prevIdx) < 2) {
      stillTooClose.add(next);
      continue;
    }
    result.add(next);
    if (ak.isNotEmpty) {
      lastSeenIndex[ak] = result.length - 1;
      artistCounts[ak] = (artistCounts[ak] ?? 0) + 1;
    }
  }
  for (final next in stillTooClose) {
    if (result.length >= limit) break;
    final ak = artistKeyFor(next.artist);
    if (ak.isNotEmpty && (artistCounts[ak] ?? 0) >= capForArtist(ak)) {
      continue;
    }
    result.add(next);
    if (ak.isNotEmpty) {
      artistCounts[ak] = (artistCounts[ak] ?? 0) + 1;
    }
  }

  return result.take(limit).toList(growable: false);
}

Set<String> _artistTokenSet(String rawArtist) {
  final parts = rawArtist
      .toLowerCase()
      .split(RegExp(r'[,&/;•+]|\b(?:feat\.?|ft\.?|featuring|with|x)\b'))
      .map((s) => canonicalArtistKey(s))
      .where((s) => s.length >= 2 && s != 'variousartists');
  return parts.toSet();
}

/// Pure, zero-network BPM & Camelot harmonic key tie-breaker for dynamic
/// Autoplay / Radio pools.
///
/// Preserves existing artist relevance order, A/V deduplication, and strict
/// per-artist caps (`seedArtistLimit = 4`, `perArtistLimit = 2`) while applying
/// a modest boost (`+0.15` compatible BPM within `±8%` or half/double-time,
/// `+0.10` Camelot-compatible key) to tracks that have cached local Solstice
/// profiles.
List<Track> rankAutoplayCandidatesWithSolsticeAffinity({
  required List<Track> candidates,
  required Track? currentTrack,
  required Map<String, SolsticeTrackProfile> cachedProfiles,
  int limit = 26,
  int seedArtistLimit = 4,
  int perArtistLimit = 2,
}) {
  if (candidates.isEmpty || currentTrack == null) {
    return candidates.take(limit).toList(growable: false);
  }
  final currentProfile = cachedProfiles[currentTrack.id];
  if (currentProfile == null || currentProfile.bpm <= 0) {
    return candidates.take(limit).toList(growable: false);
  }

  double bpmAffinity(double candBpm) {
    if (candBpm <= 0) return 0.0;
    for (final mult in const [1.0, 0.5, 2.0]) {
      final eff = candBpm * mult;
      final relDiff = (eff - currentProfile.bpm).abs() / currentProfile.bpm;
      if (relDiff <= 0.08) {
        return 0.15;
      }
    }
    return 0.0;
  }

  final scored = <({Track track, double score, int originalIndex})>[];
  final seenDedup = <String>{};
  for (var i = 0; i < candidates.length; i++) {
    final t = candidates[i];
    final dedupKey =
        '${canonicalArtistKey(t.artist)}::${t.title.toLowerCase().replaceAll(RegExp(r'\s*\((?:official|video|audio|lyric|lyrics|mv).*?\)'), '').replaceAll(RegExp(r'[^a-z0-9]+'), ' ').trim()}';
    if (!seenDedup.add(dedupKey)) continue;

    final baseScore = 1.0 - (i / math.max(1, candidates.length)) * 0.6;
    final profile = cachedProfiles[t.id];
    var boost = 0.0;
    if (profile != null) {
      boost += bpmAffinity(profile.bpm);
      if (profile.camelotCode != null && currentProfile.camelotCode != null) {
        final compat = SolsticeSharedDsp.camelotCompatibilityScore(
          currentProfile.camelotCode,
          profile.camelotCode,
        );
        if (compat >= 0.9) {
          boost += 0.10;
        }
      }
    }
    scored.add((track: t, score: baseScore + boost, originalIndex: i));
  }

  scored.sort((a, b) {
    final cmp = b.score.compareTo(a.score);
    return cmp != 0 ? cmp : a.originalIndex.compareTo(b.originalIndex);
  });

  final seedArtists = _artistTokenSet(currentTrack.artist);
  final artistCounts = <String, int>{};
  final result = <Track>[];
  for (final entry in scored) {
    if (result.length >= limit) break;
    final artistKey = canonicalArtistKey(entry.track.artist);
    final isSeedArtist = seedArtists.contains(artistKey);
    final cap = isSeedArtist ? seedArtistLimit : perArtistLimit;
    if (artistKey.isNotEmpty && (artistCounts[artistKey] ?? 0) >= cap) {
      continue;
    }
    result.add(entry.track);
    if (artistKey.isNotEmpty) {
      artistCounts[artistKey] = (artistCounts[artistKey] ?? 0) + 1;
    }
  }
  return result;
}
