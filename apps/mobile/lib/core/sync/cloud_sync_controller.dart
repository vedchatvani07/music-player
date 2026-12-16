import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'cloud_sync_models.dart';
import 'cloud_sync_service.dart';

typedef CloudSyncAppliedCallback = void Function(CloudSyncApplyReport report);

class CloudSyncController extends StateNotifier<CloudSyncState> {
  CloudSyncController({
    required this.service,
    this.onRemoteApplied,
    DateTime Function()? nowProvider,
  }) : _now = nowProvider ?? DateTime.now,
       super(const CloudSyncState()) {
    _dirtySub = CloudSyncDirtyTracker.instance.changes.listen((_) {
      unawaited(refreshMeta());
    });
    unawaited(hydrate());
  }

  final CloudSyncService service;
  final CloudSyncAppliedCallback? onRemoteApplied;
  final DateTime Function() _now;
  StreamSubscription<void>? _dirtySub;

  Future<void> hydrate() async {
    final session = await service.loadSession();
    final meta = await service.readMeta();
    if (!mounted) return;
    final isSignedIn = session != null;
    state = state.copyWith(
      isSignedIn: isSignedIn,
      email: session?.email,
      clearEmail: session == null,
      syncDirty: meta.syncDirty,
      autoSyncEnabled: meta.autoSyncEnabled,
      lastSyncedAtMs: meta.lastSyncedAtMs,
      syncVersion: meta.syncVersion,
      quota: meta.quota,
    );
    if (isSignedIn) {
      unawaited(_refreshQuotaQuietly());
    }
  }

  Future<void> _refreshQuotaQuietly() async {
    try {
      final q = await service.fetchQuota().timeout(const Duration(seconds: 5));
      if (mounted && q != null) {
        state = state.copyWith(quota: q);
      }
    } catch (_) {}
  }

  Future<void> refreshMeta() async {
    final meta = await service.readMeta();
    if (!mounted) return;
    state = state.copyWith(
      syncDirty: meta.syncDirty,
      autoSyncEnabled: meta.autoSyncEnabled,
      lastSyncedAtMs: meta.lastSyncedAtMs,
      syncVersion: meta.syncVersion,
      quota: meta.quota,
    );
  }

  Future<void> setAutoSyncEnabled(bool enabled) async {
    final meta = await service.readMeta();
    meta.autoSyncEnabled = enabled;
    await service.writeMeta(meta);
    if (mounted) {
      state = state.copyWith(autoSyncEnabled: enabled);
    }
  }

  Future<({bool ok, String? recoveryKey, String? error})> signUp({
    required String email,
    required String password,
  }) async {
    state = state.copyWith(isSyncing: true, clearStatusHint: true);
    final res = await service.signUp(email: email, password: password);
    if (!res.ok || res.data == null) {
      if (mounted) state = state.copyWith(isSyncing: false);
      return (
        ok: false,
        recoveryKey: null,
        error: res.error ?? 'Could not create account.',
      );
    }
    if (mounted) {
      state = state.copyWith(
        isSignedIn: true,
        email: res.data!.session.email,
      );
    }
    final mergeRes = await service.syncLibraryNow(firstSignIn: true);
    await refreshMeta();
    if (mergeRes.ok && mergeRes.data != null) {
      onRemoteApplied?.call(mergeRes.data!);
    }
    if (mounted) {
      state = state.copyWith(
        isSyncing: false,
        statusHint: 'Library synced cleanly.',
      );
    }
    return (ok: true, recoveryKey: res.data!.recoveryKey, error: null);
  }

  Future<({bool ok, String? error})> signIn({
    required String email,
    required String password,
  }) async {
    state = state.copyWith(isSyncing: true, clearStatusHint: true);
    final res = await service.login(email: email, password: password);
    if (!res.ok || res.data == null) {
      if (mounted) state = state.copyWith(isSyncing: false);
      return (ok: false, error: res.error ?? 'Incorrect email or password.');
    }
    if (mounted) {
      state = state.copyWith(isSignedIn: true, email: res.data!.email);
    }
    final mergeRes = await service.syncLibraryNow(firstSignIn: true);
    await refreshMeta();
    if (mergeRes.ok && mergeRes.data != null) {
      onRemoteApplied?.call(mergeRes.data!);
    }
    if (mounted) {
      state = state.copyWith(
        isSyncing: false,
        statusHint:
            mergeRes.ok ? 'Library synced cleanly.' : (mergeRes.error ?? ''),
      );
    }
    return (ok: true, error: null);
  }

  Future<void> signOut() async {
    await service.logout();
    if (!mounted) return;
    state = state.copyWith(
      isSignedIn: false,
      clearEmail: true,
      statusHint: 'Signed out. Your local library stays on this device.',
    );
  }

  Future<({bool ok, String? recoveryKey, String? error})> changePassword({
    String? currentPassword,
    bool confirmTrustedSession = false,
    required String newPassword,
    bool rotateRecoveryKey = false,
  }) async {
    final res = await service.changePassword(
      currentPassword: currentPassword,
      confirmTrustedSession: confirmTrustedSession,
      newPassword: newPassword,
      rotateRecoveryKey: rotateRecoveryKey,
    );
    if (!res.ok) {
      return (
        ok: false,
        recoveryKey: null,
        error: res.error ?? 'Could not update password.',
      );
    }
    return (ok: true, recoveryKey: res.data?.recoveryKey, error: null);
  }

  Future<({bool ok, String? message, String? error})> sendResetCode(
    String email,
  ) async {
    final res = await service.requestResetOtp(email);
    if (!res.ok) {
      return (ok: false, message: null, error: res.error);
    }
    return (ok: true, message: res.data, error: null);
  }

  Future<({bool ok, String? error})> verifyResetCode({
    required String email,
    required String otp,
    required String newPassword,
  }) async {
    final res = await service.verifyResetOtp(
      email: email,
      otp: otp,
      newPassword: newPassword,
    );
    if (!res.ok || res.data == null) {
      return (ok: false, error: res.error);
    }
    if (mounted) {
      state = state.copyWith(isSignedIn: true, email: res.data!.email);
    }
    final mergeRes = await service.syncLibraryNow(firstSignIn: true);
    await refreshMeta();
    if (mergeRes.ok && mergeRes.data != null) {
      onRemoteApplied?.call(mergeRes.data!);
    }
    return (ok: true, error: null);
  }

  Future<({bool ok, String? recoveryKey, String? error})> resetViaRecoveryKey({
    required String email,
    required String recoveryKey,
    required String newPassword,
  }) async {
    final res = await service.resetWithRecoveryKey(
      email: email,
      recoveryKey: recoveryKey,
      newPassword: newPassword,
    );
    if (!res.ok || res.data == null) {
      return (ok: false, recoveryKey: null, error: res.error);
    }
    if (mounted) {
      state = state.copyWith(isSignedIn: true, email: res.data!.session.email);
    }
    final mergeRes = await service.syncLibraryNow(firstSignIn: true);
    await refreshMeta();
    if (mergeRes.ok && mergeRes.data != null) {
      onRemoteApplied?.call(mergeRes.data!);
    }
    return (ok: true, recoveryKey: res.data!.recoveryKey, error: null);
  }

  Future<({bool ok, String? error, int? retryAfterSec})> syncNow({
    SyncTrigger trigger = SyncTrigger.manual,
  }) async {
    if (!state.isSignedIn) {
      const msg = 'Sign in to sync across devices.';
      state = state.copyWith(statusHint: msg);
      return (ok: false, error: msg, retryAfterSec: null);
    }
    if (state.isSyncing) {
      return (ok: false, error: 'Sync already in progress.', retryAfterSec: null);
    }
    final nowMs = _now().millisecondsSinceEpoch;
    if (trigger == SyncTrigger.manual && state.cooldownUntilMs > nowMs) {
      final waitSec = ((state.cooldownUntilMs - nowMs) / 1000).ceil();
      final hint = 'Up to date · try again in ${waitSec}s';
      state = state.copyWith(statusHint: hint);
      return (ok: false, error: hint, retryAfterSec: waitSec);
    }

    state = state.copyWith(isSyncing: true, statusHint: 'Syncing library...');
    final res = await service.syncLibraryNow(trigger: trigger);
    await refreshMeta();
    if (!mounted) {
      return (ok: res.ok, error: res.error, retryAfterSec: res.retryAfterSec);
    }

    if (res.ok) {
      if (res.data != null) {
        onRemoteApplied?.call(res.data!);
      }
      state = state.copyWith(
        isSyncing: false,
        quota: res.quota ?? state.quota,
        cooldownUntilMs:
            _now().millisecondsSinceEpoch + manualSyncCooldown.inMilliseconds,
        statusHint: 'Library synced across devices',
      );
      return (ok: true, error: null, retryAfterSec: null);
    }

    final retryMs = (res.retryAfterSec ?? 0) * 1000;
    final errorMsg = (res.error != null && res.error!.trim().isNotEmpty)
        ? res.error!.trim()
        : 'Could not sync right now. Please try again.';
    state = state.copyWith(
      isSyncing: false,
      quota: res.quota ?? state.quota,
      cooldownUntilMs:
          retryMs > 0
              ? _now().millisecondsSinceEpoch + retryMs
              : state.cooldownUntilMs,
      statusHint: errorMsg,
    );
    return (ok: false, error: errorMsg, retryAfterSec: res.retryAfterSec);
  }

  Future<void> syncOnOpen() async {
    await hydrate();
    if (!state.isSignedIn) return;
    final report = await service.autoSyncOnAppOpen();
    await refreshMeta();
    if (report != null) {
      onRemoteApplied?.call(report);
    }
  }

  Future<void> flushOnClose() async {
    final pushed = await service.flushDirtySyncOnClose();
    if (pushed) {
      await refreshMeta();
    }
  }

  @override
  void dispose() {
    unawaited(_dirtySub?.cancel());
    super.dispose();
  }
}
