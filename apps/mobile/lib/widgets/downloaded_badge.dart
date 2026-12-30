import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../audio/audio_providers.dart';
import '../core/theme/oled_tokens.dart';
import '../core/utils/formatters.dart';
import '../data/models/download_item.dart';
import '../data/models/track.dart';
import 'download_source_sheet.dart';
import 'track_artwork.dart';

/// Clean consumer badge indicating a track is saved offline on the device.
/// When [track] is provided, tapping the green checkmark opens a sleek
/// monochrome sheet allowing per-song **Remove Download** or **Re-download**
/// (with a minimum 40×40 tap target and stopped propagation so it never plays
/// the row by accident).
class DownloadedBadge extends ConsumerWidget {
  const DownloadedBadge({
    super.key,
    this.size = 13.5,
    this.showLabel = false,
    this.track,
    this.interactive = false,
  });

  final double size;
  final bool showLabel;
  final Track? track;
  final bool interactive;

  Future<void> _openManageSheet(
    BuildContext context,
    WidgetRef ref,
    Track target,
  ) async {
    HapticFeedback.selectionClick();
    final dl = await ref.read(downloadsDaoProvider).getDownload(target.id);
    if (!context.mounted) return;
    await showModalBottomSheet<void>(
      context: context,
      useRootNavigator: true,
      backgroundColor: Colors.transparent,
      builder: (sheetCtx) {
        final fmtLabel = (dl?.format ?? 'audio').toUpperCase();
        final sizeText = (dl != null && dl.sizeBytes > 0)
            ? MeloFormatters.formatBytes(dl.sizeBytes)
            : null;
        final subtitleMeta =
            sizeText != null ? '$fmtLabel · $sizeText' : fmtLabel;

        return Container(
          decoration: const BoxDecoration(
            color: OledTokens.obsidianSurface,
            borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
            border: Border(
              top: BorderSide(color: OledTokens.hairlineBorder, width: 1),
            ),
          ),
          child: SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 20),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Center(
                    child: Container(
                      width: 36,
                      height: 4,
                      margin: const EdgeInsets.only(bottom: 14),
                      decoration: BoxDecoration(
                        color: OledTokens.hairlineBorder,
                        borderRadius: BorderRadius.circular(
                          OledTokens.radiusPill,
                        ),
                      ),
                    ),
                  ),
                  Row(
                    children: [
                      TrackArtwork(
                        trackId: target.id,
                        artworkUrl: target.artworkUrl,
                        localCoverPath: dl?.artworkPath,
                        size: 48,
                        radius: OledTokens.radiusThumb,
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              target.title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: OledTokens.trackTitle,
                            ),
                            const SizedBox(height: 2),
                            Text(
                              target.artist,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: OledTokens.trackSubtitle,
                            ),
                            const SizedBox(height: 3),
                            Text(
                              subtitleMeta,
                              style: OledTokens.microLabel,
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 16),
                  const Divider(height: 1, color: OledTokens.hairlineBorder),
                  const SizedBox(height: 4),
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: const Icon(
                      Icons.download_rounded,
                      color: Colors.white,
                    ),
                    title: const Text(
                      'Re-download',
                      style: OledTokens.trackTitle,
                    ),
                    subtitle: const Text(
                      'Pick a different source or quality',
                      style: OledTokens.microLabel,
                    ),
                    onTap: () {
                      Navigator.of(sheetCtx).pop();
                      unawaited(showDownloadSourceSheet(context, ref, target));
                    },
                  ),
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: const Icon(
                      Icons.delete_outline_rounded,
                      color: OledTokens.statusDanger,
                    ),
                    title: Text(
                      'Remove Download',
                      style: OledTokens.trackTitle.copyWith(
                        color: OledTokens.statusDanger,
                      ),
                    ),
                    subtitle: const Text(
                      'Deletes local file only. Keeps track in playlists and likes.',
                      style: OledTokens.microLabel,
                    ),
                    onTap: () async {
                      Navigator.of(sheetCtx).pop();
                      await ref
                          .read(cacheManagerProvider)
                          .deleteDownload(target.id);
                      ref.invalidate(downloadsStorageSummaryProvider);
                      if (context.mounted) {
                        ScaffoldMessenger.maybeOf(context)
                          ?..hideCurrentSnackBar()
                          ..showSnackBar(
                            const SnackBar(
                              content: Text('Removed from Downloads'),
                            ),
                          );
                      }
                    },
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final badgeVisual = showLabel
        ? Container(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
            decoration: BoxDecoration(
              color: OledTokens.statusSuccess.withValues(alpha: 0.14),
              borderRadius: BorderRadius.circular(OledTokens.radiusPill),
              border: Border.all(
                color: OledTokens.statusSuccess.withValues(alpha: 0.35),
                width: 0.6,
              ),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  Icons.offline_pin_rounded,
                  size: size,
                  color: OledTokens.statusSuccess,
                ),
                const SizedBox(width: 3),
                const Text(
                  'Downloaded',
                  style: TextStyle(
                    fontSize: 9.5,
                    fontWeight: FontWeight.w700,
                    color: OledTokens.statusSuccess,
                    letterSpacing: 0.2,
                  ),
                ),
              ],
            ),
          )
        : Icon(
            Icons.offline_pin_rounded,
            size: size,
            color: OledTokens.statusSuccess,
          );

    final target = track;
    if (!interactive && target == null) {
      return Semantics(
        label: 'Downloaded',
        child: badgeVisual,
      );
    }

    return Semantics(
      button: true,
      label: 'Downloaded — tap to manage download',
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: target == null
            ? null
            : () => unawaited(_openManageSheet(context, ref, target)),
        child: ConstrainedBox(
          constraints: const BoxConstraints(minWidth: 40, minHeight: 40),
          child: Center(child: badgeVisual),
        ),
      ),
    );
  }
}

/// Compact trailing download progress / checkmark indicator subscribing ONLY
/// to the individual track's `trackId` notifier for 120Hz zero-jank bulk queues.
class TrackDownloadTrailing extends ConsumerWidget {
  const TrackDownloadTrailing({
    super.key,
    required this.track,
    required this.isCompleted,
    this.size = 15,
  });

  final Track track;
  final bool isCompleted;
  final double size;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final live = ref.watch(trackDownloadStateProvider(track.id)).valueOrNull;
    if (live != null &&
        (live.status == DownloadStatus.queued ||
            live.status == DownloadStatus.downloading)) {
      return SizedBox(
        width: 40,
        height: 40,
        child: Center(
          child: SizedBox(
            width: 16,
            height: 16,
            child: CircularProgressIndicator(
              strokeWidth: 2,
              value: live.status == DownloadStatus.downloading &&
                      live.progress > 0.01
                  ? live.progress.clamp(0.05, 0.99)
                  : null,
              color: Colors.white,
            ),
          ),
        ),
      );
    }
    if (isCompleted || (live != null && live.status == DownloadStatus.completed)) {
      return DownloadedBadge(
        size: size,
        track: track,
        interactive: true,
      );
    }
    return const SizedBox.shrink();
  }
}
