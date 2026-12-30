import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../audio/audio_providers.dart';
import '../features/discovery/dig_reels_screen.dart';
import '../features/insights/listening_insights_screen.dart';
import '../features/legal/privacy_policy_screen.dart';
import '../features/onboarding/onboarding_screen.dart';
import '../features/settings/settings_screen.dart';
import '../features/stats/stats_and_wrapped_screen.dart';
import '../screens/album_screen.dart';
import '../screens/artist_screen.dart';
import '../screens/home_screen.dart';
import '../screens/library_screen.dart';
import '../screens/playlist_screen.dart';
import '../screens/search_screen.dart';
import '../widgets/melo_shell.dart';

/// Global 4-tab indexed shell router preserving scroll and search state across
/// Home (`/home`), Dig (`/dig`), Search (`/search`), Library (`/library`), and
/// nested Artist (`/artist/:id`) + Album (`/album/:id`) views inside the shell.
final appRouterProvider = Provider<GoRouter>((ref) {
  final rootKey = GlobalKey<NavigatorState>(debugLabel: 'melo_root');
  final homeKey = GlobalKey<NavigatorState>(debugLabel: 'melo_home');
  final digKey = GlobalKey<NavigatorState>(debugLabel: 'melo_dig');
  final searchKey = GlobalKey<NavigatorState>(debugLabel: 'melo_search');
  final libraryKey = GlobalKey<NavigatorState>(debugLabel: 'melo_library');

  GoRoute buildArtistRoute() => GoRoute(
    path: '/artist/:id',
    builder: (context, state) {
      final id = state.pathParameters['id'] ?? '';
      final extra = state.extra is Map ? state.extra as Map : null;
      final extraName = extra?['name'] as String?;
      final extraArt = extra?['artworkUrl'] as String?;
      return ArtistScreen(
        artistId: id,
        artistName: extraName ?? state.uri.queryParameters['name'],
        artworkUrl: extraArt ?? state.uri.queryParameters['art'],
      );
    },
  );

  GoRoute buildAlbumRoute() => GoRoute(
    path: '/album/:id',
    builder: (context, state) {
      final id = state.pathParameters['id'] ?? '';
      final extra = state.extra is Map ? state.extra as Map : null;
      final extraTitle = extra?['title'] as String?;
      final extraArtist = extra?['artist'] as String?;
      final extraArt = extra?['artworkUrl'] as String?;
      return AlbumScreen(
        albumId: id,
        albumTitle: extraTitle ?? state.uri.queryParameters['title'],
        artistName: extraArtist ?? state.uri.queryParameters['artist'],
        artworkUrl: extraArt ?? state.uri.queryParameters['art'],
      );
    },
  );

  GoRoute buildPlaylistRoute() => GoRoute(
    path: '/playlist/:id',
    builder: (context, state) {
      final id = state.pathParameters['id'] ?? '';
      final extra = state.extra is Map ? state.extra as Map : null;
      final extraTitle = extra?['title'] as String?;
      return PlaylistScreen(
        playlistId: id,
        titleHint: extraTitle ?? state.uri.queryParameters['title'],
      );
    },
  );

  final onboardingDone = ref.read(onboardingCompletedProvider);
  final policyAccepted = ref.read(policyAcceptedProvider);

  final router = GoRouter(
    navigatorKey: rootKey,
    initialLocation: !policyAccepted
        ? '/policy'
        : (onboardingDone ? '/home' : '/onboarding'),
    routes: [
      GoRoute(
        path: '/policy',
        parentNavigatorKey: rootKey,
        builder: (context, state) => const PrivacyPolicyScreen(isGate: true),
      ),
      GoRoute(
        path: '/privacy-policy',
        parentNavigatorKey: rootKey,
        builder: (context, state) => const PrivacyPolicyScreen(isGate: false),
      ),
      GoRoute(
        path: '/onboarding',
        parentNavigatorKey: rootKey,
        builder: (context, state) => const OnboardingScreen(),
      ),
      GoRoute(
        path: '/settings',
        parentNavigatorKey: rootKey,
        builder: (context, state) => const SettingsScreen(),
      ),
      GoRoute(
        path: '/stats',
        parentNavigatorKey: rootKey,
        builder: (context, state) => const StatsAndWrappedScreen(),
      ),
      GoRoute(
        path: '/insights',
        parentNavigatorKey: rootKey,
        builder: (context, state) => const ListeningInsightsScreen(),
      ),
      StatefulShellRoute.indexedStack(
        builder: (context, state, navigationShell) {
          return MeloShell(navigationShell: navigationShell);
        },
        branches: [
          StatefulShellBranch(
            navigatorKey: homeKey,
            routes: [
              GoRoute(
                path: '/home',
                builder: (context, state) => const HomeScreen(),
              ),
              buildArtistRoute(),
              buildAlbumRoute(),
              buildPlaylistRoute(),
            ],
          ),
          StatefulShellBranch(
            navigatorKey: digKey,
            routes: [
              GoRoute(
                path: '/dig',
                builder: (context, state) => const DigReelsScreen(),
              ),
            ],
          ),
          StatefulShellBranch(
            navigatorKey: searchKey,
            routes: [
              GoRoute(
                path: '/search',
                builder: (context, state) => const SearchScreen(),
              ),
            ],
          ),
          StatefulShellBranch(
            navigatorKey: libraryKey,
            routes: [
              GoRoute(
                path: '/library',
                builder: (context, state) => const LibraryScreen(),
              ),
              buildPlaylistRoute(),
            ],
          ),
        ],
      ),
    ],
  );
  ref.onDispose(router.dispose);
  return router;
});
