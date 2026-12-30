import 'dart:async';
import 'dart:io';

import 'package:audio_session/audio_session.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Configures Android audio focus (single owner for dual-deck players),
/// monitors cellular + VoIP call mode via [AudioCallStatePlugin], smoothly
/// ducks on notification/navigation prompts, and debounces transient
/// `becomingNoisy` Bluetooth codec blips.
class AudioSessionSetup {
  AudioSessionSetup({
    required this._isPlaying,
    required this._onPause,
    required this._onResume,
    required this._onVolumeChange,
    this._currentVolume,
    AudioSession? session,
    Stream<bool>? callStateStream,
    Future<bool> Function()? isCallActiveCheck,
    Future<bool> Function()? hasExternalAudioOutputCheck,
    this.noisyDebounce = const Duration(milliseconds: 300),
  }) : _customSession = session,
       _injectedCallStateStream = callStateStream,
       _injectedIsCallActiveCheck = isCallActiveCheck,
       _injectedHasExternalOutputCheck = hasExternalAudioOutputCheck;

  static const MethodChannel _callStateMethodChannel = MethodChannel(
    'com.melo.mobile/call_state',
  );
  static const EventChannel _callStateEventChannel = EventChannel(
    'com.melo.mobile/call_state_events',
  );

  final bool Function() _isPlaying;
  final Future<void> Function() _onPause;
  final Future<void> Function() _onResume;
  final Future<void> Function(double volume) _onVolumeChange;
  final double Function()? _currentVolume;
  final AudioSession? _customSession;
  final Stream<bool>? _injectedCallStateStream;
  final Future<bool> Function()? _injectedIsCallActiveCheck;
  final Future<bool> Function()? _injectedHasExternalOutputCheck;
  final Duration noisyDebounce;

  StreamSubscription<AudioInterruptionEvent>? _interruptionSub;
  StreamSubscription<void>? _becomingNoisySub;
  StreamSubscription<bool>? _callStateSub;
  Timer? _noisyDebounceTimer;
  AudioSession? _session;

  bool _initialized = false;
  bool _hasAudioFocus = false;
  bool _isCallOrCommunicationActive = false;
  bool _pausedByTransientInterruption = false;
  bool _isDucked = false;
  bool _userPausedDuringInterruption = false;
  double _volumeBeforeDuck = 1.0;

  bool get hasAudioFocus => _hasAudioFocus;
  bool get isCallOrCommunicationActive => _isCallOrCommunicationActive;
  bool get isDucked => _isDucked;
  bool get pausedByTransientInterruption => _pausedByTransientInterruption;

  /// Configures the music session and attaches focus, noisy, and call listeners.
  Future<void> initialize() async {
    if (_initialized) return;
    final session = _customSession ?? await AudioSession.instance;
    _session = session;
    await session.configure(const AudioSessionConfiguration.music());

    _interruptionSub = session.interruptionEventStream.listen((event) {
      unawaited(handleInterruption(event));
    });
    _becomingNoisySub = session.becomingNoisyEventStream.listen((_) {
      unawaited(handleBecomingNoisy());
    });

    final callStream =
        _injectedCallStateStream ?? _defaultCallStateStream();
    if (callStream != null) {
      _callStateSub = callStream.listen(
        (active) => unawaited(handleCallStateChanged(active)),
        onError: (_) {},
      );
    }

    _initialized = true;
  }

  Stream<bool>? _defaultCallStateStream() {
    if (kIsWeb || !Platform.isAndroid) return null;
    return _callStateEventChannel
        .receiveBroadcastStream()
        .map((event) => event == true)
        .handleError((_) {});
  }

  /// Queries live Android `AudioManager.mode` without needing `READ_PHONE_STATE`.
  Future<bool> checkCallActiveLive() async {
    try {
      if (_injectedIsCallActiveCheck != null) {
        final active = await _injectedIsCallActiveCheck();
        _isCallOrCommunicationActive = active;
        return active;
      }
      if (!kIsWeb && Platform.isAndroid) {
        final active = await _callStateMethodChannel
            .invokeMethod<bool>('isCallOrCommunicationActive')
            .timeout(const Duration(milliseconds: 250));
        if (active != null) {
          _isCallOrCommunicationActive = active;
          return active;
        }
      }
    } catch (_) {}
    return _isCallOrCommunicationActive;
  }

  Future<bool> _hasExternalAudioOutputLive() async {
    try {
      if (_injectedHasExternalOutputCheck != null) {
        return await _injectedHasExternalOutputCheck();
      }
      if (!kIsWeb && Platform.isAndroid) {
        final connected = await _callStateMethodChannel
            .invokeMethod<bool>('hasExternalAudioOutput')
            .timeout(const Duration(milliseconds: 250));
        return connected ?? false;
      }
    } catch (_) {}
    return false;
  }

  /// Gate called before starting or resuming any deck or transition handoff.
  /// Returns `false` if a cellular/VoIP call is active or focus is denied.
  Future<bool> ensureCanStartPlayback() async {
    final inCall = await checkCallActiveLive();
    if (inCall) {
      _hasAudioFocus = false;
      return false;
    }
    final granted = await setActive(true);
    _hasAudioFocus = granted;
    return granted;
  }

  void markUserPaused() {
    _userPausedDuringInterruption = true;
    _pausedByTransientInterruption = false;
    _noisyDebounceTimer?.cancel();
    _noisyDebounceTimer = null;
  }

  void markUserPlayed() {
    _userPausedDuringInterruption = false;
  }

  /// Processes call/VoIP communication state changes (`MODE_IN_CALL`,
  /// `MODE_IN_COMMUNICATION`, `MODE_RINGTONE`, `MODE_CALL_SCREENING`).
  Future<void> handleCallStateChanged(bool callActive) async {
    final prev = _isCallOrCommunicationActive;
    _isCallOrCommunicationActive = callActive;
    if (callActive) {
      _hasAudioFocus = false;
      _noisyDebounceTimer?.cancel();
      _noisyDebounceTimer = null;
      if (_isPlaying() || _pausedByTransientInterruption) {
        _pausedByTransientInterruption = true;
        await _onPause();
      } else if (!prev) {
        await _onPause();
      }
      return;
    }

    if (prev &&
        _pausedByTransientInterruption &&
        !_userPausedDuringInterruption) {
      final canResume = await ensureCanStartPlayback();
      if (canResume) {
        _pausedByTransientInterruption = false;
        await _onResume();
      }
    }
  }

  /// Processes a single audio focus interruption transition deterministically.
  Future<void> handleInterruption(AudioInterruptionEvent event) async {
    if (event.begin) {
      switch (event.type) {
        case AudioInterruptionType.duck:
          if (!_isDucked) {
            final base = _currentVolume?.call() ?? 1.0;
            _volumeBeforeDuck = base <= 0.0 ? 1.0 : base;
            _isDucked = true;
          }
          await _onVolumeChange((_volumeBeforeDuck * 0.25).clamp(0.0, 1.0));
        case AudioInterruptionType.pause:
          _hasAudioFocus = false;
          _noisyDebounceTimer?.cancel();
          _noisyDebounceTimer = null;
          if (_isPlaying()) {
            _pausedByTransientInterruption = true;
          }
          await _onPause();
        case AudioInterruptionType.unknown:
          _hasAudioFocus = false;
          _noisyDebounceTimer?.cancel();
          _noisyDebounceTimer = null;
          // Permanent focus loss must never auto-resume playback.
          _pausedByTransientInterruption = false;
          await _onPause();
      }
      return;
    }

    switch (event.type) {
      case AudioInterruptionType.duck:
        if (_isDucked) {
          _isDucked = false;
          await _onVolumeChange(_volumeBeforeDuck.clamp(0.0, 1.0));
        }
      case AudioInterruptionType.pause:
        final shouldResume =
            _pausedByTransientInterruption &&
            !_userPausedDuringInterruption &&
            !_isCallOrCommunicationActive;
        if (shouldResume) {
          final canResume = await ensureCanStartPlayback();
          if (canResume && !_isCallOrCommunicationActive) {
            _pausedByTransientInterruption = false;
            await _onResume();
          }
        } else if (!_isCallOrCommunicationActive) {
          _pausedByTransientInterruption = false;
        }
      case AudioInterruptionType.unknown:
        _pausedByTransientInterruption = false;
    }
  }

  /// Explicitly activates or deactivates the platform audio session.
  /// Returns `true` when focus activation succeeds (or when no session exists
  /// in headless test environments).
  Future<bool> setActive(bool active) async {
    try {
      final session = _session ?? _customSession;
      if (session != null) {
        final ok = await session.setActive(active);
        _hasAudioFocus = active && ok;
        return ok;
      }
      _hasAudioFocus = active;
      return true;
    } catch (_) {
      return !active;
    }
  }

  /// Debounces `becomingNoisy` by `300ms` so brief Bluetooth A2DP/BLE codec
  /// renegotiation blips never trigger false random pauses.
  Future<void> handleBecomingNoisy() async {
    _noisyDebounceTimer?.cancel();
    if (noisyDebounce <= Duration.zero) {
      await _finishBecomingNoisyCheck();
      return;
    }
    _noisyDebounceTimer = Timer(noisyDebounce, () {
      _noisyDebounceTimer = null;
      unawaited(_finishBecomingNoisyCheck());
    });
  }

  Future<void> _finishBecomingNoisyCheck() async {
    final stillConnected = await _hasExternalAudioOutputLive();
    if (stillConnected) {
      return;
    }
    _pausedByTransientInterruption = false;
    await _onPause();
  }

  /// Cancels all active audio session and call-state stream subscriptions.
  Future<void> dispose() async {
    _noisyDebounceTimer?.cancel();
    _noisyDebounceTimer = null;
    await _interruptionSub?.cancel();
    await _becomingNoisySub?.cancel();
    await _callStateSub?.cancel();
    _interruptionSub = null;
    _becomingNoisySub = null;
    _callStateSub = null;
    _initialized = false;
  }
}
