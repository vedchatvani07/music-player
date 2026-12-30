import 'dart:async';
import 'dart:math' as math;

import 'package:audio_service/audio_service.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../audio/audio_output_profiles.dart';
import '../../audio/audio_providers.dart';
import '../../audio/audio_telemetry.dart';
import '../../audio/melo_audio_handler.dart';
import '../../core/audio/audio_source_preference.dart';
import '../../core/theme/oled_tokens.dart';
import '../../core/utils/cover_accent_extractor.dart';
import '../../core/utils/track_normalization.dart';
import '../../core/widgets/smoked_glass_container.dart';
import '../../data/models/track.dart';
import '../../widgets/downloaded_badge.dart';
import '../../widgets/track_artwork.dart';
import '../../widgets/track_options_sheet.dart';
import '../cinema/cinema_mode_screen.dart';
import '../jam/wavelength_sheet.dart';
import '../lyrics/lyric_style_picker.dart';
import '../lyrics/lyric_viewport.dart';
import '../share/lyric_card_sheet.dart';
import '../visualizer/living_cover/living_cover_backdrop_prefs.dart';
import '../visualizer/living_cover/living_cover_view.dart';
import 'audio_effects_sheet.dart';
import 'audio_source_sheet.dart';
import 'crescent_sleep_timer_icon.dart';
import 'depth_lyrics_view.dart';
import 'desktop_progress_bar.dart';
import 'gramophone_turntable.dart';
import 'queue_sheet.dart';
import 'sleep_timer_sheet.dart';
import 'transition_mode_sheet.dart';

enum _NowPlayingSubView { player, lyrics, queue }

/// Opens the Fullscreen `#000000` OLED Now Playing screen with a smooth bottom-up
/// slide route transition.
Future<void> showNowPlayingScreen(BuildContext context) {
  return Navigator.of(context, rootNavigator: true).push<void>(
    PageRouteBuilder<void>(
      opaque: true,
      transitionDuration: const Duration(milliseconds: 280),
      reverseTransitionDuration: const Duration(milliseconds: 240),
      pageBuilder: (_, _, _) => const NowPlayingScreen(),
      transitionsBuilder: (_, animation, _, child) {
        final curved = CurvedAnimation(
          parent: animation,
          curve: Curves.easeOutCubic,
          reverseCurve: Curves.easeInCubic,
        );
        return SlideTransition(
          position: Tween<Offset>(
            begin: const Offset(0, 1),
            end: Offset.zero,
          ).animate(curved),
          child: child,
        );
      },
    ),
  );
}

class NowPlayingScreen extends ConsumerStatefulWidget {
  const NowPlayingScreen({super.key});

  @override
  ConsumerState<NowPlayingScreen> createState() => _NowPlayingScreenState();
}

class _NowPlayingScreenState extends ConsumerState<NowPlayingScreen> {
  _NowPlayingSubView _subView = _NowPlayingSubView.player;
  double _dragOffsetY = 0.0;
  double _dragDxCover = 0.0;
  Orientation? _lastOrientation;
  bool _autoEnteredLandscape = false;

  void _toggleSubView(_NowPlayingSubView target) {
    HapticFeedback.selectionClick();
    setState(() {
      _subView = _subView == target ? _NowPlayingSubView.player : target;
    });
  }

  void _openArtist(BuildContext context, Track track) {
    final cleanArtist = cleanDisplayArtistName(track.artist);
    final artistName = cleanArtist.isNotEmpty ? cleanArtist : track.artist;
    final encodedId = Uri.encodeComponent(artistName);
    final artParam = track.artworkUrl != null && track.artworkUrl!.isNotEmpty
        ? '&art=${Uri.encodeComponent(track.artworkUrl!)}'
        : '';
    final router = GoRouter.of(context);
    Navigator.of(context).pop();
    router.push(
      '/artist/$encodedId?name=${Uri.encodeComponent(artistName)}$artParam',
      extra: <String, String?>{
        'name': artistName,
        'artworkUrl': track.artworkUrl,
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final track = ref.watch(
      currentTrackProvider.select((v) => v.valueOrNull),
    );
    final isPlaying = ref.watch(
      playbackStateProvider.select((v) => v.valueOrNull?.playing ?? false),
    );
    final processing = ref.watch(
      playbackStateProvider.select((v) => v.valueOrNull?.processingState),
    );
    final artworkMode = ref.watch(nowPlayingArtworkModeProvider);
    final backdropMode = ref.watch(nowPlayingBackdropModeProvider);
    final useLivingCover = backdropMode == NowPlayingBackdropMode.livingCover;
    final repeatMode =
        ref.watch(repeatModeProvider).valueOrNull ?? MeloRepeatMode.off;
    final isShuffle = ref.watch(shuffleEnabledProvider).valueOrNull ?? false;
    final accentColor =
        ref.watch(currentCoverAccentProvider).valueOrNull ??
        CoverAccentExtractor.neutralAccent;
    final paletteColors =
        ref.watch(currentCoverPaletteProvider).valueOrNull ??
        [accentColor];
    final resolvedStream =
        ref.watch(currentResolvedStreamProvider).valueOrNull;
    final completedIds = ref.watch(completedDownloadIdsProvider);
    final isDownloaded =
        track != null &&
        (track.source == 'local' || completedIds.contains(track.id));
    final upgradedArtworkUrl = track == null
        ? null
        : (ref.watch(upgradedTrackArtworkProvider(track)).valueOrNull ??
              ref.read(artworkUpgradeServiceProvider).getCachedUpgradedUrl(track) ??
              track.artworkUrl);

    final isBuffering =
        processing == AudioProcessingState.buffering ||
        processing == AudioProcessingState.loading;

    final lyricPrefs = ref.watch(lyricStyleControllerProvider);
    final orientation = MediaQuery.orientationOf(context);
    final prevOrientation = _lastOrientation;
    _lastOrientation = orientation;

    if (orientation == Orientation.portrait) {
      _autoEnteredLandscape = false;
    } else if (prevOrientation == Orientation.portrait &&
        orientation == Orientation.landscape &&
        lyricPrefs.autoLandscapeCinema &&
        !_autoEnteredLandscape &&
        (ModalRoute.of(context)?.isCurrent ?? false)) {
      _autoEnteredLandscape = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && (ModalRoute.of(context)?.isCurrent ?? false)) {
          unawaited(
            showCinemaModeScreen(
              context,
              initialLandscape: true,
              popOnPortraitReturn: true,
            ),
          );
        }
      });
    }

    return Scaffold(
      backgroundColor: OledTokens.oledBlack,
      body: Stack(
        children: [
          Positioned.fill(
            child: RepaintBoundary(
              child: AnimatedSwitcher(
                duration: const Duration(milliseconds: 600),
                switchInCurve: Curves.easeInOutCubic,
                switchOutCurve: Curves.easeInOutCubic,
                child: useLivingCover
                    ? LivingCoverView(
                        key: const ValueKey('np_living_cover'),
                        paused: _subView == _NowPlayingSubView.queue,
                      )
                    : const ColoredBox(
                        key: ValueKey('np_oled_minimal'),
                        color: OledTokens.oledBlack,
                      ),
              ),
            ),
          ),
          Transform.translate(
            offset: Offset(0, _dragOffsetY),
            child: Transform.scale(
              scale: (1.0 - (_dragOffsetY / 1800.0).clamp(0.0, 0.06)),
              alignment: Alignment.topCenter,
              child: SafeArea(
              child: Column(
                children: [
                  // Drag-down dismiss header + Dual Artwork Mode Switcher
                  GestureDetector(
                    key: const Key('now_playing_drag_handle'),
                    behavior: HitTestBehavior.opaque,
                    onVerticalDragUpdate: (details) {
                      if (details.delta.dy > 0 || _dragOffsetY > 0) {
                        setState(() {
                          _dragOffsetY =
                              math.max(0.0, _dragOffsetY + details.delta.dy);
                        });
                      }
                    },
                    onVerticalDragEnd: (details) {
                      final velocity = details.primaryVelocity ?? 0;
                      if (_dragOffsetY > 110 || velocity > 700) {
                        Navigator.of(context).pop();
                      } else {
                        setState(() => _dragOffsetY = 0.0);
                      }
                    },
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(12, 8, 12, 6),
                      child: Column(
                        children: [
                          Container(
                            width: 38,
                            height: 4,
                            margin: const EdgeInsets.only(bottom: 10),
                            decoration: BoxDecoration(
                              color: Colors.white.withValues(alpha: 0.24),
                              borderRadius: BorderRadius.circular(
                                OledTokens.radiusPill,
                              ),
                            ),
                          ),
                          Row(
                            children: [
                              IconButton(
                                key: const Key('now_playing_dismiss_button'),
                                tooltip: 'Close',
                                padding: EdgeInsets.zero,
                                constraints: const BoxConstraints.tightFor(
                                  width: 38,
                                  height: 38,
                                ),
                                onPressed: () => Navigator.of(context).pop(),
                                icon: const Icon(
                                  Icons.keyboard_arrow_down_rounded,
                                  color: Colors.white,
                                  size: 26,
                                ),
                              ),
                              const Spacer(),
                              if (_subView == _NowPlayingSubView.lyrics &&
                                  track != null) ...[
                                Expanded(
                                  flex: 12,
                                  child: _UnifiedLyricsHeaderControls(
                                    track: track,
                                  ),
                                ),
                              ] else ...[
                                Flexible(
                                  flex: 6,
                                  child: FittedBox(
                                    fit: BoxFit.scaleDown,
                                    child: _ArtworkModeToggle(
                                      mode: artworkMode,
                                      onChanged: (next) {
                                        HapticFeedback.selectionClick();
                                        unawaited(
                                          ref
                                              .read(
                                                nowPlayingArtworkModeProvider
                                                    .notifier,
                                              )
                                              .setMode(next),
                                        );
                                      },
                                    ),
                                  ),
                                ),
                                const Spacer(),
                                IconButton(
                                  key: const Key('now_playing_cinema_button'),
                                  tooltip: 'Cinema Mode',
                                  padding: EdgeInsets.zero,
                                  constraints: const BoxConstraints.tightFor(
                                    width: 38,
                                    height: 38,
                                  ),
                                  onPressed: () {
                                    HapticFeedback.selectionClick();
                                    unawaited(showCinemaModeScreen(context));
                                  },
                                  icon: const Icon(
                                    Icons.fullscreen_rounded,
                                    color: Colors.white,
                                    size: 22,
                                  ),
                                ),
                                if (track != null)
                                  IconButton(
                                    key: const Key('now_playing_more_button'),
                                    tooltip: 'Track options',
                                    padding: EdgeInsets.zero,
                                    constraints: const BoxConstraints.tightFor(
                                      width: 38,
                                      height: 38,
                                    ),
                                    onPressed: () => unawaited(
                                      showTrackOptionsSheet(
                                        context,
                                        ref,
                                        track,
                                        showBackdropOption: true,
                                        showAudioSourceOption: true,
                                        showShareCardOption: true,
                                        showWavelengthOption: true,
                                      ),
                                    ),
                                    icon: const Icon(
                                      Icons.more_vert_rounded,
                                      color: Colors.white,
                                      size: 21,
                                    ),
                                  )
                                else
                                  const SizedBox(width: 38),
                              ],
                            ],
                          ),
                        ],
                      ),
                    ),
                  ),

                  // Main content area: Player Stage | 3D Depth Lyrics | Interactive Queue
                  Expanded(
                    child: track == null
                        ? const Center(
                            child: Text(
                              'Not playing',
                              style: OledTokens.trackSubtitle,
                            ),
                          )
                        : switch (_subView) {
                            _NowPlayingSubView.lyrics => _NowPlayingLyricsHost(
                              track: track,
                              onSeek: (target) {
                                HapticFeedback.selectionClick();
                                unawaited(
                                  ref.read(audioHandlerProvider).seek(target),
                                );
                              },
                            ),
                            _NowPlayingSubView.queue => QueueSheetView(
                              onClose: () => setState(
                                () => _subView = _NowPlayingSubView.player,
                              ),
                            ),
                            _NowPlayingSubView.player => GestureDetector(
                              key: const Key('now_playing_body_pull_down'),
                              behavior: HitTestBehavior.translucent,
                              onVerticalDragUpdate: (details) {
                                if (details.delta.dy > 0 || _dragOffsetY > 0) {
                                  setState(() {
                                    _dragOffsetY = math.max(
                                      0.0,
                                      _dragOffsetY + details.delta.dy,
                                    );
                                  });
                                }
                              },
                              onVerticalDragEnd: (details) {
                                final velocity = details.primaryVelocity ?? 0;
                                if (_dragOffsetY > 110 || velocity > 700) {
                                  Navigator.of(context).pop();
                                } else if (_dragOffsetY > 0) {
                                  setState(() => _dragOffsetY = 0.0);
                                }
                              },
                              onVerticalDragCancel: () {
                                if (_dragOffsetY > 0) {
                                  setState(() => _dragOffsetY = 0.0);
                                }
                              },
                              child: _buildMainPlayerBody(
                                context,
                                track: track,
                                effectiveArtworkUrl: upgradedArtworkUrl,
                                resolvedStream: resolvedStream,
                                isPlaying: isPlaying,
                                isBuffering: isBuffering,
                                isDownloaded: isDownloaded,
                                artworkMode: artworkMode,
                                repeatMode: repeatMode,
                                isShuffle: isShuffle,
                                accentColor: accentColor,
                                paletteColors: paletteColors,
                              ),
                            ),
                          },
                  ),

                  // Bottom Action Bar: Lyrics | Sleep Timer | Queue | Wavelength
                  Padding(
                    padding: const EdgeInsets.fromLTRB(18, 6, 18, 12),
                    child: SmokedGlassContainer(
                      borderRadius: BorderRadius.circular(24),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 6,
                      ),
                      child: Row(
                        children: [
                          Expanded(
                            child: _BottomActionButton(
                              key: const Key('now_playing_tab_lyrics'),
                              icon: Icons.lyrics_outlined,
                              label: 'Lyrics',
                              selected: _subView == _NowPlayingSubView.lyrics,
                              onTap: () =>
                                  _toggleSubView(_NowPlayingSubView.lyrics),
                            ),
                          ),
                          const Expanded(
                            child: _SleepTimerActionButton(),
                          ),
                          Expanded(
                            child: _BottomActionButton(
                              key: const Key('now_playing_tab_queue'),
                              icon: Icons.queue_music_rounded,
                              label: 'Queue',
                              selected: _subView == _NowPlayingSubView.queue,
                              onTap: () =>
                                  _toggleSubView(_NowPlayingSubView.queue),
                            ),
                          ),
                          Expanded(
                            child: _WavelengthActionButton(
                              accentColor: accentColor,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildMainPlayerBody(
    BuildContext context, {
    required Track track,
    required String? effectiveArtworkUrl,
    required ResolvedStream? resolvedStream,
    required bool isPlaying,
    required bool isBuffering,
    required bool isDownloaded,
    required NowPlayingArtworkMode artworkMode,
    required MeloRepeatMode repeatMode,
    required bool isShuffle,
    required Color accentColor,
    required List<Color> paletteColors,
  }) {
    final screenH = MediaQuery.sizeOf(context).height;
    final screenW = MediaQuery.sizeOf(context).width;
    final artSize = math.min(screenW - 64, screenH * 0.34).clamp(180.0, 300.0);

    return LayoutBuilder(
      builder: (context, constraints) {
        return SingleChildScrollView(
          physics: const BouncingScrollPhysics(),
          padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 4),
          child: ConstrainedBox(
            constraints: BoxConstraints(
              minHeight: math.max(0.0, constraints.maxHeight - 8),
            ),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.spaceEvenly,
              children: [
                // Dual Artwork Stage with GPU-cheap ambient slow-breathing bloom in OLED Minimal mode
                RepaintBoundary(
                  child: Stack(
                  alignment: Alignment.center,
                  clipBehavior: Clip.none,
                  children: [
                    if (_subView != _NowPlayingSubView.queue &&
                        ref.watch(nowPlayingBackdropModeProvider) ==
                            NowPlayingBackdropMode.oledMinimal)
                      _AmbientBreathingBloom(
                        colors: paletteColors,
                        isPlaying: isPlaying && !isBuffering,
                        size: artSize * 1.38,
                      ),
                    AnimatedSwitcher(
                      duration: const Duration(milliseconds: 260),
                      switchInCurve: Curves.easeOutCubic,
                      switchOutCurve: Curves.easeInCubic,
                      child: artworkMode == NowPlayingArtworkMode.gramophone
                          ? _GramophoneProgressHost(
                              key: const ValueKey('gramophone_stage'),
                              trackId: track.id,
                              title: track.title,
                              artist: track.artist,
                              localCoverPath: LocalArtworkIndex.lookup(
                                track.id,
                                title: track.title,
                                artist: track.artist,
                              ),
                              artworkUrl: effectiveArtworkUrl,
                              isPlaying: isPlaying && !isBuffering,
                              fallbackDurationMs: track.durationMs,
                              size: artSize,
                              accentColor: accentColor,
                            )
                          : GestureDetector(
                              key: const Key('now_playing_artwork_swipe'),
                              behavior: HitTestBehavior.opaque,
                              onHorizontalDragUpdate: (details) {
                                setState(() {
                                  _dragDxCover = (_dragDxCover +
                                          (details.primaryDelta ?? 0.0))
                                      .clamp(-64.0, 64.0);
                                });
                              },
                              onHorizontalDragEnd: (details) {
                                final velocity = details.primaryVelocity ?? 0;
                                final dx = _dragDxCover;
                                setState(() => _dragDxCover = 0.0);
                                if (velocity < -220 || dx <= -56) {
                                  HapticFeedback.lightImpact();
                                  unawaited(
                                    ref.read(audioHandlerProvider).skipToNext(),
                                  );
                                } else if (velocity > 220 || dx >= 56) {
                                  HapticFeedback.lightImpact();
                                  unawaited(
                                    ref
                                        .read(audioHandlerProvider)
                                        .skipToPrevious(),
                                  );
                                }
                              },
                              onHorizontalDragCancel: () {
                                if (_dragDxCover != 0.0) {
                                  setState(() => _dragDxCover = 0.0);
                                }
                              },
                              child: Transform.translate(
                                offset: Offset(_dragDxCover * 0.45, 0),
                                child: KeyedSubtree(
                                  key: const ValueKey('cover_stage'),
                                  child: AnimatedScale(
                                    scale: isPlaying ? 1.0 : 0.92,
                                    duration: const Duration(milliseconds: 280),
                                    curve: Curves.easeOutCubic,
                                    child: Container(
                                      decoration: BoxDecoration(
                                        borderRadius: BorderRadius.circular(18),
                                        boxShadow: [
                                          BoxShadow(
                                            color: Colors.black.withValues(
                                              alpha: isPlaying ? 0.65 : 0.42,
                                            ),
                                            blurRadius: isPlaying ? 34 : 20,
                                            offset: Offset(
                                              0,
                                              isPlaying ? 18 : 10,
                                            ),
                                            spreadRadius: isPlaying ? 2 : 0,
                                          ),
                                          BoxShadow(
                                            color: accentColor.withValues(
                                              alpha: isPlaying ? 0.14 : 0.06,
                                            ),
                                            blurRadius: 42,
                                            spreadRadius: 2,
                                          ),
                                        ],
                                      ),
                                      child: TopLitHairlineBorder(
                                        borderRadius: BorderRadius.circular(16),
                                        child: TrackArtwork(
                                          trackId: track.id,
                                          title: track.title,
                                          artist: track.artist,
                                          localCoverPath: LocalArtworkIndex.lookup(
                                            track.id,
                                            title: track.title,
                                            artist: track.artist,
                                          ),
                                          artworkUrl: effectiveArtworkUrl,
                                          fallbackUrl: fallbackYouTubeArtworkUrl(
                                            track,
                                          ),
                                          size: artSize,
                                          radius: 16,
                                          memCacheWidth: 1080,
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            ),
                    ),
                  ],
                ),
                ),

                const SizedBox(height: 12),

                // Track Title, Clickable Artist Link, Quality Pill, and Heart Toggle
                Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            track.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: OledTokens.sectionHeader.copyWith(
                              fontSize: 22,
                              color: Colors.white,
                            ),
                          ),
                          const SizedBox(height: 4),
                          Row(
                            children: [
                              Expanded(
                                child: GestureDetector(
                                  onTap: () => _openArtist(context, track),
                                  child: Text(
                                    track.artist,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: OledTokens.trackSubtitle.copyWith(
                                      fontSize: 15,
                                      color: OledTokens.textSecondary,
                                    ),
                                  ),
                                ),
                              ),
                              if (isDownloaded) ...[
                                const SizedBox(width: 2),
                                DownloadedBadge(
                                  size: 14,
                                  track: track,
                                  interactive: true,
                                ),
                              ],
                            ],
                          ),
                          if (resolvedStream != null) ...[
                            const SizedBox(height: 6),
                            Wrap(
                              key: const Key('now_playing_source_pills_row'),
                              spacing: 6,
                              runSpacing: 6,
                              crossAxisAlignment: WrapCrossAlignment.center,
                              children: [
                                _AudioSourcePill(
                                  stream: resolvedStream,
                                  onTap: () {
                                    HapticFeedback.selectionClick();
                                    unawaited(
                                      showAudioSourceSheet(context, track),
                                    );
                                  },
                                ),
                                _AudioQualityPill(stream: resolvedStream),
                                const AudioOutputProfilePill(),
                              ],
                            ),
                          ],
                        ],
                      ),
                    ),
                    const SizedBox(width: 8),
                    _NowPlayingHeartButton(track: track),
                  ],
                ),

                const SizedBox(height: 12),

                // Shared Desktop Progress Bar with tabular timestamps underneath
                _NowPlayingProgressHost(
                  fallbackDurationMs: track.durationMs,
                  isPlaying: isPlaying && !isBuffering,
                  accentColor: accentColor,
                ),

                const SizedBox(height: 8),

                // Main Transport Controls
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    IconButton(
                      key: const Key('now_playing_shuffle_button'),
                      tooltip: 'Shuffle',
                      onPressed: () {
                        HapticFeedback.selectionClick();
                        unawaited(
                          ref.read(audioHandlerProvider).toggleShuffle(),
                        );
                      },
                      icon: Icon(
                        Icons.shuffle_rounded,
                        size: 22,
                        color: isShuffle
                            ? accentColor
                            : OledTokens.textSecondary,
                      ),
                    ),
                    IconButton(
                      key: const Key('now_playing_prev_button'),
                      tooltip: 'Previous',
                      iconSize: 36,
                      onPressed: () {
                        HapticFeedback.lightImpact();
                        unawaited(
                          ref.read(audioHandlerProvider).skipToPrevious(),
                        );
                      },
                      icon: const Icon(
                        Icons.skip_previous_rounded,
                        color: Colors.white,
                      ),
                    ),
                    if (isBuffering)
                      const SizedBox(
                        width: 68,
                        height: 68,
                        child: Center(
                          child: CircularProgressIndicator(
                            strokeWidth: 2.8,
                            color: Colors.white,
                          ),
                        ),
                      )
                    else
                      Material(
                        color: Colors.white,
                        shape: const CircleBorder(),
                        clipBehavior: Clip.antiAlias,
                        child: InkWell(
                          key: const Key('now_playing_play_pause_button'),
                          onTap: () {
                            HapticFeedback.mediumImpact();
                            final handler = ref.read(audioHandlerProvider);
                            unawaited(
                              isPlaying ? handler.pause() : handler.play(),
                            );
                          },
                          child: SizedBox(
                            width: 68,
                            height: 68,
                            child: Icon(
                              isPlaying
                                  ? Icons.pause_rounded
                                  : Icons.play_arrow_rounded,
                              size: 38,
                              color: OledTokens.oledBlack,
                            ),
                          ),
                        ),
                      ),
                    IconButton(
                      key: const Key('now_playing_next_button'),
                      tooltip: 'Next',
                      iconSize: 36,
                      onPressed: () {
                        HapticFeedback.lightImpact();
                        unawaited(ref.read(audioHandlerProvider).skipToNext());
                      },
                      icon: const Icon(
                        Icons.skip_next_rounded,
                        color: Colors.white,
                      ),
                    ),
                    IconButton(
                      key: const Key('now_playing_repeat_button'),
                      tooltip: 'Repeat',
                      onPressed: () {
                        HapticFeedback.selectionClick();
                        ref.read(audioHandlerProvider).cycleRepeatMode();
                      },
                      icon: Icon(
                        repeatMode == MeloRepeatMode.one
                            ? Icons.repeat_one_rounded
                            : Icons.repeat_rounded,
                        size: 22,
                        color: repeatMode == MeloRepeatMode.off
                            ? OledTokens.textSecondary
                            : accentColor,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                const _TransitionAndEffectsRow(),
                const SizedBox(height: 4),
              ],
            ),
          ),
        );
      },
    );
  }
}

class _TransitionAndEffectsRow extends ConsumerWidget {
  const _TransitionAndEffectsRow();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final transitionPrefs = ref.watch(transitionControllerProvider);
    final effects = ref.watch(audioEffectsControllerProvider);
    final speedLabel = (effects.playbackSpeed - 1.0).abs() >= 0.01
        ? '${effects.playbackSpeed.toStringAsFixed(effects.playbackSpeed * 100 % 10 == 0 ? 1 : 2)}x'
        : null;
    final fxLabel = effects.eqEnabled
        ? (speedLabel != null ? 'EQ • $speedLabel' : 'EQ • ${effects.preset.label}')
        : (speedLabel != null ? 'Speed • $speedLabel' : 'Sound & Speed');

    return Wrap(
      alignment: WrapAlignment.center,
      crossAxisAlignment: WrapCrossAlignment.center,
      spacing: 8,
      runSpacing: 8,
      children: [
        TopLitHairlineBorder(
          borderRadius: BorderRadius.circular(OledTokens.radiusPill),
          child: Material(
            color: OledTokens.oledBlack,
            borderRadius: BorderRadius.circular(OledTokens.radiusPill),
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              key: const Key('now_playing_transition_pill'),
              onTap: () {
                HapticFeedback.selectionClick();
                unawaited(showTransitionModeSheet(context));
              },
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 7,
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      Icons.auto_awesome_rounded,
                      size: 14,
                      color: transitionPrefs.mode.name == 'off'
                          ? OledTokens.textSecondary
                          : Colors.white,
                    ),
                    const SizedBox(width: 6),
                    Text(
                      transitionPrefs.pillLabel,
                      style: OledTokens.microLabel.copyWith(
                        color: Colors.white,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
        TopLitHairlineBorder(
          borderRadius: BorderRadius.circular(OledTokens.radiusPill),
          child: Material(
            color: OledTokens.oledBlack,
            borderRadius: BorderRadius.circular(OledTokens.radiusPill),
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              key: const Key('now_playing_effects_pill'),
              onTap: () {
                HapticFeedback.selectionClick();
                unawaited(showAudioEffectsSheet(context));
              },
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 7,
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      Icons.graphic_eq_rounded,
                      size: 14,
                      color: effects.eqEnabled || effects.loudnessEnabled
                          ? Colors.white
                          : OledTokens.textSecondary,
                    ),
                    const SizedBox(width: 5),
                    Text(
                      fxLabel,
                      style: OledTokens.microLabel.copyWith(
                        color: Colors.white,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

class _AmbientBreathingBloom extends StatefulWidget {
  const _AmbientBreathingBloom({
    required this.colors,
    required this.isPlaying,
    required this.size,
  });

  final List<Color> colors;
  final bool isPlaying;
  final double size;

  @override
  State<_AmbientBreathingBloom> createState() => _AmbientBreathingBloomState();
}

class _AmbientBreathingBloomState extends State<_AmbientBreathingBloom>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: const Duration(seconds: 10),
  );
  bool _resumed = true;

  bool get _shouldAnimate => widget.isPlaying && _resumed;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _resumed =
        (WidgetsBinding.instance.lifecycleState ?? AppLifecycleState.resumed) ==
        AppLifecycleState.resumed;
    if (_shouldAnimate) {
      _controller.repeat(reverse: true);
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _resumed = state == AppLifecycleState.resumed;
    _syncAnimation();
  }

  void _syncAnimation() {
    if (_shouldAnimate && !_controller.isAnimating) {
      _controller.repeat(reverse: true);
    } else if (!_shouldAnimate && _controller.isAnimating) {
      _controller.stop();
    }
  }

  @override
  void didUpdateWidget(covariant _AmbientBreathingBloom oldWidget) {
    super.didUpdateWidget(oldWidget);
    _syncAnimation();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c1 = widget.colors.isNotEmpty
        ? widget.colors[0]
        : CoverAccentExtractor.neutralAccent;
    final c2 = widget.colors.length > 1 ? widget.colors[1] : c1;

    return IgnorePointer(
      child: RepaintBoundary(
        child: AnimatedOpacity(
          duration: const Duration(milliseconds: 520),
          opacity: widget.isPlaying ? 1.0 : 0.34,
          child: AnimatedBuilder(
            animation: _controller,
            builder: (context, child) {
              final t = _controller.value;
              final dx = math.sin(t * math.pi * 2) * 14.0;
              final dy = math.cos(t * math.pi * 2) * 10.0;
              return Transform.translate(
                offset: Offset(dx, dy),
                child: Container(
                  width: widget.size,
                  height: widget.size,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    gradient: RadialGradient(
                      colors: [
                        c1.withValues(alpha: 0.22),
                        c2.withValues(alpha: 0.11),
                        Colors.transparent,
                      ],
                      stops: const [0.0, 0.52, 1.0],
                    ),
                  ),
                ),
              );
            },
          ),
        ),
      ),
    );
  }
}

class _AudioSourcePill extends StatelessWidget {
  const _AudioSourcePill({required this.stream, required this.onTap});

  final ResolvedStream stream;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final label = AudioSourcePreference.sourceDisplayLabel(
      stream.source,
      resolvedFromTier: stream.resolvedFromTier,
      isLocal: stream.isLocal,
    );
    return Material(
      color: Colors.white.withValues(alpha: 0.10),
      borderRadius: BorderRadius.circular(OledTokens.radiusPill),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        key: const Key('now_playing_source_pill'),
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2.5),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(OledTokens.radiusPill),
            border: Border.all(
              color: Colors.white.withValues(alpha: 0.16),
              width: 0.6,
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                label,
                style: const TextStyle(
                  fontSize: 9.5,
                  fontWeight: FontWeight.w700,
                  letterSpacing: 0.3,
                  color: Colors.white,
                ),
              ),
              const SizedBox(width: 2),
              const Icon(
                Icons.keyboard_arrow_down_rounded,
                size: 12,
                color: Colors.white70,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _AudioQualityPill extends StatelessWidget {
  const _AudioQualityPill({required this.stream});

  final ResolvedStream stream;

  String get _label => StreamFormatVerification.evaluate(stream).badgeLabel;

  @override
  Widget build(BuildContext context) {
    return Container(
      key: const Key('now_playing_quality_pill'),
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2.5),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(OledTokens.radiusPill),
        border: Border.all(
          color: Colors.white.withValues(alpha: 0.14),
          width: 0.6,
        ),
      ),
      child: Text(
        _label,
        style: const TextStyle(
          fontSize: 9.5,
          fontWeight: FontWeight.w700,
          letterSpacing: 0.7,
          color: Colors.white70,
          fontFeatures: [FontFeature.tabularFigures()],
        ),
      ),
    );
  }
}

class _ArtworkModeToggle extends StatelessWidget {
  const _ArtworkModeToggle({
    required this.mode,
    required this.onChanged,
  });

  final NowPlayingArtworkMode mode;
  final ValueChanged<NowPlayingArtworkMode> onChanged;

  @override
  Widget build(BuildContext context) {
    return SmokedGlassContainer(
      borderRadius: BorderRadius.circular(OledTokens.radiusPill),
      padding: const EdgeInsets.all(3),
      grainOpacity: 0.0,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          _ModeChip(
            key: const Key('artwork_mode_cover'),
            label: 'Cover',
            selected: mode == NowPlayingArtworkMode.cover,
            onTap: () => onChanged(NowPlayingArtworkMode.cover),
          ),
          _ModeChip(
            key: const Key('artwork_mode_gramophone'),
            label: 'Gramophone',
            selected: mode == NowPlayingArtworkMode.gramophone,
            onTap: () => onChanged(NowPlayingArtworkMode.gramophone),
          ),
        ],
      ),
    );
  }
}

class _ModeChip extends StatelessWidget {
  const _ModeChip({
    super.key,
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
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 180),
        curve: Curves.easeOutCubic,
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
        decoration: BoxDecoration(
          color: selected ? Colors.white : Colors.transparent,
          borderRadius: BorderRadius.circular(OledTokens.radiusPill),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 12,
            fontWeight: FontWeight.w700,
            color: selected ? OledTokens.oledBlack : OledTokens.textSecondary,
          ),
        ),
      ),
    );
  }
}

class _GramophoneProgressHost extends ConsumerWidget {
  const _GramophoneProgressHost({
    super.key,
    required this.artworkUrl,
    required this.isPlaying,
    required this.fallbackDurationMs,
    required this.size,
    required this.accentColor,
    this.trackId,
    this.localCoverPath,
    this.title,
    this.artist,
  });

  final String? artworkUrl;
  final bool isPlaying;
  final int fallbackDurationMs;
  final double size;
  final Color accentColor;
  final String? trackId;
  final String? localCoverPath;
  final String? title;
  final String? artist;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final duration =
        ref.watch(durationStreamProvider).valueOrNull ??
        Duration(milliseconds: fallbackDurationMs);
    // Quantize tonearm progress to 1% increments so ticks don't spam rebuilds.
    final pct = ref.watch(
      positionStreamProvider.select((v) {
        final posMs = v.valueOrNull?.inMilliseconds ?? 0;
        final durMs = duration.inMilliseconds;
        if (durMs <= 0) return 0;
        return ((posMs / durMs) * 100).round().clamp(0, 100);
      }),
    );

    return GramophoneTurntable(
      trackId: trackId,
      localCoverPath: localCoverPath,
      title: title,
      artist: artist,
      artworkUrl: artworkUrl,
      isPlaying: isPlaying,
      progress: pct / 100.0,
      size: size,
      accentColor: accentColor,
      duration: duration,
      onSeek: (target) =>
          unawaited(ref.read(audioHandlerProvider).seek(target)),
    );
  }
}

class _NowPlayingProgressHost extends ConsumerWidget {
  const _NowPlayingProgressHost({
    required this.fallbackDurationMs,
    required this.isPlaying,
    required this.accentColor,
  });

  final int fallbackDurationMs;
  final bool isPlaying;
  final Color accentColor;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // Throttle seekbar rebuilds to 500ms without touching lyrics sync (which
    // keeps its own smooth position watch while visible).
    final positionMs = ref.watch(
      positionStreamProvider.select((v) {
        final ms = v.valueOrNull?.inMilliseconds ?? 0;
        return (ms ~/ 500) * 500;
      }),
    );
    final position = Duration(milliseconds: positionMs);
    final duration =
        ref.watch(durationStreamProvider).valueOrNull ??
        Duration(milliseconds: fallbackDurationMs);
    final currentTrackId = ref.watch(
      currentTrackProvider.select((v) => v.valueOrNull?.id),
    );
    final mixTelemetry = ref.watch(
      activeSolsticeMixTelemetryProvider.select((v) => v.valueOrNull),
    );
    double? mixTriggerFraction;
    if (mixTelemetry != null &&
        currentTrackId != null &&
        mixTelemetry.trackAId == currentTrackId &&
        duration.inMilliseconds > 0) {
      mixTriggerFraction =
          (mixTelemetry.triggerPositionMs / duration.inMilliseconds)
              .clamp(0.05, 0.98)
              .toDouble();
    }

    return RepaintBoundary(
      child: DesktopProgressBar(
        key: const Key('now_playing_progress_bar'),
        position: position,
        duration: duration,
        isPlaying: isPlaying,
        compact: false,
        showTimeLabels: true,
        accentColor: accentColor,
        mixTriggerFraction: mixTriggerFraction,
        onSeek: (target) =>
            unawaited(ref.read(audioHandlerProvider).seek(target)),
      ),
    );
  }
}

class _NowPlayingHeartButton extends ConsumerWidget {
  const _NowPlayingHeartButton({required this.track});

  final Track track;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final isLiked = ref.watch(
      favoriteTrackIdsProvider.select((ids) => ids.contains(track.id)),
    );
    return IconButton(
      key: const Key('now_playing_heart_button'),
      tooltip: isLiked ? 'Remove from Liked Songs' : 'Like',
      onPressed: () {
        HapticFeedback.lightImpact();
        unawaited(
          ref.read(libraryDaoProvider).ensureTrackAndToggleFavorite(track),
        );
      },
      icon: Icon(
        isLiked ? Icons.favorite_rounded : Icons.favorite_border_rounded,
        size: 26,
        color: isLiked ? OledTokens.spiderManRed : Colors.white,
      ),
    );
  }
}

class _SleepTimerActionButton extends ConsumerWidget {
  const _SleepTimerActionButton();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final timerState = ref.watch(sleepTimerProvider);
    return InkWell(
      key: const Key('now_playing_sleep_timer_button'),
      borderRadius: BorderRadius.circular(16),
      onTap: () {
        HapticFeedback.selectionClick();
        unawaited(showSleepTimerSheet(context));
      },
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 6),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          mainAxisSize: MainAxisSize.min,
          children: [
            CrescentSleepTimerIcon(
              size: 20,
              isActive: timerState.isActive,
              fillFraction: timerState.fillFraction,
            ),
            const SizedBox(width: 6),
            Flexible(
              child: Text(
                timerState.isActive ? timerState.formattedCountdown : 'Sleep',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 12,
                  fontWeight:
                      timerState.isActive ? FontWeight.w700 : FontWeight.w500,
                  color: timerState.isActive
                      ? Colors.white
                      : OledTokens.textSecondary,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _WavelengthActionButton extends ConsumerWidget {
  const _WavelengthActionButton({required this.accentColor});

  final Color accentColor;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final jam = ref.watch(
      wavelengthControllerProvider.select(
        (s) => (
          active: s.isInRoom && s.roomCode != null,
          count: s.members.length,
        ),
      ),
    );
    return InkWell(
      key: const Key('now_playing_wavelength_button'),
      borderRadius: BorderRadius.circular(16),
      onTap: () {
        HapticFeedback.selectionClick();
        unawaited(showWavelengthSheet(context, ref));
      },
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 160),
        padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 6),
        decoration: BoxDecoration(
          color: jam.active
              ? accentColor.withValues(alpha: 0.16)
              : Colors.transparent,
          borderRadius: BorderRadius.circular(16),
        ),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          mainAxisSize: MainAxisSize.min,
          children: [
            Stack(
              clipBehavior: Clip.none,
              children: [
                Icon(
                  Icons.waves_rounded,
                  size: 19,
                  color: jam.active ? accentColor : OledTokens.textSecondary,
                ),
                if (jam.active)
                  Positioned(
                    right: -2,
                    top: -2,
                    child: Container(
                      width: 6,
                      height: 6,
                      decoration: const BoxDecoration(
                        color: OledTokens.statusSuccess,
                        shape: BoxShape.circle,
                      ),
                    ),
                  ),
              ],
            ),
            const SizedBox(width: 5),
            Flexible(
              child: Text(
                jam.active
                    ? (jam.count > 1 ? 'Live · ${jam.count}' : 'Live')
                    : 'Wavelength',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 11.5,
                  fontWeight: jam.active ? FontWeight.w700 : FontWeight.w500,
                  color: jam.active ? Colors.white : OledTokens.textSecondary,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _BottomActionButton extends StatelessWidget {
  const _BottomActionButton({
    super.key,
    required this.icon,
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      borderRadius: BorderRadius.circular(16),
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 160),
        padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 6),
        decoration: BoxDecoration(
          color: selected
              ? Colors.white.withValues(alpha: 0.12)
              : Colors.transparent,
          borderRadius: BorderRadius.circular(16),
        ),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              icon,
              size: 19,
              color: selected ? Colors.white : OledTokens.textSecondary,
            ),
            const SizedBox(width: 6),
            Flexible(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                  color: selected ? Colors.white : OledTokens.textSecondary,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _NowPlayingLyricsHost extends ConsumerWidget {
  const _NowPlayingLyricsHost({
    required this.track,
    required this.onSeek,
  });

  final Track track;
  final ValueChanged<Duration> onSeek;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final prefs = ref.watch(lyricStyleControllerProvider);
    if (!prefs.nowPlayingAnimatedMode) {
      return DepthLyricsView(onSeek: onSeek);
    }
    final lyricsDoc = ref.watch(currentLyricsProvider).valueOrNull;
    final offsetOverrides = ref.watch(lyricsOffsetControllerProvider);
    final fontFamily = ref.watch(appFontControllerProvider).themeFontFamily;
    return Column(
      children: [
        Expanded(child: LyricViewportStage(onSeek: onSeek)),
        if (lyricsDoc != null)
          LyricsFooterBar(
            doc: lyricsDoc,
            offsetMs: offsetOverrides[lyricsDoc.trackId] ?? lyricsDoc.offsetMs,
            fontFamily: fontFamily,
          ),
      ],
    );
  }
}

class _UnifiedLyricsHeaderControls extends ConsumerWidget {
  const _UnifiedLyricsHeaderControls({required this.track});

  final Track track;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final prefs = ref.watch(lyricStyleControllerProvider);
    final controller = ref.read(lyricStyleControllerProvider.notifier);
    final activeStyle = controller.resolveStyleForTrack(track);

    return Row(
      key: const Key('now_playing_unified_lyrics_header'),
      children: [
        const Spacer(),
        TopLitHairlineBorder(
          borderRadius: BorderRadius.circular(OledTokens.radiusPill),
          child: Material(
            color: OledTokens.oledBlack,
            borderRadius: BorderRadius.circular(OledTokens.radiusPill),
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              key: const Key('now_playing_lyric_style_button'),
              onTap: () {
                HapticFeedback.selectionClick();
                unawaited(showLyricStylePicker(context));
              },
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 11,
                  vertical: 6,
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(
                      Icons.auto_awesome_rounded,
                      size: 13.5,
                      color: Colors.white,
                    ),
                    const SizedBox(width: 5),
                    Text(
                      activeStyle.displayName,
                      style: OledTokens.microLabel.copyWith(
                        color: Colors.white,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
        const SizedBox(width: 6),
        TopLitHairlineBorder(
          borderRadius: BorderRadius.circular(OledTokens.radiusPill),
          child: Material(
            color: prefs.nowPlayingAnimatedMode
                ? Colors.white.withValues(alpha: 0.14)
                : OledTokens.oledBlack,
            borderRadius: BorderRadius.circular(OledTokens.radiusPill),
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              key: const Key('now_playing_lyric_view_toggle'),
              onTap: () {
                HapticFeedback.selectionClick();
                controller.setNowPlayingAnimatedMode(
                  !prefs.nowPlayingAnimatedMode,
                );
              },
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 11,
                  vertical: 6,
                ),
                child: Text(
                  prefs.nowPlayingAnimatedMode ? 'Animated' : 'Classic',
                  style: OledTokens.microLabel.copyWith(
                    color: Colors.white,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ),
          ),
        ),
        const Spacer(),
        IconButton(
          key: const Key('now_playing_lyrics_share_button'),
          tooltip: 'Share Lyric Card',
          padding: EdgeInsets.zero,
          constraints: const BoxConstraints.tightFor(width: 36, height: 36),
          onPressed: () {
            HapticFeedback.selectionClick();
            final lyrics = ref.read(currentLyricsProvider).valueOrNull;
            final posMs =
                ref.read(positionStreamProvider).valueOrNull?.inMilliseconds ??
                0;
            unawaited(
              showLyricCardSheet(
                context,
                track: track,
                lyrics: lyrics,
                positionMs: posMs,
              ),
            );
          },
          icon: const Icon(
            Icons.ios_share_rounded,
            size: 18.5,
            color: Colors.white70,
          ),
        ),
        IconButton(
          key: const Key('now_playing_lyrics_cinema_button'),
          tooltip: 'Cinema Mode',
          padding: EdgeInsets.zero,
          constraints: const BoxConstraints.tightFor(width: 36, height: 36),
          onPressed: () {
            HapticFeedback.selectionClick();
            unawaited(showCinemaModeScreen(context));
          },
          icon: const Icon(
            Icons.fullscreen_rounded,
            size: 20,
            color: Colors.white70,
          ),
        ),
      ],
    );
  }
}
