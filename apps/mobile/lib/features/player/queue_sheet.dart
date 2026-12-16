import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../audio/audio_providers.dart';
import '../../core/recommendations/radio_cohort.dart';
import '../../core/recommendations/vibe_steerer.dart';
import '../../core/theme/oled_tokens.dart';
import '../../core/widgets/smoked_glass_container.dart';
import '../../data/models/track.dart';
import '../../widgets/downloaded_badge.dart';
import '../../widgets/playlist_name_dialog.dart';
import '../../widgets/track_artwork.dart';
import '../../widgets/track_options_sheet.dart';
import '../jam/wavelength_sheet.dart';

/// Interactive OLED Queue view rendered inside Now Playing:
/// - Pinned [SmokedGlassContainer] active-track header
/// - `Save as Playlist` & `Clear Up Next` actions
/// - Draggable, swipe-left-to-remove `Playing Next` list
/// - **Autoplay** toggle appending recommendation tracks under
///   `"Autoplay — Similar Tracks"`.
class QueueSheetView extends ConsumerStatefulWidget {
  const QueueSheetView({super.key, this.onClose});

  final VoidCallback? onClose;

  @override
  ConsumerState<QueueSheetView> createState() => _QueueSheetViewState();
}

class _QueueSheetViewState extends ConsumerState<QueueSheetView> {
  final TextEditingController _vibeCtrl = TextEditingController();
  final FocusNode _vibeFocus = FocusNode();
  bool _showVibeBar = false;
  bool _isSteering = false;

  @override
  void dispose() {
    _vibeCtrl.dispose();
    _vibeFocus.dispose();
    super.dispose();
  }

  Future<void> _submitVibePrompt(String rawPrompt) async {
    final clean = rawPrompt.trim();
    if (clean.isEmpty || _isSteering) return;
    setState(() => _isSteering = true);
    HapticFeedback.selectionClick();
    try {
      await ref
          .read(audioHandlerProvider)
          .steerActiveRadio(clean)
          .timeout(const Duration(seconds: 12), onTimeout: () => false);
      if (mounted) {
        _vibeCtrl.clear();
        _vibeFocus.unfocus();
        _showVibeBar = false;
      }
    } catch (_) {
    } finally {
      if (mounted) {
        setState(() => _isSteering = false);
      }
    }
  }

  Future<void> _saveQueueAsPlaylist(
    BuildContext context,
    WidgetRef ref,
    List<Track> tracks,
  ) async {
    if (tracks.isEmpty) return;
    final name = await showPlaylistNameDialog(
      context,
      title: 'Save as Playlist',
      confirmLabel: 'Save',
      initialValue: 'Up Next Mix',
    );
    if (name == null || name.isEmpty) return;

    final id = 'pl_queue_${DateTime.now().millisecondsSinceEpoch}';
    await ref.read(tracksDaoProvider).upsertTracks(tracks);
    final lib = ref.read(libraryDaoProvider);
    await lib.upsertPlaylist(
      id: id,
      name: name,
      artworkUrl: tracks.first.artworkUrl,
    );
    await lib.replacePlaylistTracks(
      playlistId: id,
      trackIds: tracks.map((t) => t.id).toList(growable: false),
    );
    if (!context.mounted) return;
    ScaffoldMessenger.maybeOf(context)
      ?..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text('Saved "$name" to playlists')));
  }

  @override
  Widget build(BuildContext context) {
    final handler = ref.watch(audioHandlerProvider);
    final jam = ref.watch(wavelengthControllerProvider);
    final jamController = ref.read(wavelengthControllerProvider.notifier);
    final queue =
        ref.watch(queueProvider).valueOrNull ?? handler.queueTracks;
    final currentIndex =
        ref.watch(currentIndexProvider).valueOrNull ?? handler.currentIndex;
    final autoplayFlags =
        ref.watch(autoplayFlagsProvider).valueOrNull ?? handler.autoplayFlags;
    final activeTrack =
        ref.watch(currentTrackProvider).valueOrNull ?? handler.currentTrack;
    final isAutoplayEnabled =
        ref.watch(autoplayEnabledProvider).valueOrNull ??
        handler.isAutoplayEnabled;
    final radioSession =
        ref.watch(radioSessionProvider).valueOrNull ??
        handler.currentRadioSession;
    final isRadioLoading =
        ref.watch(radioLoadingProvider).valueOrNull ??
        (() {
          try {
            return handler.isRadioLoading;
          } catch (_) {
            return false;
          }
        })();
    final completedIds = ref.watch(completedDownloadIdsProvider);

    final upcomingStart =
        currentIndex >= 0 && currentIndex < queue.length ? currentIndex + 1 : 0;

    final explicitItems = <({Track track, int queueIndex})>[];
    final autoplayItems = <({Track track, int queueIndex})>[];
    for (var i = upcomingStart; i < queue.length; i++) {
      final isAuto = i < autoplayFlags.length && autoplayFlags[i];
      if (isAuto) {
        autoplayItems.add((track: queue[i], queueIndex: i));
      } else {
        explicitItems.add((track: queue[i], queueIndex: i));
      }
    }
    final isRadioPlaying =
        radioSession != null && (autoplayItems.isNotEmpty || handler.isPlayingRadio);

    return Material(
      color: OledTokens.oledBlack,
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 10),
            child: SmokedGlassContainer(
              borderRadius: BorderRadius.circular(20),
              padding: const EdgeInsets.all(12),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(
                    children: [
                      TrackArtwork(
                        artworkUrl: activeTrack?.artworkUrl,
                        size: 44,
                        radius: 10,
                        memCacheWidth: 160,
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              activeTrack?.title ?? 'Up Next',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: OledTokens.trackTitle,
                            ),
                            const SizedBox(height: 2),
                            Text(
                              activeTrack?.artist ?? 'No active track',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: OledTokens.trackSubtitle,
                            ),
                          ],
                        ),
                      ),
                      if (activeTrack != null &&
                          (activeTrack.source == 'local' ||
                              completedIds.contains(activeTrack.id))) ...[
                        const DownloadedBadge(size: 15),
                        const SizedBox(width: 6),
                      ],
                      if (widget.onClose != null)
                        IconButton(
                          tooltip: 'Close Queue',
                          onPressed: widget.onClose,
                          icon: const Icon(
                            Icons.keyboard_arrow_down_rounded,
                            color: Colors.white,
                          ),
                        ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      Expanded(
                        child: OutlinedButton.icon(
                          key: const Key('queue_save_playlist_button'),
                          onPressed: queue.isEmpty
                              ? null
                              : () => unawaited(
                                  _saveQueueAsPlaylist(context, ref, queue),
                                ),
                          style: OutlinedButton.styleFrom(
                            foregroundColor: Colors.white,
                            side: BorderSide(
                              color: Colors.white.withValues(alpha: 0.14),
                            ),
                            padding: const EdgeInsets.symmetric(
                              horizontal: 10,
                              vertical: 8,
                            ),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(12),
                            ),
                          ),
                          icon: const Icon(Icons.playlist_add_rounded, size: 17),
                          label: const Text(
                            'Save as Playlist',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(fontSize: 12),
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: OutlinedButton.icon(
                          key: const Key('queue_clear_up_next_button'),
                          onPressed: jam.isInRoom
                              ? (jam.queue.isEmpty || !jam.canControlRoom
                                    ? null
                                    : () {
                                        HapticFeedback.selectionClick();
                                        for (final item in List.of(jam.queue)) {
                                          jamController.removeFromQueue(
                                            item.queueItemId,
                                          );
                                        }
                                      })
                              : (explicitItems.isEmpty && autoplayItems.isEmpty)
                              ? null
                              : () {
                                  HapticFeedback.selectionClick();
                                  unawaited(handler.clearUpcomingQueue());
                                },
                          style: OutlinedButton.styleFrom(
                            foregroundColor: Colors.white,
                            side: BorderSide(
                              color: Colors.white.withValues(alpha: 0.14),
                            ),
                            padding: const EdgeInsets.symmetric(
                              horizontal: 10,
                              vertical: 8,
                            ),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(12),
                            ),
                          ),
                          icon: const Icon(Icons.clear_all_rounded, size: 17),
                          label: const Text(
                            'Clear Up Next',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(fontSize: 12),
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: OutlinedButton.icon(
                          key: const Key('queue_wavelength_button'),
                          onPressed: () {
                            HapticFeedback.selectionClick();
                            unawaited(showWavelengthSheet(context, ref));
                          },
                          style: OutlinedButton.styleFrom(
                            foregroundColor: Colors.white,
                            side: BorderSide(
                              color: Colors.white.withValues(alpha: 0.14),
                            ),
                            padding: const EdgeInsets.symmetric(
                              horizontal: 10,
                              vertical: 8,
                            ),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(12),
                            ),
                          ),
                          icon: const Icon(Icons.waves_rounded, size: 17),
                          label: const Text(
                            'Wavelength',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(fontSize: 12),
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(18, 2, 16, 6),
            child: Row(
              children: [
                const Text('Playing Next', style: OledTokens.trackTitle),
                if (isRadioPlaying) ...[
                  const SizedBox(width: 8),
                  Container(
                    key: const Key('queue_playing_radio_badge'),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 3,
                    ),
                    decoration: BoxDecoration(
                      color: Colors.white.withValues(alpha: 0.10),
                      borderRadius: BorderRadius.circular(999),
                      border: Border.all(
                        color: Colors.white.withValues(alpha: 0.14),
                        width: 0.6,
                      ),
                    ),
                    child: const Text(
                      'Playing Radio',
                      style: OledTokens.microLabel,
                    ),
                  ),
                ],
                const Spacer(),
                const Text('Autoplay Radio', style: OledTokens.trackSubtitle),
                const SizedBox(width: 6),
                Switch.adaptive(
                  key: const Key('queue_autoplay_switch'),
                  value: jam.isInRoom ? jam.autoplayEnabled : isAutoplayEnabled,
                  activeTrackColor: Colors.white,
                  activeThumbColor: OledTokens.oledBlack,
                  onChanged: (enabled) {
                    HapticFeedback.selectionClick();
                    if (jam.isInRoom) {
                      jamController.setAutoplayEnabled(enabled);
                    } else {
                      unawaited(handler.setAutoplayEnabled(enabled));
                    }
                  },
                ),
              ],
            ),
          ),
          if (!jam.isInRoom && activeTrack != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      InkWell(
                        key: const Key('queue_steer_vibe_toggle'),
                        borderRadius: BorderRadius.circular(999),
                        onTap: () {
                          HapticFeedback.selectionClick();
                          setState(() => _showVibeBar = !_showVibeBar);
                          if (_showVibeBar) {
                            _vibeFocus.requestFocus();
                          }
                        },
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 5,
                          ),
                          decoration: BoxDecoration(
                            color: Colors.white.withValues(alpha: 0.08),
                            borderRadius: BorderRadius.circular(999),
                            border: Border.all(
                              color: Colors.white.withValues(alpha: 0.14),
                              width: 0.7,
                            ),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              const Icon(
                                Icons.auto_awesome_rounded,
                                size: 13,
                                color: Colors.white,
                              ),
                              const SizedBox(width: 5),
                              Text(
                                _showVibeBar ? 'Hide Vibe' : 'Steer Vibe',
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontSize: 11.5,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                      if (radioSession?.vibeDirective != null &&
                          !radioSession!.vibeDirective!.isEmpty) ...[
                        const SizedBox(width: 8),
                        Flexible(
                          child: Container(
                            key: const Key('queue_active_vibe_pill'),
                            padding: const EdgeInsets.symmetric(
                              horizontal: 10,
                              vertical: 4,
                            ),
                            decoration: BoxDecoration(
                              color: const Color(0xFF06B6D4)
                                  .withValues(alpha: 0.16),
                              borderRadius: BorderRadius.circular(999),
                              border: Border.all(
                                color: const Color(0xFF22D3EE)
                                    .withValues(alpha: 0.35),
                                width: 0.7,
                              ),
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Flexible(
                                  child: Text(
                                    '✦ ${radioSession.vibeDirective!.formatSummaryPill(activeCohort: RadioCohortClassifier.classify(radioSession.seedTrack))}',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                      color: Color(0xFFA5F3FC),
                                      fontSize: 11,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 4),
                                GestureDetector(
                                  key: const Key('queue_clear_vibe_pill'),
                                  onTap: _isSteering
                                      ? null
                                      : () {
                                          HapticFeedback.selectionClick();
                                          unawaited(handler.clearVibeSteering());
                                        },
                                  child: const Icon(
                                    Icons.close_rounded,
                                    size: 14,
                                    color: Color(0xFFA5F3FC),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                  if (_showVibeBar) ...[
                    const SizedBox(height: 8),
                    Container(
                      padding: const EdgeInsets.fromLTRB(12, 6, 6, 6),
                      decoration: BoxDecoration(
                        color: const Color(0xFF101014),
                        borderRadius: BorderRadius.circular(14),
                        border: Border.all(
                          color: Colors.white.withValues(alpha: 0.14),
                          width: 0.75,
                        ),
                      ),
                      child: Row(
                        children: [
                          Expanded(
                            child: TextField(
                              key: const Key('queue_vibe_input'),
                              controller: _vibeCtrl,
                              focusNode: _vibeFocus,
                              enabled: !_isSteering,
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 13,
                              ),
                              decoration: const InputDecoration(
                                isDense: true,
                                border: InputBorder.none,
                                hintText:
                                    'e.g. keep it Punjabi but slower & acoustic',
                                hintStyle: TextStyle(
                                  color: OledTokens.textMuted,
                                  fontSize: 12.5,
                                ),
                              ),
                              textInputAction: TextInputAction.send,
                              onSubmitted: _submitVibePrompt,
                            ),
                          ),
                          if (_isSteering)
                            const Padding(
                              padding: EdgeInsets.all(8),
                              child: SizedBox(
                                width: 16,
                                height: 16,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                  color: Colors.white,
                                ),
                              ),
                            )
                          else
                            IconButton(
                              key: const Key('queue_vibe_submit'),
                              tooltip: 'Apply vibe',
                              visualDensity: VisualDensity.compact,
                              icon: const Icon(
                                Icons.arrow_upward_rounded,
                                size: 18,
                                color: Colors.white,
                              ),
                              onPressed: () =>
                                  _submitVibePrompt(_vibeCtrl.text),
                            ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 6),
                    SizedBox(
                      height: 28,
                      child: ListView.separated(
                        scrollDirection: Axis.horizontal,
                        itemCount: VibeSteerer.quickSuggestions.length,
                        separatorBuilder: (_, _) => const SizedBox(width: 6),
                        itemBuilder: (context, idx) {
                          final chipText = VibeSteerer.quickSuggestions[idx];
                          return ActionChip(
                            label: Text(
                              chipText,
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 11,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                            backgroundColor:
                                Colors.white.withValues(alpha: 0.08),
                            side: BorderSide(
                              color: Colors.white.withValues(alpha: 0.14),
                              width: 0.6,
                            ),
                            padding: const EdgeInsets.symmetric(horizontal: 4),
                            visualDensity: VisualDensity.compact,
                            onPressed: _isSteering
                                ? null
                                : () => _submitVibePrompt(chipText),
                          );
                        },
                      ),
                    ),
                  ],
                ],
              ),
            ),
          if (jam.isInRoom)
            Padding(
              padding: const EdgeInsets.fromLTRB(18, 0, 18, 8),
              child: Row(
                key: const Key('queue_wavelength_banner'),
                children: [
                  Container(
                    width: 7,
                    height: 7,
                    decoration: const BoxDecoration(
                      color: OledTokens.statusSuccess,
                      shape: BoxShape.circle,
                    ),
                  ),
                  const SizedBox(width: 7),
                  Expanded(
                    child: Text(
                      'Wavelength Queue · ${jam.roomCode ?? ''} (${jam.queue.length})',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: OledTokens.microLabel.copyWith(
                        color: OledTokens.statusSuccess,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          Expanded(
            child: Theme(
              data: Theme.of(context).copyWith(
                canvasColor: Colors.transparent,
                shadowColor: Colors.transparent,
                splashColor: Colors.white.withValues(alpha: 0.06),
              ),
              child: jam.isInRoom
                  ? (jam.queue.isEmpty
                        ? const Center(
                            child: Text(
                              'Wavelength queue is empty',
                              style: OledTokens.trackSubtitle,
                            ),
                          )
                        : CustomScrollView(
                            physics: const BouncingScrollPhysics(
                              parent: AlwaysScrollableScrollPhysics(),
                            ),
                            slivers: [
                              if (jam.canControlRoom)
                                SliverReorderableList(
                                  itemCount: jam.queue.length,
                                  proxyDecorator: darkReorderProxyDecorator,
                                  onReorderItem: (oldIndex, newIndex) {
                                    var target = newIndex;
                                    if (oldIndex < target) target -= 1;
                                    HapticFeedback.selectionClick();
                                    jamController.reorderQueue(oldIndex, target);
                                  },
                                  itemBuilder: (context, index) {
                                    final item = jam.queue[index];
                                    final t = item.track.toTrack();
                                    return _QueueRowTile(
                                      key: ValueKey('wj_${item.queueItemId}'),
                                      track: t,
                                      subtitleOverride:
                                          '${t.artist} · Added by ${item.addedByName}',
                                      queueIndex: index,
                                      reorderIndex: index,
                                      showDragHandle: true,
                                      isDownloaded:
                                          t.source == 'local' ||
                                          completedIds.contains(t.id),
                                      onTap: () => unawaited(
                                        jamController.playFromQueue(index),
                                      ),
                                      onLongPress: () =>
                                          openTrackOptionsOnLongPress(
                                            context,
                                            ref,
                                            t,
                                          ),
                                      onRemove: () => jamController
                                          .removeFromQueue(item.queueItemId),
                                    );
                                  },
                                )
                              else
                                SliverList.builder(
                                  itemCount: jam.queue.length,
                                  itemBuilder: (context, index) {
                                    final item = jam.queue[index];
                                    final t = item.track.toTrack();
                                    return _QueueRowTile(
                                      key: ValueKey('wj_ro_${item.queueItemId}'),
                                      track: t,
                                      subtitleOverride:
                                          '${t.artist} · Added by ${item.addedByName}',
                                      queueIndex: index,
                                      showDragHandle: false,
                                      isDownloaded:
                                          t.source == 'local' ||
                                          completedIds.contains(t.id),
                                      onTap: () {},
                                      onLongPress: () =>
                                          openTrackOptionsOnLongPress(
                                            context,
                                            ref,
                                            t,
                                          ),
                                      onRemove: () {},
                                    );
                                  },
                                ),
                              const SliverToBoxAdapter(child: SizedBox(height: 28)),
                            ],
                          ))
                  : (explicitItems.isEmpty && autoplayItems.isEmpty)
                  ? (isRadioLoading
                        ? Center(
                            key: const Key('queue_radio_loading'),
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: const [
                                SizedBox(
                                  width: 24,
                                  height: 24,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2.2,
                                    color: Colors.white,
                                  ),
                                ),
                                SizedBox(height: 12),
                                Text(
                                  'Building Radio mix...',
                                  style: OledTokens.trackSubtitle,
                                ),
                              ],
                            ),
                          )
                        : radioSession != null
                        ? Center(
                            key: const Key('queue_radio_error'),
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                const Text(
                                  "Couldn't load Radio tracks",
                                  style: OledTokens.trackSubtitle,
                                ),
                                const SizedBox(height: 12),
                                TextButton(
                                  key: const Key('queue_radio_retry'),
                                  onPressed: () {
                                    HapticFeedback.selectionClick();
                                    final directive = radioSession.vibeDirective;
                                    if (directive != null &&
                                        !directive.isEmpty) {
                                      unawaited(
                                        handler.steerActiveRadio(
                                          directive.rawPrompt,
                                        ),
                                      );
                                    } else {
                                      unawaited(
                                        handler.startRadio(
                                          radioSession.seedTrack,
                                        ),
                                      );
                                    }
                                  },
                                  style: TextButton.styleFrom(
                                    foregroundColor: Colors.white,
                                    backgroundColor: Colors.white.withValues(
                                      alpha: 0.10,
                                    ),
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 18,
                                      vertical: 8,
                                    ),
                                    shape: RoundedRectangleBorder(
                                      borderRadius: BorderRadius.circular(999),
                                    ),
                                  ),
                                  child: const Text('Retry'),
                                ),
                              ],
                            ),
                          )
                        : const Center(
                            child: Text(
                              'Queue is empty',
                              style: OledTokens.trackSubtitle,
                            ),
                          ))
                  : CustomScrollView(
                      physics: const BouncingScrollPhysics(
                        parent: AlwaysScrollableScrollPhysics(),
                      ),
                      slivers: [
                        if (explicitItems.isNotEmpty)
                          SliverReorderableList(
                            itemCount: explicitItems.length,
                            proxyDecorator: darkReorderProxyDecorator,
                            onReorderItem: (oldIndex, newIndex) {
                              HapticFeedback.selectionClick();
                              unawaited(
                                handler.reorderUpcomingQueue(
                                  oldIndex,
                                  newIndex,
                                  adjustNewIndex: false,
                                ),
                              );
                            },
                            itemBuilder: (context, index) {
                              final item = explicitItems[index];
                              return _QueueRowTile(
                                key: ValueKey(
                                  'q_${item.track.id}_${item.queueIndex}',
                                ),
                                track: item.track,
                                queueIndex: item.queueIndex,
                                reorderIndex: index,
                                showDragHandle: true,
                                isDownloaded:
                                    item.track.source == 'local' ||
                                    completedIds.contains(item.track.id),
                                onTap: () => unawaited(
                                  handler.skipToQueueItem(item.queueIndex),
                                ),
                                onLongPress: () => openTrackOptionsOnLongPress(
                                  context,
                                  ref,
                                  item.track,
                                ),
                                onRemove: () => unawaited(
                                  handler.removeFromQueueAt(item.queueIndex),
                                ),
                              );
                            },
                          ),
                        if (autoplayItems.isNotEmpty) ...[
                          const SliverToBoxAdapter(
                            child: Padding(
                              padding: EdgeInsets.fromLTRB(18, 16, 18, 8),
                              child: Text(
                                'Autoplay — Similar Tracks',
                                style: OledTokens.microLabel,
                              ),
                            ),
                          ),
                          SliverList.builder(
                            itemCount: autoplayItems.length,
                            itemBuilder: (context, index) {
                              final item = autoplayItems[index];
                              return _QueueRowTile(
                                key: ValueKey(
                                  'aq_${item.track.id}_${item.queueIndex}',
                                ),
                                track: item.track,
                                queueIndex: item.queueIndex,
                                showDragHandle: false,
                                isDownloaded:
                                    item.track.source == 'local' ||
                                    completedIds.contains(item.track.id),
                                onTap: () => unawaited(
                                  handler.skipToQueueItem(item.queueIndex),
                                ),
                                onLongPress: () => openTrackOptionsOnLongPress(
                                  context,
                                  ref,
                                  item.track,
                                ),
                                onRemove: () => unawaited(
                                  handler.removeFromQueueAt(item.queueIndex),
                                ),
                              );
                            },
                          ),
                        ],
                        const SliverToBoxAdapter(child: SizedBox(height: 28)),
                      ],
                    ),
            ),
          ),
        ],
      ),
    );
  }
}

class _QueueRowTile extends StatelessWidget {
  const _QueueRowTile({
    super.key,
    required this.track,
    required this.queueIndex,
    required this.onTap,
    required this.onRemove,
    this.onLongPress,
    this.subtitleOverride,
    this.reorderIndex,
    this.showDragHandle = true,
    this.isDownloaded = false,
  });

  final Track track;
  final String? subtitleOverride;
  final int queueIndex;
  final int? reorderIndex;
  final bool showDragHandle;
  final bool isDownloaded;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;
  final VoidCallback onRemove;

  @override
  Widget build(BuildContext context) {
    return RepaintBoundary(
      child: Dismissible(
        key: ValueKey('dismiss_${track.id}_$queueIndex'),
        direction: DismissDirection.endToStart,
        onDismissed: (_) => onRemove(),
        background: Container(
          alignment: Alignment.centerRight,
          padding: const EdgeInsets.only(right: 20),
          color: OledTokens.statusDanger.withValues(alpha: 0.22),
          child: const Icon(Icons.delete_outline_rounded, color: Colors.white),
        ),
        child: ListTile(
          contentPadding: const EdgeInsets.symmetric(
            horizontal: 16,
            vertical: 2,
          ),
          onTap: onTap,
          onLongPress: onLongPress,
          leading: TrackArtwork(
            artworkUrl: track.artworkUrl,
            size: 46,
            radius: 10,
            memCacheWidth: 160,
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
                  subtitleOverride ?? track.artist,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: OledTokens.trackSubtitle,
                ),
              ),
              if (isDownloaded) ...[
                const SizedBox(width: 6),
                const DownloadedBadge(size: 13),
              ],
            ],
          ),
          trailing: showDragHandle && reorderIndex != null
              ? ReorderableDragStartListener(
                  index: reorderIndex!,
                  child: const Padding(
                    padding: EdgeInsets.all(8),
                    child: Icon(
                      Icons.drag_handle_rounded,
                      color: OledTokens.textSecondary,
                      size: 20,
                    ),
                  ),
                )
              : null,
        ),
      ),
    );
  }
}
