import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

@immutable
class PowerOptimizationState {
  const PowerOptimizationState({
    this.isIgnoringBatteryOptimizations = true,
    this.isPowerSaveMode = false,
    this.batteryPercent = 100,
    this.isCharging = false,
    this.manufacturer = 'Android',
    this.isXiaomiHyperOs = false,
  });

  final bool isIgnoringBatteryOptimizations;
  final bool isPowerSaveMode;
  final int batteryPercent;
  final bool isCharging;
  final String manufacturer;
  final bool isXiaomiHyperOs;

  /// True when heavy background tasks (ONNX analysis, cover backfill, ambient
  /// render loops) should be deferred to protect battery life.
  bool get shouldThrottleBackgroundWork =>
      isPowerSaveMode || (!isCharging && batteryPercent > 0 && batteryPercent < 15);

  factory PowerOptimizationState.fromMap(Map<dynamic, dynamic> map) {
    return PowerOptimizationState(
      isIgnoringBatteryOptimizations:
          map['isIgnoringBatteryOptimizations'] != false,
      isPowerSaveMode: map['isPowerSaveMode'] == true,
      batteryPercent: (map['batteryPercent'] as num?)?.toInt() ?? 100,
      isCharging: map['isCharging'] == true,
      manufacturer: map['manufacturer']?.toString() ?? 'Android',
      isXiaomiHyperOs: map['isXiaomiHyperOs'] == true,
    );
  }
}

class PowerStateController extends StateNotifier<PowerOptimizationState> {
  PowerStateController({Stream<PowerOptimizationState>? injectedStream})
      : super(const PowerOptimizationState()) {
    unawaited(_init(injectedStream));
  }

  static const MethodChannel _methodChannel = MethodChannel(
    'com.melo.mobile/battery_optimization',
  );
  static const EventChannel _eventChannel = EventChannel(
    'com.melo.mobile/power_state_events',
  );

  StreamSubscription<PowerOptimizationState>? _sub;

  Future<void> _init(Stream<PowerOptimizationState>? injected) async {
    final stream = injected ?? _defaultStream();
    if (stream != null) {
      _sub = stream.listen(
        (next) {
          if (mounted) state = next;
        },
        onError: (_) {},
      );
    }
    if (injected == null) {
      await refreshStatus();
    }
  }

  Stream<PowerOptimizationState>? _defaultStream() {
    if (kIsWeb || !Platform.isAndroid) return null;
    return _eventChannel
        .receiveBroadcastStream()
        .where((e) => e is Map)
        .map((e) => PowerOptimizationState.fromMap(e as Map))
        .handleError((_) {});
  }

  Future<void> refreshStatus() async {
    if (kIsWeb || !Platform.isAndroid) return;
    try {
      final raw = await _methodChannel.invokeMapMethod<String, dynamic>(
        'getBatteryOptimizationStatus',
      );
      if (raw != null && mounted) {
        state = PowerOptimizationState.fromMap(raw);
      }
    } catch (_) {}
  }

  Future<bool> requestIgnoreBatteryOptimizations() async {
    if (kIsWeb || !Platform.isAndroid) return true;
    try {
      final ok = await _methodChannel.invokeMethod<bool>(
        'requestIgnoreBatteryOptimizations',
      );
      return ok ?? false;
    } catch (_) {
      return false;
    }
  }

  Future<bool> openOemBackgroundSettings() async {
    if (kIsWeb || !Platform.isAndroid) return false;
    try {
      final ok = await _methodChannel.invokeMethod<bool>(
        'openOemBackgroundSettings',
      );
      return ok ?? false;
    } catch (_) {
      return false;
    }
  }

  @override
  void dispose() {
    unawaited(_sub?.cancel());
    super.dispose();
  }
}

final powerStateProvider =
    StateNotifierProvider<PowerStateController, PowerOptimizationState>(
      (ref) => PowerStateController(),
    );
