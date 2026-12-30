import 'dart:io';

import 'package:material_ui/material_ui.dart';

import '../core/services/artwork_upgrade_service.dart';
import '../core/theme/oled_tokens.dart';
import '../core/utils/track_normalization.dart';

/// Process-wide in-memory index mapping `trackId -> localCoverPath` AND
/// normalized `"title|primaryArtist" -> localCoverPath` so [TrackArtwork],
/// [GramophoneTurntable], and [PaletteExtractor] render offline cover art
/// instantaneously with ZERO blocking `File.existsSync()` calls inside `build()`.
abstract final class LocalArtworkIndex {
  static final ValueNotifier<int> revision = ValueNotifier<int>(0);
  static Map<String, String> _paths = const <String, String>{};
  static Map<String, String> _normalizedPaths = const <String, String>{};

  static String normalizedKey(String? title, String? artist) =>
      canonicalTrackLookupKey(title, artist);

  static String? lookup(
    String? trackId, {
    String? title,
    String? artist,
  }) {
    if (trackId != null && trackId.isNotEmpty) {
      final direct = _paths[trackId];
      if (direct != null && direct.isNotEmpty) return direct;
    }
    final key = normalizedKey(title, artist);
    if (key.isNotEmpty) {
      final normHit = _normalizedPaths[key];
      if (normHit != null && normHit.isNotEmpty) return normHit;
    }
    return null;
  }

  static void replaceAll(
    Map<String, String> next, {
    Map<String, String>? normalized,
  }) {
    _paths = Map<String, String>.unmodifiable(next);
    if (normalized != null) {
      _normalizedPaths = Map<String, String>.unmodifiable(normalized);
    }
    revision.value++;
  }

  static void put(
    String trackId,
    String path, {
    String? title,
    String? artist,
  }) {
    if (trackId.isEmpty || path.isEmpty) return;
    final key = normalizedKey(title, artist);
    final sameDirect = _paths[trackId] == path;
    final sameNorm = key.isEmpty || _normalizedPaths[key] == path;
    if (sameDirect && sameNorm) return;
    if (!sameDirect) {
      final updated = Map<String, String>.from(_paths);
      updated[trackId] = path;
      _paths = Map<String, String>.unmodifiable(updated);
    }
    if (!sameNorm) {
      final updatedNorm = Map<String, String>.from(_normalizedPaths);
      updatedNorm[key] = path;
      _normalizedPaths = Map<String, String>.unmodifiable(updatedNorm);
    }
    revision.value++;
  }

  static void remove(String trackId) {
    if (!_paths.containsKey(trackId)) return;
    final removedPath = _paths[trackId];
    final updated = Map<String, String>.from(_paths);
    updated.remove(trackId);
    _paths = Map<String, String>.unmodifiable(updated);
    if (removedPath != null && _normalizedPaths.containsValue(removedPath)) {
      final updatedNorm = Map<String, String>.from(_normalizedPaths)
        ..removeWhere((_, v) => v == removedPath);
      _normalizedPaths = Map<String, String>.unmodifiable(updatedNorm);
    }
    revision.value++;
  }

  static void clear() {
    if (_paths.isEmpty && _normalizedPaths.isEmpty) return;
    _paths = const <String, String>{};
    _normalizedPaths = const <String, String>{};
    revision.value++;
  }
}

/// Shared OLED track artwork thumbnail supporting local-first offline cover
/// lookup (via [LocalArtworkIndex] with zero sync disk I/O in `build()`),
/// remote HTTP images, rounded square or circular frames, display-size
/// `cacheWidth`/`cacheHeight` decoding, and a clean fallback placeholder.
class TrackArtwork extends StatelessWidget {
  const TrackArtwork({
    super.key,
    required this.artworkUrl,
    required this.size,
    required this.radius,
    this.trackId,
    this.localCoverPath,
    this.title,
    this.artist,
    this.fallbackUrl,
    this.isCircular = false,
    this.requireSquareArtwork = false,
    this.memCacheWidth,
    this.fallbackIcon = Icons.music_note_rounded,
    this.placeholderText,
  });

  final String? artworkUrl;
  final double size;
  final double radius;
  final String? trackId;
  final String? localCoverPath;
  final String? title;
  final String? artist;
  final String? fallbackUrl;
  final bool isCircular;
  final bool requireSquareArtwork;
  final int? memCacheWidth;
  final IconData fallbackIcon;
  final String? placeholderText;

  static String _initialsFor(String raw) {
    final words = raw
        .trim()
        .split(RegExp(r'\s+'))
        .where((w) => w.isNotEmpty)
        .toList(growable: false);
    if (words.isEmpty) return '';
    if (words.length == 1) {
      return words.first
          .substring(0, words.first.length >= 2 ? 2 : 1)
          .toUpperCase();
    }
    return '${words[0][0]}${words[1][0]}'.toUpperCase();
  }

  @override
  Widget build(BuildContext context) {
    final dpr = MediaQuery.maybeDevicePixelRatioOf(context) ?? 2.0;
    final defaultDecode = size <= 64
        ? (size * dpr).round().clamp(64, 160)
        : (size <= 200 ? (size * dpr).round().clamp(160, 420) : 1080);
    final decodeWidth = (memCacheWidth ?? defaultDecode).clamp(64, 1200);
    final initials =
        placeholderText != null ? _initialsFor(placeholderText!) : '';

    final fallback = Container(
      width: size,
      height: size,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: OledTokens.obsidianElevated,
        shape: isCircular ? BoxShape.circle : BoxShape.rectangle,
        borderRadius: isCircular ? null : BorderRadius.circular(radius),
      ),
      child: initials.isNotEmpty
          ? Text(
              initials,
              style: TextStyle(
                color: OledTokens.textSecondary,
                fontSize: (size * 0.28).clamp(11.0, 26.0),
                fontWeight: FontWeight.w700,
                letterSpacing: 0.4,
              ),
            )
          : Icon(
              fallbackIcon,
              size: size * 0.42,
              color: OledTokens.textMuted,
            ),
    );

    String? normalizeUrl(String? candidate) {
      var raw = candidate?.trim();
      if (raw == null || raw.isEmpty) return null;
      if (raw.startsWith('//')) raw = 'https:$raw';
      if (raw.startsWith('http://') || raw.startsWith('https://')) {
        if (!ArtworkUpgradeService.isValidRealArtworkUrl(raw)) {
          return null;
        }
        if (requireSquareArtwork &&
            ArtworkUpgradeService.isVideoFrameThumbnail(raw)) {
          return null;
        }
      }
      return raw;
    }

    // Wrap lookup and image build in LocalArtworkIndex.revision so offline
    // covers repaint immediately after startup reconciliation or downloads.
    return ValueListenableBuilder<int>(
      valueListenable: LocalArtworkIndex.revision,
      builder: (context, _, _) {
        final indexedLocal = LocalArtworkIndex.lookup(
          trackId,
          title: title,
          artist: artist,
        );
        final preferredLocal =
            (localCoverPath != null && localCoverPath!.trim().isNotEmpty)
            ? localCoverPath!.trim()
            : (indexedLocal != null && indexedLocal.isNotEmpty
                  ? indexedLocal
                  : null);

        final primaryUrl = preferredLocal ?? normalizeUrl(artworkUrl);
        final secondaryUrl = preferredLocal != null
            ? (normalizeUrl(artworkUrl) ?? normalizeUrl(fallbackUrl))
            : normalizeUrl(fallbackUrl);
        final effectivePrimary = primaryUrl ?? secondaryUrl;
        if (effectivePrimary == null) return fallback;

        Widget wrapFrame(Widget child) {
          if (isCircular) {
            return ClipOval(child: child);
          }
          return ClipRRect(
            borderRadius: BorderRadius.circular(radius),
            child: child,
          );
        }

        Widget buildNetworkOrFallback(String url, {String? nextFallback}) {
          return Image.network(
            url,
            width: size,
            height: size,
            cacheWidth: decodeWidth,
            cacheHeight: decodeWidth,
            gaplessPlayback: true,
            fit: BoxFit.cover,
            errorBuilder: (_, _, _) {
              if (nextFallback != null && nextFallback != url) {
                return buildNetworkOrFallback(nextFallback);
              }
              return fallback;
            },
          );
        }

        final uri = Uri.tryParse(effectivePrimary);
        final isLocalPath =
            (uri != null && uri.scheme == 'file') ||
            effectivePrimary.startsWith('/') ||
            RegExp(r'^[A-Za-z]:\\').hasMatch(effectivePrimary);

        if (isLocalPath) {
          final file = uri != null && uri.scheme == 'file'
              ? File(uri.toFilePath())
              : File(effectivePrimary);
          return wrapFrame(
            Image.file(
              file,
              width: size,
              height: size,
              cacheWidth: decodeWidth,
              cacheHeight: decodeWidth,
              gaplessPlayback: true,
              fit: BoxFit.cover,
              errorBuilder: (_, _, _) {
                if (secondaryUrl != null && secondaryUrl != effectivePrimary) {
                  return buildNetworkOrFallback(secondaryUrl);
                }
                return fallback;
              },
            ),
          );
        }

        return wrapFrame(
          buildNetworkOrFallback(effectivePrimary, nextFallback: secondaryUrl),
        );
      },
    );
  }
}
