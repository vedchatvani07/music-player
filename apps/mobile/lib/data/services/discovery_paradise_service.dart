import 'dart:async';
import 'dart:math' as math;

import 'package:dio/dio.dart';

import '../../audio/solstice_planner.dart';
import '../../core/utils/track_normalization.dart';
import '../db/daos/discovery_dao.dart';
import '../models/track.dart';
import '../providers/innertube_provider.dart';
import '../providers/jiosaavn_provider.dart';
import 'discovery_language_guard.dart';

/// Era selector for Discovery Paradise's 4-dial Unheard Tuner.
enum DiscoveryEra {
  any,
  freshDrops,
  deepCuts;

  String get label => switch (this) {
    DiscoveryEra.any => 'Any Era',
    DiscoveryEra.freshDrops => 'Fresh (<90d)',
    DiscoveryEra.deepCuts => 'Deep Cuts',
  };
}

/// Controls whether selected Seed Artists return unheard songs **by** those
/// exact artists or **Hop-1 similar artists** from real music graphs.
enum UnheardArtistScope {
  selectedArtists,
  similarArtists;

  String get label => switch (this) {
    UnheardArtistScope.selectedArtists => 'By Selected',
    UnheardArtistScope.similarArtists => 'Similar Artists',
  };
}

/// Combinable query backing the Unheard Tuner.
class UnheardTunerQuery {
  const UnheardTunerQuery({
    this.moods = const <String>[],
    this.seedArtists = const <String>[],
    this.language = DiscoveryLanguage.any,
    this.era = DiscoveryEra.any,
    this.artistScope = UnheardArtistScope.selectedArtists,
    this.limit = 25,
  });

  final List<String> moods;
  final List<String> seedArtists;
  final DiscoveryLanguage language;
  final DiscoveryEra era;
  final UnheardArtistScope artistScope;
  final int limit;

  UnheardTunerQuery copyWith({
    List<String>? moods,
    List<String>? seedArtists,
    DiscoveryLanguage? language,
    DiscoveryEra? era,
    UnheardArtistScope? artistScope,
    int? limit,
  }) {
    return UnheardTunerQuery(
      moods: moods ?? this.moods,
      seedArtists: seedArtists ?? this.seedArtists,
      language: language ?? this.language,
      era: era ?? this.era,
      artistScope: artistScope ?? this.artistScope,
      limit: limit ?? this.limit,
    );
  }

  String get cacheProfileKey {
    final m = (List<String>.from(moods)..sort()).join(',');
    final a = (List<String>.from(seedArtists)..sort()).join(',');
    return '${language.storageKey}|${era.name}|${artistScope.name}|$m|$a';
  }
}

/// One unheard discovery candidate enriched with its transparent monochrome
/// reason tag, optional Deezer 30s MP3 preview URL, and language verdict.
class DiscoveryTrackCandidate {
  const DiscoveryTrackCandidate({
    required this.track,
    required this.reasonTag,
    required this.languageVerdict,
    this.hopDistance = 1,
    this.seedArtist,
    this.deezerPreviewUrl,
    this.fanCount,
    this.ageDays,
    this.score = 0.0,
  });

  final Track track;
  final String reasonTag;
  final TrackLanguageVerdict languageVerdict;
  final int hopDistance;
  final String? seedArtist;
  final String? deezerPreviewUrl;
  final int? fanCount;
  final int? ageDays;
  final double score;
}

class _RateLimitedGate {
  static const Duration _minInterval = Duration(seconds: 1);
  DateTime _nextAllowed = DateTime.fromMillisecondsSinceEpoch(0);
  Future<void> _chain = Future<void>.value();

  Future<T> run<T>(Future<T> Function() action) {
    final completer = Completer<T>();
    _chain = _chain.then((_) async {
      final now = DateTime.now();
      if (now.isBefore(_nextAllowed)) {
        await Future<void>.delayed(_nextAllowed.difference(now));
      }
      _nextAllowed = DateTime.now().add(_minInterval);
      try {
        completer.complete(await action());
      } catch (e, st) {
        completer.completeError(e, st);
      }
    });
    return completer.future;
  }
}

/// Zero-cost, no-key Discovery Paradise engine combining:
/// 1. YouTube Music InnerTube (existing [InnerTubeProvider])
/// 2. JioSaavn accurate Indian language discovery ([JioSaavnProvider])
/// 3. ListenBrainz Fresh Releases & Similar Artists (1 req/s throttled)
/// 4. MusicBrainz artist MBID resolution (1 req/s throttled)
/// 5. Deezer Public REST API (30s MP3 previews + `nb_fan` underground filter)
///
/// Always applies the 4-layer [DiscoveryLanguageGuard] (with explicit Hinglish
/// preservation), strict canonical deduplication against `getHeardNormalizedKeys()`,
/// and subtle local Solstice BPM/Camelot vibe boosting (ZERO extra ONNX runs).
class DiscoveryParadiseService {
  DiscoveryParadiseService({
    required this._discoveryDao,
    required this._innerTube,
    required this._jioSaavn,
    Dio? dio,
    this._solsticeProfilesProvider,
  }) : _dio =
           dio ??
           Dio(
             BaseOptions(
               connectTimeout: const Duration(milliseconds: 3500),
               receiveTimeout: const Duration(milliseconds: 3500),
             ),
           );

  static const String _userAgent =
      'MELO-Mobile/1.0.0 (https://github.com/vedchatvani07)';
  static const Duration _httpTimeout = Duration(milliseconds: 3500);
  static const int _undergroundFanCap = 500000;
  static const int _weeklyCrateMaxAgeMs = 7 * 24 * 60 * 60 * 1000;

  static const List<String> availableMoods = <String>[
    'Late Night',
    'Melancholic',
    'Indie',
    'DHH',
    'Focus',
    'High Energy',
    'Chill',
    'Drive',
  ];

  final DiscoveryDao _discoveryDao;
  final InnerTubeProvider _innerTube;
  final JioSaavnProvider _jioSaavn;
  final Dio _dio;
  final Map<String, SolsticeTrackProfile> Function()? _solsticeProfilesProvider;

  final _RateLimitedGate _listenBrainzGate = _RateLimitedGate();
  final _RateLimitedGate _musicBrainzGate = _RateLimitedGate();

  static final RegExp _artistCollabSplitRegex = RegExp(
    r',|&|/|\b(?:feat\.?|ft\.?|featuring|with|x)\b',
    caseSensitive: false,
  );
  static final RegExp _compilationArtistRegex = RegExp(
    r'(?:indie classics|various artists|best of|top hits|greatest hits|karaoke|tribute|lullaby|cover band|playlist|compilation|\s-\s*classics)',
    caseSensitive: false,
  );

  /// Rejects noisy compilation/playlist artist credits (`Indie Classics`,
  /// `Various Artists`, `Greatest Hits`, `Tribute`, etc.).
  static bool isCompilationOrPlaylistArtist(String artist) {
    final clean = artist.trim();
    if (clean.isEmpty) return true;
    return _compilationArtistRegex.hasMatch(clean);
  }

  /// Strict exact canonical artist match across collaboration delimiters
  /// (`,`, `&`, `/`, `feat.`, `ft.`, `featuring`, `x`, `with`).
  ///
  /// Never uses loose `.contains()`, so `"Drake"` NEVER matches `"Nick Drake"`
  /// and `"The Libertines - Indie Classics"` NEVER matches `"Drake"`.
  static bool trackMatchesTargetArtist(
    String trackArtist,
    String targetArtist,
  ) {
    if (isCompilationOrPlaylistArtist(trackArtist)) return false;
    final targetKey = canonicalArtistKey(targetArtist);
    if (targetKey.isEmpty) return false;
    final segments = trackArtist.split(_artistCollabSplitRegex);
    for (final seg in segments) {
      final cleaned = seg.trim();
      if (cleaned.isEmpty) continue;
      if (canonicalArtistKey(cleaned) == targetKey) {
        return true;
      }
    }
    return false;
  }

  /// Runs the Unheard Tuner with strict artist matching for both
  /// [UnheardArtistScope.selectedArtists] (`By Selected`) and Hop-1
  /// [UnheardArtistScope.similarArtists] (`Similar Artists`).
  Future<List<DiscoveryTrackCandidate>> runUnheardTuner(
    UnheardTunerQuery query, {
    CancelToken? cancelToken,
  }) async {
    final heard = await _discoveryDao.getHeardNormalizedKeys();
    final hasExplicitSeeds = query.seedArtists.isNotEmpty;
    final effectiveSeeds = hasExplicitSeeds
        ? query.seedArtists.take(3).toList(growable: false)
        : await _discoveryDao.getTopListenedArtists(limit: 3);

    final seedCanonical = {for (final s in effectiveSeeds) canonicalArtistKey(s)};
    final moodText = query.moods.join(' ').trim();
    final langLabel = query.language == DiscoveryLanguage.any
        ? ''
        : query.language.label;
    final useSelectedCatalog =
        hasExplicitSeeds &&
        query.artistScope == UnheardArtistScope.selectedArtists;

    final rawPool = <_RawCandidate>[];
    final searchFutures = <Future<void>>[];

    if (useSelectedCatalog) {
      // Mode A: fetch real unheard songs BY all selected seed artists.
      searchFutures.add(
        _fetchSelectedArtistsCatalog(
          seeds: effectiveSeeds,
          language: query.language,
          timeout: _httpTimeout,
          cancelToken: cancelToken,
          out: rawPool,
        ),
      );
    } else if (hasExplicitSeeds) {
      // Mode B: Hop-1 direct sonic neighbors ONLY (no sloppy text searches,
      // no wild 2-hop pop drift).
      searchFutures.add(
        _fetchHopOneSimilarNeighbors(
          seedArtists: effectiveSeeds,
          seedCanonical: seedCanonical,
          includeListenBrainz: true,
          timeout: _httpTimeout,
          cancelToken: cancelToken,
          out: rawPool,
        ),
      );
    } else {
      // Zero seed artists: pure mood / language browsing (+ ListenBrainz fresh releases).
      final moodQueries = <String>[];
      if (moodText.isNotEmpty) {
        moodQueries.add(
          '$langLabel $moodText ${query.era == DiscoveryEra.deepCuts ? 'underrated deep cut' : 'new indie'}'
              .trim(),
        );
      } else if (langLabel.isNotEmpty) {
        moodQueries.add(
          '$langLabel ${query.era == DiscoveryEra.freshDrops ? 'new releases' : 'indie underrated'}'
              .trim(),
        );
      } else {
        moodQueries.add('indie underrated');
      }
      for (final q in moodQueries.take(2)) {
        searchFutures.add(() async {
          try {
            final yt = await _innerTube
                .search(q, limit: 14, cancelToken: cancelToken)
                .timeout(_httpTimeout);
            for (final t in yt) {
              rawPool.add(
                _RawCandidate(track: t, hopDistance: 1, origin: 'yt'),
              );
            }
          } catch (_) {}
        }());
        if (query.language == DiscoveryLanguage.hindi ||
            query.language == DiscoveryLanguage.punjabi ||
            query.language == DiscoveryLanguage.any) {
          searchFutures.add(() async {
            try {
              final js = await _jioSaavn
                  .search(q, limit: 14, cancelToken: cancelToken)
                  .timeout(_httpTimeout);
              for (final t in js) {
                rawPool.add(
                  _RawCandidate(track: t, hopDistance: 1, origin: 'jiosaavn'),
                );
              }
            } catch (_) {}
          }());
        }
      }
      if (query.era != DiscoveryEra.deepCuts) {
        searchFutures.add(() async {
          final fresh = await _fetchListenBrainzFreshReleases(
            cancelToken: cancelToken,
          );
          rawPool.addAll(fresh);
        }());
      }
    }

    await Future.wait(searchFutures);
    if (cancelToken?.isCancelled ?? false) {
      return const <DiscoveryTrackCandidate>[];
    }

    final solsticeMap =
        _solsticeProfilesProvider?.call() ?? const <String, SolsticeTrackProfile>{};
    final nowYear = DateTime.now().year;
    final seen = <String>{};
    final results = <DiscoveryTrackCandidate>[];
    final heardBaseKeys = _buildHeardBaseKeys(heard.normalizedKeys);
    final allowInstrumental = query.language == DiscoveryLanguage.instrumental;

    for (final raw in rawPool) {
      final t = raw.track;
      if (isCompilationOrPlaylistArtist(t.artist)) continue;
      if (isJunkDiscoveryVariant(t.title, allowInstrumental: allowInstrumental)) {
        continue;
      }
      final normKey = canonicalTrackLookupKey(t.title, t.artist);
      if (normKey.isEmpty) continue;
      final baseKey = discoveryBaseTrackKey(t.title, t.artist);
      if (heard.trackIds.contains(t.id) ||
          heard.normalizedKeys.contains(normKey) ||
          (baseKey.isNotEmpty && heardBaseKeys.contains(baseKey))) {
        continue;
      }

      if (useSelectedCatalog) {
        final matchedSeed = raw.seedArtist;
        if (matchedSeed == null ||
            !trackMatchesTargetArtist(t.artist, matchedSeed)) {
          continue;
        }
      } else if (hasExplicitSeeds) {
        final aKey = canonicalArtistKey(t.artist);
        if (seedCanonical.contains(aKey)) continue;
        if (effectiveSeeds.any((s) => trackMatchesTargetArtist(t.artist, s))) {
          continue;
        }
        if (raw.expectedArtist != null &&
            !trackMatchesTargetArtist(t.artist, raw.expectedArtist!)) {
          continue;
        }
      }

      if (!seen.add(normKey)) continue;

      final year = t.releaseYear;
      if (query.era == DiscoveryEra.freshDrops) {
        final isFresh =
            (raw.ageDays != null && raw.ageDays! <= 90) ||
            (year != null && year >= nowYear - 1);
        if (!isFresh && raw.origin != 'listenbrainz_fresh') continue;
      } else if (query.era == DiscoveryEra.deepCuts) {
        if (raw.ageDays != null && raw.ageDays! <= 180) continue;
        if (year != null && year >= nowYear - 1) continue;
      }

      final artistStats = await _discoveryDao.getArtistLanguageStats(t.artist);
      final verdict = DiscoveryLanguageGuard.classify(
        t,
        metadataLanguageHint: t.language,
        artistStats: artistStats,
        moodHint: moodText,
      );
      if (query.language != DiscoveryLanguage.any &&
          !DiscoveryLanguageGuard.allows(
            selected: query.language,
            verdict: verdict,
            track: t,
            artistStats: artistStats,
            moodHint: moodText,
          )) {
        continue;
      }

      if (verdict.languageClass != TrackLanguageClass.unknown) {
        unawaited(
          _discoveryDao.recordArtistLanguageObservation(
            artistName: t.artist,
            languageClassName: verdict.languageClass.name,
          ),
        );
      }

      var score = verdict.confidence * 0.4;
      if (raw.deezerPreviewUrl != null && raw.deezerPreviewUrl!.isNotEmpty) {
        score += 0.30;
      }
      if (raw.origin == 'deezer_album' || raw.origin == 'yt_discog') {
        score += 0.25;
      }

      final sp = solsticeMap[t.id];
      if (sp != null && sp.bpm > 0) {
        final isMinor = (sp.camelotCode ?? '').endsWith('A');
        final isMajor = (sp.camelotCode ?? '').endsWith('B');
        final moodLower = moodText.toLowerCase();
        final wantsSlowMood =
            moodLower.contains('late night') ||
            moodLower.contains('melancholic') ||
            moodLower.contains('chill');
        final wantsHighMood =
            moodLower.contains('high energy') ||
            moodLower.contains('drive') ||
            moodLower.contains('feel good');
        if (wantsSlowMood && sp.bpm <= 100 && isMinor) score += 0.30;
        if (wantsHighMood && sp.bpm >= 115 && isMajor) score += 0.30;
      }

      final reason = _formatReasonTag(
        raw: raw,
        year: year,
        era: query.era,
        verdict: verdict,
        selectedScope: useSelectedCatalog,
      );

      results.add(
        DiscoveryTrackCandidate(
          track: t,
          reasonTag: reason,
          languageVerdict: verdict,
          hopDistance: raw.hopDistance,
          seedArtist: raw.seedArtist,
          deezerPreviewUrl: raw.deezerPreviewUrl,
          fanCount: raw.fanCount,
          ageDays: raw.ageDays,
          score: score,
        ),
      );
    }

    results.sort((a, b) => b.score.compareTo(a.score));
    final seedCount = math.max(1, effectiveSeeds.length);
    final maxPerArtist = useSelectedCatalog
        ? (query.limit / seedCount).ceil() + 3
        : 2;
    return _roundRobinAndCapArtists(
      candidates: results,
      seedArtists: hasExplicitSeeds ? effectiveSeeds : const <String>[],
      limit: query.limit,
      maxPerArtist: maxPerArtist,
    );
  }

  static Set<String> _buildHeardBaseKeys(Set<String> normalizedKeys) {
    final out = <String>{};
    for (final key in normalizedKeys) {
      final sep = key.indexOf('|');
      if (sep <= 0) continue;
      final titlePart = key.substring(0, sep);
      final artistPart = key.substring(sep + 1);
      final base = discoveryBaseTrackKey(titlePart, artistPart);
      if (base.isNotEmpty) out.add(base);
    }
    return out;
  }

  /// Interleaves results evenly across all selected seed artists (Seed 1 ->
  /// Seed 2 -> Seed 3 -> repeat) while capping any single artist at
  /// [maxPerArtist] tracks per batch so nobody monopolizes the feed.
  static List<DiscoveryTrackCandidate> _roundRobinAndCapArtists({
    required List<DiscoveryTrackCandidate> candidates,
    required List<String> seedArtists,
    required int limit,
    int maxPerArtist = 2,
  }) {
    if (candidates.isEmpty) return const <DiscoveryTrackCandidate>[];
    final artistCounts = <String, int>{};
    final seedOrder = <String>[
      for (final s in seedArtists)
        if (canonicalArtistKey(s).isNotEmpty) canonicalArtistKey(s),
    ];
    final buckets = <String, List<DiscoveryTrackCandidate>>{
      for (final k in seedOrder) k: <DiscoveryTrackCandidate>[],
    };
    final generalBucket = <DiscoveryTrackCandidate>[];

    for (final c in candidates) {
      final directSeed = canonicalArtistKey(c.seedArtist ?? '');
      final matchedSeed =
          (directSeed.isNotEmpty && seedOrder.contains(directSeed))
          ? directSeed
          : (c.seedArtist == null
                ? _extractSeedKeyFromReason(c.reasonTag, seedOrder)
                : null);
      if (matchedSeed != null && buckets.containsKey(matchedSeed)) {
        buckets[matchedSeed]!.add(c);
      } else {
        generalBucket.add(c);
      }
    }

    final out = <DiscoveryTrackCandidate>[];
    final bucketKeys = [...seedOrder];
    var progress = true;
    while (out.length < limit && progress) {
      progress = false;
      for (final k in bucketKeys) {
        final b = buckets[k]!;
        while (b.isNotEmpty) {
          final next = b.removeAt(0);
          final aKey = canonicalArtistKey(next.track.artist);
          final cnt = artistCounts[aKey] ?? 0;
          if (cnt >= maxPerArtist) continue;
          artistCounts[aKey] = cnt + 1;
          out.add(next);
          progress = true;
          break;
        }
        if (out.length >= limit) break;
      }
    }
    for (final next in generalBucket) {
      if (out.length >= limit) break;
      final aKey = canonicalArtistKey(next.track.artist);
      final cnt = artistCounts[aKey] ?? 0;
      if (cnt >= maxPerArtist) continue;
      artistCounts[aKey] = cnt + 1;
      out.add(next);
    }
    return out;
  }

  static String? _extractSeedKeyFromReason(
    String reasonTag,
    List<String> seedOrder,
  ) {
    final lower = reasonTag.toLowerCase();
    for (final k in seedOrder) {
      if (k.isNotEmpty && lower.contains(k)) return k;
    }
    return null;
  }

  /// Dig Unheard (Artist Page): fetches full discography, strips the artist's
  /// top 10–15 mainstream hits PLUS every locally heard/liked/dismissed track,
  /// and returns shuffled deep cuts across eras.
  Future<List<DiscoveryTrackCandidate>> digUnheardForArtist({
    required String artistName,
    String? artistBrowseId,
    List<Track> knownTopSongs = const <Track>[],
    CancelToken? cancelToken,
  }) async {
    final heard = await _discoveryDao.getHeardNormalizedKeys();
    final topHitKeys = <String>{
      for (final t in knownTopSongs.take(15))
        canonicalTrackLookupKey(t.title, t.artist),
    };
    final topHitIds = <String>{
      for (final t in knownTopSongs.take(15)) t.id,
    };

    final rawTracks = <Track>[];
    final discography = await _innerTube.fetchArtistDiscography(
      artistBrowseId?.trim().isNotEmpty == true
          ? artistBrowseId!.trim()
          : artistName,
      cancelToken: cancelToken,
    );
    rawTracks.addAll(discography.tracks);

    // Supplement with album tracks / deep-cut catalog searches across YT + JioSaavn.
    final extraSearches = await Future.wait<List<Track>>([
      _innerTube
          .search('$artistName album deep cuts', limit: 20, cancelToken: cancelToken)
          .catchError((_) => const <Track>[]),
      _innerTube
          .search('$artistName EP single', limit: 16, cancelToken: cancelToken)
          .catchError((_) => const <Track>[]),
      _jioSaavn
          .search(artistName, limit: 16, cancelToken: cancelToken)
          .catchError((_) => const <Track>[]),
    ]);
    for (final bucket in extraSearches) {
      rawTracks.addAll(bucket);
    }

    final targetArtistKey = canonicalArtistKey(artistName);
    final seen = <String>{};
    final out = <DiscoveryTrackCandidate>[];

    for (final t in rawTracks) {
      final tArtistKey = canonicalArtistKey(t.artist);
      if (targetArtistKey.isNotEmpty &&
          tArtistKey.isNotEmpty &&
          !tArtistKey.contains(targetArtistKey) &&
          !targetArtistKey.contains(tArtistKey) &&
          !t.artist.toLowerCase().contains(artistName.toLowerCase())) {
        continue;
      }
      final normKey = canonicalTrackLookupKey(t.title, t.artist);
      if (normKey.isEmpty || !seen.add(normKey)) continue;
      if (topHitIds.contains(t.id) || topHitKeys.contains(normKey)) continue;
      if (heard.trackIds.contains(t.id) || heard.normalizedKeys.contains(normKey)) {
        continue;
      }
      final verdict = DiscoveryLanguageGuard.classify(t);
      final yr = t.releaseYear;
      final tag = yr != null
          ? '$yr deep cut · Never played'
          : 'Deep cut · Never played';
      out.add(
        DiscoveryTrackCandidate(
          track: t,
          reasonTag: tag,
          languageVerdict: verdict,
        ),
      );
    }

    out.shuffle(math.Random());
    return out;
  }

  /// Resolves an instant 25-second Crate Digging preview URL (prefers free
  /// Deezer 30s MP3 preview URL when available).
  Future<({String url, bool isDeezerPreview, Duration startOffset})?>
  resolveCratePreview(
    DiscoveryTrackCandidate candidate, {
    CancelToken? cancelToken,
  }) async {
    final direct = candidate.deezerPreviewUrl?.trim();
    if (direct != null && direct.startsWith('http')) {
      return (url: direct, isDeezerPreview: true, startOffset: Duration.zero);
    }
    final q = '${candidate.track.title} ${cleanDisplayArtistName(candidate.track.artist)}'.trim();
    if (q.isEmpty) return null;
    try {
      final resp = await _dio
          .get<Map<String, dynamic>>(
            'https://api.deezer.com/search/track',
            queryParameters: <String, dynamic>{'q': q, 'limit': 3},
            cancelToken: cancelToken,
            options: Options(
              sendTimeout: _httpTimeout,
              receiveTimeout: _httpTimeout,
            ),
          )
          .timeout(_httpTimeout);
      final items = resp.data?['data'] as List<dynamic>? ?? const [];
      for (final raw in items) {
        if (raw is! Map) continue;
        final preview = (raw['preview'] ?? '').toString().trim();
        if (preview.startsWith('http')) {
          return (
            url: preview,
            isDeezerPreview: true,
            startOffset: Duration.zero,
          );
        }
      }
    } catch (_) {}
    return null;
  }

  /// Returns the cached Weekly Fresh Crate (25 tracks) or regenerates it
  /// locally when missing or `>= 7 days` old.
  Future<List<DiscoveryTrackCandidate>> getOrRefreshWeeklyFreshCrate({
    DiscoveryLanguage language = DiscoveryLanguage.any,
    bool forceRefresh = false,
    CancelToken? cancelToken,
  }) async {
    final profileKey = 'weekly_crate_${language.storageKey}';
    if (!forceRefresh) {
      final cached = await _discoveryDao.getWeeklyFreshCrate(profileKey);
      if (cached.isNotEmpty) {
        final ageMs =
            DateTime.now().millisecondsSinceEpoch - cached.first.generatedAtMs;
        if (ageMs < _weeklyCrateMaxAgeMs) {
          return cached
              .map(
                (e) => DiscoveryTrackCandidate(
                  track: e.track,
                  reasonTag: e.reasonTag,
                  languageVerdict: DiscoveryLanguageGuard.classify(e.track),
                ),
              )
              .toList(growable: false);
        }
      }
    }

    final topArtists = await _discoveryDao.getTopListenedArtists(limit: 3);
    final fresh = await runUnheardTuner(
      UnheardTunerQuery(
        seedArtists: topArtists,
        language: language,
        era: DiscoveryEra.any,
        artistScope: UnheardArtistScope.similarArtists,
        limit: 25,
      ),
      cancelToken: cancelToken,
    );

    if (fresh.isNotEmpty) {
      await _discoveryDao.saveWeeklyFreshCrate(
        profileKey: profileKey,
        entries: [
          for (final item in fresh)
            (track: item.track, reasonTag: item.reasonTag),
        ],
      );
    }
    return fresh;
  }

  static const String digWarmCacheProfileKey = 'dig_warm_cache';

  static String _digWarmKeyFor(UnheardTunerQuery? query) {
    if (query == null) return digWarmCacheProfileKey;
    return 'dig_warm_${query.cacheProfileKey}';
  }

  /// Loads the last 10 unheard Reels candidates persisted locally scoped to
  /// [query] so custom queries never hydrate stale `For You` tracks.
  /// Always prunes locally heard/dismissed tracks, base-key variants, and junk.
  Future<List<DiscoveryTrackCandidate>> getDigWarmCache({
    DiscoveryLanguage language = DiscoveryLanguage.any,
    UnheardTunerQuery? query,
  }) async {
    final profileKey = _digWarmKeyFor(query);
    final cached = await _discoveryDao.getWeeklyFreshCrate(profileKey);
    if (cached.isEmpty) return const <DiscoveryTrackCandidate>[];
    final heard = await _discoveryDao.getHeardNormalizedKeys();
    final heardBaseKeys = _buildHeardBaseKeys(heard.normalizedKeys);
    final effectiveLang = query?.language ?? language;
    final allowInstrumental = effectiveLang == DiscoveryLanguage.instrumental;
    final out = <DiscoveryTrackCandidate>[];
    for (final e in cached) {
      final t = e.track;
      if (isJunkDiscoveryVariant(t.title, allowInstrumental: allowInstrumental)) {
        continue;
      }
      final normKey = canonicalTrackLookupKey(t.title, t.artist);
      final baseKey = discoveryBaseTrackKey(t.title, t.artist);
      if (heard.trackIds.contains(t.id) ||
          (normKey.isNotEmpty && heard.normalizedKeys.contains(normKey)) ||
          (baseKey.isNotEmpty && heardBaseKeys.contains(baseKey))) {
        continue;
      }
      final verdict = DiscoveryLanguageGuard.classify(t);
      if (effectiveLang != DiscoveryLanguage.any &&
          !DiscoveryLanguageGuard.allows(
            selected: effectiveLang,
            verdict: verdict,
            track: t,
          )) {
        continue;
      }
      out.add(
        DiscoveryTrackCandidate(
          track: t,
          reasonTag: e.reasonTag,
          languageVerdict: verdict,
        ),
      );
    }
    return out;
  }

  /// Persists up to the last 10 unheard Reels candidates locally, scoped to [query].
  Future<void> saveDigWarmCache(
    List<DiscoveryTrackCandidate> items, {
    UnheardTunerQuery? query,
  }) async {
    if (items.isEmpty) return;
    final slice = items.take(10).toList(growable: false);
    await _discoveryDao.saveWeeklyFreshCrate(
      profileKey: _digWarmKeyFor(query),
      entries: [
        for (final item in slice) (track: item.track, reasonTag: item.reasonTag),
      ],
    );
  }

  /// Fast-first, endless multi-lane batch fetcher powering the `Dig` Reels feed.
  ///
  /// When [fastFirstPass] is `true`, skips throttled `1 req/s` MusicBrainz /
  /// ListenBrainz calls and completes strictly from fast parallel endpoints
  /// (Deezer `/related`+`/top` with inline 30s MP3 previews, YouTube Music, and
  /// JioSaavn) capped at `<= 2.5s` each.
  Future<List<DiscoveryTrackCandidate>> fetchDigBatch({
    required UnheardTunerQuery query,
    required Set<String> sessionSeenKeys,
    required List<String> boostedSeedArtists,
    required List<String> boostedVideoIds,
    required Set<String> rejectedArtistKeys,
    required int laneIndex,
    int count = 12,
    bool fastFirstPass = false,
    CancelToken? cancelToken,
  }) async {
    const fastTimeout = Duration(milliseconds: 2500);
    final heard = await _discoveryDao.getHeardNormalizedKeys();
    final hasExplicitSeeds = query.seedArtists.isNotEmpty;
    final dbSeeds = (!hasExplicitSeeds && boostedSeedArtists.isEmpty)
        ? await _discoveryDao.getTopListenedArtists(limit: 4)
        : const <String>[];

    final effectiveSeeds = <String>[];
    final seedKeys = <String>{};
    final explicitSeedKeys = <String>{
      for (final s in query.seedArtists)
        if (canonicalArtistKey(s).isNotEmpty) canonicalArtistKey(s),
    };
    for (final s in [
      ...query.seedArtists,
      if (!hasExplicitSeeds) ...boostedSeedArtists,
      ...dbSeeds,
    ]) {
      final clean = s.trim();
      final k = canonicalArtistKey(clean);
      if (clean.isEmpty || k.isEmpty) continue;
      if (rejectedArtistKeys.contains(k)) continue;
      if (seedKeys.add(k)) effectiveSeeds.add(clean);
      if (effectiveSeeds.length >= 6) break;
    }

    final moodText = query.moods.join(' ').trim();
    final langLabel =
        query.language == DiscoveryLanguage.any ? '' : query.language.label;
    final lane = laneIndex % 5;
    final rawPool = <_RawCandidate>[];
    final futures = <Future<void>>[];

    Future<void> runYtAndSaavnSearch(
      String q, {
      int hop = 1,
      String? seedArtist,
    }) async {
      final trimmed = q.trim();
      if (trimmed.isEmpty) return;
      futures.add(() async {
        try {
          final yt = await _innerTube
              .search(trimmed, limit: 12, cancelToken: cancelToken)
              .timeout(fastTimeout);
          for (final t in yt) {
            rawPool.add(
              _RawCandidate(
                track: t,
                hopDistance: hop,
                seedArtist: seedArtist,
                origin: 'yt',
              ),
            );
          }
        } catch (_) {}
      }());
      if (query.language == DiscoveryLanguage.hindi ||
          query.language == DiscoveryLanguage.punjabi ||
          query.language == DiscoveryLanguage.any) {
        futures.add(() async {
          try {
            final js = await _jioSaavn
                .search(trimmed, limit: 12, cancelToken: cancelToken)
                .timeout(fastTimeout);
            for (final t in js) {
              rawPool.add(
                _RawCandidate(
                  track: t,
                  hopDistance: hop,
                  seedArtist: seedArtist,
                  origin: 'jiosaavn',
                ),
              );
            }
          } catch (_) {}
        }());
      }
    }

    Future<void> runTrackRadio() async {
      for (final vid in boostedVideoIds.take(2)) {
        final cleanVid = vid.trim();
        if (cleanVid.isEmpty) continue;
        futures.add(() async {
          try {
            final related = await _innerTube
                .fetchRelatedTracks(
                  cleanVid,
                  limit: 12,
                  cancelToken: cancelToken,
                )
                .timeout(fastTimeout);
            for (final t in related) {
              rawPool.add(
                _RawCandidate(track: t, hopDistance: 1, origin: 'yt_radio'),
              );
            }
          } catch (_) {}
        }());
      }
    }

    final useSelectedCatalog =
        hasExplicitSeeds &&
        query.artistScope == UnheardArtistScope.selectedArtists;

    if (useSelectedCatalog) {
      await _fetchSelectedArtistsCatalog(
        seeds: effectiveSeeds,
        language: query.language,
        timeout: fastTimeout,
        cancelToken: cancelToken,
        out: rawPool,
      );
    } else if (hasExplicitSeeds) {
      await _fetchHopOneSimilarNeighbors(
        seedArtists: effectiveSeeds,
        seedCanonical: seedKeys,
        includeListenBrainz: !fastFirstPass && lane == 4,
        timeout: fastTimeout,
        cancelToken: cancelToken,
        out: rawPool,
      );
    } else if (fastFirstPass) {
      if (boostedVideoIds.isNotEmpty) {
        await runTrackRadio();
      }
      final q = [
        if (langLabel.isNotEmpty) langLabel,
        if (moodText.isNotEmpty) moodText,
        query.era == DiscoveryEra.deepCuts ? 'underrated deep cut' : 'indie',
      ].join(' ');
      await runYtAndSaavnSearch(q);
    } else {
      switch (lane) {
        case 0:
        case 2:
          final q = [
            if (langLabel.isNotEmpty) langLabel,
            if (moodText.isNotEmpty) moodText,
            'indie underrated',
          ].join(' ');
          await runYtAndSaavnSearch(q, hop: 1);
          break;
        case 1:
          await runTrackRadio();
          final q = [
            if (langLabel.isNotEmpty) langLabel,
            if (moodText.isNotEmpty) moodText,
            'indie radio',
          ].join(' ');
          await runYtAndSaavnSearch(q, hop: 1);
          break;
        case 3:
          final q = [
            if (langLabel.isNotEmpty) langLabel,
            if (moodText.isNotEmpty) moodText,
            query.era == DiscoveryEra.freshDrops
                ? 'new release 2025 2026'
                : 'hidden gem album deep cut',
          ].join(' ');
          await runYtAndSaavnSearch(q, hop: 2);
          break;
        case 4:
          futures.add(() async {
            try {
              final fresh = await _fetchListenBrainzFreshReleases(
                cancelToken: cancelToken,
              ).timeout(const Duration(seconds: 4));
              rawPool.addAll(fresh);
            } catch (_) {}
          }());
          await runYtAndSaavnSearch(
            '$langLabel $moodText fresh releases indie'.trim(),
            hop: 1,
          );
          break;
      }
    }

    await Future.wait(futures);
    if (cancelToken?.isCancelled ?? false) {
      return const <DiscoveryTrackCandidate>[];
    }

    final solsticeProfiles = _solsticeProfilesProvider?.call() ?? const {};
    final seenInBatch = <String>{};
    final nowYear = DateTime.now().year;
    final candidates = <DiscoveryTrackCandidate>[];
    final rng = math.Random();

    final heardBaseKeys = _buildHeardBaseKeys(heard.normalizedKeys);
    final allowInstrumental = query.language == DiscoveryLanguage.instrumental;

    for (final raw in rawPool) {
      final t = raw.track;
      if (isCompilationOrPlaylistArtist(t.artist)) continue;
      if (isJunkDiscoveryVariant(t.title, allowInstrumental: allowInstrumental)) {
        continue;
      }
      final normKey = canonicalTrackLookupKey(t.title, t.artist);
      if (normKey.isEmpty) continue;
      final baseKey = discoveryBaseTrackKey(t.title, t.artist);
      if (heard.trackIds.contains(t.id) ||
          heard.normalizedKeys.contains(normKey) ||
          (baseKey.isNotEmpty && heardBaseKeys.contains(baseKey)) ||
          sessionSeenKeys.contains(normKey) ||
          !seenInBatch.add(normKey)) {
        continue;
      }
      final artistKey = canonicalArtistKey(t.artist);
      if (artistKey.isNotEmpty && rejectedArtistKeys.contains(artistKey)) {
        continue;
      }
      if (useSelectedCatalog) {
        final matchedSeed = raw.seedArtist;
        if (matchedSeed == null ||
            !trackMatchesTargetArtist(t.artist, matchedSeed)) {
          continue;
        }
      } else if (hasExplicitSeeds) {
        if (explicitSeedKeys.contains(artistKey)) continue;
        if (effectiveSeeds.any((s) => trackMatchesTargetArtist(t.artist, s))) {
          continue;
        }
        if (raw.expectedArtist != null &&
            !trackMatchesTargetArtist(t.artist, raw.expectedArtist!)) {
          continue;
        }
      }

      if (query.era == DiscoveryEra.freshDrops &&
          t.releaseYear != null &&
          (nowYear - t.releaseYear!) > 1) {
        continue;
      }
      if (query.era == DiscoveryEra.deepCuts &&
          !useSelectedCatalog &&
          raw.fanCount != null &&
          raw.fanCount! > _undergroundFanCap) {
        continue;
      }

      final artistStats =
          artistKey.isEmpty ? null : await _discoveryDao.getArtistLanguageStats(t.artist);
      final verdict = DiscoveryLanguageGuard.classify(
        t,
        artistStats: artistStats,
        moodHint: moodText,
      );
      if (query.language != DiscoveryLanguage.any &&
          !DiscoveryLanguageGuard.allows(
            selected: query.language,
            verdict: verdict,
            track: t,
            artistStats: artistStats,
            moodHint: moodText,
          )) {
        continue;
      }

      var score = 1.0 + rng.nextDouble() * 0.25;
      if (raw.deezerPreviewUrl != null && raw.deezerPreviewUrl!.isNotEmpty) {
        score += 0.35;
      }
      if (raw.origin == 'deezer_album' || raw.origin == 'yt_discog') {
        score += 0.25;
      }
      if (!useSelectedCatalog &&
          boostedSeedArtists.any(
            (s) => canonicalArtistKey(s) == artistKey && artistKey.isNotEmpty,
          )) {
        score += 0.30;
      }
      final profile = solsticeProfiles[t.id];
      if (profile != null && profile.bpm > 0) {
        score += 0.12;
      }

      candidates.add(
        DiscoveryTrackCandidate(
          track: t,
          reasonTag: _formatReasonTag(
            raw: raw,
            year: t.releaseYear,
            era: query.era,
            verdict: verdict,
            selectedScope: useSelectedCatalog,
          ),
          languageVerdict: verdict,
          hopDistance: raw.hopDistance,
          seedArtist: raw.seedArtist,
          deezerPreviewUrl: raw.deezerPreviewUrl,
          fanCount: raw.fanCount,
          ageDays: raw.ageDays,
          score: score,
        ),
      );
    }

    candidates.sort((a, b) => b.score.compareTo(a.score));

    final seedCount = math.max(1, effectiveSeeds.length);
    final maxPerArtist = useSelectedCatalog
        ? (count / seedCount).ceil() + 3
        : 2;
    final spaced = _roundRobinAndCapArtists(
      candidates: candidates,
      seedArtists: hasExplicitSeeds ? effectiveSeeds : const <String>[],
      limit: count,
      maxPerArtist: maxPerArtist,
    );

    if (spaced.isNotEmpty) {
      if (fastFirstPass || lane == 0) {
        unawaited(saveDigWarmCache(spaced, query: query));
      }
      return spaced;
    }
    return const <DiscoveryTrackCandidate>[];
  }

  /// Mode A — fetches real unheard songs **BY** all selected artists (up to 3)
  /// concurrently from Deezer catalog (top + albums), YouTube Music discography,
  /// and JioSaavn.
  Future<void> _fetchSelectedArtistsCatalog({
    required List<String> seeds,
    required DiscoveryLanguage language,
    required Duration timeout,
    required List<_RawCandidate> out,
    CancelToken? cancelToken,
  }) async {
    await Future.wait(
      seeds.take(3).map((seed) async {
        if (cancelToken?.isCancelled ?? false) return;
        final tasks = <Future<void>>[
          // 1. Deezer catalog: /top?limit=25 + /albums?limit=6 -> /album/<id>/tracks?limit=12 (up to 3 albums)
          () async {
            try {
              final dzHit = await _searchDeezerArtist(
                seed,
                cancelToken: cancelToken,
              ).timeout(timeout);
              if (dzHit == null || !trackMatchesTargetArtist(dzHit.name, seed)) {
                return;
              }
              await Future.wait([
                () async {
                  final top = await _fetchDeezerArtistTopTracks(
                    dzHit.id,
                    artistName: dzHit.name,
                    seedArtist: seed,
                    expectedArtist: seed,
                    hopDistance: 0,
                    fanCount: dzHit.nbFan,
                    limit: 25,
                    cancelToken: cancelToken,
                  ).timeout(timeout);
                  out.addAll(top);
                }(),
                () async {
                  final albums = await _fetchDeezerArtistAlbums(
                    dzHit.id,
                    limit: 6,
                    cancelToken: cancelToken,
                  ).timeout(timeout);
                  await Future.wait(
                    albums.take(3).map((album) async {
                      final tracks = await _fetchDeezerAlbumTracks(
                        album.id,
                        albumTitle: album.title,
                        albumArtUrl: album.coverUrl,
                        releaseYear: album.releaseYear,
                        seedArtist: seed,
                        expectedArtist: seed,
                        limit: 12,
                        cancelToken: cancelToken,
                      ).timeout(timeout);
                      out.addAll(tracks);
                    }),
                  );
                }(),
              ]);
            } catch (_) {}
          }(),
          // 2. YouTube Music discography + studio search
          () async {
            try {
              final discog = await _innerTube
                  .fetchArtistDiscography(seed, cancelToken: cancelToken)
                  .timeout(timeout);
              for (final t in discog.tracks) {
                out.add(
                  _RawCandidate(
                    track: t,
                    hopDistance: 0,
                    seedArtist: seed,
                    expectedArtist: seed,
                    origin: 'yt_discog',
                  ),
                );
              }
            } catch (_) {}
          }(),
          () async {
            try {
              final studio = await _innerTube
                  .searchStudioAudio(
                    seed,
                    limit: 20,
                    cancelToken: cancelToken,
                  )
                  .timeout(timeout);
              for (final t in studio) {
                out.add(
                  _RawCandidate(
                    track: t,
                    hopDistance: 0,
                    seedArtist: seed,
                    expectedArtist: seed,
                    origin: 'yt',
                  ),
                );
              }
            } catch (_) {}
          }(),
          // 3. JioSaavn (for Hindi / Punjabi / Any)
          if (language == DiscoveryLanguage.hindi ||
              language == DiscoveryLanguage.punjabi ||
              language == DiscoveryLanguage.any)
            () async {
              try {
                final js = await _jioSaavn
                    .search(seed, limit: 20, cancelToken: cancelToken)
                    .timeout(timeout);
                for (final t in js) {
                  out.add(
                    _RawCandidate(
                      track: t,
                      hopDistance: 0,
                      seedArtist: seed,
                      expectedArtist: seed,
                      origin: 'jiosaavn',
                    ),
                  );
                }
              } catch (_) {}
            }(),
        ];
        await Future.wait(tasks);
      }),
    );
  }

  /// Mode B — Hop-1 direct sonic neighbors ONLY from real music graphs
  /// (Deezer `/related`, YouTube Music `fetchArtistDiscography.relatedArtists`,
  /// and optional ListenBrainz similar artists). Strictly verifies artist names.
  Future<void> _fetchHopOneSimilarNeighbors({
    required List<String> seedArtists,
    required Set<String> seedCanonical,
    required bool includeListenBrainz,
    required Duration timeout,
    required List<_RawCandidate> out,
    CancelToken? cancelToken,
  }) async {
    final seenNeighbors = Set<String>.from(seedCanonical);
    final neighbors = <({String name, String seed, int? deezerId, int? fanCount})>[];

    await Future.wait(
      seedArtists.take(3).map((seed) async {
        if (cancelToken?.isCancelled ?? false) return;
        await Future.wait([
          () async {
            try {
              final dzHit = await _searchDeezerArtist(
                seed,
                cancelToken: cancelToken,
              ).timeout(timeout);
              if (dzHit == null) return;
              final related = await _fetchDeezerRelated(
                dzHit.id,
                limit: 10,
                cancelToken: cancelToken,
              ).timeout(timeout);
              for (final rel in related) {
                final key = canonicalArtistKey(rel.name);
                if (key.isEmpty ||
                    isCompilationOrPlaylistArtist(rel.name) ||
                    !seenNeighbors.add(key)) {
                  continue;
                }
                neighbors.add((
                  name: rel.name,
                  seed: seed,
                  deezerId: rel.id,
                  fanCount: rel.nbFan,
                ));
              }
            } catch (_) {}
          }(),
          () async {
            try {
              final discog = await _innerTube
                  .fetchArtistDiscography(seed, cancelToken: cancelToken)
                  .timeout(timeout);
              for (final relName in discog.relatedArtists.take(5)) {
                final key = canonicalArtistKey(relName);
                if (key.isEmpty ||
                    isCompilationOrPlaylistArtist(relName) ||
                    !seenNeighbors.add(key)) {
                  continue;
                }
                neighbors.add((
                  name: relName,
                  seed: seed,
                  deezerId: null,
                  fanCount: null,
                ));
              }
            } catch (_) {}
          }(),
          if (includeListenBrainz)
            () async {
              try {
                final mbid = await _resolveMusicBrainzArtistId(
                  seed,
                  cancelToken: cancelToken,
                );
                if (mbid == null) return;
                final lbSim = await _fetchListenBrainzSimilarArtists(
                  mbid,
                  cancelToken: cancelToken,
                );
                for (final name in lbSim.take(4)) {
                  final key = canonicalArtistKey(name);
                  if (key.isEmpty ||
                      isCompilationOrPlaylistArtist(name) ||
                      !seenNeighbors.add(key)) {
                    continue;
                  }
                  neighbors.add((
                    name: name,
                    seed: seed,
                    deezerId: null,
                    fanCount: null,
                  ));
                }
              } catch (_) {}
            }(),
        ]);
      }),
    );

    await Future.wait(
      neighbors.take(12).map((n) async {
        if (cancelToken?.isCancelled ?? false) return;
        if (n.deezerId != null) {
          final dzTracks = await _fetchDeezerArtistTopTracks(
            n.deezerId!,
            artistName: n.name,
            seedArtist: n.seed,
            expectedArtist: n.name,
            hopDistance: 1,
            fanCount: n.fanCount,
            limit: 5,
            cancelToken: cancelToken,
          );
          out.addAll(dzTracks);
          if (dzTracks.isNotEmpty) return;
        }
        try {
          final yt = await _innerTube
              .searchStudioAudio(n.name, limit: 5, cancelToken: cancelToken)
              .timeout(timeout);
          for (final t in yt) {
            out.add(
              _RawCandidate(
                track: t,
                hopDistance: 1,
                seedArtist: n.seed,
                expectedArtist: n.name,
                fanCount: n.fanCount,
                origin: 'yt_graph',
              ),
            );
          }
        } catch (_) {}
      }),
    );
  }

  Future<List<_RawCandidate>> _fetchListenBrainzFreshReleases({
    CancelToken? cancelToken,
  }) async {
    try {
      return await _listenBrainzGate.run(() async {
        final resp = await _dio
            .get<Map<String, dynamic>>(
              'https://api.listenbrainz.org/1/explore/fresh-releases/',
              queryParameters: const <String, dynamic>{
                'days': 90,
                'sort': 'release_date',
                'past': true,
                'future': false,
              },
              cancelToken: cancelToken,
              options: Options(
                headers: const {'User-Agent': _userAgent},
                sendTimeout: _httpTimeout,
                receiveTimeout: _httpTimeout,
              ),
            )
            .timeout(_httpTimeout);

        final releases =
            ((resp.data?['payload'] as Map<String, dynamic>?)?['releases']
                as List<dynamic>?) ??
            const [];
        final now = DateTime.now();
        final out = <_RawCandidate>[];
        for (final r in releases.take(12)) {
          if (r is! Map) continue;
          final title = (r['release_name'] ?? '').toString().trim();
          final artist = (r['artist_credit_name'] ?? '').toString().trim();
          final dateStr = (r['release_date'] ?? '').toString().trim();
          if (title.isEmpty || artist.isEmpty) continue;
          final dt = DateTime.tryParse(dateStr);
          final ageDays = dt != null ? now.difference(dt).inDays : null;
          out.add(
            _RawCandidate(
              track: Track(
                id: 'lb:${canonicalTrackLookupKey(title, artist)}',
                title: title,
                artist: artist,
                durationMs: 0,
                source: 'youtube',
                sourceId: '',
                releaseYear: dt?.year,
              ),
              hopDistance: 2,
              ageDays: ageDays,
              origin: 'listenbrainz_fresh',
            ),
          );
        }
        return out;
      });
    } catch (_) {
      return const <_RawCandidate>[];
    }
  }

  Future<String?> _resolveMusicBrainzArtistId(
    String artistName, {
    CancelToken? cancelToken,
  }) async {
    try {
      return await _musicBrainzGate.run(() async {
        final resp = await _dio
            .get<Map<String, dynamic>>(
              'https://musicbrainz.org/ws/2/artist/',
              queryParameters: <String, dynamic>{
                'query': 'artist:$artistName',
                'fmt': 'json',
                'limit': 1,
              },
              cancelToken: cancelToken,
              options: Options(
                headers: const {'User-Agent': _userAgent},
                sendTimeout: _httpTimeout,
                receiveTimeout: _httpTimeout,
              ),
            )
            .timeout(_httpTimeout);
        final list = resp.data?['artists'] as List<dynamic>? ?? const [];
        if (list.isEmpty || list.first is! Map) return null;
        final id = (list.first['id'] ?? '').toString().trim();
        return id.isEmpty ? null : id;
      });
    } catch (_) {
      return null;
    }
  }

  Future<List<String>> _fetchListenBrainzSimilarArtists(
    String mbid, {
    CancelToken? cancelToken,
  }) async {
    try {
      return await _listenBrainzGate.run(() async {
        final resp = await _dio
            .get<dynamic>(
              'https://labs.api.listenbrainz.org/similar-artists/json',
              queryParameters: <String, dynamic>{'artist_mbid': mbid},
              cancelToken: cancelToken,
              options: Options(
                headers: const {'User-Agent': _userAgent},
                sendTimeout: _httpTimeout,
                receiveTimeout: _httpTimeout,
              ),
            )
            .timeout(_httpTimeout);
        final data = resp.data;
        final out = <String>[];
        if (data is List) {
          for (final item in data) {
            if (item is! Map) continue;
            final name = (item['name'] ?? '').toString().trim();
            if (name.isNotEmpty) out.add(name);
          }
        }
        return out;
      });
    } catch (_) {
      return const <String>[];
    }
  }

  Future<({int id, String name, int? nbFan})?> _searchDeezerArtist(
    String name, {
    CancelToken? cancelToken,
  }) async {
    try {
      final resp = await _dio
          .get<Map<String, dynamic>>(
            'https://api.deezer.com/search/artist',
            queryParameters: <String, dynamic>{'q': name, 'limit': 1},
            cancelToken: cancelToken,
            options: Options(
              sendTimeout: _httpTimeout,
              receiveTimeout: _httpTimeout,
            ),
          )
          .timeout(_httpTimeout);
      final list = resp.data?['data'] as List<dynamic>? ?? const [];
      if (list.isEmpty || list.first is! Map) return null;
      final a = list.first as Map;
      final id = (a['id'] as num?)?.toInt();
      if (id == null) return null;
      return (
        id: id,
        name: (a['name'] ?? name).toString(),
        nbFan: (a['nb_fan'] as num?)?.toInt(),
      );
    } catch (_) {
      return null;
    }
  }

  Future<List<({int id, String name, int? nbFan})>> _fetchDeezerRelated(
    int artistId, {
    int limit = 6,
    CancelToken? cancelToken,
  }) async {
    try {
      final resp = await _dio
          .get<Map<String, dynamic>>(
            'https://api.deezer.com/artist/$artistId/related',
            queryParameters: <String, dynamic>{'limit': limit},
            cancelToken: cancelToken,
            options: Options(
              sendTimeout: _httpTimeout,
              receiveTimeout: _httpTimeout,
            ),
          )
          .timeout(_httpTimeout);
      final list = resp.data?['data'] as List<dynamic>? ?? const [];
      final out = <({int id, String name, int? nbFan})>[];
      for (final raw in list) {
        if (raw is! Map) continue;
        final id = (raw['id'] as num?)?.toInt();
        final name = (raw['name'] ?? '').toString().trim();
        if (id == null || name.isEmpty) continue;
        out.add((id: id, name: name, nbFan: (raw['nb_fan'] as num?)?.toInt()));
      }
      return out;
    } catch (_) {
      return const [];
    }
  }

  Future<List<({int id, String title, String? coverUrl, int? releaseYear})>>
  _fetchDeezerArtistAlbums(
    int artistId, {
    int limit = 6,
    CancelToken? cancelToken,
  }) async {
    try {
      final resp = await _dio
          .get<Map<String, dynamic>>(
            'https://api.deezer.com/artist/$artistId/albums',
            queryParameters: <String, dynamic>{'limit': limit},
            cancelToken: cancelToken,
            options: Options(
              sendTimeout: _httpTimeout,
              receiveTimeout: _httpTimeout,
            ),
          )
          .timeout(_httpTimeout);
      final list = resp.data?['data'] as List<dynamic>? ?? const [];
      final out =
          <({int id, String title, String? coverUrl, int? releaseYear})>[];
      for (final raw in list) {
        if (raw is! Map) continue;
        final id = (raw['id'] as num?)?.toInt();
        final title = (raw['title'] ?? '').toString().trim();
        if (id == null || title.isEmpty) continue;
        final cover = (raw['cover_medium'] ?? raw['cover_big'] ?? '')
            .toString()
            .trim();
        final relDate = (raw['release_date'] ?? '').toString().trim();
        final yr = relDate.length >= 4 ? int.tryParse(relDate.substring(0, 4)) : null;
        out.add((
          id: id,
          title: title,
          coverUrl: cover.isEmpty ? null : cover,
          releaseYear: yr,
        ));
      }
      return out;
    } catch (_) {
      return const [];
    }
  }

  Future<List<_RawCandidate>> _fetchDeezerAlbumTracks(
    int albumId, {
    required String albumTitle,
    required String? albumArtUrl,
    required int? releaseYear,
    required String seedArtist,
    required String expectedArtist,
    int limit = 12,
    CancelToken? cancelToken,
  }) async {
    try {
      final resp = await _dio
          .get<Map<String, dynamic>>(
            'https://api.deezer.com/album/$albumId/tracks',
            queryParameters: <String, dynamic>{'limit': limit},
            cancelToken: cancelToken,
            options: Options(
              sendTimeout: _httpTimeout,
              receiveTimeout: _httpTimeout,
            ),
          )
          .timeout(_httpTimeout);
      final list = resp.data?['data'] as List<dynamic>? ?? const [];
      final out = <_RawCandidate>[];
      for (final raw in list) {
        if (raw is! Map) continue;
        final title = (raw['title'] ?? '').toString().trim();
        final id = raw['id']?.toString() ?? '';
        if (title.isEmpty || id.isEmpty) continue;
        final artistMap = raw['artist'] as Map?;
        final artistName = (artistMap?['name'] ?? seedArtist).toString().trim();
        final durSec = (raw['duration'] as num?)?.toInt() ?? 0;
        final preview = (raw['preview'] ?? '').toString().trim();
        out.add(
          _RawCandidate(
            track: Track(
              id: 'dz:$id',
              title: title,
              artist: artistName,
              album: albumTitle,
              durationMs: durSec * 1000,
              artworkUrl: albumArtUrl,
              source: 'youtube',
              sourceId: '',
              releaseYear: releaseYear,
            ),
            hopDistance: 0,
            seedArtist: seedArtist,
            expectedArtist: expectedArtist,
            deezerPreviewUrl: preview.isEmpty ? null : preview,
            origin: 'deezer_album',
          ),
        );
      }
      return out;
    } catch (_) {
      return const [];
    }
  }

  Future<List<_RawCandidate>> _fetchDeezerArtistTopTracks(
    int artistId, {
    required String artistName,
    required String seedArtist,
    required int hopDistance,
    required int? fanCount,
    String? expectedArtist,
    int limit = 5,
    CancelToken? cancelToken,
  }) async {
    try {
      final resp = await _dio
          .get<Map<String, dynamic>>(
            'https://api.deezer.com/artist/$artistId/top',
            queryParameters: <String, dynamic>{'limit': limit},
            cancelToken: cancelToken,
            options: Options(
              sendTimeout: _httpTimeout,
              receiveTimeout: _httpTimeout,
            ),
          )
          .timeout(_httpTimeout);
      final list = resp.data?['data'] as List<dynamic>? ?? const [];
      final out = <_RawCandidate>[];
      for (final raw in list) {
        if (raw is! Map) continue;
        final title = (raw['title'] ?? '').toString().trim();
        final id = raw['id']?.toString() ?? '';
        if (title.isEmpty || id.isEmpty) continue;
        final durSec = (raw['duration'] as num?)?.toInt() ?? 0;
        final preview = (raw['preview'] ?? '').toString().trim();
        final albumMap = raw['album'] as Map?;
        final art = (albumMap?['cover_medium'] ?? albumMap?['cover_big'] ?? '')
            .toString()
            .trim();
        out.add(
          _RawCandidate(
            track: Track(
              id: 'dz:$id',
              title: title,
              artist: artistName,
              album: albumMap?['title']?.toString(),
              durationMs: durSec * 1000,
              artworkUrl: art.isEmpty ? null : art,
              source: 'youtube',
              sourceId: '',
            ),
            hopDistance: hopDistance,
            seedArtist: seedArtist,
            expectedArtist: expectedArtist ?? artistName,
            fanCount: fanCount,
            deezerPreviewUrl: preview.isEmpty ? null : preview,
            origin: 'deezer',
          ),
        );
      }
      return out;
    } catch (_) {
      return const [];
    }
  }

  static String _formatReasonTag({
    required _RawCandidate raw,
    required int? year,
    required DiscoveryEra era,
    required TrackLanguageVerdict verdict,
    bool selectedScope = false,
  }) {
    if (selectedScope && raw.seedArtist != null && raw.seedArtist!.isNotEmpty) {
      return year != null
          ? '$year · Unheard by ${raw.seedArtist}'
          : 'Unheard by ${raw.seedArtist}';
    }
    final parts = <String>[];
    if (raw.seedArtist != null && raw.seedArtist!.isNotEmpty) {
      parts.add('Similar to ${raw.seedArtist}');
    } else if (era == DiscoveryEra.deepCuts && year != null) {
      parts.add('$year deep cut');
    } else if (verdict.languageClass == TrackLanguageClass.hinglish) {
      parts.add('Hinglish pick');
    }
    if (raw.ageDays != null && raw.ageDays! >= 0 && raw.ageDays! <= 90) {
      parts.add('${raw.ageDays} days old');
    } else if (year != null && parts.isEmpty) {
      parts.add('$year release');
    }
    if (parts.isEmpty) {
      parts.add('Fresh pick');
    }
    parts.add('Never played');
    return parts.take(2).join(' · ');
  }
}

class _RawCandidate {
  const _RawCandidate({
    required this.track,
    required this.hopDistance,
    required this.origin,
    this.seedArtist,
    this.expectedArtist,
    this.fanCount,
    this.ageDays,
    this.deezerPreviewUrl,
  });

  final Track track;
  final int hopDistance;
  final String origin;
  final String? seedArtist;
  final String? expectedArtist;
  final int? fanCount;
  final int? ageDays;
  final String? deezerPreviewUrl;
}
