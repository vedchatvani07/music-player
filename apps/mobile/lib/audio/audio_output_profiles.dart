import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../core/theme/oled_tokens.dart';
import '../theme/oled_theme.dart';

enum AudioOutputType {
  hearingAid,
  usbDac,
  wired,
  bluetooth,
  speaker;

  static AudioOutputType fromString(String? raw) {
    switch (raw) {
      case 'hearingAid':
        return AudioOutputType.hearingAid;
      case 'usbDac':
        return AudioOutputType.usbDac;
      case 'wired':
        return AudioOutputType.wired;
      case 'bluetooth':
        return AudioOutputType.bluetooth;
      case 'speaker':
      default:
        return AudioOutputType.speaker;
    }
  }
}

enum SoundProfileMode {
  auto,
  pureDirect,
  customEq;

  static SoundProfileMode fromString(String? raw) {
    switch (raw) {
      case 'pureDirect':
        return SoundProfileMode.pureDirect;
      case 'customEq':
        return SoundProfileMode.customEq;
      case 'auto':
      default:
        return SoundProfileMode.auto;
    }
  }
}

enum BluetoothClassOverride {
  earbuds,
  carSpeaker;

  static BluetoothClassOverride fromString(String? raw) =>
      raw == 'carSpeaker'
          ? BluetoothClassOverride.carSpeaker
          : BluetoothClassOverride.earbuds;
}

enum SolsticeOutputRule {
  beatLockBassSwap,
  phaseMixOrFade,
  smoothFadeOnly,
}

@immutable
class ConnectedAudioOutput {
  const ConnectedAudioOutput({
    required this.outputType,
    required this.deviceKey,
    required this.deviceName,
    this.isBluetooth = false,
    this.supportsHighSampleRate = false,
  });

  static const ConnectedAudioOutput fallbackSpeaker = ConnectedAudioOutput(
    outputType: AudioOutputType.speaker,
    deviceKey: 'speaker:builtin',
    deviceName: 'Phone Speaker',
  );

  final AudioOutputType outputType;
  final String deviceKey;
  final String deviceName;
  final bool isBluetooth;
  final bool supportsHighSampleRate;

  factory ConnectedAudioOutput.fromMap(Map<dynamic, dynamic> map) {
    final type = AudioOutputType.fromString(map['outputType']?.toString());
    final name = (map['deviceName']?.toString() ?? '').trim();
    final key = (map['deviceKey']?.toString() ?? '').trim();
    return ConnectedAudioOutput(
      outputType: type,
      deviceKey: key.isNotEmpty ? key : '${type.name}:default',
      deviceName: name.isNotEmpty ? name : _defaultName(type),
      isBluetooth: map['isBluetooth'] == true ||
          type == AudioOutputType.bluetooth ||
          type == AudioOutputType.hearingAid,
      supportsHighSampleRate: map['supportsHighSampleRate'] == true,
    );
  }

  static String _defaultName(AudioOutputType type) => switch (type) {
    AudioOutputType.hearingAid => 'Hearing Aid',
    AudioOutputType.usbDac => 'USB DAC',
    AudioOutputType.wired => 'Wired Headphones',
    AudioOutputType.bluetooth => 'Bluetooth Audio',
    AudioOutputType.speaker => 'Phone Speaker',
  };
}

@immutable
class DeviceSoundProfileOverride {
  const DeviceSoundProfileOverride({
    this.mode = SoundProfileMode.auto,
    this.customBandGainsDb = const <double>[0, 0, 0, 0, 0],
    this.bluetoothClass = BluetoothClassOverride.earbuds,
    this.autoPlayOnConnect = false,
    this.monoMix = false,
  });

  final SoundProfileMode mode;
  final List<double> customBandGainsDb;
  final BluetoothClassOverride bluetoothClass;
  final bool autoPlayOnConnect;
  final bool monoMix;

  DeviceSoundProfileOverride copyWith({
    SoundProfileMode? mode,
    List<double>? customBandGainsDb,
    BluetoothClassOverride? bluetoothClass,
    bool? autoPlayOnConnect,
    bool? monoMix,
  }) {
    return DeviceSoundProfileOverride(
      mode: mode ?? this.mode,
      customBandGainsDb: customBandGainsDb ?? this.customBandGainsDb,
      bluetoothClass: bluetoothClass ?? this.bluetoothClass,
      autoPlayOnConnect: autoPlayOnConnect ?? this.autoPlayOnConnect,
      monoMix: monoMix ?? this.monoMix,
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    'mode': mode.name,
    'customBandGainsDb': customBandGainsDb,
    'bluetoothClass': bluetoothClass.name,
    'autoPlayOnConnect': autoPlayOnConnect,
    'monoMix': monoMix,
  };

  factory DeviceSoundProfileOverride.fromJson(Map<String, dynamic> json) {
    final rawBands = (json['customBandGainsDb'] as List?) ?? const <dynamic>[];
    final bands = List<double>.generate(
      5,
      (i) => i < rawBands.length && rawBands[i] is num
          ? (rawBands[i] as num).toDouble().clamp(-8.0, 8.0)
          : 0.0,
      growable: false,
    );
    return DeviceSoundProfileOverride(
      mode: SoundProfileMode.fromString(json['mode']?.toString()),
      customBandGainsDb: bands,
      bluetoothClass: BluetoothClassOverride.fromString(
        json['bluetoothClass']?.toString(),
      ),
      autoPlayOnConnect: json['autoPlayOnConnect'] == true,
      monoMix: json['monoMix'] == true,
    );
  }
}

@immutable
class EffectiveSoundProfile {
  const EffectiveSoundProfile({
    required this.pillLabel,
    required this.summaryLabel,
    required this.bypass,
    required this.bandGainsDb,
    required this.enableMbc,
    required this.prefersLossless,
    required this.solsticeRule,
    required this.monoMix,
    required this.autoPlayOnConnect,
    required this.mode,
    required this.bluetoothClass,
  });

  final String pillLabel;
  final String summaryLabel;
  final bool bypass;
  final List<double> bandGainsDb;
  final bool enableMbc;
  final bool prefersLossless;
  final SolsticeOutputRule solsticeRule;
  final bool monoMix;
  final bool autoPlayOnConnect;
  final SoundProfileMode mode;
  final BluetoothClassOverride bluetoothClass;

  bool get allowsBassSwap => solsticeRule == SolsticeOutputRule.beatLockBassSwap;
  bool get allowsSolsticeAnalysis =>
      solsticeRule != SolsticeOutputRule.smoothFadeOnly;

  Map<String, dynamic> toNativeMap() => <String, dynamic>{
    'bypass': bypass,
    'bandGainsDb': bandGainsDb
        .map((g) => g.clamp(-8.0, 8.0))
        .toList(growable: false),
    'enableMbc': enableMbc,
    'monoMix': monoMix,
  };
}

/// Pure deterministic resolver mapping `(output, override, autoEnabled)` to
/// the exact `DynamicsProcessing` curve, lossless hint, and Solstice rule.
EffectiveSoundProfile resolveEffectiveSoundProfile({
  required ConnectedAudioOutput output,
  required DeviceSoundProfileOverride deviceOverride,
  required bool autoSoundProfilesEnabled,
}) {
  final effectiveMode = autoSoundProfilesEnabled
      ? deviceOverride.mode
      : SoundProfileMode.pureDirect;
  final btClass = deviceOverride.bluetoothClass;

  final (
    String baseLabel,
    List<double> autoGains,
    bool autoBypass,
    bool autoMbc,
    bool prefersLossless,
    SolsticeOutputRule rule,
    String autoHint,
  ) = switch (output.outputType) {
    AudioOutputType.hearingAid => (
      'Hearing Aid',
      const <double>[-1.5, 0.0, 0.5, 2.5, 1.5],
      false,
      false,
      false,
      SolsticeOutputRule.smoothFadeOnly,
      'Voice clarity · Smooth Fade',
    ),
    AudioOutputType.usbDac => (
      'USB DAC',
      const <double>[0, 0, 0, 0, 0],
      true,
      false,
      true,
      SolsticeOutputRule.beatLockBassSwap,
      'Pure Direct · Lossless priority · Bass-Swap',
    ),
    AudioOutputType.wired => (
      'Wired',
      const <double>[0, 0, 0, 0, 0],
      true,
      false,
      true,
      SolsticeOutputRule.beatLockBassSwap,
      'Pure Direct · Lossless priority · Bass-Swap',
    ),
    AudioOutputType.bluetooth when btClass == BluetoothClassOverride.carSpeaker =>
      (
        'Car · Speaker',
        const <double>[2.5, 1.0, 0.0, 0.5, 0.5],
        false,
        true,
        false,
        SolsticeOutputRule.beatLockBassSwap,
        'Warm + road-noise boost · Bass-Swap',
      ),
    AudioOutputType.bluetooth => (
      'BT · Earbuds',
      const <double>[2.0, 0.8, 0.0, 0.5, 1.5],
      false,
      false,
      false,
      SolsticeOutputRule.beatLockBassSwap,
      'Subtle warmth · Opus default · Bass-Swap',
    ),
    AudioOutputType.speaker => (
      'Phone Speaker',
      const <double>[-3.0, 0.0, 1.5, 2.0, 0.5],
      false,
      false,
      false,
      SolsticeOutputRule.phaseMixOrFade,
      'Vocal presence · Phase Mix',
    ),
  };

  if (effectiveMode == SoundProfileMode.pureDirect) {
    return EffectiveSoundProfile(
      pillLabel:
          output.outputType == AudioOutputType.usbDac ||
              output.outputType == AudioOutputType.wired
          ? '$baseLabel · Direct'
          : '$baseLabel · Bypass',
      summaryLabel: 'Pure Direct bypass active',
      bypass: true,
      bandGainsDb: const <double>[0, 0, 0, 0, 0],
      enableMbc: false,
      prefersLossless: prefersLossless,
      solsticeRule: rule,
      monoMix: deviceOverride.monoMix,
      autoPlayOnConnect: deviceOverride.autoPlayOnConnect,
      mode: effectiveMode,
      bluetoothClass: btClass,
    );
  }

  if (effectiveMode == SoundProfileMode.customEq) {
    final clamped = List<double>.generate(
      5,
      (i) => i < deviceOverride.customBandGainsDb.length
          ? deviceOverride.customBandGainsDb[i].clamp(-8.0, 8.0)
          : 0.0,
      growable: false,
    );
    return EffectiveSoundProfile(
      pillLabel: '$baseLabel · EQ',
      summaryLabel: 'Custom 5-band EQ · ${autoHint.split('·').last.trim()}',
      bypass: false,
      bandGainsDb: clamped,
      enableMbc: false,
      prefersLossless: prefersLossless,
      solsticeRule: rule,
      monoMix: deviceOverride.monoMix,
      autoPlayOnConnect: deviceOverride.autoPlayOnConnect,
      mode: effectiveMode,
      bluetoothClass: btClass,
    );
  }

  return EffectiveSoundProfile(
    pillLabel:
        autoBypass &&
            (output.outputType == AudioOutputType.usbDac ||
                output.outputType == AudioOutputType.wired)
        ? '$baseLabel · Direct'
        : baseLabel,
    summaryLabel: autoHint,
    bypass: autoBypass,
    bandGainsDb: autoGains,
    enableMbc: autoMbc,
    prefersLossless: prefersLossless,
    solsticeRule: rule,
    monoMix: deviceOverride.monoMix,
    autoPlayOnConnect: deviceOverride.autoPlayOnConnect,
    mode: effectiveMode,
    bluetoothClass: btClass,
  );
}

@immutable
class AudioOutputProfileState {
  const AudioOutputProfileState({
    this.output = ConnectedAudioOutput.fallbackSpeaker,
    this.autoSoundProfilesEnabled = true,
    this.overridesByDeviceKey =
        const <String, DeviceSoundProfileOverride>{},
  });

  final ConnectedAudioOutput output;
  final bool autoSoundProfilesEnabled;
  final Map<String, DeviceSoundProfileOverride> overridesByDeviceKey;

  DeviceSoundProfileOverride get currentOverride =>
      overridesByDeviceKey[output.deviceKey] ??
      const DeviceSoundProfileOverride();

  EffectiveSoundProfile get effectiveProfile => resolveEffectiveSoundProfile(
    output: output,
    deviceOverride: currentOverride,
    autoSoundProfilesEnabled: autoSoundProfilesEnabled,
  );

  AudioOutputProfileState copyWith({
    ConnectedAudioOutput? output,
    bool? autoSoundProfilesEnabled,
    Map<String, DeviceSoundProfileOverride>? overridesByDeviceKey,
  }) {
    return AudioOutputProfileState(
      output: output ?? this.output,
      autoSoundProfilesEnabled:
          autoSoundProfilesEnabled ?? this.autoSoundProfilesEnabled,
      overridesByDeviceKey: overridesByDeviceKey ?? this.overridesByDeviceKey,
    );
  }
}

class AudioOutputProfileController
    extends StateNotifier<AudioOutputProfileState> {
  AudioOutputProfileController({
    this._onOutputConnected,
    Stream<ConnectedAudioOutput>? injectedOutputStream,
  }) : super(const AudioOutputProfileState()) {
    unawaited(_init(injectedOutputStream));
  }

  static const MethodChannel _methodChannel = MethodChannel(
    'com.melo.mobile/audio_output',
  );
  static const EventChannel _eventChannel = EventChannel(
    'com.melo.mobile/audio_output_events',
  );
  static const String _prefsAutoKey = 'melo_auto_sound_profiles_enabled';
  static const String _prefsOverridesKey = 'melo_output_profile_overrides_v1';

  final void Function(ConnectedAudioOutput, EffectiveSoundProfile)?
  _onOutputConnected;
  StreamSubscription<ConnectedAudioOutput>? _outputSub;
  String? _lastConnectedDeviceKey;

  Future<void> _init(Stream<ConnectedAudioOutput>? injected) async {
    await _loadPrefs();
    final stream = injected ?? _defaultOutputStream();
    if (stream != null) {
      _outputSub = stream.listen(
        _handleOutputChanged,
        onError: (_) {},
      );
    }
    if (!kIsWeb && Platform.isAndroid && injected == null) {
      try {
        final raw = await _methodChannel.invokeMapMethod<String, dynamic>(
          'getCurrentOutput',
        );
        if (raw != null && mounted) {
          _handleOutputChanged(ConnectedAudioOutput.fromMap(raw));
        }
      } catch (_) {}
    }
  }

  Stream<ConnectedAudioOutput>? _defaultOutputStream() {
    if (kIsWeb || !Platform.isAndroid) return null;
    return _eventChannel
        .receiveBroadcastStream()
        .where((e) => e is Map)
        .map((e) => ConnectedAudioOutput.fromMap(e as Map))
        .handleError((_) {});
  }

  Future<void> _loadPrefs() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final autoEnabled = prefs.getBool(_prefsAutoKey) ?? true;
      final rawJson = prefs.getString(_prefsOverridesKey);
      final map = <String, DeviceSoundProfileOverride>{};
      if (rawJson != null && rawJson.isNotEmpty) {
        final decoded = jsonDecode(rawJson);
        if (decoded is Map) {
          for (final entry in decoded.entries) {
            if (entry.value is Map<String, dynamic>) {
              map[entry.key.toString()] = DeviceSoundProfileOverride.fromJson(
                entry.value as Map<String, dynamic>,
              );
            }
          }
        }
      }
      if (!mounted) return;
      state = state.copyWith(
        autoSoundProfilesEnabled: autoEnabled,
        overridesByDeviceKey: map,
      );
      unawaited(syncNativeProfile());
    } catch (_) {}
  }

  Future<void> _persistOverrides() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(_prefsAutoKey, state.autoSoundProfilesEnabled);
      final encoded = <String, dynamic>{
        for (final entry in state.overridesByDeviceKey.entries)
          entry.key: entry.value.toJson(),
      };
      await prefs.setString(_prefsOverridesKey, jsonEncode(encoded));
    } catch (_) {}
  }

  void _handleOutputChanged(ConnectedAudioOutput next) {
    if (!mounted) return;
    final prevKey = _lastConnectedDeviceKey;
    _lastConnectedDeviceKey = next.deviceKey;
    state = state.copyWith(output: next);
    final effective = state.effectiveProfile;
    unawaited(syncNativeProfile());
    if (prevKey != null && prevKey != next.deviceKey) {
      _onOutputConnected?.call(next, effective);
    }
  }

  Future<void> setAutoSoundProfilesEnabled(bool enabled) async {
    state = state.copyWith(autoSoundProfilesEnabled: enabled);
    await _persistOverrides();
    await syncNativeProfile();
  }

  Future<void> updateCurrentOverride(
    DeviceSoundProfileOverride Function(DeviceSoundProfileOverride current)
    updater,
  ) async {
    final key = state.output.deviceKey;
    final nextMap = Map<String, DeviceSoundProfileOverride>.from(
      state.overridesByDeviceKey,
    );
    nextMap[key] = updater(state.currentOverride);
    state = state.copyWith(overridesByDeviceKey: nextMap);
    await _persistOverrides();
    await syncNativeProfile();
  }

  Future<void> attachAudioSession(int sessionId) async {
    if (kIsWeb || !Platform.isAndroid || sessionId <= 0) return;
    try {
      await _methodChannel.invokeMethod('attachAudioSession', <String, dynamic>{
        'sessionId': sessionId,
      });
      await syncNativeProfile();
    } catch (_) {}
  }

  Future<void> syncNativeProfile() async {
    if (kIsWeb || !Platform.isAndroid) return;
    try {
      await _methodChannel.invokeMethod(
        'applySoundProfile',
        state.effectiveProfile.toNativeMap(),
      );
    } catch (_) {}
  }

  @override
  void dispose() {
    unawaited(_outputSub?.cancel());
    super.dispose();
  }
}

final audioOutputProfileProvider =
    StateNotifierProvider<AudioOutputProfileController, AudioOutputProfileState>(
      (ref) => AudioOutputProfileController(),
    );

/// Compact monochrome pill displayed on the Now Playing screen showing the
/// active hearing source and sound mode (e.g., `BT · Earbuds`, `USB DAC · Direct`).
class AudioOutputProfilePill extends ConsumerWidget {
  const AudioOutputProfilePill({super.key});

  IconData _iconFor(AudioOutputType type) => switch (type) {
    AudioOutputType.hearingAid => Icons.hearing_rounded,
    AudioOutputType.usbDac => Icons.usb_rounded,
    AudioOutputType.wired => Icons.headphones_rounded,
    AudioOutputType.bluetooth => Icons.bluetooth_audio_rounded,
    AudioOutputType.speaker => Icons.volume_up_rounded,
  };

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final outputState = ref.watch(audioOutputProfileProvider);
    final profile = outputState.effectiveProfile;

    return InkWell(
      key: const Key('now_playing_output_profile_pill'),
      borderRadius: BorderRadius.circular(OledTokens.radiusPill),
      onTap: () {
        HapticFeedback.selectionClick();
        unawaited(showAudioOutputProfileSheet(context, ref));
      },
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3.5),
        decoration: BoxDecoration(
          color: OledTokens.obsidianSurface,
          borderRadius: BorderRadius.circular(OledTokens.radiusPill),
          border: Border.all(color: OledTheme.hairlineColor, width: 0.8),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              _iconFor(outputState.output.outputType),
              size: 12,
              color: Colors.white70,
            ),
            const SizedBox(width: 4),
            Text(
              profile.pillLabel,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                fontSize: 10.5,
                fontWeight: FontWeight.w600,
                color: Colors.white,
                letterSpacing: 0.15,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Clean monochrome bottom sheet allowing per-device `Auto | Pure Direct | Custom EQ`,
/// 5-band live EQ sliders, Bluetooth `Car / Speaker` tagging, `Auto-Play on Connect`,
/// and `Mono Balance` for Hearing Aids.
Future<void> showAudioOutputProfileSheet(
  BuildContext context,
  WidgetRef ref,
) {
  const bandLabels = ['60Hz', '230Hz', '910Hz', '3.6kHz', '12kHz'];
  return showModalBottomSheet<void>(
    context: context,
    useRootNavigator: true,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    builder: (sheetCtx) {
      return Consumer(
        builder: (_, sheetRef, _) {
          final st = sheetRef.watch(audioOutputProfileProvider);
          final ctrl = sheetRef.read(audioOutputProfileProvider.notifier);
          final override = st.currentOverride;
          final effective = st.effectiveProfile;

          return Container(
            decoration: const BoxDecoration(
              color: OledTokens.obsidianSurface,
              borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
              border: Border(
                top: BorderSide(color: OledTokens.hairlineBorder, width: 1),
              ),
            ),
            child: SafeArea(
              top: false,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 20),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Center(
                      child: Container(
                        width: 36,
                        height: 4,
                        margin: const EdgeInsets.only(bottom: 14),
                        decoration: BoxDecoration(
                          color: OledTokens.hairlineBorder,
                          borderRadius: BorderRadius.circular(
                            OledTokens.radiusPill,
                          ),
                        ),
                      ),
                    ),
                    Row(
                      children: [
                        const Icon(
                          Icons.headphones_rounded,
                          color: Colors.white,
                          size: 20,
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                st.output.deviceName,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: OledTokens.sectionHeader,
                              ),
                              Text(
                                effective.summaryLabel,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: OledTokens.microLabel,
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 14),
                    Row(
                      children: [
                        for (final m in SoundProfileMode.values) ...[
                          Expanded(
                            child: ChoiceChip(
                              label: Center(
                                child: Text(
                                  switch (m) {
                                    SoundProfileMode.auto => 'Auto',
                                    SoundProfileMode.pureDirect =>
                                      'Pure Direct',
                                    SoundProfileMode.customEq => 'Custom EQ',
                                  },
                                  maxLines: 1,
                                  style: TextStyle(
                                    fontSize: 11.5,
                                    fontWeight: FontWeight.w600,
                                    color: override.mode == m
                                        ? OledTokens.oledBlack
                                        : Colors.white,
                                  ),
                                ),
                              ),
                              selected: override.mode == m,
                              showCheckmark: false,
                              selectedColor: Colors.white,
                              backgroundColor: OledTokens.obsidianElevated,
                              side: BorderSide(
                                color: override.mode == m
                                    ? Colors.white
                                    : OledTheme.hairlineColor,
                              ),
                              onSelected: (_) {
                                HapticFeedback.selectionClick();
                                unawaited(
                                  ctrl.updateCurrentOverride(
                                    (c) => c.copyWith(mode: m),
                                  ),
                                );
                              },
                            ),
                          ),
                          if (m != SoundProfileMode.values.last)
                            const SizedBox(width: 8),
                        ],
                      ],
                    ),
                    if (override.mode == SoundProfileMode.customEq) ...[
                      const SizedBox(height: 12),
                      Row(
                        children: [
                          const Text('5-Band EQ', style: OledTokens.trackTitle),
                          const Spacer(),
                          TextButton(
                            onPressed: () => unawaited(
                              ctrl.updateCurrentOverride(
                                (c) => c.copyWith(
                                  customBandGainsDb: const [0, 0, 0, 0, 0],
                                ),
                              ),
                            ),
                            child: const Text('Reset'),
                          ),
                        ],
                      ),
                      for (var i = 0; i < 5; i++)
                        Row(
                          children: [
                            SizedBox(
                              width: 48,
                              child: Text(
                                bandLabels[i],
                                style: OledTokens.microLabel,
                              ),
                            ),
                            Expanded(
                              child: Slider(
                                value: override.customBandGainsDb[i].clamp(
                                  -8.0,
                                  8.0,
                                ),
                                min: -8.0,
                                max: 8.0,
                                activeColor: Colors.white,
                                inactiveColor: Colors.white24,
                                onChanged: (val) {
                                  final next = List<double>.from(
                                    override.customBandGainsDb,
                                  );
                                  next[i] = val;
                                  unawaited(
                                    ctrl.updateCurrentOverride(
                                      (c) => c.copyWith(customBandGainsDb: next),
                                    ),
                                  );
                                },
                              ),
                            ),
                            SizedBox(
                              width: 42,
                              child: Text(
                                '${override.customBandGainsDb[i] >= 0 ? '+' : ''}${override.customBandGainsDb[i].toStringAsFixed(1)}',
                                textAlign: TextAlign.right,
                                style: OledTokens.microLabel,
                              ),
                            ),
                          ],
                        ),
                    ],
                    if (st.output.isBluetooth &&
                        st.output.outputType == AudioOutputType.bluetooth) ...[
                      const Divider(height: 18, color: OledTokens.hairlineBorder),
                      SwitchListTile(
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        value: override.bluetoothClass ==
                            BluetoothClassOverride.carSpeaker,
                        activeThumbColor: OledTokens.oledBlack,
                        activeTrackColor: Colors.white,
                        title: const Text(
                          'Tag as Car / Speaker',
                          style: OledTokens.trackTitle,
                        ),
                        subtitle: const Text(
                          'Adds subtle road-noise balance and warm low end',
                          style: OledTokens.microLabel,
                        ),
                        onChanged: (car) => unawaited(
                          ctrl.updateCurrentOverride(
                            (c) => c.copyWith(
                              bluetoothClass: car
                                  ? BluetoothClassOverride.carSpeaker
                                  : BluetoothClassOverride.earbuds,
                            ),
                          ),
                        ),
                      ),
                      SwitchListTile(
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        value: override.autoPlayOnConnect,
                        activeThumbColor: OledTokens.oledBlack,
                        activeTrackColor: Colors.white,
                        title: const Text(
                          'Auto-Play on Connect',
                          style: OledTokens.trackTitle,
                        ),
                        subtitle: const Text(
                          'Resumes playback when connected outside a call',
                          style: OledTokens.microLabel,
                        ),
                        onChanged: (on) => unawaited(
                          ctrl.updateCurrentOverride(
                            (c) => c.copyWith(autoPlayOnConnect: on),
                          ),
                        ),
                      ),
                    ],
                    if (st.output.outputType == AudioOutputType.hearingAid) ...[
                      const Divider(height: 18, color: OledTokens.hairlineBorder),
                      SwitchListTile(
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        value: override.monoMix,
                        activeThumbColor: OledTokens.oledBlack,
                        activeTrackColor: Colors.white,
                        title: const Text(
                          'Mono Balance',
                          style: OledTokens.trackTitle,
                        ),
                        subtitle: const Text(
                          'Balances left and right audio cleanly',
                          style: OledTokens.microLabel,
                        ),
                        onChanged: (mono) => unawaited(
                          ctrl.updateCurrentOverride(
                            (c) => c.copyWith(monoMix: mono),
                          ),
                        ),
                      ),
                    ],
                    const Divider(height: 18, color: OledTokens.hairlineBorder),
                    SwitchListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      value: st.autoSoundProfilesEnabled,
                      activeThumbColor: OledTokens.oledBlack,
                      activeTrackColor: Colors.white,
                      title: const Text(
                        'Auto Sound Profiles',
                        style: OledTokens.trackTitle,
                      ),
                      subtitle: const Text(
                        'Switch audio balance automatically per output device',
                        style: OledTokens.microLabel,
                      ),
                      onChanged: (on) =>
                          unawaited(ctrl.setAutoSoundProfilesEnabled(on)),
                    ),
                  ],
                ),
              ),
            ),
          );
        },
      );
    },
  );
}
