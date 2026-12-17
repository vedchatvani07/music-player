import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import 'audio/audio_providers.dart';
import 'core/constants/app_constants.dart';
import 'core/services/app_update_service.dart';
import 'core/social/collab_blend_service.dart';
import 'core/utils/username_formatter.dart';
import 'router/app_router.dart';
import 'theme/oled_theme.dart';

/// Root application widget configured with MELØ's pitch-black OLED theme,
/// live App Font preference, `GoRouter` navigation shell, reactive Lock
/// Screen liked-state sync, `melo://` deep-link handling, and optional Cloud Sync.
class MeloApp extends ConsumerStatefulWidget {
  const MeloApp({super.key});

  @override
  ConsumerState<MeloApp> createState() => _MeloAppState();
}

class _MeloAppState extends ConsumerState<MeloApp> with WidgetsBindingObserver {
  static const MethodChannel _deeplinkChannel = MethodChannel(
    'com.melo.mobile/deeplink',
  );
  Timer? _updateCheckTimer;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _deeplinkChannel.setMethodCallHandler((call) async {
      if (call.method == 'onDeepLink' && call.arguments is String) {
        await handleMeloDeepLink(call.arguments as String);
      }
    });
    Future.microtask(() {
      if (!mounted) return;
      unawaited(ref.read(cloudSyncControllerProvider.notifier).syncOnOpen());
      unawaited(_checkInitialDeepLink());
      if (ref.read(policyAcceptedProvider) &&
          ref.read(onboardingCompletedProvider)) {
        _updateCheckTimer = Timer(const Duration(seconds: 4), () {
          if (mounted) unawaited(_checkForAppUpdateInBackground());
        });
      }
    });
  }

  Future<void> _checkInitialDeepLink() async {
    try {
      final initial = await _deeplinkChannel.invokeMethod<String>(
        'getInitialLink',
      );
      if (initial != null && initial.isNotEmpty && mounted) {
        await handleMeloDeepLink(initial);
      }
    } catch (_) {}
  }

  Future<void> handleMeloDeepLink(String rawUri) async {
    final uri = Uri.tryParse(rawUri.trim());
    if (uri == null || uri.scheme != 'melo' || !mounted) return;

    void notify(String msg) {
      final navCtx =
          ref.read(appRouterProvider).routerDelegate.navigatorKey.currentContext;
      if (navCtx != null && navCtx.mounted) {
        ScaffoldMessenger.maybeOf(navCtx)
          ?..hideCurrentSnackBar()
          ..showSnackBar(SnackBar(content: Text(msg)));
      }
    }

    switch (uri.host.toLowerCase()) {
      case 'capsule':
        final decoded = TimeCapsuleModel.decodeLink(rawUri);
        if (decoded == null) {
          notify('Invalid Time Capsule link.');
          return;
        }
        await ref.read(timeCapsuleRepositoryProvider).createCapsule(
              title: decoded.title,
              note: decoded.note,
              tracks: decoded.tracks,
              unlockAtMs: decoded.unlockAtMs,
            );
        ref.invalidate(timeCapsulesProvider);
        notify('Saved Time Capsule "${decoded.title}"');
      case 'collab':
        final code = uri.pathSegments.isNotEmpty
            ? uri.pathSegments.first.trim().toUpperCase()
            : '';
        if (code.isEmpty) return;
        final res = await ref
            .read(collabBlendServiceProvider)
            .joinCollabPlaylist(code);
        ref.invalidate(collabPlaylistsProvider);
        notify(
          res.ok
              ? 'Joined collaborative playlist "${res.details?.name ?? code}"'
              : (res.error ?? 'Could not join collaborative playlist.'),
        );
      case 'blend':
        final code = uri.pathSegments.isNotEmpty
            ? uri.pathSegments.first.trim().toUpperCase()
            : '';
        if (code.isEmpty) return;
        final res = await ref
            .read(collabBlendServiceProvider)
            .joinFriendBlend(code);
        ref.invalidate(friendBlendsProvider);
        notify(
          res.ok
              ? 'Joined Friend Blend!'
              : (res.error ?? 'Could not join Friend Blend.'),
        );
      case 'wavelength':
        final code = uri.pathSegments.isNotEmpty
            ? uri.pathSegments.first.trim().toUpperCase()
            : '';
        if (code.isEmpty) return;
        final rawUser = await ref
            .read(settingsDaoProvider)
            .getSetting(AppConstants.settingUsername);
        final displayName = formatUsername(rawUser ?? '');
        await ref
            .read(wavelengthControllerProvider.notifier)
            .joinRoom(
              roomCode: code,
              displayName: displayName.isEmpty ? 'Listener' : displayName,
            );
        notify('Joining Wavelength $code...');
    }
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
