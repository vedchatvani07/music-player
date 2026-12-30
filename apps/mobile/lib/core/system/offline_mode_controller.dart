import 'dart:async';
import 'dart:io';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter/services.dart';

import '../../data/db/daos/settings_dao.dart';
import '../constants/app_constants.dart';

/// Process-wide lightweight offline state holder synchronized by
/// [OfflineModeController] so deeper resolvers and data services respect active
/// Offline Mode cleanly without circular provider dependencies.
abstract final class OfflineGuard {
  static bool _isActive = false;

  static bool get isActive => _isActive;

  static void setActive(bool value) {
    _isActive = value;
  }
}

@immutable
class OfflineModeState {
  const OfflineModeState({
    this.manualOfflineMode = false,
    this.autoOfflineMode = false,
  });

  final bool manualOfflineMode;
  final bool autoOfflineMode;

  bool get effectiveOfflineMode => manualOfflineMode || autoOfflineMode;

  OfflineModeState copyWith({
    bool? manualOfflineMode,
    bool? autoOfflineMode,
  }) {
    return OfflineModeState(
      manualOfflineMode: manualOfflineMode ?? this.manualOfflineMode,
      autoOfflineMode: autoOfflineMode ?? this.autoOfflineMode,
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is OfflineModeState &&
          other.manualOfflineMode == manualOfflineMode &&
          other.autoOfflineMode == autoOfflineMode;

  @override
  int get hashCode => Object.hash(manualOfflineMode, autoOfflineMode);
}

/// Manages two-tier Offline Mode:
/// 1) Persisted `manualOfflineMode` user toggle
/// 2) Connectivity-driven `autoOfflineMode` with a 3-second loss debounce so
///    brief handoffs or elevator blips never flicker the UI.
class OfflineModeController extends StateNotifier<OfflineModeState> {
  OfflineModeController({
    required SettingsDao settingsDao,
    Stream<bool>? validatedInternetStream,
    this.lossDebounce = const Duration(seconds: 3),
    this.onEffectiveChanged,
  // ignore: prefer_initializing_formals
  }) : _settingsDao = settingsDao,
       super(const OfflineModeState()) {
    unawaited(_loadSavedManual());
    _listenToConnectivity(validatedInternetStream);
  }

  static const EventChannel _connectivityEventChannel = EventChannel(
    'com.melo.mobile/connectivity_events',
  );

  final SettingsDao _settingsDao;
  final Duration lossDebounce;
  final ValueChanged<bool>? onEffectiveChanged;

  StreamSubscription<bool>? _connectivitySub;
  Timer? _lossDebounceTimer;
  bool _manualChangedLocally = false;
  bool _isDisposed = false;

  Future<void> _loadSavedManual() async {
    try {
      final saved = await _settingsDao.getBoolSetting(
        AppConstants.settingDownloadedOnly,
        defaultValue: false,
      );
      if (!mounted || _manualChangedLocally) return;
      _applyState(state.copyWith(manualOfflineMode: saved));
    } catch (_) {}
  }

  void _listenToConnectivity(Stream<bool>? injectedStream) {
    final stream = injectedStream ?? _defaultValidatedInternetStream();
    _connectivitySub = stream.listen(
      _handleConnectivityUpdate,
      onError: (_) {},
    );
  }

  static const Duration reachabilityProbeTimeout = Duration(seconds: 2);

  static Stream<bool> _defaultValidatedInternetStream() {
    if (!kIsWeb && Platform.isAndroid) {
      return _connectivityEventChannel
          .receiveBroadcastStream()
          .map((event) => event == true)
          .handleError((_) {});
    }
    late final StreamController<bool> controller;
    StreamSubscription<List<ConnectivityResult>>? changeSub;
    Timer? probeTimer;
    var cancelled = false;

    void cancelProbeTimer() {
      probeTimer?.cancel();
      probeTimer = null;
    }

    void emit(bool online) {
      if (!cancelled && !controller.isClosed) {
        controller.add(online);
      }
    }

    Future<void> runProbeWithCap(Future<bool> Function() probe) async {
      cancelProbeTimer();
      var settled = false;
      final timer = Timer(reachabilityProbeTimeout, () {
        if (!settled && !cancelled) {
          settled = true;
          emit(false);
        }
      });
      probeTimer = timer;
      try {
        final online = await probe();
        if (!settled && !cancelled) {
          settled = true;
          cancelProbeTimer();
          emit(online);
        }
      } catch (_) {
        if (!settled && !cancelled) {
          settled = true;
          cancelProbeTimer();
          emit(false);
        }
      }
    }

    controller = StreamController<bool>(
      onListen: () {
        unawaited(() async {
          bool pluginAvailable = false;
          List<ConnectivityResult>? initial;
          try {
            initial = await Connectivity().checkConnectivity();
            pluginAvailable = true;
          } on MissingPluginException {
            // Plugin not registered in this host/test environment; do not
            // emit false offline state.
            return;
          } catch (_) {
            // Real connectivity check error — fall back to offline only if
            // the plugin itself is registered.
            if (!cancelled) emit(false);
            return;
          }
          if (!pluginAvailable || cancelled) return;
          await runProbeWithCap(() async {
            if (initial!.every((r) => r == ConnectivityResult.none)) {
              return false;
            }
            return _probeDnsQuick();
          });
          if (cancelled) return;
          runZonedGuarded(() {
            changeSub = Connectivity().onConnectivityChanged.listen((results) {
              if (cancelled) return;
              if (results.every((r) => r == ConnectivityResult.none)) {
                cancelProbeTimer();
                emit(false);
              } else {
                unawaited(runProbeWithCap(_probeDnsQuick));
              }
            }, onError: (_) {});
          }, (_, _) {});
        }());
      },
      onCancel: () {
        cancelled = true;
        cancelProbeTimer();
        final sub = changeSub;
        if (sub != null) {
          runZonedGuarded(() {
            unawaited(sub.cancel().catchError((_) {}));
          }, (_, _) {});
        }
      },
    );
    return controller.stream;
  }

  static Future<bool> _probeDnsQuick() async {
    try {
      final result = await InternetAddress.lookup('music.youtube.com');
      return result.isNotEmpty;
    } catch (_) {
      return false;
    }
  }

  void _handleConnectivityUpdate(bool hasValidatedInternet) {
    if (!mounted) return;
    if (hasValidatedInternet) {
      _lossDebounceTimer?.cancel();
      _lossDebounceTimer = null;
      if (state.autoOfflineMode) {
        _applyState(state.copyWith(autoOfflineMode: false));
      }
      return;
    }

    if (state.autoOfflineMode || _lossDebounceTimer != null) {
      return;
    }

    _lossDebounceTimer = Timer(lossDebounce, () {
      _lossDebounceTimer = null;
      if (!mounted) return;
      _applyState(state.copyWith(autoOfflineMode: true));
    });
  }

  void _applyState(OfflineModeState next) {
    if (next == state) return;
    final prevEffective = state.effectiveOfflineMode;
    state = next;
    OfflineGuard.setActive(next.effectiveOfflineMode);
    if (next.effectiveOfflineMode != prevEffective) {
      onEffectiveChanged?.call(next.effectiveOfflineMode);
    }
  }

  Future<void> setManualOffline(bool enabled) async {
    _manualChangedLocally = true;
    _applyState(state.copyWith(manualOfflineMode: enabled));
    try {
      await _settingsDao.setBoolSetting(
        AppConstants.settingDownloadedOnly,
        enabled,
      );
    } catch (_) {}
  }

  Future<void> toggleManualOffline() =>
      setManualOffline(!state.manualOfflineMode);

  @override
  void dispose() {
    if (_isDisposed || !mounted) return;
    _isDisposed = true;
    _lossDebounceTimer?.cancel();
    _lossDebounceTimer = null;
    unawaited(_connectivitySub?.cancel());
    super.dispose();
  }
}
