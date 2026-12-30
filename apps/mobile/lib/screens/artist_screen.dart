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
import '../core/utils/track_normalization.dart';
import '../data/models/download_item.dart';
import '../data/models/track.dart';
import '../data/services/artist_album_service.dart';
import '../theme/oled_theme.dart';
import '../widgets/download_source_sheet.dart';
import '../widgets/melo_shell.dart';
import '../widgets/mini_equalizer.dart';
import '../widgets/tactile_scale.dart';
import '../widgets/downloaded_badge.dart';
import '../widgets/track_artwork.dart';
import '../widgets/track_options_sheet.dart';

/// Apple Music-inspired OLED Artist detail screen displaying circular artist
/// portrait, Play/Shuffle actions, ranked Top Songs, and Albums & Singles.
class ArtistScreen extends ConsumerStatefulWidget {
  const ArtistScreen({
    super.key,
    required this.artistId,
    this.artistName,
    this.artworkUrl,
  });

  final String artistId;
  final String? artistName;
  final String? artworkUrl;

  @override
  ConsumerState<ArtistScreen> createState() => _ArtistScreenState();
}

class _ArtistScreenState extends ConsumerState<ArtistScreen> {
  final CancelToken _cancelToken = CancelToken();
  final PageController _songsPageController = PageController(
    viewportFraction: 0.90,
  );
  int _songsPageIndex = 0;
  late Future<ArtistBrowseData> _artistFuture;

  @override
  void initState() {
    super.initState();
    _artistFuture = _load();
  }

  @override
  void didUpdateWidget(covariant ArtistScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.artistId != widget.artistId ||
        oldWidget.artistName != widget.artistName) {
      _songsPageIndex = 0;
      _artistFuture = _load();
    }
  }

  Future<ArtistBrowseData> _load() {
    return ref.read(artistAlbumServiceProvider).fetchArtist(
      artistIdOrName: widget.artistId,
      displayNameHint: widget.artistName,
      artworkHint: widget.artworkUrl,
      cancelToken: _cancelToken,
    );
  }

  @override
  void dispose() {
    _cancelToken.cancel('Artist screen closed');
    _songsPageController.dispose();
    super.dispose();
  }

  bool _diggingUnheard = false;

  Future<void> _digUnheard({
    required String artistName,
    String? artistBrowseId,
    required List<Track> knownTopSongs,
  }) async {
    if (_diggingUnheard) return;
    HapticFeedback.mediumImpact();
    setState(() => _diggingUnheard = true);
    try {
      final cuts = await ref
          .read(discoveryParadiseServiceProvider)
          .digUnheardForArtist(
            artistName: artistName,
            artistBrowseId: artistBrowseId,
            knownTopSongs: knownTopSongs,
            cancelToken: _cancelToken,
          );
      if (!mounted) return;
      if (cuts.isEmpty) {
        showMeloNotice(
          ScaffoldMessenger.maybeOf(context),
          'No unheard deep cuts found yet',
        );
        return;
      }
      await ref.read(audioHandlerProvider).playQueueFromSource(
        cuts.map((c) => c.track).toList(growable: false),
        initialIndex: 0,
        playSource: 'dig_unheard',
      );
      if (!mounted) return;
      showMeloNotice(
        ScaffoldMessenger.maybeOf(context),
        'Playing ${cuts.length} unheard deep cuts',
      );
    } finally {
      if (mounted) setState(() => _diggingUnheard = false);
    }
  }

  Future<void> _playTracks(List<Track> tracks, {bool shuffle = false}) async {
    if (tracks.isEmpty) return;
    HapticFeedback.selectionClick();
    final queue = List<Track>.from(tracks);
    if (shuffle && queue.length > 1) {
      queue.shuffle(math.Random());
    }
    await ref.read(audioHandlerProvider).playQueue(queue, initialIndex: 0);
  }

  void _openAlbum(AlbumSearchHit album) {
    final encodedId = Uri.encodeComponent(album.id);
    final art = album.artworkUrl != null && album.artworkUrl!.isNotEmpty
        ? '&art=${Uri.encodeComponent(album.artworkUrl!)}'
        : '';
    context.push(
      '/album/$encodedId?title=${Uri.encodeComponent(album.title)}&artist=${Uri.encodeComponent(album.artist)}$art',
      extra: <String, String?>{
        'title': album.title,
        'artist': album.artist,
        'artworkUrl': album.artworkUrl,
      },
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
      body: FutureBuilder<ArtistBrowseData>(
        future: _artistFuture,
        builder: (context, snapshot) {
          final artist = snapshot.data;
          final displayName =
              artist?.name ??
              widget.artistName ??
              Uri.decodeComponent(widget.artistId);
          final displayArt = artist?.artworkUrl ?? widget.artworkUrl;
          final songs = (artist?.topSongs ?? const <Track>[])
              .take(15)
              .toList(growable: false);
          final albums = artist?.albums ?? const <AlbumSearchHit>[];
          final canonKey = canonicalArtistKey(displayName);
          final isArtistLiked = ref.watch(
            favoriteArtistKeysProvider.select(
              (keys) => canonKey.isNotEmpty && keys.contains(canonKey),
            ),
          );
          final resolvedArtistId = artist?.id ?? Uri.decodeComponent(widget.artistId);
          final pageCount = songs.isEmpty ? 0 : (songs.length / 5).ceil();
          final maxRowsInFirstPage = math.min(5, songs.length);
          final pagerHeight = maxRowsInFirstPage * 74.0;

          return SafeArea(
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
                            const Text('Artist', style: OledTokens.microLabel),
                          ],
                        ),
                      ),
                    ),
                    SliverToBoxAdapter(
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(20, 8, 20, 24),
                        child: Column(
                          children: [
                            Container(
                              width: 136,
                              height: 136,
                              decoration: BoxDecoration(
                                shape: BoxShape.circle,
                                border: Border.all(
                                  color: Colors.white.withValues(alpha: 0.14),
                                  width: 1,
                                ),
                              ),
                              child: TrackArtwork(
                                artworkUrl: displayArt,
                                size: 136,
                                radius: 68,
                                isCircular: true,
                                fallbackIcon: Icons.person_rounded,
                              ),
                            ),
                            const SizedBox(height: 16),
                            Text(
                              displayName,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              textAlign: TextAlign.center,
                              style: OledTokens.displayTitle,
                            ),
                            const SizedBox(height: 16),
                            Wrap(
                              alignment: WrapAlignment.center,
                              spacing: 10,
                              runSpacing: 10,
                              children: [
                                FilledButton.icon(
                                  onPressed: songs.isEmpty
                                      ? null
                                      : () => unawaited(_playTracks(songs)),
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
                                  onPressed: songs.isEmpty
                                      ? null
                                      : () => unawaited(
                                          _playTracks(songs, shuffle: true),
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
                                  key: const Key('artist_dig_unheard_button'),
                                  onPressed: _diggingUnheard
                                      ? null
                                      : () => unawaited(
                                          _digUnheard(
                                            artistName: displayName,
                                            artistBrowseId: resolvedArtistId,
                                            knownTopSongs: songs,
                                          ),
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
                                  icon: _diggingUnheard
                                      ? const SizedBox(
                                          width: 15,
                                          height: 15,
                                          child: CircularProgressIndicator(
                                            strokeWidth: 2,
                                            color: Colors.white,
                                          ),
                                        )
                                      : const Icon(
                                          Icons.explore_outlined,
                                          size: 18,
                                        ),
                                  label: const Text(
                                    'Dig Unheard',
                                    style: TextStyle(fontWeight: FontWeight.w600),
                                  ),
                                ),
                                OutlinedButton.icon(
                                  key: const Key('artist_like_button'),
                                  onPressed: () {
                                    HapticFeedback.lightImpact();
                                    unawaited(
                                      ref
                                          .read(libraryDaoProvider)
                                          .toggleFavoriteArtist(
                                            artistId: resolvedArtistId,
                                            artistName: displayName,
                                            artworkUrl: displayArt,
                                          ),
                                    );
                                  },
                                  style: OutlinedButton.styleFrom(
                                    foregroundColor: isArtistLiked
                                        ? OledTokens.oledBlack
                                        : Colors.white,
                                    backgroundColor: isArtistLiked
                                        ? Colors.white
                                        : Colors.white.withValues(alpha: 0.08),
                                    side: BorderSide(
                                      color: isArtistLiked
                                          ? Colors.white
                                          : OledTheme.hairlineColor,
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
                                  icon: Icon(
                                    isArtistLiked
                                        ? Icons.favorite_rounded
                                        : Icons.favorite_border_rounded,
                                    size: 18,
                                    color: isArtistLiked
                                        ? OledTokens.spiderManRed
                                        : Colors.white,
                                  ),
                                  label: Text(
                                    isArtistLiked ? 'Liked' : 'Like',
                                    style: const TextStyle(
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),
                    ),
                    if (snapshot.connectionState == ConnectionState.waiting &&
                        songs.isEmpty)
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
                    else ...[
                      if (songs.isNotEmpty) ...[
                        const SliverToBoxAdapter(
                          child: Padding(
                            padding: EdgeInsets.fromLTRB(16, 0, 16, 10),
                            child: Text(
                              'Top Songs',
                              style: OledTokens.sectionHeader,
                            ),
                          ),
                        ),
                        SliverToBoxAdapter(
                          child: Column(
                            children: [
                              SizedBox(
                                height: pagerHeight,
                                child: PageView.builder(
                                  key: const Key('artist_top_songs_pager'),
                                  controller: _songsPageController,
                                  padEnds: false,
                                  physics: const BouncingScrollPhysics(),
                                  itemCount: pageCount,
                                  onPageChanged: (idx) =>
                                      setState(() => _songsPageIndex = idx),
                                  itemBuilder: (context, pageIdx) {
                                    final start = pageIdx * 5;
                                    final end = math.min(
                                      start + 5,
                                      songs.length,
                                    );
                                    final slice = songs.sublist(start, end);
                                    return Padding(
                                      padding: EdgeInsets.fromLTRB(
                                        pageIdx == 0 ? 16 : 6,
                                        0,
                                        6,
                                        0,
                                      ),
                                      child: Column(
                                        children: [
                                          for (
                                            var localIdx = 0;
                                            localIdx < slice.length;
                                            localIdx++
                                          )
                                            _ArtistSongRow(
                                              track: slice[localIdx],
                                              rank: start + localIdx + 1,
                                              download:
                                                  downloadsMap[slice[localIdx]
                                                      .id],
                                              isCurrent:
                                                  currentTrackId ==
                                                  slice[localIdx].id,
                                              isPlaying: isPlaying,
                                              onTap: () {
                                                HapticFeedback.selectionClick();
                                                unawaited(
                                                  ref
                                                      .read(
                                                        audioHandlerProvider,
                                                      )
                                                      .playQueue(
                                                        songs,
                                                        initialIndex:
                                                            start + localIdx,
                                                      ),
                                                );
                                              },
                                              onDownload: () => unawaited(
                                                showDownloadSourceSheet(
                                                  context,
                                                  ref,
                                                  slice[localIdx],
                                                ),
                                              ),
                                              onMore: () => unawaited(
                                                showTrackOptionsSheet(
                                                  context,
                                                  ref,
                                                  slice[localIdx],
                                                ),
                                              ),
                                            ),
                                        ],
                                      ),
                                    );
                                  },
                                ),
                              ),
                              if (pageCount > 1) ...[
                                const SizedBox(height: 6),
                                Row(
                                  key: const Key('artist_top_songs_dots'),
                                  mainAxisAlignment: MainAxisAlignment.center,
                                  children: [
                                    for (var i = 0; i < pageCount; i++)
                                      AnimatedContainer(
                                        duration: const Duration(
                                          milliseconds: 180,
                                        ),
                                        margin: const EdgeInsets.symmetric(
                                          horizontal: 3,
                                        ),
                                        width: i == _songsPageIndex ? 16 : 6,
                                        height: 6,
                                        decoration: BoxDecoration(
                                          color: i == _songsPageIndex
                                              ? Colors.white
                                              : Colors.white.withValues(
                                                  alpha: 0.25,
                                                ),
                                          borderRadius: BorderRadius.circular(
                                            OledTokens.radiusPill,
                                          ),
                                        ),
                                      ),
                                  ],
                                ),
                              ],
                            ],
                          ),
                        ),
                      ],
                      if (albums.isNotEmpty)
                        SliverToBoxAdapter(
                          child: Padding(
                            padding: const EdgeInsets.only(top: 24),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                const Padding(
                                  padding: EdgeInsets.symmetric(horizontal: 16),
                                  child: Text(
                                    'Albums & Singles',
                                    style: OledTokens.sectionHeader,
                                  ),
                                ),
                                const SizedBox(height: 12),
                                RepaintBoundary(
                                  child: SizedBox(
                                    height: 194,
                                    child: ListView.separated(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 16,
                                      ),
                                      scrollDirection: Axis.horizontal,
                                      physics: const BouncingScrollPhysics(),
                                      itemCount: albums.length,
                                      separatorBuilder: (_, _) =>
                                          const SizedBox(width: 14),
                                      itemBuilder: (context, index) {
                                        final album = albums[index];
                                        return TactileScale(
                                          onTap: () => _openAlbum(album),
                                          child: SizedBox(
                                            width: 140,
                                            child: Column(
                                              crossAxisAlignment:
                                                  CrossAxisAlignment.start,
                                              children: [
                                                TrackArtwork(
                                                  artworkUrl: album.artworkUrl,
                                                  size: 140,
                                                  radius: 14,
                                                  memCacheWidth: 360,
                                                  fallbackIcon:
                                                      Icons.album_rounded,
                                                ),
                                                const SizedBox(height: 8),
                                                Text(
                                                  album.title,
                                                  maxLines: 1,
                                                  overflow:
                                                      TextOverflow.ellipsis,
                                                  style: OledTokens.trackTitle,
                                                ),
                                                const SizedBox(height: 2),
                                                Text(
                                                  album.year ?? album.artist,
                                                  maxLines: 1,
                                                  overflow:
                                                      TextOverflow.ellipsis,
                                                  style:
                                                      OledTokens.trackSubtitle,
                                                ),
                                              ],
                                            ),
                                          ),
                                        );
                                      },
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                    ],
                    SliverToBoxAdapter(child: SizedBox(height: bottomReserve)),
                  ],
                ),
          );
        },
      ),
    );
  }
}

class _ArtistSongRow extends StatelessWidget {
  const _ArtistSongRow({
    required this.track,
    required this.rank,
    required this.download,
    required this.isCurrent,
    required this.isPlaying,
    required this.onTap,
    required this.onDownload,
    required this.onMore,
  });

  final Track track;
  final int rank;
  final DownloadItem? download;
  final bool isCurrent;
  final bool isPlaying;
  final VoidCallback onTap;
  final VoidCallback onDownload;
  final VoidCallback onMore;

  @override
  Widget build(BuildContext context) {
    final isCompleted = download?.status == DownloadStatus.completed;
    final isDownloading =
        download?.status == DownloadStatus.downloading ||
        download?.status == DownloadStatus.queued;

    return RepaintBoundary(
      child: SizedBox(
        height: 74,
        child: Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: Material(
            color: OledTokens.obsidianSurface,
            clipBehavior: Clip.antiAlias,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(OledTokens.radiusCard),
              side: BorderSide(color: OledTheme.hairlineColor, width: 0.75),
            ),
            child: ListTile(
              dense: true,
              contentPadding: const EdgeInsets.fromLTRB(10, 0, 4, 0),
              onTap: onTap,
              onLongPress: () {
                HapticFeedback.mediumImpact();
                onMore();
              },
              leading: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  SizedBox(
                    width: 22,
                    child: Center(
                      child: isCurrent && isPlaying
                          ? const MiniEqualizer(isPlaying: true, size: 13)
                          : Text('$rank', style: OledTokens.microLabel),
                    ),
                  ),
                  const SizedBox(width: 8),
                  TrackArtwork(
                    artworkUrl: track.artworkUrl,
                    size: 44,
                    radius: 8,
                    memCacheWidth: 160,
                  ),
                ],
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
                      download?.status == DownloadStatus.completed) ...[
                    const SizedBox(width: 2),
                    DownloadedBadge(
                      size: 14,
                      track: track,
                      interactive:
                          download?.status == DownloadStatus.completed,
                    ),
                  ],
                ],
              ),
              trailing: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (isDownloading)
                    SizedBox(
                      width: 32,
                      height: 36,
                      child: Center(
                        child: SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(
                            value: (download?.progress ?? 0) > 0
                                ? download!.progress
                                : null,
                            strokeWidth: 2,
                          ),
                        ),
                      ),
                    )
                  else
                    IconButton(
                      tooltip: isCompleted ? 'Saved offline' : 'Download',
                      padding: EdgeInsets.zero,
                      constraints: const BoxConstraints(
                        minWidth: 32,
                        minHeight: 36,
                      ),
                      icon: Icon(
                        isCompleted
                            ? Icons.download_done_rounded
                            : Icons.download_outlined,
                        size: 19,
                        color: isCompleted
                            ? OledTokens.statusSuccess
                            : OledTokens.textSecondary,
                      ),
                      onPressed: isCompleted ? null : onDownload,
                    ),
                  IconButton(
                    tooltip: 'More options',
                    padding: EdgeInsets.zero,
                    constraints: const BoxConstraints(
                      minWidth: 32,
                      minHeight: 36,
                    ),
                    icon: const Icon(
                      Icons.more_vert_rounded,
                      size: 19,
                      color: OledTokens.textSecondary,
                    ),
                    onPressed: onMore,
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
