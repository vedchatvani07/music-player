import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:dio/dio.dart';
import 'package:flutter/painting.dart';

/// Restrained single-accent color extractor ported from Desktop's 18-bin
/// hue-bucket algorithm (`colorExtractor.ts`), enforcing an OLED-legible
/// lightness floor (`>= 0.52` lightness for chromatic hues, `#FFFFFF` for
/// monochrome/dark covers).
class CoverAccentExtractor {
  CoverAccentExtractor._();

  static const Color neutralAccent = Color(0xFFFFFFFF);
  static final Map<String, Color> _cache = <String, Color>{};
  static final Map<String, List<Color>> _paletteCache =
      <String, List<Color>>{};

  static Color? cachedAccentFor(String? artworkUrl) {
    if (artworkUrl == null || artworkUrl.trim().isEmpty) return null;
    return _cache[artworkUrl.trim()];
  }

  /// Extracts a 2-to-3 color muted OLED palette for Now Playing ambient bloom.
  static Future<List<Color>> extractAmbientPalette(
    String? artworkUrl, {
    Dio? dio,
  }) async {
    final key = artworkUrl?.trim() ?? '';
    if (key.isEmpty) return const [neutralAccent];
    final cached = _paletteCache[key];
    if (cached != null) return cached;

    try {
      final bytes = await _loadArtworkBytes(key, dio: dio);
      if (bytes == null || bytes.isEmpty) {
        return const [neutralAccent];
      }
      final codec = await ui.instantiateImageCodec(
        bytes,
        targetWidth: 32,
        targetHeight: 32,
      );
      final frame = await codec.getNextFrame();
      final byteData = await frame.image.toByteData(
        format: ui.ImageByteFormat.rawRgba,
      );
      frame.image.dispose();
      codec.dispose();
      if (byteData == null) return const [neutralAccent];
      final palette = extractPaletteFromRgba(byteData.buffer.asUint8List());
      if (_paletteCache.length >= 64) {
        _paletteCache.remove(_paletteCache.keys.first);
      }
      _paletteCache[key] = palette;
      return palette;
    } catch (_) {
      return const [neutralAccent];
    }
  }

  /// Extracts a single perceptual luminance-clamped accent color from
  /// [artworkUrl] (local file path or HTTP/HTTPS image URL). Never throws.
  static Future<Color> extractAccent(
    String? artworkUrl, {
    Dio? dio,
  }) async {
    final key = artworkUrl?.trim() ?? '';
    if (key.isEmpty) return neutralAccent;
    final cached = _cache[key];
    if (cached != null) return cached;

    try {
      final bytes = await _loadArtworkBytes(key, dio: dio);
      if (bytes == null || bytes.isEmpty) {
        return neutralAccent;
      }

      final codec = await ui.instantiateImageCodec(
        bytes,
        targetWidth: 32,
        targetHeight: 32,
      );
      final frame = await codec.getNextFrame();
      final byteData = await frame.image.toByteData(
        format: ui.ImageByteFormat.rawRgba,
      );
      frame.image.dispose();
      codec.dispose();

      if (byteData == null) return neutralAccent;
      final accent = extractAccentFromRgba(byteData.buffer.asUint8List());
      if (_cache.length >= 64) {
        _cache.remove(_cache.keys.first);
      }
      _cache[key] = accent;
      return accent;
    } catch (_) {
      return neutralAccent;
    }
  }

  static Future<Uint8List?> _loadArtworkBytes(
    String source, {
    Dio? dio,
  }) async {
    if (source.startsWith('http://') || source.startsWith('https://')) {
      final client =
          dio ??
          Dio(
            BaseOptions(
              connectTimeout: const Duration(seconds: 4),
              receiveTimeout: const Duration(seconds: 4),
            ),
          );
      final resp = await client.get<List<int>>(
        source,
        options: Options(responseType: ResponseType.bytes),
      );
      final data = resp.data;
      if (data == null || data.isEmpty) return null;
      return Uint8List.fromList(data);
    }

    final cleanPath = source.startsWith('file://')
        ? Uri.parse(source).toFilePath()
        : source;
    final file = File(cleanPath);
    if (!await file.exists()) return null;
    return file.readAsBytes();
  }

  /// Pure synchronous pixel analyzer for 18-bin hue clustering (32-bit RGBA).
  static Color extractAccentFromRgba(Uint8List rgbaBytes) {
    final palette = extractPaletteFromRgba(rgbaBytes);
    return palette.first;
  }

  /// Extracts up to 3 distinct chromatic OLED-clamped tones sorted by weight.
  static List<Color> extractPaletteFromRgba(Uint8List rgbaBytes) {
    const numBins = 18;
    final binCount = List<int>.filled(numBins, 0);
    final binWeight = List<double>.filled(numBins, 0.0);
    final binR = List<double>.filled(numBins, 0.0);
    final binG = List<double>.filled(numBins, 0.0);
    final binB = List<double>.filled(numBins, 0.0);

    var validPixels = 0;
    var chromaticPixels = 0;

    for (var i = 0; i + 3 < rgbaBytes.length; i += 4) {
      final r = rgbaBytes[i];
      final g = rgbaBytes[i + 1];
      final b = rgbaBytes[i + 2];
      final a = rgbaBytes[i + 3];
      if (a < 128) continue;

      validPixels++;
      final rN = r / 255.0;
      final gN = g / 255.0;
      final bN = b / 255.0;
      final maxC = math.max(rN, math.max(gN, bN));
      final minC = math.min(rN, math.min(gN, bN));
      final delta = maxC - minC;
      final hsvSat = maxC > 0 ? delta / maxC : 0.0;

      // Monochrome / crushed black / near-white filter matching Desktop rules.
      if (delta < 0.085 || hsvSat < 0.22 || maxC < 0.08) {
        continue;
      }

      chromaticPixels++;
      double hue;
      if (maxC == rN) {
        hue = ((gN - bN) / delta + (gN < bN ? 6.0 : 0.0)) / 6.0;
      } else if (maxC == gN) {
        hue = ((bN - rN) / delta + 2.0) / 6.0;
      } else {
        hue = ((rN - gN) / delta + 4.0) / 6.0;
      }

      final idx = (hue * numBins).floor().clamp(0, numBins - 1);
      final weight = (0.5 + delta * 2.2) * (0.6 + hsvSat * 1.6);
      binCount[idx]++;
      binWeight[idx] += weight;
      binR[idx] += r * weight;
      binG[idx] += g * weight;
      binB[idx] += b * weight;
    }

    if (validPixels == 0 || chromaticPixels < math.max(8, validPixels * 0.04)) {
      return const [neutralAccent];
    }

    final rankedBins = <int>[
      for (var i = 0; i < numBins; i++)
        if (binCount[i] > 0 && binWeight[i] > 0) i,
    ]..sort((a, b) => binWeight[b].compareTo(binWeight[a]));

    if (rankedBins.isEmpty) {
      return const [neutralAccent];
    }

    final colors = <Color>[];
    final chosenBins = <int>[];
    for (final idx in rankedBins) {
      final tooClose = chosenBins.any((prev) {
        final dist = (prev - idx).abs();
        final wrapDist = math.min(dist, numBins - dist);
        return wrapDist < 2;
      });
      if (colors.isNotEmpty && tooClose) continue;
      final avgR = (binR[idx] / binWeight[idx]).round().clamp(0, 255);
      final avgG = (binG[idx] / binWeight[idx]).round().clamp(0, 255);
      final avgB = (binB[idx] / binWeight[idx]).round().clamp(0, 255);
      colors.add(clampAccentLuminance(Color.fromARGB(255, avgR, avgG, avgB)));
      chosenBins.add(idx);
      if (colors.length >= 3) break;
    }

    return colors.isEmpty ? const [neutralAccent] : colors;
  }

  /// Ensures extracted chromatic accents meet an OLED-friendly minimum
  /// luminance/lightness floor so they pop subtly without neon oversaturation.
  static Color clampAccentLuminance(Color raw) {
    final hsl = HSLColor.fromColor(raw);
    if (hsl.saturation < 0.16) {
      return neutralAccent;
    }
    final clampedSat = hsl.saturation.clamp(0.45, 0.84);
    final clampedLight = hsl.lightness.clamp(0.54, 0.72);
    return hsl
        .withSaturation(clampedSat)
        .withLightness(clampedLight)
        .toColor();
  }
}
