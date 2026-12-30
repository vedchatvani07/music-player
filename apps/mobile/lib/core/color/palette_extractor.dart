import 'dart:collection';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:dio/dio.dart';
import 'package:flutter/painting.dart';

/// Full extracted album palette containing a primary OLED-legible [accent],
/// distinct [secondary] companion, and 5 brightness-sorted tones [c1ToC5].
class ExtractedPalette {
  const ExtractedPalette({
    required this.accent,
    required this.secondary,
    required this.c1ToC5,
    required this.isMonochrome,
  });

  final Color accent;
  final Color secondary;
  final List<Color> c1ToC5;
  final bool isMonochrome;

  Color get c1 => c1ToC5[0];
  Color get c2 => c1ToC5[1];
  Color get c3 => c1ToC5[2];
  Color get c4 => c1ToC5[3];
  Color get c5 => c1ToC5[4];

  /// Neutral White & Silver palette returned for monochrome / B&W covers.
  static const ExtractedPalette monochrome = ExtractedPalette(
    accent: Color(0xFFFFFFFF),
    secondary: Color(0xFFD4D4D8),
    c1ToC5: <Color>[
      Color(0xFFFFFFFF),
      Color(0xFFE4E4E7),
      Color(0xFFD4D4D8),
      Color(0xFFA1A1AA),
      Color(0xFF71717A),
    ],
    isMonochrome: true,
  );
}

class _BucketAccum {
  int count = 0;
  double sumR = 0;
  double sumG = 0;
  double sumB = 0;
  double sumSat = 0;
}

/// Top-level function runnable inside `Isolate.run(...)` computing Desktop's
/// 40x40 12-hue-bucket palette with monochrome White & Silver detection.
ExtractedPalette _extractPaletteFromRgbaIsolate(Uint8List rgbaBytes) {
  if (rgbaBytes.length < 4) {
    return ExtractedPalette.monochrome;
  }

  final buckets = List<_BucketAccum>.generate(12, (_) => _BucketAccum());
  var validPixels = 0;
  var totalSaturation = 0.0;

  for (var i = 0; i + 3 < rgbaBytes.length; i += 4) {
    final r = rgbaBytes[i];
    final g = rgbaBytes[i + 1];
    final b = rgbaBytes[i + 2];
    final a = rgbaBytes[i + 3];
    if (a < 128) continue;

    validPixels++;
    final rn = r / 255.0;
    final gn = g / 255.0;
    final bn = b / 255.0;
    final maxC = math.max(rn, math.max(gn, bn));
    final minC = math.min(rn, math.min(gn, bn));
    final l = (maxC + minC) * 0.5;
    final d = maxC - minC;

    double s = 0.0;
    if (d > 0.0001) {
      s = l > 0.5 ? d / (2.0 - maxC - minC) : d / (maxC + minC);
    }
    totalSaturation += s;

    // Ignore extreme darkness (< 12%) and blown-out highlights (> 92%).
    if (l < 0.12 || l > 0.92) continue;
    // Skip near-achromatic pixels so neutral backgrounds never pollute hues.
    if (s < 0.08 || d < 0.03) continue;

    double h;
    if (maxC == rn) {
      h = ((gn - bn) / d + (gn < bn ? 6.0 : 0.0)) * 60.0;
    } else if (maxC == gn) {
      h = ((bn - rn) / d + 2.0) * 60.0;
    } else {
      h = ((rn - gn) / d + 4.0) * 60.0;
    }

    final bucketIndex = ((h % 360.0) / 30.0).floor().clamp(0, 11);
    final acc = buckets[bucketIndex];
    acc.count++;
    acc.sumR += r;
    acc.sumG += g;
    acc.sumB += b;
    acc.sumSat += s;
  }

  if (validPixels == 0) {
    return ExtractedPalette.monochrome;
  }

  final avgSaturation = totalSaturation / validPixels;
  if (avgSaturation < 0.08) {
    return ExtractedPalette.monochrome;
  }

  final scored = <({int idx, int count, double avgSat, double score, Color rawColor})>[];
  for (var idx = 0; idx < 12; idx++) {
    final acc = buckets[idx];
    if (acc.count == 0) continue;
    final avgSat = acc.sumSat / acc.count;
    final score = acc.count * avgSat;
    final r = (acc.sumR / acc.count).round().clamp(0, 255);
    final g = (acc.sumG / acc.count).round().clamp(0, 255);
    final b = (acc.sumB / acc.count).round().clamp(0, 255);
    scored.add((
      idx: idx,
      count: acc.count,
      avgSat: avgSat,
      score: score,
      rawColor: Color.fromARGB(255, r, g, b),
    ));
  }

  if (scored.isEmpty) {
    return ExtractedPalette.monochrome;
  }

  scored.sort((a, b) => b.score.compareTo(a.score));
  final topBuckets = scored.take(5).toList();

  // Accent = brightest / most saturated among top buckets, normalized for OLED.
  var accentCandidate = topBuckets.first;
  var bestVibrancy = -1.0;
  for (final bucket in topBuckets) {
    final hsl = HSLColor.fromColor(bucket.rawColor);
    final vibrancy = hsl.saturation * 0.7 + hsl.lightness * 0.3;
    if (vibrancy > bestVibrancy) {
      bestVibrancy = vibrancy;
      accentCandidate = bucket;
    }
  }

  final accent = _normalizeChromaticColor(accentCandidate.rawColor);

  // Secondary = distinct second-strongest bucket or harmonious companion.
  final secondaryRaw = topBuckets.length >= 2
      ? topBuckets
          .firstWhere(
            (b) => b.idx != accentCandidate.idx,
            orElse: () => topBuckets[1],
          )
          .rawColor
      : null;

  final normalizedSecondary = secondaryRaw != null
      ? _normalizeChromaticColor(secondaryRaw)
      : _deriveHarmoniousCompanion(accent);

  final pair = resolveDistinctPair(
    accent,
    normalizedSecondary,
    isCustomColors: false,
  );

  // Build 5 tones (c1..c5) sorted from brightest to darkest perceptual luminance.
  final rawTones = <Color>[
    for (final b in topBuckets) _normalizeLivingColor(b.rawColor),
  ];
  var step = 0;
  while (rawTones.length < 5) {
    final seed = HSLColor.fromColor(rawTones[step % topBuckets.length]);
    final shiftedHue = (seed.hue + (step.isEven ? 18.0 : -18.0)) % 360.0;
    final shiftedLight = (seed.lightness + (step.isEven ? 0.14 : -0.14))
        .clamp(0.22, 0.82);
    rawTones.add(
      seed.withHue(shiftedHue).withLightness(shiftedLight).toColor(),
    );
    step++;
  }

  rawTones.sort((a, b) => _luma(b).compareTo(_luma(a)));

  return ExtractedPalette(
    accent: pair.$1,
    secondary: pair.$2,
    c1ToC5: List<Color>.unmodifiable(rawTones.take(5)),
    isMonochrome: false,
  );
}

double _luma(Color c) {
  return 0.299 * c.r + 0.587 * c.g + 0.114 * c.b;
}

Color _normalizeChromaticColor(Color raw) {
  final hsl = HSLColor.fromColor(raw);
  if (hsl.saturation < 0.08) {
    return const Color(0xFFFFFFFF);
  }
  final boostedSat = hsl.saturation.clamp(0.70, 0.96);
  final normLight = hsl.lightness < 0.34
      ? (0.42 + hsl.lightness * 0.25).clamp(0.40, 0.64)
      : hsl.lightness.clamp(0.40, 0.64);
  return hsl.withSaturation(boostedSat).withLightness(normLight).toColor();
}

Color _normalizeLivingColor(Color raw) {
  final hsl = HSLColor.fromColor(raw);
  final sat = hsl.saturation.clamp(0.45, 0.92);
  final light = hsl.lightness.clamp(0.26, 0.74);
  return hsl.withSaturation(sat).withLightness(light).toColor();
}

Color _deriveHarmoniousCompanion(Color primary) {
  final hsl = HSLColor.fromColor(primary);
  if (hsl.saturation < 0.15) return const Color(0xFFD4D4D8);
  return hsl
      .withHue((hsl.hue + 24.0) % 360.0)
      .withSaturation((hsl.saturation * 1.05).clamp(0.0, 1.0))
      .withLightness((hsl.lightness + 0.12).clamp(0.42, 0.72))
      .toColor();
}

/// Ensures two album-extracted AURØ colors remain visually distinct without ever
/// altering user-chosen custom colors (port of Desktop `resolveDistinctAuroColors`).
(Color, Color) resolveDistinctPair(
  Color color1,
  Color color2, {
  required bool isCustomColors,
}) {
  if (isCustomColors) {
    return (color1, color2);
  }
  final hsl1 = HSLColor.fromColor(color1);
  final hsl2 = HSLColor.fromColor(color2);

  if (hsl1.saturation < 0.12 && hsl2.saturation < 0.12) {
    return (
      ExtractedPalette.monochrome.accent,
      ExtractedPalette.monochrome.secondary,
    );
  }

  final rawHueDiff = (hsl1.hue - hsl2.hue).abs();
  final hueDiff = math.min(rawHueDiff, 360.0 - rawHueDiff);
  final lightDiff = (hsl1.lightness - hsl2.lightness).abs();

  if (hueDiff < 22.0 && lightDiff < 0.18) {
    final shiftedHue = (hsl1.hue + 44.0) % 360.0;
    final pairedSat = (hsl1.saturation + 0.08).clamp(0.74, 0.95);
    final pairedLight = (hsl1.lightness < 0.48
            ? hsl1.lightness + 0.16
            : hsl1.lightness - 0.04)
        .clamp(0.48, 0.68);
    final companion = HSLColor.fromAHSL(
      1.0,
      shiftedHue,
      pairedSat,
      pairedLight,
    ).toColor();
    return (color1, companion);
  }

  return (color1, color2);
}

/// Unified 40x40 Isolate Color Engine for AURØ Edge Lighting & Living Cover.
class PaletteExtractor {
  PaletteExtractor._();

  static const int sampleDimension = 48;
  static const int maxMemoryCacheEntries = 200;

  static final LinkedHashMap<String, ExtractedPalette> _cache =
      LinkedHashMap<String, ExtractedPalette>();

  /// Synchronously looks up a previously extracted palette for [trackId] or
  /// [artworkUrl].
  static ExtractedPalette? cachedPalette({
    String? trackId,
    String? artworkUrl,
  }) {
    final keys = _candidateKeys(trackId: trackId, artworkUrl: artworkUrl);
    for (final key in keys) {
      final found = _cache.remove(key);
      if (found != null) {
        _cache[key] = found;
        return found;
      }
    }
    return null;
  }

  /// Clears all cached palettes (useful for tests).
  static void clearCache() => _cache.clear();

  /// Pure synchronous extraction for deterministic unit testing and fallback.
  static ExtractedPalette extractFromRgba(Uint8List rgbaBytes) {
    return _extractPaletteFromRgbaIsolate(rgbaBytes);
  }

  /// Executes the 12-hue-bucket palette computation off the UI thread via
  /// `Isolate.run`.
  static Future<ExtractedPalette> extractFromRgbaAsync(
    Uint8List rgbaBytes, {
    String? cacheKey,
  }) async {
    if (cacheKey != null) {
      final hit = cachedPalette(artworkUrl: cacheKey);
      if (hit != null) return hit;
    }
    final result = await Isolate.run(
      () => _extractPaletteFromRgbaIsolate(rgbaBytes),
    );
    if (cacheKey != null) {
      _putCache(cacheKey, result);
    }
    return result;
  }

  /// Decodes raw compressed image bytes to a 40x40 RGBA bitmap and runs
  /// hue-bucket scoring in a background isolate.
  static Future<ExtractedPalette> extractFromBytes(
    Uint8List encodedBytes, {
    String? trackId,
    String? artworkUrl,
  }) async {
    if (encodedBytes.isEmpty) {
      return ExtractedPalette.monochrome;
    }
    ui.Codec? codec;
    ui.FrameInfo? frame;
    try {
      codec = await ui.instantiateImageCodec(
        encodedBytes,
        targetWidth: sampleDimension,
        targetHeight: sampleDimension,
      );
      frame = await codec.getNextFrame();
      final byteData = await frame.image.toByteData(
        format: ui.ImageByteFormat.rawRgba,
      );
      if (byteData == null) {
        return ExtractedPalette.monochrome;
      }
      final rgba = Uint8List.fromList(byteData.buffer.asUint8List());
      final palette = await Isolate.run(
        () => _extractPaletteFromRgbaIsolate(rgba),
      );
      _storeKeys(palette, trackId: trackId, artworkUrl: artworkUrl);
      return palette;
    } catch (_) {
      return ExtractedPalette.monochrome;
    } finally {
      frame?.image.dispose();
      codec?.dispose();
    }
  }

  /// Fetches and extracts a 48x48 palette for [artworkUrl] (or [localPath]),
  /// caching by both [trackId] and [artworkUrl]. Never throws.
  static Future<ExtractedPalette> extractForTrack({
    String? trackId,
    String? artworkUrl,
    String? localPath,
    Dio? dio,
  }) async {
    final preferredLocal = localPath?.trim() ?? '';
    final existing = cachedPalette(
      trackId: trackId,
      artworkUrl: preferredLocal.isNotEmpty ? preferredLocal : artworkUrl,
    );
    if (existing != null) return existing;

    final source = preferredLocal.isNotEmpty
        ? preferredLocal
        : (artworkUrl?.trim() ?? '');
    if (source.isEmpty) {
      return ExtractedPalette.monochrome;
    }

    try {
      var bytes = await _loadBytes(source, dio: dio);
      if ((bytes == null || bytes.isEmpty) &&
          preferredLocal.isNotEmpty &&
          artworkUrl != null &&
          artworkUrl.trim().isNotEmpty) {
        bytes = await _loadBytes(artworkUrl.trim(), dio: dio);
      }
      if (bytes == null || bytes.isEmpty) {
        return ExtractedPalette.monochrome;
      }
      return await extractFromBytes(
        bytes,
        trackId: trackId,
        artworkUrl: source,
      );
    } catch (_) {
      return ExtractedPalette.monochrome;
    }
  }

  static Future<Uint8List?> _loadBytes(String source, {Dio? dio}) async {
    if (source.startsWith('http://') || source.startsWith('https://')) {
      Future<Uint8List?> fetchWith(Dio client) async {
        final resp = await client.get<List<int>>(
          source,
          options: Options(responseType: ResponseType.bytes),
        );
        final data = resp.data;
        if (data == null || data.isEmpty) return null;
        return Uint8List.fromList(data);
      }

      if (dio != null) {
        try {
          return await fetchWith(dio);
        } catch (_) {
          // Fall back once to a fresh short-lived Dio if an injected client
          // was closed or had a stale keep-alive socket.
        }
      }
      final fresh = Dio(
        BaseOptions(
          connectTimeout: const Duration(seconds: 4),
          receiveTimeout: const Duration(seconds: 4),
        ),
      );
      try {
        return await fetchWith(fresh);
      } finally {
        fresh.close(force: true);
      }
    }

    final path = source.startsWith('file://')
        ? Uri.parse(source).toFilePath()
        : source;
    final file = File(path);
    if (!await file.exists()) return null;
    return file.readAsBytes();
  }

  static List<String> _candidateKeys({String? trackId, String? artworkUrl}) {
    final cleanTrack = trackId?.trim() ?? '';
    final cleanArt = artworkUrl?.trim() ?? '';
    final keys = <String>[];
    if (cleanTrack.isNotEmpty && cleanArt.isNotEmpty) {
      keys.add('track:$cleanTrack|$cleanArt');
    }
    if (cleanArt.isNotEmpty) {
      keys.add('art:$cleanArt');
    }
    if (cleanTrack.isNotEmpty) {
      keys.add('trackOnly:$cleanTrack');
    }
    return keys;
  }

  static void _storeKeys(
    ExtractedPalette palette, {
    String? trackId,
    String? artworkUrl,
  }) {
    for (final key in _candidateKeys(trackId: trackId, artworkUrl: artworkUrl)) {
      _putCache(key, palette);
    }
  }

  static void _putCache(String key, ExtractedPalette value) {
    _cache.remove(key);
    _cache[key] = value;
    while (_cache.length > maxMemoryCacheEntries) {
      _cache.remove(_cache.keys.first);
    }
  }
}
