import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mobile/core/utils/track_normalization.dart';
import 'package:mobile/data/db/app_database.dart';
import 'package:mobile/data/db/daos/library_dao.dart';
import 'package:mobile/data/models/track.dart';
import 'package:mobile/data/providers/stream_resolver.dart';
import 'package:mobile/data/services/recommendation_service.dart';

void main() {
  late AppDatabase db;
  late RecommendationService service;

  const ytBlinding = Track(
    id: 'yt:bl1',
    title: 'Blinding Lights (Official Audio)',
    artist: 'The Weeknd',
    album: 'After Hours',
    durationMs: 202000,
    source: 'youtube',
    sourceId: 'bl1',
  );

  const jioBlindingDuplicate = Track(
    id: 'js:bl1',
    title: 'Blinding Lights',
    artist: 'The Weeknd',
    album: 'After Hours',
    durationMs: 200000,
    source: 'jiosaavn',
    sourceId: 'js_bl1',
  );

  const ytStarboy = Track(
    id: 'yt:sb1',
    title: 'Starboy',
    artist: 'The Weeknd ft. Daft Punk',
    album: 'Starboy',
    durationMs: 230000,
    source: 'youtube',
    sourceId: 'sb1',
  );

  const ytKesariya = Track(
    id: 'yt:kes1',
    title: 'Kesariya',
    artist: 'Arijit Singh',
    album: 'Brahmastra',
    durationMs: 268000,
    source: 'youtube',
    sourceId: 'kes1',
  );

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    final resolver = StreamResolver(
      downloadsDao: db.downloadsDao,
      tracksDao: db.tracksDao,
      settingsDao: db.settingsDao,
      providers: const [],
    );
    service = RecommendationService(
      libraryDao: db.libraryDao,
      streamResolver: resolver,
      discoveryFetcher: (_, _) async => const [
        jioBlindingDuplicate,
        ytStarboy,
        ytKesariya,
      ],
    );
  });

  tearDown(() async {
    await db.close();
  });

  test('tracks marked Not interested are excluded by trackId and cross-provider normalized title+artist, and unhideTrack restores them', () async {
    await db.tracksDao.upsertTracks([ytBlinding, ytStarboy, ytKesariya]);
    await db.libraryDao.recordHistory(trackId: ytBlinding.id, playedDurationMs: 180000);
    await db.libraryDao.recordHistory(trackId: ytKesariya.id, playedDurationMs: 200000);

    // Hide YouTube version of Blinding Lights
    await db.libraryDao.hideTrack(ytBlinding);

    final feedHidden = await service.buildHomeFeed(forceRefresh: true);
    final visibleHidden = [
      ...feedHidden.recentlyPlayed,
      ...feedHidden.quickResume,
      ...feedHidden.topPicks,
      ...feedHidden.quickPicks,
      ...feedHidden.heavyRotation,
      ...feedHidden.freshFinds,
      for (final s in feedHidden.artistShelves) ...s.tracks,
    ];
    final idsHidden = visibleHidden.map((t) => t.id).toSet();

    // Both YouTube ID and cross-provider JioSaavn duplicate must be excluded everywhere
    expect(idsHidden, isNot(contains(ytBlinding.id)));
    expect(idsHidden, isNot(contains(jioBlindingDuplicate.id)));
    expect(idsHidden, contains(ytKesariya.id));

    // Undo / restore cleanly
    await db.libraryDao.unhideTrack(
      ytBlinding.id,
      normalizedTrackKey(ytBlinding),
    );
    final feedRestored = await service.buildHomeFeed(allowNetwork: false);
    final restoredKeys = [
      ...feedRestored.recentlyPlayed,
      ...feedRestored.quickResume,
      ...feedRestored.topPicks,
      ...feedRestored.quickPicks,
      ...feedRestored.heavyRotation,
      ...feedRestored.freshFinds,
      for (final s in feedRestored.artistShelves) ...s.tracks,
    ].map(normalizedTrackKey).toSet();
    expect(restoredKeys, contains(normalizedTrackKey(ytBlinding)));
  });

  test('marking 1 song Not interested down-weights artist by 25% without hiding other songs, while hideArtist removes all tracks by that artist', () async {
    await db.tracksDao.upsertTracks([ytBlinding, ytStarboy, ytKesariya]);
    await db.libraryDao.recordHistory(trackId: ytBlinding.id, playedDurationMs: 180000);
    await db.libraryDao.recordHistory(trackId: ytStarboy.id, playedDurationMs: 180000);
    await db.libraryDao.recordHistory(trackId: ytKesariya.id, playedDurationMs: 180000);

    final baseline = service.computeArtistAffinityScores(
      history: const [ytBlinding, ytStarboy],
      favorites: const [],
      feedback: const HiddenFeedbackSnapshot(),
    );

    // Dislike 1 song by The Weeknd
    await db.libraryDao.hideTrack(ytBlinding);
    final afterOneDislike = await db.libraryDao.getHiddenFeedbackSnapshot();
    final downWeighted = service.computeArtistAffinityScores(
      history: const [ytBlinding, ytStarboy],
      favorites: const [],
      feedback: afterOneDislike,
    );

    expect(
      downWeighted['the weeknd'],
      closeTo(baseline['the weeknd']! * 0.75, 0.001),
    );

    // Starboy (another track by The Weeknd) still remains eligible across Home shelves
    final feedSoft = await service.buildHomeFeed(allowNetwork: false);
    final softAll = [
      ...feedSoft.recentlyPlayed,
      ...feedSoft.quickResume,
      ...feedSoft.topPicks,
      ...feedSoft.quickPicks,
      ...feedSoft.heavyRotation,
      ...feedSoft.freshFinds,
      for (final s in feedSoft.artistShelves) ...s.tracks,
    ];
    expect(softAll.any((t) => t.id == ytStarboy.id), isTrue);

    // Now hide The Weeknd completely ("Also hide artist")
    await db.libraryDao.hideArtist('The Weeknd');
    final feedArtistHidden = await service.buildHomeFeed(allowNetwork: false);
    final hiddenAll = [
      ...feedArtistHidden.recentlyPlayed,
      ...feedArtistHidden.quickResume,
      ...feedArtistHidden.topPicks,
      ...feedArtistHidden.quickPicks,
      ...feedArtistHidden.heavyRotation,
      ...feedArtistHidden.freshFinds,
      for (final s in feedArtistHidden.artistShelves) ...s.tracks,
    ];

    expect(
      hiddenAll.any(
        (t) => normalizePrimaryArtist(t.artist) == 'the weeknd',
      ),
      isFalse,
    );
    expect(
      feedArtistHidden.artists.any(
        (a) => normalizePrimaryArtist(a.name) == 'the weeknd',
      ),
      isFalse,
    );
    expect(
      hiddenAll.any((t) => t.id == ytKesariya.id),
      isTrue,
    );
  });
}
