import 'dart:io';

import 'package:material_ui/material_ui.dart';

import '../core/services/artwork_upgrade_service.dart';
import '../core/theme/oled_tokens.dart';

/// Shared OLED track artwork thumbnail supporting remote HTTP images, local
/// `file://` / filesystem paths, rounded square or circular frames, display-size
/// `memCacheWidth` decoding, and a clean fallback placeholder.
class TrackArtwork extends StatelessWidget {
  const TrackArtwork({
    super.key,
    required this.artworkUrl,
    required this.size,
    required this.radius,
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
    final defaultDecode = size <= 64 ? 160 : (size <= 200 ? 360 : 1080);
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

    final primaryUrl = normalizeUrl(artworkUrl);
    final secondaryUrl = normalizeUrl(fallbackUrl);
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
  }
}
