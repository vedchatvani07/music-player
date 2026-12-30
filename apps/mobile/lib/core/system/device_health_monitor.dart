import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Controls whether Solstice is allowed to fetch temporary online scratchpad
/// slices on metered connections (`Always` vs `Wi-Fi Only`).
enum SolsticeOnlineDataPolicy {
  always('always', 'Always'),
  wifiOnly('wifi_only', 'Wi-Fi Only');

  const SolsticeOnlineDataPolicy(this.storageKey, this.label);

  final String storageKey;
  final String label;

  static SolsticeOnlineDataPolicy fromStorage(String? raw) {
    final clean = raw?.trim().toLowerCase();
    return clean == wifiOnly.storageKey ? wifiOnly : always;
  }
}

/// Snapshot of device battery, power saver, thermal, and network capabilities.
@immutable
class SolsticeDeviceHealth {
  const SolsticeDeviceHealth({
    this.batteryLevel = 100,
    this.isCharging = false,
    this.isPowerSaveMode = false,
    this.thermalStatus = 0,
    this.isMeteredNetwork = false,
    this.hasValidatedInternet = true,
  });

  static const SolsticeDeviceHealth healthyDefault = SolsticeDeviceHealth();

  /// Battery percentage `0..100`, or `-1` when unknown.
  final int batteryLevel;
  final bool isCharging;
  final bool isPowerSaveMode;

  /// Mirrors Android `PowerManager.THERMAL_STATUS_*` (`4` = `THERMAL_STATUS_SEVERE`).
  final int thermalStatus;
  final bool isMeteredNetwork;
  final bool hasValidatedInternet;

  static const int thermalStatusSevere = 4;
}

/// Injectable environment interface so Solstice battery/thermal/metered-data
/// guardrails remain deterministic in tests and safe on non-Android platforms.
abstract interface class SolsticeGuardrailEnvironment {
  Future<SolsticeDeviceHealth> readHealth();
}

class AndroidDeviceHealthMonitor implements SolsticeGuardrailEnvironment {
  const AndroidDeviceHealthMonitor();

  static const MethodChannel _channel = MethodChannel(
    'com.melo.mobile/device_health',
  );

  @override
  Future<SolsticeDeviceHealth> readHealth() async {
    if (kIsWeb || !Platform.isAndroid) {
      return SolsticeDeviceHealth.healthyDefault;
    }
    try {
      final raw = await _channel
          .invokeMapMethod<String, dynamic>('getDeviceHealth')
          .timeout(const Duration(milliseconds: 600));
      if (raw == null) return SolsticeDeviceHealth.healthyDefault;
      return SolsticeDeviceHealth(
        batteryLevel: (raw['batteryLevel'] as num?)?.toInt() ?? -1,
        isCharging: raw['isCharging'] == true,
        isPowerSaveMode: raw['isPowerSaveMode'] == true,
        thermalStatus: (raw['thermalStatus'] as num?)?.toInt() ?? 0,
        isMeteredNetwork: raw['isMeteredNetwork'] == true,
        hasValidatedInternet: raw['hasValidatedInternet'] != false,
      );
    } catch (_) {
      return SolsticeDeviceHealth.healthyDefault;
    }
  }
}

/// Evaluates zero-nag guardrails before starting Solstice ONNX or online
/// scratchpad downloads. Returns a diagnostic reason code if stepped down to
/// Osmosis smooth fade, or `null` when Solstice is clear to proceed.
String? evaluateSolsticeGuardrail({
  required SolsticeDeviceHealth health,
  required SolsticeOnlineDataPolicy dataPolicy,
  required bool bothTracksZeroData,
}) {
  if (!health.isCharging &&
      health.batteryLevel > 0 &&
      health.batteryLevel < 15) {
    return 'LOW_BATTERY';
  }
  if (health.isPowerSaveMode) {
    return 'BATTERY_SAVER';
  }
  if (health.thermalStatus >= SolsticeDeviceHealth.thermalStatusSevere) {
    return 'THERMAL_SEVERE';
  }
  if (dataPolicy == SolsticeOnlineDataPolicy.wifiOnly &&
      health.isMeteredNetwork &&
      !bothTracksZeroData) {
    return 'METERED_DATA_WIFI_ONLY';
  }
  return null;
}
