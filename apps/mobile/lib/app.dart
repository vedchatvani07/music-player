import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import 'audio/audio_providers.dart';
import 'core/constants/app_constants.dart';
import 'core/services/app_update_service.dart';
import 'router/app_router.dart';
import 'theme/oled_theme.dart';

/// Root application widget configured with MELØ's pitch-black OLED theme,
/// live App Font preference, `GoRouter` navigation shell, reactive Lock
/// Screen liked-state sync, and optional MELØ Cloud Sync lifecycle triggers.
class MeloApp extends ConsumerStatefulWidget {
  const MeloApp({super.key});

  @override
  ConsumerState<MeloApp> createState() => _MeloAppState();
}

class _MeloAppState extends ConsumerState<MeloApp> with WidgetsBindingObserver {
  Timer? _updateCheckTimer;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    Future.microtask(() {
      if (!mounted) return;
      unawaited(ref.read(cloudSyncControllerProvider.notifier).syncOnOpen());
      if (ref.read(policyAcceptedProvider) &&
          ref.read(onboardingCompletedProvider)) {
        _updateCheckTimer = Timer(const Duration(seconds: 4), () {
          if (mounted) unawaited(_checkForAppUpdateInBackground());
        });
      }
    });
  }

  Future<void> _checkForAppUpdateInBackground() async {
    try {
      if (!mounted) return;
      final svc = ref.read(appUpdateServiceProvider);
      final release = await svc.checkForUpdate(manual: false);
      if (release == null || !mounted) return;
      final navContext =
          ref.read(appRouterProvider).routerDelegate.navigatorKey.currentContext;
      if (navContext != null && navContext.mounted) {
        await showMobileUpdateSheet(navContext, svc, release);
      }
    } catch (_) {}
  }

  @override
  void dispose() {
    _updateCheckTimer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (!mounted) return;
    if (state == AppLifecycleState.resumed) {
      unawaited(ref.read(cloudSyncControllerProvider.notifier).syncOnOpen());
    } else if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached) {
      unawaited(ref.read(cloudSyncControllerProvider.notifier).flushOnClose());
    }
  }

  @override
  Widget build(BuildContext context) {
    ref.watch(lockScreenLikedSyncProvider);
    final router = ref.watch(appRouterProvider);
    final fontPref = ref.watch(appFontControllerProvider);
    return MaterialApp.router(
      title: AppConstants.appName,
      debugShowCheckedModeBanner: false,
      theme: OledTheme.themeFor(fontPref),
      routerConfig: router,
    );
  }
}
