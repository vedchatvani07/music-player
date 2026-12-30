import 'dart:async';
import 'dart:collection';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';

import '../../data/models/audio_telemetry_frame.dart';
import '../../data/models/track.dart';
import '../constants/app_constants.dart';

/// Verified claimed-vs-actual audio format snapshot used by UI codec badges
/// so Now Playing never renders a fake "LOSSLESS" / "FLAC" pill when playback
/// fell back to Opus or M4A.
@immutable
class StreamFormatVerification {
  const StreamFormatVerification({
    required this.actualFormat,
    required this.isVerifiedLossless,
    required this.wasDowngraded,
    required this.badgeLabel,
    this.claimedFormat,
    this.sampleRateHz,
    this.bitDepth,
  });

  final String actualFormat;
  final String? claimedFormat;
  final int? sampleRateHz;
  final int? bitDepth;
  final bool isVerifiedLossless;
  final bool wasDowngraded;
  final String badgeLabel;

  static StreamFormatVerification evaluate(ResolvedStream stream) {
    final safeFmt = stream.codecLabel.isEmpty ? 'AUDIO' : stream.codecLabel;
    final verifiedLossless = stream.isVerifiedLossless;
    final downgraded = stream.isFormatDowngraded;

    String label;
    if (stream.resolvedFromTier == 'tier2_download' &&
        stream.uri.contains('127.0.0.1')) {
      label = verifiedLossless ? 'OFFLINE • $safeFmt' : 'OFFLINE • SAVED';
    } else if (stream.isLocal) {
      label = '$safeFmt • LOCAL';
    } else if (verifiedLossless) {
      if (stream.bitDepth != null &&
          stream.bitDepth! > 16 &&
          stream.sampleRateHz != null &&
          stream.sampleRateHz! > 48000) {
        label = 'HI-RES • $safeFmt';
      } else {
        label = 'LOSSLESS • $safeFmt';
      }
    } else if (stream.bitrateKbps >= 160) {
      label = '$safeFmt • HQ';
    } else {
      label = 'STREAM • $safeFmt';
    }

    return StreamFormatVerification(
      actualFormat: safeFmt,
      claimedFormat: stream.claimedFormat?.trim().toUpperCase(),
      sampleRateHz: stream.sampleRateHz,
      bitDepth: stream.bitDepth,
      isVerifiedLossless: verifiedLossless,
      wasDowngraded: downgraded,
      badgeLabel: label,
    );
  }
}

/// Pure-Dart zero-overhead audio envelope telemetry (`0.0–1.0`) for AURØ Edge
/// Lighting, Living Cover, and animated lyrics.
///
/// Runs cleanly without attaching any native Android `Visualizer` or
/// audio-capture tap so `just_audio` / ExoPlayer outputs untouched hardware
/// audio with zero resampling or dynamic compression.
///
/// Updates [frameNotifier] (`ValueNotifier<AudioTelemetryFrame>`) directly for
/// zero-rebuild `CustomPainter` rendering and stops internal timers immediately
/// once playback pauses or the app moves to the background.
class AudioTelemetry {
  AudioTelemetry({
    Object? channel,
    Future<bool> Function()? hasRecordAudioPermission,
    this.tickInterval = const Duration(milliseconds: 33),
    this.lerpFactor = AppConstants.telemetrySmoothLerp,
  });

  final Duration tickInterval;
  final double lerpFactor;

  Duration get _tickInterval => tickInterval;
  double get _lerpFactor => lerpFactor;

  final StreamController<AudioTelemetryFrame> _controller =
      StreamController<AudioTelemetryFrame>.broadcast();

  /// Direct `Listenable` snapshot for `CustomPainter(repaint: ...)` and
  /// `ValueListenableBuilder` without Riverpod widget-tree rebuilds.
  final ValueNotifier<AudioTelemetryFrame> frameNotifier =
      ValueNotifier<AudioTelemetryFrame>(const AudioTelemetryFrame.zero());

  Timer? _tickTimer;

  bool _isPlaying = false;
  bool _isForegroundActive = true;
  bool _disposed = false;
  double _phaseSeconds = 0.0;

  double _rawBass = 0.0;
  double _rawHighs = 0.0;
  double _rawMid = 0.0;
  double _rawEnergy = 0.0;

  double _smoothBass = 0.0;
  double _smoothHighs = 0.0;
  double _smoothMid = 0.0;
  double _smoothEnergy = 0.0;

  double _prevRawBass = 0.0;
  double _prevRawHighs = 0.0;
  double _prevRawMid = 0.0;
  double _avgMidFlux = 0.0;
  double _smoothedVocalFlux = 0.0;
  double _beatPulse = 0.0;
  double _highBeatPulse = 0.0;
  double _smoothedTempoFactor = 0.85;

  final Queue<double> _recentTransientSeconds = Queue<double>();
  double _lastDrumTransientSec = -10.0;
  double _lastVocalTransientSec = -10.0;
  double _cadenceClockSec = 0.0;

  DateTime? _lastInjectedSampleAt;

  /// Broadcast stream of smoothed telemetry frames.
  Stream<AudioTelemetryFrame> get stream => _controller.stream;

  /// Direct `ValueListenable` emitting frames without rebuilding parent trees.
  ValueListenable<AudioTelemetryFrame> get frameListenable => frameNotifier;

  /// Whether the internal periodic emission timer is currently active.
  bool get isTimerRunning => _tickTimer != null;

  /// Latest smoothed telemetry snapshot.
  AudioTelemetryFrame get currentFrame => AudioTelemetryFrame(
        rawBass: _rawBass.clamp(0.0, 1.0),
        rawEnergy: _rawEnergy.clamp(0.0, 1.0),
        smoothBass: _smoothBass.clamp(0.0, 1.0),
        smoothEnergy: _smoothEnergy.clamp(0.0, 1.0),
        timestampMs: DateTime.now().millisecondsSinceEpoch,
        rawHighs: _rawHighs.clamp(0.0, 1.0),
        smoothHighs: _smoothHighs.clamp(0.0, 1.0),
        mid: _smoothMid.clamp(0.0, 1.0),
        vocalFlux: _smoothedVocalFlux.clamp(0.0, 1.0),
        beat: _beatPulse.clamp(0.0, 1.0),
        highBeat: _highBeatPulse.clamp(0.0, 1.0),
        tempoFactor: _smoothedTempoFactor.clamp(0.85, 4.2),
        isPlaying: _isPlaying && _isForegroundActive,
      );

  /// Updates app foreground state so backgrounding pauses telemetry cleanly.
  Future<void> setForegroundActive(bool active) async {
    if (_disposed || active == _isForegroundActive) return;
    _isForegroundActive = active;
    if (!active) {
      _resetToZeroAndStop();
    } else if (_isPlaying) {
      _ensureTickerRunning();
    }
  }

  /// Synchronizes telemetry envelope phase with playback state (`isPlaying` &
  /// track timeline position). Does NOT attach to any Android audio session.
  Future<void> updatePlaybackState({
    required bool isPlaying,
    int? audioSessionId,
    int? positionMs,
  }) async {
    if (_disposed) return;

    _isPlaying = isPlaying;
    if (positionMs != null && positionMs >= 0) {
      _phaseSeconds = positionMs / 1000.0;
    }

    if (_isPlaying && _isForegroundActive) {
      _ensureTickerRunning();
    } else {
      // Smooth decay to 0.0 when paused, stopping timer cleanly once settled.
      if (_smoothBass >= 0.005 ||
          _smoothEnergy >= 0.005 ||
          _smoothHighs >= 0.005) {
        _ensureTickerRunning();
      } else {
        _resetToZeroAndStop();
      }
    }
  }

  /// Feeds an explicit synthetic sample (`0.0–1.0`) for headless tests.
  void ingestRawSample({
    required double bass,
    required double energy,
    double highs = 0.0,
    double mid = 0.0,
  }) {
    if (_disposed) return;
    _rawBass = bass.clamp(0.0, 1.0);
    _rawHighs = highs.clamp(0.0, 1.0);
    _rawMid = mid.clamp(0.0, 1.0);
    _rawEnergy = energy.clamp(0.0, 1.0);
    _lastInjectedSampleAt = DateTime.now();
  }

  /// Advances exponential smoothing & transient tracking by one tick.
  AudioTelemetryFrame stepTick({Duration? elapsed}) {
    final dt = (elapsed ?? _tickInterval).inMilliseconds / 1000.0;
    _cadenceClockSec += dt;

    if (_isPlaying && _isForegroundActive) {
      _phaseSeconds += dt;
      final sampleStale = _lastInjectedSampleAt == null ||
          DateTime.now().difference(_lastInjectedSampleAt!) >
              const Duration(milliseconds: 250);
      if (sampleStale) {
        _computeEnvelopeSample(_phaseSeconds);
      }
    } else {
      _rawBass = 0.0;
      _rawHighs = 0.0;
      _rawMid = 0.0;
      _rawEnergy = 0.0;
    }

    _smoothBass += (_rawBass - _smoothBass) * _lerpFactor;
    _smoothHighs += (_rawHighs - _smoothHighs) * _lerpFactor;
    _smoothMid += (_rawMid - _smoothMid) * _lerpFactor;
    _smoothEnergy += (_rawEnergy - _smoothEnergy) * _lerpFactor;

    if (_isPlaying && _isForegroundActive) {
      final isSilentFrame = _rawEnergy < 0.008 &&
          _rawBass < 0.012 &&
          _rawHighs < 0.008;
      if (isSilentFrame) {
        _beatPulse *= 0.6;
        _highBeatPulse *= 0.6;
        _smoothedVocalFlux *= 0.6;
        _smoothedTempoFactor += (0.85 - _smoothedTempoFactor) * 0.045;
      } else {
        final rawMidFlux = math.max(0.0, _rawMid - _prevRawMid);
        _prevRawMid = _rawMid;
        _avgMidFlux += (rawMidFlux - _avgMidFlux) * 0.08;
        final scaledFlux = math.min(1.0, rawMidFlux * 6.5);
        _smoothedVocalFlux += (scaledFlux - _smoothedVocalFlux) *
            (scaledFlux > _smoothedVocalFlux ? 0.7 : 0.22);

        var hitDrum = false;
        final bassDiff = _rawBass - _prevRawBass;
        if (bassDiff > 0.04 && _rawBass > 0.13) {
          _beatPulse = math.min(
            1.0,
            math.max(_beatPulse, bassDiff * 2.9 + _rawBass * 0.35),
          );
          hitDrum = true;
        } else {
          _beatPulse *= 0.84;
        }

        final highDiff = _rawHighs - _prevRawHighs;
        if (highDiff > 0.03 && _rawHighs > 0.07) {
          _highBeatPulse = math.min(
            1.0,
            math.max(_highBeatPulse, highDiff * 3.4 + _rawHighs * 0.4),
          );
          hitDrum = true;
        } else {
          _highBeatPulse *= 0.82;
        }

        _prevRawBass = _rawBass;
        _prevRawHighs = _rawHighs;

        if (hitDrum && _cadenceClockSec - _lastDrumTransientSec >= 0.115) {
          _lastDrumTransientSec = _cadenceClockSec;
          _recentTransientSeconds.add(_cadenceClockSec);
        }
        final vocalThreshold = math.max(0.015, _avgMidFlux * 1.95);
        if (rawMidFlux > vocalThreshold &&
            _rawMid > 0.06 &&
            _cadenceClockSec - _lastVocalTransientSec >= 0.055) {
          _lastVocalTransientSec = _cadenceClockSec;
          _recentTransientSeconds.add(_cadenceClockSec);
        }

        final cutoff = _cadenceClockSec - 2.5;
        while (_recentTransientSeconds.isNotEmpty &&
            _recentTransientSeconds.first < cutoff) {
          _recentTransientSeconds.removeFirst();
        }

        final basePace = 0.85 + math.min(0.95, _smoothEnergy * 2.2);
        final transientsPerSec = _recentTransientSeconds.length / 2.5;
        final cadenceBurst = math.min(2.4, transientsPerSec * 0.26);
        final targetTempo =
            (basePace + cadenceBurst).clamp(0.85, 4.2).toDouble();
        final inertiaLerp = targetTempo > _smoothedTempoFactor ? 0.22 : 0.045;
        _smoothedTempoFactor +=
            (targetTempo - _smoothedTempoFactor) * inertiaLerp;
      }
    } else {
      _prevRawBass = 0.0;
      _prevRawHighs = 0.0;
      _prevRawMid = 0.0;
      _avgMidFlux = 0.0;
      _beatPulse *= 0.68;
      _highBeatPulse *= 0.68;
      _smoothedVocalFlux *= 0.68;
      _smoothedTempoFactor += (0.85 - _smoothedTempoFactor) * 0.045;
    }

    if (!_isPlaying &&
        _smoothBass < 0.005 &&
        _smoothEnergy < 0.005 &&
        _smoothHighs < 0.005) {
      _resetToZeroAndStop();
      return const AudioTelemetryFrame.zero();
    }

    final frame = AudioTelemetryFrame(
      rawBass: _rawBass.clamp(0.0, 1.0),
      rawEnergy: _rawEnergy.clamp(0.0, 1.0),
      smoothBass: _smoothBass.clamp(0.0, 1.0),
      smoothEnergy: _smoothEnergy.clamp(0.0, 1.0),
      timestampMs: DateTime.now().millisecondsSinceEpoch,
      rawHighs: _rawHighs.clamp(0.0, 1.0),
      smoothHighs: _smoothHighs.clamp(0.0, 1.0),
      mid: _smoothMid.clamp(0.0, 1.0),
      vocalFlux: _smoothedVocalFlux.clamp(0.0, 1.0),
      beat: _beatPulse.clamp(0.0, 1.0),
      highBeat: _highBeatPulse.clamp(0.0, 1.0),
      tempoFactor: _smoothedTempoFactor.clamp(0.85, 4.2),
      isPlaying: _isPlaying && _isForegroundActive,
    );
    frameNotifier.value = frame;
    if (!_controller.isClosed) {
      _controller.add(frame);
    }
    return frame;
  }

  void _ensureTickerRunning() {
    if (_tickTimer != null || _disposed) return;
    _tickTimer = Timer.periodic(_tickInterval, (_) {
      stepTick();
    });
  }

  void _computeEnvelopeSample(double t) {
    // Musical multi-harmonic envelope (~116 BPM kick + crisp offbeat hats + swell).
    final beat = 0.5 + 0.5 * math.sin(t * 2.0 * math.pi * 1.93);
    final hat = 0.5 + 0.5 * math.sin(t * 2.0 * math.pi * 3.86 + 1.15);
    final subPulse = 0.5 + 0.5 * math.sin(t * 2.0 * math.pi * 0.965 + 0.7);
    final swell = 0.5 + 0.5 * math.sin(t * 0.65);

    _rawBass = (0.18 + 0.44 * math.pow(beat, 2.2) + 0.14 * subPulse)
        .clamp(0.0, 1.0);
    _rawHighs = (0.12 + 0.36 * math.pow(hat, 3.0) + 0.12 * swell)
        .clamp(0.0, 1.0);
    _rawMid = (0.20 + 0.30 * swell + 0.18 * subPulse).clamp(0.0, 1.0);
    _rawEnergy = (0.26 + 0.28 * swell + 0.24 * beat).clamp(0.0, 1.0);
  }

  void _resetToZeroAndStop() {
    _tickTimer?.cancel();
    _tickTimer = null;
    _rawBass = 0.0;
    _rawHighs = 0.0;
    _rawMid = 0.0;
    _rawEnergy = 0.0;
    _smoothBass = 0.0;
    _smoothHighs = 0.0;
    _smoothMid = 0.0;
    _smoothEnergy = 0.0;
    _prevRawBass = 0.0;
    _prevRawHighs = 0.0;
    _prevRawMid = 0.0;
    _avgMidFlux = 0.0;
    _smoothedVocalFlux = 0.0;
    _beatPulse = 0.0;
    _highBeatPulse = 0.0;
    _smoothedTempoFactor = 0.85;
    _recentTransientSeconds.clear();
    frameNotifier.value = const AudioTelemetryFrame.zero();
    if (!_controller.isClosed) {
      _controller.add(const AudioTelemetryFrame.zero());
    }
  }

  /// Releases timers, streams, and value notifiers cleanly.
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    _tickTimer?.cancel();
    _tickTimer = null;
    frameNotifier.dispose();
    await _controller.close();
  }
}
