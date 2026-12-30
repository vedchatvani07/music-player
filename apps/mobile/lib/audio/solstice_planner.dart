import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

import '../core/audio/osmosis_transition_engine.dart';
import '../data/models/track.dart';
import 'solstice_dsp.dart';

/// Persisted acoustic beat, downbeat, vocal-activity, and harmonic key profile
/// for one track (produced by single-pass shared-spectrogram + `Beat This! final0`).
class SolsticeTrackProfile {
  const SolsticeTrackProfile({
    required this.trackId,
    required this.durationMs,
    required this.bpm,
    required this.beatConfidence,
    required this.tailBeatsMs,
    required this.tailDownbeatsMs,
    required this.tailVocalMask,
    required this.headBeatsMs,
    required this.headDownbeatsMs,
    required this.headVocalMask,
    required this.analyzedAtMs,
    this.tailWindowStartMs = 0,
    int? tailVocalStartMs,
    this.headSilenceEndMs = 0,
    this.tailFrameRateHz = 50.0,
    this.headFrameRateHz = 50.0,
    this.camelotCode,
    this.keyConfidence = 0.0,
    this.modelVersion = SolsticeSharedDsp.modelVersion,
    this.isPartial = false,
  }) : tailVocalStartMs = tailVocalStartMs ?? tailWindowStartMs;

  final String trackId;
  final int durationMs;
  final double bpm;
  final double beatConfidence;
  final List<int> tailBeatsMs;
  final List<int> tailDownbeatsMs;
  final List<double> tailVocalMask;
  final List<int> headBeatsMs;
  final List<int> headDownbeatsMs;
  final List<double> headVocalMask;
  final int analyzedAtMs;
  final int tailWindowStartMs;
  final int tailVocalStartMs;
  final int headSilenceEndMs;
  final double tailFrameRateHz;
  final double headFrameRateHz;
  final String? camelotCode;
  final double keyConfidence;
  final String modelVersion;
  final bool isPartial;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'trackId': trackId,
    'durationMs': durationMs,
    'bpm': bpm,
    'beatConfidence': beatConfidence,
    'tailBeatsMs': tailBeatsMs,
    'tailDownbeatsMs': tailDownbeatsMs,
    'tailVocalMask': tailVocalMask,
    'headBeatsMs': headBeatsMs,
    'headDownbeatsMs': headDownbeatsMs,
    'headVocalMask': headVocalMask,
    'analyzedAtMs': analyzedAtMs,
    'tailWindowStartMs': tailWindowStartMs,
    'tailVocalStartMs': tailVocalStartMs,
    'headSilenceEndMs': headSilenceEndMs,
    'tailFrameRateHz': tailFrameRateHz,
    'headFrameRateHz': headFrameRateHz,
    'camelotCode': camelotCode,
    'keyConfidence': keyConfidence,
    'modelVersion': modelVersion,
    'isPartial': isPartial,
  };

  factory SolsticeTrackProfile.fromJson(Map<String, dynamic> json) {
    List<int> intList(String key) => ((json[key] as List?) ?? const <dynamic>[])
        .whereType<num>()
        .map((n) => n.toInt())
        .toList(growable: false);
    List<double> dblList(String key) =>
        ((json[key] as List?) ?? const <dynamic>[])
            .whereType<num>()
            .map((n) => n.toDouble())
            .toList(growable: false);

    final tailStart = (json['tailWindowStartMs'] as num?)?.toInt() ?? 0;
    return SolsticeTrackProfile(
      trackId: json['trackId'] as String? ?? '',
      durationMs: (json['durationMs'] as num?)?.toInt() ?? 0,
      bpm: (json['bpm'] as num?)?.toDouble() ?? 0.0,
      beatConfidence: (json['beatConfidence'] as num?)?.toDouble() ?? 0.0,
      tailBeatsMs: intList('tailBeatsMs'),
      tailDownbeatsMs: intList('tailDownbeatsMs'),
      tailVocalMask: dblList('tailVocalMask'),
      headBeatsMs: intList('headBeatsMs'),
      headDownbeatsMs: intList('headDownbeatsMs'),
      headVocalMask: dblList('headVocalMask'),
      analyzedAtMs: (json['analyzedAtMs'] as num?)?.toInt() ?? 0,
      tailWindowStartMs: tailStart,
      tailVocalStartMs: (json['tailVocalStartMs'] as num?)?.toInt() ?? tailStart,
      headSilenceEndMs: (json['headSilenceEndMs'] as num?)?.toInt() ?? 0,
      tailFrameRateHz:
          (json['tailFrameRateHz'] as num?)?.toDouble() ?? 50.0,
      headFrameRateHz:
          (json['headFrameRateHz'] as num?)?.toDouble() ?? 50.0,
      camelotCode: json['camelotCode'] as String?,
      keyConfidence: (json['keyConfidence'] as num?)?.toDouble() ?? 0.0,
      modelVersion:
          json['modelVersion'] as String? ?? SolsticeSharedDsp.modelVersion,
      isPartial: json['isPartial'] as bool? ?? false,
    );
  }
}

/// Output of [SolsticePlanner.plan].
class SolsticePlanOutcome {
  const SolsticePlanOutcome({
    required this.plan,
    required this.usedSolsticeAi,
    this.fallbackCode,
  });

  final OsmosisTransitionPlan plan;
  final bool usedSolsticeAi;
  final String? fallbackCode;
}

/// Clean-room Solstice beat/downbeat/vocal transition planner.
abstract final class SolsticePlanner {
  static const int minTrackDurationMs = 45000;
  static const double minBeatConfidence = 0.55;
  static const double minTempoMatchRatio = 0.92;
  static const double maxTempoMatchRatio = 1.10;
  static const double vocalActivityThreshold = 0.35;

  /// Plans a downbeat-aligned, vocal-avoiding overlap transition between
  /// [profileA] (outgoing) and [profileB] (incoming).
  ///
  /// When either track is ineligible (`< 45s`), lacks profiles, has low beat
  /// confidence (`< 0.55`), or falls outside `[0.92, 1.10]` tempo ratio
  /// (including `0.5x` / `2.0x` harmonics), returns `usedSolsticeAi: false` with
  /// [fallbackPlan] (or Osmosis / equal-power crossfade).
  static SolsticePlanOutcome plan({
    required SolsticeTrackProfile? profileA,
    required SolsticeTrackProfile? profileB,
    required Track trackA,
    required Track trackB,
    int? durationAMs,
    int? durationBMs,
    OsmosisTransitionPlan? fallbackPlan,
    int fallbackCrossfadeSeconds = 5,
  }) {
    final durA = durationAMs ?? profileA?.durationMs ?? trackA.durationMs;
    final durB = durationBMs ?? profileB?.durationMs ?? trackB.durationMs;
    final safeFallback = fallbackPlan ??
        OsmosisTransitionEngine.analyze(
          OsmosisAnalysisInput(
            trackA: OsmosisTrackMetrics(
              trackId: trackA.id,
              durationMs: durA,
              album: trackA.album,
            ),
            trackB: OsmosisTrackMetrics(
              trackId: trackB.id,
              durationMs: durB,
              album: trackB.album,
            ),
            mode: TransitionMode.timed,
            timedCrossfadeSeconds: fallbackCrossfadeSeconds,
          ),
        );

    if (durA < minTrackDurationMs || durB < minTrackDurationMs) {
      return const SolsticePlanOutcome(
        usedSolsticeAi: false,
        fallbackCode: 'SHORT_TRACK',
        plan: OsmosisTransitionPlan(
          useCrossfade: false,
          reason: OsmosisPlanReason.doNoHarmTrackTooShort,
          overlapMs: 0,
          startOffsetBeforeEndMs: 0,
        ),
      );
    }

    if (profileA == null || profileB == null) {
      return SolsticePlanOutcome(
        plan: safeFallback,
        usedSolsticeAi: false,
        fallbackCode: 'NO_PROFILE',
      );
    }
    if (profileA.beatConfidence < minBeatConfidence ||
        profileB.beatConfidence < minBeatConfidence ||
        profileA.bpm <= 0 ||
        profileB.bpm <= 0) {
      return SolsticePlanOutcome(
        plan: safeFallback,
        usedSolsticeAi: false,
        fallbackCode: 'LOW_CONF',
      );
    }

    // Harmonic BPM ratio matching across 1.0x, 0.5x, 2.0x bounded to [0.92, 1.10].
    double bestHarmonic = 1.0;
    double? bestRateNudge;
    var bestDistanceFromUnity = double.infinity;

    for (final mult in const [1.0, 0.5, 2.0]) {
      final effectiveB = profileB.bpm * mult;
      if (effectiveB <= 0) continue;
      final ratio = profileA.bpm / effectiveB;
      if (ratio >= minTempoMatchRatio && ratio <= maxTempoMatchRatio) {
        final dist = (ratio - 1.0).abs();
        if (dist < bestDistanceFromUnity) {
          bestDistanceFromUnity = dist;
          bestHarmonic = mult;
          bestRateNudge = ratio.clamp(minTempoMatchRatio, maxTempoMatchRatio);
        }
      }
    }

    final hasBeatLock = bestRateNudge != null;
    final keyCompat = SolsticeSharedDsp.camelotCompatibilityScore(
      profileA.camelotCode,
      profileB.camelotCode,
    );
    final isKeyCompatible = keyCompat >= 0.85;
    final isKeyClash = keyCompat <= 0.35;
    final beatMs = (60000.0 / profileA.bpm).clamp(280.0, 1400.0);
    // Harmonically compatible + beat-locked tracks prefer a richer 8-12s overlap;
    // clashing keys tighten overlap to 4-6s and bias toward lower-vocal boundaries.
    final int overlapMs;
    if (hasBeatLock && isKeyCompatible) {
      final rawOverlapMs = (beatMs * 16).round();
      overlapMs = rawOverlapMs.clamp(8000, 12000);
    } else if (hasBeatLock && isKeyClash) {
      overlapMs = (beatMs * 8).round().clamp(4000, 6000);
    } else if (hasBeatLock) {
      final rawOverlapMs = (beatMs * 8).round();
      overlapMs = rawOverlapMs < 4500
          ? (beatMs * 16).round().clamp(4500, 12000)
          : rawOverlapMs.clamp(4500, 12000);
    } else {
      overlapMs = isKeyClash
          ? (beatMs * 6).round().clamp(4000, 6000)
          : (beatMs * 8).round().clamp(5500, 8000);
    }

    // Outgoing exit candidates: prefer snapped downbeats within the tail window
    // ensuring at least [overlapMs] remains before track end.
    final int minExitMs = math.max(0, durA - 28000);
    final int maxExitMs = durA - math.max(overlapMs, 4000);
    if (maxExitMs <= minExitMs) {
      return SolsticePlanOutcome(
        plan: safeFallback,
        usedSolsticeAi: false,
        fallbackCode: 'SHORT_TRACK',
      );
    }

    var exitCandidates = profileA.tailDownbeatsMs
        .where((ms) => ms >= minExitMs && ms <= maxExitMs)
        .toList(growable: false);
    if (exitCandidates.isEmpty) {
      exitCandidates = profileA.tailBeatsMs
          .where((ms) => ms >= minExitMs && ms <= maxExitMs)
          .toList(growable: false);
    }
    if (exitCandidates.isEmpty) {
      exitCandidates = <int>[maxExitMs];
    }

    // Incoming entry candidates: trim dead air / silent intro up to 12s and snap
    // to the earliest clean musical downbeat in [0, 18000].
    final minMusicalEntryMs = profileB.headSilenceEndMs.clamp(0, 12000);
    var entryCandidates = profileB.headDownbeatsMs
        .where((ms) => ms >= minMusicalEntryMs && ms <= 18000)
        .toList(growable: false);
    if (entryCandidates.isEmpty) {
      entryCandidates = profileB.headDownbeatsMs
          .where((ms) => ms >= 0 && ms <= 18000)
          .toList(growable: false);
    }
    if (entryCandidates.isEmpty) {
      entryCandidates = profileB.headBeatsMs
          .where((ms) => ms >= minMusicalEntryMs && ms <= 18000)
          .toList(growable: false);
    }
    if (entryCandidates.isEmpty) {
      entryCandidates = profileB.headBeatsMs
          .where((ms) => ms >= 0 && ms <= 18000)
          .toList(growable: false);
    }
    if (entryCandidates.isEmpty) {
      entryCandidates = <int>[minMusicalEntryMs];
    }

    // Search `(exitMs, entryMs)` minimizing vocal overlap clash while preferring
    // the earliest clean exit zone where outgoing vocals drop below threshold.
    int chosenExitMs = exitCandidates.first;
    int chosenEntryMs = entryCandidates.first;
    double bestScore = double.infinity;
    double bestVocalA = 0.0;
    double bestVocalB = 0.0;

    for (final exitMs in exitCandidates) {
      final vocalA = _windowVocalMean(
        mask: profileA.tailVocalMask,
        windowStartMs: profileA.tailVocalStartMs,
        frameRateHz: profileA.tailFrameRateHz,
        startMs: exitMs,
        endMs: exitMs + overlapMs,
      );
      final latePenalty = (exitMs - minExitMs) / 28000.0 * 0.08;
      final exitVocalPenalty = vocalA > vocalActivityThreshold
          ? (vocalA - vocalActivityThreshold) * 3.0
          : 0.0;

      for (final entryMs in entryCandidates) {
        final vocalB = _windowVocalMean(
          mask: profileB.headVocalMask,
          windowStartMs: 0,
          frameRateHz: profileB.headFrameRateHz,
          startMs: entryMs,
          endMs: entryMs + overlapMs,
        );
        final entryVocalPenalty = vocalB > vocalActivityThreshold
            ? (vocalB - vocalActivityThreshold) * 2.6
            : 0.0;
        final simultaneousClash =
            _windowSimultaneousVocalClash(
              maskA: profileA.tailVocalMask,
              startAMs: profileA.tailVocalStartMs,
              fpsA: profileA.tailFrameRateHz,
              exitMs: exitMs,
              maskB: profileB.headVocalMask,
              fpsB: profileB.headFrameRateHz,
              entryMs: entryMs,
              overlapMs: overlapMs,
            ) *
            4.5;
        final deepIntroOffset = math.max(0, entryMs - minMusicalEntryMs);
        final deepIntroPenalty = (deepIntroOffset / 18000.0) * 0.14;

        final totalScore =
            vocalA +
            vocalB +
            exitVocalPenalty +
            entryVocalPenalty +
            simultaneousClash +
            latePenalty +
            deepIntroPenalty;

        if (totalScore < bestScore) {
          bestScore = totalScore;
          chosenExitMs = exitMs;
          chosenEntryMs = entryMs;
          bestVocalA = vocalA;
          bestVocalB = vocalB;
        }
      }
    }

    final startOffsetBeforeEndMs = (durA - chosenExitMs).clamp(
      overlapMs,
      28000,
    );
    final highVocalClash = bestVocalA > 0.55 && bestVocalB > 0.55;

    // Stricter BPM & Camelot clash bailout: if tempo falls outside 0.92x..1.10x
    // (including half/double time) OR Camelot <= 0.30 with high vocal overlap,
    // bail out cleanly to a silence-trimmed short 2.0s equal-power fade.
    if (!hasBeatLock || (keyCompat <= 0.30 && highVocalClash)) {
      return SolsticePlanOutcome(
        usedSolsticeAi: false,
        fallbackCode: !hasBeatLock ? 'BPM_CLASH' : 'KEY_VOCAL_CLASH',
        plan: OsmosisTransitionPlan(
          useCrossfade: true,
          reason: OsmosisPlanReason.doNoHarmVocalCollision,
          overlapMs: OsmosisTransitionEngine.shortClashFadeMs,
          startOffsetBeforeEndMs: OsmosisTransitionEngine.shortClashFadeMs,
          trackBEntryOffsetMs: profileB.headSilenceEndMs.clamp(0, 12000),
          bpmA: profileA.bpm,
          bpmB: profileB.bpm,
          harmonicRatio: bestHarmonic,
          outroVocalRatio: bestVocalA,
          introVocalRatio: bestVocalB,
        ),
      );
    }

    // 1-bar (4-beat) or 2-bar (8-beat) beat-accurate micro-looping when
    // Track A has strong beat confidence (>= 0.6) and abrupt ending runway < 4.5s.
    int? loopStartMs;
    int? loopEndMs;
    var loopBars = 0;
    final tailDownbeats = profileA.tailDownbeatsMs;
    if (profileA.beatConfidence >= 0.6 && tailDownbeats.length >= 2) {
      final lastDb = tailDownbeats.last;
      final remainingRunwayMs = durA - lastDb;
      if (remainingRunwayMs < 4500) {
        final prevDb = tailDownbeats[tailDownbeats.length - 2];
        final prev2Db =
            tailDownbeats.length >= 3 ? tailDownbeats[tailDownbeats.length - 3] : null;
        final oneBarMs = lastDb - prevDb;
        if (oneBarMs >= 1000 && oneBarMs <= 3600) {
          if (prev2Db != null && (lastDb - prev2Db) >= 2200 && (lastDb - prev2Db) <= 6500) {
            loopStartMs = prev2Db;
            loopEndMs = lastDb;
            loopBars = 2;
          } else {
            loopStartMs = prevDb;
            loopEndMs = lastDb;
            loopBars = 1;
          }
        }
      }
    }

    final useBeatLockReason = hasBeatLock && !(isKeyClash && highVocalClash);

    return SolsticePlanOutcome(
      usedSolsticeAi: true,
      plan: OsmosisTransitionPlan(
        useCrossfade: true,
        reason: useBeatLockReason
            ? OsmosisPlanReason.solsticeBeatVocalAligned
            : OsmosisPlanReason.solsticeVocalPhaseMix,
        overlapMs: overlapMs,
        startOffsetBeforeEndMs: startOffsetBeforeEndMs,
        trackBEntryOffsetMs: chosenEntryMs.clamp(0, 18000),
        trackBRateNudge: bestRateNudge,
        bpmA: profileA.bpm,
        bpmB: profileB.bpm,
        harmonicRatio: bestHarmonic,
        outroVocalRatio: bestVocalA,
        introVocalRatio: bestVocalB,
        loopStartMs: loopStartMs,
        loopEndMs: loopEndMs,
        loopBars: loopBars,
      ),
    );
  }

  static double _windowVocalMean({
    required List<double> mask,
    required int windowStartMs,
    required double frameRateHz,
    required int startMs,
    required int endMs,
  }) {
    if (mask.isEmpty || frameRateHz <= 0 || endMs <= startMs) return 0.0;
    final startFrame = (((startMs - windowStartMs) / 1000.0) * frameRateHz)
        .floor()
        .clamp(0, mask.length - 1);
    final endFrame = (((endMs - windowStartMs) / 1000.0) * frameRateHz)
        .ceil()
        .clamp(startFrame + 1, mask.length);
    var sum = 0.0;
    for (var i = startFrame; i < endFrame; i++) {
      sum += mask[i];
    }
    return sum / math.max(1, endFrame - startFrame);
  }

  static double _windowSimultaneousVocalClash({
    required List<double> maskA,
    required int startAMs,
    required double fpsA,
    required int exitMs,
    required List<double> maskB,
    required double fpsB,
    required int entryMs,
    required int overlapMs,
  }) {
    if (maskA.isEmpty || maskB.isEmpty || overlapMs <= 0) return 0.0;
    const steps = 16;
    var clash = 0.0;
    for (var s = 0; s < steps; s++) {
      final offsetMs = ((s + 0.5) / steps) * overlapMs;
      final tAMs = exitMs + offsetMs;
      final tBMs = entryMs + offsetMs;
      final idxA = (((tAMs - startAMs) / 1000.0) * fpsA).round().clamp(
        0,
        maskA.length - 1,
      );
      final idxB = ((tBMs / 1000.0) * fpsB).round().clamp(0, maskB.length - 1);
      final a = maskA[idxA];
      final b = maskB[idxB];
      if (a > vocalActivityThreshold && b > vocalActivityThreshold) {
        clash += a * b;
      }
    }
    return clash / steps;
  }
}

/// Clean-room DSP preprocessing & postprocessing for `Beat This! final0`
/// (22,050 Hz, 128 Slaney mels, hop 441, n_fft 1024, 50 fps) and shared
/// vocal-activity / chroma harmonic analysis.
abstract final class SolsticeAudioDsp {
  static const int beatSampleRate = 22050;
  static const int beatFftSize = 1024;
  static const int beatHop = 441;
  static const int beatMelCount = 128;
  static const double beatFrameRate = beatSampleRate / beatHop; // 50.0 Hz

  static const int vocalSampleRate = 44100;
  static const int vocalFftSize = 4096;
  static const int vocalHop = 1024;
  static const int vocalBins = 2049;
  static const int vocalFixedFrames = 960;
  static const double vocalFrameRate = vocalSampleRate / vocalHop;

  /// Offloads Mel-spectrogram computation for `Beat This!` to a background Isolate.
  static Future<({Float32List melFlat, int frames, int mels})>
  computeBeatMelAsync(Float32List mono22050) {
    final copy = Float32List.fromList(mono22050);
    return Isolate.run(() => computeBeatMelSync(copy));
  }

  /// Synchronous Slaney 128-band log1p(1000 * mag) mel spectrogram builder.
  static ({Float32List melFlat, int frames, int mels}) computeBeatMelSync(
    Float32List mono22050,
  ) {
    if (mono22050.isEmpty) {
      return (melFlat: Float32List(0), frames: 0, mels: beatMelCount);
    }
    const nFft = beatFftSize;
    const halfBins = nFft ~/ 2 + 1;
    final frames = math.max(1, (mono22050.length / beatHop).floor());
    final hann = _cachedHannWindow(nFft);
    final filterbank = _cachedBeatMelFilterbank;
    final fftPlan = _FftPlan.forSize(nFft);
    final out = Float32List(frames * beatMelCount);
    final re = Float64List(nFft);
    final im = Float64List(nFft);
    final mag = Float64List(halfBins);
    const padHalf = nFft ~/ 2;

    for (var f = 0; f < frames; f++) {
      final center = f * beatHop;
      for (var i = 0; i < nFft; i++) {
        final srcIdx = center - padHalf + i;
        final sample = (srcIdx >= 0 && srcIdx < mono22050.length)
            ? mono22050[srcIdx]
            : 0.0;
        re[i] = sample * hann[i];
        im[i] = 0.0;
      }
      fftPlan.transform(re, im);
      for (var k = 0; k < halfBins; k++) {
        mag[k] = math.sqrt(re[k] * re[k] + im[k] * im[k]);
      }
      final rowOffset = f * beatMelCount;
      for (var m = 0; m < beatMelCount; m++) {
        final fbRow = m * halfBins;
        var energy = 0.0;
        for (var k = 0; k < halfBins; k++) {
          final w = filterbank[fbRow + k];
          if (w > 0) energy += w * mag[k];
        }
        out[rowOffset + m] = math.log(1.0 + 1000.0 * energy);
      }
    }
    return (melFlat: out, frames: frames, mels: beatMelCount);
  }

  /// Offloads 44.1 kHz linear-magnitude STFT tensor `[1, 2, 2049, 960]` computation.
  static Future<({Float32List tensorFlat, int usableFrames})>
  computeVocalStftAsync(Float32List mono22050) {
    final copy = Float32List.fromList(mono22050);
    return Isolate.run(() => computeVocalStftSync(copy));
  }

  /// Builds `[1, 2, 2049, 960]` Float32 planar-stereo magnitude STFT directly
  /// from mono 22.05 kHz samples (2x upsampled cleanly for vocal band 200-4000 Hz).
  static ({Float32List tensorFlat, int usableFrames}) computeVocalStftSync(
    Float32List mono22050,
  ) {
    final mono441 = _upsample2xLinear(mono22050);
    if (mono441.isEmpty) {
      return (
        tensorFlat: Float32List(2 * vocalBins * vocalFixedFrames),
        usableFrames: 0,
      );
    }
    const nFft = vocalFftSize;
    const padHalf = nFft ~/ 2;
    final rawFrames = math.max(1, (mono441.length / vocalHop).floor());
    final usableFrames = math.min(vocalFixedFrames, rawFrames);
    final hann = _cachedHannWindow(nFft);
    final fftPlan = _FftPlan.forSize(nFft);
    final re = Float64List(nFft);
    final im = Float64List(nFft);
    final tensor = Float32List(2 * vocalBins * vocalFixedFrames);
    const ch1Offset = vocalBins * vocalFixedFrames;

    for (var f = 0; f < usableFrames; f++) {
      final center = f * vocalHop;
      for (var i = 0; i < nFft; i++) {
        final srcIdx = center - padHalf + i;
        final sample = (srcIdx >= 0 && srcIdx < mono441.length)
            ? mono441[srcIdx]
            : 0.0;
        re[i] = sample * hann[i];
        im[i] = 0.0;
      }
      fftPlan.transform(re, im);
      for (var b = 0; b < vocalBins; b++) {
        final mag = math.sqrt(re[b] * re[b] + im[b] * im[b]);
        final idx0 = b * vocalFixedFrames + f;
        tensor[idx0] = mag;
        tensor[ch1Offset + idx0] = mag;
      }
    }
    return (tensorFlat: tensor, usableFrames: usableFrames);
  }

  /// Detects silent/ambient lead-in (`RMS < -42 dBFS`) in 50ms chunks up to [maxTrimMs].
  static int detectIntroSilenceEndMs(
    Float32List monoSamples, {
    int sampleRate = beatSampleRate,
    int maxTrimMs = 12000,
  }) {
    if (monoSamples.isEmpty || sampleRate <= 0) return 0;
    final frameSamples = math.max(1, (sampleRate * 0.05).round());
    final maxFrames = math.min(
      monoSamples.length ~/ frameSamples,
      maxTrimMs ~/ 50,
    );
    const rmsThreshold = 0.008; // ~ -42 dBFS
    for (var f = 0; f < maxFrames; f++) {
      final start = f * frameSamples;
      var sumSq = 0.0;
      for (var i = 0; i < frameSamples; i++) {
        final s = monoSamples[start + i];
        sumSq += s * s;
      }
      final rms = math.sqrt(sumSq / frameSamples);
      if (rms >= rmsThreshold) {
        return f * 50;
      }
    }
    return 0;
  }

  /// Reduces `[1, 2, 2049, 960]` vocal output + mix STFT into a `0..1` per-frame
  /// vocal activity curve across `200 Hz..4000 Hz`.
  static List<double> reduceVocalOutputToCurve({
    required Float32List mixTensor,
    required List<num> targetTensor,
    required int usableFrames,
  }) {
    if (usableFrames <= 0 ||
        mixTensor.length < 2 * vocalBins * vocalFixedFrames ||
        targetTensor.length < 2 * vocalBins * vocalFixedFrames) {
      return const <double>[];
    }
    final lowBin = math.max(
      0,
      ((200.0 * vocalFftSize) / vocalSampleRate).floor(),
    );
    final highBin = math.min(
      vocalBins - 1,
      ((4000.0 * vocalFftSize) / vocalSampleRate).ceil(),
    );
    const chStride = vocalBins * vocalFixedFrames;
    final curve = List<double>.filled(usableFrames, 0.0);

    for (var f = 0; f < usableFrames; f++) {
      var sum = 0.0;
      var count = 0;
      for (var c = 0; c < 2; c++) {
        final cBase = c * chStride;
        for (var b = lowBin; b <= highBin; b++) {
          final idx = cBase + b * vocalFixedFrames + f;
          final mixVal = mixTensor[idx];
          if (mixVal <= 1e-6) continue;
          final ratio = (targetTensor[idx].toDouble() / mixVal).clamp(0.0, 1.0);
          sum += ratio;
          count++;
        }
      }
      curve[f] = count > 0 ? sum / count : 0.0;
    }
    return curve;
  }

  /// Extracts beats, snapped downbeats, BPM, and regularity confidence from logits.
  static ({
    List<int> beatsMs,
    List<int> downbeatsMs,
    double bpm,
    double confidence,
  })
  extractGridFromLogits({
    required List<double> beatLogits,
    required List<double> downbeatLogits,
    int windowOffsetMs = 0,
    double frameRateHz = beatFrameRate,
  }) {
    final beatFrames = _pickPeaks(beatLogits);
    if (beatFrames.length < 8) {
      return (
        beatsMs: const <int>[],
        downbeatsMs: const <int>[],
        bpm: 0.0,
        confidence: 0.0,
      );
    }

    final beatsSec = beatFrames
        .map((f) => f / frameRateHz)
        .toList(growable: false);
    final bpm = _estimateTempo(beatsSec);
    if (bpm <= 0) {
      return (
        beatsMs: const <int>[],
        downbeatsMs: const <int>[],
        bpm: 0.0,
        confidence: 0.0,
      );
    }

    final beatsMs = beatsSec
        .map((sec) => windowOffsetMs + (sec * 1000.0).round())
        .toList(growable: false);

    final rawDownbeats = _pickPeaks(downbeatLogits)
        .map((f) => windowOffsetMs + ((f / frameRateHz) * 1000.0).round())
        .toList(growable: false);

    // Snap each downbeat onto its closest beat timestamp to guarantee grid alignment.
    final snapped = <int>{};
    for (final dbMs in rawDownbeats) {
      var bestBeat = beatsMs.first;
      var bestDist = (bestBeat - dbMs).abs();
      for (final b in beatsMs) {
        final d = (b - dbMs).abs();
        if (d < bestDist) {
          bestDist = d;
          bestBeat = b;
        }
      }
      snapped.add(bestBeat);
    }
    final downbeatsMs = snapped.toList()..sort();

    final peakStrengths = beatFrames
        .map(
          (f) => beatLogits[f.round().clamp(0, beatLogits.length - 1)],
        )
        .toList(growable: false);
    final conf = _computeGridConfidence(beatsSec, peakStrengths);

    return (
      beatsMs: beatsMs,
      downbeatsMs: downbeatsMs,
      bpm: bpm,
      confidence: conf,
    );
  }

  static List<double> _pickPeaks(List<double> logits) {
    const halfWin = 3;
    final raw = <int>[];
    for (var i = 0; i < logits.length; i++) {
      final v = logits[i];
      if (v <= 0) continue;
      var isMax = true;
      for (var d = -halfWin; d <= halfWin; d++) {
        final n = i + d;
        if (n >= 0 && n < logits.length && logits[n] > v) {
          isMax = false;
          break;
        }
      }
      if (isMax) raw.add(i);
    }
    final collapsed = <int>[];
    var i = 0;
    while (i < raw.length) {
      var mean = raw[i].toDouble();
      var count = 1;
      while (i + 1 < raw.length && raw[i + 1] - mean <= 1.0) {
        i++;
        count++;
        mean += (raw[i] - mean) / count;
      }
      collapsed.add(mean.round());
      i++;
    }
    return collapsed
        .map((frame) {
          if (frame <= 0 || frame + 1 >= logits.length) {
            return frame.toDouble();
          }
          final l = logits[frame - 1];
          final c = logits[frame];
          final r = logits[frame + 1];
          final denom = l - 2 * c + r;
          if (denom.abs() <= 1e-9) return frame.toDouble();
          return frame + (0.5 * (l - r) / denom).clamp(-0.5, 0.5);
        })
        .toList(growable: false);
  }

  static double _estimateTempo(List<double> beatsSec) {
    if (beatsSec.length < 8) return 0.0;
    final gaps = <double>[
      for (var i = 1; i < beatsSec.length; i++) beatsSec[i] - beatsSec[i - 1],
    ];
    final rough = _median(gaps);
    if (rough <= 0) return 0.0;
    final consistent = gaps
        .where((g) => (g - rough).abs() <= rough * 0.2)
        .toList(growable: false);
    final interval = _median(consistent.length >= 4 ? consistent : gaps);
    if (interval <= 0) return 0.0;
    final bpm = 60.0 / interval;
    return (bpm >= 40.0 && bpm <= 220.0) ? bpm : 0.0;
  }

  static double _computeGridConfidence(
    List<double> beatsSec,
    List<double> peakLogits,
  ) {
    if (beatsSec.length < 8) return 0.0;
    final gaps = <double>[
      for (var i = 1; i < beatsSec.length; i++) beatsSec[i] - beatsSec[i - 1],
    ];
    final interval = _median(gaps);
    if (interval <= 0) return 0.0;
    final regularCount = gaps
        .where((g) => (g - interval).abs() <= interval * 0.1)
        .length;
    final regularity = regularCount / gaps.length;
    final medPeak = _median(peakLogits);
    final strength = 1.0 / (1.0 + math.exp(-(medPeak - 0.5)));
    return (0.35 + 0.4 * regularity + 0.25 * strength).clamp(0.0, 0.95);
  }

  static double _median(List<double> values) {
    if (values.isEmpty) return 0.0;
    final sorted = List<double>.from(values)..sort();
    return sorted[sorted.length ~/ 2];
  }

  static Float32List _upsample2xLinear(Float32List mono22050) {
    if (mono22050.isEmpty) return Float32List(0);
    final out = Float32List(mono22050.length * 2);
    for (var i = 0; i < mono22050.length - 1; i++) {
      final a = mono22050[i];
      final b = mono22050[i + 1];
      out[i * 2] = a;
      out[i * 2 + 1] = (a + b) * 0.5;
    }
    final last = mono22050.last;
    out[out.length - 2] = last;
    out[out.length - 1] = last;
    return out;
  }

  static final Map<int, Float64List> _hannCache = <int, Float64List>{};
  static final Float64List _cachedBeatMelFilterbank = _slaneyMelFilterbank(
    sampleRate: beatSampleRate.toDouble(),
    nFft: beatFftSize,
    nMels: beatMelCount,
    fMin: 30.0,
    fMax: 11000.0,
  );

  static Float64List _cachedHannWindow(int n) =>
      _hannCache.putIfAbsent(n, () => _hannWindow(n));

  static Float64List _hannWindow(int n) {
    final win = Float64List(n);
    final factor = (2.0 * math.pi) / n;
    for (var i = 0; i < n; i++) {
      win[i] = 0.5 * (1.0 - math.cos(factor * i));
    }
    return win;
  }

  static Float64List _slaneyMelFilterbank({
    required double sampleRate,
    required int nFft,
    required int nMels,
    required double fMin,
    required double fMax,
  }) {
    final halfBins = nFft ~/ 2 + 1;
    final melMin = _hzToSlaneyMel(fMin);
    final melMax = _hzToSlaneyMel(fMax);
    final melPoints = List<double>.generate(
      nMels + 2,
      (i) => _slaneyMelToHz(melMin + (melMax - melMin) * i / (nMels + 1)),
    );
    final fb = Float64List(nMels * halfBins);
    final fftFreqs = List<double>.generate(
      halfBins,
      (k) => (k * sampleRate) / nFft,
    );

    for (var m = 0; m < nMels; m++) {
      final left = melPoints[m];
      final center = melPoints[m + 1];
      final right = melPoints[m + 2];
      final enorm = 2.0 / math.max(1e-9, right - left);
      final row = m * halfBins;
      for (var k = 0; k < halfBins; k++) {
        final hz = fftFreqs[k];
        if (hz >= left && hz <= center && center > left) {
          fb[row + k] = ((hz - left) / (center - left)) * enorm;
        } else if (hz > center && hz <= right && right > center) {
          fb[row + k] = ((right - hz) / (right - center)) * enorm;
        }
      }
    }
    return fb;
  }

  static double _hzToSlaneyMel(double hz) {
    const fSp = 200.0 / 3.0;
    const minLogHz = 1000.0;
    const minLogMel = minLogHz / fSp;
    final logStep = math.log(6.4) / 27.0;
    if (hz >= minLogHz) {
      return minLogMel + math.log(hz / minLogHz) / logStep;
    }
    return hz / fSp;
  }

  static double _slaneyMelToHz(double mel) {
    const fSp = 200.0 / 3.0;
    const minLogHz = 1000.0;
    const minLogMel = minLogHz / fSp;
    final logStep = math.log(6.4) / 27.0;
    if (mel >= minLogMel) {
      return minLogHz * math.exp(logStep * (mel - minLogMel));
    }
    return fSp * mel;
  }
}

class _FftPlan {
  _FftPlan._(this.n, this._bitRev, this._cosTable, this._sinTable);

  final int n;
  final Int32List _bitRev;
  final Float64List _cosTable;
  final Float64List _sinTable;

  static final Map<int, _FftPlan> _cache = <int, _FftPlan>{};

  static _FftPlan forSize(int n) => _cache.putIfAbsent(n, () {
    final bitRev = Int32List(n);
    var j = 0;
    for (var i = 0; i < n; i++) {
      bitRev[i] = j;
      var bit = n >> 1;
      while ((j & bit) != 0) {
        j ^= bit;
        bit >>= 1;
      }
      j ^= bit;
    }
    final half = n >> 1;
    final cosT = Float64List(half);
    final sinT = Float64List(half);
    for (var i = 0; i < half; i++) {
      final angle = -2.0 * math.pi * i / n;
      cosT[i] = math.cos(angle);
      sinT[i] = math.sin(angle);
    }
    return _FftPlan._(n, bitRev, cosT, sinT);
  });

  void transform(Float64List re, Float64List im) {
    final n = this.n;
    for (var i = 0; i < n; i++) {
      final j = _bitRev[i];
      if (i < j) {
        final tr = re[i];
        final ti = im[i];
        re[i] = re[j];
        im[i] = im[j];
        re[j] = tr;
        im[j] = ti;
      }
    }
    for (var len = 2; len <= n; len <<= 1) {
      final halfLen = len >> 1;
      final step = n ~/ len;
      for (var i = 0; i < n; i += len) {
        for (var k = 0; k < halfLen; k++) {
          final twIdx = k * step;
          final wRe = _cosTable[twIdx];
          final wIm = _sinTable[twIdx];
          final evenIdx = i + k;
          final oddIdx = evenIdx + halfLen;
          final oRe = re[oddIdx];
          final oIm = im[oddIdx];
          final oddRe = oRe * wRe - oIm * wIm;
          final oddIm = oRe * wIm + oIm * wRe;
          re[oddIdx] = re[evenIdx] - oddRe;
          im[oddIdx] = im[evenIdx] - oddIm;
          re[evenIdx] += oddRe;
          im[evenIdx] += oddIm;
        }
      }
    }
  }
}
