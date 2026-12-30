import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';

import '../../core/recommendations/clean_track_filter.dart';
import '../../core/recommendations/recommendation_engine.dart';
import '../../core/services/artist_portrait_resolver.dart';
import '../../core/services/artwork_upgrade_service.dart';
import '../../core/system/offline_mode_controller.dart';
import '../../core/utils/track_normalization.dart';
import '../db/daos/library_dao.dart';
import '../models/track.dart';
import '../providers/stream_resolver.dart';

/// Artist card item displayed in the Home circular avatar strip.
class ArtistSpotlight {
  const ArtistSpotlight({
    required this.name,
    this.artworkUrl,
    this.score = 1.0,
    this.isStarter = false,
  });

  final String name;
  final String? artworkUrl;
  final double score;
  final bool isStarter;
}

/// Artist-seeded recommendation shelf rendered on Home (`Because You Listened to ...`).
class ArtistSeededShelf {
  const ArtistSeededShelf({
    required this.artistName,
    required this.tracks,
  });

  final String artistName;
  final List<Track> tracks;
}

/// Top mood filter pills rendered on Home (`All | Energize | Chill | ...`).
enum HomeMoodFilter {
  all('All', ''),
  energize('Energize', 'energetic upbeat hits'),
  chill('Chill', 'chill acoustic vibe'),
  party('Party', 'party dance hits'),
  focus('Focus', 'instrumental focus chill'),
  lateNight('Late Night', 'late night midnight soul'),
  romance('Romance', 'romantic love songs');

  const HomeMoodFilter(this.label, this.queryHint);

  final String label;
  final String queryHint;
}

/// Personalized multi-track Home mix (`Daily Mix 1–4`, `Chill Mix`, etc.).
class HomeMix {
  const HomeMix({
    required this.id,
    required this.title,
    required this.subtitle,
    required this.tracks,
    this.accentLabel,
  });

  final String id;
  final String title;
  final String subtitle;
  final List<Track> tracks;
  final String? accentLabel;
}

/// Complete reactive snapshot rendered by [HomeScreen].
class HomeFeedData {
  const HomeFeedData({
    required this.quickResume,
    required this.topPicks,
    required this.recentlyPlayed,
    required this.artists,
    required this.isColdStart,
    this.quickPicks = const [],
    this.unheardFromTaste = const [],
    this.heavyRotation = const [],
    this.freshFinds = const [],
    this.dailyMixes = const [],
    this.moodMixes = const [],
    this.activeMood = HomeMoodFilter.all,
    this.contextualArtistName,
    this.contextualArtistTracks = const [],
    this.artistShelves = const [],
  });

  final List<Track> quickResume;
  final List<Track> topPicks;
  final List<Track> recentlyPlayed;
  final List<ArtistSpotlight> artists;
  final bool isColdStart;
  final List<Track> quickPicks;
  final List<Track> unheardFromTaste;
  final List<Track> heavyRotation;
  final List<Track> freshFinds;
  final List<HomeMix> dailyMixes;
  final List<HomeMix> moodMixes;
  final HomeMoodFilter activeMood;
  final String? contextualArtistName;
  final List<Track> contextualArtistTracks;
  final List<ArtistSeededShelf> artistShelves;
}

typedef DiscoveryFetcher = Future<List<Track>> Function(
  List<String> seedArtists,
  CancelToken? cancelToken,
);

/// Local-first recommendation & Home feed builder ported from MELØ Desktop,
/// combining SQLite history/likes, 60/40 rotation-vs-discovery scoring,
/// negative-feedback filtering, 25%-per-dislike artist down-weighting,
/// cold-start starter artists, and a 15-minute memory candidate cache.
class RecommendationService {
  RecommendationService({
    required LibraryDao libraryDao,
    required StreamResolver streamResolver,
    this._engine,
    this._artworkUpgradeService,
    this._portraitResolver,
    this.dio,
    math.Random? random,
    DiscoveryFetcher? discoveryFetcher,
    Duration cacheTtl = const Duration(minutes: 15),
  }) : _library = libraryDao,
       _resolver = streamResolver,
       _random = random ?? math.Random(),
       _customDiscoveryFetcher = discoveryFetcher,
       _ttl = cacheTtl;

  final LibraryDao _library;
  final StreamResolver _resolver;
  final RecommendationEngine? _engine;
  final ArtworkUpgradeService? _artworkUpgradeService;
  final ArtistPortraitResolver? _portraitResolver;
  final Dio? dio;
  final math.Random _random;
  final DiscoveryFetcher? _customDiscoveryFetcher;
  final Duration _ttl;

  List<Track> _cachedRemoteCandidates = const [];
  String _cachedSeedKey = '';
  DateTime? _cachedAt;
  final Map<String, ({DateTime fetchedAt, List<Track> tracks})>
      _cachedMoodPools = {};

  /// Clears cached remote discovery candidates so the next Home build fetches
  /// a fresh taste-aligned set immediately.
  void invalidateCache() {
    _cachedRemoteCandidates = const [];
    _cachedSeedKey = '';
    _cachedAt = null;
    _cachedMoodPools.clear();
  }

  static const List<ArtistSpotlight> starterArtists = [
    ArtistSpotlight(name: 'The Weeknd', isStarter: true),
    ArtistSpotlight(name: 'Arijit Singh', isStarter: true),
    ArtistSpotlight(name: 'Diljit Dosanjh', isStarter: true),
    ArtistSpotlight(name: 'Daft Punk', isStarter: true),
    ArtistSpotlight(name: 'Pritam', isStarter: true),
    ArtistSpotlight(name: 'Ed Sheeran', isStarter: true),
  ];

  static const List<Track> curatedStarterTracks = [
    Track(
      id: 'yt:4NRXx6U8ABQ',
      title: 'Blinding Lights',
      artist: 'The Weeknd',
      album: 'After Hours',
      durationMs: 202000,
      source: 'youtube',
      sourceId: '4NRXx6U8ABQ',
    ),
    Track(
      id: 'yt:3_g2un5M350',
      title: 'Starboy',
      artist: 'The Weeknd ft. Daft Punk',
      album: 'Starboy',
      durationMs: 231000,
      source: 'youtube',
      sourceId: '3_g2un5M350',
    ),
    Track(
      id: 'yt:NJAv_7lHUIU',
      title: 'Kesariya',
      artist: 'Arijit Singh & Pritam',
      album: 'Brahmastra',
      durationMs: 269000,
      source: 'youtube',
      sourceId: 'NJAv_7lHUIU',
    ),
    Track(
      id: 'yt:vX2cDW8LUWk',
      title: 'Lover',
      artist: 'Diljit Dosanjh',
      album: 'MoonChild Era',
      durationMs: 198000,
      source: 'youtube',
      sourceId: 'vX2cDW8LUWk',
    ),
    Track(
      id: 'yt:JGwWNGJdvx8',
      title: 'Shape of You',
      artist: 'Ed Sheeran',
      album: 'Divide',
      durationMs: 233000,
      source: 'youtube',
      sourceId: 'JGwWNGJdvx8',
    ),
    Track(
      id: 'yt:5NV6Rdv1a3I',
      title: 'Get Lucky',
      artist: 'Daft Punk ft. Pharrell Williams',
      album: 'Random Access Memories',
      durationMs: 248000,
      source: 'youtube',
      sourceId: '5NV6Rdv1a3I',
    ),
  ];

  static final RegExp _spamBlocklistRegex = RegExp(
    r'\b(podcast|interview|full episode|ep\.?\s*\d+|talk show|conversation|full movie|trailer|teaser|reaction|whatsapp status|status video|vlog|roast|standup|stand-up|news|debate|speech|lecture)\b|#shorts',
    caseSensitive: false,
  );
  static final RegExp _compilationRegex = RegExp(
    r'\b(non[\s-]*stop|hits of|best of|superhits|workout mashup|party hits|top\s*\d+|greatest hits|evergreen hits|jukebox|collection)\b',
    caseSensitive: false,
  );
  static final RegExp _whitelistRegex = RegExp(
    r'\b(mashup|medley|bhajan|unplugged|lofi|lo-fi|remix)\b',
    caseSensitive: false,
  );

  /// Filters out podcasts, spam clips, <60s snippets, and >25m compilations.
  static bool isEligibleDiscoveryTrack(Track track) {
    if (track.title.trim().isEmpty) return false;
    if (track.durationMs > 0) {
      if (track.durationMs < 60000) return false;
      if (track.durationMs > 1500000) return false;
    }
    final album = track.album ?? '';
    if (_compilationRegex.hasMatch(track.title) ||
        _compilationRegex.hasMatch(album)) {
      return false;
    }
    final combined = '${track.title} ${track.artist} $album';
    if (_spamBlocklistRegex.hasMatch(combined) &&
        !_whitelistRegex.hasMatch(combined)) {
      return false;
    }
    return true;
  }

  /// Computes raw + negative-feedback-adjusted artist affinity scores for tests
  /// and seed generation.
  Map<String, double> computeArtistAffinityScores({
    required List<Track> history,
    required List<Track> favorites,
    required HiddenFeedbackSnapshot feedback,
  }) => computeArtistAffinityScoresStatic(
    history: history,
    favorites: favorites,
    feedback: feedback,
  );

  static Map<String, double> computeArtistAffinityScoresStatic({
    required List<Track> history,
    required List<Track> favorites,
    required HiddenFeedbackSnapshot feedback,
  }) {
    final rawScores = <String, double>{};

    for (var i = 0; i < history.length; i++) {
      final track = history[i];
      final key = normalizePrimaryArtist(track.artist);
      if (key.isEmpty) continue;
      final recencyWeight = math.max(0.2, 1.5 - i * 0.04);
      rawScores[key] = (rawScores[key] ?? 0.0) + recencyWeight;
    }

    for (final fav in favorites) {
      final key = normalizePrimaryArtist(fav.artist);
      if (key.isEmpty) continue;
      rawScores[key] = (rawScores[key] ?? 0.0) + 1.8;
    }

    final adjusted = <String, double>{};
    rawScores.forEach((artistKey, baseScore) {
      if (feedback.hiddenArtists.contains(artistKey)) {
        return;
      }
      final dislikes = feedback.dislikedArtistCounts[artistKey] ?? 0;
      final multiplier = dislikes <= 0
          ? 1.0
          : (1.0 - 0.25 * dislikes).clamp(0.2, 1.0);
      adjusted[artistKey] = baseScore * multiplier;
    });

    return adjusted;
  }

  /// Builds the full Home feed, hitting the 15-minute candidate cache when valid.
  Future<HomeFeedData> buildHomeFeed({
    bool forceRefresh = false,
    bool allowNetwork = true,
    HomeMoodFilter mood = HomeMoodFilter.all,
    CancelToken? cancelToken,
  }) async {
    allowNetwork = allowNetwork && !OfflineGuard.isActive;
    await _engine?.bootstrapFromExistingLibrary();

    final rawHistory = await _library.getRecentHistory(limit: 80);
    final rawFavorites = await _library.getFavoritesList();
    final feedback = await _library.getHiddenFeedbackSnapshot();
    final rawExtraLibraryTracks = await _loadPlaylistAndDownloadTracks();

    final history = await _sanitizeExistingArtworks(rawHistory);
    final favorites = await _sanitizeExistingArtworks(rawFavorites);
    final extraLibraryTracks = await _sanitizeExistingArtworks(
      rawExtraLibraryTracks,
    );

    final hasLibraryActivity =
        history.isNotEmpty ||
        favorites.isNotEmpty ||
        extraLibraryTracks.isNotEmpty;
    final isColdStart = !hasLibraryActivity;
    final tasteProfile = _engine != null
        ? await _engine.getTasteProfile()
        : const UserTasteProfile();

    final artistScores = computeArtistAffinityScores(
      history: history,
      favorites: [...favorites, ...extraLibraryTracks],
      feedback: feedback,
    );

    final artistMeta = _collectArtistDisplayInfo(
      history: history,
      favorites: [...favorites, ...extraLibraryTracks],
      artistScores: artistScores,
      feedback: feedback,
    );

    final tasteSeeds = tasteProfile.seedArtists
        .where(
          (a) =>
              a.trim().isNotEmpty &&
              !feedback.hiddenArtists.contains(canonicalArtistKey(a)),
        )
        .toList(growable: false);
    final selectedLanguages = tasteProfile.languages
        .where((l) => l.trim().isNotEmpty)
        .toList(growable: false);
    final hasExplicitTaste =
        tasteSeeds.isNotEmpty || selectedLanguages.isNotEmpty;

    final earnedQualified = _engine != null
        ? await _engine.getQualifiedFavoriteArtists(limit: 12)
        : const <({
            String canonicalKey,
            String displayName,
            double score,
            bool isStarter,
          })>[];

    final hasAnyPersonalization =
        hasExplicitTaste || hasLibraryActivity || earnedQualified.isNotEmpty;

    // Build unified weighted artist pool (earned qualified favorites + ALL
    // explicitly selected Onboarding artists + existing playlists/downloads;
    // fall back to starterArtists ONLY when user has zero onboarding selections
    // and zero local listening/library footprint).
    final combinedSeedArtists = <String>[];
    final seenSeedKeys = <String>{};
    void addSeedArtist(String raw) {
      final cleaned = cleanDisplayArtistName(raw);
      final name = cleaned.isNotEmpty ? cleaned : raw.trim();
      final key = canonicalArtistKey(name);
      if (key.isEmpty ||
          feedback.hiddenArtists.contains(key) ||
          !seenSeedKeys.add(key)) {
        return;
      }
      combinedSeedArtists.add(name);
    }

    for (final q in earnedQualified) {
      addSeedArtist(q.displayName);
    }
    for (final s in tasteSeeds) {
      addSeedArtist(s);
    }
    if (artistMeta.isNotEmpty) {
      for (final m in artistMeta.take(6)) {
        addSeedArtist(m.name);
      }
    }
    if (combinedSeedArtists.isEmpty && !hasAnyPersonalization) {
      for (final starter in starterArtists.take(4)) {
        addSeedArtist(starter.name);
      }
    }

    // Shuffle a fresh sample of up to 6 artists on Home load / Refresh so Quick Picks
    // rotates dynamically across all chosen artists.
    final sampledArtistsPool = List<String>.from(combinedSeedArtists);
    if (sampledArtistsPool.length > 1) {
      sampledArtistsPool.shuffle(_random);
    }
    final seedArtists = sampledArtistsPool.take(6).toList(growable: false);
    final radioSeedVideoIds = [
      ...favorites,
      ...extraLibraryTracks,
      ...history,
    ]
        .where((t) => t.source == 'youtube' && t.sourceId.trim().isNotEmpty)
        .map((t) => t.sourceId.trim())
        .toSet()
        .take(2)
        .toList(growable: false);

    final allArtistSignature =
        combinedSeedArtists.map(canonicalArtistKey).toList()..sort();
    final langsSignature =
        selectedLanguages.map((l) => l.toLowerCase()).toList()..sort();
    final baseSeedKey =
        '${allArtistSignature.join('|')}::${langsSignature.join('|')}';
    final seedKey = '$baseSeedKey::${mood.name}';

    final now = DateTime.now();
    final cachedMoodEntry = _cachedMoodPools[seedKey];
    final moodCacheValid =
        !forceRefresh &&
        cachedMoodEntry != null &&
        now.difference(cachedMoodEntry.fetchedAt) < _ttl &&
        cachedMoodEntry.tracks.isNotEmpty;
    final legacyCacheValid =
        !forceRefresh &&
        mood == HomeMoodFilter.all &&
        _cachedAt != null &&
        _cachedSeedKey == baseSeedKey &&
        now.difference(_cachedAt!) < _ttl &&
        _cachedRemoteCandidates.isNotEmpty;

    var discoveryCandidates = moodCacheValid
        ? cachedMoodEntry.tracks
        : (legacyCacheValid
              ? _cachedRemoteCandidates
              : (_cachedMoodPools['$baseSeedKey::all']?.tracks ??
                    (baseSeedKey == _cachedSeedKey
                        ? _cachedRemoteCandidates
                        : const <Track>[])));
    if (!moodCacheValid &&
        !legacyCacheValid &&
        allowNetwork &&
        (seedArtists.isNotEmpty || selectedLanguages.isNotEmpty)) {
      try {
        final fetched = await _fetchCandidatesForSeeds(
          seedArtists,
          languages: selectedLanguages,
          radioSeedVideoIds: radioSeedVideoIds,
          mood: mood,
          cancelToken: cancelToken,
        );
        if (fetched.isNotEmpty) {
          _cachedMoodPools[seedKey] = (fetchedAt: DateTime.now(), tracks: fetched);
          if (mood == HomeMoodFilter.all) {
            _cachedRemoteCandidates = fetched;
            _cachedSeedKey = baseSeedKey;
            _cachedAt = DateTime.now();
          }
          discoveryCandidates = fetched;
        } else if (mood == HomeMoodFilter.all && baseSeedKey != _cachedSeedKey) {
          discoveryCandidates = const [];
        }
      } catch (e) {
        if (kDebugMode) {
          debugPrint('[RecommendationService] Discovery fetch skipped: $e');
        }
      }
    } else if (forceRefresh && discoveryCandidates.length > 1) {
      discoveryCandidates = _interleaveAndShuffleByArtist(
        discoveryCandidates,
        random: _random,
      );
    }

    if (mood != HomeMoodFilter.all && discoveryCandidates.isNotEmpty) {
      discoveryCandidates = _rankTracksByMood(discoveryCandidates, mood);
    }

    if (_artworkUpgradeService != null) {
      final brokenTracks = [
        ...history,
        ...favorites,
        ...discoveryCandidates,
      ]
          .where((t) => !ArtworkUpgradeService.isOfficialSquareArtwork(t.artworkUrl))
          .take(forceRefresh ? 14 : 8)
          .toList(growable: false);
      if (brokenTracks.isNotEmpty) {
        unawaited(
          Future.wait(
            brokenTracks.map((t) => _artworkUpgradeService.upgradeArtworkForTrack(t)),
          ),
        );
      }
    }

    // Track frequency from local listening history for Heavy Rotation (>= 2 plays).
    final historyPlayCounts = <String, int>{};
    for (final item in history) {
      final key = normalizedTrackKey(item);
      if (key.isNotEmpty && key != '::') {
        historyPlayCounts[key] = (historyPlayCounts[key] ?? 0) + 1;
      }
    }

    // Emergency offline-only fallback when user has ZERO taste selections, ZERO history,
    // ZERO favorites, ZERO playlists/downloads, and ZERO live discovery results.
    final emergencyStarters =
        (!hasAnyPersonalization &&
                !hasLibraryActivity &&
                discoveryCandidates.isEmpty)
            ? curatedStarterTracks
            : const <Track>[];

    final totalInputs =
        history.length + favorites.length + discoveryCandidates.length;
    HomeFeedData baseFeed;
    if (totalInputs > 30) {
      baseFeed = await _assembleFeedInIsolate(
        history: history,
        favorites: favorites,
        discoveryCandidates: discoveryCandidates,
        feedback: feedback,
        isColdStart: isColdStart,
        hasUserTaste: hasAnyPersonalization,
      );
    } else {
      baseFeed = assembleFeedStatic(
        history: history,
        favorites: favorites,
        discoveryCandidates: discoveryCandidates,
        feedback: feedback,
        isColdStart: isColdStart,
        hasUserTaste: hasAnyPersonalization,
      );
    }

    // Global cross-shelf deduplication across a single Home load.
    final usedTrackKeys = <String>{};
    final usedTrackIds = <String>{};

    bool claimTrack(Track t) {
      if (feedback.isTrackHidden(t)) return false;
      final k = normalizedTrackKey(t);
      if (usedTrackIds.contains(t.id)) return false;
      if (k.isNotEmpty && k != '::' && usedTrackKeys.contains(k)) return false;
      usedTrackIds.add(t.id);
      if (k.isNotEmpty && k != '::') usedTrackKeys.add(k);
      return true;
    }

    // 1. Recently Played (100% real local history only; hide when 0 played)
    final recentlyPlayed = <Track>[];
    for (final t in baseFeed.recentlyPlayed.take(10)) {
      if (claimTrack(t)) {
        recentlyPlayed.add(t);
      }
    }

    // 2. Heavy Rotation (>= 3 completed / repeated plays in history)
    final heavyCandidates = CleanTrackFilter.filterAndDeduplicate([
      ...history.where(
        (t) => (historyPlayCounts[normalizedTrackKey(t)] ?? 0) >= 3,
      ),
    ]);
    final heavyRotation = <Track>[];
    for (final t in heavyCandidates) {
      if (heavyRotation.length >= 10) break;
      if (claimTrack(t)) {
        heavyRotation.add(t);
      }
    }

    // 3. Quick Resume (unrepeated real favorites)
    final quickResume = <Track>[];
    for (final t in baseFeed.quickResume) {
      if (quickResume.length >= 6) break;
      if (claimTrack(t)) {
        quickResume.add(t);
      }
    }

    final interleavedDiscovery = mood == HomeMoodFilter.all
        ? _interleaveAndShuffleByArtist(
            discoveryCandidates,
            random: _random,
          )
        : _rankTracksByMood(discoveryCandidates, mood);
    final rawComfort = CleanTrackFilter.filterAndDeduplicate([
      ...favorites,
      ...extraLibraryTracks,
      ...history,
      ...emergencyStarters,
    ]).where((t) => !feedback.isTrackHidden(t)).toList(growable: false);
    final comfortPool = mood == HomeMoodFilter.all
        ? rawComfort
        : _rankTracksByMood(rawComfort, mood);
    final rawDiscoveryPool = CleanTrackFilter.filterAndDeduplicate([
      ...interleavedDiscovery,
      ...emergencyStarters,
    ]).where((t) => !feedback.isTrackHidden(t)).toList(growable: false);
    final discoveryPool = mood == HomeMoodFilter.all
        ? rawDiscoveryPool
        : _rankTracksByMood(rawDiscoveryPool, mood);

    Future<List<Track>> buildQuickPicksShelf() async {
      List<Track> rawQuick;
      if (_engine != null && mood == HomeMoodFilter.all) {
        rawQuick = await _engine.compose8020Mix(
          comfortPool: comfortPool,
          discoveryPool: discoveryPool,
          limit: 32,
        );
      } else {
        rawQuick = CleanTrackFilter.filterAndDeduplicate([
          ...discoveryPool,
          ...comfortPool,
        ]).take(32).toList(growable: false);
      }
      final mixed = mood == HomeMoodFilter.all
          ? _interleaveAndShuffleByArtist(rawQuick, random: _random)
          : _rankTracksByMood(rawQuick, mood);
      final picked = <Track>[];
      for (final t in [...mixed, ...discoveryPool, ...comfortPool]) {
        if (picked.length >= 16) break;
        if (claimTrack(t)) {
          picked.add(t);
        }
      }
      if (_engine != null && picked.isNotEmpty) {
        await _engine.recordImpressions(picked);
      }
      return picked;
    }

    // Allocate dedicated `Unheard From Your Taste` (8-12 clean tracks strictly
    // never played before, rotated via impression_cooldown).
    final heardKeys = <String>{
      ...history.map(normalizedTrackKey),
      if (_engine != null) ...await _engine.getHeardNormalizedKeys(),
    }..removeWhere((k) => k.isEmpty || k == '::');
    final impressionCounts = _engine != null
        ? await _engine.getImpressionCounts()
        : const <String, int>{};

    Future<List<Track>> buildUnheardFromTasteShelf() async {
      final unheardRaw = CleanTrackFilter.filterAndDeduplicate(
        discoveryPool,
      ).where((t) {
        if (!isEligibleDiscoveryTrack(t)) return false;
        final k = normalizedTrackKey(t);
        return k.isNotEmpty && k != '::' && !heardKeys.contains(k);
      }).toList();
      unheardRaw.sort((a, b) {
        final impA = impressionCounts[normalizedTrackKey(a)] ?? 0;
        final impB = impressionCounts[normalizedTrackKey(b)] ?? 0;
        if (impA != impB) return impA.compareTo(impB);
        return 0;
      });
      final picked = <Track>[];
      for (final t in unheardRaw) {
        if (picked.length >= 12) break;
        if (claimTrack(t)) {
          picked.add(t);
        }
      }
      if (_engine != null && picked.isNotEmpty) {
        await _engine.recordImpressions(picked);
      }
      return picked;
    }

    List<Track> quickPicks;
    List<Track> unheardFromTaste = const <Track>[];
    final topPicks = <Track>[];
    final artistShelves = <ArtistSeededShelf>[];

    final prioritizeQuickPicks =
        hasExplicitTaste ||
        discoveryPool.length >= 14 ||
        (history.isEmpty && favorites.isEmpty);
    if (prioritizeQuickPicks) {
      // Allocate full 12-16 track Quick Picks FIRST from user's taste pool!
      quickPicks = await buildQuickPicksShelf();

      final topCandidates = CleanTrackFilter.filterAndDeduplicate([
        ...baseFeed.topPicks,
        ...discoveryPool,
        ...comfortPool,
      ]);
      final topTargetLimit = discoveryPool.length >= 34
          ? 10
          : (discoveryPool.length >= 26 ? 6 : 4);
      for (final t in topCandidates) {
        if (topPicks.length >= topTargetLimit) break;
        if (claimTrack(t)) {
          topPicks.add(t);
        }
      }

      // Allocate `Unheard From Your Taste` before secondary artist shelves
      // consume remaining unplayed discovery tracks.
      unheardFromTaste = await buildUnheardFromTasteShelf();

      for (final shelf in baseFeed.artistShelves) {
        final uniqueShelfTracks = <Track>[];
        for (final t in shelf.tracks) {
          if (uniqueShelfTracks.length >= 10) break;
          if (claimTrack(t)) {
            uniqueShelfTracks.add(t);
          }
        }
        if (uniqueShelfTracks.isNotEmpty) {
          artistShelves.add(
            ArtistSeededShelf(
              artistName: shelf.artistName,
              tracks: uniqueShelfTracks,
            ),
          );
        }
      }
    } else {
      for (final t in baseFeed.topPicks) {
        if (topPicks.length >= 10) break;
        if (claimTrack(t)) {
          topPicks.add(t);
        }
      }
      for (final shelf in baseFeed.artistShelves) {
        final uniqueShelfTracks = <Track>[];
        for (final t in shelf.tracks) {
          if (uniqueShelfTracks.length >= 10) break;
          if (claimTrack(t)) {
            uniqueShelfTracks.add(t);
          }
        }
        if (uniqueShelfTracks.isNotEmpty) {
          artistShelves.add(
            ArtistSeededShelf(
              artistName: shelf.artistName,
              tracks: uniqueShelfTracks,
            ),
          );
        }
      }
      quickPicks = await buildQuickPicksShelf();
      unheardFromTaste = await buildUnheardFromTasteShelf();
    }

    // 7. Fresh Finds (20% unplayed clean discovery songs never in local history)
    final playedKeys = history.map(normalizedTrackKey).toSet();
    final freshFinds = <Track>[];
    for (final t in [...discoveryPool, ...discoveryCandidates]) {
      if (freshFinds.length >= 12) break;
      if (!CleanTrackFilter.isCleanOriginal(t)) continue;
      final k = normalizedTrackKey(t);
      if (playedKeys.contains(k)) continue;
      if (claimTrack(t)) {
        freshFinds.add(t);
      }
    }

    // 8. User's Real Artists / Favorite Artists (never replace user's selected
    //    artists with unchosen hardcoded Starter Artists!)
    final artByCanon = <String, String>{};
    for (final t in [...favorites, ...history, ...discoveryCandidates]) {
      final art = t.artworkUrl?.trim();
      if (art == null ||
          art.isEmpty ||
          !ArtworkUpgradeService.isOfficialSquareArtwork(art)) {
        continue;
      }
      final key = canonicalArtistKey(t.artist);
      if (key.isNotEmpty) artByCanon.putIfAbsent(key, () => art);
    }

    List<ArtistSpotlight> artists;
    if (_engine != null) {
      if (earnedQualified.isNotEmpty || tasteSeeds.isNotEmpty) {
        final combined = <ArtistSpotlight>[
          for (final q in earnedQualified)
            ArtistSpotlight(
              name: q.displayName,
              artworkUrl:
                  _portraitResolver?.getCached(q.displayName) ??
                  artByCanon[q.canonicalKey],
              score: q.score,
              isStarter: false,
            ),
          for (final name in tasteSeeds)
            ArtistSpotlight(
              name: cleanDisplayArtistName(name).isNotEmpty
                  ? cleanDisplayArtistName(name)
                  : name.trim(),
              artworkUrl:
                  _portraitResolver?.getCached(name) ??
                  artByCanon[canonicalArtistKey(name)],
              score: 3.5,
              isStarter: false,
            ),
        ];
        artists = deduplicateArtistEntries<ArtistSpotlight>(
          combined,
          nameOf: (a) => a.name,
          artworkOf: (a) => a.artworkUrl,
          scoreOf: (a) => a.score,
        ).take(12).toList(growable: false);
      } else {
        artists = hasAnyPersonalization
            ? baseFeed.artists
            : _buildStarterArtistsWithArt(
                candidates: [...discoveryCandidates, ...emergencyStarters],
                feedback: feedback,
              );
      }
    } else {
      if (tasteSeeds.isNotEmpty) {
        final merged = <ArtistSpotlight>[
          for (final a in baseFeed.artists)
            ArtistSpotlight(
              name: a.name,
              artworkUrl: _portraitResolver?.getCached(a.name) ?? a.artworkUrl,
              score: a.score,
              isStarter: false,
            ),
          for (final name in tasteSeeds)
            ArtistSpotlight(
              name: name,
              artworkUrl:
                  _portraitResolver?.getCached(name) ??
                  artByCanon[canonicalArtistKey(name)],
              score: 3.5,
              isStarter: false,
            ),
        ];
        artists = deduplicateArtistEntries<ArtistSpotlight>(
          merged,
          nameOf: (a) => a.name,
          artworkOf: (a) => a.artworkUrl,
          scoreOf: (a) => a.score,
        ).take(12).toList(growable: false);
      } else {
        artists = baseFeed.artists;
      }
    }

    // Enrich missing artist portrait URLs cleanly from ArtistPortraitResolver
    if (_portraitResolver != null && artists.isNotEmpty && allowNetwork) {
      final missingNames = artists
          .where(
            (a) =>
                a.artworkUrl == null ||
                a.artworkUrl!.trim().isEmpty ||
                ArtworkUpgradeService.isVideoFrameThumbnail(a.artworkUrl),
          )
          .map((a) => a.name)
          .toList(growable: false);
      if (missingNames.isNotEmpty) {
        try {
          final resolvedMap = await _portraitResolver
              .resolveBatch(
                missingNames,
                maxConcurrent: 4,
                cancelToken: cancelToken,
              )
              .timeout(
                const Duration(milliseconds: 1200),
                onTimeout: () => const <String, String>{},
              );
          if (resolvedMap.isNotEmpty) {
            artists = artists
                .map((a) {
                  final portrait = resolvedMap[canonicalArtistKey(a.name)];
                  if (portrait != null && portrait.isNotEmpty) {
                    return ArtistSpotlight(
                      name: a.name,
                      artworkUrl: portrait,
                      score: a.score,
                      isStarter: a.isStarter,
                    );
                  }
                  return a;
                })
                .toList(growable: false);
          }
        } catch (_) {}
      }
    }

    final dailyMixes = _buildDailyMixes(
      comfortPool: comfortPool,
      discoveryPool: discoveryPool,
      seedArtists: combinedSeedArtists,
      feedback: feedback,
      mood: mood,
    );
    final moodMixes = _buildMoodMixes(
      pool: CleanTrackFilter.filterAndDeduplicate([
        ...discoveryPool,
        ...comfortPool,
      ]),
      feedback: feedback,
      activeMood: mood,
    );

    final primaryShelf = artistShelves.isNotEmpty ? artistShelves.first : null;
    return HomeFeedData(
      quickResume: quickResume,
      topPicks: topPicks,
      recentlyPlayed: recentlyPlayed,
      artists: artists,
      isColdStart: isColdStart && !hasExplicitTaste,
      quickPicks: quickPicks,
      unheardFromTaste: unheardFromTaste,
      heavyRotation: heavyRotation,
      freshFinds: freshFinds,
      dailyMixes: dailyMixes,
      moodMixes: moodMixes,
      activeMood: mood,
      contextualArtistName: primaryShelf?.artistName,
      contextualArtistTracks: primaryShelf?.tracks ?? const [],
      artistShelves: artistShelves,
    );
  }

  /// Pure synchronous feed assembly used both at runtime and in unit tests.
  HomeFeedData assembleFeedFromInputs({
    required List<Track> history,
    required List<Track> favorites,
    required List<Track> discoveryCandidates,
    required HiddenFeedbackSnapshot feedback,
    bool? isColdStart,
  }) => assembleFeedStatic(
    history: history,
    favorites: favorites,
    discoveryCandidates: discoveryCandidates,
    feedback: feedback,
    isColdStart: isColdStart,
  );

  static HomeFeedData assembleFeedStatic({
    required List<Track> history,
    required List<Track> favorites,
    required List<Track> discoveryCandidates,
    required HiddenFeedbackSnapshot feedback,
    bool? isColdStart,
    bool hasUserTaste = false,
  }) {
    final coldStart = isColdStart ?? (history.isEmpty && favorites.isEmpty);
    final emergencyStarters =
        (!hasUserTaste &&
                history.isEmpty &&
                favorites.isEmpty &&
                discoveryCandidates.isEmpty)
            ? curatedStarterTracks
            : const <Track>[];
    final artistScores = computeArtistAffinityScoresStatic(
      history: history,
      favorites: favorites,
      feedback: feedback,
    );

    final globalUsedIds = <String>{};
    final globalUsedKeys = <String>{};

    bool claimGlobal(Track t) {
      if (feedback.isTrackHidden(t)) return false;
      final key = normalizedTrackKey(t);
      if (globalUsedIds.contains(t.id)) return false;
      if (key != '::' && globalUsedKeys.contains(key)) return false;
      globalUsedIds.add(t.id);
      if (key != '::') globalUsedKeys.add(key);
      return true;
    }

    // 1. Recently Played (100% real local history ONLY — never seed starter fakes)
    final recentlyPlayed = _deduplicateAndFilter(
      history,
      feedback: feedback,
      limit: 12,
      avoidConsecutiveSameArtist: true,
    ).where(claimGlobal).toList(growable: false);

    // 2. Quick Resume (real favorites/unclaimed items; empty cleanly on 0 history/likes)
    final quickResumePool = favorites.isNotEmpty
        ? favorites
        : const <Track>[];
    final quickResume = _deduplicateAndFilter(
      quickResumePool,
      feedback: feedback,
      limit: 6,
      maxPerArtist: 1,
    ).where(claimGlobal).toList(growable: false);

    // 3. Top Picks for You (globally deduplicated across all shelves)
    final rawTopPicks = _buildTopPicks(
      history: history,
      favorites: favorites,
      discoveryCandidates: discoveryCandidates,
      artistScores: artistScores,
      feedback: feedback,
      allowStarterFallback: emergencyStarters.isNotEmpty,
      limit: 20,
    );
    final topPicks = <Track>[];
    for (final t in rawTopPicks) {
      if (topPicks.length >= 14) break;
      if (claimGlobal(t)) topPicks.add(t);
    }

    // 4. Heavy Rotation (>= 3 plays in history)
    final playCounts = <String, int>{};
    for (final item in history) {
      final k = normalizedTrackKey(item);
      if (k.isNotEmpty && k != '::') {
        playCounts[k] = (playCounts[k] ?? 0) + 1;
      }
    }
    final heavyRotation = _deduplicateAndFilter(
      history
          .where((t) => (playCounts[normalizedTrackKey(t)] ?? 0) >= 3)
          .toList(growable: false),
      feedback: feedback,
      limit: 12,
    ).where(claimGlobal).toList(growable: false);

    // 5. Contextual "Because You Listened to <Artist>" shelves (globally deduped)
    final userArtists = _collectArtistDisplayInfo(
      history: history,
      favorites: favorites,
      artistScores: artistScores,
      feedback: feedback,
    );

    final rawShelves = <ArtistSeededShelf>[];
    if (!coldStart && userArtists.isNotEmpty) {
      final candidatePool = [
        ...discoveryCandidates,
        ...favorites,
        ...history,
        ...emergencyStarters,
      ];
      for (final spotlight in userArtists) {
        if (rawShelves.length >= 2) break;
        final artistKey = canonicalArtistKey(spotlight.name);
        final matchingPool = candidatePool
            .where((t) => canonicalArtistKey(t.artist) == artistKey)
            .toList(growable: false);

        final filteredContextual = _deduplicateAndFilter(
          matchingPool,
          feedback: feedback,
          limit: 12,
        ).where(claimGlobal).toList(growable: false);
        if (filteredContextual.isNotEmpty) {
          rawShelves.add(
            ArtistSeededShelf(
              artistName: spotlight.name,
              tracks: filteredContextual,
            ),
          );
        }
      }
    }

    // 6. Quick Picks (up to 16 clean unique songs)
    final quickPicks = CleanTrackFilter.filterAndDeduplicate([
      ...discoveryCandidates,
      ...favorites,
      ...history,
      ...emergencyStarters,
    ]).where(claimGlobal).take(16).toList(growable: false);

    // 7. Unheard From Your Taste & Fresh Finds (unplayed clean discovery tracks)
    final historyKeys = history.map(normalizedTrackKey).toSet();
    final allUnheard = CleanTrackFilter.filterAndDeduplicate(
      discoveryCandidates,
    ).where((t) => !historyKeys.contains(normalizedTrackKey(t))).toList();
    final unheardFromTaste = allUnheard
        .where(claimGlobal)
        .take(12)
        .toList(growable: false);
    final freshFinds = allUnheard
        .where(claimGlobal)
        .take(12)
        .toList(growable: false);

    // 8. Favorite Artists / Starter Artists
    final artists = userArtists.isNotEmpty
        ? userArtists
        : (hasUserTaste
              ? const <ArtistSpotlight>[]
              : _buildStarterArtistsWithArt(
                  candidates: [...discoveryCandidates, ...emergencyStarters],
                  feedback: feedback,
                ));

    final artistShelves = deduplicateArtistShelves(rawShelves);
    final primaryShelf = artistShelves.isNotEmpty ? artistShelves.first : null;

    return HomeFeedData(
      quickResume: quickResume,
      topPicks: topPicks,
      quickPicks: quickPicks,
      unheardFromTaste: unheardFromTaste,
      heavyRotation: heavyRotation,
      freshFinds: freshFinds,
      recentlyPlayed: recentlyPlayed,
      artists: artists,
      isColdStart: coldStart,
      contextualArtistName: primaryShelf?.artistName,
      contextualArtistTracks: primaryShelf?.tracks ?? const [],
      artistShelves: artistShelves,
    );
  }

  /// Ensures at most one artist-seeded shelf exists per canonical artist key.
  static List<ArtistSeededShelf> deduplicateArtistShelves(
    List<ArtistSeededShelf> shelves,
  ) {
    final seenArtists = <String>{};
    final out = <ArtistSeededShelf>[];
    for (final shelf in shelves) {
      if (shelf.tracks.isEmpty) continue;
      final canon = canonicalArtistKey(shelf.artistName);
      final key = canon.isNotEmpty
          ? canon
          : shelf.artistName.trim().toLowerCase();
      if (key.isEmpty || !seenArtists.add(key)) continue;
      out.add(shelf);
    }
    return out;
  }

  Future<List<Track>> _loadPlaylistAndDownloadTracks() async {
    try {
      final rows = await _library.attachedDatabase.customSelect('''
        SELECT DISTINCT t.id, t.title, t.artist, t.album, t.duration_ms,
               t.artwork_url, t.source, t.source_id, t.local_path
        FROM tracks t
        WHERE EXISTS (
          SELECT 1 FROM playlist_tracks pt WHERE pt.track_id = t.id
        ) OR EXISTS (
          SELECT 1 FROM downloads d WHERE d.track_id = t.id AND d.status = 'completed'
        )
        LIMIT 80
      ''').get();
      return rows
          .map(
            (r) => Track(
              id: r.read<String>('id'),
              title: r.read<String>('title'),
              artist: r.read<String>('artist'),
              album: r.readNullable<String>('album'),
              durationMs: r.read<int>('duration_ms'),
              artworkUrl: r.readNullable<String>('artwork_url'),
              source: r.read<String>('source'),
              sourceId: r.read<String>('source_id'),
              localPath: r.readNullable<String>('local_path'),
            ),
          )
          .toList(growable: false);
    } catch (_) {
      return const [];
    }
  }

  static Future<HomeFeedData> _assembleFeedInIsolate({
    required List<Track> history,
    required List<Track> favorites,
    required List<Track> discoveryCandidates,
    required HiddenFeedbackSnapshot feedback,
    required bool isColdStart,
    required bool hasUserTaste,
  }) {
    return Isolate.run(
      () => assembleFeedStatic(
        history: history,
        favorites: favorites,
        discoveryCandidates: discoveryCandidates,
        feedback: feedback,
        isColdStart: isColdStart,
        hasUserTaste: hasUserTaste,
      ),
    );
  }

  Future<List<Track>> _fetchCandidatesForSeeds(
    List<String> seedArtists, {
    List<String> languages = const [],
    List<String> radioSeedVideoIds = const [],
    HomeMoodFilter mood = HomeMoodFilter.all,
    CancelToken? cancelToken,
  }) async {
    final customFetcher = _customDiscoveryFetcher;
    if (customFetcher != null) {
      return customFetcher(seedArtists, cancelToken);
    }

    const perSourceTimeout = Duration(seconds: 6);
    final queries = seedArtists.take(6).toList(growable: false);
    final sampledLangs = List<String>.from(languages);
    if (sampledLangs.length > 1) sampledLangs.shuffle(_random);
    final langQueries = sampledLangs.take(3).toList(growable: false);

    final lowerLangs = languages.map((l) => l.toLowerCase()).toSet();
    final prefersIndianSources =
        lowerLangs.any(
          (l) => const {
            'hindi',
            'punjabi',
            'gujarati',
            'tamil',
            'telugu',
            'marathi',
            'bengali',
            'kannada',
            'malayalam',
          }.contains(l),
        );

    Future<List<Track>> fetchArtistBucket(String artist) async {
      final bucket = <Track>[];
      final ytFuture = _resolver.innerTube
          .searchStudioAudio('$artist songs', limit: 15, cancelToken: cancelToken)
          .timeout(perSourceTimeout, onTimeout: () => const <Track>[])
          .catchError((_) => const <Track>[]);
      final dzFuture = _fetchDeezerArtistTopTracks(
            artist,
            limit: 15,
            cancelToken: cancelToken,
          )
          .timeout(perSourceTimeout, onTimeout: () => const <Track>[])
          .catchError((_) => const <Track>[]);
      final itunesFuture = _fetchItunesArtistTopTracks(
            artist,
            limit: 12,
            cancelToken: cancelToken,
          )
          .timeout(perSourceTimeout, onTimeout: () => const <Track>[])
          .catchError((_) => const <Track>[]);
      final jioFuture = prefersIndianSources
          ? _resolver.jioSaavn
                .search(artist, limit: 10, cancelToken: cancelToken)
                .timeout(perSourceTimeout, onTimeout: () => const <Track>[])
                .catchError((_) => const <Track>[])
          : Future<List<Track>>.value(const []);

      final results = await Future.wait<List<Track>>([
        ytFuture,
        dzFuture,
        itunesFuture,
        jioFuture,
      ]);
      bucket.addAll(results[0]);
      bucket.addAll(results[1]);
      bucket.addAll(results[2]);
      bucket.addAll(results[3]);
      if (bucket.length < 3 && !prefersIndianSources) {
        final fallbackJio = await _resolver.jioSaavn
            .search(artist, limit: 8, cancelToken: cancelToken)
            .timeout(perSourceTimeout, onTimeout: () => const <Track>[])
            .catchError((_) => const <Track>[]);
        bucket.addAll(fallbackJio);
      }
      return CleanTrackFilter.filterAndDeduplicate(bucket);
    }

    Future<List<Track>> fetchLanguageBucket(String lang) async {
      final bucket = <Track>[];
      final moodSuffix = mood == HomeMoodFilter.all ? 'hits' : mood.queryHint;
      final ytFuture = _resolver.innerTube
          .searchStudioAudio(
            'popular $lang songs $moodSuffix',
            limit: 12,
            cancelToken: cancelToken,
          )
          .timeout(perSourceTimeout, onTimeout: () => const <Track>[])
          .catchError((_) => const <Track>[]);
      final jioFuture = const {
        'hindi',
        'punjabi',
        'gujarati',
        'tamil',
        'telugu',
        'marathi',
        'bengali',
        'kannada',
        'malayalam',
      }.contains(lang.toLowerCase())
          ? _resolver.jioSaavn
                .search('$lang latest $moodSuffix', limit: 12, cancelToken: cancelToken)
                .timeout(perSourceTimeout, onTimeout: () => const <Track>[])
                .catchError((_) => const <Track>[])
          : Future<List<Track>>.value(const []);
      final results = await Future.wait<List<Track>>([ytFuture, jioFuture]);
      bucket.addAll(results[0]);
      bucket.addAll(results[1]);
      return CleanTrackFilter.filterAndDeduplicate(bucket);
    }

    Future<List<Track>> fetchMoodSeedBucket() async {
      if (mood == HomeMoodFilter.all) return const <Track>[];
      final anchor = queries.isNotEmpty
          ? queries.first
          : (langQueries.isNotEmpty ? langQueries.first : 'top');
      final bucket = <Track>[];
      final ytFuture = _resolver.innerTube
          .searchStudioAudio(
            '$anchor ${mood.queryHint}',
            limit: 15,
            cancelToken: cancelToken,
          )
          .timeout(perSourceTimeout, onTimeout: () => const <Track>[])
          .catchError((_) => const <Track>[]);
      final itunesFuture = _fetchItunesArtistTopTracks(
            '$anchor ${mood.queryHint}',
            limit: 10,
            cancelToken: cancelToken,
          )
          .timeout(perSourceTimeout, onTimeout: () => const <Track>[])
          .catchError((_) => const <Track>[]);
      final results = await Future.wait<List<Track>>([ytFuture, itunesFuture]);
      bucket.addAll(results[0]);
      bucket.addAll(results[1]);
      return CleanTrackFilter.filterAndDeduplicate(bucket);
    }

    Future<List<Track>> fetchRadioBucket(String videoId) async {
      try {
        final radio = await _resolver.innerTube
            .fetchRadioMix(
              videoId: videoId,
              cancelToken: cancelToken,
            )
            .timeout(perSourceTimeout);
        return CleanTrackFilter.filterAndDeduplicate(radio.tracks);
      } catch (_) {
        return const [];
      }
    }

    final allBuckets = await Future.wait<List<Track>>([
      for (final artist in queries) fetchArtistBucket(artist),
      for (final lang in langQueries) fetchLanguageBucket(lang),
      for (final vid in radioSeedVideoIds.take(2)) fetchRadioBucket(vid),
      if (mood != HomeMoodFilter.all) fetchMoodSeedBucket(),
    ]);

    final rawCombined = [for (final list in allBuckets) ...list];
    return _interleaveAndShuffleByArtist(rawCombined, random: _random);
  }

  Future<List<Track>> _fetchDeezerArtistTopTracks(
    String artistName, {
    required int limit,
    CancelToken? cancelToken,
  }) async {
    final client = dio;
    if (client == null || artistName.trim().isEmpty) return const [];
    try {
      final searchResp = await client.get<dynamic>(
        'https://api.deezer.com/search/artist',
        queryParameters: {'q': artistName.trim(), 'limit': 3},
        cancelToken: cancelToken,
        options: Options(receiveTimeout: const Duration(seconds: 4)),
      );
      final searchMap = _decodeJsonMap(searchResp.data);
      final list = searchMap?['data'] as List<dynamic>? ?? const [];
      if (list.isEmpty) return const [];
      final targetKey = canonicalArtistKey(artistName);
      Map? chosen;
      for (final item in list.whereType<Map>()) {
        final n = (item['name'] as String? ?? '').trim();
        if (isNearDuplicateArtistKey(canonicalArtistKey(n), targetKey)) {
          chosen = item;
          break;
        }
        chosen ??= item;
      }
      var tracksJson = <dynamic>[];
      final artistId = chosen?['id']?.toString().trim() ?? '';
      if (artistId.isNotEmpty) {
        final topResp = await client.get<dynamic>(
          'https://api.deezer.com/artist/$artistId/top',
          queryParameters: {'limit': limit},
          cancelToken: cancelToken,
          options: Options(receiveTimeout: const Duration(seconds: 5)),
        );
        final topMap = _decodeJsonMap(topResp.data);
        tracksJson = topMap?['data'] as List<dynamic>? ?? const [];
      }

      if (tracksJson.isEmpty) {
        final trackSearchResp = await client.get<dynamic>(
          'https://api.deezer.com/search',
          queryParameters: {'q': 'artist:"${artistName.trim()}"', 'limit': limit},
          cancelToken: cancelToken,
          options: Options(receiveTimeout: const Duration(seconds: 5)),
        );
        final trackSearchMap = _decodeJsonMap(trackSearchResp.data);
        tracksJson = trackSearchMap?['data'] as List<dynamic>? ?? const [];
      }

      final out = <Track>[];
      for (final item in tracksJson.whereType<Map>()) {
        final id = item['id']?.toString().trim() ?? '';
        final title =
            (item['title_short'] as String? ?? item['title'] as String? ?? '')
                .trim();
        final aName =
            ((item['artist'] as Map?)?['name'] as String? ?? artistName).trim();
        final albumMap = item['album'] as Map?;
        final cover =
            (albumMap?['cover_xl'] as String?) ??
            (albumMap?['cover_big'] as String?) ??
            (albumMap?['cover_medium'] as String?);
        final durSec = (item['duration'] as num?)?.toInt() ?? 0;
        if (id.isEmpty || title.isEmpty || aName.isEmpty) continue;
        out.add(
          Track(
            id: 'dz:$id',
            title: title,
            artist: aName,
            album: (albumMap?['title'] as String?)?.trim(),
            durationMs: durSec * 1000,
            artworkUrl: cover,
            source: 'deezer',
            sourceId: id,
          ),
        );
      }
      return out;
    } catch (_) {
      return const [];
    }
  }

  Future<List<Track>> _fetchItunesArtistTopTracks(
    String query, {
    required int limit,
    CancelToken? cancelToken,
  }) async {
    final client = dio;
    if (client == null || query.trim().isEmpty) return const [];
    try {
      final resp = await client.get<dynamic>(
        'https://itunes.apple.com/search',
        queryParameters: {
          'term': query.trim(),
          'media': 'music',
          'entity': 'song',
          'limit': limit,
        },
        cancelToken: cancelToken,
        options: Options(receiveTimeout: const Duration(seconds: 5)),
      );
      final map = _decodeJsonMap(resp.data);
      final results = map?['results'] as List<dynamic>? ?? const [];
      final out = <Track>[];
      for (final item in results.whereType<Map>()) {
        final id = item['trackId']?.toString().trim() ?? '';
        final title = (item['trackName'] as String? ?? '').trim();
        final artist = (item['artistName'] as String? ?? '').trim();
        final album = (item['collectionName'] as String?)?.trim();
        final rawArt = (item['artworkUrl100'] as String? ?? '').trim();
        final hdArt = rawArt.isNotEmpty
            ? rawArt.replaceFirst(RegExp(r'\d+x\d+bb'), '600x600bb')
            : null;
        final durMs = (item['trackTimeMillis'] as num?)?.toInt() ?? 0;
        if (id.isEmpty || title.isEmpty || artist.isEmpty) continue;
        out.add(
          Track(
            id: 'it:$id',
            title: title,
            artist: artist,
            album: album,
            durationMs: durMs,
            artworkUrl: hdArt,
            source: 'itunes',
            sourceId: id,
          ),
        );
      }
      return out;
    } catch (_) {
      return const [];
    }
  }

  static int _moodScoreForTrack(Track t, HomeMoodFilter mood) {
    if (mood == HomeMoodFilter.all) return 0;
    final haystack = '${t.title} ${t.artist} ${t.album ?? ''}'.toLowerCase();
    final keywords = switch (mood) {
      HomeMoodFilter.all => const <String>[],
      HomeMoodFilter.energize => const [
        'run',
        'fire',
        'power',
        'fast',
        'king',
        'go',
        'hype',
        'savage',
        'rush',
        'pump',
        'hero',
        'blinding',
        'jump',
      ],
      HomeMoodFilter.chill => const [
        'chill',
        'acoustic',
        'warm',
        'sun',
        'breeze',
        'slow',
        'easy',
        'ocean',
        'soft',
        'calm',
        'sky',
        'clouds',
      ],
      HomeMoodFilter.party => const [
        'party',
        'dance',
        'club',
        'night',
        'floor',
        'groove',
        'dj',
        'vibe',
        'hits',
        'tonight',
      ],
      HomeMoodFilter.focus => const [
        'instrumental',
        'piano',
        'ambient',
        'focus',
        'theme',
        'score',
        'study',
        'drift',
        'flow',
      ],
      HomeMoodFilter.lateNight => const [
        'night',
        'midnight',
        'after hours',
        'dark',
        'moon',
        'starboy',
        'alone',
        'shadow',
        'dawn',
        'late',
        '2am',
        '3am',
      ],
      HomeMoodFilter.romance => const [
        'love',
        'heart',
        'kiss',
        'lover',
        'forever',
        'darling',
        'ishq',
        'pyaar',
        'dil',
        'kesariya',
        'tere',
      ],
    };
    var score = 0;
    for (final kw in keywords) {
      if (haystack.contains(kw)) score += 3;
    }
    if (mood == HomeMoodFilter.energize &&
        t.durationMs >= 120000 &&
        t.durationMs <= 230000) {
      score += 1;
    } else if (mood == HomeMoodFilter.chill && t.durationMs >= 200000) {
      score += 1;
    }
    return score;
  }

  static List<Track> _rankTracksByMood(List<Track> input, HomeMoodFilter mood) {
    if (mood == HomeMoodFilter.all || input.length <= 1) return input;
    final indexed = [
      for (var i = 0; i < input.length; i++)
        (track: input[i], score: _moodScoreForTrack(input[i], mood), index: i),
    ];
    indexed.sort((a, b) {
      final diff = b.score.compareTo(a.score);
      if (diff != 0) return diff;
      return a.index.compareTo(b.index);
    });
    return indexed.map((e) => e.track).toList(growable: false);
  }

  static String _formatMixArtistsSubtitle(List<Track> tracks) {
    final seen = <String>{};
    final names = <String>[];
    for (final t in tracks) {
      final clean = cleanDisplayArtistName(t.artist);
      final display = clean.isNotEmpty ? clean : t.artist.trim();
      final key = canonicalArtistKey(display);
      if (key.isEmpty || !seen.add(key)) continue;
      names.add(display);
      if (names.length >= 3) break;
    }
    if (names.isEmpty) return 'Picked for your taste';
    if (names.length == 1) return names.first;
    if (names.length == 2) return '${names[0]} & ${names[1]}';
    return '${names[0]}, ${names[1]} & ${names[2]}';
  }

  static List<HomeMix> _buildDailyMixes({
    required List<Track> comfortPool,
    required List<Track> discoveryPool,
    required List<String> seedArtists,
    required HiddenFeedbackSnapshot feedback,
    required HomeMoodFilter mood,
  }) {
    final comfortKeys = {
      for (final t in comfortPool) normalizedTrackKey(t),
    }..removeWhere((k) => k.isEmpty || k == '::');

    final combinedClean = CleanTrackFilter.filterAndDeduplicate([
      ...comfortPool,
      ...discoveryPool,
    ]).where((t) => !feedback.isTrackHidden(t)).toList(growable: false);

    if (combinedClean.length < 3) return const [];

    final rankedPool = mood == HomeMoodFilter.all
        ? combinedClean
        : _rankTracksByMood(combinedClean, mood);

    // Determine up to 4 distinct artist anchors for Daily Mixes 1..4.
    final anchorNames = <String>[];
    final seenAnchors = <String>{};
    for (final raw in [
      ...seedArtists,
      for (final t in rankedPool) t.artist,
    ]) {
      final clean = cleanDisplayArtistName(raw);
      final display = clean.isNotEmpty ? clean : raw.trim();
      final key = canonicalArtistKey(display);
      if (key.isEmpty ||
          feedback.hiddenArtists.contains(key) ||
          !seenAnchors.add(key)) {
        continue;
      }
      anchorNames.add(display);
      if (anchorNames.length >= 8) break;
    }

    final mixCount = rankedPool.length >= 24 ? 4 : 3;
    const targetPerMix = 18;
    final mixes = <HomeMix>[];

    for (var i = 0; i < mixCount; i++) {
      final primaryAnchor = i < anchorNames.length ? anchorNames[i] : null;
      final secondaryAnchor =
          (i + mixCount) < anchorNames.length ? anchorNames[i + mixCount] : null;
      final primaryKey = primaryAnchor != null
          ? canonicalArtistKey(primaryAnchor)
          : '';
      final secondaryKey = secondaryAnchor != null
          ? canonicalArtistKey(secondaryAnchor)
          : '';

      final familiar = <Track>[];
      final fresh = <Track>[];
      final rest = <Track>[];
      final n = rankedPool.length;
      final shift = n > 0 ? (i * math.max<int>(1, n ~/ mixCount)) % n : 0;

      for (var step = 0; step < n; step++) {
        final t = rankedPool[(shift + step) % n];
        final aKey = canonicalArtistKey(t.artist);
        final isAnchor =
            (primaryKey.isNotEmpty &&
                isNearDuplicateArtistKey(aKey, primaryKey)) ||
            (secondaryKey.isNotEmpty &&
                isNearDuplicateArtistKey(aKey, secondaryKey));
        final isFamiliar = comfortKeys.contains(normalizedTrackKey(t));
        if (isAnchor && isFamiliar) {
          familiar.add(t);
        } else if (isAnchor && !isFamiliar) {
          fresh.add(t);
        } else if (isFamiliar) {
          rest.add(t);
        }
      }

      final mixTracks = <Track>[];
      final usedKeys = <String>{};
      bool addTrack(Track t) {
        final k = normalizedTrackKey(t);
        if (k == '::' || !usedKeys.add(k)) return false;
        mixTracks.add(t);
        return true;
      }

      // ~60% familiar + ~40% fresh pattern within targetPerMix.
      var fIdx = 0;
      var dIdx = 0;
      const pattern = [true, true, false, true, false];
      var patIdx = 0;
      while (mixTracks.length < targetPerMix &&
          (fIdx < familiar.length || dIdx < fresh.length)) {
        final wantFamiliar = pattern[patIdx++ % pattern.length];
        if (wantFamiliar && fIdx < familiar.length) {
          addTrack(familiar[fIdx++]);
        } else if (!wantFamiliar && dIdx < fresh.length) {
          addTrack(fresh[dIdx++]);
        } else if (fIdx < familiar.length) {
          addTrack(familiar[fIdx++]);
        } else if (dIdx < fresh.length) {
          addTrack(fresh[dIdx++]);
        }
      }

      for (var step = 0;
          mixTracks.length < targetPerMix && step < n;
          step++) {
        final idx = (shift + step) % n;
        final t = rankedPool[idx];
        addTrack(t);
      }
      if (mixTracks.length < targetPerMix) {
        for (final t in rest) {
          if (mixTracks.length >= targetPerMix) break;
          addTrack(t);
        }
      }

      if (mixTracks.isEmpty) continue;
      mixes.add(
        HomeMix(
          id: 'daily_mix_${i + 1}',
          title: 'Daily Mix ${i + 1}',
          subtitle: _formatMixArtistsSubtitle(mixTracks),
          tracks: mixTracks,
          accentLabel: primaryAnchor,
        ),
      );
    }

    return mixes;
  }

  static List<HomeMix> _buildMoodMixes({
    required List<Track> pool,
    required HiddenFeedbackSnapshot feedback,
    required HomeMoodFilter activeMood,
  }) {
    final cleanPool = CleanTrackFilter.filterAndDeduplicate(
      pool,
    ).where((t) => !feedback.isTrackHidden(t)).toList(growable: false);
    if (cleanPool.length < 3) return const [];

    final definitions = <({HomeMoodFilter filter, String title, String subtitle})>[
      if (activeMood == HomeMoodFilter.focus)
        (
          filter: HomeMoodFilter.focus,
          title: 'Focus Mix',
          subtitle: 'Clean flow for deep work',
        ),
      if (activeMood == HomeMoodFilter.romance)
        (
          filter: HomeMoodFilter.romance,
          title: 'Romance Mix',
          subtitle: 'Warm love songs for your taste',
        ),
      (
        filter: HomeMoodFilter.chill,
        title: 'Chill Mix',
        subtitle: 'Laid-back cuts & acoustic vibes',
      ),
      (
        filter: HomeMoodFilter.energize,
        title: 'Energy Mix',
        subtitle: 'High-tempo anthems & momentum',
      ),
      (
        filter: HomeMoodFilter.party,
        title: 'Party Mix',
        subtitle: 'Upbeat favorites & dance hits',
      ),
      (
        filter: HomeMoodFilter.lateNight,
        title: 'Late Night Mix',
        subtitle: 'After-hours R&B & midnight cuts',
      ),
    ];

    // Keep matching activeMood first when a specific mood chip is selected.
    final ordered = <({HomeMoodFilter filter, String title, String subtitle})>[
      for (final d in definitions)
        if (d.filter == activeMood) d,
      for (final d in definitions)
        if (d.filter != activeMood) d,
    ].take(4).toList(growable: false);

    const targetPerMix = 16;
    final out = <HomeMix>[];
    for (var i = 0; i < ordered.length; i++) {
      final def = ordered[i];
      final ranked = _rankTracksByMood(cleanPool, def.filter);
      final rotated = <Track>[];
      final seen = <String>{};
      final n = ranked.length;
      // Start with top mood-scored hits first, then rotate remainder so mixes differ.
      for (final t in ranked.take(6)) {
        final k = normalizedTrackKey(t);
        if (k != '::' && seen.add(k)) {
          rotated.add(t);
        }
      }
      final offset = n > 0 ? (i * math.max<int>(1, n ~/ 4)) % n : 0;
      for (var step = 0; rotated.length < targetPerMix && step < n; step++) {
        final t = ranked[(offset + step) % n];
        final k = normalizedTrackKey(t);
        if (k != '::' && seen.add(k)) {
          rotated.add(t);
        }
      }
      if (rotated.isEmpty) continue;
      out.add(
        HomeMix(
          id: 'mood_mix_${def.filter.name}',
          title: def.title,
          subtitle: '${def.subtitle} · ${_formatMixArtistsSubtitle(rotated)}',
          tracks: rotated,
          accentLabel: def.filter.label,
        ),
      );
    }
    return out;
  }

  static Map<String, dynamic>? _decodeJsonMap(dynamic raw) {
    if (raw is Map<String, dynamic>) return raw;
    if (raw is Map) return raw.cast<String, dynamic>();
    if (raw is String && raw.trim().isNotEmpty) {
      final decoded = jsonDecode(raw);
      if (decoded is Map<String, dynamic>) return decoded;
      if (decoded is Map) return decoded.cast<String, dynamic>();
    }
    return null;
  }

  /// Shuffles inside each canonical artist bucket and round-robin interleaves
  /// across buckets so Quick Picks never clumps by one artist and feels fresh.
  static List<Track> _interleaveAndShuffleByArtist(
    List<Track> input, {
    required math.Random random,
  }) {
    if (input.length <= 1) return input;
    final buckets = <String, List<Track>>{};
    for (final t in input) {
      final key = canonicalArtistKey(t.artist);
      final bucketKey = key.isNotEmpty ? key : t.id;
      buckets.putIfAbsent(bucketKey, () => <Track>[]).add(t);
    }
    final bucketList = buckets.values.toList(growable: false);
    for (final list in bucketList) {
      if (list.length > 1) list.shuffle(random);
    }
    final shuffledArtists = List<List<Track>>.from(bucketList)..shuffle(random);
    final out = <Track>[];
    final seenKeys = <String>{};
    var depth = 0;
    while (true) {
      var added = false;
      for (final bucket in shuffledArtists) {
        if (depth < bucket.length) {
          final track = bucket[depth];
          final k = normalizedTrackKey(track);
          if (k.isEmpty || seenKeys.add(k)) {
            out.add(track);
          }
          added = true;
        }
      }
      if (!added) break;
      depth++;
    }
    return out;
  }

  static List<Track> _buildTopPicks({
    required List<Track> history,
    required List<Track> favorites,
    required List<Track> discoveryCandidates,
    required Map<String, double> artistScores,
    required HiddenFeedbackSnapshot feedback,
    bool allowStarterFallback = false,
    int limit = 14,
  }) {
    final rotationScored = <String, ({Track track, double score})>{};

    for (var i = 0; i < history.length; i++) {
      final track = history[i];
      if (feedback.isTrackHidden(track)) continue;
      final key = normalizedTrackKey(track);
      if (key == '::') continue;
      final recencyWeight = math.max(0.2, 1.5 - i * 0.04);
      final artistMultiplier = feedback.artistWeightMultiplier(track.artist);
      final existing = rotationScored[key];
      if (existing != null) {
        rotationScored[key] = (
          track: existing.track,
          score: existing.score + (1.0 + recencyWeight * 0.4) * artistMultiplier,
        );
      } else {
        rotationScored[key] = (
          track: track,
          score: (1.0 + recencyWeight) * artistMultiplier,
        );
      }
    }

    for (final fav in favorites) {
      if (feedback.isTrackHidden(fav)) continue;
      final key = normalizedTrackKey(fav);
      if (key == '::') continue;
      final artistMultiplier = feedback.artistWeightMultiplier(fav.artist);
      final existing = rotationScored[key];
      if (existing != null) {
        rotationScored[key] = (
          track: existing.track,
          score: existing.score + 1.2 * artistMultiplier,
        );
      } else {
        rotationScored[key] = (
          track: fav,
          score: 1.8 * artistMultiplier,
        );
      }
    }

    final sortedRotation = rotationScored.values.toList(growable: false)
      ..sort((a, b) => b.score.compareTo(a.score));
    final rotationTracks = _deduplicateAndFilter(
      sortedRotation.map((e) => e.track).toList(growable: false),
      feedback: feedback,
      limit: limit,
      maxPerArtist: 1,
    );

    // Filter & rank unplayed discovery candidates (excluding already heard rotation tracks)
    final rotationKeys = rotationTracks.map(normalizedTrackKey).toSet();
    final combinedPool = [
      ...discoveryCandidates,
      if (allowStarterFallback) ...curatedStarterTracks,
    ];

    final scoredDiscovery = <({Track track, double score})>[];
    for (var i = 0; i < combinedPool.length; i++) {
      final track = combinedPool[i];
      if (feedback.isTrackHidden(track)) continue;
      if (!isEligibleDiscoveryTrack(track)) continue;
      final trackKey = normalizedTrackKey(track);
      if (trackKey == '::' || rotationKeys.contains(trackKey)) continue;

      final artistKey = normalizePrimaryArtist(track.artist);
      final baseAffinity = artistScores[artistKey] ?? 0.5;
      final weight = feedback.artistWeightMultiplier(track.artist);
      final positionDecay = math.max(0.1, 1.0 - i * 0.015);
      final score = (baseAffinity + positionDecay) * weight;
      scoredDiscovery.add((track: track, score: score));
    }

    scoredDiscovery.sort((a, b) => b.score.compareTo(a.score));
    final discoveryTracks = _deduplicateAndFilter(
      scoredDiscovery.map((e) => e.track).toList(growable: false),
      feedback: feedback,
      limit: limit,
      maxPerArtist: 1,
    );

    // Interleave ~60% rotation / ~40% discovery (strict max 1 per canonical artist)
    final targetRotation = (limit * 0.6).round();
    final targetDiscovery = limit - targetRotation;
    final rotSlice = rotationTracks.take(targetRotation).toList();
    final discSlice = discoveryTracks.take(targetDiscovery).toList();

    final out = <Track>[];
    final seenOut = <String>{};
    final outArtistCounts = <String, int>{};
    var r = 0;
    var d = 0;
    const pattern = ['r', 'r', 'd', 'r', 'd'];
    var step = 0;

    bool addIfDiverse(Track t, {int maxPerArtist = 1}) {
      final k = normalizedTrackKey(t);
      if (seenOut.contains(k)) return false;
      final aKey = canonicalArtistKey(t.artist);
      if (aKey.isNotEmpty && (outArtistCounts[aKey] ?? 0) >= maxPerArtist) {
        return false;
      }
      seenOut.add(k);
      if (aKey.isNotEmpty) {
        outArtistCounts[aKey] = (outArtistCounts[aKey] ?? 0) + 1;
      }
      out.add(t);
      return true;
    }

    while (out.length < limit && (r < rotSlice.length || d < discSlice.length)) {
      final slot = pattern[step % pattern.length];
      step++;
      if (slot == 'r' && r < rotSlice.length) {
        addIfDiverse(rotSlice[r++]);
      } else if (slot == 'd' && d < discSlice.length) {
        addIfDiverse(discSlice[d++]);
      } else if (r < rotSlice.length) {
        addIfDiverse(rotSlice[r++]);
      } else if (d < discSlice.length) {
        addIfDiverse(discSlice[d++]);
      }
    }

    if (out.length < limit) {
      for (final t in [...discoveryTracks, ...rotationTracks]) {
        if (out.length >= limit) break;
        addIfDiverse(t);
      }
    }

    return out;
  }

  static List<Track> _deduplicateAndFilter(
    List<Track> tracks, {
    required HiddenFeedbackSnapshot feedback,
    required int limit,
    int? maxPerArtist,
    bool avoidConsecutiveSameArtist = false,
  }) {
    final out = <Track>[];
    final seenIds = <String>{};
    final seenKeys = <String>{};
    final seenArtwork = <String>{};
    final artistCounts = <String, int>{};
    String? lastArtistKey;

    for (final track in tracks) {
      if (out.length >= limit) break;
      if (feedback.isTrackHidden(track)) continue;
      if (seenIds.contains(track.id)) continue;

      final key = normalizedTrackKey(track);
      if (key != '::' && seenKeys.contains(key)) continue;

      final artKey = normalizeArtworkKey(track.artworkUrl);
      if (artKey.isNotEmpty && seenArtwork.contains(artKey)) continue;

      final artistKey = canonicalArtistKey(track.artist);
      if (avoidConsecutiveSameArtist &&
          artistKey.isNotEmpty &&
          artistKey == lastArtistKey) {
        continue;
      }
      if (maxPerArtist != null && artistKey.isNotEmpty) {
        final count = artistCounts[artistKey] ?? 0;
        if (count >= maxPerArtist) continue;
        artistCounts[artistKey] = count + 1;
      }

      seenIds.add(track.id);
      if (key != '::') seenKeys.add(key);
      if (artKey.isNotEmpty) seenArtwork.add(artKey);
      lastArtistKey = artistKey;
      final cleanArt = ArtworkUpgradeService.isOfficialSquareArtwork(track.artworkUrl)
          ? track.artworkUrl
          : null;
      out.add(cleanArt == track.artworkUrl ? track : Track(
        id: track.id,
        title: track.title,
        artist: track.artist,
        album: track.album,
        durationMs: track.durationMs,
        artworkUrl: cleanArt,
        source: track.source,
        sourceId: track.sourceId,
        localPath: track.localPath,
        createdAt: track.createdAt,
      ));
    }

    return out;
  }

  static List<ArtistSpotlight> _collectArtistDisplayInfo({
    required List<Track> history,
    required List<Track> favorites,
    required Map<String, double> artistScores,
    required HiddenFeedbackSnapshot feedback,
  }) {
    final displayByKey = <String, ({String name, String? art})>{};

    for (final t in [...favorites, ...history]) {
      final normKey = normalizePrimaryArtist(t.artist);
      final canonKey = canonicalArtistKey(t.artist);
      if (canonKey.isEmpty ||
          feedback.hiddenArtists.contains(normKey) ||
          feedback.hiddenArtists.contains(canonKey)) {
        continue;
      }
      final cleanedName = cleanDisplayArtistName(t.artist);
      if (cleanedName.isEmpty) continue;

      final existing = displayByKey[canonKey];
      if (existing == null) {
        displayByKey[canonKey] = (name: cleanedName, art: t.artworkUrl);
      } else if ((existing.art == null || existing.art!.isEmpty) &&
          t.artworkUrl != null &&
          t.artworkUrl!.isNotEmpty) {
        displayByKey[canonKey] = (name: existing.name, art: t.artworkUrl);
      }
    }

    final rawList = <ArtistSpotlight>[];
    final scoresByCanon = <String, double>{};
    artistScores.forEach((key, score) {
      final canon = canonicalArtistKey(key);
      if (canon.isNotEmpty) {
        scoresByCanon[canon] = math.max(scoresByCanon[canon] ?? 0.0, score);
      }
    });
    displayByKey.forEach((canonKey, meta) {
      final score = scoresByCanon[canonKey] ?? 0.0;
      if (score <= 0) return;
      rawList.add(
        ArtistSpotlight(
          name: meta.name,
          artworkUrl: meta.art,
          score: score,
          isStarter: false,
        ),
      );
    });

    final deduplicated = deduplicateArtistEntries<ArtistSpotlight>(
      rawList,
      nameOf: (a) => a.name,
      artworkOf: (a) => a.artworkUrl,
      scoreOf: (a) => a.score,
      onMerge: (winner, loser) {
        final mergedScore = math.max(winner.score, loser.score);
        final art =
            (winner.artworkUrl != null && winner.artworkUrl!.trim().isNotEmpty)
                ? winner.artworkUrl
                : loser.artworkUrl;
        return ArtistSpotlight(
          name: winner.name,
          artworkUrl: art,
          score: mergedScore,
          isStarter: winner.isStarter && loser.isStarter,
        );
      },
    )..sort((a, b) => b.score.compareTo(a.score));

    return deduplicated.take(10).toList(growable: false);
  }

  static List<ArtistSpotlight> _buildStarterArtistsWithArt({
    required List<Track> candidates,
    required HiddenFeedbackSnapshot feedback,
  }) {
    final artByArtist = <String, String>{};
    for (final t in candidates) {
      final art = t.artworkUrl?.trim();
      if (art == null || art.isEmpty) continue;
      final canonKey = canonicalArtistKey(t.artist);
      if (canonKey.isEmpty) continue;
      artByArtist.putIfAbsent(canonKey, () => art);
    }

    final list = starterArtists
        .where(
          (a) =>
              !feedback.hiddenArtists.contains(normalizePrimaryArtist(a.name)) &&
              !feedback.hiddenArtists.contains(canonicalArtistKey(a.name)),
        )
        .map(
          (a) => ArtistSpotlight(
            name: a.name,
            artworkUrl: artByArtist[canonicalArtistKey(a.name)],
            isStarter: true,
          ),
        );

    return deduplicateArtistEntries<ArtistSpotlight>(
      list,
      nameOf: (a) => a.name,
      artworkOf: (a) => a.artworkUrl,
    );
  }

  Future<List<Track>> _sanitizeExistingArtworks(List<Track> input) async {
    if (input.isEmpty) return input;
    final out = <Track>[];
    for (final rawTrack in input) {
      var art = rawTrack.artworkUrl?.trim() ?? '';
      if (!ArtworkUpgradeService.isOfficialSquareArtwork(art)) {
        art = '';
      }
      if (art.isNotEmpty) {
        final uri = Uri.tryParse(art);
        if (uri != null && uri.scheme == 'file') {
          try {
            if (!await File(uri.toFilePath()).exists()) {
              art = '';
            }
          } catch (_) {
            art = '';
          }
        } else if (art.startsWith('/') ||
            RegExp(r'^[A-Za-z]:\\').hasMatch(art)) {
          try {
            if (!await File(art).exists()) {
              art = '';
            }
          } catch (_) {
            art = '';
          }
        }
      }
      final sanitized = art.isEmpty
          ? Track(
              id: rawTrack.id,
              title: rawTrack.title,
              artist: rawTrack.artist,
              album: rawTrack.album,
              durationMs: rawTrack.durationMs,
              artworkUrl: null,
              source: rawTrack.source,
              sourceId: rawTrack.sourceId,
              localPath: rawTrack.localPath,
              createdAt: rawTrack.createdAt,
            )
          : rawTrack;
      out.add(sanitized);
    }
    return out;
  }
}
