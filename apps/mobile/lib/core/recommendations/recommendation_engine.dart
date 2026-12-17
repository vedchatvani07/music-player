import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:drift/drift.dart' show Variable;

import '../../data/db/app_database.dart';
import '../../data/db/daos/library_dao.dart';
import '../../data/models/track.dart';
import '../services/artwork_upgrade_service.dart';
import '../utils/private_session_state.dart';
import '../utils/track_normalization.dart';
import 'clean_track_filter.dart';

/// Four local time-of-day listening buckets used for contextual taste affinity.
enum TimeOfDayBucket {
  morning('morning'),     // 05:00 - 11:59
  afternoon('afternoon'), // 12:00 - 16:59
  evening('evening'),     // 17:00 - 21:59
  lateNight('late_night'); // 22:00 - 04:59

  const TimeOfDayBucket(this.storageId);

  final String storageId;

  static TimeOfDayBucket fromDateTime(DateTime dt) {
    final h = dt.hour;
    if (h >= 5 && h < 12) return TimeOfDayBucket.morning;
    if (h >= 12 && h < 17) return TimeOfDayBucket.afternoon;
    if (h >= 17 && h < 22) return TimeOfDayBucket.evening;
    return TimeOfDayBucket.lateNight;
  }
}

/// Persisted onboarding / user taste seed selections stored cleanly in Drift.
class UserTasteProfile {
  const UserTasteProfile({
    this.languages = const <String>[],
    this.seedArtists = const <String>[],
    this.updatedAtMs = 0,
  });

  final List<String> languages;
  final List<String> seedArtists;
  final int updatedAtMs;

  bool get isEmpty => languages.isEmpty && seedArtists.isEmpty;
}

/// Curated starter languages & regional artist catalog used cleanly by Onboarding
/// and Taste Editor when building initial recommendations without cloud accounts.
abstract final class OnboardingTasteCatalog {
  static const List<String> languages = <String>[
    'English',
    'Hindi',
    'Punjabi',
    'Gujarati',
    'Tamil',
    'Telugu',
    'Marathi',
    'Bengali',
    'Kannada',
    'Malayalam',
    'Korean',
    'Spanish',
  ];

  static const Map<String, List<({String name, String artworkUrl})>>
  artistsByLanguage = <String, List<({String name, String artworkUrl})>>{
    'English': [
      (name: 'The Weeknd', artworkUrl: ''),
      (name: 'Ed Sheeran', artworkUrl: ''),
      (name: 'Daft Punk', artworkUrl: ''),
      (name: 'Billie Eilish', artworkUrl: ''),
      (name: 'Dua Lipa', artworkUrl: ''),
    ],
    'Hindi': [
      (name: 'Arijit Singh', artworkUrl: ''),
      (name: 'Pritam', artworkUrl: ''),
      (name: 'Shreya Ghoshal', artworkUrl: ''),
      (name: 'Vishal-Shekhar', artworkUrl: ''),
      (name: 'Atif Aslam', artworkUrl: ''),
    ],
    'Punjabi': [
      (name: 'Diljit Dosanjh', artworkUrl: ''),
      (name: 'AP Dhillon', artworkUrl: ''),
      (name: 'Karan Aujla', artworkUrl: ''),
      (name: 'Sidhu Moose Wala', artworkUrl: ''),
    ],
    'Gujarati': [
      (name: 'Aditya Gadhvi', artworkUrl: ''),
      (name: 'Jigardan Gadhavi', artworkUrl: ''),
      (name: 'Kinjal Dave', artworkUrl: ''),
    ],
    'Tamil': [
      (name: 'Anirudh Ravichander', artworkUrl: ''),
      (name: 'A.R. Rahman', artworkUrl: ''),
    ],
    'Telugu': [
      (name: 'Devi Sri Prasad', artworkUrl: ''),
      (name: 'Thaman S', artworkUrl: ''),
    ],
    'Marathi': [
      (name: 'Ajay-Atul', artworkUrl: ''),
    ],
    'Bengali': [
      (name: 'Anupam Roy', artworkUrl: ''),
    ],
    'Kannada': [
      (name: 'Vijay Prakash', artworkUrl: ''),
    ],
    'Malayalam': [
      (name: 'K.S. Chithra', artworkUrl: ''),
    ],
    'Korean': [
      (name: 'BTS', artworkUrl: ''),
      (name: 'BLACKPINK', artworkUrl: ''),
    ],
    'Spanish': [
      (name: 'Bad Bunny', artworkUrl: ''),
      (name: 'Shakira', artworkUrl: ''),
    ],
  };

  /// Builds a deduplicated visual list of curated artists filtered dynamically by
  /// [selectedLanguages] (defaulting to a balanced pan-language mix if empty).
  static List<({String name, String artworkUrl})> curatedArtistsForLanguages(
    List<String> selectedLanguages,
  ) {
    final langs = selectedLanguages.isNotEmpty
        ? selectedLanguages
        : const ['English', 'Hindi', 'Punjabi'];
    final out = <({String name, String artworkUrl})>[];
    final seen = <String>{};
    for (final lang in langs) {
      final list = artistsByLanguage[lang] ?? const [];
      for (final item in list) {
        final key = canonicalArtistKey(item.name);
        if (seen.add(key)) {
          out.add(item);
        }
      }
    }
    return out;
  }
}

/// Pure on-device recommendation & signal engine:
/// 1. Signal-weighted scoring (quick skip -2.0, >=80% complete +3.0,
///    replay +4.0, like/playlist +5.0, download +7.0)
/// 2. 18-day exponential recency decay
/// 3. Rolling 3-song session mood coherence
/// 4. 4 local time-of-day taste buckets
/// 5. 80 / 20 comfort-vs-discovery balancing + anti-repeat & impression cooldown
/// 6. Instant "Less like this" negative steering with Undo support
class RecommendationEngine {
  RecommendationEngine({
    required this._db,
    required this._libraryDao,
    DateTime Function()? nowProvider,
  }) : _nowProvider = nowProvider ?? DateTime.now;

  static const double weightQuickSkip = -2.5;
  static const double weightPartialPlay = 0.5;
  static const double weightCompletedPlay = 3.0;
  static const double weightSessionReplay = 4.0;
  static const double weightLikedOrPlaylist = 5.0;
  static const double weightDownloaded = 7.0;
  static const double weightDismissedTrack = -15.0;
  static const double halfLifeDays = 18.0;
  static const double bayesianSmoothingM = 4.0;
  static const Duration coListeningMaxGap = Duration(minutes: 15);

  final AppDatabase _db;
  final LibraryDao _libraryDao;
  final DateTime Function() _nowProvider;

  final List<Track> _sessionMoodWindow = <Track>[];
  final List<String> _antiRepeatKeys = <String>[];
  final Map<String, int> _sessionTrackPlays = <String, int>{};
  final StreamController<void> _tasteUpdateController =
      StreamController<void>.broadcast();
  bool _libraryBootstrapped = false;

  Track? _lastCompletedTrack;
  DateTime? _lastCompletedAt;

  /// Broadcasts whenever significant engagement, feedback, or taste profile
  /// updates happen so Home shelves can refresh cleanly on next visit.
  Stream<void> get onTasteUpdated => _tasteUpdateController.stream;

  void _notifyTasteUpdated() {
    if (!_tasteUpdateController.isClosed) {
      _tasteUpdateController.add(null);
    }
  }

  /// Releases internal broadcast resources.
  Future<void> dispose() async {
    await _tasteUpdateController.close();
  }

  List<Track> get sessionMoodWindow => List.unmodifiable(_sessionMoodWindow);

  /// Updates the rolling 3-song session mood and anti-repeat window.
  void recordTrackStarted(Track track) {
    if (PrivateSessionGuard.isActive) return;
    final key = normalizedTrackKey(track);
    if (key.isEmpty) return;

    _sessionTrackPlays[key] = (_sessionTrackPlays[key] ?? 0) + 1;

    _antiRepeatKeys.remove(key);
    _antiRepeatKeys.insert(0, key);
    if (_antiRepeatKeys.length > 24) {
      _antiRepeatKeys.removeLast();
    }

    _sessionMoodWindow.removeWhere((t) => normalizedTrackKey(t) == key);
    _sessionMoodWindow.insert(0, track);
    if (_sessionMoodWindow.length > 3) {
      _sessionMoodWindow.removeLast();
    }
  }

  /// Evaluates engagement for an outgoing track play and persists its weighted
  /// local listening signal + time-of-day bucket.
  Future<double> recordPlaybackEngagement(
    Track track, {
    required int playedMs,
    required int durationMs,
    DateTime? timestamp,
  }) async {
    if (PrivateSessionGuard.isActive) return 0.0;
    final now = timestamp ?? _nowProvider();
    final normKey = normalizedTrackKey(track);
    final normArtist = canonicalArtistKey(track.artist);
    if (normKey.isEmpty) return 0.0;

    final effectiveDur = durationMs > 0 ? durationMs : track.durationMs;
    final playedSec = playedMs / 1000.0;
    final ratio = effectiveDur > 0 ? (playedMs / effectiveDur) : 0.0;

    double? weight;
    String eventType = 'partial';

    if (playedSec > 0.5 &&
        playedSec < 20.0 &&
        (effectiveDur <= 0 || ratio < 0.25)) {
      weight = weightQuickSkip;
      eventType = 'quick_skip';
    } else if (effectiveDur > 0 && ratio >= 0.80) {
      final sessionPlays = _sessionTrackPlays[normKey] ?? 1;
      if (sessionPlays >= 2) {
        weight = weightCompletedPlay + weightSessionReplay;
        eventType = 'replay';
      } else {
        weight = weightCompletedPlay;
        eventType = 'completed';
      }
    } else if (effectiveDur > 0 && ratio >= 0.25 && ratio < 0.80) {
      weight = weightPartialPlay;
      eventType = 'partial';
    }

    if (weight == null) return 0.0;
    await _insertSignal(
      trackId: track.id,
      normalizedKey: normKey,
      artist: track.artist,
      normalizedArtist: normArtist,
      playedMs: playedMs,
      durationMs: effectiveDur,
      weight: weight,
      eventType: eventType,
      timestamp: now,
    );

    if (eventType == 'completed' || eventType == 'replay') {
      final prev = _lastCompletedTrack;
      final prevAt = _lastCompletedAt;
      if (prev != null &&
          prevAt != null &&
          now.difference(prevAt) <= coListeningMaxGap) {
        await recordCoListeningTransition(
          prev,
          track,
          nextWasQuickSkipped: false,
          timestamp: now,
        );
      }
      _lastCompletedTrack = track;
      _lastCompletedAt = now;
      _notifyTasteUpdated();
    } else if (eventType == 'quick_skip') {
      final prev = _lastCompletedTrack;
      final prevAt = _lastCompletedAt;
      if (prev != null &&
          prevAt != null &&
          now.difference(prevAt) <= coListeningMaxGap) {
        await recordCoListeningTransition(
          prev,
          track,
          nextWasQuickSkipped: true,
          timestamp: now,
        );
      }
      _notifyTasteUpdated();
    }
    return weight;
  }

  /// Updates the local co-listening affinity graph when two tracks are played
  /// back-to-back within [coListeningMaxGap] (strengthening bidirectional mood
  /// edges on completion, and weakening on immediate quick skip).
  Future<void> recordCoListeningTransition(
    Track prevTrack,
    Track nextTrack, {
    required bool nextWasQuickSkipped,
    DateTime? timestamp,
  }) async {
    final prevKey = normalizedTrackKey(prevTrack);
    final nextKey = normalizedTrackKey(nextTrack);
    if (prevKey.isEmpty || nextKey.isEmpty || prevKey == nextKey) return;

    final now = timestamp ?? _nowProvider();
    final nowMs = now.millisecondsSinceEpoch;
    final bucket = TimeOfDayBucket.fromDateTime(now).storageId;

    Future<void> upsertEdge(Track source, Track target, double delta) async {
      final sKey = normalizedTrackKey(source);
      final tKey = normalizedTrackKey(target);
      final cleanArt =
          ArtworkUpgradeService.isOfficialSquareArtwork(target.artworkUrl)
          ? target.artworkUrl
          : null;
      await _db.customStatement(
        '''
        INSERT INTO co_listening_edges
          (source_key, target_key, target_track_id, target_title, target_artist, target_artwork_url, time_bucket, weight, updated_at)
        VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
        ON CONFLICT(source_key, target_key, time_bucket) DO UPDATE SET
          target_track_id = excluded.target_track_id,
          target_title = excluded.target_title,
          target_artist = excluded.target_artist,
          target_artwork_url = COALESCE(excluded.target_artwork_url, co_listening_edges.target_artwork_url),
          weight = MAX(0.0, co_listening_edges.weight + ?),
          updated_at = excluded.updated_at
        ''',
        [
          sKey,
          tKey,
          target.id,
          target.title,
          target.artist,
          cleanArt,
          bucket,
          math.max(0.0, 1.0 + delta),
          nowMs,
          delta,
        ],
      );
    }

    if (nextWasQuickSkipped) {
      await upsertEdge(prevTrack, nextTrack, -1.0);
    } else {
      await upsertEdge(prevTrack, nextTrack, 1.5);
      await upsertEdge(nextTrack, prevTrack, 1.0);
    }
  }

  /// Returns weighted neighbor normalized keys (`normalizedTrackKey -> weight`)
  /// for gentle co-listening vibe boosts in Radio ordering.
  Future<Map<String, double>> getCoListeningAffinityMap(Track seedTrack) async {
    final seedKey = normalizedTrackKey(seedTrack);
    if (seedKey.isEmpty) return const <String, double>{};
    final activeBucket = TimeOfDayBucket.fromDateTime(_nowProvider()).storageId;
    final rows = await _db.customSelect(
      '''
      SELECT target_key, time_bucket, weight
      FROM co_listening_edges
      WHERE source_key = ? AND weight > 0
      ORDER BY weight DESC
      LIMIT 40
      ''',
      variables: [Variable<String>(seedKey)],
    ).get();

    final map = <String, double>{};
    for (final row in rows) {
      final tKey = row.read<String>('target_key');
      final bucket = row.read<String>('time_bucket');
      final w = row.read<double>('weight') * (bucket == activeBucket ? 1.25 : 1.0);
      if ((map[tKey] ?? 0.0) < w) {
        map[tKey] = w;
      }
    }
    return map;
  }

  /// Returns co-listened local tracks (Tier 3 offline radio fallback) enriched
  /// with cached Drift metadata where available.
  Future<List<Track>> getCoListeningNeighbors(
    Track seedTrack, {
    int limit = 12,
  }) async {
    final seedKey = normalizedTrackKey(seedTrack);
    if (seedKey.isEmpty) return const [];
    final activeBucket = TimeOfDayBucket.fromDateTime(_nowProvider()).storageId;
    final rows = await _db.customSelect(
      '''
      SELECT target_key, target_track_id, target_title, target_artist, target_artwork_url,
             SUM(CASE WHEN time_bucket = ? THEN weight * 1.25 ELSE weight END) AS total_weight
      FROM co_listening_edges
      WHERE source_key = ? AND weight > 0
      GROUP BY target_key
      ORDER BY total_weight DESC
      LIMIT ?
      ''',
      variables: [
        Variable<String>(activeBucket),
        Variable<String>(seedKey),
        Variable<int>(limit),
      ],
    ).get();

    final out = <Track>[];
    for (final row in rows) {
      final trackId = row.read<String>('target_track_id');
      final stored = await _db.tracksDao.getTrackById(trackId);
      if (stored != null) {
        out.add(stored);
      } else {
        final rawArt = row.readNullable<String>('target_artwork_url');
        out.add(
          Track(
            id: trackId,
            title: row.read<String>('target_title'),
            artist: row.read<String>('target_artist'),
            durationMs: 0,
            artworkUrl: ArtworkUpgradeService.isOfficialSquareArtwork(rawArt)
                ? rawArt
                : null,
            source: trackId.startsWith('js:') ? 'jiosaavn' : 'youtube',
            sourceId: trackId.contains(':')
                ? trackId.split(':').skip(1).join(':')
                : trackId,
          ),
        );
      }
    }
    return out;
  }

  /// Records strong positive intent (`liked`, `playlist_add`, `downloaded`, or `replay`).
  Future<void> recordPositiveSignal(
    Track track, {
    required String eventType,
    DateTime? timestamp,
  }) async {
    if (PrivateSessionGuard.isActive) return;
    final now = timestamp ?? _nowProvider();
    final normKey = normalizedTrackKey(track);
    if (normKey.isEmpty) return;

    final weight = switch (eventType) {
      'downloaded' => weightDownloaded,
      'liked' || 'playlist_add' => weightLikedOrPlaylist,
      'replay' => weightSessionReplay,
      'completed' => weightCompletedPlay,
      _ => 2.0,
    };
    await _insertSignal(
      trackId: track.id,
      normalizedKey: normKey,
      artist: track.artist,
      normalizedArtist: canonicalArtistKey(track.artist),
      playedMs: track.durationMs,
      durationMs: track.durationMs,
      weight: weight,
      eventType: eventType,
      timestamp: now,
    );
    _notifyTasteUpdated();
  }

  Future<void> _insertSignal({
    required String trackId,
    required String normalizedKey,
    required String artist,
    required String normalizedArtist,
    required int playedMs,
    required int durationMs,
    required double weight,
    required String eventType,
    required DateTime timestamp,
  }) async {
    final bucket = TimeOfDayBucket.fromDateTime(timestamp).storageId;
    await _db.customStatement(
      '''
      INSERT INTO listening_signals
        (track_id, normalized_key, artist, normalized_artist, played_ms, duration_ms, signal_weight, time_bucket, event_type, created_at)
      VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
      ''',
      [
        trackId,
        normalizedKey,
        artist,
        normalizedArtist,
        playedMs,
        durationMs,
        weight,
        bucket,
        eventType,
        timestamp.millisecondsSinceEpoch,
      ],
    );
  }

  /// Persists the user's selected languages and favorite seed artists locally.
  Future<void> saveTasteProfile({
    required List<String> languages,
    required List<String> seedArtists,
  }) async {
    final nowMs = _nowProvider().millisecondsSinceEpoch;
    await _db.customStatement(
      '''
      INSERT OR REPLACE INTO user_taste_profile
        (id, languages_json, seed_artists_json, updated_at)
      VALUES (1, ?, ?, ?)
      ''',
      [jsonEncode(languages), jsonEncode(seedArtists), nowMs],
    );
    _libraryBootstrapped = false;
    _notifyTasteUpdated();
  }

  /// Idempotently seeds `listening_signals` from existing local history, likes,
  /// playlist tracks, and offline downloads so upgraded installs immediately
  /// personalize recommendations without erasing or inflating prior signals.
  Future<int> bootstrapFromExistingLibrary({bool force = false}) async {
    if (_libraryBootstrapped && !force) return 0;

    final existingRows = await _db.customSelect(
      'SELECT normalized_key, event_type FROM listening_signals',
    ).get();
    final existingPairs = <String>{
      for (final r in existingRows)
        '${r.read<String>('normalized_key')}|${r.read<String>('event_type')}',
    };

    var inserted = 0;

    Future<void> seedOnce({
      required String trackId,
      required String title,
      required String artist,
      required String? album,
      required int durationMs,
      required String? artworkUrl,
      required String source,
      required String sourceId,
      required double weight,
      required String eventType,
      required int timestampMs,
    }) async {
      final track = Track(
        id: trackId,
        title: title,
        artist: artist,
        album: album,
        durationMs: durationMs,
        artworkUrl: artworkUrl,
        source: source,
        sourceId: sourceId,
      );
      final normKey = normalizedTrackKey(track);
      final artistKey = canonicalArtistKey(artist);
      if (normKey == '::' || artistKey.isEmpty) return;
      final pairKey = '$normKey|$eventType';
      if (!existingPairs.add(pairKey)) return;

      await _insertSignal(
        trackId: trackId,
        normalizedKey: normKey,
        artist: artist,
        normalizedArtist: artistKey,
        playedMs: durationMs > 0 ? durationMs : 180000,
        durationMs: durationMs > 0 ? durationMs : 180000,
        weight: weight,
        eventType: eventType,
        timestamp: DateTime.fromMillisecondsSinceEpoch(timestampMs),
      );
      inserted++;
    }

    final downloadRows = await _db.customSelect('''
      SELECT t.id, t.title, t.artist, t.album, t.duration_ms, t.artwork_url,
             t.source, t.source_id, d.downloaded_at
      FROM downloads d
      INNER JOIN tracks t ON t.id = d.track_id
      WHERE d.status = 'completed'
      LIMIT 150
    ''').get();
    for (final row in downloadRows) {
      await seedOnce(
        trackId: row.read<String>('id'),
        title: row.read<String>('title'),
        artist: row.read<String>('artist'),
        album: row.readNullable<String>('album'),
        durationMs: row.read<int>('duration_ms'),
        artworkUrl: row.readNullable<String>('artwork_url'),
        source: row.read<String>('source'),
        sourceId: row.read<String>('source_id'),
        weight: weightDownloaded,
        eventType: 'downloaded',
        timestampMs: row.read<DateTime>('downloaded_at').millisecondsSinceEpoch,
      );
    }

    final favRows = await _db.customSelect('''
      SELECT t.id, t.title, t.artist, t.album, t.duration_ms, t.artwork_url,
             t.source, t.source_id, f.liked_at
      FROM favorites f
      INNER JOIN tracks t ON t.id = f.track_id
      LIMIT 150
    ''').get();
    for (final row in favRows) {
      await seedOnce(
        trackId: row.read<String>('id'),
        title: row.read<String>('title'),
        artist: row.read<String>('artist'),
        album: row.readNullable<String>('album'),
        durationMs: row.read<int>('duration_ms'),
        artworkUrl: row.readNullable<String>('artwork_url'),
        source: row.read<String>('source'),
        sourceId: row.read<String>('source_id'),
        weight: weightLikedOrPlaylist,
        eventType: 'liked',
        timestampMs: row.read<DateTime>('liked_at').millisecondsSinceEpoch,
      );
    }

    final playlistRows = await _db.customSelect('''
      SELECT t.id, t.title, t.artist, t.album, t.duration_ms, t.artwork_url,
             t.source, t.source_id, pt.added_at
      FROM playlist_tracks pt
      INNER JOIN tracks t ON t.id = pt.track_id
      LIMIT 150
    ''').get();
    for (final row in playlistRows) {
      await seedOnce(
        trackId: row.read<String>('id'),
        title: row.read<String>('title'),
        artist: row.read<String>('artist'),
        album: row.readNullable<String>('album'),
        durationMs: row.read<int>('duration_ms'),
        artworkUrl: row.readNullable<String>('artwork_url'),
        source: row.read<String>('source'),
        sourceId: row.read<String>('source_id'),
        weight: 4.0,
        eventType: 'playlist_add',
        timestampMs: row.read<DateTime>('added_at').millisecondsSinceEpoch,
      );
    }

    final historyRows = await _db.customSelect('''
      SELECT t.id, t.title, t.artist, t.album, t.duration_ms, t.artwork_url,
             t.source, t.source_id, h.played_at
      FROM history h
      INNER JOIN tracks t ON t.id = h.track_id
      ORDER BY h.played_at DESC
      LIMIT 120
    ''').get();
    for (final row in historyRows) {
      await seedOnce(
        trackId: row.read<String>('id'),
        title: row.read<String>('title'),
        artist: row.read<String>('artist'),
        album: row.readNullable<String>('album'),
        durationMs: row.read<int>('duration_ms'),
        artworkUrl: row.readNullable<String>('artwork_url'),
        source: row.read<String>('source'),
        sourceId: row.read<String>('source_id'),
        weight: weightCompletedPlay,
        eventType: 'completed',
        timestampMs: row.read<DateTime>('played_at').millisecondsSinceEpoch,
      );
    }

    _libraryBootstrapped = true;
    return inserted;
  }

  /// Returns normalized keys for all songs the user has played so discovery
  /// shelves such as `Unheard From Your Taste` never repeat heard tracks.
  Future<Set<String>> getHeardNormalizedKeys() async {
    final out = <String>{};
    final sigRows = await _db.customSelect('''
      SELECT DISTINCT normalized_key
      FROM listening_signals
      WHERE played_ms >= 5000
         OR event_type IN ('completed', 'replay', 'partial', 'quick_skip')
    ''').get();
    for (final row in sigRows) {
      final k = row.read<String>('normalized_key').trim();
      if (k.isNotEmpty && k != '::') out.add(k);
    }

    final histRows = await _db.customSelect('''
      SELECT DISTINCT t.title, t.artist
      FROM history h
      INNER JOIN tracks t ON t.id = h.track_id
    ''').get();
    for (final row in histRows) {
      final k = normalizedTrackKey(
        Track(
          id: '',
          title: row.read<String>('title'),
          artist: row.read<String>('artist'),
          durationMs: 0,
          source: 'youtube',
          sourceId: '',
        ),
      );
      if (k.isNotEmpty && k != '::') out.add(k);
    }
    return out;
  }

  /// Returns impression counts for rotation-aware Home discovery shelves.
  Future<Map<String, int>> getImpressionCounts() async {
    final rows = await _db.customSelect(
      'SELECT normalized_key, impressions FROM impression_cooldown',
    ).get();
    return {
      for (final row in rows)
        row.read<String>('normalized_key'): row.read<int>('impressions'),
    };
  }

  Future<UserTasteProfile> getTasteProfile() async {
    final row = await _db.customSelect(
      'SELECT languages_json, seed_artists_json, updated_at FROM user_taste_profile WHERE id = 1',
    ).getSingleOrNull();
    if (row == null) return const UserTasteProfile();

    List<String> decodeList(String raw) {
      try {
        final decoded = jsonDecode(raw);
        if (decoded is List) {
          return decoded.map((e) => e.toString().trim()).where((s) => s.isNotEmpty).toList();
        }
      } catch (_) {}
      return const [];
    }

    return UserTasteProfile(
      languages: decodeList(row.read<String>('languages_json')),
      seedArtists: decodeList(row.read<String>('seed_artists_json')),
      updatedAtMs: row.read<int>('updated_at'),
    );
  }

  /// Tracks Home suggestion impressions so unseen/ignored tracks rotate out gracefully.
  Future<void> recordImpressions(List<Track> tracks) async {
    if (tracks.isEmpty) return;
    final nowMs = _nowProvider().millisecondsSinceEpoch;
    for (final track in tracks) {
      final key = normalizedTrackKey(track);
      if (key.isEmpty) continue;
      await _db.customStatement(
        '''
        INSERT INTO impression_cooldown (normalized_key, impressions, dismissed_at, last_shown_at)
        VALUES (?, 1, NULL, ?)
        ON CONFLICT(normalized_key) DO UPDATE SET
          impressions = impression_cooldown.impressions + 1,
          last_shown_at = excluded.last_shown_at
        ''',
        [key, nowMs],
      );
    }
  }

  /// One-tap "Less like this" action persisting track hide + negative signal,
  /// returning a clean Undo closure.
  Future<void> markLessLikeThis(Track track) async {
    final normKey = normalizedTrackKey(track);
    final now = _nowProvider();
    await _libraryDao.hideTrack(track);
    if (normKey.isNotEmpty) {
      await _insertSignal(
        trackId: track.id,
        normalizedKey: normKey,
        artist: track.artist,
        normalizedArtist: canonicalArtistKey(track.artist),
        playedMs: 0,
        durationMs: track.durationMs,
        weight: weightDismissedTrack,
        eventType: 'less_like_this',
        timestamp: now,
      );
      await _db.customStatement(
        '''
        INSERT OR REPLACE INTO impression_cooldown
          (normalized_key, impressions, dismissed_at, last_shown_at)
        VALUES (?, 99, ?, ?)
        ''',
        [normKey, now.millisecondsSinceEpoch, now.millisecondsSinceEpoch],
      );
    }
    _notifyTasteUpdated();
  }

  Future<void> undoLessLikeThis(Track track) async {
    final normKey = normalizedTrackKey(track);
    await _libraryDao.unhideTrack(track.id, normKey);
    if (normKey.isNotEmpty) {
      await _db.customStatement(
        "DELETE FROM listening_signals WHERE normalized_key = ? AND event_type = 'less_like_this'",
        [normKey],
      );
      await _db.customStatement(
        'DELETE FROM impression_cooldown WHERE normalized_key = ?',
        [normKey],
      );
    }
    _notifyTasteUpdated();
  }

  /// Evaluates all candidate artists against the strict Favorite Artist
  /// qualification gate + Bayesian confidence smoothing:
  /// - Qualified ONLY if: explicit onboarding seed (within 30-day starter prior
  ///   decay) OR `>= 3` completed plays (`>= 80%`) across `>= 2` distinct
  ///   calendar days / listening sessions OR `>= 2` distinct strong-intent tracks
  ///   (`liked`, `downloaded`, `playlist_add`). Never promotes on 1 single play.
  Future<
    List<
      ({String canonicalKey, String displayName, double score, bool isStarter})
    >
  >
  getQualifiedFavoriteArtists({int limit = 10}) async {
    final nowMs = _nowProvider().millisecondsSinceEpoch;
    final tasteProfile = await getTasteProfile();
    final hidden = await _libraryDao.getHiddenFeedbackSnapshot();

    final signalRows = await _db.customSelect(
      '''
      SELECT normalized_key, artist, normalized_artist, signal_weight, event_type, created_at
      FROM listening_signals
      ORDER BY created_at ASC
      LIMIT 1200
      ''',
    ).get();

    final stats = <String, _ArtistEngagementStats>{};
    for (final row in signalRows) {
      final rawArtist = row.read<String>('artist').trim();
      final artistKey = row.read<String>('normalized_artist').trim();
      if (artistKey.isEmpty || hidden.hiddenArtists.contains(artistKey)) {
        continue;
      }
      final trackKey = row.read<String>('normalized_key');
      final w = row.read<double>('signal_weight');
      final eventType = row.read<String>('event_type');
      final createdAt = row.read<int>('created_at');
      final ageDays = math.max(0.0, (nowMs - createdAt) / 86400000.0);
      final decay = math.pow(0.5, ageDays / halfLifeDays).toDouble();

      final acc = stats.putIfAbsent(
        artistKey,
        () => _ArtistEngagementStats(
          displayName: cleanDisplayArtistName(rawArtist),
        ),
      );
      acc.totalInteractions += 1;
      if (w >= 0) {
        acc.decayedPositive += w * decay;
      } else {
        acc.decayedNegative += (-w) * decay;
      }

      if (eventType == 'completed' || eventType == 'replay') {
        acc.completedPlays += 1;
        final dt = DateTime.fromMillisecondsSinceEpoch(createdAt);
        acc.distinctDays.add('${dt.year}-${dt.month}-${dt.day}');
        if (acc.lastCompletionAtMs == null ||
            (createdAt - acc.lastCompletionAtMs!).abs() >= 30 * 60 * 1000) {
          acc.distinctSessions += 1;
        }
        acc.lastCompletionAtMs = createdAt;
      } else if (eventType == 'liked' ||
          eventType == 'downloaded' ||
          eventType == 'playlist_add') {
        if (trackKey.isNotEmpty) {
          acc.strongIntentTrackKeys.add(trackKey);
        }
      }
    }

    final seedAgeDays = tasteProfile.updatedAtMs > 0
        ? math.max(0.0, (nowMs - tasteProfile.updatedAtMs) / 86400000.0)
        : 0.0;
    final seedKeys = <String, String>{};
    for (final rawSeed in tasteProfile.seedArtists) {
      final key = canonicalArtistKey(rawSeed);
      if (key.isNotEmpty && !hidden.hiddenArtists.contains(key)) {
        seedKeys.putIfAbsent(key, () => cleanDisplayArtistName(rawSeed));
      }
    }

    final qualified =
        <({String canonicalKey, String displayName, double score, bool isStarter})>[];

    final allKeys = <String>{...stats.keys, ...seedKeys.keys};
    for (final key in allKeys) {
      final acc = stats[key];
      final isExplicitSeed = seedKeys.containsKey(key);
      final seedDecay = isExplicitSeed
          ? math.max(0.45, 1.0 - (seedAgeDays / 60.0) * 0.55)
          : 0.0;
      final hasActiveSeed = isExplicitSeed;

      final passesBehaviorGate = acc != null &&
          ((acc.completedPlays >= 3 &&
                  (acc.distinctDays.length >= 2 ||
                      acc.distinctSessions >= 2)) ||
              acc.strongIntentTrackKeys.length >= 2);

      if (!hasActiveSeed && !passesBehaviorGate) continue;

      final pos = acc?.decayedPositive ?? 0.0;
      final neg = acc?.decayedNegative ?? 0.0;
      final total = acc?.totalInteractions ?? 0;
      final completions =
          (acc?.completedPlays ?? 0) +
          ((acc?.strongIntentTrackKeys.length ?? 0) * 1.5);
      final smoothed = (pos - neg) / (total + bayesianSmoothingM);
      final bayesian = smoothed * math.log(1.0 + math.max(1.0, completions));
      final finalScore =
          bayesian +
          (hasActiveSeed
              ? (3.5 * (seedDecay > 0 ? seedDecay : 0.25))
              : 0.0);

      if (finalScore <= 0.15 && !hasActiveSeed) continue;
      qualified.add((
        canonicalKey: key,
        displayName: acc?.displayName.isNotEmpty == true
            ? acc!.displayName
            : (seedKeys[key] ?? key),
        score: finalScore,
        isStarter: false,
      ));
    }

    qualified.sort((a, b) => b.score.compareTo(a.score));
    return qualified.take(limit).toList(growable: false);
  }

  /// Computes exponentially time-decayed affinity scores per track key and artist
  /// key using Bayesian confidence smoothing (`m = 4`), boosted by time-of-day
  /// bucket match, session mood window, likes, and offline downloads.
  Future<Map<String, double>> scoreCandidates(
    List<Track> candidates, {
    bool applyAntiRepeatCooldown = true,
  }) async {
    if (candidates.isEmpty) return const <String, double>{};
    final now = _nowProvider();
    final nowMs = now.millisecondsSinceEpoch;
    final activeBucket = TimeOfDayBucket.fromDateTime(now).storageId;

    final signalRows = await _db.customSelect(
      '''
      SELECT normalized_key, normalized_artist, signal_weight, event_type, time_bucket, created_at
      FROM listening_signals
      ORDER BY created_at DESC
      LIMIT 600
      ''',
    ).get();

    final impressionRows = await _db.customSelect(
      'SELECT normalized_key, impressions, dismissed_at FROM impression_cooldown',
    ).get();

    final tasteProfile = await getTasteProfile();
    final hidden = await _libraryDao.getHiddenFeedbackSnapshot();

    final trackScores = <String, double>{};
    final artistPos = <String, double>{};
    final artistNeg = <String, double>{};
    final artistCount = <String, int>{};
    final artistCompletions = <String, int>{};
    final bucketArtistScores = <String, double>{};

    for (final row in signalRows) {
      final key = row.read<String>('normalized_key');
      final artistKey = row.read<String>('normalized_artist');
      final w = row.read<double>('signal_weight');
      final eventType = row.read<String>('event_type');
      final bucket = row.read<String>('time_bucket');
      final createdAt = row.read<int>('created_at');
      final ageDays = math.max(0.0, (nowMs - createdAt) / 86400000.0);
      final decay = math.pow(0.5, ageDays / halfLifeDays).toDouble();
      final decayed = w * decay;

      trackScores[key] = (trackScores[key] ?? 0.0) + decayed;
      if (artistKey.isNotEmpty) {
        artistCount[artistKey] = (artistCount[artistKey] ?? 0) + 1;
        if (decayed >= 0) {
          artistPos[artistKey] = (artistPos[artistKey] ?? 0.0) + decayed;
        } else {
          artistNeg[artistKey] = (artistNeg[artistKey] ?? 0.0) + (-decayed);
        }
        if (eventType == 'completed' ||
            eventType == 'replay' ||
            eventType == 'liked' ||
            eventType == 'downloaded') {
          artistCompletions[artistKey] =
              (artistCompletions[artistKey] ?? 0) + 1;
        }
        if (bucket == activeBucket && decayed > 0) {
          bucketArtistScores[artistKey] =
              (bucketArtistScores[artistKey] ?? 0.0) + decayed * 0.35;
        }
      }
    }

    final impressionsMap = <String, ({int impressions, bool dismissed})>{};
    for (final row in impressionRows) {
      impressionsMap[row.read<String>('normalized_key')] = (
        impressions: row.read<int>('impressions'),
        dismissed: row.readNullable<int>('dismissed_at') != null,
      );
    }

    final seedAgeDays = tasteProfile.updatedAtMs > 0
        ? math.max(0.0, (nowMs - tasteProfile.updatedAtMs) / 86400000.0)
        : 0.0;
    final seedDecay = math.max(0.45, 1.0 - (seedAgeDays / 60.0) * 0.55);
    final seedArtistSet = tasteProfile.seedArtists
        .map(canonicalArtistKey)
        .where((s) => s.isNotEmpty)
        .toSet();
    final sessionArtistSet = _sessionMoodWindow
        .map((t) => canonicalArtistKey(t.artist))
        .where((s) => s.isNotEmpty)
        .toSet();

    final out = <String, double>{};
    for (final track in candidates) {
      final normKey = normalizedTrackKey(track);
      final artistKey = canonicalArtistKey(track.artist);

      if (hidden.hiddenTrackIds.contains(track.id) ||
          hidden.hiddenTrackKeys.contains(normKey) ||
          hidden.hiddenArtists.contains(artistKey) ||
          (impressionsMap[normKey]?.dismissed ?? false)) {
        out[track.id] = -999.0;
        continue;
      }

      final pos = artistPos[artistKey] ?? 0.0;
      final neg = artistNeg[artistKey] ?? 0.0;
      final count = artistCount[artistKey] ?? 0;
      final comp = artistCompletions[artistKey] ?? 0;
      final bayesianArtist =
          ((pos - neg) / (count + bayesianSmoothingM)) *
          math.log(1.0 + math.max(1, comp));

      var score = 1.0;
      score += trackScores[normKey] ?? 0.0;
      score += bayesianArtist * 0.9;
      score += bucketArtistScores[artistKey] ?? 0.0;

      if (seedArtistSet.contains(artistKey) && seedDecay > 0) {
        score += 3.5 * seedDecay;
      }
      if (sessionArtistSet.contains(artistKey)) {
        score += 4.5;
      }

      final impressions = impressionsMap[normKey]?.impressions ?? 0;
      if (impressions >= 4 && (trackScores[normKey] ?? 0.0) <= 0.5) {
        score -= math.min(5.0, (impressions - 3) * 0.9);
      }

      if (applyAntiRepeatCooldown && _antiRepeatKeys.contains(normKey)) {
        final recencyRank = _antiRepeatKeys.indexOf(normKey);
        score -= math.max(2.0, 12.0 - recencyRank * 0.45);
      }

      score += CleanTrackFilter.officialAudioScore(track);
      out[track.id] = score;
    }

    return out;
  }

  /// Composes an 80% comfort / 20% fresh discovery mix of clean, deduplicated
  /// tracks ready for Quick Picks or Radio continuation.
  Future<List<Track>> compose8020Mix({
    required List<Track> comfortPool,
    required List<Track> discoveryPool,
    int limit = 16,
    Track? seedTrack,
  }) async {
    final cleanComfort = CleanTrackFilter.filterAndDeduplicate(
      comfortPool,
      seedTrack: seedTrack,
    );
    final cleanDiscovery = CleanTrackFilter.filterAndDeduplicate(
      discoveryPool,
      seedTrack: seedTrack,
    );

    final scores = await scoreCandidates(
      [...cleanComfort, ...cleanDiscovery],
      applyAntiRepeatCooldown: false,
    );

    List<Track> rank(List<Track> list) {
      final filtered = list.where((t) => (scores[t.id] ?? 0.0) > -50.0).toList();
      filtered.sort((a, b) => (scores[b.id] ?? 0.0).compareTo(scores[a.id] ?? 0.0));
      return filtered;
    }

    final rankedComfort = rank(cleanComfort);
    final rankedDiscovery = rank(cleanDiscovery);

    final targetComfort = (limit * 0.8).round();
    final targetDiscovery = math.max(1, limit - targetComfort);

    final chosen = <Track>[];
    final seenKeys = <String>{};

    void addUnique(Track t) {
      final k = normalizedTrackKey(t);
      if (k.isNotEmpty && seenKeys.add(k)) {
        chosen.add(t);
      }
    }

    // Interleave roughly 4 comfort : 1 discovery (80 / 20 cadence).
    var ci = 0;
    var di = 0;
    var addedComfort = 0;
    var addedDiscovery = 0;
    while (chosen.length < limit &&
        (ci < rankedComfort.length || di < rankedDiscovery.length)) {
      for (var step = 0;
          step < 4 &&
              chosen.length < limit &&
              addedComfort < targetComfort &&
              ci < rankedComfort.length;
          step++) {
        addUnique(rankedComfort[ci++]);
        addedComfort++;
      }
      if (chosen.length < limit &&
          addedDiscovery < targetDiscovery &&
          di < rankedDiscovery.length) {
        addUnique(rankedDiscovery[di++]);
        addedDiscovery++;
      }
      if (addedComfort >= targetComfort && addedDiscovery >= targetDiscovery) {
        break;
      }
      if (ci >= rankedComfort.length && di < rankedDiscovery.length) {
        addUnique(rankedDiscovery[di++]);
      } else if (di >= rankedDiscovery.length && ci < rankedComfort.length) {
        addUnique(rankedComfort[ci++]);
      }
    }

    return chosen.take(limit).toList(growable: false);
  }
}

class _ArtistEngagementStats {
  _ArtistEngagementStats({required this.displayName});

  final String displayName;
  double decayedPositive = 0.0;
  double decayedNegative = 0.0;
  int totalInteractions = 0;
  int completedPlays = 0;
  int distinctSessions = 0;
  int? lastCompletionAtMs;
  final Set<String> distinctDays = <String>{};
  final Set<String> strongIntentTrackKeys = <String>{};
}
