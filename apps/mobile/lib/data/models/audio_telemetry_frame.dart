import 'package:flutter/foundation.dart';

/// Audio reactivity telemetry frame consumed by AURØ and Living Cover renderers.
@immutable
class AudioTelemetryFrame {
  const AudioTelemetryFrame({
    required this.rawBass,
    required this.rawEnergy,
    required this.smoothBass,
    required this.smoothEnergy,
    required this.timestampMs,
    this.rawHighs = 0.0,
    this.smoothHighs = 0.0,
    this.mid = 0.0,
    this.vocalFlux = 0.0,
    this.beat = 0.0,
    this.highBeat = 0.0,
    this.tempoFactor = 0.85,
    this.isPlaying = false,
  });

  const AudioTelemetryFrame.zero()
    : rawBass = 0.0,
      rawEnergy = 0.0,
      smoothBass = 0.0,
      smoothEnergy = 0.0,
      timestampMs = 0,
      rawHighs = 0.0,
      smoothHighs = 0.0,
      mid = 0.0,
      vocalFlux = 0.0,
      beat = 0.0,
      highBeat = 0.0,
      tempoFactor = 0.85,
      isPlaying = false;

  final double rawBass;
  final double rawEnergy;
  final double smoothBass;
  final double smoothEnergy;
  final int timestampMs;
  final double rawHighs;
  final double smoothHighs;
  final double mid;
  final double vocalFlux;
  final double beat;
  final double highBeat;
  final double tempoFactor;
  final bool isPlaying;

  AudioTelemetryFrame copyWith({
    double? rawBass,
    double? rawEnergy,
    double? smoothBass,
    double? smoothEnergy,
    int? timestampMs,
    double? rawHighs,
    double? smoothHighs,
    double? mid,
    double? vocalFlux,
    double? beat,
    double? highBeat,
    double? tempoFactor,
    bool? isPlaying,
  }) {
    return AudioTelemetryFrame(
      rawBass: rawBass ?? this.rawBass,
      rawEnergy: rawEnergy ?? this.rawEnergy,
      smoothBass: smoothBass ?? this.smoothBass,
      smoothEnergy: smoothEnergy ?? this.smoothEnergy,
      timestampMs: timestampMs ?? this.timestampMs,
      rawHighs: rawHighs ?? this.rawHighs,
      smoothHighs: smoothHighs ?? this.smoothHighs,
      mid: mid ?? this.mid,
      vocalFlux: vocalFlux ?? this.vocalFlux,
      beat: beat ?? this.beat,
      highBeat: highBeat ?? this.highBeat,
      tempoFactor: tempoFactor ?? this.tempoFactor,
      isPlaying: isPlaying ?? this.isPlaying,
    );
  }
}
