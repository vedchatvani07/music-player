import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mobile/core/utils/track_normalization.dart';
import 'package:mobile/data/db/app_database.dart';
import 'package:mobile/data/db/daos/discovery_dao.dart';
import 'package:mobile/data/models/track.dart';
import 'package:mobile/data/providers/innertube_provider.dart';
import 'package:mobile/data/providers/jiosaavn_provider.dart';
import 'package:mobile/data/providers/lossless_addon_provider.dart';
import 'package:mobile/data/providers/soundcloud_provider.dart';
import 'package:mobile/data/services/discovery_language_guard.dart';
import 'package:mobile/data/services/discovery_paradise_service.dart';

class _TrackingAdapter implements HttpClientAdapter {
  bool closed = false;

  @override
  void close({bool force = false}) {
    closed = true;
  }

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

class _SeedMockInnerTube extends Fake implements InnerTubeProvider {
  _SeedMockInnerTube(this.byQueryContains, {this.relatedBySeed = const {}});

  final Map<String, List<Track>> byQueryContains;
  final Map<String, List<String>> relatedBySeed;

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
    return (
      albumBrowseIds: const <String>[],
      browseId: null,
      relatedArtists: relatedBySeed[artistBrowseIdOrName.toLowerCase()] ?? const <String>[],
      tracks: const <Track>[],
    );
  }

  @override
  Future<List<Track>> searchStudioAudio(
    String query, {
    int limit = 10,
    CancelToken? cancelToken,
  }) =>
      search(query, limit: limit, cancelToken: cancelToken);

  @override
  Future<List<Track>> search(
    String query, {
    int limit = 20,
    CancelToken? cancelToken,
  }) async {
    final lower = query.toLowerCase();
    for (final entry in byQueryContains.entries) {
      if (lower.contains(entry.key.toLowerCase())) {
        return entry.value;
      }
    }
    return const <Track>[];
  }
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

Track _track(String id, String title, String artist) => Track(
  id: id,
  title: title,
  artist: artist,
  durationMs: 210000,
  source: 'youtube',
  sourceId: id,
  language: 'English',
);

void main() {
  group('1.0.0+116 — Junk Variant & Base Track Key', () {
    test('isJunkDiscoveryVariant rejects live/slowed/acoustic/remix bracket and dash variants', () {
      expect(isJunkDiscoveryVariant('Starboy (Live)'), isTrue);
      expect(isJunkDiscoveryVariant('Starboy [Live]'), isTrue);
      expect(isJunkDiscoveryVariant('Starboy - Live'), isTrue);
      expect(isJunkDiscoveryVariant('Starboy (Slowed + Reverb)'), isTrue);
      expect(isJunkDiscoveryVariant('Starboy [Acoustic]'), isTrue);
      expect(isJunkDiscoveryVariant('Starboy (Remix)'), isTrue);
      expect(isJunkDiscoveryVariant('Starboy - Remix'), isTrue);
      expect(isJunkDiscoveryVariant('Starboy (Karaoke)'), isTrue);
      expect(isJunkDiscoveryVariant('Starboy (Tribute)'), isTrue);
      expect(isJunkDiscoveryVariant('Starboy (Cover)'), isTrue);

      // Normal studio tracks stay allowed.
      expect(isJunkDiscoveryVariant('Starboy'), isFalse);
      expect(isJunkDiscoveryVariant('Midnight Rain'), isFalse);

      // Instrumental allowed strictly when requested.
      expect(isJunkDiscoveryVariant('Dawn (Instrumental)'), isTrue);
      expect(
        isJunkDiscoveryVariant('Dawn (Instrumental)', allowInstrumental: true),
        isFalse,
      );
    });

    test('discoveryBaseTrackKey matches studio title with live/slowed/remix variants', () {
      expect(
        discoveryBaseTrackKey('Starboy (Live)', 'The Weeknd'),
        equals(discoveryBaseTrackKey('Starboy', 'The Weeknd')),
      );
      expect(
        discoveryBaseTrackKey('Starboy [Slowed + Reverb]', 'The Weeknd'),
        equals(discoveryBaseTrackKey('Starboy', 'The Weeknd')),
      );
      expect(
        discoveryBaseTrackKey('Starboy - Remix', 'The Weeknd'),
        equals(discoveryBaseTrackKey('Starboy', 'The Weeknd')),
      );
    });
  });

  group('1.0.0+116 — Shared Dio Protection', () {
    test('resetNetworkTransport never closes an injected Dio instance', () {
      final adapter1 = _TrackingAdapter();
      final dio1 = Dio()..httpClientAdapter = adapter1;
      final addon = LosslessAddonProvider(dio: dio1);
      addon.resetNetworkTransport();
      expect(adapter1.closed, isFalse);

      final adapter2 = _TrackingAdapter();
      final dio2 = Dio()..httpClientAdapter = adapter2;
      final jio = JioSaavnProvider(dio: dio2);
      jio.resetNetworkTransport();
      expect(adapter2.closed, isFalse);

      final adapter3 = _TrackingAdapter();
      final dio3 = Dio()..httpClientAdapter = adapter3;
      final sc = SoundCloudProvider(dio: dio3);
      sc.resetNetworkTransport();
      expect(adapter3.closed, isFalse);
    });
  });

  group('1.0.0+116 — 3-Seed Round-Robin & Per-Artist Cap', () {
    test('runUnheardTuner balances all 3 seed artists and caps any single artist at 2', () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final dao = DiscoveryDao(db);

      final yt = _SeedMockInnerTube(
        {
          'flood artist': [
            _track('yt:d1', 'Night Shift One', 'Flood Artist'),
            _track('yt:d2', 'Night Shift Two', 'Flood Artist'),
            _track('yt:d3', 'Night Shift Three', 'Flood Artist'),
            _track('yt:d4', 'Night Shift Four', 'Flood Artist'),
            _track('yt:d5', 'Drake Own Song', 'Drake'),
            _track('yt:d6', 'Toronto Live (Live)', 'Flood Artist'),
          ],
          'future peer': [
            _track('yt:m1', 'Dark Synth One', 'Future Peer'),
            _track('yt:m2', 'Dark Synth Two', 'Future Peer'),
            _track('yt:m3', 'Dark Synth Three', 'Future Peer'),
          ],
          'miles peer': [
            _track('yt:a1', 'Indie Riff One', 'Miles Peer'),
            _track('yt:a2', 'Indie Riff Two', 'Miles Peer'),
          ],
        },
        relatedBySeed: const {
          'drake': ['Flood Artist'],
          'metro boomin': ['Future Peer'],
          'arctic monkeys': ['Miles Peer'],
        },
      );

      final dio = Dio()..httpClientAdapter = _TrackingAdapter();
      final service = DiscoveryParadiseService(
        discoveryDao: dao,
        innerTube: yt,
        jioSaavn: _EmptyJioSaavn(),
        dio: dio,
      );

      final results = await service.runUnheardTuner(
        const UnheardTunerQuery(
          seedArtists: ['Drake', 'Metro Boomin', 'Arctic Monkeys'],
          language: DiscoveryLanguage.english,
          era: DiscoveryEra.any,
          artistScope: UnheardArtistScope.similarArtists,
          limit: 12,
        ),
      );

      // Selected seed artist itself and junk live variant must be excluded.
      expect(results.any((c) => c.track.id == 'yt:d5'), isFalse);
      expect(results.any((c) => c.track.id == 'yt:d6'), isFalse);

      // All 3 seeds must be represented in the first 3 positions (round-robin!).
      final firstThreeSeeds = results
          .take(3)
          .map((c) => c.seedArtist?.toLowerCase())
          .toSet();
      expect(
        firstThreeSeeds,
        equals({'drake', 'metro boomin', 'arctic monkeys'}),
      );

      // No single artist may exceed 2 tracks per batch.
      final counts = <String, int>{};
      for (final c in results) {
        final key = canonicalArtistKey(c.track.artist);
        counts[key] = (counts[key] ?? 0) + 1;
      }
      for (final entry in counts.entries) {
        expect(
          entry.value,
          lessThanOrEqualTo(2),
          reason: '${entry.key} exceeded cap of 2 tracks',
        );
      }
    });
  });
}
