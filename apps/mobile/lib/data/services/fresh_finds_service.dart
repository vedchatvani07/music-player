import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:dio/dio.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../core/recommendations/clean_track_filter.dart';
import '../../core/recommendations/recommendation_engine.dart';
import '../../core/social/collab_blend_service.dart';
import '../../core/utils/track_normalization.dart';
import '../db/daos/downloads_dao.dart';
import '../db/daos/library_dao.dart';
import '../lyrics/lyrics_normalizer.dart';
import '../models/track.dart';
import '../providers/innertube_provider.dart';
import '../providers/jiosaavn_provider.dart';

enum FreshFindsGenre {
  mix('Mix'),
  indie('Indie'),
  pop('Pop'),
  hipHop('Hip-Hop'),
  dhh('DHH'),
  rnb('R&B'),
  sad('Sad'),
  rock('Rock'),
  jazz('Jazz'),
  old('Old');

  const FreshFindsGenre(this.label);
  final String label;
}

class FreshFindsLanguageRegion {
  const FreshFindsLanguageRegion({
    required this.language,
    required this.gl,
    required this.hl,
    required this.useJioSaavn,
  });

  final String language;
  final String gl;
  final String hl;
  final bool useJioSaavn;
}

class FreshFindsHardExclusions {
  FreshFindsHardExclusions({
    required this.hardIds,
    required this.hardFingerprints,
    required this.frequentHistoryIds,
    required this.frequentHistoryFingerprints,
  });

  final Set<String> hardIds;
  final Set<String> hardFingerprints;
  final Set<String> frequentHistoryIds;
  final Set<String> frequentHistoryFingerprints;

  bool isHardExcluded(Track track) {
    final cleanId = track.id.trim();
    final cleanSrc = track.sourceId.trim();
    if (cleanId.isNotEmpty && hardIds.contains(cleanId)) return true;
    if (cleanSrc.isNotEmpty && hardIds.contains(cleanSrc)) return true;
    final strippedId =
        cleanId.contains(':') ? cleanId.split(':').last.trim() : cleanId;
    if (strippedId.isNotEmpty && hardIds.contains(strippedId)) return true;
    final fp = FreshFindsService.normalizeFingerprint(
      track.title,
      track.artist,
    );
    if (fp.isNotEmpty && hardFingerprints.contains(fp)) return true;
    return false;
  }

  bool isFrequentlyPlayed(Track track) {
    final cleanId = track.id.trim();
    final cleanSrc = track.sourceId.trim();
    if (cleanId.isNotEmpty && frequentHistoryIds.contains(cleanId)) return true;
    if (cleanSrc.isNotEmpty && frequentHistoryIds.contains(cleanSrc)) {
      return true;
    }
    final fp = FreshFindsService.normalizeFingerprint(
      track.title,
      track.artist,
    );
    if (fp.isNotEmpty && frequentHistoryFingerprints.contains(fp)) {
      return true;
    }
    return false;
  }
}

class FreshFindsStateResult {
  const FreshFindsStateResult({
    required this.tracks,
    required this.onboardingLanguages,
    required this.languagePills,
    required this.activeLanguage,
    required this.availableGenres,
    required this.activeGenre,
  });

  final List<Track> tracks;
  final List<String> onboardingLanguages;
  final List<String> languagePills;
  final String activeLanguage;
  final List<FreshFindsGenre> availableGenres;
  final FreshFindsGenre activeGenre;
}

/// Complete local Fresh Finds discovery engine driven strictly by onboarding
/// languages, context-aware genres, strict regional provider routing, bulletproof
/// library hard exclusions, and a 60-track persistent shown ring buffer.
class FreshFindsService {
  FreshFindsService({
    required this._libraryDao,
    required this._downloadsDao,
    this._engine,
    required this._innerTube,
    this._jioSaavn,
    Future<SharedPreferences> Function()? sharedPreferencesFactory,
    DateTime Function()? clock,
    math.Random? random,
  }) : _prefsFactory =
           sharedPreferencesFactory ?? SharedPreferences.getInstance,
       _clock = clock ?? DateTime.now,
       _random = random ?? math.Random();

  static const int minDurationMs = 105 * 1000;
  static const int maxDurationMs = 480 * 1000;
  static const int ringBufferCapacity = 60;
  static const Duration cacheTtl = Duration(hours: 4);
  static const String _ringPrefsKey = 'fresh_finds_shown_ring_v3';

  static const Set<String> indianLanguages = <String>{
    'hindi',
    'punjabi',
    'tamil',
    'telugu',
    'gujarati',
    'marathi',
    'bengali',
    'kannada',
    'malayalam',
    'bhojpuri',
    'rajasthani',
    'haryanvi',
    'urdu',
    'indian',
  };

  static final RegExp _indicScriptRegex = RegExp(
    r'[\u0900-\u0D7F]',
  );
  static final RegExp _latinIndianKeywordsRegex = RegExp(
    r'\b(?:bollywood|punjabi|desihop|dhh|filmi|bhangra|t-series|saregama|zee\s*music|tips\s*official)\b',
    caseSensitive: false,
  );
  static final RegExp _freshJunkRegex = RegExp(
    r'\b(?:slowed|reverb|8d|16d|remix|mashup|lofi|lo-fi|cover|nightcore|sped\s*up|karaoke|ringtone|jukebox|1\s*hour|live\s+at|unplugged|full\s+video|teaser|trailer)\b',
    caseSensitive: false,
  );

  final LibraryDao _libraryDao;
  final DownloadsDao _downloadsDao;
  final RecommendationEngine? _engine;
  final InnerTubeProvider _innerTube;
  final JioSaavnProvider? _jioSaavn;
  final Future<SharedPreferences> Function() _prefsFactory;
  final DateTime Function() _clock;
  final math.Random _random;

  final Set<String> _liveExcludedIds = <String>{};
  final Set<String> _liveExcludedFingerprints = <String>{};
  final Map<String, ({int ts, List<Track> tracks})> _memoryCache =
      <String, ({int ts, List<Track> tracks})>{};
  int _refreshCursor = 0;
  int _lastObservedRefreshNonce = 0;

  void invalidateMemoryCache() => _memoryCache.clear();

  /// Canonical cross-provider fingerprint: normalized clean title alnum + '|' +
  /// normalized primary artist alnum. Catches cross-provider duplicates (e.g.
  /// JioSaavn `js:123` vs YouTube `yt:abc` for the exact same song).
  static String normalizeFingerprint(String title, String artist) {
    final cleanTitle = LyricsNormalizer.normalizeLookupTitle(title)
        .toLowerCase()
        .replaceAll(
          RegExp(r'[^\p{L}\p{N}]+', unicode: true),
          '',
        )
        .trim();
    final primaryArtist = normalizePrimaryArtist(artist)
        .toLowerCase()
        .replaceAll(
          RegExp(r'[^\p{L}\p{N}]+', unicode: true),
          '',
        )
        .trim();
    if (cleanTitle.isEmpty && primaryArtist.isEmpty) return '';
    return '$cleanTitle|$primaryArtist';
  }

  static bool isIndianLanguage(String language) =>
      indianLanguages.contains(language.trim().toLowerCase());

  static String normalizeLanguageName(String raw) {
    final clean = raw.trim();
    if (clean.isEmpty) return '';
    final lower = clean.toLowerCase();
    return switch (lower) {
      'english' || 'en' => 'English',
      'hindi' || 'hi' => 'Hindi',
      'punjabi' || 'pa' => 'Punjabi',
      'gujarati' || 'gu' => 'Gujarati',
      'tamil' || 'ta' => 'Tamil',
      'telugu' || 'te' => 'Telugu',
      'marathi' || 'mr' => 'Marathi',
      'bengali' || 'bn' => 'Bengali',
      'kannada' || 'kn' => 'Kannada',
      'malayalam' || 'ml' => 'Malayalam',
      'spanish' || 'es' => 'Spanish',
      'korean' || 'ko' => 'Korean',
      'japanese' || 'ja' => 'Japanese',
      'french' || 'fr' => 'French',
      'german' || 'de' => 'German',
      _ => '${clean[0].toUpperCase()}${clean.substring(1)}',
    };
  }

  static FreshFindsLanguageRegion regionForLanguage(String language) {
    final norm = normalizeLanguageName(language);
    if (norm == 'English') {
      return const FreshFindsLanguageRegion(
        language: 'English',
        gl: 'US',
        hl: 'en',
        useJioSaavn: false,
      );
    }
    if (isIndianLanguage(norm)) {
      return FreshFindsLanguageRegion(
        language: norm,
        gl: 'IN',
        hl: 'en',
        useJioSaavn: true,
      );
    }
    return switch (norm.toLowerCase()) {
      'spanish' => const FreshFindsLanguageRegion(
        language: 'Spanish',
        gl: 'ES',
        hl: 'es',
        useJioSaavn: false,
      ),
      'korean' => const FreshFindsLanguageRegion(
        language: 'Korean',
        gl: 'KR',
        hl: 'ko',
        useJioSaavn: false,
      ),
      'japanese' => const FreshFindsLanguageRegion(
        language: 'Japanese',
        gl: 'JP',
        hl: 'ja',
        useJioSaavn: false,
      ),
      'french' => const FreshFindsLanguageRegion(
        language: 'French',
        gl: 'FR',
        hl: 'fr',
        useJioSaavn: false,
      ),
      'german' => const FreshFindsLanguageRegion(
        language: 'German',
        gl: 'DE',
        hl: 'de',
        useJioSaavn: false,
      ),
      _ => FreshFindsLanguageRegion(
        language: norm.isEmpty ? 'English' : norm,
        gl: 'US',
        hl: 'en',
        useJioSaavn: false,
      ),
    };
  }

  /// Builds language filter pills dynamically:
  /// - 2+ languages => `['All', ...languages]`
  /// - 1 language  => `[languages.first]` (no `'All'`)
  static List<String> buildLanguagePills(List<String> onboardingLanguages) {
    final unique = <String>[];
    final seen = <String>{};
    for (final raw in onboardingLanguages) {
      final norm = normalizeLanguageName(raw);
      if (norm.isNotEmpty && seen.add(norm.toLowerCase())) {
        unique.add(norm);
      }
    }
    if (unique.isEmpty) {
      return const <String>['English'];
    }
    if (unique.length == 1) {
      return unique;
    }
    return <String>['All', ...unique];
  }

  /// Builds context-aware genre pills based on active language pill & full onboarding list.
  static List<FreshFindsGenre> genresForSelection({
    required String activeLanguage,
    required List<String> onboardingLanguages,
  }) {
    final showDhh = activeLanguage == 'All'
        ? onboardingLanguages.any(isIndianLanguage)
        : isIndianLanguage(activeLanguage);
    return FreshFindsGenre.values
        .where((g) => g != FreshFindsGenre.dhh || showDhh)
        .toList(growable: false);
  }

  static final Set<String> _knownIndianCatalogArtists = <String>{
    for (final entry in OnboardingTasteCatalog.artistsByLanguage.entries)
      if (isIndianLanguage(entry.key))
        for (final artist in entry.value) canonicalArtistKey(artist.name),
  };

  /// Rejects regional leaks under English mode (Indic scripts, JioSaavn, or
  /// Bollywood/South-Asian artist/label signals).
  static bool matchesLanguageConstraint(Track track, String targetLanguage) {
    if (targetLanguage == 'All') return true;
    final norm = normalizeLanguageName(targetLanguage);
    if (norm == 'English') {
      if (track.source.toLowerCase() == 'jiosaavn') return false;
      if (_indicScriptRegex.hasMatch(track.title) ||
          _indicScriptRegex.hasMatch(track.artist)) {
        return false;
      }
      if (_latinIndianKeywordsRegex.hasMatch(track.title) ||
          _latinIndianKeywordsRegex.hasMatch(track.artist)) {
        return false;
      }
      final artistKey = canonicalArtistKey(track.artist);
      if (artistKey.isNotEmpty && _knownIndianCatalogArtists.contains(artistKey)) {
        return false;
      }
    }
    return true;
  }

  static bool isStudioEligible(Track track) {
    if (track.durationMs > 0 &&
        (track.durationMs < minDurationMs || track.durationMs > maxDurationMs)) {
      return false;
    }
    if (_freshJunkRegex.hasMatch(track.title)) return false;
    return CleanTrackFilter.isCleanOriginal(track);
  }

  /// Records immediate local exclusion when user hearts or adds a track to any
  /// playlist so live Home rendering hides it instantaneously.
  void recordLiveExclusion(Track track) {
    if (track.id.trim().isNotEmpty) _liveExcludedIds.add(track.id.trim());
    if (track.sourceId.trim().isNotEmpty) {
      _liveExcludedIds.add(track.sourceId.trim());
    }
    final fp = normalizeFingerprint(track.title, track.artist);
    if (fp.isNotEmpty) _liveExcludedFingerprints.add(fp);
  }

  Future<List<String>> resolveOnboardingLanguages() async {
    final profile = _engine != null
        ? await _engine.getTasteProfile()
        : const UserTasteProfile();
    final unique = <String>[];
    final seen = <String>{};
    for (final lang in profile.languages) {
      final norm = normalizeLanguageName(lang);
      if (norm.isNotEmpty && seen.add(norm.toLowerCase())) {
        unique.add(norm);
      }
    }
    if (unique.isNotEmpty) return unique;

    // Infer softly from history / favorites / artist catalog.
    final favorites = await _libraryDao.getFavoritesList();
    final recentHistory = await _libraryDao.watchRecentHistory(limit: 40).first;
    final sample = [...favorites, ...recentHistory];
    for (final track in sample) {
      final artistKey = canonicalArtistKey(track.artist);
      for (final entry in OnboardingTasteCatalog.artistsByLanguage.entries) {
        if (entry.value.any((a) => canonicalArtistKey(a.name) == artistKey)) {
          final norm = normalizeLanguageName(entry.key);
          if (norm.isNotEmpty && seen.add(norm.toLowerCase())) {
            unique.add(norm);
          }
        }
      }
    }
    if (unique.isNotEmpty) return unique;
    return const <String>['English'];
  }

  Future<FreshFindsHardExclusions> buildHardExclusions({
    List<CollabPlaylistDetails> activeCollabs = const <CollabPlaylistDetails>[],
  }) async {
    final hardIds = <String>{..._liveExcludedIds};
    final hardFingerprints = <String>{..._liveExcludedFingerprints};

    void addHard(Track t) {
      if (t.id.trim().isNotEmpty) hardIds.add(t.id.trim());
      if (t.sourceId.trim().isNotEmpty) hardIds.add(t.sourceId.trim());
      final stripped = t.id.contains(':') ? t.id.split(':').last.trim() : t.id.trim();
      if (stripped.isNotEmpty) hardIds.add(stripped);
      final fp = normalizeFingerprint(t.title, t.artist);
      if (fp.isNotEmpty) hardFingerprints.add(fp);
    }

    // 1. Favorites
    final favs = await _libraryDao.getFavoritesList();
    for (final t in favs) {
      addHard(t);
    }

    // 2. All personal playlist tracks + active collab tracks
    final plTracks = await _libraryDao.getAllPlaylistTracks();
    for (final t in plTracks) {
      addHard(t);
    }
    for (final c in activeCollabs) {
      for (final item in c.tracks) {
        addHard(item.track);
      }
    }

    // 3. All Downloads (both metadata + track rows)
    final dlItems = await _downloadsDao.getAllDownloads();
    for (final d in dlItems) {
      if (d.trackId.trim().isNotEmpty) {
        hardIds.add(d.trackId.trim());
        if (d.trackId.contains(':')) {
          hardIds.add(d.trackId.split(':').last.trim());
        }
      }
    }
    try {
      final dlTrackRows = await _libraryDao.attachedDatabase
          .customSelect(
            'SELECT t.* FROM downloads d INNER JOIN tracks t ON t.id = d.track_id',
          )
          .get();
      for (final row in dlTrackRows) {
        final title = row.readNullable<String>('title') ?? '';
        final artist = row.readNullable<String>('artist') ?? '';
        final srcId = row.readNullable<String>('source_id') ?? '';
        if (srcId.trim().isNotEmpty) hardIds.add(srcId.trim());
        final fp = normalizeFingerprint(title, artist);
        if (fp.isNotEmpty) hardFingerprints.add(fp);
      }
    } catch (_) {}

    // 4. Frequent history (>= 2 plays)
    final freqIds = <String>{};
    final freqFps = <String>{};
    try {
      final histRows = await _libraryDao.attachedDatabase
          .customSelect(
            'SELECT t.id, t.source_id, t.title, t.artist, COUNT(h.id) AS c '
            'FROM history h INNER JOIN tracks t ON t.id = h.track_id '
            'GROUP BY h.track_id HAVING c >= 2',
          )
          .get();
      for (final row in histRows) {
        final id = row.readNullable<String>('id') ?? '';
        final srcId = row.readNullable<String>('source_id') ?? '';
        final title = row.readNullable<String>('title') ?? '';
        final artist = row.readNullable<String>('artist') ?? '';
        if (id.trim().isNotEmpty) freqIds.add(id.trim());
        if (srcId.trim().isNotEmpty) freqIds.add(srcId.trim());
        final fp = normalizeFingerprint(title, artist);
        if (fp.isNotEmpty) freqFps.add(fp);
      }
    } catch (_) {}

    return FreshFindsHardExclusions(
      hardIds: hardIds,
      hardFingerprints: hardFingerprints,
      frequentHistoryIds: freqIds,
      frequentHistoryFingerprints: freqFps,
    );
  }

  /// Synchronously prunes any tracks that were hearted, added to a playlist, or
  /// downloaded after the cached snapshot was built.
  List<Track> applyExclusions(
    List<Track> candidates,
    FreshFindsHardExclusions exclusions,
  ) {
    return candidates
        .where((t) => !exclusions.isHardExcluded(t))
        .toList(growable: false);
  }

  Future<FreshFindsStateResult> loadFreshFinds({
    String? requestedLanguage,
    FreshFindsGenre requestedGenre = FreshFindsGenre.mix,
    bool forceRefresh = false,
    int? refreshNonce,
    List<CollabPlaylistDetails> activeCollabs = const <CollabPlaylistDetails>[],
    CancelToken? cancelToken,
  }) async {
    var effectiveForceRefresh = forceRefresh;
    if (refreshNonce != null && refreshNonce != _lastObservedRefreshNonce) {
      _lastObservedRefreshNonce = refreshNonce;
      effectiveForceRefresh = true;
    }

    final onboardingLangs = await resolveOnboardingLanguages();
    final languagePills = buildLanguagePills(onboardingLangs);

    var activeLanguage = (requestedLanguage != null &&
            languagePills.contains(requestedLanguage))
        ? requestedLanguage
        : languagePills.first;

    final availableGenres = genresForSelection(
      activeLanguage: activeLanguage,
      onboardingLanguages: onboardingLangs,
    );
    final activeGenre = availableGenres.contains(requestedGenre)
        ? requestedGenre
        : FreshFindsGenre.mix;

    final exclusions = await buildHardExclusions(activeCollabs: activeCollabs);
    final prefs = await _safePrefs();
    final cacheKey =
        'fresh_finds_v3_${activeLanguage.toLowerCase()}_${activeGenre.name}';

    if (!effectiveForceRefresh) {
      final memEntry = _memoryCache[cacheKey];
      final nowMs = _clock().millisecondsSinceEpoch;
      final cached = (memEntry != null &&
              nowMs - memEntry.ts <= cacheTtl.inMilliseconds)
          ? memEntry.tracks
          : (prefs != null ? _readCachedList(prefs, cacheKey) : null);
      if (cached != null && cached.isNotEmpty) {
        final pruned = cached
            .where((t) => !exclusions.isHardExcluded(t))
            .where(
              (t) =>
                  activeLanguage == 'All' ||
                  matchesLanguageConstraint(t, activeLanguage),
            )
            .toList(growable: false);
        _memoryCache[cacheKey] = (ts: nowMs, tracks: pruned);
        if (pruned.length >= 6) {
          return FreshFindsStateResult(
            tracks: pruned,
            onboardingLanguages: onboardingLangs,
            languagePills: languagePills,
            activeLanguage: activeLanguage,
            availableGenres: availableGenres,
            activeGenre: activeGenre,
          );
        }
      }
    }

    if (effectiveForceRefresh) {
      _refreshCursor++;
    }

    final tasteProfile = _engine != null
        ? await _engine.getTasteProfile()
        : const UserTasteProfile();
    final favorites = await _libraryDao.getFavoritesList();
    final ringSeen = _readRingBuffer(prefs);

    final targetLanguages = activeLanguage == 'All'
        ? _orderedLanguagesForAll(onboardingLangs)
        : <String>[activeLanguage];

    final bucketsByLanguage = <String, List<Track>>{};
    await Future.wait(
      targetLanguages.map((lang) async {
        if (cancelToken?.isCancelled ?? false) return;
        bucketsByLanguage[lang] = await _fetchLanguageBucket(
          language: lang,
          genre: activeGenre,
          tasteProfile: tasteProfile,
          favorites: favorites,
          exclusions: exclusions,
          ringSeen: ringSeen,
          forceRefresh: effectiveForceRefresh,
          cancelToken: cancelToken,
        );
      }),
    );

    final assembled = _mergeAndBalanceBuckets(
      targetLanguages: targetLanguages,
      bucketsByLanguage: bucketsByLanguage,
      exclusions: exclusions,
      ringSeen: ringSeen,
      limit: 12,
    );

    if (assembled.isNotEmpty) {
      _memoryCache[cacheKey] = (
        ts: _clock().millisecondsSinceEpoch,
        tracks: assembled,
      );
      if (prefs != null) {
        await _writeCachedList(prefs, cacheKey, assembled);
        await _appendRingBuffer(prefs, ringSeen, assembled);
      }
    }

    return FreshFindsStateResult(
      tracks: assembled,
      onboardingLanguages: onboardingLangs,
      languagePills: languagePills,
      activeLanguage: activeLanguage,
      availableGenres: availableGenres,
      activeGenre: activeGenre,
    );
  }

  List<String> _orderedLanguagesForAll(List<String> onboardingLangs) {
    final copy = List<String>.from(onboardingLangs);
    copy.sort((a, b) {
      if (a == 'English' && b != 'English') return -1;
      if (b == 'English' && a != 'English') return 1;
      return 0;
    });
    return copy;
  }

  Future<List<Track>> _fetchLanguageBucket({
    required String language,
    required FreshFindsGenre genre,
    required UserTasteProfile tasteProfile,
    required List<Track> favorites,
    required FreshFindsHardExclusions exclusions,
    required List<String> ringSeen,
    required bool forceRefresh,
    CancelToken? cancelToken,
  }) async {
    final region = regionForLanguage(language);
    final seedArtist = _pickSeedArtistForLanguage(
      language: language,
      tasteProfile: tasteProfile,
      favorites: favorites,
    );

    final queries = _buildTwoSourceQueries(
      language: language,
      genre: genre,
      seedArtist: seedArtist,
      cursor: _refreshCursor,
    );

    final collected = <Track>[];
    final futures = <Future<void>>[];

    for (final query in queries) {
      if (cancelToken?.isCancelled ?? false) break;
      futures.add(() async {
        final localToken = CancelToken();
        final timer = Timer(const Duration(seconds: 4), () {
          if (!localToken.isCancelled) localToken.cancel('FreshFinds query timeout');
        });
        cancelToken?.whenCancel.then((_) {
          if (!localToken.isCancelled) localToken.cancel('Parent cancelled');
        });
        try {
          final ytTracks = await _innerTube.searchStudioAudioRegional(
            query,
            limit: 12,
            gl: region.gl,
            hl: region.hl,
            cancelToken: localToken,
          );
          collected.addAll(ytTracks);
        } catch (_) {
        } finally {
          timer.cancel();
        }
      }());
    }

    if (region.useJioSaavn && _jioSaavn != null) {
      final jioQuery = _curatedTemplatesFor(language, genre).first;
      futures.add(() async {
        final localToken = CancelToken();
        final timer = Timer(const Duration(seconds: 4), () {
          if (!localToken.isCancelled) localToken.cancel('FreshFinds jiosaavn timeout');
        });
        cancelToken?.whenCancel.then((_) {
          if (!localToken.isCancelled) localToken.cancel('Parent cancelled');
        });
        try {
          final jioTracks = await _jioSaavn.search(
            jioQuery,
            limit: 10,
            cancelToken: localToken,
          );
          collected.addAll(jioTracks);
        } catch (_) {
        } finally {
          timer.cancel();
        }
      }());
    }

    await Future.wait(futures);

    final clean = <Track>[];
    for (final raw in collected) {
      if (!matchesLanguageConstraint(raw, language)) continue;
      if (!isStudioEligible(raw)) continue;
      if (exclusions.isHardExcluded(raw)) continue;
      clean.add(raw);
    }

    if (forceRefresh && clean.length > 1) {
      clean.shuffle(_random);
    }
    return clean;
  }

  String? _pickSeedArtistForLanguage({
    required String language,
    required UserTasteProfile tasteProfile,
    required List<Track> favorites,
  }) {
    final isTargetIndian = isIndianLanguage(language);
    final candidates = <String>[
      ...tasteProfile.seedArtists,
      for (final f in favorites) cleanDisplayArtistName(f.artist),
    ].where((a) => a.trim().isNotEmpty).toList(growable: false);

    final matching = candidates.where((artist) {
      final key = canonicalArtistKey(artist);
      final isKnownIndian = _knownIndianCatalogArtists.contains(key);
      if (language == 'English') {
        return !isKnownIndian;
      }
      if (isTargetIndian) {
        return isKnownIndian ||
            (OnboardingTasteCatalog.artistsByLanguage[language]?.any(
                  (a) => canonicalArtistKey(a.name) == key,
                ) ??
                false);
      }
      return true;
    }).toList(growable: false);

    if (matching.isNotEmpty) {
      return matching[(_refreshCursor) % matching.length];
    }
    final catalog = OnboardingTasteCatalog.artistsByLanguage[language];
    if (catalog != null && catalog.isNotEmpty) {
      return catalog[(_refreshCursor) % catalog.length].name;
    }
    return null;
  }

  List<String> _buildTwoSourceQueries({
    required String language,
    required FreshFindsGenre genre,
    String? seedArtist,
    required int cursor,
  }) {
    final out = <String>[];

    // Source B: Curated rotating query templates (Language + Genre)
    final templates = _curatedTemplatesFor(language, genre);
    if (templates.isNotEmpty) {
      out.add(templates[cursor % templates.length]);
      if (templates.length > 1) {
        out.add(templates[(cursor + 1) % templates.length]);
      }
    }

    // Source A: Taste-adjacent deep cuts when Mix or compatible artist exists
    if (seedArtist != null && seedArtist.trim().isNotEmpty) {
      final deepTemplates = genre == FreshFindsGenre.mix
          ? <String>[
              '$seedArtist deep cuts',
              'artists similar to $seedArtist hidden gems',
            ]
          : <String>[
              '$seedArtist ${genre.label} songs',
              'underrated ${genre.label} songs like $seedArtist',
            ];
      out.add(deepTemplates[cursor % deepTemplates.length]);
    }

    return out.toSet().take(3).toList(growable: false);
  }

  static List<String> _curatedTemplatesFor(
    String language,
    FreshFindsGenre genre,
  ) {
    final lang = normalizeLanguageName(language);
    if (lang == 'English') {
      return switch (genre) {
        FreshFindsGenre.mix => const [
          'fresh indie pop alternative songs 2024 2025',
          'underrated electronic synth pop gems',
          'modern alternative rock indie hits',
        ],
        FreshFindsGenre.indie => const [
          'indie pop bedroom indie discovery songs',
          'new indie rock shoegaze artists 2025',
        ],
        FreshFindsGenre.pop => const [
          'fresh alt pop synth pop new music',
          'rising pop artists underrated songs',
        ],
        FreshFindsGenre.hipHop => const [
          'modern melodic hip hop rap new releases',
          'alternative hip hop underground rap 2025',
        ],
        FreshFindsGenre.dhh => const [
          'modern melodic hip hop rap new releases',
        ],
        FreshFindsGenre.rnb => const [
          'alternative r&b neo soul modern tracks',
          'smooth rnb late night discovery songs',
        ],
        FreshFindsGenre.sad => const [
          'melancholic indie folk acoustic sad songs',
          'emotional alt pop ballad new music',
        ],
        FreshFindsGenre.rock => const [
          'modern indie rock post punk new releases',
          'alt rock garage rock hidden gems',
        ],
        FreshFindsGenre.jazz => const [
          'nu jazz neo soul instrumental grooves',
          'modern jazz fusion saxophone chill tracks',
        ],
        FreshFindsGenre.old => const [
          'classic rock soul 70s 80s deep cuts',
          '90s alternative r&b timeless classics',
        ],
      };
    }

    if (lang == 'Hindi') {
      return switch (genre) {
        FreshFindsGenre.mix => const [
          'fresh indie hindi songs underrated 2025',
          'new bollywood soulful melodies 2024 2025',
        ],
        FreshFindsGenre.indie => const [
          'indian indie hindi folk acoustic discovery',
          'prateek kuhad anuv jain style indie hindi',
        ],
        FreshFindsGenre.pop => const [
          'fresh hindi pop upbeat songs 2025',
          'new indian pop singles',
        ],
        FreshFindsGenre.hipHop => const [
          'desi hip hop rap new tracks 2025',
          'indian hip hop seedhe maut raftaar style',
        ],
        FreshFindsGenre.dhh => const [
          'desi hip hop dhh krishna divine seedhe maut',
          'indian underground rap dhh 2025',
        ],
        FreshFindsGenre.rnb => const [
          'hindi r&b soul chill modern songs',
          'indian rnb late night tracks',
        ],
        FreshFindsGenre.sad => const [
          'soulful sad hindi acoustic heartbreak songs',
          'emotional hindi indie ballads',
        ],
        FreshFindsGenre.rock => const [
          'hindi indie rock band songs local train',
          'indian alternative rock hindi music',
        ],
        FreshFindsGenre.jazz => const [
          'indian jazz fusion hindi acoustic chill',
          'hindi sufi jazz modern fusion',
        ],
        FreshFindsGenre.old => const [
          '90s hindi evergreen classics kumar sanu',
          'retro 80s 90s bollywood timeless songs',
        ],
      };
    }

    if (lang == 'Punjabi') {
      return switch (genre) {
        FreshFindsGenre.mix => const [
          'fresh punjabi chill urban pop 2025',
          'new punjabi r&b trap songs',
        ],
        FreshFindsGenre.indie => const [
          'punjabi indie acoustic chill tracks',
          'independent punjabi folk modern songs',
        ],
        FreshFindsGenre.pop => const [
          'new punjabi pop hits 2025',
          'modern punjabi urban pop',
        ],
        FreshFindsGenre.hipHop => const [
          'punjabi hip hop rap 2025',
          'modern punjabi trap drill songs',
        ],
        FreshFindsGenre.dhh => const [
          'punjabi dhh desi hip hop prabh deep sikander',
          'punjabi underground rap dhh tracks',
        ],
        FreshFindsGenre.rnb => const [
          'punjabi r&b chill vibe songs',
          'smooth punjabi late night tracks',
        ],
        FreshFindsGenre.sad => const [
          'punjabi sad soulful songs acoustic',
          'emotional punjabi heartbreak tracks',
        ],
        FreshFindsGenre.rock => const [
          'punjabi folk rock alternative songs',
        ],
        FreshFindsGenre.jazz => const [
          'punjabi chill fusion instrumental',
        ],
        FreshFindsGenre.old => const [
          'classic 90s 2000s punjabi evergreen hits',
        ],
      };
    }

    // Generic template for other regional Indian / global languages
    return switch (genre) {
      FreshFindsGenre.mix => <String>[
        'fresh $lang indie pop songs 2025',
        'new underrated $lang music discovery',
      ],
      FreshFindsGenre.dhh => <String>[
        '$lang desi hip hop rap songs',
      ],
      FreshFindsGenre.old => <String>[
        'classic timeless $lang evergreen songs',
      ],
      _ => <String>[
        'fresh $lang ${genre.label} songs',
        'new $lang ${genre.label} music 2025',
      ],
    };
  }

  List<Track> _mergeAndBalanceBuckets({
    required List<String> targetLanguages,
    required Map<String, List<Track>> bucketsByLanguage,
    required FreshFindsHardExclusions exclusions,
    required List<String> ringSeen,
    required int limit,
  }) {
    final ringSet = ringSeen.toSet();
    final seenFingerprints = <String>{};
    final artistCounts = <String, int>{};
    final out = <Track>[];

    bool tryAdd(Track track, {required bool allowHistoryRepeat, required bool allowRingRepeat}) {
      if (exclusions.isHardExcluded(track)) return false;
      if (!allowHistoryRepeat && exclusions.isFrequentlyPlayed(track)) {
        return false;
      }
      final fp = normalizeFingerprint(track.title, track.artist);
      if (fp.isNotEmpty && ringSet.contains(fp) && !allowRingRepeat) {
        return false;
      }
      if (ringSet.contains(track.id) && !allowRingRepeat) {
        return false;
      }
      if (fp.isNotEmpty && !seenFingerprints.add(fp)) return false;
      final artistKey = normalizePrimaryArtist(track.artist);
      if (artistKey.isNotEmpty && (artistCounts[artistKey] ?? 0) >= 1) {
        return false;
      }
      if (artistKey.isNotEmpty) {
        artistCounts[artistKey] = 1;
      }
      out.add(track);
      return true;
    }

    // Balanced multi-language quotas
    final quotas = <String, int>{};
    if (targetLanguages.length == 1) {
      quotas[targetLanguages.first] = limit;
    } else if (targetLanguages.contains('English') &&
        targetLanguages.length == 2) {
      quotas['English'] = (limit * 0.5).ceil();
      final other = targetLanguages.firstWhere((l) => l != 'English');
      quotas[other] = limit - quotas['English']!;
    } else {
      final base = (limit / targetLanguages.length).floor();
      var rem = limit - (base * targetLanguages.length);
      for (final lang in targetLanguages) {
        quotas[lang] = base + (rem > 0 ? 1 : 0);
        if (rem > 0) rem--;
      }
    }

    // Pass 1: Strict unseen + not frequent history
    for (final lang in targetLanguages) {
      final quota = quotas[lang] ?? 4;
      final bucket = bucketsByLanguage[lang] ?? const <Track>[];
      var added = 0;
      for (final track in bucket) {
        if (out.length >= limit || added >= quota) break;
        if (tryAdd(track, allowHistoryRepeat: false, allowRingRepeat: false)) {
          added++;
        }
      }
    }

    // Pass 2: Top up round-robin from remaining unseen tracks across languages
    if (out.length < limit) {
      final indices = {for (final lang in targetLanguages) lang: 0};
      var progress = true;
      while (out.length < limit && progress) {
        progress = false;
        for (final lang in targetLanguages) {
          if (out.length >= limit) break;
          final bucket = bucketsByLanguage[lang] ?? const <Track>[];
          var idx = indices[lang] ?? 0;
          while (idx < bucket.length) {
            final t = bucket[idx++];
            if (tryAdd(t, allowHistoryRepeat: false, allowRingRepeat: false)) {
              progress = true;
              break;
            }
          }
          indices[lang] = idx;
        }
      }
    }

    // Pass 3: If fewer than 6 unseen tracks remain, allow ring buffer / history >= 2
    // fallback (NEVER relaxing Favorites, Playlists, or Downloads!).
    if (out.length < 6) {
      for (final lang in targetLanguages) {
        for (final track in (bucketsByLanguage[lang] ?? const <Track>[])) {
          if (out.length >= limit) break;
          tryAdd(track, allowHistoryRepeat: true, allowRingRepeat: true);
        }
      }
    }

    return out;
  }

  Future<SharedPreferences?> _safePrefs() async {
    try {
      return await _prefsFactory();
    } catch (_) {
      return null;
    }
  }

  List<Track>? _readCachedList(SharedPreferences prefs, String key) {
    final raw = prefs.getString(key);
    if (raw == null || raw.isEmpty) return null;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic>) return null;
      final ts = (decoded['ts'] as num?)?.toInt() ?? 0;
      if (_clock().millisecondsSinceEpoch - ts > cacheTtl.inMilliseconds) {
        return null;
      }
      final list = decoded['tracks'] as List?;
      if (list == null) return null;
      return list
          .whereType<Map>()
          .map((m) => Track.fromJson(m.cast<String, dynamic>()))
          .toList(growable: false);
    } catch (_) {
      return null;
    }
  }

  Future<void> _writeCachedList(
    SharedPreferences prefs,
    String key,
    List<Track> tracks,
  ) async {
    try {
      await prefs.setString(
        key,
        jsonEncode(<String, dynamic>{
          'ts': _clock().millisecondsSinceEpoch,
          'tracks': tracks.map((t) => t.toJson()).toList(growable: false),
        }),
      );
    } catch (_) {}
  }

  List<String> _readRingBuffer(SharedPreferences? prefs) {
    if (prefs == null) return const <String>[];
    final list = prefs.getStringList(_ringPrefsKey);
    return list ?? const <String>[];
  }

  Future<void> _appendRingBuffer(
    SharedPreferences prefs,
    List<String> current,
    List<Track> shown,
  ) async {
    final updated = List<String>.from(current);
    for (final t in shown) {
      final fp = normalizeFingerprint(t.title, t.artist);
      final token = fp.isNotEmpty ? fp : t.id;
      updated.remove(token);
      updated.add(token);
    }
    if (updated.length > ringBufferCapacity) {
      updated.removeRange(0, updated.length - ringBufferCapacity);
    }
    try {
      await prefs.setStringList(_ringPrefsKey, updated);
    } catch (_) {}
  }
}
