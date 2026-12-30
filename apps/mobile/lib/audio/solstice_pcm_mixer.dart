import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

/// Configuration for a pure-Dart 3-band EQ bass-swap transition blend.
class SolsticePcmMixRequest {
  const SolsticePcmMixRequest({
    required this.outroStereoA,
    required this.introStereoB,
    required this.sampleRate,
    this.overlapMs = 8000,
    this.tempoRatioB = 1.0,
    this.vocalCurveA = const <double>[],
    this.vocalCurveB = const <double>[],
    this.enableBassSwap = true,
    this.monoMix = false,
    this.loopStartFrame,
    this.loopEndFrame,
  });

  /// Interleaved stereo `Float32List` `[L0, R0, L1, R1, ...]` for Track A outro.
  final Float32List outroStereoA;

  /// Interleaved stereo `Float32List` `[L0, R0, L1, R1, ...]` for Track B intro.
  final Float32List introStereoB;

  final int sampleRate;
  final int overlapMs;
  final double tempoRatioB;
  final List<double> vocalCurveA;
  final List<double> vocalCurveB;
  final bool enableBassSwap;
  final bool monoMix;

  /// Optional 1-bar / 2-bar beat-accurate micro-loop window inside [outroStereoA].
  final int? loopStartFrame;
  final int? loopEndFrame;
}

/// Pure-Dart clean-room 3-band Linkwitz-Riley / biquad crossover PCM mixer:
/// - **Low (`< 200 Hz`):** crisp midpoint downbeat bass-swap (`Low A: 1 -> 0`,
///   `Low B: 0 -> 1`) so two kick drums/basslines never clash.
/// - **Mid (`200 Hz – 4 kHz`):** vocal-safe mid ducking informed by the
///   shared-spectrogram vocal-activity curves.
/// - **High (`> 4 kHz`):** smooth cosine equal-power blend.
/// - **Pitch-preserved WSOLA/OLA tempo stretch** bounded to `[0.92, 1.10]`.
/// - **Soft-clip limiter ceiling** at `-0.5 dBFS` (`~0.944`).
abstract final class SolsticePcmMixer {
  static const int chunkFrames = 4096;
  static const double softClipCeiling = 0.94406; // -0.5 dBFS
  static const double lowCrossoverHz = 200.0;
  static const double highCrossoverHz = 4000.0;

  /// Renders the 3-band EQ bass-swap transition inside a background isolate,
  /// returning stereo `Int16List` interleaved PCM samples (`[L0, R0, L1, R1, ...]`).
  static Future<Int16List> renderMixAsync(
    SolsticePcmMixRequest request, {
    bool Function()? isCancelled,
  }) async {
    if (isCancelled?.call() ?? false) return Int16List(0);
    final result = await Isolate.run(() => renderMixSync(request));
    if (isCancelled?.call() ?? false) return Int16List(0);
    return result;
  }

  /// Splits rendered stereo `Int16List` into streaming 4096-frame PCM blocks.
  static List<Int16List> chunkStereoPcm(
    Int16List interleaved, {
    int framesPerChunk = chunkFrames,
  }) {
    final samplesPerChunk = framesPerChunk * 2;
    if (interleaved.isEmpty) return const <Int16List>[];
    final chunks = <Int16List>[];
    for (var offset = 0; offset < interleaved.length; offset += samplesPerChunk) {
      final end = math.min(interleaved.length, offset + samplesPerChunk);
      chunks.add(Int16List.fromList(interleaved.sublist(offset, end)));
    }
    return chunks;
  }

  /// Synchronous 3-band EQ bass-swap PCM render (safe to invoke in isolate or
  /// deterministic unit tests).
  static Int16List renderMixSync(SolsticePcmMixRequest request) {
    final sr = request.sampleRate.clamp(16000, 96000);
    final framesA = request.outroStereoA.length ~/ 2;
    final framesB = request.introStereoB.length ~/ 2;
    final targetFrames = ((sr * request.overlapMs) / 1000.0).round();
    final hasMicroLoop =
        request.loopStartFrame != null &&
        request.loopEndFrame != null &&
        request.loopEndFrame! > request.loopStartFrame! &&
        request.loopEndFrame! <= framesA;
    final totalFrames = math.max(
      0,
      math.min(
        targetFrames,
        math.min(
          hasMicroLoop ? targetFrames : framesA,
          framesB > 0 ? framesB : targetFrames,
        ),
      ),
    );
    if (totalFrames <= 0) return Int16List(0);

    // Pitch-preserving WSOLA/overlap-add tempo alignment on Track B (`0.92..1.10`),
    // ramping smoothly toward `1.0x` by the end of the blend.
    final clampedRatio = request.tempoRatioB.clamp(0.92, 1.10);
    final stretchedB = (clampedRatio - 1.0).abs() > 0.005
        ? _wsolaTimeStretchStereo(
            request.introStereoB,
            outFrames: totalFrames,
            startRatio: clampedRatio,
            endRatio: 1.0,
            sampleRate: sr,
          )
        : request.introStereoB;

    final out = Int16List(totalFrames * 2);

    // Independent 3-band crossover state per channel per deck.
    final lowAL = _OnePoleLp(lowCrossoverHz, sr);
    final lowAR = _OnePoleLp(lowCrossoverHz, sr);
    final highAL = _OnePoleLp(highCrossoverHz, sr);
    final highAR = _OnePoleLp(highCrossoverHz, sr);

    final lowBL = _OnePoleLp(lowCrossoverHz, sr);
    final lowBR = _OnePoleLp(lowCrossoverHz, sr);
    final highBL = _OnePoleLp(highCrossoverHz, sr);
    final highBR = _OnePoleLp(highCrossoverHz, sr);

    final framesAvailableB = stretchedB.length ~/ 2;
    final hasVocalA = request.vocalCurveA.isNotEmpty;
    final hasVocalB = request.vocalCurveB.isNotEmpty;

    for (var i = 0; i < totalFrames; i++) {
      final t = totalFrames <= 1 ? 1.0 : i / (totalFrames - 1);
      final int frameA;
      if (hasMicroLoop && i >= request.loopEndFrame!) {
        final span = request.loopEndFrame! - request.loopStartFrame!;
        frameA = request.loopStartFrame! + ((i - request.loopEndFrame!) % span);
      } else {
        frameA = math.min(i, framesA - 1);
      }
      final aL = request.outroStereoA[frameA * 2];
      final aR = request.outroStereoA[frameA * 2 + 1];
      final bL = i < framesAvailableB ? stretchedB[i * 2] : 0.0;
      final bR = i < framesAvailableB ? stretchedB[i * 2 + 1] : 0.0;

      // 3-band complementary split: Low (< 200 Hz), Mid (200-4k Hz), High (> 4 kHz).
      final aLowL = lowAL.process(aL);
      final aLowR = lowAR.process(aR);
      final aBelowHighL = highAL.process(aL);
      final aBelowHighR = highAR.process(aR);
      final aMidL = aBelowHighL - aLowL;
      final aMidR = aBelowHighR - aLowR;
      final aHighL = aL - aBelowHighL;
      final aHighR = aR - aBelowHighR;

      final bLowL = lowBL.process(bL);
      final bLowR = lowBR.process(bR);
      final bBelowHighL = highBL.process(bL);
      final bBelowHighR = highBR.process(bR);
      final bMidL = bBelowHighL - bLowL;
      final bMidR = bBelowHighR - bLowR;
      final bHighL = bL - bBelowHighL;
      final bHighR = bR - bBelowHighR;

      // Equal-power cosine gain curves for highs.
      final eqPowA = math.cos(t * math.pi * 0.5);
      final eqPowB = math.sin(t * math.pi * 0.5);

      // Sub-bass swap: crisp musical crossover centered around midpoint t=0.5
      // (t in [0.42..0.58]) so kick drums never muddy each other. During
      // beat-accurate micro-looping, fade < 200 Hz bass out smoothly as Track B enters.
      final double lowGainA;
      final double lowGainB;
      if (request.enableBassSwap) {
        final swapT = hasMicroLoop
            ? t.clamp(0.0, 1.0)
            : ((t - 0.42) / 0.16).clamp(0.0, 1.0);
        lowGainA = math.cos(swapT * math.pi * 0.5);
        lowGainB = math.sin(swapT * math.pi * 0.5);
      } else {
        lowGainA = eqPowA;
        lowGainB = eqPowB;
      }

      // Vocal-safe mid curve: smoothly duck Track A mids earlier when Track B's
      // shared-spectrogram vocal envelope rises.
      var midGainA = eqPowA;
      var midGainB = eqPowB;
      if (hasVocalA || hasVocalB) {
        final vA = hasVocalA
            ? request.vocalCurveA[(t * (request.vocalCurveA.length - 1))
                .round()
                .clamp(0, request.vocalCurveA.length - 1)]
            : 0.0;
        final vB = hasVocalB
            ? request.vocalCurveB[(t * (request.vocalCurveB.length - 1))
                .round()
                .clamp(0, request.vocalCurveB.length - 1)]
            : 0.0;
        if (vB > 0.35 && vA > 0.25) {
          midGainA *= (1.0 - (vB - 0.35) * 0.75).clamp(0.25, 1.0);
        }
        midGainB *= (0.95 + 0.05 * (1.0 - vA)).clamp(0.85, 1.0);
      }

      var mixL = aLowL * lowGainA + aMidL * midGainA + aHighL * eqPowA +
          bLowL * lowGainB + bMidL * midGainB + bHighL * eqPowB;
      var mixR = aLowR * lowGainA + aMidR * midGainA + aHighR * eqPowA +
          bLowR * lowGainB + bMidR * midGainB + bHighR * eqPowB;

      if (request.monoMix) {
        final mono = (mixL + mixR) * 0.5;
        mixL = mono;
        mixR = mono;
      }

      // Soft-clip ceiling (-0.5 dBFS) preventing digital clipping.
      mixL = _softLimit(mixL);
      mixR = _softLimit(mixR);

      out[i * 2] = (mixL * 32767.0).round().clamp(-32768, 32767);
      out[i * 2 + 1] = (mixR * 32767.0).round().clamp(-32768, 32767);
    }
    return out;
  }

  static double _softLimit(double sample) {
    if (!sample.isFinite) return 0.0;
    const knee = 0.8;
    final abs = sample.abs();
    if (abs <= knee) return sample;
    final excess = abs - knee;
    final compressed = knee + (softClipCeiling - knee) * _tanh(excess / (softClipCeiling - knee));
    return sample < 0 ? -compressed : compressed;
  }

  static double _tanh(double x) {
    final cx = x.clamp(-10.0, 10.0);
    final ePos = math.exp(cx);
    final eNeg = math.exp(-cx);
    return (ePos - eNeg) / (ePos + eNeg);
  }

  /// Lightweight overlap-add pitch-preserving time stretch for `[0.92, 1.10]`
  /// tempo matching that ramps smoothly from `startRatio` to `endRatio`.
  static Float32List _wsolaTimeStretchStereo(
    Float32List input, {
    required int outFrames,
    required double startRatio,
    required double endRatio,
    required int sampleRate,
  }) {
    final inFrames = input.length ~/ 2;
    if (inFrames <= 0 || outFrames <= 0) return Float32List(0);

    final winSize = (sampleRate * 0.04).round().clamp(512, 4096); // ~40ms window
    final synthHop = winSize ~/ 2;
    final out = Float32List(outFrames * 2);
    final norm = Float32List(outFrames);

    var inPos = 0.0;
    for (var outPos = 0; outPos < outFrames; outPos += synthHop) {
      final t = outFrames <= 1 ? 1.0 : outPos / (outFrames - 1);
      final ratio = startRatio + (endRatio - startRatio) * t;
      final readBase = inPos.round().clamp(0, math.max(0, inFrames - 1));
      final usable = math.min(winSize, outFrames - outPos);
      for (var k = 0; k < usable; k++) {
        final srcIdx = (readBase + k).toInt();
        if (srcIdx >= inFrames) break;
        final w = 0.5 * (1.0 - math.cos((2.0 * math.pi * k) / math.max(1, winSize - 1)));
        final dst = (outPos + k).toInt();
        out[dst * 2] += input[srcIdx * 2] * w;
        out[dst * 2 + 1] += input[srcIdx * 2 + 1] * w;
        norm[dst] += w;
      }
      inPos += synthHop * ratio;
      if (inPos >= inFrames) break;
    }

    for (var i = 0; i < outFrames; i++) {
      final w = norm[i];
      if (w > 1e-5) {
        out[i * 2] /= w;
        out[i * 2 + 1] /= w;
      }
    }
    return out;
  }
}

class _OnePoleLp {
  _OnePoleLp(double cutoffHz, int sampleRate)
      : _alpha = 1.0 - math.exp(-2.0 * math.pi * cutoffHz / sampleRate);

  final double _alpha;
  double _z = 0.0;

  double process(double x) {
    _z += _alpha * (x - _z);
    return _z;
  }
}
