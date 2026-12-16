import 'dart:async';
import 'dart:ui' show ImageFilter;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../audio/audio_providers.dart';
import '../../core/theme/oled_tokens.dart';
import '../../core/widgets/smoked_glass_container.dart';
import '../../data/models/lyric_models.dart';

/// Computes opacity and distance blur sigma for a lyric line based on distance
/// from the currently highlighted index (Desktop 3D depth styling).
({double scale, double opacity, double blurSigma}) computeLyricDepthStyle({
  required int index,
  required int activeIndex,
}) {
  final distance = (index - activeIndex).abs();
  if (distance == 0) {
    return (scale: 1.05, opacity: 1.0, blurSigma: 0.0);
  }
  if (distance == 1) {
    return (scale: 0.97, opacity: 0.52, blurSigma: 0.55);
  }
  if (distance == 2) {
    return (scale: 0.94, opacity: 0.28, blurSigma: 1.2);
  }
  return (scale: 0.92, opacity: 0.14, blurSigma: 1.8);
}

/// Finds the active lyric line index for playback [positionMs].
int resolveActiveLyricIndex(List<LyricLine> lines, int positionMs) {
  if (lines.isEmpty) return -1;
  var active = -1;
  for (var i = 0; i < lines.length; i++) {
    if (positionMs >= lines[i].startMs) {
      active = i;
    } else {
      break;
    }
  }
  return active;
}

/// Desktop-style 3D depth lyrics view anchored on `#000000` OLED black.
/// Uses a full `SingleChildScrollView` + `Column` so every lyric line's
/// `GlobalKey.currentContext` remains mounted for instant mid-song snaps and
/// 100% reliable **Sync** scrolling back from any scroll offset.
class DepthLyricsView extends ConsumerStatefulWidget {
  const DepthLyricsView({
    super.key,
    required this.onSeek,
    this.lyricsOverride,
    this.positionMsOverride,
  });

  final ValueChanged<Duration> onSeek;
  final AsyncValue<LyricsDocument?>? lyricsOverride;
  final int? positionMsOverride;

  @override
  ConsumerState<DepthLyricsView> createState() => _DepthLyricsViewState();
}

class _DepthLyricsViewState extends ConsumerState<DepthLyricsView> {
  final ScrollController _scrollController = ScrollController();
  final Map<int, GlobalKey> _lineKeys = <int, GlobalKey>{};

  bool _manualScrollLocked = false;
  bool _hasInitialSnapped = false;
  String _activeDocSignature = '';
  int _lastScrolledIdx = -1;
  int _pendingSnapIdx = -1;
  Timer? _autoUnlockTimer;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _pendingSnapIdx >= 0 && !_hasInitialSnapped) {
        _hasInitialSnapped = true;
        _scrollToLine(_pendingSnapIdx, animate: false);
      }
    });
  }

  @override
  void dispose() {
    _autoUnlockTimer?.cancel();
    _scrollController.dispose();
    super.dispose();
  }

  void _scrollToLine(int index, {bool animate = true}) {
    if (index < 0 || !_scrollController.hasClients) return;
    final ctx = _lineKeys[index]?.currentContext;
    if (ctx == null) return;
    Scrollable.ensureVisible(
      ctx,
      alignment: 0.45,
      duration: animate ? const Duration(milliseconds: 340) : Duration.zero,
      curve: Curves.easeOutCubic,
    );
  }

  void _onUserScrollStart() {
    if (!_manualScrollLocked) {
      setState(() => _manualScrollLocked = true);
    }
    _autoUnlockTimer?.cancel();
    _autoUnlockTimer = Timer(const Duration(seconds: 12), () {
      if (mounted && _manualScrollLocked) {
        setState(() => _manualScrollLocked = false);
      }
    });
  }

  void _resync(int targetIdx) {
    _autoUnlockTimer?.cancel();
    setState(() {
      _manualScrollLocked = false;
      _hasInitialSnapped = true;
      _lastScrolledIdx = targetIdx;
    });
    if (targetIdx >= 0) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          _scrollToLine(targetIdx, animate: true);
        }
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final hasScope =
        context.findAncestorWidgetOfExactType<UncontrolledProviderScope>() !=
        null;
    final String? resolvedFontFamily = hasScope
        ? ref.watch(appFontControllerProvider).themeFontFamily
        : Theme.of(context).textTheme.bodyMedium?.fontFamily;
    final AsyncValue<LyricsDocument?> lyricsAsync =
        widget.lyricsOverride ?? ref.watch(currentLyricsProvider);
    final int posMs =
        widget.positionMsOverride ??
        ref.watch(
          positionStreamProvider.select((v) => v.valueOrNull?.inMilliseconds ?? 0),
        );

    return Material(
      color: OledTokens.oledBlack,
      child: lyricsAsync.when(
        loading: () => const Center(
          child: CircularProgressIndicator(
            strokeWidth: 2,
            color: Colors.white,
          ),
        ),
        error: (_, _) => _LyricsEmptyMessage(
          text: 'Lyrics unavailable right now',
          fontFamily: resolvedFontFamily,
        ),
        data: (doc) {
          if (doc == null) {
            return _LyricsEmptyMessage(
              text: 'No lyrics available for this song',
              fontFamily: resolvedFontFamily,
            );
          }
          if (doc.isInstrumental) {
            return _LyricsEmptyMessage(
              text: 'Instrumental',
              fontFamily: resolvedFontFamily,
            );
          }
          if (doc.hasSyncedLyrics && doc.lines.isNotEmpty) {
            final docSig = '${doc.trackId}::${doc.lines.length}';
            if (docSig != _activeDocSignature) {
              _activeDocSignature = docSig;
              _hasInitialSnapped = false;
              _lastScrolledIdx = -1;
              _manualScrollLocked = false;
              _lineKeys.clear();
            }

            final activeIdx = resolveActiveLyricIndex(doc.lines, posMs);
            _pendingSnapIdx = activeIdx;

            if (!_hasInitialSnapped && activeIdx >= 0) {
              _hasInitialSnapped = true;
              _lastScrolledIdx = activeIdx;
              WidgetsBinding.instance.addPostFrameCallback((_) {
                if (mounted && !_manualScrollLocked) {
                  _scrollToLine(activeIdx, animate: false);
                }
              });
            } else if (!_manualScrollLocked &&
                activeIdx >= 0 &&
                activeIdx != _lastScrolledIdx) {
              _lastScrolledIdx = activeIdx;
              WidgetsBinding.instance.addPostFrameCallback((_) {
                if (mounted && !_manualScrollLocked) {
                  _scrollToLine(activeIdx, animate: true);
                }
              });
            }

            final effectiveCenter = activeIdx < 0 ? 0 : activeIdx;

            return Stack(
              children: [
                NotificationListener<ScrollNotification>(
                  onNotification: (notification) {
                    if (notification is UserScrollNotification &&
                        notification.direction != ScrollDirection.idle) {
                      _onUserScrollStart();
                    } else if (notification is ScrollStartNotification &&
                        notification.dragDetails != null) {
                      _onUserScrollStart();
                    }
                    return false;
                  },
                  child: ShaderMask(
                    shaderCallback: (bounds) => const LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [
                        Colors.transparent,
                        Colors.white,
                        Colors.white,
                        Colors.transparent,
                      ],
                      stops: [0.0, 0.14, 0.84, 1.0],
                    ).createShader(bounds),
                    blendMode: BlendMode.dstIn,
                    child: SingleChildScrollView(
                      key: const Key('depth_lyrics_scroll_view'),
                      controller: _scrollController,
                      physics: const BouncingScrollPhysics(
                        parent: AlwaysScrollableScrollPhysics(),
                      ),
                      padding: const EdgeInsets.fromLTRB(26, 48, 26, 130),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          for (var index = 0; index < doc.lines.length; index++)
                            _buildSyncedLine(
                              line: doc.lines[index],
                              index: index,
                              activeIdx: activeIdx,
                              effectiveCenter: effectiveCenter,
                              fontFamily: resolvedFontFamily,
                            ),
                        ],
                      ),
                    ),
                  ),
                ),
                if (_manualScrollLocked)
                  Positioned(
                    right: 20,
                    bottom: 18,
                    child: GestureDetector(
                      key: const Key('lyrics_sync_pill'),
                      onTap: () {
                        HapticFeedback.selectionClick();
                        _resync(activeIdx >= 0 ? activeIdx : 0);
                      },
                      child: SmokedGlassContainer(
                        borderRadius: const BorderRadius.all(Radius.circular(999)),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 16,
                          vertical: 9,
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const Icon(
                              Icons.my_location_rounded,
                              size: 15,
                              color: Colors.white,
                            ),
                            const SizedBox(width: 6),
                            Text(
                              'Sync',
                              style: TextStyle(
                                fontFamily: resolvedFontFamily,
                                fontSize: 12,
                                fontWeight: FontWeight.w700,
                                color: Colors.white,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
              ],
            );
          }

          final plain = doc.plainLyrics?.trim() ?? '';
          if (plain.isEmpty) {
            return _LyricsEmptyMessage(
              text: 'No lyrics available for this song',
              fontFamily: resolvedFontFamily,
            );
          }
          final plainLines = plain
              .split('\n')
              .map((s) => s.trim())
              .where((s) => s.isNotEmpty)
              .toList(growable: false);
          return ShaderMask(
            shaderCallback: (bounds) => const LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [
                Colors.transparent,
                Colors.white,
                Colors.white,
                Colors.transparent,
              ],
              stops: [0.0, 0.12, 0.86, 1.0],
            ).createShader(bounds),
            blendMode: BlendMode.dstIn,
            child: SingleChildScrollView(
              physics: const BouncingScrollPhysics(
                parent: AlwaysScrollableScrollPhysics(),
              ),
              padding: const EdgeInsets.fromLTRB(26, 42, 26, 110),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (final text in plainLines)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 12),
                      child: Text(
                        text,
                        style: TextStyle(
                          fontFamily: resolvedFontFamily,
                          fontSize: 21,
                          fontWeight: FontWeight.w600,
                          height: 1.4,
                          color: Colors.white.withValues(alpha: 0.78),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _buildSyncedLine({
    required LyricLine line,
    required int index,
    required int activeIdx,
    required int effectiveCenter,
    required String? fontFamily,
  }) {
    final lineKey = _lineKeys.putIfAbsent(index, () => GlobalKey());
    final depth = computeLyricDepthStyle(
      index: index,
      activeIndex: effectiveCenter,
    );
    final isActive = index == activeIdx;

    Widget textWidget = AnimatedDefaultTextStyle(
      duration: const Duration(milliseconds: 220),
      curve: Curves.easeOutCubic,
      style: TextStyle(
        fontFamily: fontFamily,
        fontSize: isActive ? 26 : 22,
        fontWeight: isActive ? FontWeight.w800 : FontWeight.w600,
        height: 1.38,
        letterSpacing: -0.35,
        color: Colors.white.withValues(alpha: depth.opacity),
      ),
      child: Text(line.text),
    );

    if (depth.blurSigma > 0.05) {
      textWidget = ImageFiltered(
        imageFilter: ImageFilter.blur(
          sigmaX: depth.blurSigma,
          sigmaY: depth.blurSigma,
        ),
        child: textWidget,
      );
    }

    return RepaintBoundary(
      key: lineKey,
      child: InkWell(
        onTap: () {
          HapticFeedback.selectionClick();
          widget.onSeek(Duration(milliseconds: line.startMs));
          _resync(index);
        },
        borderRadius: BorderRadius.circular(12),
        child: Padding(
          padding: const EdgeInsets.symmetric(
            vertical: 15,
            horizontal: 4,
          ),
          child: AnimatedScale(
            duration: const Duration(milliseconds: 220),
            curve: Curves.easeOutCubic,
            alignment: Alignment.centerLeft,
            scale: depth.scale,
            child: textWidget,
          ),
        ),
      ),
    );
  }
}

class _LyricsEmptyMessage extends StatelessWidget {
  const _LyricsEmptyMessage({
    required this.text,
    this.fontFamily,
  });

  final String text;
  final String? fontFamily;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Text(
          text,
          textAlign: TextAlign.center,
          style: OledTokens.trackSubtitle.copyWith(
            fontFamily: fontFamily,
            fontSize: 15,
          ),
        ),
      ),
    );
  }
}
