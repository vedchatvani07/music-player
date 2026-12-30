import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mobile/audio/audio_providers.dart';
import 'package:mobile/audio/cache_manager.dart';
import 'package:mobile/audio/melo_audio_handler.dart';
import 'package:mobile/core/audio/osmosis_transition_engine.dart';
import 'package:mobile/core/recommendations/recommendation_engine.dart';
import 'package:mobile/core/social/collab_blend_service.dart';
import 'package:mobile/core/sync/cloud_sync_controller.dart';
import 'package:mobile/core/sync/cloud_sync_models.dart';
import 'package:mobile/core/sync/cloud_sync_service.dart';
import 'package:mobile/data/db/app_database.dart';
import 'package:mobile/data/db/daos/library_dao.dart';
import 'package:mobile/data/lyrics/lrclib_service.dart';
import 'package:mobile/data/lyrics/lyrics_normalizer.dart';
import 'package:mobile/data/models/download_item.dart';
import 'package:mobile/data/models/lyric_models.dart';
import 'package:mobile/data/models/track.dart';
import 'package:mobile/data/providers/innertube_provider.dart';
import 'package:mobile/data/providers/jiosaavn_provider.dart';
import 'package:mobile/data/providers/stream_resolver.dart';
import 'package:mobile/data/services/fresh_finds_service.dart';
import 'package:mobile/data/services/new_release_radar_service.dart';
import 'package:mobile/data/services/recommendation_service.dart';
import 'package:mobile/features/player/depth_lyrics_view.dart';
import 'package:mobile/screens/home_screen.dart';
import 'package:mobile/screens/library_screen.dart';
import 'package:mobile/screens/playlist_screen.dart';
import 'package:mobile/theme/oled_theme.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _MemTokenStore implements SecureTokenStore {
  _MemTokenStore(this._initialSession);
  String? _initialSession;
  @override
  Future<void> delete(String key) async => _initialSession = null;
  @override
  Future<String?> read(String key) async => _initialSession;
  @override
  Future<void> write(String key, String value) async => _initialSession = value;
}

class _FakeLibraryDao extends Fake implements LibraryDao {
  @override
  Stream<List<Track>> watchPlaylistTracks(String playlistId) =>
      Stream.value(const <Track>[]);
}

class _NoopCacheManager extends Fake implements CacheManager {
  @override
  Future<int> reconcileOfflineDownloads() async => 0;
}

class _NoopAudioHandler extends Fake implements MeloAudioHandler {
  @override
  Stream<TransitionPreferences> get transitionPreferencesStream =>
      Stream.value(const TransitionPreferences());
  @override
  Track? get currentTrack => null;
}

class _FakeCollabAdapter implements HttpClientAdapter {
  @override
  void close({bool force = false}) {}

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<List<int>>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    if (options.path.endsWith('/api/collab/create')) {
      return ResponseBody.fromString(
        jsonEncode({
          'playlist': {
            'id': 'pl_local_1',
            'inviteCode': 'ABC123',
            'ownerId': 'u_me',
            'name': 'Late Night Indie',
            'isLocked': false,
            'version': 1,
            'status': 'active',
            'updatedAt': 1000,
          },
          'members': [
            {
              'userId': 'u_me',
              'username': 'Ved',
              'role': 'owner',
              'joinedAt': 1000,
            },
          ],
          'tracks': const [],
        }),
        200,
        headers: {
          Headers.contentTypeHeader: [Headers.jsonContentType],
        },
      );
    }
    if (options.path.endsWith('/api/collab')) {
      return ResponseBody.fromString(
        jsonEncode({'playlists': const []}),
        200,
        headers: {
          Headers.contentTypeHeader: [Headers.jsonContentType],
        },
      );
    }
    return ResponseBody.fromString(
      '{}',
      404,
      headers: {
        Headers.contentTypeHeader: [Headers.jsonContentType],
      },
    );
  }
}

class _LyricsHttpMockAdapter implements HttpClientAdapter {
  _LyricsHttpMockAdapter(this.handler);

  final Future<ResponseBody> Function(RequestOptions options) handler;
  final List<String> requestedUrls = <String>[];

  @override
  void close({bool force = false}) {}

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<List<int>>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requestedUrls.add(options.uri.toString());
    return handler(options);
  }
}

class _SpyRegionalInnerTube extends InnerTubeProvider {
  _SpyRegionalInnerTube({this.onSearch, this.nativeLyricsResult})
    : super(fetchVisitorData: false, verifyStreamBytes: false);

  final Future<List<Track>> Function(String query, String gl, String hl)?
      onSearch;
  final ({String? syncedLrc, String? plainLyrics, String? submitterName})?
      nativeLyricsResult;
  final List<({String query, String gl, String hl})> searchCalls = [];

  @override
  Future<List<Track>> searchStudioAudioRegional(
    String query, {
    int limit = 10,
    CancelToken? cancelToken,
    String gl = 'US',
    String hl = 'en',
  }) async {
    searchCalls.add((query: query, gl: gl, hl: hl));
    if (onSearch != null) {
      return onSearch!(query, gl, hl);
    }
    return const <Track>[];
  }

  @override
  Future<({String? syncedLrc, String? plainLyrics, String? submitterName})?>
  fetchNativeLyrics(String videoId, {CancelToken? cancelToken}) async {
    return nativeLyricsResult;
  }
}

class _SpyJioSaavn extends JioSaavnProvider {
  bool wasCalled = false;

  @override
  Future<List<Track>> search(
    String query, {
    int limit = 20,
    CancelToken? cancelToken,
  }) async {
    wasCalled = true;
    return const <Track>[
      Track(
        id: 'js:saavn_hindi_1',
        title: 'Chaleya',
        artist: 'Arijit Singh',
        durationMs: 200000,
        source: 'jiosaavn',
        sourceId: 'saavn_hindi_1',
      ),
    ];
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Section 1 — Immediate Collab Pill Visibility & Persistence', () {
    test('hasActiveCollab supports active/null status and rejects ended', () {
      expect(
        isPlaylistCollabActive(collabId: 'c1', collabStatus: null),
        isTrue,
      );
      expect(
        isPlaylistCollabActive(collabId: 'c1', collabStatus: 'active'),
        isTrue,
      );
      expect(
        isPlaylistCollabActive(collabId: 'c1', collabStatus: 'ended'),
        isFalse,
      );
      expect(
        isPlaylistCollabActive(collabId: '', collabStatus: 'active'),
        isFalse,
      );
    });

    testWidgets(
      'creating collab immediately persists meta and shows Collab · 1 pill on PlaylistScreen and LibraryScreen',
      (tester) async {
        final db = AppDatabase(NativeDatabase.memory());

        await db.libraryDao.upsertPlaylist(
          id: 'pl_local_1',
          name: 'Late Night Indie',
        );

        final dio = Dio()..httpClientAdapter = _FakeCollabAdapter();
        final cloudSync = CloudSyncService(
          database: db,
          dio: dio,
          tokenStore: _MemTokenStore(
            jsonEncode({
              'accessToken': 'tok_me',
              'refreshToken': 'ref_me',
              'userId': 'u_me',
              'email': 'ved@example.com',
              'expiresAtMs': 9999999999999,
            }),
          ),
        );
        final collabSvc = CollabBlendService(
          cloudSync: cloudSync,
          settingsDao: db.settingsDao,
          libraryDao: db.libraryDao,
        );

        final created = await tester.runAsync(
          () => collabSvc.createCollabPlaylist(
            name: 'Late Night Indie',
            playlistId: 'pl_local_1',
          ),
        );
        expect(created!.ok, isTrue);

        final localMeta = await db.libraryDao.getPlaylistCollabMeta('pl_local_1');
        expect(localMeta.collabId, 'pl_local_1');
        expect(localMeta.collabRole, 'owner');
        expect(localMeta.collabStatus, 'active');
        expect(localMeta.inviteCode, 'ABC123');
        expect(localMeta.hasActiveCollab, isTrue);
        final localMetaMap =
            await db.libraryDao.getAllPlaylistCollabMeta();

        final signedInController = CloudSyncController(
          service: cloudSync,
        )..state = const CloudSyncState(
            isSignedIn: true,
            email: 'ved@example.com',
          );

        final router = GoRouter(
          initialLocation: '/playlist/pl_local_1',
          routes: [
            GoRoute(
              path: '/playlist/:id',
              builder: (ctx, state) => const PlaylistScreen(
                playlistId: 'pl_local_1',
                titleHint: 'Late Night Indie',
              ),
            ),
            GoRoute(
              path: '/library',
              builder: (ctx, state) => const LibraryScreen(),
            ),
          ],
        );
        addTearDown(router.dispose);

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              appDatabaseProvider.overrideWithValue(db),
              libraryDaoProvider.overrideWithValue(_FakeLibraryDao()),
              cloudSyncServiceProvider.overrideWithValue(cloudSync),
              cloudSyncControllerProvider.overrideWith(
                (ref) => signedInController,
              ),
              collabBlendServiceProvider.overrideWithValue(collabSvc),
              cacheManagerProvider.overrideWithValue(_NoopCacheManager()),
              audioHandlerProvider.overrideWithValue(_NoopAudioHandler()),
              deviceOfflineProvider.overrideWith((_) => Stream.value(false)),
              downloadsListProvider.overrideWith(
                (ref) => Stream.value(const <DownloadItem>[]),
              ),
              playlistsStreamProvider.overrideWith(
                (ref) => Stream.value([
                  PlaylistRow(
                    id: 'pl_local_1',
                    name: 'Late Night Indie',
                    createdAt: DateTime.fromMillisecondsSinceEpoch(1000),
                    updatedAt: DateTime.fromMillisecondsSinceEpoch(1000),
                  ),
                ]),
              ),
              favoritesStreamProvider.overrideWith(
                (ref) => Stream.value(const <Track>[]),
              ),
              mostPlayedTracksProvider.overrideWith(
                (ref) => Stream.value(const <Track>[]),
              ),
              recentlyAddedTracksProvider.overrideWith(
                (ref) async => const <Track>[],
              ),
              localTracksStreamProvider.overrideWith(
                (ref) => Stream.value(const <Track>[]),
              ),
              favoriteArtistsStreamProvider.overrideWith(
                (ref) => Stream.value(const []),
              ),
              localCollabMetaProvider.overrideWith(
                (ref) => Stream.value(localMetaMap),
              ),
              collabPlaylistsProvider.overrideWith(
                (ref) async => collabSvc.optimisticActiveCollabs,
              ),
              friendBlendsProvider.overrideWith(
                (ref) async => const <FriendBlendModel>[],
              ),
              timeCapsulesProvider.overrideWith(
                (ref) async => const <TimeCapsuleModel>[],
              ),
              endedCollabNoticesProvider.overrideWith(
                (ref) => const Stream.empty(),
              ),
              currentTrackProvider.overrideWith((ref) => Stream.value(null)),
              playbackStateProvider.overrideWith((ref) => const Stream.empty()),
            ],
            child: MaterialApp.router(
              theme: OledTheme.darkTheme,
              routerConfig: router,
            ),
          ),
        );
        for (var i = 0; i < 4; i++) {
          await tester.pump();
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 60)),
          );
          await tester.pump(const Duration(milliseconds: 80));
        }

        expect(find.byKey(const Key('playlist_collab_pill')), findsOneWidget);
        expect(find.text('Collab · 1'), findsOneWidget);
        expect(find.text('Collaborative Playlist'), findsOneWidget);

        // Neutral monochrome Collab pill (no bright cyan fill/border).
        final collabPill = tester.widget<Container>(
          find.byKey(const Key('playlist_collab_pill')),
        );
        final collabDeco = collabPill.decoration! as BoxDecoration;
        expect(
          collabDeco.color,
          equals(Colors.white.withValues(alpha: 0.08)),
        );
        final collabBorder = collabDeco.border! as Border;
        expect(
          collabBorder.top.color,
          equals(Colors.white.withValues(alpha: 0.14)),
        );
        expect(
          find.descendant(
            of: find.byKey(const Key('playlist_collab_pill')),
            matching: find.byIcon(Icons.people_outline),
          ),
          findsOneWidget,
        );

        // Navigate to LibraryScreen -> pill still displays immediately at 1 member.
        router.go('/library');
        for (var i = 0; i < 4; i++) {
          await tester.pump();
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 60)),
          );
          await tester.pump(const Duration(milliseconds: 80));
        }
        await tester.pump(const Duration(milliseconds: 500));
        expect(find.text('Collab · 1'), findsOneWidget);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
        await tester.runAsync(() async {
          await Future<void>.delayed(const Duration(milliseconds: 100));
          await db.close();
        });
      },
    );
  });

  group('Section 2 — 4-Tier Indie Lyrics Waterfall & Attribution UI', () {
    test('normalizer strips bracket noise and validates strict match bounds', () {
      expect(
        LyricsNormalizer.normalizeLookupTitle(
          'Blinding Lights (Official Video) [Remastered]',
        ),
        'Blinding Lights',
      );
      expect(
        LyricsNormalizer.extractPrimaryArtist('Arijit Singh feat. Shilpa Rao'),
        'Arijit Singh',
      );
      expect(
        LyricsNormalizer.isStrictLyricsMatch(
          targetTitle: 'Blinding Lights (Official Audio)',
          targetArtist: 'The Weeknd',
          targetDurationMs: 200000,
          candidateTitle: 'Blinding Lights',
          candidateArtist: 'The Weeknd',
          candidateDurationSec: 202,
        ),
        isTrue,
      );
      // Duration > 4s delta rejected
      expect(
        LyricsNormalizer.isStrictLyricsMatch(
          targetTitle: 'Blinding Lights',
          targetArtist: 'The Weeknd',
          targetDurationMs: 200000,
          candidateTitle: 'Blinding Lights',
          candidateArtist: 'The Weeknd',
          candidateDurationSec: 208,
        ),
        isFalse,
      );
      // Low title overlap rejected
      expect(
        LyricsNormalizer.isStrictLyricsMatch(
          targetTitle: 'Starboy',
          targetArtist: 'The Weeknd',
          targetDurationMs: 200000,
          candidateTitle: 'Random Totally Unrelated Track',
          candidateArtist: 'The Weeknd',
          candidateDurationSec: 200,
        ),
        isFalse,
      );
    });

    test('pure-Dart TTML parser converts timed <p> lines into synced LRC', () {
      const ttml = '''
<tt><body><div>
  <p begin="00:12.500" end="00:16.000"><span>First</span> line</p>
  <p begin="01:02.25" end="01:05.00">Second   line &amp; more</p>
</div></body></tt>
''';
      final parsed = TtmlParser.parse(ttml);
      expect(parsed.syncedLrc, contains('[00:12.50]First line'));
      expect(parsed.syncedLrc, contains('[01:02.25]Second line & more'));
      expect(parsed.plainText, contains('First line'));
    });

    test('waterfall stops immediately on LRCLIB synced hit', () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(() async => db.close());

      final adapter = _LyricsHttpMockAdapter((options) async {
        if (options.uri.host == 'lrclib.net') {
          return ResponseBody.fromString(
            jsonEncode({
              'trackName': 'Midnight City',
              'artistName': 'M83',
              'duration': 243,
              'syncedLyrics': '[00:10.00]Waiting in a car',
              'plainLyrics': 'Waiting in a car',
            }),
            200,
            headers: {
              Headers.contentTypeHeader: [Headers.jsonContentType],
            },
          );
        }
        return ResponseBody.fromString('not found', 404);
      });

      final service = LrclibService(
        dio: Dio()..httpClientAdapter = adapter,
        lyricsDao: db.lyricsDao,
      );
      final doc = await service.getLyrics(
        const Track(
          id: 'yt:m83midcity1',
          title: 'Midnight City (Official Audio)',
          artist: 'M83',
          durationMs: 243000,
          source: 'youtube',
          sourceId: 'm83midcity1',
        ),
      );
      expect(doc, isNotNull);
      expect(doc!.hasSyncedLyrics, isTrue);
      expect(doc.source, 'lrclib');
      expect(
        adapter.requestedUrls.any(
          (u) =>
              u.contains('kugou') ||
              u.contains('simpmusic') ||
              u.contains('genius'),
        ),
        isFalse,
      );
    });

    test('upgrades LRCLIB plain-only to Tier 2 Unison synced TTML with attribution', () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(() async => db.close());

      final adapter = _LyricsHttpMockAdapter((options) async {
        if (options.uri.host == 'lrclib.net') {
          return ResponseBody.fromString(
            jsonEncode({
              'trackName': 'Nights',
              'artistName': 'Frank Ocean',
              'duration': 307,
              'syncedLyrics': null,
              'plainLyrics': 'Round your city round the clock',
            }),
            200,
            headers: {
              Headers.contentTypeHeader: [Headers.jsonContentType],
            },
          );
        }
        if (options.uri.host == 'unison.mrbot.uk') {
          return ResponseBody.fromString(
            jsonEncode({
              'song': 'Nights',
              'artist': 'Frank Ocean',
              'duration': 307,
              'format': 'ttml',
              'ttml': '<tt><body><div><p begin="00:08.000" end="00:12.000">Round your city</p></div></body></tt>',
              'submitterName': 'IndieFan',
              'sourceUrl': 'https://unison.mrbot.uk/l/123',
            }),
            200,
            headers: {
              Headers.contentTypeHeader: [Headers.jsonContentType],
              'etag': ['"unison-v1"'],
            },
          );
        }
        return ResponseBody.fromString('[]', 404);
      });

      const track = Track(
        id: 'yt:franknight1',
        title: 'Nights',
        artist: 'Frank Ocean',
        durationMs: 307000,
        source: 'youtube',
        sourceId: 'franknight1',
      );
      await db.tracksDao.upsertTrack(track);

      final service = LrclibService(
        dio: Dio()..httpClientAdapter = adapter,
        lyricsDao: db.lyricsDao,
      );
      final doc = await service.getLyrics(track);
      expect(doc, isNotNull);
      expect(doc!.hasSyncedLyrics, isTrue);
      expect(doc.source, 'unison');
      expect(doc.submitterName, 'IndieFan');
      expect(doc.sourceUrl, 'https://unison.mrbot.uk/l/123');
      expect(doc.etag, '"unison-v1"');

      // Re-reading from SQLite preserves extended metadata & offset
      await db.lyricsDao.updateLyricsOffsetMs('yt:franknight1', -500);
      final cachedDoc = await service.getLyrics(track);
      expect(cachedDoc?.source, 'unison');
      expect(cachedDoc?.submitterName, 'IndieFan');
      expect(cachedDoc?.offsetMs, -500);
    });

    test('falls through to SimpMusic (rate-limited) -> YTM Native, and negative cache avoids SQLite', () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(() async => db.close());

      final limiter = SlidingWindowRateLimiter(maxRequests: 1, window: const Duration(minutes: 1));
      var tier3Hit = 0;
      final adapter = _LyricsHttpMockAdapter((options) async {
        if (options.uri.host == 'api-lyrics.simpmusic.org') {
          tier3Hit++;
          return ResponseBody.fromString(
            jsonEncode({
              'data': [
                {
                  'songTitle': 'Skyline',
                  'artistName': 'FKJ',
                  'duration': 210,
                  'syncedLyrics': '[00:05.00]Underneath the skyline',
                },
              ],
            }),
            200,
            headers: {
              Headers.contentTypeHeader: [Headers.jsonContentType],
            },
          );
        }
        return ResponseBody.fromString('{}', 404);
      });

      final spyInnerTube = _SpyRegionalInnerTube(
        nativeLyricsResult: (
          syncedLrc: '[00:03.00]Native YTM line',
          plainLyrics: 'Native YTM line',
          submitterName: 'Musixmatch',
        ),
      );

      final service = LrclibService(
        dio: Dio()..httpClientAdapter = adapter,
        lyricsDao: db.lyricsDao,
        innerTubeProvider: spyInnerTube,
        simpMusicLimiter: limiter,
      );

      // 1st track hits Tier 3 SimpMusic (uses the 1 token in limiter)
      final doc1 = await service.getLyrics(
        const Track(
          id: 'sc:fkj1',
          title: 'Skyline',
          artist: 'FKJ',
          durationMs: 210000,
          source: 'soundcloud',
          sourceId: 'fkj1',
        ),
      );
      expect(doc1?.source, 'simpmusic');
      expect(tier3Hit, 1);

      // 2nd track hits rate limit on SimpMusic and cleanly falls through to Tier 4 YTM Native!
      final doc2 = await service.getLyrics(
        const Track(
          id: 'yt:abcdefghijk',
          title: 'Skyline Two',
          artist: 'FKJ',
          durationMs: 210000,
          source: 'youtube',
          sourceId: 'abcdefghijk',
        ),
      );
      expect(doc2?.source, 'youtube_music');
      expect(doc2?.hasSyncedLyrics, isTrue);
      expect(doc2?.submitterName, 'Musixmatch');

      // Track with 0 hits everywhere returns null, uses 10m RAM negative cache, does NOT persist miss in SQLite.
      final serviceNoYtm = LrclibService(
        dio: Dio()..httpClientAdapter = _LyricsHttpMockAdapter(
          (_) async => ResponseBody.fromString('null', 404),
        ),
        lyricsDao: db.lyricsDao,
      );
      final miss = await serviceNoYtm.getLyrics(
        const Track(
          id: 'yt:missing0001',
          title: 'Nonexistent Song',
          artist: 'Nobody',
          durationMs: 180000,
          source: 'youtube',
          sourceId: 'missing0001',
        ),
      );
      expect(miss, isNull);
      expect(await db.lyricsDao.getCachedLyrics('yt:missing0001'), isNull);
    });

    testWidgets('DepthLyricsView displays attribution footer and sync offset nudge', (tester) async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(() async {
        await tester.runAsync(() => db.close());
      });

      const track = Track(
        id: 'yt:offset_test_1',
        title: 'Drift Song',
        artist: 'Indie Test',
        durationMs: 210000,
        source: 'youtube',
        sourceId: 'offset_test_1',
      );
      await db.tracksDao.upsertTrack(track);
      const doc = LyricsDocument(
        trackId: 'yt:offset_test_1',
        hasSyncedLyrics: true,
        source: 'unison',
        submitterName: 'Ved',
        sourceUrl: 'https://unison.mrbot.uk',
        lines: [
          LyricLine(startMs: 5000, endMs: 10000, text: 'Line one'),
          LyricLine(startMs: 10500, endMs: 15000, text: 'Line two'),
        ],
      );
      await db.lyricsDao.saveLyricsCacheExtended(
        trackId: 'yt:offset_test_1',
        syncedLrc: '[00:05.00]Line one\n[00:10.50]Line two',
        source: 'unison',
        submitterName: 'Ved',
        sourceUrl: 'https://unison.mrbot.uk',
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            currentLyricsProvider.overrideWith((ref) async => doc),
            positionStreamProvider.overrideWith(
              (ref) => Stream.value(const Duration(seconds: 6)),
            ),
          ],
          child: MaterialApp(
            theme: OledTheme.darkTheme,
            home: DepthLyricsView(onSeek: (_) {}),
          ),
        ),
      );
      for (var i = 0; i < 4; i++) {
        await tester.pump();
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
        await tester.pump(const Duration(milliseconds: 60));
      }

      expect(find.text('Source: Unison Community · submitted by Ved'), findsOneWidget);
      expect(find.text('-0.5s'), findsOneWidget);
      expect(find.text('0.0s'), findsOneWidget);
      expect(find.text('+0.5s'), findsOneWidget);

      await tester.tap(find.byKey(const Key('lyrics_offset_plus_button')));
      await tester.pump();
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump(const Duration(milliseconds: 60));
      expect(find.text('+0.5s'), findsNWidgets(2));
      final persisted = await tester.runAsync(
        () => db.lyricsDao.getCachedLyricsExtended('yt:offset_test_1'),
      );
      expect(persisted?.offsetMs, 500);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 100)),
      );
    });
  });

  group('Section 3 — Fresh Finds Overhaul', () {
    test('language pills & context-aware genre visibility rules', () {
      expect(
        FreshFindsService.buildLanguagePills(['English', 'Hindi']),
        ['All', 'English', 'Hindi'],
      );
      expect(
        FreshFindsService.buildLanguagePills(['English']),
        ['English'],
      );

      final englishGenres = FreshFindsService.genresForSelection(
        activeLanguage: 'English',
        onboardingLanguages: const ['English', 'Hindi'],
      );
      expect(englishGenres.contains(FreshFindsGenre.dhh), isFalse);

      final hindiGenres = FreshFindsService.genresForSelection(
        activeLanguage: 'Hindi',
        onboardingLanguages: const ['English', 'Hindi'],
      );
      expect(hindiGenres.contains(FreshFindsGenre.dhh), isTrue);

      final allWithHindiGenres = FreshFindsService.genresForSelection(
        activeLanguage: 'All',
        onboardingLanguages: const ['English', 'Hindi'],
      );
      expect(allWithHindiGenres.contains(FreshFindsGenre.dhh), isTrue);
    });

    test('English mode uses gl=US ONLY, skips JioSaavn, blocks Indian leaks & hard-excludes favorites/playlists/downloads by fingerprint', () async {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(() async => db.close());

      final engine = RecommendationEngine(
        db: db,
        libraryDao: db.libraryDao,
      );
      await engine.saveTasteProfile(
        languages: const ['English'],
        seedArtists: const ['The Weeknd'],
      );

      // Favorite with JioSaavn ID — must exclude matching YouTube track via normalized fingerprint!
      const favTrack = Track(
        id: 'js:fav_1',
        title: 'Midnight Mirage (Official Video)',
        artist: 'Luna Ray feat. Guest',
        durationMs: 210000,
        source: 'jiosaavn',
        sourceId: 'fav_1',
      );
      await db.libraryDao.ensureTrackAndToggleFavorite(favTrack);

      // Playlist track
      await db.libraryDao.upsertPlaylist(id: 'pl_1', name: 'Gym');
      await db.libraryDao.ensureTrackAndAddToPlaylist(
        playlistId: 'pl_1',
        track: const Track(
          id: 'yt:pl_song',
          title: 'Neon Highway',
          artist: 'Dusk Runners',
          durationMs: 205000,
          source: 'youtube',
          sourceId: 'pl_song',
        ),
      );

      // Downloaded track
      await db.tracksDao.upsertTrack(
        const Track(
          id: 'yt:dl_song',
          title: 'Velvet Pulse',
          artist: 'Echo Harbor',
          durationMs: 195000,
          source: 'youtube',
          sourceId: 'dl_song',
        ),
      );
      await db.downloadsDao.upsertDownload(
        DownloadItem(
          trackId: 'yt:dl_song',
          filePath: '/tmp/velvet.m4a',
          format: 'm4a',
          sizeBytes: 1024,
          status: DownloadStatus.completed,
          progress: 1.0,
          downloadedAt: DateTime.now(),
        ),
      );

      final spyYt = _SpyRegionalInnerTube(
        onSearch: (query, gl, hl) async => const [
          // Duplicate of favTrack under different ID/title noise -> MUST BE EXCLUDED
          Track(
            id: 'yt:dup_fav',
            title: 'Midnight Mirage',
            artist: 'Luna Ray',
            durationMs: 210000,
            source: 'youtube',
            sourceId: 'dup_fav',
          ),
          // Playlist song -> MUST BE EXCLUDED
          Track(
            id: 'yt:pl_song',
            title: 'Neon Highway',
            artist: 'Dusk Runners',
            durationMs: 205000,
            source: 'youtube',
            sourceId: 'pl_song',
          ),
          // Downloaded song -> MUST BE EXCLUDED
          Track(
            id: 'yt:dl_song',
            title: 'Velvet Pulse',
            artist: 'Echo Harbor',
            durationMs: 195000,
            source: 'youtube',
            sourceId: 'dl_song',
          ),
          // Hindi Devanagari script leak under English mode -> MUST BE REJECTED
          Track(
            id: 'yt:hindi_leak',
            title: 'तेरा प्यार',
            artist: 'Unknown Indie',
            durationMs: 200000,
            source: 'youtube',
            sourceId: 'hindi_leak',
          ),
          // Short < 105s clip -> MUST BE REJECTED
          Track(
            id: 'yt:short_intro',
            title: 'Short Interlude',
            artist: 'Glasswaves',
            durationMs: 80000,
            source: 'youtube',
            sourceId: 'short_intro',
          ),
          // Artist cap > 1 check (2 songs by same artist -> max 1 kept)
          Track(
            id: 'yt:good_1',
            title: 'Glass Skyline',
            artist: 'Chrome Youth',
            durationMs: 210000,
            source: 'youtube',
            sourceId: 'good_1',
          ),
          Track(
            id: 'yt:good_1b',
            title: 'Silver Harbor',
            artist: 'Chrome Youth',
            durationMs: 220000,
            source: 'youtube',
            sourceId: 'good_1b',
          ),
          Track(
            id: 'yt:good_2',
            title: 'Paper Lanterns',
            artist: 'Nordic Fox',
            durationMs: 230000,
            source: 'youtube',
            sourceId: 'good_2',
          ),
        ],
      );
      final spyJio = _SpyJioSaavn();

      final service = FreshFindsService(
        libraryDao: db.libraryDao,
        downloadsDao: db.downloadsDao,
        engine: engine,
        innerTube: spyYt,
        jioSaavn: spyJio,
      );

      final result = await service.loadFreshFinds();
      expect(result.languagePills, ['English']);
      expect(spyYt.searchCalls, isNotEmpty);
      expect(spyYt.searchCalls.every((c) => c.gl == 'US' && c.hl == 'en'), isTrue);
      expect(spyJio.wasCalled, isFalse);

      final returnedIds = result.tracks.map((t) => t.id).toSet();
      expect(returnedIds.contains('yt:dup_fav'), isFalse);
      expect(returnedIds.contains('yt:pl_song'), isFalse);
      expect(returnedIds.contains('yt:dl_song'), isFalse);
      expect(returnedIds.contains('yt:hindi_leak'), isFalse);
      expect(returnedIds.contains('yt:short_intro'), isFalse);
      expect(returnedIds.containsAll(['yt:good_1', 'yt:good_2']), isTrue);
      expect(returnedIds.contains('yt:good_1b'), isFalse);
    });

    test('refresh rotates past 60-track shown ring buffer when new candidates exist', () async {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(() async => db.close());

      final engine = RecommendationEngine(
        db: db,
        libraryDao: db.libraryDao,
      );
      await engine.saveTasteProfile(
        languages: const ['English'],
        seedArtists: const ['Daft Punk'],
      );

      var round = 0;
      const artistsRound0 = [
        'Nova Harbor',
        'Solar Drift',
        'Paper Waves',
        'Indigo Coast',
        'Silver Pine',
        'Glass Fox',
        'Echo Meadow',
        'Amber Skies',
      ];
      const artistsRound1 = [
        'Velvet Storm',
        'Cedar Moon',
        'Lunar Crest',
        'Cobalt Tide',
        'Bright Hollow',
        'Faint Horizon',
        'Crimson Vale',
        'Arctic Bloom',
      ];
      final spyYt = _SpyRegionalInnerTube(
        onSearch: (query, gl, hl) async {
          final start = round * 10;
          final artists = round == 0 ? artistsRound0 : artistsRound1;
          return [
            for (var i = 0; i < 8; i++)
              Track(
                id: 'yt:batch_${start + i}',
                title: 'Discovery Song ${artists[i]}',
                artist: artists[i],
                durationMs: 210000,
                source: 'youtube',
                sourceId: 'batch_${start + i}',
              ),
          ];
        },
      );

      final service = FreshFindsService(
        libraryDao: db.libraryDao,
        downloadsDao: db.downloadsDao,
        engine: engine,
        innerTube: spyYt,
      );

      final first = await service.loadFreshFinds();
      final firstIds = first.tracks.map((t) => t.id).toSet();
      expect(firstIds, isNotEmpty);

      round = 1;
      final second = await service.loadFreshFinds(forceRefresh: true);
      final secondIds = second.tracks.map((t) => t.id).toSet();
      expect(secondIds, isNotEmpty);
      expect(secondIds.intersection(firstIds), isEmpty);
    });

    testWidgets('HomeScreen Fresh Finds renders onboarding language/genre pills & auto-resets DHH on English switch', (tester) async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(() async {
        await tester.runAsync(() => db.close());
      });

      final spyYt = _SpyRegionalInnerTube();
      final rec = RecommendationService(
        libraryDao: db.libraryDao,
        streamResolver: StreamResolver(
          downloadsDao: db.downloadsDao,
          tracksDao: db.tracksDao,
          settingsDao: db.settingsDao,
          providers: const [],
        ),
        discoveryFetcher: (_, _) async => const <Track>[
          Track(
            id: 'yt:h1',
            title: 'Fallback Pick',
            artist: 'Sample Artist',
            durationMs: 200000,
            source: 'youtube',
            sourceId: 'h1',
          ),
        ],
      );

      const sampleFresh = FreshFindsStateResult(
        onboardingLanguages: ['English', 'Hindi'],
        languagePills: ['All', 'English', 'Hindi'],
        activeLanguage: 'Hindi',
        availableGenres: [
          FreshFindsGenre.mix,
          FreshFindsGenre.indie,
          FreshFindsGenre.dhh,
        ],
        activeGenre: FreshFindsGenre.dhh,
        tracks: [
          Track(
            id: 'yt:ff_1',
            title: 'Indie Gold',
            artist: 'Aarav',
            durationMs: 200000,
            source: 'youtube',
            sourceId: 'ff_1',
          ),
        ],
      );

      late WidgetRef capturedRef;
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            audioHandlerProvider.overrideWithValue(_NoopAudioHandler()),
            recommendationServiceProvider.overrideWithValue(rec),
            innerTubeProvider.overrideWithValue(spyYt),
            freshFindsProvider.overrideWith((ref) async {
              final lang =
                  ref.watch(freshFindsSelectedLanguageProvider) ?? 'Hindi';
              final genre = ref.watch(freshFindsSelectedGenreProvider);
              final avail = FreshFindsService.genresForSelection(
                activeLanguage: lang,
                onboardingLanguages: const ['English', 'Hindi'],
              );
              return FreshFindsStateResult(
                onboardingLanguages: sampleFresh.onboardingLanguages,
                languagePills: sampleFresh.languagePills,
                activeLanguage: lang,
                availableGenres: avail,
                activeGenre: avail.contains(genre) ? genre : FreshFindsGenre.mix,
                tracks: sampleFresh.tracks,
              );
            }),
            downloadsListProvider.overrideWith(
              (ref) => Stream.value(const <DownloadItem>[]),
            ),
            favoritesStreamProvider.overrideWith((ref) => Stream.value(const <Track>[])),
            usernameProvider.overrideWith((ref) async => ''),
            newReleaseRadarProvider.overrideWith(
              (ref) async => const <NewReleaseEntry>[],
            ),
            currentTrackProvider.overrideWith((ref) => Stream.value(null)),
            playbackStateProvider.overrideWith((ref) => const Stream.empty()),
          ],
          child: MaterialApp(
            theme: OledTheme.darkTheme,
            home: Consumer(
              builder: (context, ref, _) {
                capturedRef = ref;
                return const HomeScreen();
              },
            ),
          ),
        ),
      );
      for (var i = 0; i < 5; i++) {
        await tester.pump();
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 60)),
        );
        await tester.pump(const Duration(milliseconds: 80));
      }

      expect(find.byKey(const Key('fresh_finds_refresh_button')), findsOneWidget);
      expect(find.byKey(const Key('fresh_finds_lang_All')), findsOneWidget);
      expect(find.byKey(const Key('fresh_finds_lang_English')), findsOneWidget);
      expect(find.byKey(const Key('fresh_finds_lang_Hindi')), findsOneWidget);
      expect(find.byKey(const Key('fresh_finds_edit_languages_button')), findsOneWidget);
      expect(find.byKey(const Key('fresh_finds_genre_dhh')), findsOneWidget);

      // Neutral monochrome pills: active = crisp light inversion, inactive =
      // subtle translucent neutral surface with hairline border.
      Color pillFill(String key) {
        final container = tester.widget<Container>(
          find
              .descendant(
                of: find.byKey(Key(key)),
                matching: find.byType(Container),
              )
              .first,
        );
        return (container.decoration! as BoxDecoration).color!;
      }

      Border pillBorder(String key) {
        final container = tester.widget<Container>(
          find
              .descendant(
                of: find.byKey(Key(key)),
                matching: find.byType(Container),
              )
              .first,
        );
        return (container.decoration! as BoxDecoration).border! as Border;
      }

      expect(
        pillFill('fresh_finds_lang_Hindi'),
        equals(const Color(0xFFF2F2F2)),
      );
      expect(
        pillFill('fresh_finds_lang_English'),
        equals(Colors.white.withValues(alpha: 0.06)),
      );
      expect(
        pillBorder('fresh_finds_lang_English').top.color,
        equals(Colors.white.withValues(alpha: 0.11)),
      );
      expect(
        pillFill('fresh_finds_genre_mix'),
        equals(const Color(0xFFF2F2F2)),
      );
      expect(
        pillFill('fresh_finds_genre_indie'),
        equals(Colors.white.withValues(alpha: 0.06)),
      );
      expect(pillFill('fresh_finds_lang_Hindi'), isNot(const Color(0xFFFBBF24)));
      expect(pillFill('fresh_finds_genre_indie'), isNot(const Color(0xFF34D399)));

      // Select DHH then switch to English -> DHH pill hides and resets to Mix
      await tester.tap(find.byKey(const Key('fresh_finds_genre_dhh')));
      await tester.pump();
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 40)),
      );
      await tester.pump(const Duration(milliseconds: 60));
      expect(
        capturedRef.read(freshFindsSelectedGenreProvider),
        FreshFindsGenre.dhh,
      );

      await tester.tap(find.byKey(const Key('fresh_finds_lang_English')));
      await tester.pump();
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 40)),
      );
      await tester.pump(const Duration(milliseconds: 60));
      expect(find.byKey(const Key('fresh_finds_genre_dhh')), findsNothing);
      expect(
        capturedRef.read(freshFindsSelectedGenreProvider),
        FreshFindsGenre.mix,
      );
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    });
  });
}
