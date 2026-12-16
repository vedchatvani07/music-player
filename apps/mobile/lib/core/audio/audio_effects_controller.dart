import 'dart:async';
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/db/daos/settings_dao.dart';
import '../constants/app_constants.dart';
import 'osmosis_transition_engine.dart';

/// Consumer-friendly Equalizer presets tailored for mobile listening.
enum EqPreset {
  flat('Flat', [0.0, 0.0, 0.0, 0.0, 0.0]),
  bassBoost('Bass Boost', [5.5, 3.5, 0.0, -0.5, 0.5]),
  vocalClarity('Vocal Clarity', [-1.5, 0.5, 4.0, 3.5, 1.5]),
  lateNight('Late Night', [2.5, 1.5, 1.0, 2.0, 1.0]),
  custom('Custom', [0.0, 0.0, 0.0, 0.0, 0.0]);

  const EqPreset(this.label, this.defaultGainsDb);

  final String label;
  final List<double> defaultGainsDb;

  static EqPreset fromStorage(String? raw) {
    final clean = raw?.trim().toLowerCase();
    for (final p in EqPreset.values) {
      if (p.name.toLowerCase() == clean) return p;
    }
    return EqPreset.flat;
  }
}

/// Immutable Equalizer + Loudness Enhancer + Playback Speed state.
class AudioEffectsState {
  const AudioEffectsState({
    this.eqEnabled = false,
    this.preset = EqPreset.flat,
    this.bandGainsDb = const [0.0, 0.0, 0.0, 0.0, 0.0],
    this.bandCenterHz = const [60.0, 230.0, 910.0, 3600.0, 14000.0],
    this.loudnessEnabled = false,
    this.loudnessTargetGainDb = 4.0,
    this.playbackSpeed = 1.0,
  });

  final bool eqEnabled;
  final EqPreset preset;
  final List<double> bandGainsDb;
  final List<double> bandCenterHz;
  final bool loudnessEnabled;
  final double loudnessTargetGainDb;
  final double playbackSpeed;

  static const List<double> speedOptions = [
    0.75,
    0.9,
    1.0,
    1.1,
    1.25,
    1.5,
  ];

  AudioEffectsState copyWith({
    bool? eqEnabled,
    EqPreset? preset,
    List<double>? bandGainsDb,
    List<double>? bandCenterHz,
    bool? loudnessEnabled,
    double? loudnessTargetGainDb,
    double? playbackSpeed,
  }) {
    return AudioEffectsState(
      eqEnabled: eqEnabled ?? this.eqEnabled,
      preset: preset ?? this.preset,
      bandGainsDb: bandGainsDb ?? this.bandGainsDb,
      bandCenterHz: bandCenterHz ?? this.bandCenterHz,
      loudnessEnabled: loudnessEnabled ?? this.loudnessEnabled,
      loudnessTargetGainDb: loudnessTargetGainDb ?? this.loudnessTargetGainDb,
      playbackSpeed: (playbackSpeed ?? this.playbackSpeed).clamp(0.5, 2.0),
    );
  }
}

/// Callback invoked whenever transition settings change.
typedef OnTransitionChanged = Future<void> Function(TransitionPreferences prefs);

/// Callback invoked whenever EQ, loudness, or speed changes.
typedef OnEffectsChanged = Future<void> Function(AudioEffectsState state);

/// Persists 3-mode transition preferences in Drift `SettingsDao`.
class TransitionController extends StateNotifier<TransitionPreferences> {
  TransitionController(this._settingsDao, {this.onChanged})
      : super(const TransitionPreferences()) {
    unawaited(_loadSaved());
  }

  final SettingsDao _settingsDao;
  final OnTransitionChanged? onChanged;
  bool _userChanged = false;

  Future<void> _loadSaved() async {
    try {
      final rawMode = await _settingsDao.getSetting(
        AppConstants.settingTransitionMode,
      );
      final savedSec = await _settingsDao.getIntSetting(
        AppConstants.settingTimedCrossfadeSeconds,
        defaultValue: 5,
      );
      if (_userChanged || !mounted) return;
      final loaded = TransitionPreferences(
        mode: TransitionMode.fromStorage(rawMode),
        timedSeconds: savedSec.clamp(1, 15),
      );
      state = loaded;
      await onChanged?.call(loaded);
    } catch (_) {}
  }

  Future<void> setMode(TransitionMode mode) async {
    await update(state.copyWith(mode: mode));
  }

  Future<void> setTimedSeconds(int seconds) async {
    await update(
      state.copyWith(
        mode: TransitionMode.timed,
        timedSeconds: seconds.clamp(1, 15),
      ),
    );
  }

  Future<void> update(TransitionPreferences next) async {
    _userChanged = true;
    final clamped = next.copyWith();
    state = clamped;
    try {
      await _settingsDao.setSetting(
        AppConstants.settingTransitionMode,
        clamped.mode.name,
      );
      await _settingsDao.setIntSetting(
        AppConstants.settingTimedCrossfadeSeconds,
        clamped.clampedTimedSeconds,
      );
    } catch (_) {}
    await onChanged?.call(clamped);
  }
}

/// Persists Android Equalizer bands, Loudness Enhancer, and Playback Speed.
class AudioEffectsController extends StateNotifier<AudioEffectsState> {
  AudioEffectsController(this._settingsDao, {this.onChanged})
      : super(const AudioEffectsState()) {
    unawaited(_loadSaved());
  }

  final SettingsDao _settingsDao;
  final OnEffectsChanged? onChanged;
  bool _userChanged = false;

  Future<void> _loadSaved() async {
    try {
      final eqEnabled = await _settingsDao.getBoolSetting(
        AppConstants.settingEqEnabled,
        defaultValue: false,
      );
      final rawPreset = await _settingsDao.getSetting(
        AppConstants.settingEqPreset,
      );
      final rawBands = await _settingsDao.getSetting(
        AppConstants.settingEqBands,
      );
      final loudnessEnabled = await _settingsDao.getBoolSetting(
        AppConstants.settingLoudnessEnhancerEnabled,
        defaultValue: false,
      );
      final rawSpeed = await _settingsDao.getSetting(
        AppConstants.settingPlaybackSpeed,
      );

      if (_userChanged || !mounted) return;

      final preset = EqPreset.fromStorage(rawPreset);
      var bands = List<double>.from(preset.defaultGainsDb);
      if (rawBands != null && rawBands.trim().isNotEmpty) {
        try {
          final decoded = jsonDecode(rawBands);
          if (decoded is List && decoded.isNotEmpty) {
            bands = decoded
                .map((e) => (e is num ? e.toDouble() : 0.0).clamp(-12.0, 12.0))
                .toList(growable: false);
          }
        } catch (_) {}
      }
      final speed = (double.tryParse(rawSpeed ?? '') ?? 1.0).clamp(0.5, 2.0);

      final loaded = state.copyWith(
        eqEnabled: eqEnabled,
        preset: preset,
        bandGainsDb: List<double>.unmodifiable(bands),
        loudnessEnabled: loudnessEnabled,
        playbackSpeed: speed,
      );
      state = loaded;
      await onChanged?.call(loaded);
    } catch (_) {}
  }

  void updateCenterFrequencies(List<double> freqsHz) {
    if (freqsHz.isEmpty || !mounted) return;
    final currentBands = List<double>.from(state.bandGainsDb);
    while (currentBands.length < freqsHz.length) {
      currentBands.add(0.0);
    }
    state = state.copyWith(
      bandCenterHz: List<double>.unmodifiable(freqsHz),
      bandGainsDb: List<double>.unmodifiable(
        currentBands.take(freqsHz.length),
      ),
    );
  }

  Future<void> setEqEnabled(bool enabled) async {
    await _applyAndPersist(state.copyWith(eqEnabled: enabled));
  }

  Future<void> selectPreset(EqPreset preset) async {
    final targetCount = state.bandCenterHz.length;
    final source = preset.defaultGainsDb;
    final resized = List<double>.generate(
      targetCount,
      (i) => i < source.length ? source[i] : source.last,
      growable: false,
    );
    await _applyAndPersist(
      state.copyWith(
        eqEnabled: preset != EqPreset.flat ? true : state.eqEnabled,
        preset: preset,
        bandGainsDb: List<double>.unmodifiable(resized),
      ),
    );
  }

  Future<void> setBandGain(int index, double gainDb) async {
    if (index < 0 || index >= state.bandGainsDb.length) return;
    final next = List<double>.from(state.bandGainsDb);
    next[index] = gainDb.clamp(-12.0, 12.0);
    await _applyAndPersist(
      state.copyWith(
        eqEnabled: true,
        preset: EqPreset.custom,
        bandGainsDb: List<double>.unmodifiable(next),
      ),
    );
  }

  Future<void> setLoudnessEnabled(bool enabled) async {
    await _applyAndPersist(state.copyWith(loudnessEnabled: enabled));
  }

  Future<void> setPlaybackSpeed(double speed) async {
    await _applyAndPersist(
      state.copyWith(playbackSpeed: speed.clamp(0.5, 2.0)),
    );
  }

  Future<void> _applyAndPersist(AudioEffectsState next) async {
    _userChanged = true;
    state = next;
    try {
      await _settingsDao.setBoolSetting(
        AppConstants.settingEqEnabled,
        next.eqEnabled,
      );
      await _settingsDao.setSetting(
        AppConstants.settingEqPreset,
        next.preset.name,
      );
      await _settingsDao.setSetting(
        AppConstants.settingEqBands,
        jsonEncode(next.bandGainsDb),
      );
      await _settingsDao.setBoolSetting(
        AppConstants.settingLoudnessEnhancerEnabled,
        next.loudnessEnabled,
      );
      await _settingsDao.setSetting(
        AppConstants.settingPlaybackSpeed,
        next.playbackSpeed.toStringAsFixed(2),
      );
    } catch (_) {}
    await onChanged?.call(next);
  }
}
