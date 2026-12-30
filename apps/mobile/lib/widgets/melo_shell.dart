import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../audio/audio_providers.dart';
import '../core/constants/app_constants.dart';
import '../core/theme/oled_tokens.dart';
import 'glass_nav_bar.dart';
import 'mini_player.dart';

Timer? _meloNoticeTimer;

/// Shows MELØ's monochrome slide-up floating popup with a deterministic
/// auto-dismiss timer (`2500ms` info / `3500ms` with action) while preserving
/// manual swipe-down dismissal. Replaces any visible popup immediately.
void showMeloNotice(
  ScaffoldMessengerState? messenger,
  String message, {
  SnackBarAction? action,
}) {
  if (messenger == null) return;
  _meloNoticeTimer?.cancel();
  _meloNoticeTimer = null;
  final autoDismissMs = action != null ? 3500 : 2500;
  messenger.hideCurrentSnackBar();
  final controller = messenger.showSnackBar(
    SnackBar(
      content: Text(message),
      action: action,
      duration: Duration(milliseconds: autoDismissMs),
      dismissDirection: DismissDirection.down,
    ),
  );
  final activeTimer = Timer(Duration(milliseconds: autoDismissMs), () {
    _meloNoticeTimer = null;
    try {
      controller.close();
    } catch (_) {}
  });
  _meloNoticeTimer = activeTimer;
  unawaited(
    controller.closed.whenComplete(() {
      if (identical(_meloNoticeTimer, activeTimer)) {
        activeTimer.cancel();
        _meloNoticeTimer = null;
      }
    }),
  );
}

/// Root indexed shell rendering the active tab, a zero-blur smoked-obsidian
/// dock ([MiniPlayer] + [GlassNavBar]), and global auto-dismissing notices.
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
    showMeloNotice(
      ScaffoldMessenger.maybeOf(context),
      message,
      action: action,
    );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    ref.watch(transitionControllerProvider);
    ref.watch(audioEffectsControllerProvider);

    final currentBranch = navigationShell.currentIndex;
    if (ref.read(activeShellBranchIndexProvider) != currentBranch) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!context.mounted) return;
        if (ref.read(activeShellBranchIndexProvider) != currentBranch) {
          ref.read(activeShellBranchIndexProvider.notifier).state =
              currentBranch;
        }
      });
    }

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
      next.whenData((message) {
        if (message == AppConstants.copyPlaybackInterrupted ||
            message == AppConstants.copyWeakConnection) {
          _showGlobalNotice(
            context,
            message,
            action: SnackBarAction(
              label: AppConstants.copyRetry,
              onPressed: () {
                unawaited(
                  ref.read(audioHandlerProvider).retryAfterCircuitBreak(),
                );
              },
            ),
          );
        } else {
          _showGlobalNotice(context, message);
        }
      });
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
                if (navigationShell.currentIndex != 1) const MiniPlayer(),
                GlassNavBar(
                  currentIndex: navigationShell.currentIndex,
                  onSelectBranch: (index) {
                    ref.read(activeShellBranchIndexProvider.notifier).state =
                        index;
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
