import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../audio/audio_providers.dart';
import '../core/constants/app_constants.dart';
import '../core/social/collab_blend_service.dart';
import '../core/theme/oled_tokens.dart';
import '../core/utils/formatters.dart';
import '../data/db/app_database.dart';
import '../data/db/daos/library_dao.dart';
import '../data/models/download_item.dart';
import '../data/models/track.dart';
import '../data/providers/audio_provider.dart';
import '../features/social/social_sheets.dart';
import '../features/sync/cloud_sync_sheet.dart';
import '../theme/oled_theme.dart';
import '../widgets/download_source_sheet.dart';
import '../widgets/melo_shell.dart';
import '../widgets/mini_equalizer.dart';
import '../widgets/playlist_collage_artwork.dart';
import '../widgets/playlist_name_dialog.dart';
import '../widgets/spotify_import_sheet.dart';
import '../widgets/downloaded_badge.dart';
import '../widgets/swipeable_track_tile.dart';
import '../widgets/track_artwork.dart';
import '../widgets/track_options_sheet.dart';

/// Apple Music-inspired OLED Playlist Detail screen handling Smart Auto-Playlists
/// (`Liked Songs`, `Most Played`, `Recently Added`), user playlists with drag
/// reordering & swipe removal, and one-tap `"Download All"` offline vault queuing.
class PlaylistScreen extends ConsumerStatefulWidget {
  const PlaylistScreen({
    super.key,
    required this.playlistId,
    this.titleHint,
  });

  final String playlistId;
  final String? titleHint;

  bool get isSmartPlaylist =>
      playlistId == AppConstants.smartPlaylistLikedId ||
      playlistId == AppConstants.smartPlaylistMostPlayedId ||
      playlistId == AppConstants.smartPlaylistRecentlyAddedId;

  @override
  ConsumerState<PlaylistScreen> createState() => _PlaylistScreenState();
}

class _PlaylistScreenState extends ConsumerState<PlaylistScreen> {
  final TextEditingController _searchController = TextEditingController();
  String _searchQuery = '';
  bool _searchExpanded = false;
  final bool _queuingAll = false;

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  void _touchPlaylistPlayed() {
    if (widget.isSmartPlaylist) return;
    unawaited(
      ref.read(libraryDaoProvider).touchPlaylistLastPlayed(widget.playlistId),
    );
  }

  void _showSnackBar(String msg) {
    if (!mounted) return;
    showMeloNotice(ScaffoldMessenger.maybeOf(context), msg);
  }

  Future<void> _playTracks(
    List<Track> tracks, {
    bool shuffle = false,
    String playSource = 'playlist',
  }) async {
    if (tracks.isEmpty) return;
    HapticFeedback.selectionClick();
    _touchPlaylistPlayed();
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
      _showSnackBar('No downloaded songs in this playlist');
      return;
    }
    final queue = List<Track>.from(playable);
    if (shuffle && queue.length > 1) {
      queue.shuffle(math.Random());
    }
    await ref
        .read(audioHandlerProvider)
        .playQueueFromSource(queue, initialIndex: 0, playSource: playSource);
  }

  Future<void> _downloadAll(
    List<Track> tracks,
    Map<String, DownloadItem> downloadsMap,
  ) async {
    if (tracks.isEmpty || _queuingAll) return;
    HapticFeedback.lightImpact();

    final targets = tracks.where((t) {
      if (t.source == 'local') return false;
      final dl = downloadsMap[t.id];
      return dl == null || dl.status != DownloadStatus.completed;
    }).toList(growable: false);

    if (targets.isEmpty) {
      _showSnackBar('All songs are already saved offline');
      return;
    }

    await showBatchDownloadSourceSheet(
      context,
      ref,
      tracks: targets,
      remainingCount: targets.length,
      collectionTitle: widget.titleHint ?? 'Playlist',
    );
  }

  Future<void> _renamePlaylist(PlaylistRow playlist) async {
    final nextName = await showPlaylistNameDialog(
      context,
      title: 'Rename Playlist',
      confirmLabel: 'Save',
      initialValue: playlist.name,
    );
    if (nextName == null || nextName.isEmpty || nextName == playlist.name) {
      return;
    }

    await ref.read(libraryDaoProvider).upsertPlaylist(
      id: playlist.id,
      name: nextName,
      description: playlist.description,
      artworkUrl: playlist.artworkUrl,
      sourceUrl: playlist.sourceUrl,
    );
  }

  Future<void> _removeCollaboration(PlaylistRow playlist) async {
    final confirmed = await showDialog<bool>(
      context: context,
      useRootNavigator: true,
      builder: (dialogCtx) {
        return AlertDialog(
          backgroundColor: OledTokens.obsidianSurface,
          title: const Text('Remove Collaboration?', style: OledTokens.sectionHeader),
          content: const Text(
            'Remove collaboration? Invite codes will stop working, your playlist will return to private across your devices, and friends will keep a frozen personal copy.',
            style: OledTokens.trackSubtitle,
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogCtx).pop(false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(dialogCtx).pop(true),
              style: FilledButton.styleFrom(
                backgroundColor: OledTokens.statusDanger,
                foregroundColor: Colors.white,
              ),
              child: const Text('Remove'),
            ),
          ],
        );
      },
    );
    if (confirmed != true || !mounted) return;
    final res = await ref
        .read(collabBlendServiceProvider)
        .removeCollaborationAsOwner(
          playlistId: playlist.id,
          playlistName: playlist.name,
          libraryDao: ref.read(libraryDaoProvider),
          tracksDao: ref.read(tracksDaoProvider),
        );
    if (!mounted) return;
    if (!res.ok) {
      _showSnackBar(res.error ?? 'Could not remove collaboration right now.');
      return;
    }
    ref.invalidate(collabPlaylistsProvider);
    ref.invalidate(playlistsStreamProvider);
    _showSnackBar('Collaboration removed — playlist is private again');
  }

  Future<void> _deletePlaylist(PlaylistRow playlist) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) {
        return AlertDialog(
          backgroundColor: OledTokens.obsidianSurface,
          title: const Text('Delete Playlist?', style: OledTokens.sectionHeader),
          content: Text(
            'Delete "${playlist.name}" from your Library? Downloaded songs remain safe.',
            style: OledTokens.trackSubtitle,
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(ctx).pop(true),
              style: FilledButton.styleFrom(
                backgroundColor: OledTokens.statusDanger,
                foregroundColor: Colors.white,
              ),
              child: const Text('Delete'),
            ),
          ],
        );
      },
    );
    if (confirmed != true || !mounted) return;
    await ref.read(libraryDaoProvider).deletePlaylist(playlist.id);
    if (!mounted) return;
    if (context.canPop()) {
      context.pop();
    } else {
      context.go('/library');
    }
  }

  Future<void> _onReorderTracks(
    List<Track> allTracks,
    int oldIndex,
    int newIndex,
  ) async {
    var targetIndex = newIndex;
    if (oldIndex < targetIndex) {
      targetIndex -= 1;
    }
    if (oldIndex == targetIndex ||
        oldIndex < 0 ||
        oldIndex >= allTracks.length ||
        targetIndex < 0 ||
        targetIndex >= allTracks.length) {
      return;
    }
    final reordered = List<Track>.from(allTracks);
    final moved = reordered.removeAt(oldIndex);
    reordered.insert(targetIndex, moved);
    await ref.read(libraryDaoProvider).replacePlaylistTracks(
      playlistId: widget.playlistId,
      trackIds: reordered.map((t) => t.id).toList(growable: false),
    );
  }

  Future<void> _removeTrackWithUndo({
    required Track track,
    required List<Track> previousTracks,
  }) async {
    final dao = ref.read(libraryDaoProvider);
    final previousIds = previousTracks.map((t) => t.id).toList(growable: false);
    await dao.removeTrackFromPlaylist(
      playlistId: widget.playlistId,
      trackId: track.id,
    );
    if (!widget.isSmartPlaylist) {
      final isSignedIn = ref.read(cloudSyncControllerProvider).isSignedIn;
      if (isSignedIn) {
        final colList =
            ref.read(collabPlaylistsProvider).valueOrNull ?? const <CollabPlaylistDetails>[];
        final localMeta = ref.read(localCollabMetaProvider).valueOrNull?[widget.playlistId];
        final isCollab = colList.any((c) => c.id == widget.playlistId && c.hasActiveCollab) ||
            (localMeta?.hasActiveCollab ?? false);
        if (isCollab) {
          unawaited(
            ref
                .read(collabBlendServiceProvider)
                .syncCollabChanges(
                  playlistId: widget.playlistId,
                  changes: [
                    <String, dynamic>{
                      'trackKey': '${track.source}:${track.sourceId.isNotEmpty ? track.sourceId : track.id}',
                      'isDeleted': true,
                      'updatedAt': DateTime.now().millisecondsSinceEpoch,
                    },
                  ],
                )
                .then((_) => ref.invalidate(collabPlaylistsProvider)),
          );
        }
      }
    }
    if (!mounted) return;
    final messenger = ScaffoldMessenger.maybeOf(context);
    messenger
      ?..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text('Removed "${track.title}"'),
          action: SnackBarAction(
            label: AppConstants.copyUndo,
            onPressed: () {
              unawaited(
                dao.replacePlaylistTracks(
                  playlistId: widget.playlistId,
                  trackIds: previousIds,
                ),
              );
            },
          ),
        ),
      );
  }

  String _smartTitle() {
    switch (widget.playlistId) {
      case AppConstants.smartPlaylistLikedId:
        return AppConstants.copyLikedSongs;
      case AppConstants.smartPlaylistMostPlayedId:
        return AppConstants.copyMostPlayed;
      case AppConstants.smartPlaylistRecentlyAddedId:
        return AppConstants.copyRecentlyAdded;
      default:
        return widget.titleHint ?? 'Playlist';
    }
  }

  IconData _smartFallbackIcon() {
    switch (widget.playlistId) {
      case AppConstants.smartPlaylistLikedId:
        return Icons.favorite_rounded;
      case AppConstants.smartPlaylistMostPlayedId:
        return Icons.local_fire_department_rounded;
      case AppConstants.smartPlaylistRecentlyAddedId:
        return Icons.auto_awesome_rounded;
      default:
        return Icons.queue_music_rounded;
    }
  }

  @override
  Widget build(BuildContext context) {
    final downloadsList =
        ref.watch(downloadsListProvider).valueOrNull ?? const <DownloadItem>[];
    final downloadsMap = {for (final d in downloadsList) d.trackId: d};
    final downloadedOnly = ref.watch(downloadedOnlyModeProvider);
    final currentTrackId = ref.watch(
      currentTrackProvider.select((v) => v.valueOrNull?.id),
    );
    final isPlaying = ref.watch(
      playbackStateProvider.select((v) => v.valueOrNull?.playing ?? false),
    );
    final bottomReserve = MediaQuery.paddingOf(context).bottom + 148;

    final PlaylistRow? dbPlaylist;
    if (widget.isSmartPlaylist) {
      dbPlaylist = null;
    } else {
      final allPlaylists =
          ref.watch(playlistsStreamProvider).valueOrNull ?? const <PlaylistRow>[];
      PlaylistRow? matched;
      for (final p in allPlaylists) {
        if (p.id == widget.playlistId) {
          matched = p;
          break;
        }
      }
      dbPlaylist = matched;
    }

    final List<Track> rawTracks;
    if (widget.playlistId == AppConstants.smartPlaylistLikedId) {
      rawTracks =
          ref.watch(favoritesStreamProvider).valueOrNull ?? const <Track>[];
    } else if (widget.playlistId == AppConstants.smartPlaylistMostPlayedId) {
      rawTracks =
          ref.watch(mostPlayedTracksProvider).valueOrNull ?? const <Track>[];
    } else if (widget.playlistId == AppConstants.smartPlaylistRecentlyAddedId) {
      rawTracks =
          ref.watch(recentlyAddedTracksProvider).valueOrNull ?? const <Track>[];
    } else {
      rawTracks =
          ref.watch(_playlistTracksProvider(widget.playlistId)).valueOrNull ??
          const <Track>[];
    }

    final collabList =
        ref.watch(collabPlaylistsProvider).valueOrNull ??
        const <CollabPlaylistDetails>[];
    final localCollabMap =
        ref.watch(localCollabMetaProvider).valueOrNull ??
        const <String, PlaylistCollabMeta>{};
    final localCollabMeta = widget.isSmartPlaylist
        ? null
        : localCollabMap[widget.playlistId];
    CollabPlaylistDetails? collabInfo;
    if (!widget.isSmartPlaylist) {
      for (final c in collabList) {
        if (c.id == widget.playlistId && c.hasActiveCollab) {
          collabInfo = c;
          break;
        }
      }
    }
    final hasActiveCollab = !widget.isSmartPlaylist &&
        ((collabInfo != null && collabInfo.hasActiveCollab) ||
            (localCollabMeta != null && localCollabMeta.hasActiveCollab));
    final collabMemberCount =
        (collabInfo != null && collabInfo.members.isNotEmpty)
        ? collabInfo.members.length
        : 1;
    final currentCachedUserId = ref.read(cloudSyncServiceProvider).cachedUserId;
    final isCollabOwner = hasActiveCollab &&
        ((collabInfo != null &&
                collabInfo.ownerId == (currentCachedUserId ?? collabInfo.ownerId)) ||
            (localCollabMeta?.collabRole == 'owner'));
    final effectiveRawTracks =
        (collabInfo != null && (dbPlaylist == null || collabInfo.tracks.isNotEmpty))
            ? collabInfo.tracks.map((e) => e.track).toList(growable: false)
            : rawTracks;
    final addedByByTrackId = <String, String>{
      if (collabInfo != null)
        for (final item in collabInfo.tracks)
          item.track.id: item.addedByName,
    };

    final baseTracks = downloadedOnly
        ? effectiveRawTracks
            .where((t) {
              if (t.source == 'local') return true;
              return downloadsMap[t.id]?.status == DownloadStatus.completed;
            })
            .toList(growable: false)
        : effectiveRawTracks;

    final queryNormalized = _searchQuery.trim().toLowerCase();
    final displayedTracks = queryNormalized.isEmpty
        ? baseTracks
        : baseTracks
            .where(
              (t) =>
                  t.title.toLowerCase().contains(queryNormalized) ||
                  t.artist.toLowerCase().contains(queryNormalized) ||
                  (t.album?.toLowerCase().contains(queryNormalized) ?? false),
            )
            .toList(growable: false);

    final title = widget.isSmartPlaylist
        ? _smartTitle()
        : (dbPlaylist?.name ?? collabInfo?.name ?? widget.titleHint ?? 'Playlist');
    final totalDurationMs = displayedTracks.fold<int>(
      0,
      (sum, t) => sum + t.durationMs,
    );

    final downloadableTracks = displayedTracks
        .where((t) => t.source != 'local')
        .toList(growable: false);
    final completedCount = downloadableTracks
        .where((t) => downloadsMap[t.id]?.status == DownloadStatus.completed)
        .length;
    final activeOrQueuedCount = downloadableTracks
        .where((t) {
          final st = downloadsMap[t.id]?.status;
          return st == DownloadStatus.downloading || st == DownloadStatus.queued;
        })
        .length;
    final allDownloaded =
        downloadableTracks.isNotEmpty &&
        completedCount == downloadableTracks.length;

    final canReorder =
        !widget.isSmartPlaylist && !downloadedOnly && queryNormalized.isEmpty;

    return Scaffold(
      backgroundColor: OledTokens.oledBlack,
      body: Stack(
        children: [
          Positioned(
            top: 0,
            left: 0,
            right: 0,
            height: 280,
            child: IgnorePointer(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [
                      const Color(0xFF282834).withValues(alpha: 0.42),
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
                    padding: const EdgeInsets.fromLTRB(12, 8, 12, 6),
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
                              context.go('/library');
                            }
                          },
                        ),
                        Expanded(
                          child: Row(
                            children: [
                              Text(
                                widget.isSmartPlaylist
                                    ? 'Smart Collection'
                                    : (hasActiveCollab
                                          ? 'Collaborative Playlist'
                                          : 'Playlist'),
                                style: OledTokens.microLabel,
                              ),
                              if (hasActiveCollab) ...[
                                const SizedBox(width: 8),
                                Container(
                                  key: const Key('playlist_collab_pill'),
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 8,
                                    vertical: 3,
                                  ),
                                  decoration: BoxDecoration(
                                    color: Colors.white.withValues(alpha: 0.08),
                                    borderRadius: BorderRadius.circular(99),
                                    border: Border.all(
                                      color: Colors.white.withValues(alpha: 0.14),
                                    ),
                                  ),
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      const Icon(
                                        Icons.people_outline,
                                        size: 12,
                                        color: Colors.white,
                                      ),
                                      const SizedBox(width: 4),
                                      Text(
                                        'Collab · $collabMemberCount',
                                        style: const TextStyle(
                                          color: Colors.white,
                                          fontSize: 11,
                                          fontWeight: FontWeight.w700,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ),
                        if (hasActiveCollab)
                          IconButton(
                            tooltip: 'Manage Collaborators',
                            icon: const Icon(
                              Icons.group_outlined,
                              color: Colors.white70,
                            ),
                            onPressed: () {
                              final sync = ref.read(cloudSyncServiceProvider);
                              final svc = ref.read(collabBlendServiceProvider);
                              final cachedInfo = collabInfo;
                              final fallbackCollabId =
                                  localCollabMeta?.collabId ?? widget.playlistId;
                              unawaited(() async {
                                CollabPlaylistDetails? targetInfo = cachedInfo;
                                if (targetInfo == null) {
                                  final fetched = await svc.getCollabPlaylist(
                                    fallbackCollabId,
                                  );
                                  if (fetched.ok && fetched.details != null) {
                                    svc.recordOptimisticCollab(fetched.details!);
                                    targetInfo = fetched.details;
                                    ref.invalidate(collabPlaylistsProvider);
                                  }
                                }
                                final sess = await sync.loadSession();
                                if (!context.mounted) return;
                                if (targetInfo == null) {
                                  ScaffoldMessenger.maybeOf(context)?.showSnackBar(
                                    const SnackBar(
                                      content: Text(
                                        'Could not load collaboration details right now.',
                                      ),
                                    ),
                                  );
                                  return;
                                }
                                await showCollabManageSheet(
                                  context,
                                  ref,
                                  details: targetInfo,
                                  currentUserId: sess?.userId,
                                );
                              }());
                            },
                          )
                        else if (dbPlaylist != null)
                          IconButton(
                            key: const Key('playlist_make_collab_button'),
                            tooltip: 'Make Collaborative',
                            icon: const Icon(
                              Icons.group_add_outlined,
                              color: Colors.white70,
                            ),
                            onPressed: () async {
                              final targetPlaylist = dbPlaylist;
                              if (targetPlaylist == null) return;
                              final isSignedIn = ref
                                  .read(cloudSyncControllerProvider)
                                  .isSignedIn;
                              if (!isSignedIn) {
                                await showCloudSyncSheet(context, ref);
                                return;
                              }
                              final res = await ref
                                  .read(collabBlendServiceProvider)
                                  .createCollabPlaylist(
                                    name: targetPlaylist.name,
                                    playlistId: targetPlaylist.id,
                                    tracks: effectiveRawTracks,
                                    libraryDaoOverride:
                                        ref.read(libraryDaoProvider),
                                  );
                              if (!context.mounted) return;
                              if (!res.ok || res.details == null) {
                                ScaffoldMessenger.maybeOf(context)?.showSnackBar(
                                  SnackBar(
                                    content: Text(
                                      res.error ?? 'Could not share playlist',
                                    ),
                                  ),
                                );
                                return;
                              }
                              ref.invalidate(collabPlaylistsProvider);
                              ref.invalidate(playlistsStreamProvider);
                              final sess = await ref
                                  .read(cloudSyncServiceProvider)
                                  .loadSession();
                              if (!context.mounted) return;
                              await showCollabManageSheet(
                                context,
                                ref,
                                details: res.details!,
                                currentUserId: sess?.userId,
                              );
                            },
                          ),
                        if (dbPlaylist != null)
                          PopupMenuButton<String>(
                            key: const Key('playlist_overflow_menu'),
                            tooltip: 'More options',
                            color: OledTokens.obsidianElevated,
                            icon: const Icon(
                              Icons.more_vert_rounded,
                              color: Colors.white,
                            ),
                            onSelected: (choice) {
                              final row = dbPlaylist;
                              if (row == null) return;
                              if (choice == 'rename') {
                                unawaited(_renamePlaylist(row));
                              } else if (choice == 'import') {
                                unawaited(
                                  showImportPlaylistSheet(
                                    context,
                                    ref,
                                    targetPlaylistId: row.id,
                                    targetPlaylistName: row.name,
                                  ),
                                );
                              } else if (choice == 'download_all') {
                                unawaited(
                                  _downloadAll(displayedTracks, downloadsMap),
                                );
                              } else if (choice == 'share_collab') {
                                final sync = ref.read(cloudSyncServiceProvider);
                                final svc = ref.read(collabBlendServiceProvider);
                                final cachedInfo = collabInfo;
                                final fallbackCollabId =
                                    localCollabMeta?.collabId ?? row.id;
                                unawaited(() async {
                                  CollabPlaylistDetails? targetInfo =
                                      cachedInfo;
                                  if (targetInfo == null) {
                                    final fetched = await svc.getCollabPlaylist(
                                      fallbackCollabId,
                                    );
                                    if (fetched.ok && fetched.details != null) {
                                      targetInfo = fetched.details;
                                    }
                                  }
                                  final sess = await sync.loadSession();
                                  if (!context.mounted || targetInfo == null) {
                                    return;
                                  }
                                  await showCollabManageSheet(
                                    context,
                                    ref,
                                    details: targetInfo,
                                    currentUserId: sess?.userId,
                                  );
                                }());
                              } else if (choice == 'remove_collab') {
                                unawaited(_removeCollaboration(row));
                              } else if (choice == 'delete') {
                                unawaited(_deletePlaylist(row));
                              }
                            },
                            itemBuilder: (_) => [
                              const PopupMenuItem(
                                value: 'rename',
                                child: Text(
                                  'Rename Playlist',
                                  style: OledTokens.trackTitle,
                                ),
                              ),
                              const PopupMenuItem(
                                value: 'import',
                                child: Text(
                                  'Import Tracks into This Playlist',
                                  style: OledTokens.trackTitle,
                                ),
                              ),
                              const PopupMenuItem(
                                value: 'download_all',
                                child: Text(
                                  AppConstants.copyDownloadAll,
                                  style: OledTokens.trackTitle,
                                ),
                              ),
                              if (hasActiveCollab)
                                const PopupMenuItem(
                                  value: 'share_collab',
                                  child: Text(
                                    'Share Collab QR & Code',
                                    style: OledTokens.trackTitle,
                                  ),
                                ),
                              if (isCollabOwner)
                                PopupMenuItem(
                                  value: 'remove_collab',
                                  child: Text(
                                    'Remove Collaboration',
                                    style: OledTokens.trackTitle.copyWith(
                                      color: OledTokens.statusDanger,
                                    ),
                                  ),
                                ),
                              PopupMenuItem(
                                value: 'delete',
                                child: Text(
                                  'Delete Playlist',
                                  style: OledTokens.trackTitle.copyWith(
                                    color: OledTokens.statusDanger,
                                  ),
                                ),
                              ),
                            ],
                          ),
                      ],
                    ),
                  ),
                ),
                SliverToBoxAdapter(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(20, 2, 20, 10),
                    child: Column(
                      children: [
                        Container(
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(16),
                            boxShadow: [
                              BoxShadow(
                                color: Colors.black.withValues(alpha: 0.65),
                                blurRadius: 28,
                                offset: const Offset(0, 14),
                              ),
                            ],
                          ),
                          child: PlaylistCollageArtwork(
                            explicitArtworkUrl: dbPlaylist?.artworkUrl,
                            tracks: rawTracks,
                            size: 132,
                            radius: 16,
                            fallbackIcon: _smartFallbackIcon(),
                          ),
                        ),
                        const SizedBox(height: 8),
                        Text(
                          title,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          textAlign: TextAlign.center,
                          style: OledTokens.displayTitle,
                        ),
                        const SizedBox(height: 6),
                        Text(
                          '${displayedTracks.length} songs${totalDurationMs > 0 ? ' · ${MeloFormatters.formatDurationMs(totalDurationMs)}' : ''}',
                          style: OledTokens.trackSubtitle,
                        ),
                        const SizedBox(height: 18),
                        Wrap(
                          spacing: 10,
                          runSpacing: 10,
                          alignment: WrapAlignment.center,
                          children: [
                            FilledButton.icon(
                              onPressed: displayedTracks.isEmpty
                                  ? null
                                  : () => unawaited(
                                      _playTracks(displayedTracks),
                                    ),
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
                              icon: const Icon(Icons.play_arrow_rounded, size: 20),
                              label: const Text(
                                'Play',
                                style: TextStyle(fontWeight: FontWeight.w700),
                              ),
                            ),
                            OutlinedButton.icon(
                              onPressed: displayedTracks.isEmpty
                                  ? null
                                  : () => unawaited(
                                      _playTracks(displayedTracks, shuffle: true),
                                    ),
                              style: OutlinedButton.styleFrom(
                                foregroundColor: Colors.white,
                                backgroundColor: Colors.white.withValues(
                                  alpha: 0.08,
                                ),
                                side: BorderSide(color: OledTheme.hairlineColor),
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
                              icon: const Icon(Icons.shuffle_rounded, size: 18),
                              label: const Text(
                                'Shuffle',
                                style: TextStyle(fontWeight: FontWeight.w600),
                              ),
                            ),
                            OutlinedButton.icon(
                              onPressed: (downloadableTracks.isEmpty ||
                                      allDownloaded ||
                                      _queuingAll)
                                  ? null
                                  : () => unawaited(
                                      _downloadAll(
                                        displayedTracks,
                                        downloadsMap,
                                      ),
                                    ),
                              style: OutlinedButton.styleFrom(
                                foregroundColor: allDownloaded
                                    ? OledTokens.statusSuccess
                                    : Colors.white,
                                backgroundColor: Colors.white.withValues(
                                  alpha: 0.08,
                                ),
                                side: BorderSide(
                                  color: allDownloaded
                                      ? OledTokens.statusSuccess.withValues(
                                          alpha: 0.5,
                                        )
                                      : OledTheme.hairlineColor,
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
                              icon: Icon(
                                allDownloaded
                                    ? Icons.download_done_rounded
                                    : Icons.download_outlined,
                                size: 18,
                              ),
                              label: Text(
                                allDownloaded
                                    ? 'Downloaded'
                                    : (activeOrQueuedCount > 0 || _queuingAll)
                                        ? 'Downloading $completedCount of ${downloadableTracks.length}...'
                                        : AppConstants.copyDownloadAll,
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
                if (baseTracks.isNotEmpty)
                  SliverToBoxAdapter(
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
                      child: _searchExpanded
                          ? TextField(
                              key: const Key('playlist_search_field'),
                              controller: _searchController,
                              autofocus: true,
                              onChanged: (val) =>
                                  setState(() => _searchQuery = val),
                              style: OledTokens.trackTitle,
                              cursorColor: Colors.white,
                              decoration: InputDecoration(
                                isDense: true,
                                filled: true,
                                fillColor: OledTokens.obsidianSurface,
                                hintText: 'Find in playlist...',
                                hintStyle: OledTokens.trackSubtitle.copyWith(
                                  color: OledTokens.textMuted,
                                ),
                                prefixIcon: const Icon(
                                  Icons.search_rounded,
                                  size: 18,
                                  color: OledTokens.textSecondary,
                                ),
                                suffixIcon: IconButton(
                                  key: const Key('playlist_search_clear'),
                                  tooltip: 'Clear search',
                                  onPressed: () {
                                    _searchController.clear();
                                    setState(() {
                                      _searchQuery = '';
                                      _searchExpanded = false;
                                    });
                                  },
                                  icon: const Icon(
                                    Icons.close_rounded,
                                    size: 17,
                                    color: OledTokens.textSecondary,
                                  ),
                                ),
                                contentPadding: const EdgeInsets.symmetric(
                                  horizontal: 14,
                                  vertical: 8,
                                ),
                                enabledBorder: OutlineInputBorder(
                                  borderRadius: BorderRadius.circular(14),
                                  borderSide: BorderSide(
                                    color: OledTheme.hairlineColor,
                                  ),
                                ),
                                focusedBorder: OutlineInputBorder(
                                  borderRadius: BorderRadius.circular(14),
                                  borderSide: const BorderSide(
                                    color: Colors.white54,
                                  ),
                                ),
                              ),
                            )
                          : InkWell(
                              key: const Key('playlist_search_trigger'),
                              borderRadius: BorderRadius.circular(14),
                              onTap: () =>
                                  setState(() => _searchExpanded = true),
                              child: Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 14,
                                  vertical: 10,
                                ),
                                decoration: BoxDecoration(
                                  color: OledTokens.obsidianSurface,
                                  borderRadius: BorderRadius.circular(14),
                                  border: Border.all(
                                    color: OledTheme.hairlineColor,
                                  ),
                                ),
                                child: const Row(
                                  children: [
                                    Icon(
                                      Icons.search_rounded,
                                      size: 18,
                                      color: OledTokens.textSecondary,
                                    ),
                                    SizedBox(width: 10),
                                    Text(
                                      'Find in playlist...',
                                      style: TextStyle(
                                        fontSize: 13,
                                        color: OledTokens.textMuted,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                    ),
                  ),
                if (displayedTracks.isEmpty)
                  SliverToBoxAdapter(
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 24,
                        vertical: 32,
                      ),
                      child: Center(
                        child: Text(
                          queryNormalized.isNotEmpty
                              ? 'No songs match your search'
                              : downloadedOnly
                                  ? 'No downloaded songs in this playlist yet'
                                  : 'No songs in this playlist yet',
                          style: OledTokens.trackSubtitle,
                          textAlign: TextAlign.center,
                        ),
                      ),
                    ),
                  )
                else if (canReorder)
                  SliverPadding(
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    sliver: SliverReorderableList(
                      itemCount: displayedTracks.length,
                      proxyDecorator: darkReorderProxyDecorator,
                      onReorderItem: (oldIdx, newIdx) => unawaited(
                        _onReorderTracks(rawTracks, oldIdx, newIdx),
                      ),
                      itemBuilder: (context, index) {
                        final track = displayedTracks[index];
                        return Dismissible(
                          key: ValueKey('pl_${widget.playlistId}_${track.id}'),
                          direction: DismissDirection.endToStart,
                          background: Container(
                            margin: const EdgeInsets.only(bottom: 8),
                            padding: const EdgeInsets.symmetric(horizontal: 20),
                            alignment: Alignment.centerRight,
                            decoration: BoxDecoration(
                              color: OledTokens.statusDanger.withValues(
                                alpha: 0.22,
                              ),
                              borderRadius: BorderRadius.circular(
                                OledTokens.radiusCard,
                              ),
                            ),
                            child: const Icon(
                              Icons.delete_outline_rounded,
                              color: OledTokens.statusDanger,
                            ),
                          ),
                          onDismissed: (_) => unawaited(
                            _removeTrackWithUndo(
                              track: track,
                              previousTracks: rawTracks,
                            ),
                          ),
                          child: _PlaylistTrackTile(
                            track: track,
                            addedByName: addedByByTrackId[track.id],
                            index: index,
                            downloadItem: downloadsMap[track.id],
                            isActivePlaying:
                                isPlaying && currentTrackId == track.id,
                            showDragHandle: true,
                            onPlay: () {
                              _touchPlaylistPlayed();
                              unawaited(
                                ref.read(audioHandlerProvider).playQueueFromSource(
                                      displayedTracks,
                                      initialIndex: index,
                                      playSource: collabInfo != null
                                          ? 'collab'
                                          : 'playlist',
                                    ),
                              );
                            },
                            onDownload: () => unawaited(
                              showDownloadSourceSheet(context, ref, track),
                            ),
                            onMore: () => unawaited(
                              showTrackOptionsSheet(
                                context,
                                ref,
                                track,
                                onRemoveFromPlaylist: () => unawaited(
                                  _removeTrackWithUndo(
                                    track: track,
                                    previousTracks: rawTracks,
                                  ),
                                ),
                              ),
                            ),
                          ),
                        );
                      },
                    ),
                  )
                else
                  SliverPadding(
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    sliver: SliverList.builder(
                      itemCount: displayedTracks.length,
                      itemBuilder: (context, index) {
                        final track = displayedTracks[index];
                        return SwipeableTrackTile(
                          onPlayNext: () => unawaited(
                            ref.read(audioHandlerProvider).playNext(track),
                          ),
                          onEnqueue: () => unawaited(
                            ref.read(audioHandlerProvider).enqueueTrack(track),
                          ),
                          child: _PlaylistTrackTile(
                            track: track,
                            addedByName: addedByByTrackId[track.id],
                            index: index,
                            downloadItem: downloadsMap[track.id],
                            isActivePlaying:
                                isPlaying && currentTrackId == track.id,
                            showDragHandle: false,
                            onPlay: () {
                              _touchPlaylistPlayed();
                              unawaited(
                                ref.read(audioHandlerProvider).playQueueFromSource(
                                      displayedTracks,
                                      initialIndex: index,
                                      playSource: collabInfo != null
                                          ? 'collab'
                                          : 'playlist',
                                    ),
                              );
                            },
                            onDownload: () => unawaited(
                              showDownloadSourceSheet(context, ref, track),
                            ),
                            onMore: () => unawaited(
                              showTrackOptionsSheet(context, ref, track),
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
      ),
    );
  }
}

final _playlistTracksProvider = StreamProvider.family<List<Track>, String>((
  ref,
  playlistId,
) {
  return ref.watch(libraryDaoProvider).watchPlaylistTracks(playlistId);
});

class _PlaylistTrackTile extends StatelessWidget {
  const _PlaylistTrackTile({
    required this.track,
    this.addedByName,
    required this.index,
    required this.downloadItem,
    required this.isActivePlaying,
    required this.showDragHandle,
    required this.onPlay,
    required this.onDownload,
    required this.onMore,
  });

  final Track track;
  final String? addedByName;
  final int index;
  final DownloadItem? downloadItem;
  final bool isActivePlaying;
  final bool showDragHandle;
  final VoidCallback onPlay;
  final VoidCallback onDownload;
  final VoidCallback onMore;

  @override
  Widget build(BuildContext context) {
    final isCompleted =
        track.source == 'local' ||
        downloadItem?.status == DownloadStatus.completed;

    return RepaintBoundary(
      child: Padding(
        padding: const EdgeInsets.only(bottom: 8),
      child: Material(
        color: OledTokens.obsidianSurface,
        clipBehavior: Clip.antiAlias,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(OledTokens.radiusCard),
          side: BorderSide(color: OledTheme.hairlineColor),
        ),
        child: ListTile(
          onTap: () {
            HapticFeedback.selectionClick();
            onPlay();
          },
          onLongPress: () {
            HapticFeedback.mediumImpact();
            onMore();
          },
          leading: Stack(
            alignment: Alignment.center,
            children: [
              TrackArtwork(
                trackId: track.id,
                artworkUrl: track.artworkUrl,
                localCoverPath: downloadItem?.artworkPath,
                size: 46,
                radius: 8,
                memCacheWidth: 160,
              ),
              if (isActivePlaying)
                Container(
                  width: 46,
                  height: 46,
                  decoration: BoxDecoration(
                    color: Colors.black.withValues(alpha: 0.55),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: const Center(
                    child: MiniEqualizer(isPlaying: true, size: 15),
                  ),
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
                  addedByName != null && addedByName!.isNotEmpty
                      ? '${MeloFormatters.formatArtistSubtitle(track.artist, track.durationMs)} · Added by $addedByName'
                      : MeloFormatters.formatArtistSubtitle(
                          track.artist,
                          track.durationMs,
                        ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: OledTokens.trackSubtitle,
                ),
              ),
              if (isCompleted) ...[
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
              Consumer(
                builder: (_, rowRef, _) {
                  final liveDl = rowRef
                      .watch(trackDownloadStateProvider(track.id))
                      .valueOrNull;
                  final active = liveDl ?? downloadItem;
                  final activeDownloading =
                      active?.status == DownloadStatus.downloading ||
                      active?.status == DownloadStatus.queued;
                  final activeCompleted =
                      track.source == 'local' ||
                      active?.status == DownloadStatus.completed ||
                      isCompleted;
                  if (activeDownloading) {
                    return SizedBox(
                      width: 30,
                      height: 36,
                      child: Center(
                        child: SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(
                            value: (active?.progress ?? 0) > 0
                                ? active!.progress
                                : null,
                            strokeWidth: 2,
                          ),
                        ),
                      ),
                    );
                  }
                  if (activeCompleted) {
                    return DownloadedBadge(
                      size: 18,
                      track: track,
                      interactive: true,
                    );
                  }
                  return IconButton(
                    tooltip: 'Download',
                    padding: EdgeInsets.zero,
                    constraints: const BoxConstraints(
                      minWidth: 30,
                      minHeight: 36,
                    ),
                    icon: const Icon(
                      Icons.download_outlined,
                      size: 19,
                      color: OledTokens.textSecondary,
                    ),
                    onPressed: activeCompleted ? null : onDownload,
                  );
                },
              ),
              IconButton(
                tooltip: 'More options',
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints(minWidth: 30, minHeight: 36),
                icon: const Icon(
                  Icons.more_vert_rounded,
                  size: 19,
                  color: OledTokens.textSecondary,
                ),
                onPressed: onMore,
              ),
              if (showDragHandle)
                ReorderableDragStartListener(
                  index: index,
                  child: const Padding(
                    padding: EdgeInsets.only(left: 4, right: 2),
                    child: Icon(
                      Icons.drag_handle_rounded,
                      size: 20,
                      color: OledTokens.textMuted,
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    ),
    );
  }
}
