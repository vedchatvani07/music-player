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
import 'package:mobile/core/social/collab_blend_service.dart';
import 'package:mobile/core/sync/cloud_sync_controller.dart';
import 'package:mobile/core/sync/cloud_sync_models.dart';
import 'package:mobile/core/sync/cloud_sync_service.dart';
import 'package:mobile/data/db/app_database.dart';
import 'package:mobile/data/models/download_item.dart';
import 'package:mobile/data/models/track.dart';
import 'package:mobile/screens/library_screen.dart';
import 'package:mobile/screens/playlist_screen.dart';
import 'package:mobile/theme/oled_theme.dart';
import 'package:mobile/widgets/melo_shell.dart';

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

class _CollabFakeAdapter implements HttpClientAdapter {
  _CollabFakeAdapter({this.endStatusCode = 200});
  final int endStatusCode;

  @override
  void close({bool force = false}) {}

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<List<int>>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    if (options.path.endsWith('/end')) {
      if (endStatusCode != 200) {
        return ResponseBody.fromString(
          jsonEncode({'error': 'not_found'}),
          endStatusCode,
          headers: {
            Headers.contentTypeHeader: [Headers.jsonContentType],
          },
        );
      }
      return ResponseBody.fromString(
        jsonEncode({
          'playlist': {
            'id': 'pl_collab_1',
            'inviteCode': '',
            'ownerId': 'u_owner',
            'name': 'Late Night Collab',
            'isLocked': false,
            'version': 2,
            'status': 'ended',
            'updatedAt': 2000,
          },
          'members': const [],
          'tracks': const [],
        }),
        200,
        headers: {
          Headers.contentTypeHeader: [Headers.jsonContentType],
        },
      );
    }
    return ResponseBody.fromString(
      jsonEncode({
        'playlist': {
          'id': 'pl_collab_1',
          'inviteCode': 'ABC123',
          'ownerId': 'u_owner',
          'name': 'Late Night Collab',
          'isLocked': false,
          'version': 1,
          'status': 'active',
          'updatedAt': 1000,
        },
        'members': [
          {'userId': 'u_owner', 'username': 'Ved', 'role': 'owner'},
        ],
        'tracks': const [],
      }),
      200,
      headers: {
        Headers.contentTypeHeader: [Headers.jsonContentType],
      },
    );
  }
}

void main() {
  testWidgets(
    'Remove Collaboration from Manage Collab sheet keeps PlaylistScreen and MeloShell alive (no black screen)',
    (tester) async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);

      const t = Track(
        id: 'yt:c1',
        title: 'Starboy',
        artist: 'The Weeknd',
        durationMs: 220000,
        source: 'youtube',
        sourceId: 'c1',
      );
      await tester.runAsync(() async {
        await db.tracksDao.upsertTrack(t);
        await db.libraryDao.upsertPlaylist(
          id: 'pl_collab_1',
          name: 'Late Night Collab',
        );
        await db.libraryDao.replacePlaylistTracks(
          playlistId: 'pl_collab_1',
          trackIds: const ['yt:c1'],
        );
        await db.libraryDao.setPlaylistCollabMeta(
          'pl_collab_1',
          collabId: 'pl_collab_1',
          collabRole: 'owner',
          markPersonalSyncDirty: false,
        );
      });

      final sessionJson = jsonEncode({
        'accessToken': 'tok_1',
        'refreshToken': 'ref_1',
        'userId': 'u_owner',
        'email': 'ved@example.com',
        'expiresAtMs': DateTime.now()
            .add(const Duration(days: 7))
            .millisecondsSinceEpoch,
      });
      final dio = Dio()..httpClientAdapter = _CollabFakeAdapter(endStatusCode: 404);
      final syncService = CloudSyncService(
        database: db,
        dio: dio,
        tokenStore: _MemTokenStore(sessionJson),
      );
      final collabService = CollabBlendService(
        cloudSync: syncService,
        settingsDao: db.settingsDao,
      );

      final rootKey = GlobalKey<NavigatorState>();
      final libKey = GlobalKey<NavigatorState>();
      final router = GoRouter(
        navigatorKey: rootKey,
        initialLocation: '/library',
        routes: [
          StatefulShellRoute.indexedStack(
            builder: (_, _, shell) => MeloShell(navigationShell: shell),
            branches: [
              StatefulShellBranch(
                navigatorKey: libKey,
                routes: [
                  GoRoute(
                    path: '/library',
                    builder: (_, _) => const LibraryScreen(),
                  ),
                  GoRoute(
                    path: '/playlist/:id',
                    builder: (_, st) => PlaylistScreen(
                      playlistId: st.pathParameters['id']!,
                      titleHint: 'Late Night Collab',
                    ),
                  ),
                ],
              ),
            ],
          ),
        ],
      );
      addTearDown(router.dispose);

      var collabActive = true;
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            audioHandlerProvider.overrideWithValue(_NoopAudioHandler()),
            cacheManagerProvider.overrideWithValue(_NoopCacheManager()),
            cloudSyncServiceProvider.overrideWithValue(syncService),
            collabBlendServiceProvider.overrideWithValue(collabService),
            deviceOfflineProvider.overrideWith((_) => Stream.value(false)),
            downloadsListProvider.overrideWith(
              (_) => Stream.value(const <DownloadItem>[]),
            ),
            currentTrackProvider.overrideWith((_) => Stream.value(null)),
            playbackStateProvider.overrideWith((_) => const Stream.empty()),
            positionStreamProvider.overrideWith((_) => Stream.value(Duration.zero)),
            durationStreamProvider.overrideWith((_) => Stream.value(null)),
            sponsorSkipStreamProvider.overrideWith((_) => const Stream.empty()),
            playerNoticeStreamProvider.overrideWith((_) => const Stream.empty()),
            downloadNoticeStreamProvider.overrideWith((_) => const Stream.empty()),
            cloudSyncControllerProvider.overrideWith(
              (ref) => CloudSyncController(service: syncService)
                ..state = const CloudSyncState(),
            ),
            collabPlaylistsProvider.overrideWith((ref) async {
              ref.watch(collabSyncRevisionProvider);
              if (!collabActive) return const <CollabPlaylistDetails>[];
              return const [
                CollabPlaylistDetails(
                  id: 'pl_collab_1',
                  inviteCode: 'ABC123',
                  ownerId: 'u_owner',
                  name: 'Late Night Collab',
                  isLocked: false,
                  version: 1,
                  updatedAtMs: 1000,
                  members: [
                    CollabMember(
                      userId: 'u_owner',
                      username: 'Ved',
                      role: 'owner',
                      joinedAtMs: 1000,
                    ),
                  ],
                  tracks: [
                    CollabTrackItem(
                      trackKey: 'yt:c1',
                      track: t,
                      addedByUserId: 'u_owner',
                      addedByName: 'Ved',
                      addedAtMs: 1000,
                    ),
                  ],
                ),
              ];
            }),
          ],
          child: MaterialApp.router(
            theme: OledTheme.darkTheme,
            routerConfig: router,
          ),
        ),
      );
      await tester.pump();
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 80)));
      await tester.pump();

      router.push('/playlist/pl_collab_1');
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 80)));
      await tester.pump();

      expect(find.byType(PlaylistScreen), findsOneWidget);
      expect(
        find.descendant(
          of: find.byType(PlaylistScreen),
          matching: find.textContaining('Collab · 1'),
        ),
        findsOneWidget,
      );

      // Open Manage Collaborators sheet -> tap Remove Collaboration -> confirm
      await tester.tap(find.byTooltip('Manage Collaborators'));
      await tester.pump();
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 80)));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      expect(find.text('Remove Collaboration'), findsOneWidget);

      collabActive = false;
      await tester.tap(find.text('Remove Collaboration'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      expect(find.text('Remove Collaboration?'), findsOneWidget);

      // Confirm inside AlertDialog
      await tester.runAsync(() async {});
      await tester.tap(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.text('Remove Collaboration'),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.byType(AlertDialog), findsNothing);
      for (var i = 0; i < 6; i++) {
        await tester.runAsync(() async {
          await Future<void>.delayed(const Duration(milliseconds: 40));
        });
        await tester.pump();
      }
      await tester.pump(const Duration(milliseconds: 350));

      // Shell & PlaylistScreen stay mounted (never black screen / empty root Navigator)
      expect(find.byType(MeloShell), findsOneWidget);
      expect(find.byType(PlaylistScreen), findsOneWidget);
      expect(
        find.descendant(
          of: find.byType(PlaylistScreen),
          matching: find.textContaining('Collab ·'),
        ),
        findsNothing,
      );
      expect(
        find.text('Collaboration removed — playlist is private again'),
        findsOneWidget,
      );

      final meta = await tester.runAsync(
        () => db.libraryDao.getPlaylistCollabMeta('pl_collab_1'),
      );
      expect(meta?.collabId, isNull);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 500));
    },
  );
}
