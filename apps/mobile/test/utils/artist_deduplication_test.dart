import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mobile/core/utils/track_normalization.dart';
import 'package:mobile/data/db/app_database.dart';
import 'package:mobile/data/models/track.dart';
import 'package:mobile/data/providers/stream_resolver.dart';
import 'package:mobile/data/services/recommendation_service.dart';

void main() {
  test('canonicalArtistKey and deduplicateArtistEntries collapse topic, collaboration, and near-duplicate variants into The Weeknd', () {
    expect(cleanDisplayArtistName('The Weeknd - Topic'), 'The Weeknd');
    expect(cleanDisplayArtistName('The Weeknd, Daft Punk'), 'The Weeknd');
    expect(canonicalArtistKey('The Weeknd - Topic'), 'weeknd');
    expect(canonicalArtistKey('The Weeknd, Daft Punk'), 'weeknd');
    expect(canonicalArtistKey('Weekend'), 'weekend');
    expect(isNearDuplicateArtistKey('weeknd', 'weekend'), isTrue);

    final rawCandidates = <({String name, String? art, double score})>[
      (name: 'Weekend', art: null, score: 0.4),
      (name: 'The Weeknd - Topic', art: null, score: 0.8),
      (
        name: 'The Weeknd',
        art: 'https://img.example/weeknd.jpg',
        score: 1.5,
      ),
      (name: 'The Weeknd, Daft Punk', art: null, score: 0.9),
      (name: 'Arijit Singh', art: 'https://img.example/arijit.jpg', score: 1.2),
    ];

    final deduped = deduplicateArtistEntries(
      rawCandidates,
      nameOf: (e) => e.name,
      artworkOf: (e) => e.art,
      scoreOf: (e) => e.score,
    );

    expect(deduped.length, 2);
    expect(deduped.first.name, 'The Weeknd');
    expect(deduped.first.art, 'https://img.example/weeknd.jpg');
    expect(deduped.last.name, 'Arijit Singh');
  });

  test('RecommendationService deduplicates Favorite Artists across noisy variants', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);

    const tracks = [
      Track(
        id: 'yt:w1',
        title: 'Blinding Lights',
        artist: 'The Weeknd',
        artworkUrl: 'https://img.example/bl.jpg',
        durationMs: 200000,
        source: 'youtube',
        sourceId: 'w1',
      ),
      Track(
        id: 'yt:w2',
        title: 'Starboy',
        artist: 'The Weeknd, Daft Punk',
        durationMs: 230000,
        source: 'youtube',
        sourceId: 'w2',
      ),
      Track(
        id: 'yt:w3',
        title: 'Save Your Tears',
        artist: 'The Weeknd - Topic',
        durationMs: 215000,
        source: 'youtube',
        sourceId: 'w3',
      ),
      Track(
        id: 'yt:w4',
        title: 'Tribute Cover',
        artist: 'Weekend',
        durationMs: 195000,
        source: 'youtube',
        sourceId: 'w4',
      ),
    ];

    await db.tracksDao.upsertTracks(tracks);
    for (final t in tracks) {
      await db.libraryDao.recordHistory(
        trackId: t.id,
        playedDurationMs: 190000,
      );
    }

    final resolver = StreamResolver(
      downloadsDao: db.downloadsDao,
      tracksDao: db.tracksDao,
      settingsDao: db.settingsDao,
      providers: const [],
    );
    final rec = RecommendationService(
      libraryDao: db.libraryDao,
      streamResolver: resolver,
      discoveryFetcher: (_, _) async => const [],
    );

    final feed = await rec.buildHomeFeed(allowNetwork: false);
    expect(feed.artists.length, 1);
    expect(feed.artists.single.name, 'The Weeknd');
    expect(feed.artists.single.artworkUrl, 'https://img.example/bl.jpg');
  });
}
