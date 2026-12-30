import 'dart:async';

import 'package:audio_service/audio_service.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../audio/audio_providers.dart';
import '../core/theme/oled_tokens.dart';
import '../core/utils/cover_accent_extractor.dart';
import '../core/utils/track_normalization.dart';
import '../core/widgets/smoked_glass_container.dart';
import '../data/models/track.dart';
import '../features/jam/wavelength_sheet.dart';
import '../features/player/desktop_progress_bar.dart';
import '../features/player/now_playing_screen.dart';
import '../theme/oled_theme.dart';
import 'track_artwork.dart';

/// Floating zero-blur smoked-obsidian mini-player docked 8px above [GlassNavBar].
/// Supports horizontal skip swipes with translation feedback, direct drag-to-seek
/// on the compact `2px` progress bar, and tap/swipe-up to open [NowPlayingScreen].
class MiniPlayer extends ConsumerStatefulWidget {
  const MiniPlayer({super.key});

  @override
  ConsumerState<MiniPlayer> createState() => _MiniPlayerState();
}

class _MiniPlayerState extends ConsumerState<MiniPlayer> {
  double _dragDx = 0.0;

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
    final wavelengthLive = ref.watch(
      wavelengthControllerProvider.select(
        (s) => s.isInRoom && s.roomCode != null ? s.members.length : 0,
      ),
    );

    final isVisible = track != null;
    final effectiveArtworkUrl = track == null
        ? null
        : (ref.watch(upgradedTrackArtworkProvider(track)).valueOrNull ??
              track.artworkUrl);
    final isBuffering =
        processing == AudioProcessingState.buffering ||
        processing == AudioProcessingState.loading;

    return AnimatedSize(
      duration: const Duration(milliseconds: 240),
      curve: Curves.easeOutCubic,
      alignment: Alignment.bottomCenter,
      child: AnimatedSlide(
        duration: const Duration(milliseconds: 240),
        curve: Curves.easeOutCubic,
        offset: isVisible ? Offset.zero : const Offset(0, 0.35),
        child: AnimatedOpacity(
          duration: const Duration(milliseconds: 200),
          opacity: isVisible ? 1.0 : 0.0,
          child: !isVisible
              ? const SizedBox.shrink()
              : Padding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                  child: GestureDetector(
                    key: const Key('mini_player_gesture'),
                    behavior: HitTestBehavior.opaque,
                    onTap: () => unawaited(showNowPlayingScreen(context)),
                    onHorizontalDragUpdate: (details) {
                      setState(() {
                        _dragDx =
                            (_dragDx + (details.primaryDelta ?? 0.0))
                                .clamp(-68.0, 68.0);
                      });
                    },
                    onHorizontalDragEnd: (details) {
                      final velocity = details.primaryVelocity ?? 0;
                      final dx = _dragDx;
                      setState(() => _dragDx = 0.0);
                      if (velocity < -350 || dx < -56) {
                        HapticFeedback.lightImpact();
                        unawaited(
                          ref.read(audioHandlerProvider).skipToNext(),
                        );
                      } else if (velocity > 350 || dx > 56) {
                        HapticFeedback.lightImpact();
                        unawaited(
                          ref.read(audioHandlerProvider).skipToPrevious(),
                        );
                      }
                    },
                    onHorizontalDragCancel: () {
                      if (_dragDx != 0.0) {
                        setState(() => _dragDx = 0.0);
                      }
                    },
                    onVerticalDragEnd: (details) {
                      final velocity = details.primaryVelocity ?? 0;
                      if (velocity < -200) {
                        unawaited(showNowPlayingScreen(context));
                      }
                    },
                    child: Transform.translate(
                      offset: Offset(_dragDx * 0.45, 0),
                      child: SmokedGlassContainer(
                      borderRadius: BorderRadius.circular(20),
                      tintColor: const Color(0xF20E0E11),
                      grainOpacity: 0.0,
                      borderWidth: 0.5,
                      shadows: const [
                        BoxShadow(
                          color: Color(0x88000000),
                          blurRadius: 16,
                          offset: Offset(0, 6),
                        ),
                      ],
                      child: Material(
                        type: MaterialType.transparency,
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Padding(
                              padding: const EdgeInsets.fromLTRB(
                                10,
                                8,
                                8,
                                4,
                              ),
                              child: Row(
                                children: [
                                  TrackArtwork(
                                    trackId: track.id,
                                    artworkUrl: effectiveArtworkUrl,
                                    fallbackUrl: fallbackYouTubeArtworkUrl(track),
                                    size: 44,
                                    radius: 10,
                                    memCacheWidth: 160,
                                  ),
                                  const SizedBox(width: 12),
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        Text(
                                          track.title,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: const TextStyle(
                                            fontSize: 14,
                                            fontWeight: FontWeight.w700,
                                            color: Colors.white,
                                          ),
                                        ),
                                        const SizedBox(height: 2),
                                        Text(
                                          track.artist,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: TextStyle(
                                            fontSize: 12,
                                            fontWeight: FontWeight.w400,
                                            color: OledTheme.mutedTextColor,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                  _PlayerHeartButton(
                                    key: const Key('mini_player_heart_button'),
                                    track: track,
                                  ),
                                  if (wavelengthLive > 0)
                                    _MiniPlayerWavelengthPill(
                                      memberCount: wavelengthLive,
                                      onTap: () {
                                        HapticFeedback.selectionClick();
                                        unawaited(
                                          showWavelengthSheet(context, ref),
                                        );
                                      },
                                    ),
                                  if (isBuffering)
                                    const SizedBox(
                                      width: 40,
                                      height: 40,
                                      child: Center(
                                        child: SizedBox(
                                          width: 18,
                                          height: 18,
                                          child: CircularProgressIndicator(
                                            strokeWidth: 2,
                                            color: Colors.white,
                                          ),
                                        ),
                                      ),
                                    )
                                  else
                                    IconButton(
                                      key: const Key(
                                        'mini_player_play_pause',
                                      ),
                                      tooltip: isPlaying ? 'Pause' : 'Play',
                                      icon: Icon(
                                        isPlaying
                                            ? Icons.pause_rounded
                                            : Icons.play_arrow_rounded,
                                        size: 28,
                                        color: Colors.white,
                                      ),
                                      onPressed: () {
                                        final handler = ref.read(
                                          audioHandlerProvider,
                                        );
                                        unawaited(
                                          isPlaying
                                              ? handler.pause()
                                              : handler.play(),
                                        );
                                      },
                                    ),
                                ],
                              ),
                            ),
                            Padding(
                              padding: const EdgeInsets.fromLTRB(
                                12,
                                0,
                                12,
                                3,
                              ),
                              child: RepaintBoundary(
                                child: _MiniPlayerProgressHost(
                                  fallbackDurationMs: track.durationMs,
                                  isPlaying: isPlaying && !isBuffering,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                    ),
                  ),
                ),
        ),
      ),
    );
  }
}

/// Opens the Fullscreen `#000000` OLED Now Playing screen.
Future<void> showNowPlayingDrawer(BuildContext context) =>
    showNowPlayingScreen(context);

class _MiniPlayerWavelengthPill extends StatelessWidget {
  const _MiniPlayerWavelengthPill({
    required this.memberCount,
    required this.onTap,
  });

  final int memberCount;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      key: const Key('mini_player_wavelength_indicator'),
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: Container(
        margin: const EdgeInsets.only(right: 4),
        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 4),
        decoration: BoxDecoration(
          color: OledTokens.statusSuccess.withValues(alpha: 0.14),
          borderRadius: BorderRadius.circular(OledTokens.radiusPill),
          border: Border.all(
            color: OledTokens.statusSuccess.withValues(alpha: 0.4),
            width: 0.7,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 6,
              height: 6,
              decoration: const BoxDecoration(
                color: OledTokens.statusSuccess,
                shape: BoxShape.circle,
              ),
            ),
            const SizedBox(width: 4),
            const Icon(
              Icons.waves_rounded,
              size: 13,
              color: Colors.white,
            ),
            const SizedBox(width: 3),
            Text(
              memberCount > 1 ? '$memberCount' : 'Live',
              style: const TextStyle(
                fontSize: 10,
                fontWeight: FontWeight.w700,
                color: Colors.white,
                fontFeatures: [FontFeature.tabularFigures()],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _PlayerHeartButton extends ConsumerWidget {
  const _PlayerHeartButton({super.key, required this.track});

  final Track track;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final isLiked = ref.watch(
      favoriteTrackIdsProvider.select((ids) => ids.contains(track.id)),
    );
    return IconButton(
      tooltip: isLiked ? 'Remove from Liked Songs' : 'Like',
      padding: EdgeInsets.zero,
      constraints: const BoxConstraints(minWidth: 36, minHeight: 36),
      icon: Icon(
        isLiked ? Icons.favorite_rounded : Icons.favorite_border_rounded,
        size: 21,
        color: isLiked ? OledTokens.spiderManRed : Colors.white,
      ),
      onPressed: () {
        HapticFeedback.lightImpact();
        unawaited(
          ref.read(libraryDaoProvider).ensureTrackAndToggleFavorite(track),
        );
      },
    );
  }
}

class _MiniPlayerProgressHost extends ConsumerWidget {
  const _MiniPlayerProgressHost({
    required this.fallbackDurationMs,
    required this.isPlaying,
  });

  final int fallbackDurationMs;
  final bool isPlaying;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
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
    final accent =
        ref.watch(currentCoverAccentProvider).valueOrNull ??
        CoverAccentExtractor.neutralAccent;

    return KeyedSubtree(
      key: const Key('mini_player_progress_bar'),
      child: DesktopProgressBar(
        position: position,
        duration: duration,
        isPlaying: isPlaying,
        compact: true,
        showTimeLabels: false,
        interactive: true,
        accentColor: accent,
        onSeek: (target) {
          unawaited(ref.read(audioHandlerProvider).seek(target));
        },
      ),
    );
  }
}
