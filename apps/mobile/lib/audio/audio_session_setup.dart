import 'dart:async';

import 'package:audio_session/audio_session.dart';

/// Configures Android audio focus and handles playback interruptions and
/// noisy output disconnections (such as unplugging wired/Bluetooth audio).
class AudioSessionSetup {
  AudioSessionSetup({
    required this._isPlaying,
    required this._onPause,
    required this._onResume,
    required this._onVolumeChange,
    AudioSession? session,
  }) : _customSession = session;

  final bool Function() _isPlaying;
  final Future<void> Function() _onPause;
  final Future<void> Function() _onResume;
  final Future<void> Function(double volume) _onVolumeChange;
  final AudioSession? _customSession;

  StreamSubscription<AudioInterruptionEvent>? _interruptionSub;
  StreamSubscription<void>? _becomingNoisySub;
  bool _wasPlayingBeforeInterruption = false;
  bool _initialized = false;

  /// Configures the music session and attaches interruption + noisy listeners.
  Future<void> initialize() async {
    if (_initialized) return;
    final session = _customSession ?? await AudioSession.instance;
    await session.configure(const AudioSessionConfiguration.music());

    _interruptionSub = session.interruptionEventStream.listen((event) {
      unawaited(handleInterruption(event));
    });
    _becomingNoisySub = session.becomingNoisyEventStream.listen((_) {
      unawaited(handleBecomingNoisy());
    });
    _initialized = true;
  }

  /// Processes a single audio focus interruption transition.
  Future<void> handleInterruption(AudioInterruptionEvent event) async {
    if (event.begin) {
      switch (event.type) {
        case AudioInterruptionType.duck:
          await _onVolumeChange(0.25);
        case AudioInterruptionType.pause:
        case AudioInterruptionType.unknown:
          _wasPlayingBeforeInterruption = _isPlaying();
          await _onPause();
      }
      return;
    }

    switch (event.type) {
      case AudioInterruptionType.duck:
        await _onVolumeChange(1.0);
      case AudioInterruptionType.pause:
        final shouldResume = _wasPlayingBeforeInterruption;
        _wasPlayingBeforeInterruption = false;
        if (shouldResume) {
          await _onResume();
        }
      case AudioInterruptionType.unknown:
        // Permanent focus loss must never auto-resume playback.
        _wasPlayingBeforeInterruption = false;
    }
  }

  /// Pauses playback immediately when headphones or Bluetooth audio disconnect.
  Future<void> handleBecomingNoisy() async {
    _wasPlayingBeforeInterruption = false;
    await _onPause();
  }

  /// Cancels all active audio session stream subscriptions.
  Future<void> dispose() async {
    await _interruptionSub?.cancel();
    await _becomingNoisySub?.cancel();
    _interruptionSub = null;
    _becomingNoisySub = null;
    _initialized = false;
  }
}
