import 'dart:isolate';
import 'dart:math' as math;

import '../../data/models/track.dart';

/// Playback transition mode between consecutive tracks.
enum TransitionMode {
  off,
  timed,
  osmosis,
  solstice;

  static TransitionMode fromStorage(String? raw) {
    return switch (raw?.trim().toLowerCase()) {
      'off' => TransitionMode.off,
      'timed' => TransitionMode.timed,
      'osmosis' => TransitionMode.osmosis,
      'solstice' => TransitionMode.solstice,
      _ => TransitionMode.osmosis,
    };
  }

  String get shortLabel => switch (this) {
        TransitionMode.off => 'Off',
        TransitionMode.timed => 'Crossfade',
        TransitionMode.osmosis => 'Osmosis',
        TransitionMode.solstice => 'Solstice',
      };

  String get title => switch (this) {
        TransitionMode.off => 'Off (Gapless)',
        TransitionMode.timed => 'Timed Crossfade',
        TransitionMode.osmosis => 'Intelligent Osmosis',
        TransitionMode.solstice => 'Solstice',
      };

  String get subtitle => switch (this) {
        TransitionMode.off => 'Clean instant track change with zero overlap',
        TransitionMode.timed => 'Fixed overlap fade between tracks',
        TransitionMode.osmosis =>
          'Beat-matched, vocal-aware transitions that fall back to gapless when needed',
        TransitionMode.solstice => 'Beat & vocal-aware mixing.',
      };
}

/// Persisted transition settings shown on the Now Playing selector pill & sheet.
class TransitionPreferences {
  const TransitionPreferences({
    this.mode = TransitionMode.osmosis,
    this.timedSeconds = 5,
  });

  final TransitionMode mode;
  final int timedSeconds;

  int get clampedTimedSeconds => timedSeconds.clamp(1, 15);

  String get pillLabel => switch (mode) {
        TransitionMode.off => 'Transitions • Off',
        TransitionMode.timed => 'Crossfade • ${clampedTimedSeconds}s',
        TransitionMode.osmosis => 'Osmosis • Auto',
        TransitionMode.solstice => 'Solstice • Auto',
      };

  TransitionPreferences copyWith({
    TransitionMode? mode,
    int? timedSeconds,
  }) {
    return TransitionPreferences(
      mode: mode ?? this.mode,
      timedSeconds: (timedSeconds ?? this.timedSeconds).clamp(1, 15),
    );
  }
}

/// Lightweight per-track acoustic payload analyzed inside [Isolate.run].
class OsmosisTrackMetrics {
  const OsmosisTrackMetrics({
    required this.trackId,
    required this.durationMs,
    this.album,
    this.pcmSamples,
    this.pcmSampleRate = 22050,
    this.onsetEnvelope,
    this.envelopeHz = 50.0,
    this.bpmHint,
    this.downbeatOffsetMs,
    this.vocalEnergyRatio,
    this.trailingSilenceMs = 0,
  });

  final String trackId;
  final int durationMs;
  final String? album;
  final List<double>? pcmSamples;
  final int pcmSampleRate;
  final List<double>? onsetEnvelope;
  final double envelopeHz;
  final double? bpmHint;
  final int? downbeatOffsetMs;
  final double? vocalEnergyRatio;
  final int trailingSilenceMs;
}

/// Input packet passed cleanly across isolate boundaries.
class OsmosisAnalysisInput {
  const OsmosisAnalysisInput({
    required this.trackA,
    required this.trackB,
    required this.mode,
    this.timedCrossfadeSeconds = 5,
    this.sameAlbumConsecutive = false,
    this.hardStopEarlySilence = false,
    this.vocalCollisionThreshold = 0.52,
    this.maxBpmDeltaRatio = 0.06,
  });

  final OsmosisTrackMetrics trackA;
  final OsmosisTrackMetrics trackB;
  final TransitionMode mode;
  final int timedCrossfadeSeconds;
  final bool sameAlbumConsecutive;
  final bool hardStopEarlySilence;
  final double vocalCollisionThreshold;
  final double maxBpmDeltaRatio;
}

/// Reason explaining why Osmosis chose beat-aligned crossfade vs gapless fallback.
enum OsmosisPlanReason {
  gaplessMode,
  timedCrossfade,
  osmosisBeatAligned,
  solsticeBeatVocalAligned,
  solsticeVocalPhaseMix,
  doNoHarmSameAlbum,
  doNoHarmEarlySilence,
  doNoHarmTrackTooShort,
  doNoHarmBpmMismatch,
  doNoHarmVocalCollision,
}

/// Transition execution blueprint consumed by `MeloAudioHandler`'s dual decks.
class OsmosisTransitionPlan {
  const OsmosisTransitionPlan({
    required this.useCrossfade,
    required this.reason,
    required this.overlapMs,
    required this.startOffsetBeforeEndMs,
    this.trackBEntryOffsetMs = 0,
    this.trackBRateNudge = 1.0,
    this.bpmA,
    this.bpmB,
    this.harmonicRatio = 1.0,
    this.outroVocalRatio,
    this.introVocalRatio,
    this.loopStartMs,
    this.loopEndMs,
    this.loopBars = 0,
  });

  final bool useCrossfade;
  final OsmosisPlanReason reason;
  final int overlapMs;
  final int startOffsetBeforeEndMs;
  final int trackBEntryOffsetMs;
  final double trackBRateNudge;
  final double? bpmA;
  final double? bpmB;
  final double harmonicRatio;
  final double? outroVocalRatio;
  final double? introVocalRatio;
  final int? loopStartMs;
  final int? loopEndMs;
  final int loopBars;

  static const OsmosisTransitionPlan gapless = OsmosisTransitionPlan(
    useCrossfade: false,
    reason: OsmosisPlanReason.gaplessMode,
    overlapMs: 0,
    startOffsetBeforeEndMs: 0,
  );

  /// Equal-power fade-out curve: `cos(t * pi / 2)` for `t in [0, 1]`.
  static double equalPowerOutGain(double progress) {
    final t = progress.clamp(0.0, 1.0);
    return math.cos(t * (math.pi * 0.5));
  }

  /// Equal-power fade-in curve: `sin(t * pi / 2)` for `t in [0, 1]`.
  static double equalPowerInGain(double progress) {
    final t = progress.clamp(0.0, 1.0);
    return math.sin(t * (math.pi * 0.5));
  }
}

/// Pure-Dart beat-grid, harmonic (`0.5x`/`2x`), vocal-collision (`300Hz-3.4kHz`),
/// and "Do No Harm" gapless fallback analyzer running on `Isolate.run(...)`.
abstract final class OsmosisTransitionEngine {
  static const double minRateNudge = 0.97;
  static const double maxRateNudge = 1.03;
  static const List<double> _vocalProbeFrequenciesHz = [
    350.0,
    600.0,
    1000.0,
    1600.0,
    2400.0,
    3100.0,
  ];

  /// Offloads transition planning to a background isolate for smooth 90/120Hz UI.
  static Future<OsmosisTransitionPlan> analyzeAsync(
    OsmosisAnalysisInput input,
  ) {
    return Isolate.run(() => analyze(input));
  }

  /// Returns true when [current] and [next] belong to the same album played
  /// consecutively without shuffle, so both Osmosis and Solstice bypass
  /// crossfading/beat-locking to preserve gapless album transitions.
  static bool isSequentialAlbumTransition(
    Track current,
    Track next, {
    bool isShuffled = false,
  }) {
    if (isShuffled) return false;
    final idA = current.albumId?.trim().toLowerCase() ?? '';
    final idB = next.albumId?.trim().toLowerCase() ?? '';
    if (idA.isNotEmpty && idB.isNotEmpty && idA == idB) {
      return true;
    }
    final albA = (current.album ?? '')
        .trim()
        .toLowerCase()
        .replaceAll(RegExp(r'[^a-z0-9\s]'), ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    final albB = (next.album ?? '')
        .trim()
        .toLowerCase()
        .replaceAll(RegExp(r'[^a-z0-9\s]'), ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    return albA.isNotEmpty && albB.isNotEmpty && albA == albB;
  }

  static const double silenceRmsThreshold = 0.00562; // ~ -45 dBFS
  static const int maxIntroSilenceTrimMs = 12000;
  static const int shortClashFadeMs = 2000;

  /// Scans lightweight amplitude envelope in 50ms chunks for `< -45 dBFS`
  /// silence trimming (`outroTrailingSilenceMs` & `introCueMs <= 12s`).
  static ({int leadingSilenceMs, int trailingSilenceMs, double rms})
  scanAmplitudeBounds(
    List<double> pcmSamples, {
    int sampleRate = 22050,
  }) {
    if (pcmSamples.isEmpty || sampleRate <= 0) {
      return (leadingSilenceMs: 0, trailingSilenceMs: 0, rms: 0.0);
    }
    final frameSamples = math.max(1, (sampleRate * 0.05).round());
    final totalFrames = pcmSamples.length ~/ frameSamples;
    if (totalFrames <= 0) {
      return (leadingSilenceMs: 0, trailingSilenceMs: 0, rms: 0.0);
    }

    var sumSqAll = 0.0;
    var firstAudibleFrame = totalFrames;
    var lastAudibleFrame = -1;

    for (var f = 0; f < totalFrames; f++) {
      final start = f * frameSamples;
      var sumSq = 0.0;
      for (var i = 0; i < frameSamples; i++) {
        final s = pcmSamples[start + i];
        sumSq += s * s;
      }
      sumSqAll += sumSq;
      final frameRms = math.sqrt(sumSq / frameSamples);
      if (frameRms >= silenceRmsThreshold) {
        if (firstAudibleFrame == totalFrames) firstAudibleFrame = f;
        lastAudibleFrame = f;
      }
    }

    final leadingMs = (firstAudibleFrame < totalFrames ? firstAudibleFrame * 50 : 0)
        .clamp(0, maxIntroSilenceTrimMs);
    final trailingMs = lastAudibleFrame >= 0
        ? ((totalFrames - 1 - lastAudibleFrame) * 50).clamp(0, maxIntroSilenceTrimMs)
        : 0;
    final totalRms = math.sqrt(sumSqAll / (totalFrames * frameSamples));
    return (
      leadingSilenceMs: leadingMs,
      trailingSilenceMs: trailingMs,
      rms: totalRms,
    );
  }

  /// Synchronous pure-Dart planner invoked inside [analyzeAsync] and unit tests.
  static OsmosisTransitionPlan analyze(OsmosisAnalysisInput input) {
    if (input.mode == TransitionMode.off) {
      return OsmosisTransitionPlan.gapless;
    }

    if (input.sameAlbumConsecutive) {
      return const OsmosisTransitionPlan(
        useCrossfade: false,
        reason: OsmosisPlanReason.doNoHarmSameAlbum,
        overlapMs: 0,
        startOffsetBeforeEndMs: 0,
      );
    }

    final durA = input.trackA.durationMs;
    final durB = input.trackB.durationMs;
    if (durA > 0 && durA < 22000 || durB > 0 && durB < 22000) {
      return const OsmosisTransitionPlan(
        useCrossfade: false,
        reason: OsmosisPlanReason.doNoHarmTrackTooShort,
        overlapMs: 0,
        startOffsetBeforeEndMs: 0,
      );
    }

    if (input.mode == TransitionMode.timed) {
      final overlapMs = (input.timedCrossfadeSeconds.clamp(1, 15)) * 1000;
      return OsmosisTransitionPlan(
        useCrossfade: true,
        reason: OsmosisPlanReason.timedCrossfade,
        overlapMs: overlapMs,
        startOffsetBeforeEndMs: overlapMs,
      );
    }

    // Intelligent Osmosis "Do No Harm" safeguards & `< -45 dBFS` silence trimming.
    final boundsA = input.trackA.pcmSamples != null &&
            input.trackA.pcmSamples!.isNotEmpty
        ? scanAmplitudeBounds(
            input.trackA.pcmSamples!,
            sampleRate: input.trackA.pcmSampleRate,
          )
        : (leadingSilenceMs: 0, trailingSilenceMs: 0, rms: 0.0);
    final boundsB = input.trackB.pcmSamples != null &&
            input.trackB.pcmSamples!.isNotEmpty
        ? scanAmplitudeBounds(
            input.trackB.pcmSamples!,
            sampleRate: input.trackB.pcmSampleRate,
          )
        : (leadingSilenceMs: 0, trailingSilenceMs: 0, rms: 0.0);
    final effectiveTrailingSilenceMs = math.max(
      input.trackA.trailingSilenceMs,
      boundsA.trailingSilenceMs,
    );
    final effectiveIntroCueMs = boundsB.leadingSilenceMs;

    if (input.hardStopEarlySilence || effectiveTrailingSilenceMs >= 3500) {
      return OsmosisTransitionPlan(
        useCrossfade: false,
        reason: OsmosisPlanReason.doNoHarmEarlySilence,
        overlapMs: 0,
        startOffsetBeforeEndMs: effectiveTrailingSilenceMs.clamp(0, 12000),
        trackBEntryOffsetMs: effectiveIntroCueMs,
      );
    }

    final analyzedA = _extractAcousticSummary(input.trackA);
    final analyzedB = _extractAcousticSummary(input.trackB);

    final bpmA = analyzedA.bpm;
    final bpmB = analyzedB.bpm;

    // Harmonic BPM compatibility check (1.0x, 0.5x half-time, 2.0x double-time).
    double bestHarmonic = 1.0;
    double bestDeltaRatio = 0.0;
    double rateNudge = 1.0;

    if (bpmA != null && bpmB != null && bpmA > 0 && bpmB > 0) {
      var minDiff = double.infinity;
      for (final mult in const [1.0, 0.5, 2.0]) {
        final scaledB = bpmB * mult;
        final ratio = (bpmA - scaledB).abs() / bpmA;
        if (ratio < minDiff) {
          minDiff = ratio;
          bestHarmonic = mult;
          bestDeltaRatio = ratio;
        }
      }

      if (bestDeltaRatio > input.maxBpmDeltaRatio) {
        return OsmosisTransitionPlan(
          useCrossfade: false,
          reason: OsmosisPlanReason.doNoHarmBpmMismatch,
          overlapMs: 0,
          startOffsetBeforeEndMs: 0,
          bpmA: bpmA,
          bpmB: bpmB,
          harmonicRatio: bestHarmonic,
        );
      }

      final targetScaledB = bpmB * bestHarmonic;
      rateNudge = (bpmA / targetScaledB).clamp(minRateNudge, maxRateNudge);
    }

    // Vocal/loudness collision guard in 300 Hz - 3.4 kHz presence band:
    // shorten Osmosis overlap to a crisp 2.0s equal-power fade (or silence-trimmed cut)
    // instead of muddy overlapping vocals.
    final outroVocal = analyzedA.vocalRatio;
    final introVocal = analyzedB.vocalRatio;
    final highVocalClash =
        outroVocal != null &&
        introVocal != null &&
        outroVocal >= input.vocalCollisionThreshold &&
        introVocal >= input.vocalCollisionThreshold;
    final highLoudnessClash = boundsA.rms >= 0.24 && boundsB.rms >= 0.24;
    if (highVocalClash || highLoudnessClash) {
      return OsmosisTransitionPlan(
        useCrossfade: true,
        reason: OsmosisPlanReason.doNoHarmVocalCollision,
        overlapMs: shortClashFadeMs,
        startOffsetBeforeEndMs:
            shortClashFadeMs + effectiveTrailingSilenceMs.clamp(0, 1200),
        trackBEntryOffsetMs: effectiveIntroCueMs,
        bpmA: bpmA,
        bpmB: bpmB,
        harmonicRatio: bestHarmonic,
        outroVocalRatio: outroVocal,
        introVocalRatio: introVocal,
      );
    }

    // Align overlap to an 8-beat or 4-beat phrase inside [4000ms .. 9000ms].
    final overlapMs = _computePhraseOverlapMs(
      bpmA: bpmA,
      trailingSilenceMs: effectiveTrailingSilenceMs,
    );

    final downbeatSnapMs = _computeDownbeatSnapMs(
      bpm: bpmB,
      rawDownbeatOffsetMs: analyzedB.downbeatOffsetMs,
    );
    final entryOffsetMs = math.max(effectiveIntroCueMs, downbeatSnapMs);

    return OsmosisTransitionPlan(
      useCrossfade: true,
      reason: OsmosisPlanReason.osmosisBeatAligned,
      overlapMs: overlapMs,
      startOffsetBeforeEndMs:
          overlapMs + effectiveTrailingSilenceMs.clamp(0, 1200),
      trackBEntryOffsetMs: entryOffsetMs,
      trackBRateNudge: rateNudge,
      bpmA: bpmA,
      bpmB: bpmB,
      harmonicRatio: bestHarmonic,
      outroVocalRatio: outroVocal,
      introVocalRatio: introVocal,
    );
  }

  static int _computePhraseOverlapMs({
    required double? bpmA,
    required int trailingSilenceMs,
  }) {
    if (bpmA == null || bpmA <= 0) {
      return 6000;
    }
    final beatMs = 60000.0 / bpmA;
    final eightBeats = (beatMs * 8).round();
    if (eightBeats >= 4000 && eightBeats <= 9000) {
      return eightBeats;
    }
    final fourBeats = (beatMs * 4).round();
    if (fourBeats >= 3500 && fourBeats <= 9000) {
      return fourBeats;
    }
    final sixteenBeats = (beatMs * 16).round();
    if (sixteenBeats >= 4000 && sixteenBeats <= 10000) {
      return sixteenBeats;
    }
    return 6000 - trailingSilenceMs.clamp(0, 1000);
  }

  static int _computeDownbeatSnapMs({
    required double? bpm,
    required int? rawDownbeatOffsetMs,
  }) {
    if (rawDownbeatOffsetMs == null || rawDownbeatOffsetMs <= 0) return 0;
    if (bpm == null || bpm <= 0) {
      return rawDownbeatOffsetMs.clamp(0, 1500);
    }
    final beatMs = 60000.0 / bpm;
    // Snap entry strictly inside first beat window so Track B starts cleanly on 1.
    return (rawDownbeatOffsetMs % beatMs.round()).clamp(0, 1200);
  }

  static _AcousticSummary _extractAcousticSummary(OsmosisTrackMetrics metrics) {
    double? bpm = metrics.bpmHint;
    int? downbeatOffsetMs = metrics.downbeatOffsetMs;
    double? vocalRatio = metrics.vocalEnergyRatio;

    if (metrics.pcmSamples != null && metrics.pcmSamples!.length >= 1024) {
      final pcm = metrics.pcmSamples!;
      final sr = metrics.pcmSampleRate.clamp(8000, 96000);
      if (bpm == null || downbeatOffsetMs == null) {
        final env = _buildEnergyEnvelope(pcm, sr, targetHz: 50.0);
        final est = _estimateTempoFromEnvelope(env, 50.0);
        bpm ??= est.bpm;
        downbeatOffsetMs ??= est.downbeatOffsetMs;
      }
      vocalRatio ??= computeVocalBandEnergyRatio(pcm, sampleRate: sr);
    } else if (metrics.onsetEnvelope != null &&
        metrics.onsetEnvelope!.length >= 32) {
      final est = _estimateTempoFromEnvelope(
        metrics.onsetEnvelope!,
        metrics.envelopeHz,
      );
      bpm ??= est.bpm;
      downbeatOffsetMs ??= est.downbeatOffsetMs;
    }

    return _AcousticSummary(
      bpm: bpm,
      downbeatOffsetMs: downbeatOffsetMs,
      vocalRatio: vocalRatio,
    );
  }

  /// Computes fraction of signal energy residing in the human vocal presence
  /// band (`300 Hz - 3.4 kHz`) using exact Goertzel frequency bins.
  static double computeVocalBandEnergyRatio(
    List<double> pcmSamples, {
    int sampleRate = 22050,
  }) {
    if (pcmSamples.isEmpty) return 0.0;
    final len = math.min(pcmSamples.length, sampleRate * 4);
    double totalPower = 0.0;
    for (var i = 0; i < len; i++) {
      final s = pcmSamples[i];
      totalPower += s * s;
    }
    if (totalPower <= 1e-9) return 0.0;

    // Normalize Goertzel power across discrete probe bins relative to total energy.
    double vocalPowerSum = 0.0;
    for (final freq in _vocalProbeFrequenciesHz) {
      if (freq >= sampleRate * 0.48) continue;
      vocalPowerSum += _goertzelNormalizedPower(
        pcmSamples,
        len,
        targetFreqHz: freq,
        sampleRate: sampleRate,
      );
    }
    return (vocalPowerSum / totalPower).clamp(0.0, 1.0);
  }

  static double _goertzelNormalizedPower(
    List<double> samples,
    int len, {
    required double targetFreqHz,
    required int sampleRate,
  }) {
    final omega = 2.0 * math.pi * targetFreqHz / sampleRate;
    final coeff = 2.0 * math.cos(omega);
    var q0 = 0.0;
    var q1 = 0.0;
    var q2 = 0.0;
    for (var i = 0; i < len; i++) {
      q0 = coeff * q1 - q2 + samples[i];
      q2 = q1;
      q1 = q0;
    }
    final power = q1 * q1 + q2 * q2 - q1 * q2 * coeff;
    return (2.0 * power / len).abs();
  }

  static List<double> _buildEnergyEnvelope(
    List<double> pcm,
    int sampleRate, {
    double targetHz = 50.0,
  }) {
    final hop = math.max(1, (sampleRate / targetHz).round());
    final env = <double>[];
    for (var i = 0; i < pcm.length; i += hop) {
      final end = math.min(pcm.length, i + hop);
      double sumSq = 0.0;
      for (var j = i; j < end; j++) {
        final v = pcm[j];
        sumSq += v * v;
      }
      env.add(math.sqrt(sumSq / (end - i)));
    }
    return env;
  }

  static ({double? bpm, int? downbeatOffsetMs}) _estimateTempoFromEnvelope(
    List<double> envelope,
    double envelopeHz,
  ) {
    if (envelope.length < 24 || envelopeHz <= 0) {
      return (bpm: null, downbeatOffsetMs: null);
    }

    // Half-wave rectified onset flux emphasizes drum transients cleanly.
    final flux = List<double>.filled(envelope.length, 0.0);
    for (var i = 1; i < envelope.length; i++) {
      final diff = envelope[i] - envelope[i - 1];
      flux[i] = diff > 0 ? diff : 0.0;
    }

    final minLag = math.max(2, (envelopeHz * 60.0 / 195.0).round());
    final maxLag = math.min(
      flux.length ~/ 2,
      (envelopeHz * 60.0 / 55.0).round(),
    );
    if (maxLag <= minLag) {
      return (bpm: null, downbeatOffsetMs: null);
    }

    var bestLag = minLag;
    var bestScore = -1.0;

    for (var lag = minLag; lag <= maxLag; lag++) {
      var sum = 0.0;
      final limit = flux.length - lag;
      for (var i = 0; i < limit; i++) {
        sum += flux[i] * flux[i + lag];
      }
      if (sum > bestScore) {
        bestScore = sum;
        bestLag = lag;
      }
    }

    if (bestScore <= 1e-8) {
      return (bpm: null, downbeatOffsetMs: null);
    }

    final bpm = (60.0 * envelopeHz / bestLag).clamp(60.0, 200.0);

    // Estimate first strong transient index within the first ~1.5s for beat snap.
    var peakIdx = 0;
    var peakVal = -1.0;
    final scanLimit = math.min(flux.length, (envelopeHz * 1.5).round());
    for (var i = 0; i < scanLimit; i++) {
      if (flux[i] > peakVal) {
        peakVal = flux[i];
        peakIdx = i;
      }
    }
    final offsetMs = ((peakIdx / envelopeHz) * 1000.0).round();

    return (bpm: bpm, downbeatOffsetMs: offsetMs);
  }
}

class _AcousticSummary {
  const _AcousticSummary({
    required this.bpm,
    required this.downbeatOffsetMs,
    required this.vocalRatio,
  });

  final double? bpm;
  final int? downbeatOffsetMs;
  final double? vocalRatio;
}
