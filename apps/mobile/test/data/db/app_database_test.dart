import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mobile/core/constants/app_constants.dart';
import 'package:mobile/data/db/app_database.dart';
import 'package:mobile/data/models/download_item.dart';
import 'package:mobile/data/models/track.dart';

void main() {
  late AppDatabase db;

  const trackOne = Track(
    id: 'yt:abc123',
    title: 'Midnight City',
    artist: 'M83',
    album: "Hurry Up, We're Dreaming",
    durationMs: 243000,
    artworkUrl: 'https://example.com/m83.jpg',
    source: 'youtube',
    sourceId: 'abc123',
  );

  const trackTwo = Track(
    id: 'local:song2',
    title: 'Starboy',
    artist: 'The Weeknd',
    album: 'Starboy',
    durationMs: 230000,
    source: 'local',
    sourceId: '/storage/emulated/0/Music/starboy.mp3',
    localPath: '/storage/emulated/0/Music/starboy.mp3',
  );

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
  });

  tearDown(() async {
    await db.close();
  });

  test('tracks CRUD, resolved source updates, and offline search work cleanly', () async {
    await db.tracksDao.upsertTracks([trackOne, trackTwo]);

    final fetched = await db.tracksDao.getTrackById(trackOne.id);
    expect(fetched, isNotNull);
    expect(fetched!.title, 'Midnight City');
    expect(fetched.artist, 'M83');

    // Update resolved source (e.g. lazy spotify_import resolution)
    await db.tracksDao.updateResolvedSource(
      trackId: trackOne.id,
      source: 'jiosaavn',
      sourceId: 'saavn-999',
    );
    final updated = await db.tracksDao.getTrackById(trackOne.id);
    expect(updated!.source, 'jiosaavn');
    expect(updated.sourceId, 'saavn-999');

    // Mark trackOne as completed offline download so offline search finds both local & downloaded
    await db.downloadsDao.upsertDownload(
      DownloadItem(
        trackId: trackOne.id,
        filePath: '/data/downloads/audio/yt_abc123.m4a',
        format: 'm4a',
        sizeBytes: 4200000,
        status: DownloadStatus.completed,
        progress: 1.0,
        downloadedAt: DateTime(2026, 12, 9),
      ),
    );

    final m83Results = await db.tracksDao.searchOfflineTracks('Midnight');
    expect(m83Results.map((t) => t.id), [trackOne.id]);

    final localResults = await db.tracksDao.searchOfflineTracks('Weeknd');
    expect(localResults.map((t) => t.id), [trackTwo.id]);
  });

  test('favorites, playlists, history, and recent searches operate accurately', () async {
    await db.tracksDao.upsertTracks([trackOne, trackTwo]);

    // Favorites toggle
    final liked = await db.libraryDao.toggleFavorite(trackOne.id);
    expect(liked, isTrue);
    expect(await db.libraryDao.isFavorite(trackOne.id), isTrue);

    final favList = await db.libraryDao.watchFavorites().first;
    expect(favList.map((t) => t.id), [trackOne.id]);

    final unliked = await db.libraryDao.toggleFavorite(trackOne.id);
    expect(unliked, isFalse);
    expect(await db.libraryDao.isFavorite(trackOne.id), isFalse);

    // Playlists ordering & replacement
    await db.libraryDao.upsertPlaylist(
      id: 'pl-1',
      name: 'Night Drive',
      description: 'Synth & Chill',
    );
    await db.libraryDao.addTrackToPlaylist(playlistId: 'pl-1', trackId: trackOne.id);
    await db.libraryDao.addTrackToPlaylist(playlistId: 'pl-1', trackId: trackTwo.id);

    var plTracks = await db.libraryDao.getPlaylistTracks('pl-1');
    expect(plTracks.map((t) => t.id), [trackOne.id, trackTwo.id]);

    await db.libraryDao.replacePlaylistTracks(
      playlistId: 'pl-1',
      trackIds: [trackTwo.id, trackOne.id],
    );
    plTracks = await db.libraryDao.getPlaylistTracks('pl-1');
    expect(plTracks.map((t) => t.id), [trackTwo.id, trackOne.id]);

    // History & recent searches
    await db.libraryDao.recordHistory(trackId: trackOne.id, playedDurationMs: 120000);
    final recentHist = await db.libraryDao.getRecentHistory(limit: 10);
    expect(recentHist.map((t) => t.id), [trackOne.id]);

    await db.libraryDao.addRecentSearch('Synthwave');
    final searches = await db.libraryDao.watchRecentSearches().first;
    expect(searches.map((s) => s.query), ['Synthwave']);
    await db.libraryDao.clearRecentSearches();
    expect(await db.libraryDao.watchRecentSearches().first, isEmpty);
  });

  test('downloads, lyrics cache, track preferences, and settings including 14-day SponsorBlock TTL persist properly', () async {
    await db.tracksDao.upsertTrack(trackOne);

    // Downloads progress update
    await db.downloadsDao.upsertDownload(
      DownloadItem(
        trackId: trackOne.id,
        filePath: '/tmp/part.m4a',
        format: 'm4a',
        sizeBytes: 0,
        status: DownloadStatus.downloading,
        progress: 0.25,
        downloadedAt: DateTime(2026, 12, 9),
      ),
    );
    expect(await db.downloadsDao.getCompletedDownload(trackOne.id), isNull);

    await db.downloadsDao.updateProgress(
      trackId: trackOne.id,
      status: DownloadStatus.completed,
      progress: 1.0,
      sizeBytes: 5120000,
    );
    final completed = await db.downloadsDao.getCompletedDownload(trackOne.id);
    expect(completed, isNotNull);
    expect(completed!.isCompleted, isTrue);
    expect(await db.downloadsDao.getTotalCompletedBytes(), 5120000);

    // LyricsCache & TrackPreferences
    await db.lyricsDao.saveLyricsCache(
      trackId: trackOne.id,
      syncedLrc: '[00:12.50]Waiting in a car',
      plainLyrics: 'Waiting in a car',
      isInstrumental: false,
    );
    final cachedLrc = await db.lyricsDao.getCachedLyrics(trackOne.id);
    expect(cachedLrc?.syncedLrc, '[00:12.50]Waiting in a car');

    await db.lyricsDao.setPinnedLyricStyle(trackId: trackOne.id, styleId: 'hyperspace');
    expect(await db.lyricsDao.getPinnedLyricStyle(trackOne.id), 'hyperspace');

    // Settings & 14-day SponsorBlock TTL
    await db.settingsDao.setBoolSetting(AppConstants.settingSponsorBlockEnabled, true);
    expect(
      await db.settingsDao.getBoolSetting(
        AppConstants.settingSponsorBlockEnabled,
        defaultValue: false,
      ),
      isTrue,
    );

    final fetchedAt = DateTime(2026, 12, 1, 12, 0);
    await db.settingsDao.saveSponsorBlockCache(
      youtubeId: 'abc123',
      segmentsJson: '[{"uuid":"u1","startMs":0,"endMs":12000,"category":"intro"}]',
      fetchedAt: fetchedAt,
    );
    expect(
      await db.settingsDao.getValidSponsorBlockCache(
        'abc123',
        now: fetchedAt.add(const Duration(days: 13)),
      ),
      isNotNull,
    );
    expect(
      await db.settingsDao.getValidSponsorBlockCache(
        'abc123',
        now: fetchedAt.add(const Duration(days: 15)),
      ),
      isNull,
    );
  });

  test('ON DELETE CASCADE cleans dependent Downloads, Favorites, History, LyricsCache, TrackPreferences, and PlaylistTracks', () async {
    await db.tracksDao.upsertTrack(trackOne);
    await db.libraryDao.upsertPlaylist(id: 'pl-cascade', name: 'Cascade');
    await db.libraryDao.addTrackToPlaylist(playlistId: 'pl-cascade', trackId: trackOne.id);
    await db.libraryDao.toggleFavorite(trackOne.id);
    await db.libraryDao.recordHistory(trackId: trackOne.id, playedDurationMs: 5000);
    await db.downloadsDao.upsertDownload(
      DownloadItem(
        trackId: trackOne.id,
        filePath: '/downloads/yt_abc123.m4a',
        format: 'm4a',
        sizeBytes: 1234,
        status: DownloadStatus.completed,
        progress: 1.0,
        downloadedAt: DateTime(2026, 12, 9),
      ),
    );
    await db.lyricsDao.saveLyricsCache(trackId: trackOne.id, syncedLrc: '[00:01.00]Hi');
    await db.lyricsDao.setPinnedLyricStyle(trackId: trackOne.id, styleId: 'ship');

    // Delete parent track -> every FK child must cascade cleanly
    final deleted = await db.tracksDao.deleteTrack(trackOne.id);
    expect(deleted, 1);

    expect(await db.downloadsDao.getDownload(trackOne.id), isNull);
    expect(await db.libraryDao.isFavorite(trackOne.id), isFalse);
    expect(await db.libraryDao.getRecentHistory(), isEmpty);
    expect(await db.libraryDao.getPlaylistTracks('pl-cascade'), isEmpty);
    expect(await db.lyricsDao.getCachedLyrics(trackOne.id), isNull);
    expect(await db.lyricsDao.getPinnedLyricStyle(trackOne.id), isNull);
  });

  test('external audio source URL defaults cleanly, persists explicit disable "", and accepts custom URLs', () async {
    // Fresh DB (null setting) returns default URL
    expect(
      await db.settingsDao.getExternalAddonUrl(),
      AppConstants.defaultExternalAddonUrl,
    );

    // Explicitly saving empty string disables addon and does not snap back to default
    await db.settingsDao.setExternalAddonUrl('');
    expect(await db.settingsDao.getExternalAddonUrl(), '');

    // Re-checking raw key confirms "" is explicitly stored rather than null
    expect(
      await db.settingsDao.getSetting(AppConstants.settingExternalAddonUrl),
      '',
    );

    // Custom URL trims whitespace and trailing slashes
    await db.settingsDao.setExternalAddonUrl('  https://custom-audio.example/  ');
    expect(
      await db.settingsDao.getExternalAddonUrl(),
      'https://custom-audio.example',
    );

    // Clearing again disables cleanly
    await db.settingsDao.setExternalAddonUrl('   ');
    expect(await db.settingsDao.getExternalAddonUrl(), '');
  });
}
