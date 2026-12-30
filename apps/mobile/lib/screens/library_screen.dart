import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import '../audio/audio_providers.dart';
import '../core/constants/app_constants.dart';
import '../core/social/collab_blend_service.dart';
import '../core/sync/cloud_sync_models.dart';
import '../core/theme/oled_tokens.dart';
import '../core/utils/formatters.dart';
import '../data/db/app_database.dart';
import '../data/db/daos/library_dao.dart';
import '../data/models/download_item.dart';
import '../data/models/track.dart';
import '../features/settings/settings_screen.dart';
import '../features/social/social_sheets.dart';
import '../features/sync/cloud_sync_sheet.dart';
import '../theme/oled_theme.dart';
import '../widgets/downloaded_badge.dart';
import '../widgets/melo_shell.dart';
import '../widgets/mini_equalizer.dart';
import '../widgets/offline_status_banner.dart';
import '../widgets/playlist_collage_artwork.dart';
import '../widgets/playlist_name_dialog.dart';
import '../widgets/spotify_import_sheet.dart';
import '../widgets/swipeable_track_tile.dart';
import '../widgets/tactile_scale.dart';
import '../widgets/track_artwork.dart';
import '../widgets/track_options_sheet.dart';

enum LibrarySectionTab { playlists, artists, downloads, local }

/// Apple Music-inspired OLED Library featuring Smart Auto-Playlists with 2x2
/// collage covers, Downloaded Only mode, user playlists, `.melo` Offline Vault
/// management, and Local Music metadata/artwork scanning.
class LibraryScreen extends ConsumerStatefulWidget {
  const LibraryScreen({super.key});

  @override
  ConsumerState<LibraryScreen> createState() => _LibraryScreenState();
}

class _LibraryScreenState extends ConsumerState<LibraryScreen> {
  final TextEditingController _downloadsSearchController =
      TextEditingController();
  LibrarySectionTab _activeTab = LibrarySectionTab.playlists;
  String _downloadsQuery = '';
  bool _scanningLocal = false;

  @override
  void dispose() {
    _downloadsSearchController.dispose();
    super.dispose();
  }

  @override
  void initState() {
    super.initState();
    Future.microtask(() {
      if (mounted) {
        unawaited(ref.read(cacheManagerProvider).reconcileOfflineDownloads());
      }
    });
  }

  void _showSnackBar(String msg) {
    if (!mounted) return;
    showMeloNotice(ScaffoldMessenger.maybeOf(context), msg);
  }

  Future<void> _createPlaylistDialog() async {
    final name = await showPlaylistNameDialog(
      context,
      title: 'New Playlist',
      confirmLabel: 'Create',
    );
    if (name == null || name.isEmpty || !mounted) return;

    final id = 'pl_${DateTime.now().millisecondsSinceEpoch}';
    await ref.read(libraryDaoProvider).upsertPlaylist(id: id, name: name);
  }

  Future<void> _scanLocalMusic() async {
    if (_scanningLocal) return;
    HapticFeedback.lightImpact();
    setState(() => _scanningLocal = true);
    try {
      final result = await ref
          .read(localAudioScannerProvider)
          .scanDeviceAudio();
      if (!mounted) return;
      if (result.permissionDenied) {
        _showSnackBar(
          'Storage permission is needed to scan audio on your device',
        );
      } else {
        _showSnackBar('Found ${result.scannedCount} songs on your device');
      }
    } finally {
      if (mounted) {
        setState(() => _scanningLocal = false);
      }
    }
  }

  List<Track> _applyOfflineFilter(
    List<Track> tracks,
    bool downloadedOnly,
    Set<String> completedDownloadIds,
  ) {
    if (!downloadedOnly) return tracks;
    return tracks
        .where(
          (t) => t.source == 'local' || completedDownloadIds.contains(t.id),
        )
        .toList(growable: false);
  }

  String _downloadStatusLabel(DownloadItem item) {
    switch (item.status) {
      case DownloadStatus.queued:
        return 'Waiting';
      case DownloadStatus.downloading:
        final pct = (item.progress * 100).clamp(0, 99).round();
        return 'Downloading $pct%';
      case DownloadStatus.paused:
        return 'Paused';
      case DownloadStatus.completed:
        return 'Saved offline';
      case DownloadStatus.failed:
        return 'Unavailable';
    }
  }

  @override
  Widget build(BuildContext context) {
    final unifiedSummary =
        ref.watch(downloadsStorageSummaryProvider).valueOrNull;
    final downloads =
        ref.watch(downloadsListProvider).valueOrNull ?? const <DownloadItem>[];
    final completedDownloads = downloads
        .where((d) => d.status == DownloadStatus.completed)
        .toList(growable: false);
    final completedIds = unifiedSummary?.downloadedTrackIds ??
        completedDownloads.map((d) => d.trackId).toSet();
    final unifiedDownloadCount =
        unifiedSummary?.count ?? completedDownloads.length;
    final totalDownloadBytes = unifiedSummary?.totalBytes ??
        completedDownloads.fold<int>(0, (sum, d) => sum + d.sizeBytes);

    final playlists =
        ref.watch(playlistsStreamProvider).valueOrNull ?? const <PlaylistRow>[];
    final favorites =
        ref.watch(favoritesStreamProvider).valueOrNull ?? const <Track>[];
    final mostPlayed =
        ref.watch(mostPlayedTracksProvider).valueOrNull ?? const <Track>[];
    final recentlyAdded =
        ref.watch(recentlyAddedTracksProvider).valueOrNull ?? const <Track>[];
    final localTracks =
        ref.watch(localTracksStreamProvider).valueOrNull ?? const <Track>[];
    final likedArtists =
        ref.watch(favoriteArtistsStreamProvider).valueOrNull ??
        const <LikedArtistEntry>[];
    final collabPlaylists =
        ref.watch(collabPlaylistsProvider).valueOrNull ??
        const <CollabPlaylistDetails>[];
    final localCollabMeta =
        ref.watch(localCollabMetaProvider).valueOrNull ??
        const <String, PlaylistCollabMeta>{};
    final friendBlends =
        ref.watch(friendBlendsProvider).valueOrNull ??
        const <FriendBlendModel>[];
    final timeCapsules =
        ref.watch(timeCapsulesProvider).valueOrNull ??
        const <TimeCapsuleModel>[];
    ref.listen<AsyncValue<String>>(endedCollabNoticesProvider, (_, next) {
      final msg = next.valueOrNull;
      if (msg != null && msg.isNotEmpty) {
        _showSnackBar(msg);
      }
    });
    final isCloudSignedIn = ref.watch(
      cloudSyncControllerProvider.select((s) => s.isSignedIn),
    );
    final collabById = {
      for (final c in collabPlaylists)
        if (c.hasActiveCollab) c.id: c,
    };
    final localPlaylistIds = {for (final p in playlists) p.id};
    final remoteOnlyCollabs = collabPlaylists
        .where((c) => !localPlaylistIds.contains(c.id))
        .toList(growable: false);

    final downloadedOnly = ref.watch(downloadedOnlyModeProvider);
    final currentTrackId = ref.watch(
      currentTrackProvider.select((v) => v.valueOrNull?.id),
    );
    final isPlaying = ref.watch(
      playbackStateProvider.select((v) => v.valueOrNull?.playing ?? false),
    );
    final bottomReserve = MediaQuery.paddingOf(context).bottom + 156;

    final visibleLiked = _applyOfflineFilter(
      favorites,
      downloadedOnly,
      completedIds,
    );
    final visibleMostPlayed = _applyOfflineFilter(
      mostPlayed,
      downloadedOnly,
      completedIds,
    );
    final visibleRecentlyAdded = _applyOfflineFilter(
      recentlyAdded,
      downloadedOnly,
      completedIds,
    );

    return Scaffold(
      backgroundColor: OledTokens.oledBlack,
      body: SafeArea(
        bottom: false,
        child: CustomScrollView(
          physics: const BouncingScrollPhysics(
            parent: AlwaysScrollableScrollPhysics(),
          ),
          slivers: [
            SliverPadding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
              sliver: SliverToBoxAdapter(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        const Text(
                          AppConstants.copyLibrary,
                          style: OledTokens.displayTitle,
                        ),
                        const SizedBox(width: 10),
                        const Expanded(
                          child: Align(
                            alignment: Alignment.centerLeft,
                            child: OfflineStatusBanner(compact: true),
                          ),
                        ),
                        Consumer(
                          builder: (context, syncRef, _) {
                            final cloud = syncRef.watch(
                              cloudSyncControllerProvider,
                            );
                            final cloudCtrl = syncRef.read(
                              cloudSyncControllerProvider.notifier,
                            );
                            return Stack(
                              clipBehavior: Clip.none,
                              children: [
                                IconButton(
                                  key: const Key('library_cloud_sync_button'),
                                  visualDensity: VisualDensity.compact,
                                  padding: EdgeInsets.zero,
                                  constraints: const BoxConstraints(
                                    minWidth: 36,
                                    minHeight: 36,
                                  ),
                                  tooltip: !cloud.isSignedIn
                                      ? 'Cloud Sync'
                                      : cloud.hasSyncError
                                          ? 'Sync issue · Tap to retry'
                                          : (cloud.syncDirty
                                              ? 'Unsynced changes · Tap to Sync Now'
                                              : 'Cloud Sync · Up to date'),
                                  icon: cloud.isSyncing
                                      ? const SizedBox(
                                          width: 19,
                                          height: 19,
                                          child: CircularProgressIndicator(
                                            strokeWidth: 2,
                                            color: Colors.white,
                                          ),
                                        )
                                      : Icon(
                                          cloud.hasSyncError
                                              ? Icons.cloud_off_outlined
                                              : (cloud.isSignedIn &&
                                                      !cloud.syncDirty &&
                                                      cloud.lastSyncedAtMs != null
                                                  ? Icons.cloud_done_outlined
                                                  : Icons.cloud_outlined),
                                          color: cloud.hasSyncError
                                              ? const Color(0xFFF87171)
                                              : Colors.white,
                                        ),
                                  onPressed: cloud.isSyncing
                                      ? null
                                      : () async {
                                          HapticFeedback.selectionClick();
                                          if (!cloud.isSignedIn) {
                                            await showCloudSyncSheet(
                                              context,
                                              syncRef,
                                            );
                                            return;
                                          }
                                          final res = await cloudCtrl.syncNow(
                                            trigger: SyncTrigger.manual,
                                          );
                                          if (!context.mounted) return;
                                          showMeloNotice(
                                            ScaffoldMessenger.maybeOf(context),
                                            res.ok
                                                ? 'Library synced across devices'
                                                : (res.error ??
                                                    'Could not sync right now. Please try again.'),
                                          );
                                        },
                                ),
                                if (!cloud.isSyncing &&
                                    (cloud.hasSyncError ||
                                        (cloud.isSignedIn && cloud.syncDirty)))
                                  Positioned(
                                    right: 6,
                                    top: 6,
                                    child: IgnorePointer(
                                      child: Container(
                                        key: const Key(
                                          'library_cloud_sync_dirty_dot',
                                        ),
                                        width: 8,
                                        height: 8,
                                        decoration: BoxDecoration(
                                          color: cloud.hasSyncError
                                              ? const Color(0xFFF87171)
                                              : const Color(0xFF22D3EE),
                                          shape: BoxShape.circle,
                                        ),
                                      ),
                                    ),
                                  ),
                              ],
                            );
                          },
                        ),
                        const SizedBox(width: 8),
                        IconButton(
                          key: const Key('library_settings_button'),
                          visualDensity: VisualDensity.compact,
                          padding: EdgeInsets.zero,
                          constraints: const BoxConstraints(
                            minWidth: 36,
                            minHeight: 36,
                          ),
                          tooltip: AppConstants.copySettings,
                          icon: const Icon(
                            Icons.settings_rounded,
                            color: Colors.white,
                          ),
                          onPressed: () =>
                              unawaited(showSettingsScreen(context)),
                        ),
                        const SizedBox(width: 8),
                        PopupMenuButton<String>(
                          key: const Key('library_overflow_menu'),
                          tooltip: 'More options',
                          padding: EdgeInsets.zero,
                          style: IconButton.styleFrom(
                            padding: EdgeInsets.zero,
                            minimumSize: const Size(30, 36),
                            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                            visualDensity: VisualDensity.compact,
                          ),
                          color: OledTokens.obsidianElevated,
                          icon: const Icon(
                            Icons.more_vert_rounded,
                            color: Colors.white,
                          ),
                          onSelected: (choice) {
                            if (choice == 'import') {
                              unawaited(showImportPlaylistSheet(context, ref));
                            } else if (choice == 'scan_local') {
                              unawaited(_scanLocalMusic());
                            } else if (choice == 'join_playlist') {
                              unawaited(() async {
                                if (!isCloudSignedIn) {
                                  await showCloudSyncSheet(context, ref);
                                  return;
                                }
                                final joined = await showJoinCollabSheet(
                                  context,
                                  ref,
                                );
                                if (joined != null && context.mounted) {
                                  await context.push(
                                    '/playlist/${Uri.encodeComponent(joined.id)}?title=${Uri.encodeComponent(joined.name)}',
                                    extra: <String, String?>{
                                      'title': joined.name,
                                    },
                                  );
                                }
                              }());
                            } else if (choice == 'insights') {
                              context.push('/insights');
                            } else if (choice == 'stats') {
                              context.push('/stats');
                            } else if (choice == 'settings') {
                              unawaited(showSettingsScreen(context));
                            }
                          },
                          itemBuilder: (_) => const [
                            PopupMenuItem(
                              value: 'join_playlist',
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(
                                    Icons.group_add_outlined,
                                    size: 18,
                                    color: Colors.white,
                                  ),
                                  SizedBox(width: 10),
                                  Flexible(
                                    child: Text(
                                      'Join Playlist',
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: OledTokens.trackTitle,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            PopupMenuItem(
                              value: 'insights',
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(
                                    Icons.insights_rounded,
                                    size: 18,
                                    color: Colors.white,
                                  ),
                                  SizedBox(width: 10),
                                  Flexible(
                                    child: Text(
                                      'Listening Insights',
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: OledTokens.trackTitle,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            PopupMenuItem(
                              value: 'stats',
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(
                                    Icons.auto_awesome_rounded,
                                    size: 18,
                                    color: Colors.white,
                                  ),
                                  SizedBox(width: 10),
                                  Flexible(
                                    child: Text(
                                      'Stats & Wrapped',
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: OledTokens.trackTitle,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            PopupMenuItem(
                              value: 'import',
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(
                                    Icons.playlist_add_rounded,
                                    size: 18,
                                    color: Colors.white,
                                  ),
                                  SizedBox(width: 10),
                                  Flexible(
                                    child: Text(
                                      'Import Playlist',
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: OledTokens.trackTitle,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            PopupMenuItem(
                              value: 'scan_local',
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(
                                    Icons.library_music_outlined,
                                    size: 18,
                                    color: Colors.white,
                                  ),
                                  SizedBox(width: 10),
                                  Flexible(
                                    child: Text(
                                      AppConstants.copyScanLocalMusic,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: OledTokens.trackTitle,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            PopupMenuItem(
                              value: 'settings',
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(
                                    Icons.settings_rounded,
                                    size: 18,
                                    color: Colors.white,
                                  ),
                                  SizedBox(width: 10),
                                  Flexible(
                                    child: Text(
                                      AppConstants.copySettings,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: OledTokens.trackTitle,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      child: Row(
                        children: [
                          FilterChip(
                            selected: downloadedOnly,
                            showCheckmark: false,
                            avatar: Icon(
                              downloadedOnly
                                  ? Icons.offline_pin_rounded
                                  : Icons.offline_pin_outlined,
                              size: 16,
                              color: downloadedOnly
                                  ? OledTokens.oledBlack
                                  : Colors.white,
                            ),
                            label: Text(
                              AppConstants.copyDownloadedOnly,
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w600,
                                color: downloadedOnly
                                    ? OledTokens.oledBlack
                                    : Colors.white,
                              ),
                            ),
                            selectedColor: Colors.white,
                            backgroundColor: OledTokens.obsidianSurface,
                            side: BorderSide(
                              color: downloadedOnly
                                  ? Colors.white
                                  : OledTheme.hairlineColor,
                            ),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(
                                OledTokens.radiusPill,
                              ),
                            ),
                            onSelected: (_) {
                              HapticFeedback.selectionClick();
                              ref
                                  .read(downloadedOnlyManualProvider.notifier)
                                  .state = null;
                              unawaited(
                                ref
                                    .read(offlineModeProvider.notifier)
                                    .setManualOffline(!downloadedOnly),
                              );
                            },
                          ),
                          const SizedBox(width: 8),
                          ActionChip(
                            avatar: const Icon(
                              Icons.add_rounded,
                              size: 16,
                              color: Colors.white,
                            ),
                            label: const Text(
                              'New Playlist',
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w600,
                                color: Colors.white,
                              ),
                            ),
                            backgroundColor: OledTokens.obsidianSurface,
                            side: BorderSide(color: OledTheme.hairlineColor),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(
                                OledTokens.radiusPill,
                              ),
                            ),
                            onPressed: () => unawaited(_createPlaylistDialog()),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 18),
                    RepaintBoundary(
                      child: SizedBox(
                        height: 162,
                        child: ListView(
                          scrollDirection: Axis.horizontal,
                          physics: const BouncingScrollPhysics(),
                          children: [
                            _SmartPlaylistCard(
                              title: AppConstants.copyLikedSongs,
                              subtitle: '${visibleLiked.length} songs',
                              tracks: visibleLiked,
                              fallbackIcon: Icons.favorite_rounded,
                              onTap: () => context.push(
                                '/playlist/${AppConstants.smartPlaylistLikedId}',
                              ),
                            ),
                            const SizedBox(width: 12),
                            _SmartPlaylistCard(
                              title: AppConstants.copyMostPlayed,
                              subtitle: '${visibleMostPlayed.length} songs',
                              tracks: visibleMostPlayed,
                              fallbackIcon: Icons.local_fire_department_rounded,
                              onTap: () => context.push(
                                '/playlist/${AppConstants.smartPlaylistMostPlayedId}',
                              ),
                            ),
                            const SizedBox(width: 12),
                            _SmartPlaylistCard(
                              title: AppConstants.copyRecentlyAdded,
                              subtitle: '${visibleRecentlyAdded.length} songs',
                              tracks: visibleRecentlyAdded,
                              fallbackIcon: Icons.auto_awesome_rounded,
                              onTap: () => context.push(
                                '/playlist/${AppConstants.smartPlaylistRecentlyAddedId}',
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(height: 18),
                    SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      child: Row(
                        children: [
                          _SectionTabPill(
                            label:
                                '${AppConstants.copyPlaylists} (${playlists.length})',
                            selected: _activeTab == LibrarySectionTab.playlists,
                            onTap: () => setState(
                              () => _activeTab = LibrarySectionTab.playlists,
                            ),
                          ),
                          const SizedBox(width: 8),
                          _SectionTabPill(
                            label: 'Artists (${likedArtists.length})',
                            selected: _activeTab == LibrarySectionTab.artists,
                            onTap: () => setState(
                              () => _activeTab = LibrarySectionTab.artists,
                            ),
                          ),
                          const SizedBox(width: 8),
                          _SectionTabPill(
                            label:
                                '${AppConstants.copyDownloads} ($unifiedDownloadCount)',
                            selected: _activeTab == LibrarySectionTab.downloads,
                            onTap: () {
                              setState(
                                () => _activeTab = LibrarySectionTab.downloads,
                              );
                              unawaited(
                                ref
                                    .read(cacheManagerProvider)
                                    .reconcileOfflineDownloads()
                                    .then((_) {
                                      ref.invalidate(
                                        downloadsStorageSummaryProvider,
                                      );
                                    }),
                              );
                            },
                          ),
                          const SizedBox(width: 8),
                          _SectionTabPill(
                            label: 'Local (${localTracks.length})',
                            selected: _activeTab == LibrarySectionTab.local,
                            onTap: () => setState(
                              () => _activeTab = LibrarySectionTab.local,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 14),
                  ],
                ),
              ),
            ),
            if (_activeTab == LibrarySectionTab.playlists) ...[
              if (playlists.isEmpty && remoteOnlyCollabs.isEmpty)
                SliverPadding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  sliver: SliverToBoxAdapter(
                    child: _EmptyLibraryBox(
                      message:
                          'No playlists yet. Create one or import a link from the menu.',
                      actionLabel: 'Create Playlist',
                      onAction: () => unawaited(_createPlaylistDialog()),
                    ),
                  ),
                )
              else
                SliverPadding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  sliver: SliverList.builder(
                    itemCount: playlists.length + remoteOnlyCollabs.length,
                    itemBuilder: (context, index) {
                      if (index < playlists.length) {
                        final pl = playlists[index];
                        return RepaintBoundary(
                          child: _UserPlaylistTile(
                            playlist: pl,
                            collabInfo: collabById[pl.id],
                            localCollabMeta: localCollabMeta[pl.id],
                            downloadedOnly: downloadedOnly,
                            completedIds: completedIds,
                            onTap: () => context.push(
                              '/playlist/${Uri.encodeComponent(pl.id)}?title=${Uri.encodeComponent(pl.name)}',
                              extra: <String, String?>{'title': pl.name},
                            ),
                          ),
                        );
                      }
                      final c = remoteOnlyCollabs[index - playlists.length];
                      return Padding(
                        padding: const EdgeInsets.only(bottom: 8),
                        child: Material(
                          color: OledTokens.obsidianSurface,
                          clipBehavior: Clip.antiAlias,
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(
                              OledTokens.radiusCard,
                            ),
                            side: BorderSide(
                              color: const Color(0xFF06B6D4).withValues(alpha: 0.4),
                            ),
                          ),
                          child: ListTile(
                            onTap: () => context.push(
                              '/playlist/${Uri.encodeComponent(c.id)}?title=${Uri.encodeComponent(c.name)}',
                              extra: <String, String?>{'title': c.name},
                            ),
                            leading: PlaylistCollageArtwork(
                              tracks: c.tracks.map((e) => e.track).toList(),
                              size: 52,
                              radius: 10,
                            ),
                            title: Row(
                              children: [
                                Expanded(
                                  child: Text(
                                    c.name,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: OledTokens.trackTitle,
                                  ),
                                ),
                                const SizedBox(width: 6),
                                _CollabPillBadge(
                                  memberCount: c.members.isNotEmpty
                                      ? c.members.length
                                      : 1,
                                ),
                              ],
                            ),
                            subtitle: Text(
                              '${c.tracks.length} songs',
                              style: OledTokens.trackSubtitle,
                            ),
                            trailing: const Icon(
                              Icons.chevron_right_rounded,
                              color: OledTokens.textMuted,
                            ),
                          ),
                        ),
                      );
                    },
                  ),
                ),
              // Friend Blends Section
              SliverPadding(
                padding: const EdgeInsets.fromLTRB(16, 20, 16, 0),
                sliver: SliverToBoxAdapter(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          const Expanded(
                            child: Text(
                              'Friend Blends',
                              style: OledTokens.sectionHeader,
                            ),
                          ),
                          TextButton.icon(
                            onPressed: () async {
                              if (!isCloudSignedIn) {
                                await showCloudSyncSheet(context, ref);
                                return;
                              }
                              final res = await showCreateOrJoinBlendSheet(
                                context,
                                ref,
                              );
                              if (res != null && context.mounted) {
                                await showBlendDetailSheet(context, ref, res);
                              }
                            },
                            icon: const Icon(Icons.auto_awesome_rounded, size: 16),
                            label: const Text('New / Join'),
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      if (friendBlends.isEmpty)
                        Container(
                          width: double.infinity,
                          padding: const EdgeInsets.all(14),
                          decoration: BoxDecoration(
                            color: OledTokens.obsidianSurface,
                            borderRadius: BorderRadius.circular(16),
                            border: Border.all(color: OledTheme.hairlineColor),
                          ),
                          child: Text(
                            isCloudSignedIn
                                ? 'Create a Friend Blend code or join a friend to get a shared mix.'
                                : 'Sign in under Cloud Sync to share a Friend Blend.',
                            style: OledTokens.trackSubtitle,
                          ),
                        )
                      else
                        for (final b in friendBlends)
                          Padding(
                            padding: const EdgeInsets.only(bottom: 8),
                            child: Material(
                              color: OledTokens.obsidianElevated,
                              borderRadius: BorderRadius.circular(16),
                              child: InkWell(
                                borderRadius: BorderRadius.circular(16),
                                onTap: () => unawaited(
                                  showBlendDetailSheet(context, ref, b),
                                ),
                                child: Container(
                                  padding: const EdgeInsets.all(14),
                                  decoration: BoxDecoration(
                                    borderRadius: BorderRadius.circular(16),
                                    border: Border.all(color: OledTheme.hairlineColor),
                                  ),
                                  child: Row(
                                    children: [
                                      const Icon(
                                        Icons.auto_awesome_rounded,
                                        color: Color(0xFFE879F9),
                                      ),
                                      const SizedBox(width: 12),
                                      Expanded(
                                        child: Column(
                                          crossAxisAlignment: CrossAxisAlignment.start,
                                          children: [
                                            Text(
                                              b.displayTitle,
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
                                              style: OledTokens.trackTitle,
                                            ),
                                            const SizedBox(height: 2),
                                            Text(
                                              b.isPending
                                                  ? 'Invite Code: ${b.inviteCode}'
                                                  : '${b.sharedVibeLabel} · ${b.tracks.length} songs',
                                              style: OledTokens.microLabel,
                                            ),
                                          ],
                                        ),
                                      ),
                                      if (!b.isPending)
                                        Text(
                                          '${b.matchPercent}%',
                                          style: const TextStyle(
                                            color: Color(0xFFE879F9),
                                            fontWeight: FontWeight.w800,
                                          ),
                                        ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          ),
                      const SizedBox(height: 20),
                      Row(
                        children: [
                          const Expanded(
                            child: Text(
                              'Time Capsules',
                              style: OledTokens.sectionHeader,
                            ),
                          ),
                          TextButton.icon(
                            onPressed: () async {
                              final ctrl = TextEditingController();
                              final link = await showDialog<String>(
                                context: context,
                                builder: (dCtx) => AlertDialog(
                                  backgroundColor: OledTokens.obsidianElevated,
                                  title: const Text(
                                    'Import Time Capsule',
                                    style: OledTokens.sectionHeader,
                                  ),
                                  content: TextField(
                                    controller: ctrl,
                                    autofocus: true,
                                    style: OledTokens.trackTitle,
                                    decoration: InputDecoration(
                                      hintText: 'Paste melo://capsule?d=...',
                                      filled: true,
                                      fillColor: OledTokens.obsidianSurface,
                                      border: OutlineInputBorder(
                                        borderRadius: BorderRadius.circular(12),
                                        borderSide: BorderSide(
                                          color: OledTheme.hairlineColor,
                                        ),
                                      ),
                                    ),
                                  ),
                                  actions: [
                                    TextButton(
                                      onPressed: () => Navigator.of(dCtx).pop(),
                                      child: const Text('Cancel'),
                                    ),
                                    FilledButton(
                                      onPressed: () => Navigator.of(dCtx)
                                          .pop(ctrl.text.trim()),
                                      child: const Text('Import'),
                                    ),
                                  ],
                                ),
                              );
                              ctrl.dispose();
                              if (link == null || link.isEmpty || !context.mounted) {
                                return;
                              }
                              final decoded = TimeCapsuleModel.decodeLink(link);
                              if (decoded == null) {
                                _showSnackBar('Invalid Time Capsule link.');
                                return;
                              }
                              await ref
                                  .read(timeCapsuleRepositoryProvider)
                                  .createCapsule(
                                    title: decoded.title,
                                    note: decoded.note,
                                    tracks: decoded.tracks,
                                    unlockAtMs: decoded.unlockAtMs,
                                  );
                              ref.invalidate(timeCapsulesProvider);
                              _showSnackBar(
                                'Imported capsule "${decoded.title}"',
                              );
                            },
                            icon: const Icon(Icons.link_rounded, size: 16),
                            label: const Text('Import'),
                          ),
                          TextButton.icon(
                            onPressed: () => unawaited(
                              showSealTimeCapsuleSheet(
                                context,
                                ref,
                                candidateTracks: [
                                  ...favorites,
                                  ...mostPlayed,
                                ],
                              ),
                            ),
                            icon: const Icon(Icons.lock_clock_outlined, size: 16),
                            label: const Text('Seal'),
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      if (timeCapsules.isEmpty)
                        Container(
                          width: double.infinity,
                          padding: const EdgeInsets.all(14),
                          decoration: BoxDecoration(
                            color: OledTokens.obsidianSurface,
                            borderRadius: BorderRadius.circular(16),
                            border: Border.all(color: OledTheme.hairlineColor),
                          ),
                          child: const Text(
                            'Seal 1–5 favorite songs with a note to unlock at a future date.',
                            style: OledTokens.trackSubtitle,
                          ),
                        )
                      else
                        for (final cap in timeCapsules)
                          Padding(
                            padding: const EdgeInsets.only(bottom: 8),
                            child: TimeCapsuleCard(
                              capsule: cap,
                              onTapUnlocked: () => unawaited(
                                showTimeCapsuleOpenSheet(context, ref, cap),
                              ),
                              onDelete: () async {
                                await ref
                                    .read(timeCapsuleRepositoryProvider)
                                    .deleteCapsule(cap.id);
                                ref.invalidate(timeCapsulesProvider);
                              },
                            ),
                          ),
                    ],
                  ),
                ),
              ),
            ]
            else if (_activeTab == LibrarySectionTab.artists)
              if (likedArtists.isEmpty)
                const SliverPadding(
                  padding: EdgeInsets.symmetric(horizontal: 16),
                  sliver: SliverToBoxAdapter(
                    child: _EmptyLibraryBox(
                      message:
                          'No liked artists yet. Tap Like on any artist page to save them here.',
                    ),
                  ),
                )
              else
                SliverPadding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  sliver: SliverFixedExtentList.builder(
                    itemExtent: 74,
                    itemCount: likedArtists.length,
                    itemBuilder: (context, index) {
                      final entry = likedArtists[index];
                      return RepaintBoundary(
                        child: Padding(
                          padding: const EdgeInsets.only(bottom: 8),
                          child: Material(
                            color: OledTokens.obsidianSurface,
                            clipBehavior: Clip.antiAlias,
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(
                                OledTokens.radiusCard,
                              ),
                              side: BorderSide(color: OledTheme.hairlineColor),
                            ),
                            child: ListTile(
                              onTap: () {
                                final encodedId = Uri.encodeComponent(
                                  entry.artistId,
                                );
                                final artParam =
                                    entry.artworkUrl != null &&
                                        entry.artworkUrl!.isNotEmpty
                                    ? '&art=${Uri.encodeComponent(entry.artworkUrl!)}'
                                    : '';
                                context.push(
                                  '/artist/$encodedId?name=${Uri.encodeComponent(entry.artistName)}$artParam',
                                  extra: <String, String?>{
                                    'name': entry.artistName,
                                    'artworkUrl': entry.artworkUrl,
                                  },
                                );
                              },
                              leading: TrackArtwork(
                                artworkUrl: entry.artworkUrl,
                                size: 46,
                                radius: 23,
                                isCircular: true,
                                memCacheWidth: 160,
                                fallbackIcon: Icons.person_rounded,
                              ),
                              title: Text(
                                entry.artistName,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: OledTokens.trackTitle,
                              ),
                              subtitle: const Text(
                                'Artist',
                                style: OledTokens.trackSubtitle,
                              ),
                              trailing: const Icon(
                                Icons.chevron_right_rounded,
                                color: OledTokens.textSecondary,
                              ),
                            ),
                          ),
                        ),
                      );
                    },
                  ),
                )
            else if (_activeTab == LibrarySectionTab.downloads) ...[
              if (downloads.isEmpty)
                const SliverPadding(
                  padding: EdgeInsets.symmetric(horizontal: 16),
                  sliver: SliverToBoxAdapter(
                    child: _EmptyLibraryBox(message: 'No downloaded songs yet'),
                  ),
                )
              else ...[
                SliverPadding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
                  sliver: SliverToBoxAdapter(
                    child: Column(
                      children: [
                        Row(
                          children: [
                            Text(
                              '$unifiedDownloadCount downloads · ${MeloFormatters.formatBytes(totalDownloadBytes)}',
                              style: OledTokens.trackSubtitle,
                            ),
                            const Spacer(),
                            TextButton(
                              onPressed: () =>
                                  unawaited(showSettingsScreen(context)),
                              child: const Text('Manage'),
                            ),
                          ],
                        ),
                        const SizedBox(height: 6),
                        TextField(
                          key: const Key('downloads_search_field'),
                          controller: _downloadsSearchController,
                          onChanged: (v) => setState(() => _downloadsQuery = v),
                          style: OledTokens.trackTitle,
                          cursorColor: Colors.white,
                          decoration: InputDecoration(
                            isDense: true,
                            filled: true,
                            fillColor: OledTokens.obsidianSurface,
                            hintText: 'Find in downloads...',
                            hintStyle: OledTokens.trackSubtitle.copyWith(
                              color: OledTokens.textMuted,
                            ),
                            prefixIcon: const Icon(
                              Icons.search_rounded,
                              size: 18,
                              color: OledTokens.textSecondary,
                            ),
                            suffixIcon: _downloadsQuery.isNotEmpty
                                ? IconButton(
                                    key: const Key('downloads_search_clear'),
                                    tooltip: 'Clear search',
                                    onPressed: () {
                                      _downloadsSearchController.clear();
                                      setState(() => _downloadsQuery = '');
                                    },
                                    icon: const Icon(
                                      Icons.close_rounded,
                                      size: 17,
                                      color: OledTokens.textSecondary,
                                    ),
                                  )
                                : null,
                            contentPadding: const EdgeInsets.symmetric(
                              horizontal: 14,
                              vertical: 11,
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
                        ),
                      ],
                    ),
                  ),
                ),
                Builder(
                  builder: (context) {
                    final dlMetaMap =
                        ref.watch(_downloadedTracksMetaProvider).valueOrNull ??
                        const <String, Track>{};
                    final fallbackMeta = <String, Track>{
                      for (final t in [
                        ...recentlyAdded,
                        ...favorites,
                        ...mostPlayed,
                        ...localTracks,
                      ])
                        t.id: t,
                      ...dlMetaMap,
                    };
                    final q = _downloadsQuery.trim().toLowerCase();
                    final filteredDownloads = q.isEmpty
                        ? downloads
                        : downloads
                              .where((item) {
                                final track = fallbackMeta[item.trackId];
                                if (track == null) {
                                  return item.trackId.toLowerCase().contains(q);
                                }
                                return track.title.toLowerCase().contains(q) ||
                                    track.artist.toLowerCase().contains(q) ||
                                    (track.album?.toLowerCase().contains(q) ??
                                        false);
                              })
                              .toList(growable: false);
                    if (filteredDownloads.isEmpty) {
                      return const SliverPadding(
                        padding: EdgeInsets.symmetric(horizontal: 16),
                        sliver: SliverToBoxAdapter(
                          child: _EmptyLibraryBox(
                            message: 'No songs match your search',
                          ),
                        ),
                      );
                    }
                    return SliverPadding(
                      padding: const EdgeInsets.symmetric(horizontal: 16),
                      sliver: SliverList.builder(
                        itemCount: filteredDownloads.length,
                        itemBuilder: (context, index) {
                          final item = filteredDownloads[index];
                          return RepaintBoundary(
                            child: _DownloadTrackTile(
                              item: item,
                              preloadedTrack: fallbackMeta[item.trackId],
                              statusLabel: _downloadStatusLabel(item),
                              isActivePlaying:
                                  isPlaying && currentTrackId == item.trackId,
                              onDelete: () => unawaited(
                                ref
                                    .read(cacheManagerProvider)
                                    .deleteDownload(item.trackId),
                              ),
                              onPlay: (track) => unawaited(
                                ref.read(audioHandlerProvider).playTrack(track),
                              ),
                              onMore: (track) => unawaited(
                                showTrackOptionsSheet(context, ref, track),
                              ),
                            ),
                          );
                        },
                      ),
                    );
                  },
                ),
              ],
            ] else ...[
              SliverPadding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
                sliver: SliverToBoxAdapter(
                  child: Row(
                    children: [
                      const Expanded(
                        child: Text(
                          AppConstants.copyLocalMusic,
                          style: OledTokens.sectionHeader,
                        ),
                      ),
                      FilledButton.icon(
                        onPressed: _scanningLocal ? null : _scanLocalMusic,
                        style: FilledButton.styleFrom(
                          backgroundColor: Colors.white,
                          foregroundColor: OledTokens.oledBlack,
                          padding: const EdgeInsets.symmetric(
                            horizontal: 14,
                            vertical: 8,
                          ),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(
                              OledTokens.radiusPill,
                            ),
                          ),
                        ),
                        icon: _scanningLocal
                            ? const SizedBox(
                                width: 14,
                                height: 14,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                  color: OledTokens.oledBlack,
                                ),
                              )
                            : const Icon(Icons.refresh_rounded, size: 17),
                        label: Text(
                          _scanningLocal ? 'Scanning...' : 'Rescan',
                          style: const TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              if (localTracks.isEmpty)
                SliverPadding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  sliver: SliverToBoxAdapter(
                    child: _EmptyLibraryBox(
                      message: 'No audio files found on your device yet',
                      actionLabel: AppConstants.copyScanLocalMusic,
                      onAction: () => unawaited(_scanLocalMusic()),
                    ),
                  ),
                )
              else
                SliverPadding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  sliver: SliverList.builder(
                    itemCount: localTracks.length,
                    itemBuilder: (context, idx) {
                      final track = localTracks[idx];
                      final ext = p
                          .extension(track.localPath ?? track.sourceId)
                          .replaceFirst('.', '')
                          .toUpperCase();
                      return RepaintBoundary(
                        child: SwipeableTrackTile(
                          onPlayNext: () => unawaited(
                            ref.read(audioHandlerProvider).playNext(track),
                          ),
                          onEnqueue: () => unawaited(
                            ref.read(audioHandlerProvider).enqueueTrack(track),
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
                                side: BorderSide(color: OledTheme.hairlineColor),
                              ),
                              child: ListTile(
                                onTap: () {
                                  HapticFeedback.selectionClick();
                                  unawaited(
                                    ref.read(audioHandlerProvider).playQueue(
                                          localTracks,
                                          initialIndex: idx,
                                        ),
                                  );
                                },
                                onLongPress: () => openTrackOptionsOnLongPress(
                                  context,
                                  ref,
                                  track,
                                ),
                                leading: Stack(
                                  alignment: Alignment.center,
                                  children: [
                                    TrackArtwork(
                                      trackId: track.id,
                                      artworkUrl: track.artworkUrl,
                                      size: 48,
                                      radius: OledTokens.radiusThumb,
                                      memCacheWidth: 160,
                                    ),
                                    if (isPlaying && currentTrackId == track.id)
                                      Container(
                                        width: 48,
                                        height: 48,
                                        decoration: BoxDecoration(
                                          color: Colors.black.withValues(
                                            alpha: 0.55,
                                          ),
                                          borderRadius: BorderRadius.circular(10),
                                        ),
                                        child: const Center(
                                          child: MiniEqualizer(
                                            isPlaying: true,
                                            size: 15,
                                          ),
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
                                        MeloFormatters.formatArtistSubtitle(
                                          track.artist,
                                          track.durationMs,
                                        ),
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: OledTokens.trackSubtitle,
                                      ),
                                    ),
                                    if (ext.isNotEmpty) ...[
                                      const SizedBox(width: 6),
                                      _FormatPill(label: ext),
                                    ],
                                    const SizedBox(width: 2),
                                    DownloadedBadge(
                                      size: 14,
                                      track: track,
                                      interactive: true,
                                    ),
                                  ],
                                ),
                                trailing: IconButton(
                                  tooltip: 'More options',
                                  icon: const Icon(
                                    Icons.more_vert_rounded,
                                    size: 20,
                                    color: OledTokens.textSecondary,
                                  ),
                                  onPressed: () => unawaited(
                                    showTrackOptionsSheet(context, ref, track),
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      );
                    },
                  ),
                ),
            ],
            SliverToBoxAdapter(child: SizedBox(height: bottomReserve)),
          ],
        ),
      ),
    );
  }
}

class _SmartPlaylistCard extends StatelessWidget {
  const _SmartPlaylistCard({
    required this.title,
    required this.subtitle,
    required this.tracks,
    required this.fallbackIcon,
    required this.onTap,
  });

  final String title;
  final String subtitle;
  final List<Track> tracks;
  final IconData fallbackIcon;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return TactileScale(
      onTap: onTap,
      child: SizedBox(
        width: 118,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            PlaylistCollageArtwork(
              tracks: tracks,
              size: 112,
              radius: 14,
              fallbackIcon: fallbackIcon,
            ),
            const SizedBox(height: 8),
            Text(
              title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: OledTokens.trackTitle.copyWith(fontSize: 13),
            ),
            Text(
              subtitle,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: OledTokens.microLabel,
            ),
          ],
        ),
      ),
    );
  }
}

class _SectionTabPill extends StatelessWidget {
  const _SectionTabPill({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: () {
        HapticFeedback.selectionClick();
        onTap();
      },
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 160),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        decoration: BoxDecoration(
          color: selected ? Colors.white : OledTokens.obsidianSurface,
          borderRadius: BorderRadius.circular(OledTokens.radiusPill),
          border: Border.all(
            color: selected ? Colors.white : OledTheme.hairlineColor,
          ),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 12,
            fontWeight: FontWeight.w600,
            color: selected ? OledTokens.oledBlack : Colors.white,
          ),
        ),
      ),
    );
  }
}

class _CollabPillBadge extends StatelessWidget {
  const _CollabPillBadge({required this.memberCount});

  final int memberCount;

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final onSurface = isDark ? Colors.white : Colors.black;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2.5),
      decoration: BoxDecoration(
        color: isDark
            ? Colors.white.withValues(alpha: 0.08)
            : Colors.black.withValues(alpha: 0.06),
        borderRadius: BorderRadius.circular(99),
        border: Border.all(
          color: isDark
              ? Colors.white.withValues(alpha: 0.14)
              : Colors.black.withValues(alpha: 0.14),
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            Icons.people_outline,
            size: 11.5,
            color: onSurface.withValues(alpha: 0.88),
          ),
          const SizedBox(width: 4),
          Text(
            'Collab · $memberCount',
            style: TextStyle(
              color: onSurface.withValues(alpha: 0.88),
              fontSize: 10.5,
              fontWeight: FontWeight.w700,
            ),
          ),
        ],
      ),
    );
  }
}

class _UserPlaylistTile extends ConsumerWidget {
  const _UserPlaylistTile({
    required this.playlist,
    this.collabInfo,
    this.localCollabMeta,
    required this.downloadedOnly,
    required this.completedIds,
    required this.onTap,
  });

  final PlaylistRow playlist;
  final CollabPlaylistDetails? collabInfo;
  final PlaylistCollabMeta? localCollabMeta;
  final bool downloadedOnly;
  final Set<String> completedIds;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tracksStream = ref.watch(libraryDaoProvider).watchPlaylistTracks(playlist.id);
    return StreamBuilder<List<Track>>(
      stream: tracksStream,
      builder: (context, snapshot) {
        final rawTracks = snapshot.data ?? const <Track>[];
        final offlineTracks = rawTracks
            .where((t) => t.source == 'local' || completedIds.contains(t.id))
            .toList(growable: false);
        if (downloadedOnly && rawTracks.isNotEmpty && offlineTracks.isEmpty) {
          return const SizedBox.shrink();
        }
        final shownTracks = downloadedOnly ? offlineTracks : rawTracks;

        return Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: TactileScale(
            onTap: onTap,
            child: Material(
              color: OledTokens.obsidianSurface,
              clipBehavior: Clip.antiAlias,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(OledTokens.radiusCard),
                side: BorderSide(color: OledTheme.hairlineColor),
              ),
              child: ListTile(
                onTap: onTap,
                leading: PlaylistCollageArtwork(
                  explicitArtworkUrl: playlist.artworkUrl,
                  tracks: shownTracks,
                  size: 52,
                  radius: 10,
                ),
                title: Row(
                  children: [
                    Expanded(
                      child: Text(
                        playlist.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: OledTokens.trackTitle,
                      ),
                    ),
                    if ((collabInfo?.hasActiveCollab ?? false) ||
                        (localCollabMeta?.hasActiveCollab ?? false)) ...[
                      const SizedBox(width: 6),
                      _CollabPillBadge(
                        memberCount:
                            (collabInfo != null &&
                                collabInfo!.members.isNotEmpty)
                            ? collabInfo!.members.length
                            : 1,
                      ),
                    ],
                  ],
                ),
                subtitle: Text(
                  downloadedOnly
                      ? '${shownTracks.length} offline songs'
                      : '${shownTracks.length} songs',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: OledTokens.trackSubtitle,
                ),
                trailing: const Icon(
                  Icons.chevron_right_rounded,
                  color: OledTokens.textMuted,
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

final _downloadedTracksMetaProvider = FutureProvider<Map<String, Track>>((ref) async {
  final downloads =
      ref.watch(downloadsListProvider).valueOrNull ?? const <DownloadItem>[];
  if (downloads.isEmpty) return const <String, Track>{};
  final tracksDao = ref.watch(tracksDaoProvider);
  final entries = await Future.wait(
    downloads.map((d) async {
      final track = await tracksDao.getTrackById(d.trackId);
      return MapEntry(d.trackId, track);
    }),
  );
  return {
    for (final e in entries)
      if (e.value != null) e.key: e.value!,
  };
});

class _DownloadTrackTile extends ConsumerWidget {
  const _DownloadTrackTile({
    required this.item,
    this.preloadedTrack,
    required this.statusLabel,
    required this.isActivePlaying,
    required this.onDelete,
    required this.onPlay,
    required this.onMore,
  });

  final DownloadItem item;
  final Track? preloadedTrack;
  final String statusLabel;
  final bool isActivePlaying;
  final VoidCallback onDelete;
  final ValueChanged<Track> onPlay;
  final ValueChanged<Track> onMore;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tracksDao = ref.watch(tracksDaoProvider);
    return FutureBuilder<Track?>(
      initialData: preloadedTrack,
      future: preloadedTrack != null
          ? Future<Track?>.value(preloadedTrack)
          : tracksDao.getTrackById(item.trackId),
      builder: (context, snap) {
        final resolvedTrack =
            snap.data ??
            Track(
              id: item.trackId,
              title: item.trackId,
              artist: 'Offline track',
              durationMs: 0,
              artworkUrl: item.artworkPath,
              source: 'local',
              sourceId: item.trackId,
              localPath: item.filePath,
            );
        final canPlay =
            item.status == DownloadStatus.completed &&
            item.filePath.isNotEmpty;

        return Dismissible(
          key: ValueKey('dl_${item.trackId}'),
          direction: DismissDirection.endToStart,
          background: Container(
            margin: const EdgeInsets.only(bottom: 8),
            padding: const EdgeInsets.symmetric(horizontal: 20),
            alignment: Alignment.centerRight,
            decoration: BoxDecoration(
              color: OledTokens.statusDanger.withValues(alpha: 0.22),
              borderRadius: BorderRadius.circular(OledTokens.radiusCard),
            ),
            child: const Icon(
              Icons.delete_outline_rounded,
              color: OledTokens.statusDanger,
            ),
          ),
          onDismissed: (_) => onDelete(),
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
                onTap: canPlay ? () => onPlay(resolvedTrack) : null,
                onLongPress: () {
                  HapticFeedback.mediumImpact();
                  onMore(resolvedTrack);
                },
                leading: Stack(
                  alignment: Alignment.center,
                  children: [
                    TrackArtwork(
                      trackId: resolvedTrack.id,
                      title: resolvedTrack.title,
                      artist: resolvedTrack.artist,
                      artworkUrl: resolvedTrack.artworkUrl,
                      localCoverPath: item.artworkPath,
                      size: 46,
                      radius: OledTokens.radiusThumb,
                      memCacheWidth: 160,
                    ),
                    if (isActivePlaying)
                      Container(
                        width: 46,
                        height: 46,
                        decoration: BoxDecoration(
                          color: Colors.black.withValues(alpha: 0.55),
                          borderRadius: BorderRadius.circular(
                            OledTokens.radiusThumb,
                          ),
                        ),
                        child: const Center(
                          child: MiniEqualizer(isPlaying: true, size: 15),
                        ),
                      ),
                  ],
                ),
                title: Text(
                  resolvedTrack.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: OledTokens.trackTitle,
                ),
                subtitle: Row(
                  children: [
                    Expanded(
                      child: Text(
                        '${resolvedTrack.artist} · $statusLabel · ${MeloFormatters.formatBytes(item.sizeBytes)}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: OledTokens.trackSubtitle,
                      ),
                    ),
                    if (item.status == DownloadStatus.completed) ...[
                      const SizedBox(width: 2),
                      DownloadedBadge(
                        size: 14,
                        track: resolvedTrack,
                        interactive: true,
                      ),
                    ],
                    const SizedBox(width: 6),
                    _FormatPill(label: item.format.toUpperCase()),
                  ],
                ),
                trailing: IconButton(
                  tooltip: 'More options',
                  icon: const Icon(
                    Icons.more_vert_rounded,
                    size: 20,
                    color: OledTokens.textSecondary,
                  ),
                  onPressed: () => onMore(resolvedTrack),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

class _FormatPill extends StatelessWidget {
  const _FormatPill({required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: OledTokens.obsidianElevated,
        borderRadius: BorderRadius.circular(4),
        border: Border.all(color: OledTheme.hairlineColor),
      ),
      child: Text(
        label,
        style: const TextStyle(
          color: OledTokens.textMuted,
          fontSize: 10,
          fontWeight: FontWeight.w600,
          height: 1.1,
        ),
      ),
    );
  }
}

class _EmptyLibraryBox extends StatelessWidget {
  const _EmptyLibraryBox({
    required this.message,
    this.actionLabel,
    this.onAction,
  });

  final String message;
  final String? actionLabel;
  final VoidCallback? onAction;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 26),
      decoration: BoxDecoration(
        color: OledTokens.obsidianSurface,
        borderRadius: BorderRadius.circular(OledTokens.radiusCard),
        border: Border.all(color: OledTheme.hairlineColor),
      ),
      child: Column(
        children: [
          Text(
            message,
            style: OledTokens.trackSubtitle,
            textAlign: TextAlign.center,
          ),
          if (actionLabel != null && onAction != null) ...[
            const SizedBox(height: 12),
            FilledButton(
              onPressed: onAction,
              style: FilledButton.styleFrom(
                backgroundColor: Colors.white,
                foregroundColor: OledTokens.oledBlack,
              ),
              child: Text(actionLabel!),
            ),
          ],
        ],
      ),
    );
  }
}
