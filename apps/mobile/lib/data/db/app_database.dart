import 'dart:io';

import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../../core/constants/app_constants.dart';
import 'daos/downloads_dao.dart';
import 'daos/library_dao.dart';
import 'daos/lyrics_dao.dart';
import 'daos/settings_dao.dart';
import 'daos/tracks_dao.dart';

part 'app_database.g.dart';

@DataClassName('TrackRow')
class Tracks extends Table {
  TextColumn get id => text()();
  TextColumn get title => text()();
  TextColumn get artist => text()();
  TextColumn get album => text().nullable()();
  IntColumn get durationMs => integer()();
  TextColumn get artworkUrl => text().nullable()();
  TextColumn get source => text()();
  TextColumn get sourceId => text()();
  TextColumn get localPath => text().nullable()();
  DateTimeColumn get createdAt => dateTime().withDefault(currentDateAndTime)();

  @override
  Set<Column> get primaryKey => {id};
}

@DataClassName('DownloadRow')
class Downloads extends Table {
  TextColumn get trackId =>
      text().references(Tracks, #id, onDelete: KeyAction.cascade)();
  TextColumn get filePath => text()();
  TextColumn get artworkPath => text().nullable()();
  TextColumn get format => text()();
  IntColumn get sizeBytes => integer()();
  TextColumn get status => text()();
  RealColumn get progress => real().withDefault(const Constant(0.0))();
  DateTimeColumn get downloadedAt =>
      dateTime().withDefault(currentDateAndTime)();

  @override
  Set<Column> get primaryKey => {trackId};
}

@DataClassName('PlaylistRow')
class Playlists extends Table {
  TextColumn get id => text()();
  TextColumn get name => text()();
  TextColumn get description => text().nullable()();
  TextColumn get artworkUrl => text().nullable()();
  TextColumn get sourceUrl => text().nullable()();
  DateTimeColumn get createdAt => dateTime().withDefault(currentDateAndTime)();
  DateTimeColumn get updatedAt => dateTime().withDefault(currentDateAndTime)();
  IntColumn get lastPlayedAt => integer().nullable()();

  @override
  Set<Column> get primaryKey => {id};
}

@DataClassName('PlaylistTrackRow')
class PlaylistTracks extends Table {
  TextColumn get playlistId =>
      text().references(Playlists, #id, onDelete: KeyAction.cascade)();
  TextColumn get trackId =>
      text().references(Tracks, #id, onDelete: KeyAction.cascade)();
  IntColumn get position => integer()();
  DateTimeColumn get addedAt => dateTime().withDefault(currentDateAndTime)();

  @override
  Set<Column> get primaryKey => {playlistId, trackId};
}

@DataClassName('FavoriteRow')
class Favorites extends Table {
  TextColumn get trackId =>
      text().references(Tracks, #id, onDelete: KeyAction.cascade)();
  DateTimeColumn get likedAt => dateTime().withDefault(currentDateAndTime)();

  @override
  Set<Column> get primaryKey => {trackId};
}

@DataClassName('HistoryRow')
class History extends Table {
  IntColumn get id => integer().autoIncrement()();
  TextColumn get trackId =>
      text().references(Tracks, #id, onDelete: KeyAction.cascade)();
  DateTimeColumn get playedAt => dateTime().withDefault(currentDateAndTime)();
  IntColumn get playedDurationMs => integer().withDefault(const Constant(0))();
}

@DataClassName('RecentSearchRow')
class RecentSearches extends Table {
  TextColumn get query => text()();
  DateTimeColumn get searchedAt => dateTime().withDefault(currentDateAndTime)();

  @override
  Set<Column> get primaryKey => {query};
}

@DataClassName('LyricsCacheRow')
class LyricsCache extends Table {
  TextColumn get trackId =>
      text().references(Tracks, #id, onDelete: KeyAction.cascade)();
  TextColumn get syncedLrc => text().nullable()();
  TextColumn get plainLyrics => text().nullable()();
  BoolColumn get isInstrumental =>
      boolean().withDefault(const Constant(false))();
  DateTimeColumn get fetchedAt => dateTime().withDefault(currentDateAndTime)();

  @override
  Set<Column> get primaryKey => {trackId};
}

@DataClassName('TrackPreferenceRow')
class TrackPreferences extends Table {
  TextColumn get trackId =>
      text().references(Tracks, #id, onDelete: KeyAction.cascade)();
  TextColumn get pinnedLyricStyle => text().nullable()();
  DateTimeColumn get updatedAt => dateTime().withDefault(currentDateAndTime)();

  @override
  Set<Column> get primaryKey => {trackId};
}

@DataClassName('SponsorBlockCacheRow')
class SponsorBlockCache extends Table {
  TextColumn get youtubeId => text()();
  TextColumn get segmentsJson => text()();
  DateTimeColumn get fetchedAt => dateTime().withDefault(currentDateAndTime)();

  @override
  Set<Column> get primaryKey => {youtubeId};
}

@DataClassName('AppSettingRow')
class AppSettings extends Table {
  TextColumn get key => text()();
  TextColumn get value => text()();

  @override
  Set<Column> get primaryKey => {key};
}

@DriftDatabase(
  tables: [
    Tracks,
    Downloads,
    Playlists,
    PlaylistTracks,
    Favorites,
    History,
    RecentSearches,
    LyricsCache,
    TrackPreferences,
    SponsorBlockCache,
    AppSettings,
  ],
  daos: [
    TracksDao,
    DownloadsDao,
    LibraryDao,
    LyricsDao,
    SettingsDao,
  ],
)
class AppDatabase extends _$AppDatabase {
  AppDatabase([QueryExecutor? executor]) : super(executor ?? _openConnection());

  @override
  int get schemaVersion => 4;

  Future<void> _ensureTableColumns(
    String table,
    Map<String, String> columnsSql,
  ) async {
    final existing = await customSelect('PRAGMA table_info($table);').get();
    final existingNames = existing
        .map((row) => row.read<String>('name'))
        .toSet();
    for (final entry in columnsSql.entries) {
      if (!existingNames.contains(entry.key)) {
        await customStatement(
          'ALTER TABLE $table ADD COLUMN ${entry.key} ${entry.value};',
        );
      }
    }
  }

  Future<void> _ensureGuardedExtendedColumns() async {
    await _ensureTableColumns('downloads', const <String, String>{
      'local_cover_path': 'TEXT',
    });
    await _ensureTableColumns('playlists', const <String, String>{
      'last_played_at': 'INTEGER',
      'collab_id': 'TEXT',
      'collab_role': 'TEXT',
      'collab_status': 'TEXT',
      'collab_invite_code': 'TEXT',
      'collab_owner_id': 'TEXT',
    });
    await _ensureTableColumns('lyrics_cache', const <String, String>{
      'source': 'TEXT',
      'submitter_name': 'TEXT',
      'source_url': 'TEXT',
      'etag': 'TEXT',
      'offset_ms': 'INTEGER DEFAULT 0',
    });
    await _ensureTableColumns('history', const <String, String>{
      'played_ms': 'INTEGER DEFAULT 0',
      'track_duration_ms': 'INTEGER DEFAULT 0',
      'was_skipped': 'INTEGER DEFAULT 0',
      'play_source': "TEXT DEFAULT 'library'",
      'is_offline': 'INTEGER DEFAULT 0',
      'skip_position_ms': 'INTEGER',
      'source_context': "TEXT DEFAULT 'other'",
      'release_year': 'INTEGER',
    });
    await customStatement('''
      CREATE TABLE IF NOT EXISTS release_year_cache (
        entity_key TEXT NOT NULL PRIMARY KEY,
        release_year INTEGER,
        checked_at_ms INTEGER NOT NULL
      );
    ''');
    await customStatement('''
      CREATE TABLE IF NOT EXISTS offline_lyrics (
        track_id TEXT PRIMARY KEY,
        normalized_key TEXT,
        synced_lrc TEXT,
        plain_lyrics TEXT,
        source TEXT,
        updated_at INTEGER
      );
    ''');
    await customStatement('''
      CREATE TABLE IF NOT EXISTS discovery_dismissed (
        track_id TEXT PRIMARY KEY,
        normalized_key TEXT NOT NULL,
        artist_name TEXT,
        reason TEXT NOT NULL,
        created_at INTEGER NOT NULL
      );
    ''');
    await customStatement('''
      CREATE TABLE IF NOT EXISTS discovery_artist_languages (
        artist_key TEXT PRIMARY KEY,
        hindi_count INTEGER DEFAULT 0,
        hinglish_count INTEGER DEFAULT 0,
        english_count INTEGER DEFAULT 0,
        punjabi_count INTEGER DEFAULT 0,
        instrumental_count INTEGER DEFAULT 0,
        is_bilingual INTEGER DEFAULT 0,
        updated_at INTEGER NOT NULL
      );
    ''');
    await customStatement('''
      CREATE TABLE IF NOT EXISTS weekly_fresh_crate (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        profile_key TEXT NOT NULL,
        track_json TEXT NOT NULL,
        reason_tag TEXT NOT NULL,
        position INTEGER NOT NULL,
        generated_at INTEGER NOT NULL
      );
    ''');
    await customStatement('''
      CREATE TABLE IF NOT EXISTS solstice_profiles (
        track_key TEXT PRIMARY KEY,
        bpm REAL NOT NULL,
        camelot_code TEXT,
        profile_json TEXT NOT NULL,
        updated_at INTEGER NOT NULL
      );
    ''');
  }

  /// Looks up a cached Solstice acoustic profile JSON payload by canonical track key.
  Future<String?> getSolsticeProfileJson(String trackKey) async {
    final clean = trackKey.trim();
    if (clean.isEmpty) return null;
    try {
      final rows = await customSelect(
        'SELECT profile_json FROM solstice_profiles WHERE track_key = ? LIMIT 1',
        variables: <Variable<Object>>[Variable.withString(clean)],
      ).get();
      if (rows.isEmpty) return null;
      return rows.first.read<String>('profile_json');
    } catch (_) {
      return null;
    }
  }

  /// Persists a Solstice acoustic profile JSON payload and caps the table at
  /// the [maxEntries] most recently updated tracks.
  Future<void> upsertSolsticeProfile({
    required String trackKey,
    required double bpm,
    String? camelotCode,
    required String profileJson,
    int maxEntries = 500,
  }) async {
    final clean = trackKey.trim();
    if (clean.isEmpty || profileJson.isEmpty) return;
    try {
      final nowMs = DateTime.now().millisecondsSinceEpoch;
      await customStatement(
        'INSERT OR REPLACE INTO solstice_profiles '
        '(track_key, bpm, camelot_code, profile_json, updated_at) '
        'VALUES (?, ?, ?, ?, ?)',
        <Object?>[clean, bpm, camelotCode, profileJson, nowMs],
      );
      if (maxEntries > 0) {
        await customStatement(
          'DELETE FROM solstice_profiles WHERE track_key NOT IN ('
          'SELECT track_key FROM solstice_profiles '
          'ORDER BY updated_at DESC LIMIT ?'
          ')',
          <Object?>[maxEntries],
        );
      }
    } catch (_) {}
  }

  Future<void> _ensureNegativeFeedbackTables() async {
    await customStatement('''
      CREATE TABLE IF NOT EXISTS hidden_tracks (
        track_id TEXT NOT NULL PRIMARY KEY,
        normalized_key TEXT NOT NULL,
        artist TEXT NOT NULL,
        normalized_artist TEXT NOT NULL,
        created_at INTEGER NOT NULL
      );
    ''');
    await customStatement('''
      CREATE TABLE IF NOT EXISTS hidden_artists (
        normalized_artist TEXT NOT NULL PRIMARY KEY,
        artist_name TEXT NOT NULL,
        created_at INTEGER NOT NULL
      );
    ''');
    await customStatement('''
      CREATE TABLE IF NOT EXISTS liked_artists (
        canonical_key TEXT NOT NULL PRIMARY KEY,
        artist_id TEXT NOT NULL,
        artist_name TEXT NOT NULL,
        artwork_url TEXT,
        created_at INTEGER NOT NULL
      );
    ''');
    await customStatement('''
      CREATE TABLE IF NOT EXISTS user_taste_profile (
        id INTEGER PRIMARY KEY CHECK (id = 1),
        languages_json TEXT NOT NULL,
        seed_artists_json TEXT NOT NULL,
        updated_at INTEGER NOT NULL
      );
    ''');
    await customStatement('''
      CREATE TABLE IF NOT EXISTS listening_signals (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        track_id TEXT NOT NULL,
        normalized_key TEXT NOT NULL,
        artist TEXT NOT NULL,
        normalized_artist TEXT NOT NULL,
        played_ms INTEGER NOT NULL,
        duration_ms INTEGER NOT NULL,
        signal_weight REAL NOT NULL,
        time_bucket TEXT NOT NULL,
        event_type TEXT NOT NULL,
        created_at INTEGER NOT NULL
      );
    ''');
    await customStatement('''
      CREATE TABLE IF NOT EXISTS impression_cooldown (
        normalized_key TEXT PRIMARY KEY,
        impressions INTEGER NOT NULL DEFAULT 0,
        dismissed_at INTEGER,
        last_shown_at INTEGER NOT NULL
      );
    ''');
    await customStatement('''
      CREATE TABLE IF NOT EXISTS co_listening_edges (
        source_key TEXT NOT NULL,
        target_key TEXT NOT NULL,
        target_track_id TEXT NOT NULL,
        target_title TEXT NOT NULL,
        target_artist TEXT NOT NULL,
        target_artwork_url TEXT,
        time_bucket TEXT NOT NULL,
        weight REAL NOT NULL DEFAULT 1.0,
        updated_at INTEGER NOT NULL,
        PRIMARY KEY (source_key, target_key, time_bucket)
      );
    ''');
    await customStatement('''
      CREATE TABLE IF NOT EXISTS artist_portraits (
        canonical_key TEXT PRIMARY KEY,
        artist_name TEXT NOT NULL,
        artwork_url TEXT NOT NULL,
        updated_at INTEGER NOT NULL
      );
    ''');
    await customStatement('''
      CREATE TABLE IF NOT EXISTS time_capsules (
        id TEXT PRIMARY KEY,
        title TEXT NOT NULL,
        note TEXT NOT NULL,
        tracks_json TEXT NOT NULL,
        unlock_at INTEGER NOT NULL,
        opened_at INTEGER,
        created_at INTEGER NOT NULL
      );
    ''');
  }

  @override
  MigrationStrategy get migration => MigrationStrategy(
    onCreate: (m) async {
      await m.createAll();
      await _ensureNegativeFeedbackTables();
      await _ensureGuardedExtendedColumns();
    },
    onUpgrade: (m, from, to) async {
      await _ensureNegativeFeedbackTables();
      await _ensureGuardedExtendedColumns();
    },
    beforeOpen: (details) async {
      await customStatement('PRAGMA foreign_keys = ON;');
      await _ensureNegativeFeedbackTables();
      await _ensureGuardedExtendedColumns();
    },
  );

  static LazyDatabase _openConnection() {
    return LazyDatabase(() async {
      final dbDir = await getApplicationDocumentsDirectory();
      final file = File(p.join(dbDir.path, AppConstants.databaseFileName));
      return NativeDatabase.createInBackground(file);
    });
  }
}
