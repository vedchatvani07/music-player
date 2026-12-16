import 'package:material_ui/material_ui.dart';

import '../core/theme/oled_tokens.dart';
import '../data/models/track.dart';
import '../theme/oled_theme.dart';
import 'track_artwork.dart';

/// Rounded-square playlist artwork displaying an explicit cover if available,
/// or a crisp `2x2` collage grid from up to 4 track covers.
class PlaylistCollageArtwork extends StatelessWidget {
  const PlaylistCollageArtwork({
    super.key,
    required this.tracks,
    required this.size,
    required this.radius,
    this.explicitArtworkUrl,
    this.fallbackIcon = Icons.queue_music_rounded,
  });

  final String? explicitArtworkUrl;
  final List<Track> tracks;
  final double size;
  final double radius;
  final IconData fallbackIcon;

  @override
  Widget build(BuildContext context) {
    final explicit = explicitArtworkUrl?.trim();
    if (explicit != null && explicit.isNotEmpty) {
      return TrackArtwork(
        artworkUrl: explicit,
        size: size,
        radius: radius,
        fallbackIcon: fallbackIcon,
      );
    }

    final uniqueCovers = <String>[];
    final seen = <String>{};
    for (final t in tracks) {
      final url = t.artworkUrl?.trim();
      if (url != null && url.isNotEmpty && seen.add(url)) {
        uniqueCovers.add(url);
        if (uniqueCovers.length == 4) break;
      }
    }

    if (uniqueCovers.isEmpty) {
      return Container(
        width: size,
        height: size,
        decoration: BoxDecoration(
          color: OledTokens.obsidianElevated,
          borderRadius: BorderRadius.circular(radius),
          border: Border.all(color: OledTheme.hairlineColor),
        ),
        child: Icon(
          fallbackIcon,
          size: size * 0.4,
          color: OledTokens.textMuted,
        ),
      );
    }

    if (uniqueCovers.length == 1) {
      return TrackArtwork(
        artworkUrl: uniqueCovers.first,
        size: size,
        radius: radius,
        fallbackIcon: fallbackIcon,
      );
    }

    final tileSize = (size - 1.0) / 2.0;
    final cells = List<String?>.generate(
      4,
      (i) => i < uniqueCovers.length ? uniqueCovers[i] : uniqueCovers[i % uniqueCovers.length],
      growable: false,
    );

    Widget buildCell(String? url) {
      return TrackArtwork(
        artworkUrl: url,
        size: tileSize,
        radius: 0,
        fallbackIcon: fallbackIcon,
      );
    }

    return RepaintBoundary(
      child: ClipRRect(
        borderRadius: BorderRadius.circular(radius),
        child: Container(
          width: size,
          height: size,
          color: OledTokens.oledBlack,
          child: Column(
            children: [
              Row(
                children: [
                  buildCell(cells[0]),
                  const SizedBox(width: 1),
                  buildCell(cells[1]),
                ],
              ),
              const SizedBox(height: 1),
              Row(
                children: [
                  buildCell(cells[2]),
                  const SizedBox(width: 1),
                  buildCell(cells[3]),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
