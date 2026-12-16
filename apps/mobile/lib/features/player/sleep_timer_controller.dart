import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

enum SleepTimerMode { duration, endOfTrack }

@immutable
class SleepTimerState {
  const SleepTimerState({
    this.isActive = false,
    this.mode,
    this.totalSeconds = 0,
    this.remainingSeconds = 0,
    this.isFadingOut = false,
  });

  final bool isActive;
  final SleepTimerMode? mode;
  final int totalSeconds;
  final int remainingSeconds;
  final bool isFadingOut;

  double get fillFraction {
    if (!isActive || totalSeconds <= 0) return 0.0;
    return (remainingSeconds / totalSeconds).clamp(0.0, 1.0);
  }

  String get formattedCountdown {
    final secs = remainingSeconds < 0 ? 0 : remainingSeconds;
    final mins = secs ~/ 60;
    final rem = secs % 60;
    return '$mins:${rem.toString().padLeft(2, '0')}';
  }

  SleepTimerState copyWith({
    bool? isActive,
    SleepTimerMode? mode,
    bool clearMode = false,
    int? totalSeconds,
    int? remainingSeconds,
    bool? isFadingOut,
  }) {
    return SleepTimerState(
      isActive: isActive ?? this.isActive,
      mode: clearMode ? null : (mode ?? this.mode),
      totalSeconds: totalSeconds ?? this.totalSeconds,
      remainingSeconds: remainingSeconds ?? this.remainingSeconds,
      isFadingOut: isFadingOut ?? this.isFadingOut,
    );
  }
}

/// Manages sleep timer countdowns (`15/30/45/60 min` + `End of Track`) with
/// a smooth 5-second fade-out from `1.0` -> `0.0` before pausing playback and
/// restoring the original volume.
class SleepTimerController extends StateNotifier<SleepTimerState> {
  SleepTimerController({
    required this._onPausePlayback,
    required this._onSetVolume,
    this._onReadVolume,
    this.fadeOutSeconds = 5,
    this.tickInterval = const Duration(seconds: 1),
    DateTime Function()? clock,
    Stream<SleepTimerState>? externalStateStream,
    this.onStartDuration,
    this.onStartEndOfTrack,
    this.onAddMinutes,
    this.onCancel,
  }) : _clock = clock ?? DateTime.now,
       super(const SleepTimerState()) {
    if (externalStateStream != null) {
      _externalSub = externalStateStream.listen((next) {
        if (mounted) {
          state = next;
        }
      });
    }
  }

  final Future<void> Function() _onPausePlayback;
  final Future<void> Function(double volume) _onSetVolume;
  final double Function()? _onReadVolume;
  final int fadeOutSeconds;
  final Duration tickInterval;
  final DateTime Function() _clock;
  final void Function(int minutes)? onStartDuration;
  final void Function(int remainingTrackSeconds)? onStartEndOfTrack;
  final void Function(int minutes)? onAddMinutes;
  final Future<void> Function()? onCancel;

  StreamSubscription<SleepTimerState>? _externalSub;
  Timer? _timer;
  DateTime? _targetTime;
  double _originalVolume = 1.0;

  void startDuration(int minutes) {
    final clampedMins = minutes.clamp(1, 180);
    if (onStartDuration != null) {
      onStartDuration!(clampedMins);
      return;
    }
    final total = clampedMins * 60;
    _timer?.cancel();
    _targetTime = _clock().add(Duration(seconds: total));
    final readVol = _onReadVolume?.call() ?? 1.0;
    _originalVolume = readVol > 0 ? readVol : 1.0;
    state = SleepTimerState(
      isActive: true,
      mode: SleepTimerMode.duration,
      totalSeconds: total,
      remainingSeconds: total,
      isFadingOut: total <= fadeOutSeconds,
    );
    _timer = Timer.periodic(tickInterval, (_) => unawaited(stepSecond()));
  }

  void startEndOfTrack({required int remainingTrackSeconds}) {
    final safeTotal = remainingTrackSeconds > 0 ? remainingTrackSeconds : 1;
    if (onStartEndOfTrack != null) {
      onStartEndOfTrack!(safeTotal);
      return;
    }
    _timer?.cancel();
    _targetTime = _clock().add(Duration(seconds: safeTotal));
    final readVol = _onReadVolume?.call() ?? 1.0;
    _originalVolume = readVol > 0 ? readVol : 1.0;
    state = SleepTimerState(
      isActive: true,
      mode: SleepTimerMode.endOfTrack,
      totalSeconds: safeTotal,
      remainingSeconds: safeTotal,
      isFadingOut: false,
    );
    _timer = Timer.periodic(tickInterval, (_) => unawaited(stepSecond()));
  }

  void addMinutes(int minutes) {
    if (onAddMinutes != null) {
      onAddMinutes!(minutes);
      return;
    }
    if (!state.isActive) {
      startDuration(minutes);
      return;
    }
    final extra = minutes * 60;
    _targetTime = (_targetTime ?? _clock()).add(Duration(seconds: extra));
    final nextRem = state.remainingSeconds + extra;
    final nextTotal = state.totalSeconds + extra;
    final stillFading =
        state.mode == SleepTimerMode.duration && nextRem <= fadeOutSeconds;
    if (!stillFading && state.isFadingOut) {
      unawaited(_onSetVolume(_originalVolume));
    }
    state = state.copyWith(
      remainingSeconds: nextRem,
      totalSeconds: nextTotal,
      isFadingOut: stillFading,
    );
  }

  Future<void> cancel() async {
    if (onCancel != null) {
      await onCancel!();
      return;
    }
    _timer?.cancel();
    _timer = null;
    _targetTime = null;
    if (state.isFadingOut) {
      await _onSetVolume(_originalVolume);
    }
    state = const SleepTimerState();
  }

  /// Exposed for deterministic unit tests and internal periodic ticks.
  Future<void> stepSecond() async {
    if (!state.isActive) {
      _timer?.cancel();
      _timer = null;
      return;
    }

    if (state.mode == SleepTimerMode.endOfTrack) {
      final next = (state.remainingSeconds - 1).clamp(0, 1 << 30);
      state = state.copyWith(remainingSeconds: next);
      return;
    }

    final nextRemaining = _targetTime != null
        ? math.min(
            state.remainingSeconds - 1,
            (_targetTime!.difference(_clock()).inMilliseconds / 1000.0).ceil(),
          )
        : state.remainingSeconds - 1;
    if (nextRemaining <= 0) {
      _timer?.cancel();
      _timer = null;
      _targetTime = null;
      await _onSetVolume(0.0);
      await _onPausePlayback();
      await _onSetVolume(_originalVolume);
      state = const SleepTimerState();
      return;
    }

    if (nextRemaining <= fadeOutSeconds && fadeOutSeconds > 0) {
      final ratio = (nextRemaining / fadeOutSeconds).clamp(0.0, 1.0);
      final targetVol = (_originalVolume * ratio).clamp(0.0, 1.0);
      await _onSetVolume(targetVol);
      state = state.copyWith(
        remainingSeconds: nextRemaining,
        isFadingOut: true,
      );
    } else {
      state = state.copyWith(
        remainingSeconds: nextRemaining,
        isFadingOut: false,
      );
    }
  }

  /// Called by `MeloAudioHandler` when the active track naturally finishes.
  /// Returns `true` if `End of Track` intercepted completion and paused playback.
  Future<bool> handleNaturalTrackEnd() async {
    if (!state.isActive || state.mode != SleepTimerMode.endOfTrack) {
      return false;
    }
    _timer?.cancel();
    _timer = null;
    _targetTime = null;
    await _onPausePlayback();
    await _onSetVolume(_originalVolume);
    state = const SleepTimerState();
    return true;
  }

  @override
  void dispose() {
    _externalSub?.cancel();
    _timer?.cancel();
    _timer = null;
    super.dispose();
  }
}
