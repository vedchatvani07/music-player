import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../audio/audio_providers.dart';
import '../core/social/collab_blend_service.dart';
import '../core/theme/oled_tokens.dart';
import '../core/utils/track_normalization.dart';
import '../data/db/app_database.dart';
import '../data/models/download_item.dart';
import '../data/models/track.dart';
import 'melo_shell.dart';
import '../features/jam/wavelength_sheet.dart';
import '../features/player/audio_effects_sheet.dart';
import '../features/player/audio_source_sheet.dart';
import '../features/settings/settings_screen.dart';
import '../features/share/lyric_card_sheet.dart';
import 'download_source_sheet.dart';
import 'track_artwork.dart';

/// Custom dark OLED reorder feedback decorator preventing Material light-grey
/// washout overlays when dragging tracks in queue or playlist lists.
Widget darkReorderProxyDecorator(
  Widget child,
  int index,
  Animation<double> animation,
) {
  return Material(
    color: Colors.transparent,
    surfaceTintColor: Colors.transparent,
    elevation: 8,
    shadowColor: Colors.black54,
    borderRadius: BorderRadius.circular(12),
    child: Container(
      decoration: BoxDecoration(
        color: const Color(0xFF141418).withValues(alpha: 0.96),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: Colors.white.withValues(alpha: 0.14),
          width: 0.8,
        ),
      ),
      child: child,
    ),
  );
}

/// Triggers light-medium haptic feedback and opens [showTrackOptionsSheet]
/// when long-pressing any track tile across Mobile screens.
void openTrackOptionsOnLongPress(
  BuildContext context,
  WidgetRef ref,
  Track track, {
  VoidCallback? onHidden,
  VoidCallback? onRemoveFromPlaylist,
}) {
  HapticFeedback.mediumImpact();
  unawaited(
    showTrackOptionsSheet(
      context,
      ref,
      track,
      onHidden: onHidden,
      onRemoveFromPlaylist: onRemoveFromPlaylist,
    ),
  );
}

/// Opens the reusable OLED three-dots action sheet for [track], supporting
/// Play Next, Add to Queue, Like, Add to Playlist, Download/Remove Download,
/// Go to Artist, optional Remove from Playlist, optional Backdrop switch, and
/// Not interested.
Future<void> showTrackOptionsSheet(
  BuildContext context,
  WidgetRef ref,
  Track track, {
  VoidCallback? onHidden,
  VoidCallback? onRemoveFromPlaylist,
  VoidCallback? onWrongLanguage,
  VoidCallback? onDiscoveryNotInterested,
  bool showBackdropOption = false,
  bool showAudioSourceOption = false,
  bool showShareCardOption = false,
  bool showWavelengthOption = false,
}) {
  final messenger = ScaffoldMessenger.maybeOf(context);
  return showModalBottomSheet<void>(
    context: context,
    useRootNavigator: true,
    useSafeArea: true,
    isDismissible: true,
    enableDrag: true,
    backgroundColor: Colors.transparent,
    isScrollControlled: true,
    builder: (sheetContext) {
      return TrackOptionsSheet(
        track: track,
        parentMessenger: messenger,
        hostContext: context,
        onHidden: onHidden,
        onRemoveFromPlaylist: onRemoveFromPlaylist,
        onWrongLanguage: onWrongLanguage,
        onDiscoveryNotInterested: onDiscoveryNotInterested,
        showBackdropOption: showBackdropOption,
        showAudioSourceOption: showAudioSourceOption,
        showShareCardOption: showShareCardOption,
        showWavelengthOption: showWavelengthOption,
      );
    },
  );
}

class TrackOptionsSheet extends ConsumerStatefulWidget {
  const TrackOptionsSheet({
    super.key,
    required this.track,
    required this.hostContext,
    this.parentMessenger,
    this.onHidden,
    this.onRemoveFromPlaylist,
    this.onWrongLanguage,
    this.onDiscoveryNotInterested,
    this.showBackdropOption = false,
    this.showAudioSourceOption = false,
    this.showShareCardOption = false,
    this.showWavelengthOption = false,
  });

  final Track track;
  final BuildContext hostContext;
  final ScaffoldMessengerState? parentMessenger;
  final VoidCallback? onHidden;
  final VoidCallback? onRemoveFromPlaylist;
  final VoidCallback? onWrongLanguage;
  final VoidCallback? onDiscoveryNotInterested;
  final bool showBackdropOption;
  final bool showAudioSourceOption;
  final bool showShareCardOption;
  final bool showWavelengthOption;

  @override
  ConsumerState<TrackOptionsSheet> createState() => _TrackOptionsSheetState();
}

class _TrackOptionsSheetState extends ConsumerState<TrackOptionsSheet> {

  void _showNotice(String text) {
    showMeloNotice(widget.parentMessenger, text);
  }

  void _showNotInterestedSnackBar() {
    final messenger = widget.parentMessenger;
    if (messenger == null) return;
    final primaryArtist = extractPrimaryArtist(widget.track.artist);
    final shortArtist = primaryArtist.isNotEmpty ? primaryArtist : 'artist';
    final libraryDao = ref.read(libraryDaoProvider);
    final normKey = normalizedTrackKey(widget.track);

    messenger.hideCurrentSnackBar();
    final controller = messenger.showSnackBar(
      SnackBar(
        duration: const Duration(milliseconds: 3500),
        dismissDirection: DismissDirection.down,
        content: Row(
          children: [
            const Expanded(
              child: Text(
                'Hidden from recommendations',
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            TextButton(
              onPressed: () {
                messenger.hideCurrentSnackBar();
                unawaited(libraryDao.hideArtist(widget.track.artist));
              },
              style: TextButton.styleFrom(
                foregroundColor: Colors.white,
                padding: const EdgeInsets.symmetric(horizontal: 8),
                minimumSize: const Size(0, 32),
              ),
              child: Text(
                'Also hide $shortArtist',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            TextButton(
              onPressed: () {
                messenger.hideCurrentSnackBar();
                unawaited(libraryDao.unhideTrack(widget.track.id, normKey));
                unawaited(libraryDao.unhideArtist(widget.track.artist));
              },
              style: TextButton.styleFrom(
                foregroundColor: OledTokens.statusSuccess,
                padding: const EdgeInsets.symmetric(horizontal: 8),
                minimumSize: const Size(0, 32),
              ),
              child: const Text('Undo'),
            ),
          ],
        ),
      ),
    );
    final autoTimer = Timer(const Duration(milliseconds: 3500), () {
      try {
        controller.close();
      } catch (_) {}
    });
    unawaited(controller.closed.whenComplete(autoTimer.cancel));
  }

  @override
  Widget build(BuildContext context) {
    final track = widget.track;
    final liked = ref.watch(
      favoriteTrackIdsProvider.select((ids) => ids.contains(track.id)),
    );
    final inWavelength = ref.watch(
      wavelengthControllerProvider.select((s) => s.isInRoom),
    );
    final isDownloaded = ref.watch(
      downloadsListProvider.select(
        (v) =>
            v.valueOrNull?.any(
              (d) =>
                  d.trackId == track.id &&
                  d.status == DownloadStatus.completed,
            ) ??
            false,
      ),
    );

    return DraggableScrollableSheet(
      expand: false,
      initialChildSize: 0.72,
      minChildSize: 0.25,
      maxChildSize: 0.90,
      snap: true,
      snapSizes: const [0.72],
      shouldCloseOnMinExtent: true,
      builder: (sheetCtx, scrollController) {
        return Container(
          decoration: BoxDecoration(
            color: OledTokens.obsidianSurface,
            borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
            border: Border(
              top: BorderSide(
                color: Colors.white.withValues(alpha: 0.10),
                width: 1,
              ),
            ),
          ),
          child: SafeArea(
            top: false,
            child: Material(
              type: MaterialType.transparency,
              child: SingleChildScrollView(
                controller: scrollController,
                physics: const ClampingScrollPhysics(),
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                Center(
                  child: Container(
                    width: 36,
                    height: 4,
                    margin: const EdgeInsets.only(bottom: 14),
                    decoration: BoxDecoration(
                      color: Colors.white.withValues(alpha: 0.16),
                      borderRadius: BorderRadius.circular(OledTokens.radiusPill),
                    ),
                  ),
                ),
                Row(
                  children: [
                    TrackArtwork(
                      artworkUrl: track.artworkUrl,
                      size: 52,
                      radius: 10,
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            track.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: OledTokens.trackTitle,
                          ),
                          const SizedBox(height: 2),
                          Text(
                            track.artist,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: OledTokens.trackSubtitle,
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                Divider(color: Colors.white.withValues(alpha: 0.08), height: 1),
                const SizedBox(height: 4),
                ListTile(
                  leading: const Icon(
                    Icons.playlist_play_rounded,
                    color: Colors.white,
                  ),
                  title: Text(
                    inWavelength ? 'Play Next in Wavelength' : 'Play Next',
                    style: OledTokens.trackTitle,
                  ),
                  onTap: () {
                    Navigator.of(context).pop();
                    final jam = ref.read(wavelengthControllerProvider);
                    if (jam.isInRoom) {
                      ref
                          .read(wavelengthControllerProvider.notifier)
                          .playNextInQueue(track);
                      _showNotice('Added to Play Next in Wavelength');
                    } else {
                      unawaited(ref.read(audioHandlerProvider).playNext(track));
                      _showNotice('Playing next');
                    }
                  },
                ),
                ListTile(
                  leading: const Icon(
                    Icons.queue_music_rounded,
                    color: Colors.white,
                  ),
                  title: Text(
                    inWavelength
                        ? 'Add to Wavelength Queue'
                        : 'Add to Queue',
                    style: OledTokens.trackTitle,
                  ),
                  onTap: () {
                    Navigator.of(context).pop();
                    final jam = ref.read(wavelengthControllerProvider);
                    if (jam.isInRoom) {
                      ref
                          .read(wavelengthControllerProvider.notifier)
                          .addToQueue(track);
                      _showNotice('Added to Wavelength queue');
                    } else {
                      unawaited(
                        ref.read(audioHandlerProvider).enqueueTrack(track),
                      );
                      _showNotice('Added to queue');
                    }
                  },
                ),
                if (!inWavelength)
                  ListTile(
                    key: const Key('track_option_start_radio'),
                    leading: const Icon(
                      Icons.radio_rounded,
                      color: Colors.white,
                    ),
                    title: const Text(
                      'Start Radio',
                      style: OledTokens.trackTitle,
                    ),
                    subtitle: const Text(
                      'Play an endless mix based on this song',
                      style: OledTokens.trackSubtitle,
                    ),
                    onTap: () {
                      final handler = ref.read(audioHandlerProvider);
                      HapticFeedback.selectionClick();
                      Navigator.of(context).pop();
                      _showNotice('Starting Radio mix');
                      Timer.run(() => unawaited(handler.startRadio(track)));
                    },
                  ),
                ListTile(
                  leading: Icon(
                    liked ? Icons.favorite_rounded : Icons.favorite_border_rounded,
                    color: liked ? OledTokens.spiderManRed : Colors.white,
                  ),
                  title: Text(
                    liked ? 'Remove from Liked' : 'Like',
                    style: OledTokens.trackTitle,
                  ),
                  onTap: () async {
                    HapticFeedback.lightImpact();
                    final nextLiked = await ref
                        .read(libraryDaoProvider)
                        .ensureTrackAndToggleFavorite(track);
                    if (nextLiked) {
                      unawaited(
                        ref
                            .read(recommendationEngineProvider)
                            .recordPositiveSignal(track, eventType: 'liked'),
                      );
                    }
                    if (context.mounted) {
                      Navigator.of(context).pop();
                    }
                    _showNotice(
                      nextLiked ? 'Added to Liked songs' : 'Removed from Liked',
                    );
                  },
                ),
                ListTile(
                  leading: const Icon(
                    Icons.playlist_add_rounded,
                    color: Colors.white,
                  ),
                  title: const Text(
                    'Add to Playlist',
                    style: OledTokens.trackTitle,
                  ),
                  onTap: () {
                    Navigator.of(context).pop();
                    if (widget.hostContext.mounted) {
                      unawaited(
                        showAddToPlaylistSheet(
                          widget.hostContext,
                          ref,
                          track,
                          messenger: widget.parentMessenger,
                        ),
                      );
                    }
                  },
                ),
                ListTile(
                  leading: const Icon(
                    Icons.person_outline_rounded,
                    color: Colors.white,
                  ),
                  title: const Text(
                    'Go to Artist',
                    style: OledTokens.trackTitle,
                  ),
                  onTap: () {
                    final primary = extractPrimaryArtist(track.artist);
                    final target = primary.isNotEmpty ? primary : track.artist;
                    Navigator.of(context).pop();
                    if (widget.hostContext.mounted) {
                      unawaited(
                        GoRouter.of(widget.hostContext).push(
                          '/artist/${Uri.encodeComponent(target)}?name=${Uri.encodeComponent(target)}',
                        ),
                      );
                    }
                  },
                ),
                if (track.album != null && track.album!.trim().isNotEmpty)
                  ListTile(
                    leading: const Icon(
                      Icons.album_outlined,
                      color: Colors.white,
                    ),
                    title: const Text(
                      'Go to Album',
                      style: OledTokens.trackTitle,
                    ),
                    onTap: () {
                      final albumName = track.album!.trim();
                      final artist = extractPrimaryArtist(track.artist);
                      final key = '$albumName::$artist';
                      final artParam = track.artworkUrl != null &&
                              track.artworkUrl!.isNotEmpty
                          ? '&art=${Uri.encodeComponent(track.artworkUrl!)}'
                          : '';
                      Navigator.of(context).pop();
                      if (widget.hostContext.mounted) {
                        unawaited(
                          GoRouter.of(widget.hostContext).push(
                            '/album/${Uri.encodeComponent(key)}?title=${Uri.encodeComponent(albumName)}&artist=${Uri.encodeComponent(artist)}$artParam',
                          ),
                        );
                      }
                    },
                  ),
                if (track.source != 'local')
                  ListTile(
                    key: const Key('track_option_download'),
                    leading: Icon(
                      isDownloaded
                          ? Icons.delete_outline_rounded
                          : Icons.download_outlined,
                      color: isDownloaded ? OledTokens.statusDanger : Colors.white,
                    ),
                    title: Text(
                      isDownloaded ? 'Remove Download' : 'Download',
                      style: OledTokens.trackTitle.copyWith(
                        color: isDownloaded
                            ? OledTokens.statusDanger
                            : Colors.white,
                      ),
                    ),
                    onTap: () {
                      final cache = ref.read(cacheManagerProvider);
                      final hostCtx = widget.hostContext;
                      Navigator.of(context).pop();
                      if (isDownloaded) {
                        unawaited(cache.deleteDownload(track.id));
                        _showNotice('Removed offline download');
                      } else if (hostCtx.mounted) {
                        unawaited(
                          showDownloadSourceSheet(hostCtx, ref, track),
                        );
                      }
                    },
                  ),
                if (widget.onRemoveFromPlaylist != null)
                  ListTile(
                    leading: const Icon(
                      Icons.playlist_remove_rounded,
                      color: OledTokens.statusDanger,
                    ),
                    title: Text(
                      'Remove from Playlist',
                      style: OledTokens.trackTitle.copyWith(
                        color: OledTokens.statusDanger,
                      ),
                    ),
                    onTap: () {
                      Navigator.of(context).pop();
                      widget.onRemoveFromPlaylist?.call();
                    },
                  ),
                Divider(color: Colors.white.withValues(alpha: 0.08), height: 1),
                if (widget.showBackdropOption) ...[
                  Consumer(
                    builder: (_, innerRef, _) {
                      final mode = innerRef.watch(nowPlayingBackdropModeProvider);
                      return ListTile(
                        key: const Key('track_option_backdrop'),
                        leading: const Icon(
                          Icons.motion_photos_on_rounded,
                          color: Colors.white,
                        ),
                        title: const Text(
                          'Player Backdrop',
                          style: OledTokens.trackTitle,
                        ),
                        subtitle: Text(
                          mode.label,
                          style: OledTokens.trackSubtitle,
                        ),
                        onTap: () {
                          HapticFeedback.selectionClick();
                          unawaited(
                            innerRef
                                .read(nowPlayingBackdropModeProvider.notifier)
                                .toggle(),
                          );
                        },
                      );
                    },
                  ),
                  ListTile(
                    key: const Key('track_option_settings'),
                    leading: const Icon(
                      Icons.settings_rounded,
                      color: Colors.white,
                    ),
                    title: const Text(
                      'Settings',
                      style: OledTokens.trackTitle,
                    ),
                    onTap: () {
                      HapticFeedback.selectionClick();
                      final host = widget.hostContext;
                      Navigator.of(context).pop();
                      if (host.mounted) {
                        unawaited(showSettingsScreen(host));
                      }
                    },
                  ),
                ],
                if (widget.showAudioSourceOption)
                  ListTile(
                    key: const Key('track_option_audio_source'),
                    leading: const Icon(
                      Icons.swap_horiz_rounded,
                      color: Colors.white,
                    ),
                    title: const Text(
                      'Audio Source',
                      style: OledTokens.trackTitle,
                    ),
                    subtitle: const Text(
                      'Switch playback source without losing your place',
                      style: OledTokens.trackSubtitle,
                    ),
                    onTap: () {
                      HapticFeedback.selectionClick();
                      final host = widget.hostContext;
                      Navigator.of(context).pop();
                      if (host.mounted) {
                        unawaited(showAudioSourceSheet(host, track));
                      }
                    },
                  ),
                if (widget.showShareCardOption)
                  ListTile(
                    key: const Key('track_option_share_card'),
                    leading: const Icon(
                      Icons.ios_share_rounded,
                      color: Colors.white,
                    ),
                    title: const Text(
                      'Share Lyric Card',
                      style: OledTokens.trackTitle,
                    ),
                    subtitle: const Text(
                      'Create a shareable card from these lyrics',
                      style: OledTokens.trackSubtitle,
                    ),
                    onTap: () {
                      HapticFeedback.selectionClick();
                      final host = widget.hostContext;
                      final lyrics = ref.read(currentLyricsProvider).valueOrNull;
                      final posMs =
                          ref
                              .read(positionStreamProvider)
                              .valueOrNull
                              ?.inMilliseconds ??
                          0;
                      Navigator.of(context).pop();
                      if (host.mounted) {
                        unawaited(
                          showLyricCardSheet(
                            host,
                            track: track,
                            lyrics: lyrics,
                            positionMs: posMs,
                          ),
                        );
                      }
                    },
                  ),
                if (widget.showWavelengthOption)
                  ListTile(
                    key: const Key('track_option_wavelength'),
                    leading: const Icon(
                      Icons.waves_rounded,
                      color: Colors.white,
                    ),
                    title: const Text(
                      'Wavelength',
                      style: OledTokens.trackTitle,
                    ),
                    subtitle: const Text(
                      'Listen in sync with friends',
                      style: OledTokens.trackSubtitle,
                    ),
                    onTap: () {
                      HapticFeedback.selectionClick();
                      final host = widget.hostContext;
                      Navigator.of(context).pop();
                      if (host.mounted) {
                        unawaited(showWavelengthSheet(host, ref));
                      }
                    },
                  ),
                ListTile(
                  key: const Key('track_option_audio_effects'),
                  leading: const Icon(
                    Icons.graphic_eq_rounded,
                    color: Colors.white,
                  ),
                  title: const Text(
                    'Sound & Speed',
                    style: OledTokens.trackTitle,
                  ),
                  subtitle: const Text(
                    'Equalizer presets, loudness enhancer & playback speed',
                    style: OledTokens.trackSubtitle,
                  ),
                  onTap: () {
                    HapticFeedback.selectionClick();
                    final host = widget.hostContext;
                    Navigator.of(context).pop();
                    if (host.mounted) {
                      unawaited(showAudioEffectsSheet(host));
                    }
                  },
                ),
                ListTile(
                  key: const Key('track_option_less_like_this'),
                  leading: const Icon(
                    Icons.thumb_down_off_alt_rounded,
                    color: OledTokens.textSecondary,
                  ),
                  title: const Text(
                    'Less like this',
                    style: OledTokens.trackTitle,
                  ),
                  subtitle: const Text(
                    'Show fewer songs and vibes like this on Home',
                    style: OledTokens.trackSubtitle,
                  ),
                  onTap: () async {
                    HapticFeedback.selectionClick();
                    final engine = ref.read(recommendationEngineProvider);
                    final libraryDao = ref.read(libraryDaoProvider);
                    final messenger = widget.parentMessenger;
                    await engine.markLessLikeThis(track);
                    await libraryDao.hideTrack(track);
                    widget.onHidden?.call();
                    ref.invalidate(homeFeedProvider);
                    await ref
                        .read(audioHandlerProvider)
                        .skipOrStopTrack(track.id);
                    if (context.mounted) {
                      Navigator.of(context).pop();
                    }
                    if (messenger != null) {
                      messenger.hideCurrentSnackBar();
                      final controller = messenger.showSnackBar(
                        SnackBar(
                          duration: const Duration(milliseconds: 3500),
                          dismissDirection: DismissDirection.down,
                          content: Row(
                            children: [
                              const Expanded(
                                child: Text(
                                  'Got it — showing less like this',
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                              TextButton(
                                onPressed: () {
                                  messenger.hideCurrentSnackBar();
                                  unawaited(
                                    engine.undoLessLikeThis(track),
                                  );
                                  unawaited(
                                    libraryDao.unhideTrack(
                                      track.id,
                                      normalizedTrackKey(track),
                                    ),
                                  );
                                  ref.invalidate(homeFeedProvider);
                                },
                                style: TextButton.styleFrom(
                                  foregroundColor: OledTokens.statusSuccess,
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 8,
                                  ),
                                  minimumSize: const Size(0, 32),
                                ),
                                child: const Text('Undo'),
                              ),
                            ],
                          ),
                        ),
                      );
                      final autoTimer = Timer(
                        const Duration(milliseconds: 3500),
                        () {
                          try {
                            controller.close();
                          } catch (_) {}
                        },
                      );
                      unawaited(
                        controller.closed.whenComplete(autoTimer.cancel),
                      );
                    }
                  },
                ),
                if (widget.onWrongLanguage != null)
                  ListTile(
                    key: const Key('track_option_wrong_language'),
                    leading: const Icon(
                      Icons.translate_rounded,
                      color: OledTokens.textSecondary,
                    ),
                    title: const Text(
                      'Wrong Language / Hide',
                      style: OledTokens.trackTitle,
                    ),
                    subtitle: const Text(
                      'Hide from Discovery and tune language filter',
                      style: OledTokens.trackSubtitle,
                    ),
                    onTap: () {
                      HapticFeedback.selectionClick();
                      Navigator.of(context).pop();
                      widget.onWrongLanguage?.call();
                    },
                  ),
                ListTile(
                  key: const Key('track_option_not_interested'),
                  leading: const Icon(
                    Icons.not_interested_rounded,
                    color: OledTokens.textSecondary,
                  ),
                  title: const Text(
                    'Not interested',
                    style: OledTokens.trackTitle,
                  ),
                  subtitle: const Text(
                    'Hide from Home picks and tune recommendations',
                    style: OledTokens.trackSubtitle,
                  ),
                  onTap: () async {
                    HapticFeedback.selectionClick();
                    final discoveryCb = widget.onDiscoveryNotInterested;
                    if (discoveryCb != null) {
                      Navigator.of(context).pop();
                      discoveryCb();
                      return;
                    }
                    await ref.read(libraryDaoProvider).hideTrack(track);
                    widget.onHidden?.call();
                    await ref
                        .read(audioHandlerProvider)
                        .skipOrStopTrack(track.id);
                    if (context.mounted) {
                      Navigator.of(context).pop();
                    }
                    _showNotInterestedSnackBar();
                  },
                ),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

/// Opens the single shared Add-to-Playlist bottom sheet cleanly above any shell
/// navigation chrome via the root navigator.
Future<void> showAddToPlaylistSheet(
  BuildContext context,
  WidgetRef ref,
  Track track, {
  ScaffoldMessengerState? messenger,
}) {
  final effectiveMessenger = messenger ?? ScaffoldMessenger.maybeOf(context);
  return showModalBottomSheet<void>(
    context: context,
    useRootNavigator: true,
    backgroundColor: Colors.transparent,
    isScrollControlled: true,
    builder: (sheetContext) {
      return _AddToPlaylistSheet(
        track: track,
        messenger: effectiveMessenger,
      );
    },
  );
}

class _AddToPlaylistSheet extends ConsumerStatefulWidget {
  const _AddToPlaylistSheet({
    required this.track,
    this.messenger,
  });

  final Track track;
  final ScaffoldMessengerState? messenger;

  @override
  ConsumerState<_AddToPlaylistSheet> createState() =>
      _AddToPlaylistSheetState();
}

class _AddToPlaylistSheetState extends ConsumerState<_AddToPlaylistSheet> {
  final TextEditingController _newPlaylistController = TextEditingController();
  bool _creating = false;

  @override
  void dispose() {
    _newPlaylistController.dispose();
    super.dispose();
  }

  Future<void> _createAndAdd() async {
    final name = _newPlaylistController.text.trim();
    if (name.isEmpty) return;
    final dao = ref.read(libraryDaoProvider);
    final id = 'pl_${DateTime.now().millisecondsSinceEpoch}';
    await dao.upsertPlaylist(
      id: id,
      name: name,
      artworkUrl: widget.track.artworkUrl,
    );
    await dao.ensureTrackAndAddToPlaylist(
      playlistId: id,
      track: widget.track,
    );
    if (mounted) Navigator.of(context).pop();
    showMeloNotice(widget.messenger, 'Added to "$name"');
  }

  @override
  Widget build(BuildContext context) {
    final dao = ref.watch(libraryDaoProvider);
    return Container(
      decoration: BoxDecoration(
        color: OledTokens.obsidianSurface,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
        border: Border(
          top: BorderSide(color: Colors.white.withValues(alpha: 0.10)),
        ),
      ),
      padding: EdgeInsets.fromLTRB(
        16,
        14,
        16,
        MediaQuery.viewInsetsOf(context).bottom + 20,
      ),
      child: Material(
        type: MaterialType.transparency,
        child: StreamBuilder<List<PlaylistRow>>(
          stream: dao.watchPlaylists(),
          builder: (context, snapshot) {
            final playlists = snapshot.data ?? const <PlaylistRow>[];
            return Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('Add to Playlist', style: OledTokens.sectionHeader),
                const SizedBox(height: 12),
                if (!_creating)
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: const Icon(
                      Icons.add_circle_outline_rounded,
                      color: Colors.white,
                    ),
                    title: const Text(
                      'New Playlist',
                      style: OledTokens.trackTitle,
                    ),
                    onTap: () => setState(() => _creating = true),
                  )
                else
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: _newPlaylistController,
                          autofocus: true,
                          style: OledTokens.trackTitle,
                          onSubmitted: (_) => unawaited(_createAndAdd()),
                          decoration: InputDecoration(
                            hintText: 'Playlist name',
                            hintStyle: OledTokens.microLabel,
                            filled: true,
                            fillColor: OledTokens.obsidianElevated,
                            isDense: true,
                            border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(12),
                              borderSide: BorderSide(
                                color: Colors.white.withValues(alpha: 0.12),
                              ),
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      FilledButton(
                        onPressed: _createAndAdd,
                        child: const Text('Create'),
                      ),
                    ],
                  ),
                if (playlists.isNotEmpty) ...[
                  const SizedBox(height: 6),
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxHeight: 240),
                    child: ListView.builder(
                      shrinkWrap: true,
                      itemCount: playlists.length,
                      itemBuilder: (_, index) {
                        final pl = playlists[index];
                        return ListTile(
                          contentPadding: EdgeInsets.zero,
                          leading: const Icon(
                            Icons.queue_music_rounded,
                            color: OledTokens.textSecondary,
                          ),
                          title: Text(pl.name, style: OledTokens.trackTitle),
                          onTap: () async {
                            final existingTracks = await dao.getPlaylistTracks(
                              pl.id,
                            );
                            final targetNormKey = canonicalTrackLookupKey(
                              widget.track.title,
                              widget.track.artist,
                            );
                            final isDuplicate = existingTracks.any(
                              (t) =>
                                  t.id == widget.track.id ||
                                  (targetNormKey.isNotEmpty &&
                                      canonicalTrackLookupKey(
                                            t.title,
                                            t.artist,
                                          ) ==
                                          targetNormKey),
                            );
                            if (isDuplicate) {
                              if (!context.mounted) return;
                              final addAnyway = await showDialog<bool>(
                                context: context,
                                builder: (dialogCtx) => AlertDialog(
                                  backgroundColor: OledTokens.obsidianSurface,
                                  title: const Text(
                                    'Already in playlist',
                                    style: OledTokens.sectionHeader,
                                  ),
                                  content: Text(
                                    '"${widget.track.title}" is already in "${pl.name}". Do you want to add it again?',
                                    style: OledTokens.trackSubtitle,
                                  ),
                                  actions: [
                                    TextButton(
                                      onPressed: () =>
                                          Navigator.of(dialogCtx).pop(false),
                                      child: const Text(
                                        'Cancel',
                                        style: TextStyle(
                                          color: OledTokens.textSecondary,
                                        ),
                                      ),
                                    ),
                                    FilledButton(
                                      onPressed: () =>
                                          Navigator.of(dialogCtx).pop(true),
                                      style: FilledButton.styleFrom(
                                        backgroundColor: Colors.white,
                                        foregroundColor: OledTokens.oledBlack,
                                      ),
                                      child: const Text('Add Anyway'),
                                    ),
                                  ],
                                ),
                              );
                              if (addAnyway != true) return;
                            }
                            await dao.ensureTrackAndAddToPlaylist(
                              playlistId: pl.id,
                              track: widget.track,
                            );
                            if (ref.read(cloudSyncControllerProvider).isSignedIn) {
                              final collabs =
                                  ref.read(collabPlaylistsProvider).valueOrNull ??
                                  const <CollabPlaylistDetails>[];
                              final localMeta = ref
                                  .read(localCollabMetaProvider)
                                  .valueOrNull?[pl.id];
                              if (collabs.any(
                                    (c) => c.id == pl.id && c.hasActiveCollab,
                                  ) ||
                                  (localMeta?.hasActiveCollab ?? false)) {
                                final nowMs =
                                    DateTime.now().millisecondsSinceEpoch;
                                unawaited(
                                  ref
                                      .read(collabBlendServiceProvider)
                                      .syncCollabChanges(
                                        playlistId: pl.id,
                                        changes: [
                                          <String, dynamic>{
                                            'track': <String, dynamic>{
                                              'id': widget.track.id,
                                              'providerTrackId':
                                                  widget.track.sourceId,
                                              'source': widget.track.source,
                                              'sourceId': widget.track.sourceId,
                                              'title': widget.track.title,
                                              'artist': widget.track.artist,
                                              'album': widget.track.album ?? '',
                                              'albumArt':
                                                  widget.track.artworkUrl ?? '',
                                              'artworkUrl':
                                                  widget.track.artworkUrl ?? '',
                                              'durationMs':
                                                  widget.track.durationMs,
                                              'duration':
                                                  (widget.track.durationMs /
                                                          1000)
                                                      .round(),
                                            },
                                            'addedAt': nowMs,
                                            'updatedAt': nowMs,
                                          },
                                        ],
                                      )
                                      .then(
                                        (_) => ref.invalidate(
                                          collabPlaylistsProvider,
                                        ),
                                      ),
                                );
                              }
                            }
                            if (context.mounted) {
                              Navigator.of(context).pop();
                            }
                            showMeloNotice(
                              widget.messenger,
                              'Added to "${pl.name}"',
                            );
                          },
                        );
                      },
                    ),
                  ),
                ],
              ],
            );
          },
        ),
      ),
    );
  }
}
