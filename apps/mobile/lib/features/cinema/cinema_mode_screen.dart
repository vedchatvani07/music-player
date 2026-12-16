import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import '../../audio/audio_providers.dart';
import '../../core/color/palette_extractor.dart';
import '../../core/theme/oled_tokens.dart';
import '../../core/utils/track_normalization.dart';
import '../../core/widgets/smoked_glass_container.dart';
import '../../data/models/track.dart';
import '../../widgets/track_artwork.dart';
import '../lyrics/easter_eggs_registry.dart';
import '../lyrics/lyric_style_picker.dart';
import '../lyrics/lyric_viewport.dart';
import '../player/desktop_progress_bar.dart';
import '../visualizer/living_cover/living_cover_backdrop_prefs.dart';
import '../visualizer/living_cover/living_cover_view.dart';

/// Launches true fullscreen OLED Cinema Mode cleanly without interrupting
/// ongoing playback.
Future<void> showCinemaModeScreen(
  BuildContext context, {
  bool initialLandscape = false,
  bool popOnPortraitReturn = false,
}) {
  return Navigator.of(context, rootNavigator: true).push<void>(
    PageRouteBuilder<void>(
      opaque: true,
      transitionDuration: const Duration(milliseconds: 260),
      reverseTransitionDuration: const Duration(milliseconds: 220),
      pageBuilder: (_, _, _) => CinemaModeScreen(
        initialLandscape: initialLandscape,
        popOnPortraitReturn: popOnPortraitReturn,
      ),
      transitionsBuilder: (_, animation, _, child) {
        return FadeTransition(
          opacity: CurvedAnimation(
            parent: animation,
            curve: Curves.easeOutCubic,
          ),
          child: child,
        );
      },
    ),
  );
}

/// True edge-to-edge Pitch `#000000` OLED Cinema Mode supporting Portrait Lyrics,
/// Landscape Desk Mode, Smart Wakelock, burn-in micro-drift, blind gestures,
/// auto-hiding HUD, and integrated AURØ Edge Lighting.
class CinemaModeScreen extends ConsumerStatefulWidget {
  const CinemaModeScreen({
    super.key,
    this.initialLandscape = false,
    this.popOnPortraitReturn = false,
    this.manageSystemUi = true,
    this.frameOverride,
  });

  final bool initialLandscape;
  final bool popOnPortraitReturn;
  final bool manageSystemUi;
  final LyricFrameState? frameOverride;

  @override
  ConsumerState<CinemaModeScreen> createState() => _CinemaModeScreenState();
}

class _CinemaModeScreenState extends ConsumerState<CinemaModeScreen> {
  static const Duration _hudAutoHideDelay = Duration(milliseconds: 3500);

  bool _hudVisible = false;
  bool _sheetOpen = false;
  bool _orientationLocked = false;
  bool _isManualLandscape = false;
  Orientation? _lastMqOrientation;
  bool _poppingBackToPlayer = false;

  Timer? _hudHideTimer;
  Timer? _wakelockPauseTimer;
  Timer? _burnInDriftTimer;
  Offset _burnInOffset = Offset.zero;
  bool _lastPlayingForWakelock = false;

  @override
  void initState() {
    super.initState();
    _isManualLandscape = widget.initialLandscape;
    if (widget.manageSystemUi) {
      unawaited(_enterImmersiveSystemUi(initialLandscape: widget.initialLandscape));
    }
    _startBurnInDriftTimer();
  }

  @override
  void dispose() {
    _hudHideTimer?.cancel();
    _wakelockPauseTimer?.cancel();
    _burnInDriftTimer?.cancel();
    if (widget.manageSystemUi) {
      unawaited(_restoreDefaultSystemUi());
    }
    unawaited(_setWakelock(false));
    super.dispose();
  }

  Future<void> _enterImmersiveSystemUi({bool initialLandscape = false}) async {
    try {
      await SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
      await SystemChrome.setPreferredOrientations(
        initialLandscape
            ? const [
                DeviceOrientation.landscapeLeft,
                DeviceOrientation.landscapeRight,
                DeviceOrientation.portraitUp,
              ]
            : const [
                DeviceOrientation.portraitUp,
                DeviceOrientation.landscapeLeft,
                DeviceOrientation.landscapeRight,
              ],
      );
    } catch (_) {}
  }

  Future<void> _restoreDefaultSystemUi() async {
    try {
      await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
      await SystemChrome.setPreferredOrientations(const [
        DeviceOrientation.portraitUp,
        DeviceOrientation.landscapeLeft,
        DeviceOrientation.landscapeRight,
      ]);
    } catch (_) {}
  }

  Future<void> _setWakelock(bool enable) async {
    try {
      await WakelockPlus.toggle(enable: enable);
    } catch (_) {}
  }

  void _syncWakelock(bool isPlaying) {
    if (isPlaying == _lastPlayingForWakelock) return;
    _lastPlayingForWakelock = isPlaying;
    _wakelockPauseTimer?.cancel();
    if (isPlaying) {
      unawaited(_setWakelock(true));
    } else {
      _wakelockPauseTimer = Timer(const Duration(seconds: 60), () {
        if (mounted && !_lastPlayingForWakelock) {
          unawaited(_setWakelock(false));
        }
      });
    }
  }

  void _startBurnInDriftTimer() {
    _burnInDriftTimer = Timer.periodic(const Duration(minutes: 3), (t) {
      if (!mounted) return;
      final step = t.tick % 4;
      setState(() {
        _burnInOffset = switch (step) {
          0 => const Offset(1.0, 0.5),
          1 => const Offset(-1.5, 1.0),
          2 => const Offset(1.5, -1.0),
          _ => Offset.zero,
        };
      });
    });
  }

  void _toggleHud() {
    HapticFeedback.selectionClick();
    if (_hudVisible) {
      _hudHideTimer?.cancel();
      setState(() => _hudVisible = false);
    } else {
      setState(() => _hudVisible = true);
      _scheduleHudAutoHide();
    }
  }

  void _scheduleHudAutoHide() {
    _hudHideTimer?.cancel();
    _hudHideTimer = Timer(_hudAutoHideDelay, () {
      if (mounted && !_sheetOpen) {
        setState(() => _hudVisible = false);
      }
    });
  }

  Future<void> _toggleOrientation() async {
    HapticFeedback.selectionClick();
    final currentLandscape =
        MediaQuery.orientationOf(context) == Orientation.landscape ||
        _isManualLandscape;
    final nextLandscape = !currentLandscape;
    setState(() {
      _orientationLocked = true;
      _isManualLandscape = nextLandscape;
    });
    _scheduleHudAutoHide();
    if (widget.manageSystemUi) {
      try {
        await SystemChrome.setPreferredOrientations(
          nextLandscape
              ? const [
                  DeviceOrientation.landscapeLeft,
                  DeviceOrientation.landscapeRight,
                ]
              : const [DeviceOrientation.portraitUp],
        );
      } catch (_) {}
    }
  }

  void _exitCinema() {
    HapticFeedback.mediumImpact();
    if (mounted) {
      Navigator.of(context).pop();
    }
  }

  Future<void> _openMinimalOptionsSheet() async {
    _hudHideTimer?.cancel();
    setState(() => _sheetOpen = true);
    await showModalBottomSheet<void>(
      context: context,
      useRootNavigator: true,
      backgroundColor: Colors.transparent,
      barrierColor: Colors.black.withValues(alpha: 0.42),
      builder: (_) => _CinemaMinimalOptionsSheet(
        onOpenStylePicker: () {
          Navigator.of(context).pop();
          unawaited(showLyricStylePicker(context));
        },
      ),
    );
    if (!mounted) return;
    setState(() => _sheetOpen = false);
    if (_hudVisible) {
      _scheduleHudAutoHide();
    }
  }

  @override
  Widget build(BuildContext context) {
    final track = ref.watch(currentTrackProvider.select((v) => v.valueOrNull));
    final isPlaying = ref.watch(
      playbackStateProvider.select((v) => v.valueOrNull?.playing ?? false),
    );
    _syncWakelock(isPlaying);

    final prefs = ref.watch(lyricStyleControllerProvider);
    final mqOrientation = MediaQuery.orientationOf(context);
    final prevOrientation = _lastMqOrientation;
    _lastMqOrientation = mqOrientation;

    if (widget.popOnPortraitReturn &&
        !_orientationLocked &&
        !_poppingBackToPlayer &&
        prevOrientation == Orientation.landscape &&
        mqOrientation == Orientation.portrait) {
      _poppingBackToPlayer = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          Navigator.of(context).pop();
        }
      });
    }

    final isLandscape = _orientationLocked
        ? _isManualLandscape
        : (mqOrientation == Orientation.landscape || _isManualLandscape);

    final palette =
        ref.watch(currentExtractedPaletteProvider).valueOrNull ??
        ExtractedPalette.monochrome;
    final egg = EasterEggsRegistry.matchTrack(
      title: track?.title,
      artist: track?.artist,
      album: track?.album,
    );
    final accentColor = egg?.accentColor ?? palette.accent;
    final secondaryColor = egg?.secondaryColor ?? palette.secondary;

    final upgradedArtworkUrl = track == null
        ? null
        : (ref.watch(upgradedTrackArtworkProvider(track)).valueOrNull ??
              ref.read(artworkUpgradeServiceProvider).getCachedUpgradedUrl(track) ??
              track.artworkUrl);

    final resolvedStyle = ref
        .read(lyricStyleControllerProvider.notifier)
        .resolveStyleForTrack(track);
    final cinemaBackdrop = ref.watch(cinemaBackdropModeProvider);
    final useLivingCover = cinemaBackdrop == CinemaBackdropMode.livingCover;

    return Scaffold(
      backgroundColor: OledTokens.oledBlack,
      body: Stack(
        children: [
          // 0. Living Cover (Portrait feathered / Landscape cover) or Pure #000000 OLED
          Positioned.fill(
            child: AnimatedSwitcher(
              duration: const Duration(milliseconds: 600),
              switchInCurve: Curves.easeInOutCubic,
              switchOutCurve: Curves.easeInOutCubic,
              child: useLivingCover
                  ? const LivingCoverView(key: ValueKey('cinema_living_cover'))
                  : const ColoredBox(
                      key: ValueKey('cinema_pure_oled'),
                      color: OledTokens.oledBlack,
                    ),
            ),
          ),

          // 1. Blind Gestures + Lyric / Desk Stage
          Positioned.fill(
            child: GestureDetector(
              key: const Key('cinema_stage_tap_area'),
              behavior: HitTestBehavior.opaque,
              onTap: _toggleHud,
              onDoubleTap: () {
                HapticFeedback.lightImpact();
                final handler = ref.read(audioHandlerProvider);
                unawaited(isPlaying ? handler.pause() : handler.play());
              },
              onHorizontalDragEnd: (details) {
                final v = details.primaryVelocity ?? 0;
                if (v < -240) {
                  HapticFeedback.lightImpact();
                  unawaited(ref.read(audioHandlerProvider).skipToNext());
                } else if (v > 240) {
                  HapticFeedback.lightImpact();
                  unawaited(ref.read(audioHandlerProvider).skipToPrevious());
                }
              },
              onVerticalDragEnd: (details) {
                final v = details.primaryVelocity ?? 0;
                if (v > 320) {
                  _exitCinema();
                }
              },
              child: isLandscape
                  ? _LandscapeDeskStage(
                      track: track,
                      artworkUrl: upgradedArtworkUrl,
                      accentColor: accentColor,
                      secondaryColor: secondaryColor,
                      showClock: prefs.showDeskClock,
                      burnInOffset: _burnInOffset,
                      frameOverride: widget.frameOverride,
                    )
                  : LyricViewportStage(
                      frameOverride: widget.frameOverride,
                      onSeek: (target) =>
                          unawaited(ref.read(audioHandlerProvider).seek(target)),
                    ),
            ),
          ),

          // 2. Auto-hiding Smoked Glass HUD (zero idle clutter)
          if (_hudVisible)
            Positioned.fill(
              child: SafeArea(
                child: Transform.translate(
                  offset: _burnInOffset,
                  child: Column(
                    children: [
                      // Top Bar: Style Pill, Rotate, Options, Exit
                      Padding(
                        padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
                        child: Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            Flexible(
                              child: SmokedGlassContainer(
                                borderRadius: BorderRadius.circular(
                                  OledTokens.radiusPill,
                                ),
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 12,
                                  vertical: 8,
                                ),
                                child: GestureDetector(
                                  key: const Key('cinema_style_pill'),
                                  onTap: () {
                                    _hudHideTimer?.cancel();
                                    unawaited(showLyricStylePicker(context));
                                  },
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      const Icon(
                                        Icons.auto_awesome_rounded,
                                        size: 15,
                                        color: Colors.white,
                                      ),
                                      const SizedBox(width: 6),
                                      Flexible(
                                        child: Text(
                                          resolvedStyle.displayName,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: OledTokens.microLabel.copyWith(
                                            color: Colors.white,
                                            fontWeight: FontWeight.w600,
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                            const SizedBox(width: 8),
                            SmokedGlassContainer(
                              borderRadius: BorderRadius.circular(
                                OledTokens.radiusPill,
                              ),
                              padding: const EdgeInsets.all(4),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  IconButton(
                                    key: const Key('cinema_rotate_button'),
                                    tooltip: isLandscape
                                        ? 'Portrait'
                                        : 'Landscape',
                                    onPressed: _toggleOrientation,
                                    icon: const Icon(
                                      Icons.screen_rotation_rounded,
                                      size: 19,
                                      color: Colors.white,
                                    ),
                                  ),
                                  IconButton(
                                    key: const Key('cinema_options_button'),
                                    tooltip: 'Options',
                                    onPressed: _openMinimalOptionsSheet,
                                    icon: const Icon(
                                      Icons.more_vert_rounded,
                                      size: 20,
                                      color: Colors.white,
                                    ),
                                  ),
                                  IconButton(
                                    key: const Key('cinema_exit_button'),
                                    tooltip: 'Exit Cinema',
                                    onPressed: _exitCinema,
                                    icon: const Icon(
                                      Icons.close_rounded,
                                      size: 20,
                                      color: Colors.white,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                      const Spacer(),
                      // Bottom Slim Smoked Glass Transport + Seek Bar
                      Padding(
                        padding: const EdgeInsets.fromLTRB(18, 0, 18, 14),
                        child: SmokedGlassContainer(
                          borderRadius: BorderRadius.circular(20),
                          padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              _CinemaSeekBarHost(
                                fallbackDurationMs: track?.durationMs ?? 0,
                                isPlaying: isPlaying,
                                accentColor: accentColor,
                              ),
                              const SizedBox(height: 6),
                              Row(
                                mainAxisAlignment: MainAxisAlignment.center,
                                children: [
                                  IconButton(
                                    onPressed: () {
                                      HapticFeedback.lightImpact();
                                      _scheduleHudAutoHide();
                                      unawaited(
                                        ref
                                            .read(audioHandlerProvider)
                                            .skipToPrevious(),
                                      );
                                    },
                                    icon: const Icon(
                                      Icons.skip_previous_rounded,
                                      color: Colors.white,
                                      size: 28,
                                    ),
                                  ),
                                  const SizedBox(width: 18),
                                  Material(
                                    color: Colors.white,
                                    shape: const CircleBorder(),
                                    clipBehavior: Clip.antiAlias,
                                    child: InkWell(
                                      onTap: () {
                                        HapticFeedback.lightImpact();
                                        _scheduleHudAutoHide();
                                        final h = ref.read(audioHandlerProvider);
                                        unawaited(
                                          isPlaying ? h.pause() : h.play(),
                                        );
                                      },
                                      child: SizedBox(
                                        width: 44,
                                        height: 44,
                                        child: Icon(
                                          isPlaying
                                              ? Icons.pause_rounded
                                              : Icons.play_arrow_rounded,
                                          color: OledTokens.oledBlack,
                                          size: 26,
                                        ),
                                      ),
                                    ),
                                  ),
                                  const SizedBox(width: 18),
                                  IconButton(
                                    onPressed: () {
                                      HapticFeedback.lightImpact();
                                      _scheduleHudAutoHide();
                                      unawaited(
                                        ref
                                            .read(audioHandlerProvider)
                                            .skipToNext(),
                                      );
                                    },
                                    icon: const Icon(
                                      Icons.skip_next_rounded,
                                      color: Colors.white,
                                      size: 28,
                                    ),
                                  ),
                                ],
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
}

class _LandscapeDeskStage extends StatelessWidget {
  const _LandscapeDeskStage({
    required this.track,
    required this.artworkUrl,
    required this.accentColor,
    required this.secondaryColor,
    required this.showClock,
    required this.burnInOffset,
    this.frameOverride,
  });

  final Track? track;
  final String? artworkUrl;
  final Color accentColor;
  final Color secondaryColor;
  final bool showClock;
  final Offset burnInOffset;
  final LyricFrameState? frameOverride;

  @override
  Widget build(BuildContext context) {
    final screenH = MediaQuery.sizeOf(context).height;
    final artSize = math.min(screenH * 0.48, 220.0).clamp(120.0, 220.0);
    final now = DateTime.now();
    final hh = now.hour.toString().padLeft(2, '0');
    final mm = now.minute.toString().padLeft(2, '0');

    return Row(
      key: const Key('cinema_landscape_desk'),
      children: [
        // Left Column (~38%): Glowing Album Art + Track + Optional Desk Clock
        Expanded(
          flex: 38,
          child: SafeArea(
            right: false,
            child: Transform.translate(
              offset: burnInOffset,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 16),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    if (showClock) ...[
                      Text(
                        '$hh:$mm',
                        key: const Key('cinema_desk_clock'),
                        style: const TextStyle(
                          fontSize: 22,
                          fontWeight: FontWeight.w700,
                          color: Colors.white54,
                          fontFeatures: [FontFeature.tabularFigures()],
                        ),
                      ),
                      const SizedBox(height: 12),
                    ],
                    Container(
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(18),
                        boxShadow: [
                          BoxShadow(
                            color: accentColor.withValues(alpha: 0.24),
                            blurRadius: 34,
                            spreadRadius: 2,
                          ),
                          BoxShadow(
                            color: secondaryColor.withValues(alpha: 0.14),
                            blurRadius: 42,
                          ),
                        ],
                      ),
                      child: TopLitHairlineBorder(
                        borderRadius: BorderRadius.circular(16),
                        child: TrackArtwork(
                          artworkUrl: artworkUrl,
                          fallbackUrl: track == null
                              ? null
                              : fallbackYouTubeArtworkUrl(track!),
                          size: artSize,
                          radius: 16,
                          memCacheWidth: 1080,
                        ),
                      ),
                    ),
                    const SizedBox(height: 14),
                    Text(
                      track?.title ?? 'Not playing',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      textAlign: TextAlign.center,
                      style: OledTokens.sectionHeader.copyWith(
                        fontSize: 18,
                        color: Colors.white,
                      ),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      track?.artist ?? '',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      textAlign: TextAlign.center,
                      style: OledTokens.trackSubtitle.copyWith(
                        color: OledTokens.textSecondary,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),

        // Right Column (~62%): 16-Style Animated Lyrics Stage
        Expanded(
          flex: 62,
          child: SafeArea(
            left: false,
            child: LyricViewportStage(
              isLandscapeDesk: true,
              frameOverride: frameOverride,
            ),
          ),
        ),
      ],
    );
  }
}

class _CinemaSeekBarHost extends ConsumerWidget {
  const _CinemaSeekBarHost({
    required this.fallbackDurationMs,
    required this.isPlaying,
    required this.accentColor,
  });

  final int fallbackDurationMs;
  final bool isPlaying;
  final Color accentColor;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final position =
        ref.watch(positionStreamProvider).valueOrNull ?? Duration.zero;
    final duration =
        ref.watch(durationStreamProvider).valueOrNull ??
        Duration(milliseconds: fallbackDurationMs);

    return DesktopProgressBar(
      position: position,
      duration: duration,
      isPlaying: isPlaying,
      compact: true,
      showTimeLabels: true,
      accentColor: accentColor,
      onSeek: (target) => unawaited(ref.read(audioHandlerProvider).seek(target)),
    );
  }
}

class _CinemaMinimalOptionsSheet extends ConsumerWidget {
  const _CinemaMinimalOptionsSheet({
    required this.onOpenStylePicker,
  });

  final VoidCallback onOpenStylePicker;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final track = ref.watch(currentTrackProvider.select((v) => v.valueOrNull));
    final prefs = ref.watch(lyricStyleControllerProvider);
    final styleCtrl = ref.read(lyricStyleControllerProvider.notifier);
    final cinemaBg = ref.watch(cinemaBackdropModeProvider);
    final cinemaBgCtrl = ref.read(cinemaBackdropModeProvider.notifier);

    final activeStyle = styleCtrl.resolveStyleForTrack(track);

    return Padding(
      padding: const EdgeInsets.fromLTRB(10, 0, 10, 10),
      child: SmokedGlassContainer(
        borderRadius: BorderRadius.circular(24),
        tintColor: const Color(0xEB111113),
        padding: EdgeInsets.zero,
        child: SafeArea(
          top: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 18),
            child: Material(
              type: MaterialType.transparency,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Center(
                    child: Container(
                      width: 36,
                      height: 4,
                      margin: const EdgeInsets.only(bottom: 12),
                      decoration: BoxDecoration(
                        color: Colors.white.withValues(alpha: 0.16),
                        borderRadius: BorderRadius.circular(
                          OledTokens.radiusPill,
                        ),
                      ),
                    ),
                  ),
                  ListTile(
                    key: const Key('cinema_option_lyric_style'),
                    contentPadding: EdgeInsets.zero,
                    leading: const Icon(
                      Icons.auto_awesome_rounded,
                      color: Colors.white,
                    ),
                    title: const Text(
                      'Lyric Style',
                      style: OledTokens.trackTitle,
                    ),
                    subtitle: Text(
                      '${activeStyle.displayName} · ${prefs.selectionMode.label}',
                      style: OledTokens.trackSubtitle,
                    ),
                    trailing: const Icon(
                      Icons.chevron_right_rounded,
                      color: OledTokens.textSecondary,
                    ),
                    onTap: onOpenStylePicker,
                  ),
                  Divider(color: Colors.white.withValues(alpha: 0.08), height: 1),
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      const Expanded(
                        child: Text(
                          'Background',
                          style: OledTokens.trackTitle,
                        ),
                      ),
                      Wrap(
                        spacing: 6,
                        children: CinemaBackdropMode.values.map((mode) {
                          final selected = cinemaBg == mode;
                          return ChoiceChip(
                            key: Key('cinema_bg_${mode.storageId}'),
                            label: Text(mode.label),
                            selected: selected,
                            onSelected: (_) {
                              HapticFeedback.selectionClick();
                              unawaited(cinemaBgCtrl.setMode(mode));
                            },
                            selectedColor: Colors.white,
                            backgroundColor: Colors.white.withValues(alpha: 0.07),
                            labelStyle: TextStyle(
                              fontSize: 12,
                              fontWeight:
                                  selected ? FontWeight.w700 : FontWeight.w500,
                              color: selected
                                  ? OledTokens.oledBlack
                                  : Colors.white,
                            ),
                            showCheckmark: false,
                          );
                        }).toList(),
                      ),
                    ],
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
