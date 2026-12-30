import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

/// Estimated harmonic key using Krumhansl-Schmuckler profiles mapped onto the
/// Camelot wheel (`1A`..`12A` minor, `1B`..`12B` major).
class HarmonicKeyEstimate {
  const HarmonicKeyEstimate({
    required this.tonicIndex,
    required this.isMajor,
    required this.camelotCode,
    required this.confidence,
  });

  final int tonicIndex; // 0 = C, 1 = C#, ..., 11 = B
  final bool isMajor;
  final String camelotCode;
  final double confidence; // 0.0..1.0

  String get keyName {
    const names = [
      'C', 'C#', 'D', 'D#', 'E', 'F',
      'F#', 'G', 'G#', 'A', 'A#', 'B',
    ];
    return '${names[tonicIndex % 12]} ${isMajor ? 'Major' : 'Minor'}';
  }
}

/// Output of a single-pass shared STFT + 128-band log-mel spectrogram pass.
/// Feeds `Beat This! final0`, the 50 Hz vocal-activity envelope, and the
/// 12-bin chroma harmonic key estimator without any second neural model.
class SharedSpectrogramResult {
  const SharedSpectrogramResult({
    required this.melFlat,
    required this.frames,
    required this.mels,
    required this.frameRateHz,
    required this.vocalActivityCurve,
    required this.chroma12,
    required this.keyEstimate,
  });

  final Float32List melFlat;
  final int frames;
  final int mels;
  final double frameRateHz;
  final List<double> vocalActivityCurve;
  final List<double> chroma12;
  final HarmonicKeyEstimate keyEstimate;
}

/// Clean-room single-pass STFT -> 128-band log-mel + vocal envelope + 12-bin
/// chroma + Camelot wheel compatibility helper.
abstract final class SolsticeSharedDsp {
  static const String modelVersion = 'beat_this_final0_shared_spec_v2';

  static const int sampleRate = 22050;
  static const int nFft = 1024;
  static const int hopLength = 441; // 22050 / 441 = 50.0 fps exactly
  static const int nMels = 128;
  static const double frameRateHz = sampleRate / hopLength; // 50.0 Hz

  // Krumhansl-Schmuckler tonal hierarchy templates (C..B).
  static const List<double> _ksMajor = [
    6.35, 2.23, 3.48, 2.33, 4.38, 4.09,
    2.52, 5.19, 2.39, 3.66, 2.29, 2.88,
  ];
  static const List<double> _ksMinor = [
    6.33, 2.68, 3.52, 5.38, 2.60, 3.53,
    2.54, 4.75, 3.98, 2.69, 3.34, 3.17,
  ];

  // Camelot wheel codes indexed by tonic (0=C, 1=C#, ..., 11=B).
  static const List<String> _majorCamelot = [
    '8B', '3B', '10B', '5B', '12B', '7B',
    '2B', '9B', '4B', '11B', '6B', '1B',
  ];
  static const List<String> _minorCamelot = [
    '5A', '12A', '7A', '2A', '9A', '4A',
    '11A', '6A', '1A', '8A', '3A', '10A',
  ];

  /// Scores harmonic compatibility between two Camelot codes (`1A`..`12B`):
  /// - `1.00`: identical key
  /// - `0.90`: ±1 adjacent Camelot number or relative Major/Minor (`A <-> B`)
  /// - `0.65`: +2 / +7 energy boost
  /// - `0.25`: semitone/tritone clash
  static double camelotCompatibilityScore(String? keyA, String? keyB) {
    final parsedA = _parseCamelot(keyA);
    final parsedB = _parseCamelot(keyB);
    if (parsedA == null || parsedB == null) return 0.6;

    if (parsedA.number == parsedB.number && parsedA.letter == parsedB.letter) {
      return 1.0;
    }

    final rawDiff = (parsedA.number - parsedB.number).abs();
    final wheelDist = math.min(rawDiff, 12 - rawDiff);

    if (parsedA.letter == parsedB.letter && wheelDist == 1) {
      return 0.9;
    }
    if (parsedA.letter != parsedB.letter && wheelDist == 0) {
      return 0.9;
    }
    if (parsedA.letter == parsedB.letter &&
        (wheelDist == 2 || wheelDist == 5)) {
      // +7 mod 12 wraps to distance 5 on the 12-hour wheel.
      return 0.65;
    }
    if (wheelDist >= 5 || (parsedA.letter != parsedB.letter && wheelDist >= 2)) {
      return 0.25;
    }
    return 0.5;
  }

  static ({int number, String letter})? _parseCamelot(String? code) {
    if (code == null) return null;
    final clean = code.trim().toUpperCase();
    final m = RegExp(r'^(1[0-2]|[1-9])([AB])$').firstMatch(clean);
    if (m == null) return null;
    return (number: int.parse(m.group(1)!), letter: m.group(2)!);
  }

  /// Runs the shared STFT + 128-band log-mel + 50 Hz vocal-activity curve +
  /// 12-bin chroma pass inside a background Dart isolate.
  static Future<SharedSpectrogramResult> computeAsync(Float32List pcm) {
    if (pcm.isEmpty) {
      return Future.value(
        SharedSpectrogramResult(
          melFlat: Float32List(0),
          frames: 0,
          mels: nMels,
          frameRateHz: frameRateHz,
          vocalActivityCurve: const <double>[],
          chroma12: const <double>[0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0],
          keyEstimate: const HarmonicKeyEstimate(
            tonicIndex: 0,
            isMajor: true,
            camelotCode: '8B',
            confidence: 0.0,
          ),
        ),
      );
    }
    return Isolate.run(() => computeSync(pcm));
  }

  /// Synchronous shared STFT -> mel + vocal curve + chroma pipeline.
  static SharedSpectrogramResult computeSync(Float32List pcm) {
    final bins = nFft ~/ 2 + 1;
    final halfPad = nFft ~/ 2;
    final paddedLen = pcm.length + nFft;
    final frames = pcm.isEmpty
        ? 0
        : math.max(1, ((paddedLen - nFft) ~/ hopLength) + 1);

    final window = _hannWindow(nFft);
    final filterbank = _buildMelFilterbank(
      sampleRate: sampleRate,
      nFft: nFft,
      nMels: nMels,
      fMin: 30.0,
      fMax: 11000.0,
    );

    final melFlat = Float32List(frames * nMels);
    final rawVocal = List<double>.filled(frames, 0.0);
    final chromaSum = List<double>.filled(12, 0.0);
    final prevVocalMag = Float32List(bins);

    final re = Float64List(nFft);
    final im = Float64List(nFft);
    final mag = Float64List(bins);

    const hzPerBin = sampleRate / nFft;
    final subBassEnd = (200.0 / hzPerBin).floor().clamp(1, bins - 1);
    final vocalStart = (300.0 / hzPerBin).floor().clamp(1, bins - 1);
    final vocalEnd = (3400.0 / hzPerBin).ceil().clamp(vocalStart + 1, bins);
    final highHatStart = (6000.0 / hzPerBin).floor().clamp(1, bins - 1);
    final chromaStart = (65.0 / hzPerBin).floor().clamp(1, bins - 1);
    final chromaEnd = (2100.0 / hzPerBin).ceil().clamp(chromaStart + 1, bins);

    for (var f = 0; f < frames; f++) {
      final centerStart = f * hopLength - halfPad;
      for (var i = 0; i < nFft; i++) {
        final idx = centerStart + i;
        final sample = (idx >= 0 && idx < pcm.length) ? pcm[idx] : 0.0;
        re[i] = sample * window[i];
        im[i] = 0.0;
      }

      _fftInPlace(re, im);

      var subEnergy = 0.0;
      var vocalEnergy = 0.0;
      var highEnergy = 0.0;
      var vocalFlux = 0.0;

      for (var k = 0; k < bins; k++) {
        final m = math.sqrt(re[k] * re[k] + im[k] * im[k]);
        mag[k] = m;
        if (k < subBassEnd) {
          subEnergy += m;
        }
        if (k >= vocalStart && k < vocalEnd) {
          vocalEnergy += m;
          final delta = m - prevVocalMag[k];
          if (delta > 0) vocalFlux += delta;
          prevVocalMag[k] = m;
        }
        if (k >= highHatStart) {
          highEnergy += m;
        }
        if (k >= chromaStart && k < chromaEnd && m > 0.0) {
          final freq = k * hzPerBin;
          final midi = 69.0 + 12.0 * (math.log(freq / 440.0) / math.ln2);
          final pc = ((midi.round() % 12) + 12) % 12;
          chromaSum[pc] += m * m;
        }
      }

      // Compute normalized vocal-band activity ratio combined with positive
      // spectral flux in 300 Hz - 3.4 kHz vs sub-bass & hi-hat bands.
      final avgSub = subEnergy / math.max(1, subBassEnd);
      final avgVocal = vocalEnergy / math.max(1, vocalEnd - vocalStart);
      final avgHigh = highEnergy / math.max(1, bins - highHatStart);
      final broadbandRef = avgSub + avgHigh + 1e-6;
      final harmonicToBroadband = avgVocal / (avgVocal + broadbandRef);
      final fluxBoost = (vocalFlux / math.max(1, vocalEnd - vocalStart)) * 0.25;
      rawVocal[f] = avgVocal <= 1e-5
          ? 0.0
          : (harmonicToBroadband + fluxBoost.clamp(0.0, 0.35)).clamp(0.0, 1.0);

      // Project STFT magnitudes onto 128 log-mel bins for Beat This! final0.
      final base = f * nMels;
      for (var mel = 0; mel < nMels; mel++) {
        final weights = filterbank[mel];
        final startBin = weights.startBin;
        final w = weights.values;
        var sum = 0.0;
        for (var j = 0; j < w.length; j++) {
          sum += mag[startBin + j] * w[j];
        }
        melFlat[base + mel] = math.log(1.0 + 1000.0 * sum);
      }
    }

    final smoothedVocal = _smoothAndNormalizeCurve(rawVocal);
    final normChroma = _l2Normalize(chromaSum);
    final keyEstimate = estimateKeyFromChroma(normChroma);

    return SharedSpectrogramResult(
      melFlat: melFlat,
      frames: frames,
      mels: nMels,
      frameRateHz: frameRateHz,
      vocalActivityCurve: smoothedVocal,
      chroma12: normChroma,
      keyEstimate: keyEstimate,
    );
  }

  /// Estimates the harmonic key from a 12-bin chroma vector using
  /// Krumhansl-Schmuckler Pearson correlation against Major & Minor profiles.
  static HarmonicKeyEstimate estimateKeyFromChroma(List<double> chroma12) {
    if (chroma12.length < 12) {
      return const HarmonicKeyEstimate(
        tonicIndex: 0,
        isMajor: true,
        camelotCode: '8B',
        confidence: 0.0,
      );
    }
    final norm = _l2Normalize(chroma12);
    var totalEnergy = 0.0;
    for (final v in norm) {
      totalEnergy += v * v;
    }
    if (totalEnergy < 1e-8) {
      return const HarmonicKeyEstimate(
        tonicIndex: 0,
        isMajor: true,
        camelotCode: '8B',
        confidence: 0.0,
      );
    }

    var bestCorr = -2.0;
    var secondBestCorr = -2.0;
    var bestTonic = 0;
    var bestIsMajor = true;

    for (var tonic = 0; tonic < 12; tonic++) {
      final maj = _rotateCorrelate(norm, _ksMajor, tonic);
      if (maj > bestCorr) {
        secondBestCorr = bestCorr;
        bestCorr = maj;
        bestTonic = tonic;
        bestIsMajor = true;
      } else if (maj > secondBestCorr) {
        secondBestCorr = maj;
      }

      final min = _rotateCorrelate(norm, _ksMinor, tonic);
      if (min > bestCorr) {
        secondBestCorr = bestCorr;
        bestCorr = min;
        bestTonic = tonic;
        bestIsMajor = false;
      } else if (min > secondBestCorr) {
        secondBestCorr = min;
      }
    }

    final margin = (bestCorr - secondBestCorr).clamp(0.0, 1.0);
    final confidence =
        (((bestCorr + 1.0) * 0.5) * 0.65 + margin * 0.85).clamp(0.0, 1.0);
    final code = bestIsMajor
        ? _majorCamelot[bestTonic]
        : _minorCamelot[bestTonic];

    return HarmonicKeyEstimate(
      tonicIndex: bestTonic,
      isMajor: bestIsMajor,
      camelotCode: code,
      confidence: confidence,
    );
  }

  static double _rotateCorrelate(
    List<double> chroma,
    List<double> profile,
    int shift,
  ) {
    var meanC = 0.0;
    var meanP = 0.0;
    for (var i = 0; i < 12; i++) {
      meanC += chroma[i];
      meanP += profile[i];
    }
    meanC /= 12.0;
    meanP /= 12.0;

    var num = 0.0;
    var denC = 0.0;
    var denP = 0.0;
    for (var i = 0; i < 12; i++) {
      final dc = chroma[(i + shift) % 12] - meanC;
      final dp = profile[i] - meanP;
      num += dc * dp;
      denC += dc * dc;
      denP += dp * dp;
    }
    final den = math.sqrt(denC * denP);
    return den <= 1e-12 ? 0.0 : num / den;
  }

  static List<double> _l2Normalize(List<double> vec) {
    var sq = 0.0;
    for (final v in vec) {
      sq += v * v;
    }
    if (sq <= 1e-12) {
      return List<double>.filled(vec.length, 0.0);
    }
    final inv = 1.0 / math.sqrt(sq);
    return vec.map((v) => v * inv).toList(growable: false);
  }

  static List<double> _smoothAndNormalizeCurve(List<double> raw) {
    if (raw.isEmpty) return const <double>[];
    final out = List<double>.filled(raw.length, 0.0);
    const radius = 3;
    var maxVal = 0.0;
    for (var i = 0; i < raw.length; i++) {
      final from = math.max(0, i - radius);
      final to = math.min(raw.length - 1, i + radius);
      var sum = 0.0;
      for (var j = from; j <= to; j++) {
        sum += raw[j];
      }
      final avg = sum / (to - from + 1);
      out[i] = avg;
      if (avg > maxVal) maxVal = avg;
    }
    if (maxVal < 1e-4) {
      return List<double>.filled(raw.length, 0.0);
    }
    // Preserve genuine low-energy silence vs sustained vocal presence.
    final scale = maxVal > 0.35 ? maxVal : 0.35;
    for (var i = 0; i < out.length; i++) {
      out[i] = (out[i] / scale).clamp(0.0, 1.0);
    }
    return out;
  }

  static Float64List _hannWindow(int size) {
    final w = Float64List(size);
    for (var i = 0; i < size; i++) {
      w[i] = 0.5 * (1.0 - math.cos((2.0 * math.pi * i) / (size - 1)));
    }
    return w;
  }

  static List<_SparseMelFilter> _buildMelFilterbank({
    required int sampleRate,
    required int nFft,
    required int nMels,
    required double fMin,
    required double fMax,
  }) {
    double hzToMel(double hz) => 2595.0 * (math.log(1.0 + hz / 700.0) / math.ln10);
    double melToHz(double mel) => 700.0 * (math.pow(10.0, mel / 2595.0) - 1.0);

    final melMin = hzToMel(fMin);
    final melMax = hzToMel(fMax);
    final bins = nFft ~/ 2 + 1;
    final binStep = sampleRate / nFft;

    final melPoints = List<double>.generate(
      nMels + 2,
      (i) => melToHz(melMin + (melMax - melMin) * i / (nMels + 1)),
      growable: false,
    );

    final filters = <_SparseMelFilter>[];
    for (var m = 0; m < nMels; m++) {
      final fLeft = melPoints[m];
      final fCenter = melPoints[m + 1];
      final fRight = melPoints[m + 2];

      final startBin = (fLeft / binStep).floor().clamp(0, bins - 1);
      final endBin = (fRight / binStep).ceil().clamp(startBin + 1, bins);
      final values = Float64List(endBin - startBin);
      for (var k = startBin; k < endBin; k++) {
        final hz = k * binStep;
        double w = 0.0;
        if (hz >= fLeft && hz <= fCenter && fCenter > fLeft) {
          w = (hz - fLeft) / (fCenter - fLeft);
        } else if (hz > fCenter && hz <= fRight && fRight > fCenter) {
          w = (fRight - hz) / (fRight - fCenter);
        }
        // Slaney-like width normalization for stable band magnitudes.
        final norm = 2.0 / math.max(1.0, fRight - fLeft);
        values[k - startBin] = w * norm;
      }
      filters.add(_SparseMelFilter(startBin: startBin, values: values));
    }
    return filters;
  }

  /// Iterative radix-2 Cooley-Tukey FFT (in-place).
  static void _fftInPlace(Float64List re, Float64List im) {
    final n = re.length;
    var j = 0;
    for (var i = 1; i < n; i++) {
      var bit = n >> 1;
      for (; (j & bit) != 0; bit >>= 1) {
        j ^= bit;
      }
      j ^= bit;
      if (i < j) {
        final tr = re[i];
        re[i] = re[j];
        re[j] = tr;
        final ti = im[i];
        im[i] = im[j];
        im[j] = ti;
      }
    }

    for (var len = 2; len <= n; len <<= 1) {
      final ang = -2.0 * math.pi / len;
      final wlenRe = math.cos(ang);
      final wlenIm = math.sin(ang);
      final half = len >> 1;
      for (var i = 0; i < n; i += len) {
        var wRe = 1.0;
        var wIm = 0.0;
        for (var k = 0; k < half; k++) {
          final uRe = re[i + k];
          final uIm = im[i + k];
          final vRe = re[i + k + half] * wRe - im[i + k + half] * wIm;
          final vIm = re[i + k + half] * wIm + im[i + k + half] * wRe;
          re[i + k] = uRe + vRe;
          im[i + k] = uIm + vIm;
          re[i + k + half] = uRe - vRe;
          im[i + k + half] = uIm - vIm;
          final nextRe = wRe * wlenRe - wIm * wlenIm;
          wIm = wRe * wlenIm + wIm * wlenRe;
          wRe = nextRe;
        }
      }
    }
  }
}

class _SparseMelFilter {
  const _SparseMelFilter({required this.startBin, required this.values});

  final int startBin;
  final Float64List values;
}
