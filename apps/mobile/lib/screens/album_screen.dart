import 'dart:async';
import 'dart:math' as math;

import 'package:dio/dio.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../audio/audio_providers.dart';
import '../core/theme/oled_tokens.dart';
import '../core/utils/formatters.dart';
import '../data/models/download_item.dart';
import '../data/models/track.dart';
import '../data/providers/audio_provider.dart';
import '../data/services/artist_album_service.dart';
import '../theme/oled_theme.dart';
import '../widgets/download_source_sheet.dart';
import '../widgets/melo_shell.dart';
import '../widgets/mini_equalizer.dart';
import '../widgets/downloaded_badge.dart';
import '../widgets/swipeable_track_tile.dart';
import '../widgets/track_artwork.dart';
import '../widgets/track_options_sheet.dart';

/// Apple Music-inspired OLED Album detail screen displaying square artwork,
/// artist link, Play/Shuffle/Download Album actions, and numbered tracklist.
class AlbumScreen extends ConsumerStatefulWidget {
  const AlbumScreen({
    super.key,
    required this.albumId,
    this.albumTitle,
    this.artistName,
    this.artworkUrl,
  });

  final String albumId;
  final String? albumTitle;
  final String? artistName;
  final String? artworkUrl;

  @override
  ConsumerState<AlbumScreen> createState() => _AlbumScreenState();
}

class _AlbumScreenState extends ConsumerState<AlbumScreen> {
  final CancelToken _cancelToken = CancelToken();
  late Future<AlbumBrowseData> _albumFuture;

  @override
  void initState() {
    super.initState();
    _albumFuture = _load();
  }

  @override
  void didUpdateWidget(covariant AlbumScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.albumId != widget.albumId ||
        oldWidget.albumTitle != widget.albumTitle) {
      _albumFuture = _load();
    }
  }

  Future<AlbumBrowseData> _load() {
    return ref.read(artistAlbumServiceProvider).fetchAlbum(
      albumIdOrKey: widget.albumId,
      titleHint: widget.albumTitle,
      artistHint: widget.artistName,
      artworkHint: widget.artworkUrl,
      cancelToken: _cancelToken,
    );
  }

  @override
  void dispose() {
    _cancelToken.cancel('Album screen closed');
    super.dispose();
  }

  Future<void> _playTracks(List<Track> tracks, {bool shuffle = false}) async {
    if (tracks.isEmpty) return;
    HapticFeedback.selectionClick();
    final isOffline = ref.read(downloadedOnlyModeProvider);
    final completedIds = ref.read(completedDownloadIdsProvider);
    final playable = isOffline
        ? tracks
              .where(
                (t) =>
                    t.source == 'local' ||
                    (t.localPath != null && t.localPath!.trim().isNotEmpty) ||
                    completedIds.contains(t.id) ||
                    LocalAudioIndex.hasLocal(t),
              )
              .toList(growable: false)
        : tracks;
    if (playable.isEmpty) {
      showMeloNotice(
        ScaffoldMessenger.maybeOf(context),
        'No downloaded songs in this album',
      );
      return;
    }
    final queue = List<Track>.from(playable);
    if (shuffle && queue.length > 1) {
      queue.shuffle(math.Random());
    }
    await ref.read(audioHandlerProvider).playQueue(queue, initialIndex: 0);
  }

  Future<void> _downloadAlbum(List<Track> tracks) async {
    if (tracks.isEmpty) return;
    HapticFeedback.lightImpact();
    final completedIds = ref.read(completedDownloadIdsProvider);
    final targets = tracks
        .where((t) => t.source != 'local' && !completedIds.contains(t.id))
        .toList(growable: false);
    if (targets.isEmpty) {
      showMeloNotice(
        ScaffoldMessenger.maybeOf(context),
        'Album tracks are already saved offline',
      );
      return;
    }
    await showBatchDownloadSourceSheet(
      context,
      ref,
      tracks: targets,
      remainingCount: targets.length,
      collectionTitle: widget.albumTitle ?? 'Album',
    );
  }

  void _openArtist(AlbumBrowseData? album) {
    final targetName =
        album?.artist ?? widget.artistName ?? 'Artist';
    final targetId = album?.artistId ?? targetName;
    context.push(
      '/artist/${Uri.encodeComponent(targetId)}?name=${Uri.encodeComponent(targetName)}',
    );
  }

  @override
  Widget build(BuildContext context) {
    final downloadsList = ref.watch(downloadsListProvider).valueOrNull ?? const [];
    final downloadsMap = {for (final d in downloadsList) d.trackId: d};
    final currentTrackId = ref.watch(
      currentTrackProvider.select((v) => v.valueOrNull?.id),
    );
    final isPlaying = ref.watch(
      playbackStateProvider.select((v) => v.valueOrNull?.playing ?? false),
    );
    final bottomReserve = MediaQuery.paddingOf(context).bottom + 148;

    return Scaffold(
      backgroundColor: OledTokens.oledBlack,
      body: FutureBuilder<AlbumBrowseData>(
        future: _albumFuture,
        builder: (context, snapshot) {
          final album = snapshot.data;
          final displayTitle =
              album?.title ??
              widget.albumTitle ??
              Uri.decodeComponent(widget.albumId);
          final displayArtist = album?.artist ?? widget.artistName ?? 'Artist';
          final displayArt = album?.artworkUrl ?? widget.artworkUrl;
          final tracks = album?.tracks ?? const <Track>[];
          final metaParts = <String>[
            if (album?.year != null && album!.year!.isNotEmpty) album.year!,
            if (tracks.isNotEmpty) '${tracks.length} songs',
          ];

          return Stack(
            children: [
              Positioned(
                top: 0,
                left: 0,
                right: 0,
                height: 300,
                child: IgnorePointer(
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: [
                          const Color(0xFF101016).withValues(alpha: 0.40),
                          OledTokens.oledBlack,
                        ],
                      ),
                    ),
                  ),
                ),
              ),
              SafeArea(
                bottom: false,
                child: CustomScrollView(
                  physics: const BouncingScrollPhysics(
                    parent: AlwaysScrollableScrollPhysics(),
                  ),
                  slivers: [
                    SliverToBoxAdapter(
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(12, 8, 16, 8),
                        child: Row(
                          children: [
                            IconButton(
                              tooltip: 'Back',
                              icon: const Icon(
                                Icons.arrow_back_ios_new_rounded,
                                color: Colors.white,
                                size: 20,
                              ),
                              onPressed: () {
                                if (context.canPop()) {
                                  context.pop();
                                } else {
                                  context.go('/home');
                                }
                              },
                            ),
                            const Text('Album', style: OledTokens.microLabel),
                          ],
                        ),
                      ),
                    ),
                    SliverToBoxAdapter(
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(20, 8, 20, 22),
                        child: Column(
                          children: [
                            Container(
                              decoration: BoxDecoration(
                                borderRadius: BorderRadius.circular(16),
                                border: Border.all(
                                  color: Colors.white.withValues(alpha: 0.12),
                                ),
                                boxShadow: [
                                  BoxShadow(
                                    color: Colors.black.withValues(alpha: 0.65),
                                    blurRadius: 28,
                                    offset: const Offset(0, 14),
                                  ),
                                ],
                              ),
                              child: TrackArtwork(
                                artworkUrl: displayArt,
                                size: 196,
                                radius: 16,
                                fallbackIcon: Icons.album_rounded,
                              ),
                            ),
                            const SizedBox(height: 18),
                            Text(
                              displayTitle,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              textAlign: TextAlign.center,
                              style: OledTokens.displayTitle,
                            ),
                            const SizedBox(height: 6),
                            GestureDetector(
                              onTap: () => _openArtist(album),
                              child: Text(
                                displayArtist,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: OledTokens.trackTitle.copyWith(
                                  color: Colors.white.withValues(alpha: 0.85),
                                  decoration: TextDecoration.underline,
                                  decorationColor:
                                      Colors.white.withValues(alpha: 0.35),
                                ),
                              ),
                            ),
                            if (metaParts.isNotEmpty) ...[
                              const SizedBox(height: 4),
                              Text(
                                metaParts.join(' · '),
                                style: OledTokens.trackSubtitle,
                              ),
                            ],
                            const SizedBox(height: 18),
                            Wrap(
                              spacing: 10,
                              runSpacing: 10,
                              alignment: WrapAlignment.center,
                              children: [
                                FilledButton.icon(
                                  onPressed: tracks.isEmpty
                                      ? null
                                      : () => unawaited(_playTracks(tracks)),
                                  style: FilledButton.styleFrom(
                                    backgroundColor: Colors.white,
                                    foregroundColor: OledTokens.oledBlack,
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 22,
                                      vertical: 11,
                                    ),
                                    shape: RoundedRectangleBorder(
                                      borderRadius: BorderRadius.circular(
                                        OledTokens.radiusPill,
                                      ),
                                    ),
                                  ),
                                  icon: const Icon(
                                    Icons.play_arrow_rounded,
                                    size: 20,
                                  ),
                                  label: const Text(
                                    'Play',
                                    style: TextStyle(fontWeight: FontWeight.w700),
                                  ),
                                ),
                                OutlinedButton.icon(
                                  onPressed: tracks.isEmpty
                                      ? null
                                      : () => unawaited(
                                          _playTracks(tracks, shuffle: true),
                                        ),
                                  style: OutlinedButton.styleFrom(
                                    foregroundColor: Colors.white,
                                    backgroundColor:
                                        Colors.white.withValues(alpha: 0.08),
                                    side: BorderSide(
                                      color: OledTheme.hairlineColor,
                                    ),
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 18,
                                      vertical: 11,
                                    ),
                                    shape: RoundedRectangleBorder(
                                      borderRadius: BorderRadius.circular(
                                        OledTokens.radiusPill,
                                      ),
                                    ),
                                  ),
                                  icon: const Icon(
                                    Icons.shuffle_rounded,
                                    size: 18,
                                  ),
                                  label: const Text(
                                    'Shuffle',
                                    style: TextStyle(fontWeight: FontWeight.w600),
                                  ),
                                ),
                                OutlinedButton.icon(
                                  onPressed: tracks.isEmpty
                                      ? null
                                      : () =>
                                          unawaited(_downloadAlbum(tracks)),
                                  style: OutlinedButton.styleFrom(
                                    foregroundColor: Colors.white,
                                    backgroundColor:
                                        Colors.white.withValues(alpha: 0.08),
                                    side: BorderSide(
                                      color: OledTheme.hairlineColor,
                                    ),
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 16,
                                      vertical: 11,
                                    ),
                                    shape: RoundedRectangleBorder(
                                      borderRadius: BorderRadius.circular(
                                        OledTokens.radiusPill,
                                      ),
                                    ),
                                  ),
                                  icon: const Icon(
                                    Icons.download_outlined,
                                    size: 18,
                                  ),
                                  label: const Text(
                                    'Download Album',
                                    style: TextStyle(fontWeight: FontWeight.w600),
                                  ),
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),
                    ),
                    if (snapshot.connectionState == ConnectionState.waiting &&
                        tracks.isEmpty)
                      const SliverToBoxAdapter(
                        child: Padding(
                          padding: EdgeInsets.symmetric(vertical: 32),
                          child: Center(
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: Colors.white,
                            ),
                          ),
                        ),
                      )
                    else
                      SliverPadding(
                        padding: const EdgeInsets.symmetric(horizontal: 16),
                        sliver: SliverList.builder(
                          itemCount: tracks.length,
                          itemBuilder: (context, index) {
                            final track = tracks[index];
                            final dl = downloadsMap[track.id];
                            final isCompleted =
                                dl?.status == DownloadStatus.completed;
                            final isDownloading =
                                dl?.status == DownloadStatus.downloading ||
                                dl?.status == DownloadStatus.queued;
                            final isCurrent = currentTrackId == track.id;

                            return SwipeableTrackTile(
                              onPlayNext: () => unawaited(
                                ref.read(audioHandlerProvider).playNext(track),
                              ),
                              onEnqueue: () => unawaited(
                                ref
                                    .read(audioHandlerProvider)
                                    .enqueueTrack(track),
                              ),
                              child: Padding(
                                padding: const EdgeInsets.only(bottom: 8),
                                child: Material(
                                  color: OledTokens.obsidianSurface,
                                  clipBehavior: Clip.antiAlias,
                                  shape: RoundedRectangleBorder(
                                    borderRadius: BorderRadius.circular(
                                      OledTokens.radiusCard,
                                    ),
                                    side: BorderSide(
                                      color: OledTheme.hairlineColor,
                                    ),
                                  ),
                                  child: ListTile(
                                    onTap: () {
                                      HapticFeedback.selectionClick();
                                      unawaited(
                                        ref.read(audioHandlerProvider).playQueue(
                                          tracks,
                                          initialIndex: index,
                                        ),
                                      );
                                    },
                                    onLongPress: () =>
                                        openTrackOptionsOnLongPress(
                                          context,
                                          ref,
                                          track,
                                        ),
                                    leading: SizedBox(
                                      width: 26,
                                      child: Center(
                                        child: isCurrent && isPlaying
                                            ? const MiniEqualizer(
                                                isPlaying: true,
                                                size: 14,
                                              )
                                            : Text(
                                                '${index + 1}',
                                                style: OledTokens.trackSubtitle,
                                              ),
                                      ),
                                    ),
                                    title: Text(
                                      track.title,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: OledTokens.trackTitle,
                                    ),
                                    subtitle: Row(
                                      children: [
                                        Expanded(
                                          child: Text(
                                            MeloFormatters.formatArtistSubtitle(
                                              track.artist,
                                              track.durationMs,
                                            ),
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: OledTokens.trackSubtitle,
                                          ),
                                        ),
                                        if (track.source == 'local' ||
                                            dl?.status ==
                                                DownloadStatus.completed) ...[
                                          const SizedBox(width: 2),
                                          DownloadedBadge(
                                            size: 14,
                                            track: track,
                                            interactive: true,
                                          ),
                                        ],
                                      ],
                                    ),
                                    trailing: Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        if (isDownloading)
                                          SizedBox(
                                            width: 34,
                                            height: 36,
                                            child: Center(
                                              child: SizedBox(
                                                width: 18,
                                                height: 18,
                                                child:
                                                    CircularProgressIndicator(
                                                  value:
                                                      (dl?.progress ?? 0) > 0
                                                      ? dl!.progress
                                                      : null,
                                                  strokeWidth: 2,
                                                ),
                                              ),
                                            ),
                                          )
                                        else
                                          IconButton(
                                            tooltip: isCompleted
                                                ? 'Saved offline'
                                                : 'Download',
                                            padding: EdgeInsets.zero,
                                            constraints: const BoxConstraints(
                                              minWidth: 34,
                                              minHeight: 36,
                                            ),
                                            icon: Icon(
                                              isCompleted
                                                  ? Icons.download_done_rounded
                                                  : Icons.download_outlined,
                                              size: 20,
                                              color: isCompleted
                                                  ? OledTokens.statusSuccess
                                                  : OledTokens.textSecondary,
                                            ),
                                            onPressed: isCompleted
                                                ? null
                                                : () => unawaited(
                                                    showDownloadSourceSheet(
                                                      context,
                                                      ref,
                                                      track,
                                                    ),
                                                  ),
                                          ),
                                        IconButton(
                                          tooltip: 'More options',
                                          padding: EdgeInsets.zero,
                                          constraints: const BoxConstraints(
                                            minWidth: 34,
                                            minHeight: 36,
                                          ),
                                          icon: const Icon(
                                            Icons.more_vert_rounded,
                                            size: 20,
                                            color: OledTokens.textSecondary,
                                          ),
                                          onPressed: () => unawaited(
                                            showTrackOptionsSheet(
                                              context,
                                              ref,
                                              track,
                                            ),
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                              ),
                            );
                          },
                        ),
                      ),
                    SliverToBoxAdapter(child: SizedBox(height: bottomReserve)),
                  ],
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}
