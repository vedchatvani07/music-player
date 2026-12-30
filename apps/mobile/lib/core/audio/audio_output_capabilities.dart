import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Live Android audio output routing capabilities inspected natively without
/// touching or modifying exoplayer/just_audio's PCM pipeline.
@immutable
class AudioOutputCapabilities {
  const AudioOutputCapabilities({
    required this.supportsLossless,
    required this.routeKind,
    this.codecName,
    this.deviceName,
    this.sampleRateHz,
  });

  const AudioOutputCapabilities.capableDefault()
    : supportsLossless = true,
      routeKind = 'wired',
      codecName = 'Wired Audio',
      deviceName = null,
      sampleRateHz = null;

  const AudioOutputCapabilities.standardSpeaker()
    : supportsLossless = false,
      routeKind = 'speaker',
      codecName = 'Device Speaker',
      deviceName = null,
      sampleRateHz = null;

  final bool supportsLossless;
  final String routeKind;
  final String? codecName;
  final String? deviceName;
  final int? sampleRateHz;

  factory AudioOutputCapabilities.fromMap(Map<dynamic, dynamic> map) {
    final supports = map['supportsLossless'] == true;
    final route = (map['routeKind'] as String? ?? 'unknown').trim();
    final codec = (map['codecName'] as String?)?.trim();
    final device = (map['deviceName'] as String?)?.trim();
    final rate = (map['sampleRateHz'] as num?)?.toInt();
    return AudioOutputCapabilities(
      supportsLossless: supports,
      routeKind: route.isEmpty ? 'unknown' : route,
      codecName: (codec == null || codec.isEmpty) ? null : codec,
      deviceName: (device == null || device.isEmpty) ? null : device,
      sampleRateHz: rate,
    );
  }

  String get displayLabel {
    final parts = <String>[
      if (codecName != null && codecName!.isNotEmpty) codecName!,
      if (sampleRateHz != null && sampleRateHz! > 0)
        '${(sampleRateHz! / 1000).toStringAsFixed(sampleRateHz! % 1000 == 0 ? 0 : 1)} kHz',
    ];
    if (parts.isEmpty) {
      return supportsLossless ? 'Lossless Capable Output' : 'Standard Output';
    }
    return parts.join(' · ');
  }
}

/// Manages local hardware-gating preference (`SharedPreferences`, zero D1) and
/// queries `com.melo.mobile/system` `getAudioOutputCapabilities`.
class LosslessHardwareGate {
  LosslessHardwareGate({
    Future<SharedPreferences> Function()? prefsFactory,
    Future<AudioOutputCapabilities> Function()? capabilitiesProbe,
  }) : _prefsFactory = prefsFactory ?? SharedPreferences.getInstance,
       _capabilitiesProbe = capabilitiesProbe ?? _defaultProbe;

  static const MethodChannel _systemChannel = MethodChannel(
    'com.melo.mobile/system',
  );
  static const String prefsKeyGateEnabled =
      'melo_lossless_capable_hardware_only_v1';

  final Future<SharedPreferences> Function() _prefsFactory;
  final Future<AudioOutputCapabilities> Function() _capabilitiesProbe;

  static Future<AudioOutputCapabilities> _defaultProbe() async {
    if (kIsWeb || !Platform.isAndroid) {
      return const AudioOutputCapabilities.capableDefault();
    }
    try {
      final raw = await _systemChannel
          .invokeMethod<Map<dynamic, dynamic>>('getAudioOutputCapabilities')
          .timeout(const Duration(milliseconds: 900));
      if (raw != null) {
        return AudioOutputCapabilities.fromMap(raw);
      }
    } catch (_) {}
    return const AudioOutputCapabilities.standardSpeaker();
  }

  Future<bool> isHardwareGateEnabled() async {
    try {
      final prefs = await _prefsFactory();
      return prefs.getBool(prefsKeyGateEnabled) ?? true;
    } catch (_) {
      return true;
    }
  }

  Future<void> setHardwareGateEnabled(bool enabled) async {
    try {
      final prefs = await _prefsFactory();
      await prefs.setBool(prefsKeyGateEnabled, enabled);
    } catch (_) {}
  }

  Future<AudioOutputCapabilities> getCapabilities() => _capabilitiesProbe();

  /// Returns `true` if requesting lossless FLAC/ALAC is worthwhile on the
  /// active output route (or if the user explicitly turned hardware gating off).
  Future<({bool allowed, AudioOutputCapabilities capabilities, bool gateEnabled})>
  evaluateLosslessRequest() async {
    final gateEnabled = await isHardwareGateEnabled();
    final caps = await getCapabilities();
    return (
      allowed: !gateEnabled || caps.supportsLossless,
      capabilities: caps,
      gateEnabled: gateEnabled,
    );
  }
}
