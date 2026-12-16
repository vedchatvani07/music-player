import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../audio/audio_providers.dart';
import '../core/constants/app_constants.dart';
import '../core/theme/oled_tokens.dart';
import 'glass_nav_bar.dart';
import 'mini_player.dart';

/// Root indexed shell rendering the active tab, a zero-blur smoked-obsidian
/// dock ([MiniPlayer] + [GlassNavBar]), and global snackbar notices.
class MeloShell extends ConsumerWidget {
  const MeloShell({
    super.key,
    required this.navigationShell,
  });

  final StatefulNavigationShell navigationShell;

  void _showGlobalNotice(
    BuildContext context,
    String message, {
    SnackBarAction? action,
  }) {
    final messenger = ScaffoldMessenger.maybeOf(context);
    if (messenger == null) return;
    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(message),
          action: action,
        ),
      );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    ref.watch(transitionControllerProvider);
    ref.watch(audioEffectsControllerProvider);

    ref.listen(sponsorSkipStreamProvider, (_, next) {
      next.whenData((decision) {
        _showGlobalNotice(
          context,
          decision.message,
          action: SnackBarAction(
            label: AppConstants.copyUndo,
            onPressed: () {
              unawaited(
                ref
                    .read(audioHandlerProvider)
                    .undoSponsorSkip(decision.segment.uuid),
              );
            },
          ),
        );
      });
    });

    ref.listen(playerNoticeStreamProvider, (_, next) {
      next.whenData((message) => _showGlobalNotice(context, message));
    });

    ref.listen(downloadNoticeStreamProvider, (_, next) {
      next.whenData((message) => _showGlobalNotice(context, message));
    });

    return Scaffold(
      backgroundColor: OledTokens.oledBlack,
      extendBody: true,
      body: Stack(
        children: [
          Positioned.fill(child: navigationShell),
          Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const MiniPlayer(),
                GlassNavBar(
                  currentIndex: navigationShell.currentIndex,
                  onSelectBranch: (index) {
                    navigationShell.goBranch(
                      index,
                      initialLocation: index == navigationShell.currentIndex,
                    );
                  },
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
