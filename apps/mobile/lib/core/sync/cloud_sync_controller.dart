import 'dart:async';

import 'package:flutter/foundation.dart';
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
  bool _inFlightSync = false;
  Timer? _syncWatchdog;

  static const Duration _syncWatchdogTimeout = Duration(seconds: 20);
  static const Duration _syncCallTimeout = Duration(seconds: 18);

  void _beginSyncGuard({String? hint}) {
    _inFlightSync = true;
    _syncWatchdog?.cancel();
    if (mounted) {
      state = state.copyWith(
        isSyncing: true,
        hasSyncError: false,
        statusHint: hint,
        clearStatusHint: hint == null,
      );
    }
    _syncWatchdog = Timer(_syncWatchdogTimeout, () {
      _inFlightSync = false;
      if (mounted && state.isSyncing) {
        state = state.copyWith(
          isSyncing: false,
          hasSyncError: true,
          statusHint: 'Taking longer than expected. Please try again in a moment.',
        );
      }
    });
  }

  void _endSyncGuard() {
    _syncWatchdog?.cancel();
    _syncWatchdog = null;
    _inFlightSync = false;
  }

  void _safeNotifyApplied(CloudSyncApplyReport report) {
    try {
      onRemoteApplied?.call(report);
    } catch (e, st) {
      debugPrint('[CloudSync] onRemoteApplied failed: $e\n$st');
    }
  }

  Future<void> hydrate() async {
    try {
      final session = await service.loadSession();
      if (!mounted) return;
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
        isSyncing: _inFlightSync,
      );
      if (isSignedIn) {
        unawaited(_refreshQuotaQuietly());
      }
    } catch (e, st) {
      debugPrint('[CloudSync] hydrate failed: $e\n$st');
    }
  }

  Future<void> _refreshQuotaQuietly() async {
    try {
      final q = await service.fetchQuota().timeout(const Duration(seconds: 8));
      if (mounted && q != null) {
        state = state.copyWith(quota: q);
      }
    } catch (e, st) {
      debugPrint('[CloudSync] _refreshQuotaQuietly failed: $e\n$st');
    }
  }

  Future<void> refreshMeta() async {
    if (!mounted) return;
    try {
      final meta = await service.readMeta();
      if (!mounted) return;
      state = state.copyWith(
        syncDirty: meta.syncDirty,
        autoSyncEnabled: meta.autoSyncEnabled,
        lastSyncedAtMs: meta.lastSyncedAtMs,
        syncVersion: meta.syncVersion,
        quota: meta.quota,
      );
    } catch (e, st) {
      debugPrint('[CloudSync] refreshMeta failed: $e\n$st');
    }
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
    if (_inFlightSync) {
      return (ok: false, recoveryKey: null, error: 'Sync already in progress.');
    }
    _beginSyncGuard();
    try {
      final res = await service
          .signUp(email: email, password: password)
          .timeout(_syncCallTimeout);
      if (!res.ok || res.data == null) {
        if (mounted) {
          state = state.copyWith(
            isSyncing: false,
            hasSyncError: true,
            statusHint: res.error ?? 'Could not create account.',
          );
        }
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
      final mergeRes = await service
          .syncLibraryNow(firstSignIn: true)
          .timeout(_syncCallTimeout);
      await refreshMeta();
      if (mergeRes.ok && mergeRes.data != null) {
        _safeNotifyApplied(mergeRes.data!);
      }
      if (mounted) {
        state = state.copyWith(
          isSyncing: false,
          hasSyncError: !mergeRes.ok,
          statusHint: mergeRes.ok
              ? 'Library synced cleanly.'
              : (mergeRes.error ?? ''),
        );
      }
      return (ok: true, recoveryKey: res.data!.recoveryKey, error: null);
    } catch (e, st) {
      debugPrint('[CloudSync] signUp failed: $e\n$st');
      const msg = 'Could not reach Cloud Sync right now. Please try again.';
      if (mounted) {
        state = state.copyWith(
          isSyncing: false,
          hasSyncError: true,
          statusHint: msg,
        );
      }
      return (ok: false, recoveryKey: null, error: msg);
    } finally {
      _endSyncGuard();
      if (mounted && state.isSyncing) {
        state = state.copyWith(isSyncing: false);
      }
    }
  }

  Future<({bool ok, String? error})> signIn({
    required String email,
    required String password,
  }) async {
    if (_inFlightSync) {
      return (ok: false, error: 'Sync already in progress.');
    }
    _beginSyncGuard();
    try {
      final res = await service
          .login(email: email, password: password)
          .timeout(_syncCallTimeout);
      if (!res.ok || res.data == null) {
        if (mounted) {
          state = state.copyWith(
            isSyncing: false,
            hasSyncError: true,
            statusHint: res.error ?? 'Incorrect email or password.',
          );
        }
        return (ok: false, error: res.error ?? 'Incorrect email or password.');
      }
      if (mounted) {
        state = state.copyWith(isSignedIn: true, email: res.data!.email);
      }
      final mergeRes = await service
          .syncLibraryNow(firstSignIn: true)
          .timeout(_syncCallTimeout);
      await refreshMeta();
      if (mergeRes.ok && mergeRes.data != null) {
        _safeNotifyApplied(mergeRes.data!);
      }
      if (mounted) {
        state = state.copyWith(
          isSyncing: false,
          hasSyncError: !mergeRes.ok,
          statusHint:
              mergeRes.ok ? 'Library synced cleanly.' : (mergeRes.error ?? ''),
        );
      }
      return (ok: true, error: null);
    } catch (e, st) {
      debugPrint('[CloudSync] signIn failed: $e\n$st');
      const msg = 'Could not reach Cloud Sync right now. Please try again.';
      if (mounted) {
        state = state.copyWith(
          isSyncing: false,
          hasSyncError: true,
          statusHint: msg,
        );
      }
      return (ok: false, error: msg);
    } finally {
      _endSyncGuard();
      if (mounted && state.isSyncing) {
        state = state.copyWith(isSyncing: false);
      }
    }
  }

  Future<void> signOut() async {
    _endSyncGuard();
    await service.logout();
    if (!mounted) return;
    state = state.copyWith(
      isSignedIn: false,
      isSyncing: false,
      hasSyncError: false,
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
      _safeNotifyApplied(mergeRes.data!);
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
      _safeNotifyApplied(mergeRes.data!);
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
    if (_inFlightSync || state.isSyncing) {
      return (ok: false, error: 'Sync already in progress.', retryAfterSec: null);
    }
    final nowMs = _now().millisecondsSinceEpoch;
    if (trigger == SyncTrigger.manual && state.cooldownUntilMs > nowMs) {
      final waitSec = ((state.cooldownUntilMs - nowMs) / 1000).ceil();
      final hint = 'Up to date · try again in ${waitSec}s';
      state = state.copyWith(statusHint: hint);
      return (ok: false, error: hint, retryAfterSec: waitSec);
    }

    _beginSyncGuard(hint: 'Syncing library...');
    try {
      final res = await service
          .syncLibraryNow(trigger: trigger)
          .timeout(_syncCallTimeout);
      await refreshMeta();
      if (!mounted) {
        return (ok: res.ok, error: res.error, retryAfterSec: res.retryAfterSec);
      }

      if (res.ok) {
        if (res.data != null) {
          _safeNotifyApplied(res.data!);
        }
        state = state.copyWith(
          isSyncing: false,
          hasSyncError: false,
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
        hasSyncError: true,
        quota: res.quota ?? state.quota,
        cooldownUntilMs:
            retryMs > 0
                ? _now().millisecondsSinceEpoch + retryMs
                : state.cooldownUntilMs,
        statusHint: errorMsg,
      );
      return (ok: false, error: errorMsg, retryAfterSec: res.retryAfterSec);
    } on TimeoutException catch (e, st) {
      debugPrint('[CloudSync] syncNow timed out: $e\n$st');
      const errorMsg =
          'Taking longer than expected. Please try again in a moment.';
      if (mounted) {
        state = state.copyWith(
          isSyncing: false,
          hasSyncError: true,
          statusHint: errorMsg,
        );
      }
      return (ok: false, error: errorMsg, retryAfterSec: null);
    } catch (e, st) {
      debugPrint('[CloudSync] syncNow failed: $e\n$st');
      const errorMsg = 'Could not sync right now. Please try again.';
      if (mounted) {
        state = state.copyWith(
          isSyncing: false,
          hasSyncError: true,
          statusHint: errorMsg,
        );
      }
      return (ok: false, error: errorMsg, retryAfterSec: null);
    } finally {
      _endSyncGuard();
      if (mounted && state.isSyncing) {
        state = state.copyWith(isSyncing: false);
      }
    }
  }

  Future<void> syncOnOpen() async {
    try {
      await hydrate();
      if (!state.isSignedIn || _inFlightSync || state.isSyncing) return;
      final report = await service
          .autoSyncOnAppOpen()
          .timeout(_syncCallTimeout);
      await refreshMeta();
      if (report != null) {
        _safeNotifyApplied(report);
      }
    } catch (e, st) {
      debugPrint('[CloudSync] syncOnOpen failed: $e\n$st');
    }
  }

  Future<void> flushOnClose() async {
    if (_inFlightSync || state.isSyncing) return;
    try {
      final pushed = await service
          .flushDirtySyncOnClose()
          .timeout(_syncCallTimeout);
      if (pushed) {
        await refreshMeta();
      }
    } catch (e, st) {
      debugPrint('[CloudSync] flushOnClose failed: $e\n$st');
    }
  }

  @override
  void dispose() {
    _syncWatchdog?.cancel();
    unawaited(_dirtySub?.cancel());
    super.dispose();
  }
}
