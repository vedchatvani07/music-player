import 'dart:async';
import 'dart:convert';
import '../../core/system/offline_mode_controller.dart';
import 'dart:math' as math;

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../audio/audio_providers.dart';
import '../../core/recommendations/clean_track_filter.dart';
import '../../data/db/daos/library_dao.dart';
import '../../data/db/daos/settings_dao.dart';
import '../../data/models/track.dart';
import '../../data/providers/innertube_provider.dart';
import '../../data/providers/jiosaavn_provider.dart';

class NewReleaseEntry {
  const NewReleaseEntry({
    required this.id,
    required this.collectionId,
    required this.title,
    required this.artist,
    required this.artworkUrl,
    required this.releaseDateIso,
    required this.releasedAtMs,
    required this.kind,
    required this.track,
  });

  final String id;
  final int collectionId;
  final String title;
  final String artist;
  final String artworkUrl;
  final String releaseDateIso;
  final int releasedAtMs;
  final String kind; // Single | EP | Album
  final Track track;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'id': id,
    'collectionId': collectionId,
    'title': title,
    'artist': artist,
    'artworkUrl': artworkUrl,
    'releaseDateIso': releaseDateIso,
    'releasedAtMs': releasedAtMs,
    'kind': kind,
    'track': track.toJson(),
  };

  factory NewReleaseEntry.fromJson(Map<String, dynamic> json) {
    return NewReleaseEntry(
      id: json['id']?.toString() ?? '',
      collectionId: (json['collectionId'] as num?)?.toInt() ?? 0,
      title: json['title']?.toString() ?? '',
      artist: json['artist']?.toString() ?? '',
      artworkUrl: json['artworkUrl']?.toString() ?? '',
      releaseDateIso: json['releaseDateIso']?.toString() ?? '',
      releasedAtMs: (json['releasedAtMs'] as num?)?.toInt() ?? 0,
      kind: json['kind']?.toString() ?? 'Single',
      track: Track.fromJson(
        (json['track'] as Map?)?.cast<String, dynamic>() ?? const {},
      ),
    );
  }
}

class NewReleaseRadarService {
  NewReleaseRadarService({
    required this.settingsDao,
    required this.libraryDao,
    Dio? dio,
    this.innerTube,
    this.jioSaavn,
  }) : _dio = dio ??
           Dio(
             BaseOptions(
               connectTimeout: const Duration(seconds: 4),
               receiveTimeout: const Duration(seconds: 4),
             ),
           );

  final SettingsDao settingsDao;
  final LibraryDao libraryDao;
  final Dio _dio;
  final InnerTubeProvider? innerTube;
  final JioSaavnProvider? jioSaavn;

  static const String _cacheKey = 'melo_mobile_new_release_radar_v2';
  static const int _sixHoursMs = 6 * 60 * 60 * 1000;
  static const int _sixtyDaysMs = 60 * 24 * 60 * 60 * 1000;
  static const int _maxAlbumTracks = 22;

  static final RegExp _dirtyReleaseRe = RegExp(
    r'\b('
    r'wedding|bollywood|hits|best\s+of|greatest|collection|anthology|jukebox|'
    r'non[-\s]?stop|party\s+mix|mashup|remix|lofi|lo[-\s]?fi|slowed|reverb|'
    r'karaoke|instrumental|tribute|cover|playlist|top\s+10|top\s+20|top\s+50|'
    r'essentials|superhits|evergreen|unplugged|deluxe\s+reissue|'
    r'anniversary\s+edition|remastered|various|compilation|soundtrack\s+hits|'
    r'romantic\s+songs|sad\s+songs|love\s+songs|'
    r'8d\s+audio|nightcore|ringtone|status|live\s+at|live\s+from|concert'
    r')\b',
    caseSensitive: false,
  );

  static final RegExp _oldYearRe = RegExp(r'\b(199\d|200\d|201\d|202[0-4])\b');

  static String normalizeArtistName(String raw) {
    return raw
        .trim()
        .toLowerCase()
        .replaceAll(RegExp(r'[^\w\s\u0900-\u097f\u0a00-\u0a7f]'), ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .replaceFirst(RegExp(r'^the\s+'), '')
        .trim();
  }

  static String extractPrimaryArtist(String raw) {
    return raw
        .split(RegExp(r'\s*(?:,|&|\bfeat\.?\b|\bft\.?\b|\bx\b|/)\s*', caseSensitive: false))
        .first
        .trim();
  }

  static bool isValidArtistCredit(String rawCredit, String targetArtist) {
    final cleanCredit = rawCredit.trim();
    if (cleanCredit.isEmpty) return false;
    final lowerCredit = cleanCredit.toLowerCase();
    if (lowerCredit.contains('various artists')) return false;
    final listedArtists = cleanCredit
        .split(RegExp(r'\s*[,&]\s*'))
        .where((s) => s.trim().isNotEmpty)
        .toList();
    if (listedArtists.length >= 3) return false;

    final normTarget = normalizeArtistName(targetArtist);
    if (normTarget.isEmpty) return false;
    final normFull = normalizeArtistName(cleanCredit);
    final normPrimary = normalizeArtistName(extractPrimaryArtist(cleanCredit));
    return normFull == normTarget || normPrimary == normTarget;
  }

  static bool isCleanReleaseMetadata({
    required String artistName,
    required String targetArtist,
    required String collectionName,
    required String releaseDateIso,
    required int trackCount,
    required int nowMs,
    String copyright = '',
  }) {
    if (!isValidArtistCredit(artistName, targetArtist)) return false;
    if (trackCount <= 0 || trackCount > _maxAlbumTracks) return false;
    if (!isWithinWindow(releaseDateIso, nowMs: nowMs, maxAgeDays: 60)) {
      return false;
    }
    if (_dirtyReleaseRe.hasMatch(collectionName)) return false;
    if (_oldYearRe.hasMatch('$collectionName $copyright')) return false;
    final cleanTitle = cleanReleaseTitle(collectionName);
    if (cleanTitle.isEmpty) return false;

    final candidate = Track(
      id: 'radar_check',
      title: cleanTitle,
      artist: artistName,
      album: collectionName,
      durationMs: 210000,
      source: 'youtube',
      sourceId: '',
    );
    return CleanTrackFilter.isCleanOriginal(candidate);
  }

  static String cleanReleaseTitle(String rawTitle) {
    return rawTitle
        .replaceFirst(RegExp(r'\s*-\s*(Single|EP)$', caseSensitive: false), '')
        .trim();
  }

  static String classifyKind(String title, int trackCount) {
    if (RegExp(r'\bEP\b', caseSensitive: false).hasMatch(title) ||
        (trackCount >= 3 && trackCount <= 6)) {
      return 'EP';
    }
    if (trackCount <= 2) return 'Single';
    return 'Album';
  }

  static bool isWithinWindow(
    String releaseDateIso, {
    required int nowMs,
    int maxAgeDays = 60,
  }) {
    final dt = DateTime.tryParse(releaseDateIso);
    if (dt == null) return false;
    final ts = dt.millisecondsSinceEpoch;
    final ageMs = nowMs - ts;
    return ageMs >= -36 * 3600 * 1000 && ageMs <= maxAgeDays * 86400 * 1000;
  }

  static bool _looksIndianContext(String title, String artist) {
    final text = '$title $artist'.toLowerCase();
    return RegExp(
      r'[\u0900-\u097f\u0a00-\u0a7f]|\b(arijit|karan\s*aujla|diljit|pritam|ap\s*dhillon|shubh|sidhu|moose\s*wala|anirudh|rahman|shreya|sunidhi|badshah|honey\s*singh|raftaar|kr\$na|king|javed|atif)\b',
    ).hasMatch(text);
  }

  Future<List<NewReleaseEntry>> fetchRadar({
    required List<String> seedArtists,
    bool forceRefresh = false,
    int? nowMs,
  }) async {
    final now = nowMs ?? DateTime.now().millisecondsSinceEpoch;
    final cleanArtists = <String>[];
    final seen = <String>{};
    for (final raw in seedArtists) {
      final primary = raw.split(RegExp(r'[,/&]')).first.trim();
      final key = normalizeArtistName(primary);
      if (primary.isEmpty || key.isEmpty || seen.contains(key)) continue;
      seen.add(key);
      cleanArtists.add(primary);
      if (cleanArtists.length >= 15) break;
    }

    if (cleanArtists.isEmpty) return const <NewReleaseEntry>[];
    final cacheSignature = cleanArtists.map(normalizeArtistName).join('|');

    if (!forceRefresh) {
      final cachedRaw = await settingsDao.getSetting(_cacheKey);
      if (cachedRaw != null && cachedRaw.isNotEmpty) {
        try {
          final parsed = jsonDecode(cachedRaw);
          if (parsed is Map &&
              parsed['key'] == cacheSignature &&
              now - ((parsed['fetchedAtMs'] as num?)?.toInt() ?? 0) <
                  _sixHoursMs) {
            final items = (parsed['items'] as List? ?? const [])
                .whereType<Map>()
                .map((m) => NewReleaseEntry.fromJson(m.cast<String, dynamic>()))
                .where((e) => now - e.releasedAtMs <= _sixtyDaysMs)
                .where((e) => !_dirtyReleaseRe.hasMatch(e.title))
                .where((e) => !_oldYearRe.hasMatch(e.title))
                .toList();
            if (items.isNotEmpty) return items;
          }
        } catch (_) {}
      }
    }

    if (OfflineGuard.isActive) {
      return const <NewReleaseEntry>[];
    }

    final results = await Future.wait(
      cleanArtists.map((a) => _fetchForArtist(a, now)),
    );
    final byId = <String, NewReleaseEntry>{};
    for (final list in results) {
      for (final item in list) {
        byId.putIfAbsent(item.id, () => item);
      }
    }

    final sorted = byId.values.toList()
      ..sort((a, b) => b.releasedAtMs.compareTo(a.releasedAtMs));
    final clipped = sorted.take(20).toList();

    try {
      await settingsDao.setSetting(
        _cacheKey,
        jsonEncode(<String, dynamic>{
          'key': cacheSignature,
          'fetchedAtMs': now,
          'items': clipped.map((e) => e.toJson()).toList(),
        }),
      );
    } catch (_) {}

    return clipped;
  }

  Future<int?> _resolveOfficialArtistId(String artistName) async {
    final response = await _dio
        .get<dynamic>(
          'https://itunes.apple.com/search',
          queryParameters: <String, dynamic>{
            'term': artistName,
            'media': 'music',
            'entity': 'musicArtist',
            'limit': 5,
          },
        )
        .timeout(const Duration(seconds: 4));

    var body = response.data;
    if (body is String) {
      body = jsonDecode(body);
    }
    if (body is! Map) return null;
    final rows = (body['results'] as List?) ?? const [];
    final normTarget = normalizeArtistName(artistName);
    for (final row in rows.whereType<Map>()) {
      final candidateName = row['artistName']?.toString() ?? '';
      if (normalizeArtistName(candidateName) == normTarget) {
        final artistId = (row['artistId'] as num?)?.toInt();
        if (artistId != null && artistId > 0) return artistId;
      }
    }
    return null;
  }

  Future<List<NewReleaseEntry>> _fetchForArtist(
    String artistName,
    int nowMs,
  ) async {
    try {
      final artistId = await _resolveOfficialArtistId(artistName);
      if (artistId == null) return const <NewReleaseEntry>[];

      final response = await _dio
          .get<dynamic>(
            'https://itunes.apple.com/lookup',
            queryParameters: <String, dynamic>{
              'id': artistId,
              'entity': 'album',
              'limit': 12,
            },
          )
          .timeout(const Duration(seconds: 4));

      var body = response.data;
      if (body is String) {
        body = jsonDecode(body);
      }
      if (body is! Map) return const <NewReleaseEntry>[];
      final rows = (body['results'] as List?) ?? const [];
      final out = <NewReleaseEntry>[];

      for (final row in rows.whereType<Map>()) {
        final wrapperType = (row['wrapperType'] ?? '').toString().toLowerCase();
        if (wrapperType.isNotEmpty && wrapperType != 'collection') continue;

        final colArtist = row['artistName']?.toString().trim() ?? '';
        final rawTitle = row['collectionName']?.toString().trim() ?? '';
        final releaseDateIso = row['releaseDate']?.toString() ?? '';
        final trackCount = (row['trackCount'] as num?)?.toInt() ?? 0;
        final copyright = row['copyright']?.toString() ?? '';

        if (!isCleanReleaseMetadata(
          artistName: colArtist,
          targetArtist: artistName,
          collectionName: rawTitle,
          releaseDateIso: releaseDateIso,
          trackCount: trackCount,
          nowMs: nowMs,
          copyright: copyright,
        )) {
          continue;
        }

        final title = cleanReleaseTitle(rawTitle);
        final releasedAtMs =
            DateTime.tryParse(releaseDateIso)?.millisecondsSinceEpoch ?? 0;
        final rawArt =
            (row['artworkUrl100'] ?? row['artworkUrl60'])?.toString() ?? '';
        final artworkUrl = rawArt.replaceFirst(
          RegExp(r'100x100bb', caseSensitive: false),
          '600x600bb',
        );
        final collectionId = (row['collectionId'] as num?)?.toInt() ?? 0;
        final kind = classifyKind(rawTitle, trackCount);

        final candidate = Track(
          id: 'itunes-rel-${collectionId != 0 ? collectionId : title.hashCode.abs()}',
          title: title,
          artist: colArtist,
          album: rawTitle,
          durationMs: 210 * 1000,
          artworkUrl: artworkUrl.isNotEmpty ? artworkUrl : null,
          source: 'youtube',
          sourceId: '',
        );

        out.add(
          NewReleaseEntry(
            id: '${normalizeArtistName(colArtist)}::${title.toLowerCase()}',
            collectionId: collectionId,
            title: title,
            artist: colArtist,
            artworkUrl: artworkUrl,
            releaseDateIso: releaseDateIso,
            releasedAtMs: releasedAtMs,
            kind: kind,
            track: candidate,
          ),
        );
      }
      return out;
    } catch (_) {
      return const <NewReleaseEntry>[];
    }
  }

  Track? _pickBestResolvedCandidate(
    List<Track> candidates,
    String targetTitle,
    String targetArtist, {
    String? album,
    String? fallbackArtworkUrl,
  }) {
    final normTitle = normalizeArtistName(targetTitle);
    final normArtist = normalizeArtistName(extractPrimaryArtist(targetArtist));
    Track? fallback;
    for (final t in candidates) {
      if (!CleanTrackFilter.isCleanOriginal(t)) continue;
      if (t.sourceId.trim().isEmpty) continue;
      fallback ??= t;
      final tTitle = normalizeArtistName(t.title);
      final tArtist = normalizeArtistName(extractPrimaryArtist(t.artist));
      if (tTitle.contains(normTitle) &&
          (normArtist.isEmpty ||
              tArtist.contains(normArtist) ||
              normArtist.contains(tArtist))) {
        return t.copyWith(
          album: (t.album != null && t.album!.isNotEmpty) ? t.album : album,
          artworkUrl:
              (t.artworkUrl != null && t.artworkUrl!.trim().isNotEmpty)
                  ? t.artworkUrl
                  : (fallbackArtworkUrl != null &&
                          fallbackArtworkUrl.isNotEmpty
                      ? fallbackArtworkUrl
                      : null),
        );
      }
    }
    if (fallback == null) return null;
    return fallback.copyWith(
      album: (fallback.album != null && fallback.album!.isNotEmpty)
          ? fallback.album
          : album,
      artworkUrl:
          (fallback.artworkUrl != null &&
                  fallback.artworkUrl!.trim().isNotEmpty)
              ? fallback.artworkUrl
              : (fallbackArtworkUrl != null && fallbackArtworkUrl.isNotEmpty
                  ? fallbackArtworkUrl
                  : null),
    );
  }

  Future<Track?> resolveSingleTrack({
    required String title,
    required String artist,
    String? album,
    String? artworkUrl,
  }) async {
    final cleanTitle = cleanReleaseTitle(title);
    final primaryArtist = extractPrimaryArtist(artist);
    final query = '$cleanTitle $primaryArtist'.trim();
    if (query.isEmpty) return null;

    final yt = innerTube;
    final js = jioSaavn;
    final preferJioFallbackFirst = _looksIndianContext(cleanTitle, primaryArtist);

    Future<Track?> tryYouTube() async {
      if (yt == null) return null;
      try {
        final candidates = await yt
            .searchStudioAudio(query, limit: 6)
            .timeout(const Duration(seconds: 5));
        return _pickBestResolvedCandidate(
          candidates,
          cleanTitle,
          primaryArtist,
          album: album,
          fallbackArtworkUrl: artworkUrl,
        );
      } catch (_) {
        return null;
      }
    }

    Future<Track?> tryJioSaavn() async {
      if (js == null) return null;
      try {
        final candidates = await js
            .search(query, limit: 6)
            .timeout(const Duration(seconds: 5));
        return _pickBestResolvedCandidate(
          candidates,
          cleanTitle,
          primaryArtist,
          album: album,
          fallbackArtworkUrl: artworkUrl,
        );
      } catch (_) {
        return null;
      }
    }

    final first = await tryYouTube();
    if (first != null) return first;
    if (preferJioFallbackFirst || js != null) {
      return tryJioSaavn();
    }
    return null;
  }

  /// Resolves a [NewReleaseEntry] into immediately playable track(s):
  /// - Single: resolves the studio audio track directly via InnerTube / JioSaavn.
  /// - Album / EP: fetches official tracklist from iTunes Lookup, resolves Track 1
  ///   immediately, and appends the rest of the album for continuous queueing.
  Future<List<Track>> resolvePlayableTracksForRelease(
    NewReleaseEntry entry,
  ) async {
    if (entry.kind == 'Single' || entry.collectionId <= 0) {
      final track = await resolveSingleTrack(
        title: entry.title,
        artist: entry.artist,
        album: entry.track.album ?? entry.title,
        artworkUrl: entry.artworkUrl,
      );
      return track != null ? <Track>[track] : const <Track>[];
    }

    final albumSongs = <({String title, String artist, int durationMs})>[];
    try {
      final response = await _dio
          .get<dynamic>(
            'https://itunes.apple.com/lookup',
            queryParameters: <String, dynamic>{
              'id': entry.collectionId,
              'entity': 'song',
            },
          )
          .timeout(const Duration(seconds: 4));

      var body = response.data;
      if (body is String) {
        body = jsonDecode(body);
      }
      if (body is Map) {
        final rawRows = (body['results'] as List?) ?? const [];
        final songRows = rawRows
            .whereType<Map>()
            .where((r) =>
                (r['wrapperType']?.toString().toLowerCase() == 'track' ||
                    r['kind']?.toString().toLowerCase() == 'song') &&
                (r['trackName']?.toString().trim().isNotEmpty ?? false))
            .toList()
          ..sort((a, b) {
            final discCmp = ((a['discNumber'] as num?)?.toInt() ?? 1)
                .compareTo((b['discNumber'] as num?)?.toInt() ?? 1);
            if (discCmp != 0) return discCmp;
            return ((a['trackNumber'] as num?)?.toInt() ?? 0)
                .compareTo((b['trackNumber'] as num?)?.toInt() ?? 0);
          });

        for (final row in songRows.take(_maxAlbumTracks)) {
          final songTitle = row['trackName']?.toString().trim() ?? '';
          if (songTitle.isEmpty) continue;
          final songArtist =
              (row['artistName']?.toString().trim().isNotEmpty ?? false)
                  ? row['artistName'].toString().trim()
                  : entry.artist;
          final durMs = math.max(
            0,
            (row['trackTimeMillis'] as num?)?.toInt() ?? 210000,
          );
          albumSongs.add((
            title: songTitle,
            artist: songArtist,
            durationMs: durMs,
          ));
        }
      }
    } catch (_) {}

    if (albumSongs.isEmpty) {
      final single = await resolveSingleTrack(
        title: entry.title,
        artist: entry.artist,
        album: entry.track.album ?? entry.title,
        artworkUrl: entry.artworkUrl,
      );
      return single != null ? <Track>[single] : const <Track>[];
    }

    Track? firstResolved;
    var firstIdx = 0;
    for (var i = 0; i < math.min(2, albumSongs.length); i++) {
      final candidate = albumSongs[i];
      final resolved = await resolveSingleTrack(
        title: candidate.title,
        artist: candidate.artist,
        album: entry.title,
        artworkUrl: entry.artworkUrl,
      );
      if (resolved != null) {
        firstResolved = resolved;
        firstIdx = i;
        break;
      }
    }
    if (firstResolved == null) return const <Track>[];

    final out = <Track>[firstResolved];
    for (var i = firstIdx + 1; i < albumSongs.length; i++) {
      final song = albumSongs[i];
      out.add(
        Track(
          id: 'itunes-song-${entry.collectionId}-$i',
          title: song.title,
          artist: song.artist,
          album: entry.title,
          durationMs: song.durationMs,
          artworkUrl: entry.artworkUrl.isNotEmpty ? entry.artworkUrl : null,
          source: 'spotify_import',
          sourceId: '',
        ),
      );
    }
    return out;
  }
}

final newReleaseRadarServiceProvider = Provider<NewReleaseRadarService>((ref) {
  final resolver = ref.watch(streamResolverProvider);
  return NewReleaseRadarService(
    settingsDao: ref.watch(settingsDaoProvider),
    libraryDao: ref.watch(libraryDaoProvider),
    innerTube: resolver.innerTube,
    jioSaavn: resolver.jioSaavn,
  );
});

final newReleaseRadarProvider = FutureProvider<List<NewReleaseEntry>>((
  ref,
) async {
  final favArtists = await ref.watch(libraryDaoProvider).getFavoriteArtists();
  final taste = await ref.watch(userTasteProfileProvider.future);
  final history = await ref.watch(libraryDaoProvider).getRecentHistory(limit: 25);

  final seeds = <String>[
    ...favArtists.map((a) => a.artistName),
    ...taste.seedArtists,
    ...history.map((t) => t.artist),
  ];

  // Cold-start guard: only show New Release Radar when user has real taste/library signals
  if (favArtists.isEmpty && history.isEmpty && taste.seedArtists.isEmpty) {
    return const <NewReleaseEntry>[];
  }
  return ref.read(newReleaseRadarServiceProvider).fetchRadar(seedArtists: seeds);
});
