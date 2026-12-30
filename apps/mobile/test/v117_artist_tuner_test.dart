import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mobile/data/db/app_database.dart';
import 'package:mobile/data/db/daos/discovery_dao.dart';
import 'package:mobile/data/models/track.dart';
import 'package:mobile/data/providers/innertube_provider.dart';
import 'package:mobile/data/providers/jiosaavn_provider.dart';
import 'package:mobile/data/services/discovery_language_guard.dart';
import 'package:mobile/data/services/discovery_paradise_service.dart';

class _EmptyJsonAdapter implements HttpClientAdapter {
  @override
  void close({bool force = false}) {}

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    return ResponseBody.fromString('{"data":[]}', 200, headers: {
      Headers.contentTypeHeader: ['application/json'],
    });
  }
}

class _FakeArtistCatalogInnerTube extends Fake implements InnerTubeProvider {
  _FakeArtistCatalogInnerTube({
    this.discogTracks = const {},
    this.relatedBySeed = const {},
    this.studioSearch = const {},
  });

  final Map<String, List<Track>> discogTracks;
  final Map<String, List<String>> relatedBySeed;
  final Map<String, List<Track>> studioSearch;

  @override
  Future<({
    List<String> albumBrowseIds,
    String? browseId,
    List<String> relatedArtists,
    List<Track> tracks,
  })> fetchArtistDiscography(
    String artistBrowseIdOrName, {
    CancelToken? cancelToken,
  }) async {
    final key = artistBrowseIdOrName.toLowerCase();
    return (
      albumBrowseIds: const <String>[],
      browseId: null,
      relatedArtists: relatedBySeed[key] ?? const <String>[],
      tracks: discogTracks[key] ?? const <Track>[],
    );
  }

  @override
  Future<List<Track>> searchStudioAudio(
    String query, {
    int limit = 10,
    CancelToken? cancelToken,
  }) async {
    return studioSearch[query.toLowerCase()] ?? const <Track>[];
  }

  @override
  Future<List<Track>> search(
    String query, {
    int limit = 20,
    CancelToken? cancelToken,
  }) async =>
      const <Track>[];
}

class _EmptyJioSaavn extends Fake implements JioSaavnProvider {
  @override
  Future<List<Track>> search(
    String query, {
    int limit = 20,
    CancelToken? cancelToken,
  }) async =>
      const <Track>[];
}

Track _t(String id, String title, String artist, {int? year}) => Track(
  id: id,
  title: title,
  artist: artist,
  durationMs: 210000,
  source: 'youtube',
  sourceId: id,
  language: 'English',
  releaseYear: year,
);

void main() {
  group('1.0.0+117 — Strict Artist Matching & Compilation Filter', () {
    test('trackMatchesTargetArtist enforces exact canonical matching across collab delimiters', () {
      expect(
        DiscoveryParadiseService.trackMatchesTargetArtist('Drake', 'Drake'),
        isTrue,
      );
      expect(
        DiscoveryParadiseService.trackMatchesTargetArtist(
          'Drake, 21 Savage',
          'Drake',
        ),
        isTrue,
      );
      expect(
        DiscoveryParadiseService.trackMatchesTargetArtist(
          '21 Savage feat. Drake',
          'Drake',
        ),
        isTrue,
      );
      expect(
        DiscoveryParadiseService.trackMatchesTargetArtist(
          'Nick Drake',
          'Drake',
        ),
        isFalse,
      );
      expect(
        DiscoveryParadiseService.trackMatchesTargetArtist(
          'The Libertines - Indie Classics',
          'Drake',
        ),
        isFalse,
      );
    });

    test('isCompilationOrPlaylistArtist rejects noisy compilation credits and allows real artists', () {
      expect(
        DiscoveryParadiseService.isCompilationOrPlaylistArtist(
          'The Libertines - Indie Classics',
        ),
        isTrue,
      );
      expect(
        DiscoveryParadiseService.isCompilationOrPlaylistArtist(
          'Various Artists',
        ),
        isTrue,
      );
      expect(
        DiscoveryParadiseService.isCompilationOrPlaylistArtist(
          'Best of 2010s Hits',
        ),
        isTrue,
      );
      expect(
        DiscoveryParadiseService.isCompilationOrPlaylistArtist(
          'Arctic Monkeys',
        ),
        isFalse,
      );
    });
  });

  group('1.0.0+117 — By Selected vs Similar Artists', () {
    test('selectedArtists returns ONLY unheard tracks by the 3 chosen artists in round-robin order', () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final dao = DiscoveryDao(db);

      final heardTrack = _t('yt:w_heard', 'Blinding Lights', 'The Weeknd');
      await db.tracksDao.upsertTrack(heardTrack);
      await db.libraryDao.recordHistory(
        trackId: heardTrack.id,
        playedDurationMs: 120000,
      );

      final fakeYt = _FakeArtistCatalogInnerTube(
        discogTracks: {
          'the weeknd': [
            heardTrack,
            _t('yt:w_live', 'Blinding Lights (Live)', 'The Weeknd'),
            _t('yt:w1', 'Montreal', 'The Weeknd', year: 2011),
            _t('yt:w2', 'Adaptation', 'The Weeknd', year: 2013),
            _t('yt:w_bad1', 'Halo', 'Beyoncé'),
            _t('yt:w_bad2', 'Poker Face', 'Lady Gaga'),
          ],
          'arctic monkeys': [
            _t('yt:am1', 'Crying Lightning', 'Arctic Monkeys', year: 2009),
            _t('yt:am2', 'Secret Door', 'Arctic Monkeys', year: 2009),
            _t('yt:am_comp', 'Indie Track', 'The Libertines - Indie Classics'),
          ],
          'drake': [
            _t('yt:d1', 'Tuscan Leather', 'Drake', year: 2013),
            _t('yt:d2', 'Weston Road Flows', 'Drake, 21 Savage', year: 2016),
            _t('yt:d_bad', 'Pink Moon', 'Nick Drake'),
          ],
        },
      );

      final service = DiscoveryParadiseService(
        discoveryDao: dao,
        innerTube: fakeYt,
        jioSaavn: _EmptyJioSaavn(),
        dio: Dio()..httpClientAdapter = _EmptyJsonAdapter(),
      );

      final results = await service.runUnheardTuner(
        const UnheardTunerQuery(
          seedArtists: ['The Weeknd', 'Arctic Monkeys', 'Drake'],
          language: DiscoveryLanguage.any,
          era: DiscoveryEra.any,
          artistScope: UnheardArtistScope.selectedArtists,
          limit: 12,
        ),
      );

      expect(results.length, 6);
      final ids = results.map((e) => e.track.id).toSet();
      expect(ids, equals({'yt:w1', 'yt:w2', 'yt:am1', 'yt:am2', 'yt:d1', 'yt:d2'}));

      // First 3 items cover all 3 chosen artists round-robin.
      final firstThreeSeeds = results
          .take(3)
          .map((c) => c.seedArtist?.toLowerCase())
          .toSet();
      expect(
        firstThreeSeeds,
        equals({'the weeknd', 'arctic monkeys', 'drake'}),
      );
      expect(
        results.every((c) => c.reasonTag.contains('Unheard by ')),
        isTrue,
      );
    });

    test('similarArtists excludes seed artists and rejects mismatched/compilation tracks', () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final dao = DiscoveryDao(db);

      final fakeYt = _FakeArtistCatalogInnerTube(
        relatedBySeed: const {
          'drake': ['Partynextdoor', 'The Libertines - Indie Classics'],
        },
        studioSearch: {
          'partynextdoor': [
            _t('yt:p1', 'Break From Toronto', 'Partynextdoor'),
            _t('yt:p_seed', 'Marvin Room', 'Drake'),
            _t('yt:p_bad', 'Pink Moon', 'Nick Drake'),
            _t('yt:p_comp', 'Classics Cut', 'Various Artists'),
          ],
        },
      );

      final service = DiscoveryParadiseService(
        discoveryDao: dao,
        innerTube: fakeYt,
        jioSaavn: _EmptyJioSaavn(),
        dio: Dio()..httpClientAdapter = _EmptyJsonAdapter(),
      );

      final results = await service.runUnheardTuner(
        const UnheardTunerQuery(
          seedArtists: ['Drake'],
          language: DiscoveryLanguage.any,
          era: DiscoveryEra.any,
          artistScope: UnheardArtistScope.similarArtists,
          limit: 12,
        ),
      );

      expect(results.map((c) => c.track.id).toList(), equals(['yt:p1']));
      expect(results.first.reasonTag, contains('Similar to Drake'));
    });
  });
}
