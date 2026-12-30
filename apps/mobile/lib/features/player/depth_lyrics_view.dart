import 'dart:async';
import 'dart:math' as math;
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
        (hasScope
            ? ref.watch(
                positionStreamProvider.select(
                  (v) => v.valueOrNull?.inMilliseconds ?? 0,
                ),
              )
            : 0);
    final Map<String, int> offsetOverrides = hasScope
        ? ref.watch(lyricsOffsetControllerProvider)
        : const <String, int>{};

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

            final effectiveOffsetMs =
                offsetOverrides[doc.trackId] ?? doc.offsetMs;
            final effectivePosMs = math.max(0, posMs + effectiveOffsetMs);

            final activeIdx = resolveActiveLyricIndex(
              doc.lines,
              effectivePosMs,
            );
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

            return Column(
              children: [
                Expanded(
                  child: Stack(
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
                                for (var index = 0;
                                    index < doc.lines.length;
                                    index++)
                                  _buildSyncedLine(
                                    line: doc.lines[index],
                                    index: index,
                                    activeIdx: activeIdx,
                                    effectiveCenter: effectiveCenter,
                                    fontFamily: resolvedFontFamily,
                                    effectiveOffsetMs: effectiveOffsetMs,
                                    effectivePosMs: effectivePosMs,
                                  ),
                              ],
                            ),
                          ),
                        ),
                      ),
                      if (_manualScrollLocked)
                        Positioned(
                          right: 20,
                          bottom: 14,
                          child: GestureDetector(
                            key: const Key('lyrics_sync_pill'),
                            onTap: () {
                              HapticFeedback.selectionClick();
                              _resync(activeIdx >= 0 ? activeIdx : 0);
                            },
                            child: SmokedGlassContainer(
                              borderRadius: const BorderRadius.all(
                                Radius.circular(999),
                              ),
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
                  ),
                ),
                LyricsFooterBar(
                  doc: doc,
                  offsetMs: effectiveOffsetMs,
                  fontFamily: resolvedFontFamily,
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
          return Column(
            children: [
              Expanded(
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
                ),
              ),
              LyricsFooterBar(
                doc: doc,
                offsetMs: offsetOverrides[doc.trackId] ?? doc.offsetMs,
                fontFamily: resolvedFontFamily,
              ),
            ],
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
    int effectiveOffsetMs = 0,
    int effectivePosMs = 0,
  }) {
    final lineKey = _lineKeys.putIfAbsent(index, () => GlobalKey());
    final depth = computeLyricDepthStyle(
      index: index,
      activeIndex: effectiveCenter,
    );
    final isActive = index == activeIdx;
    final isRightAligned = line.alignment == LyricAlignment.end;
    final textAlign = isRightAligned ? TextAlign.right : TextAlign.left;
    final scaleAlignment =
        isRightAligned ? Alignment.centerRight : Alignment.centerLeft;

    final baseStyle = TextStyle(
      fontFamily: fontFamily,
      fontSize: isActive ? 26 : 22,
      fontWeight: isActive ? FontWeight.w800 : FontWeight.w600,
      height: 1.38,
      letterSpacing: -0.35,
      color: Colors.white.withValues(alpha: depth.opacity),
    );

    Widget contentWidget;
    if (line.isGap) {
      final spanMs = line.endMs > line.startMs ? line.endMs - line.startMs : 4000;
      final rawProgress = isActive
          ? ((effectivePosMs - line.startMs) / spanMs).clamp(0.0, 1.0)
          : (index < activeIdx ? 1.0 : 0.0);
      contentWidget = Row(
        mainAxisSize: MainAxisSize.min,
        mainAxisAlignment:
            isRightAligned ? MainAxisAlignment.end : MainAxisAlignment.start,
        children: List<Widget>.generate(3, (dotIndex) {
          final threshold = (dotIndex + 1) / 3.0;
          final dotFill = isActive
              ? ((rawProgress - dotIndex / 3.0) * 3.0).clamp(0.0, 1.0)
              : (rawProgress >= threshold ? 0.55 : 0.22);
          final alpha = (depth.opacity * (0.28 + dotFill * 0.72)).clamp(
            0.12,
            1.0,
          );
          return Container(
            width: isActive ? 9 : 7,
            height: isActive ? 9 : 7,
            margin: EdgeInsets.only(right: dotIndex < 2 ? 8 : 0),
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: Colors.white.withValues(alpha: alpha),
            ),
          );
        }),
      );
    } else if (isActive && line.words.isNotEmpty) {
      final spans = <InlineSpan>[];
      for (var wIdx = 0; wIdx < line.words.length; wIdx++) {
        final word = line.words[wIdx];
        if (word.syllables.isNotEmpty) {
          final len = word.text.length;
          var cursor = 0;
          for (final syl in word.syllables) {
            final start = syl.charStart.clamp(0, len);
            final end = syl.charEnd.clamp(start, len);
            if (start > cursor) {
              final gapText = word.text.substring(cursor, start);
              spans.add(
                TextSpan(
                  text: gapText,
                  style: baseStyle.copyWith(
                    color: Colors.white.withValues(
                      alpha: effectivePosMs >= word.startMs ? depth.opacity : 0.42,
                    ),
                  ),
                ),
              );
            }
            if (end > start) {
              final sylLit = effectivePosMs >= syl.startMs;
              spans.add(
                TextSpan(
                  text: word.text.substring(start, end),
                  style: baseStyle.copyWith(
                    color: Colors.white.withValues(
                      alpha: sylLit ? depth.opacity : 0.42,
                    ),
                  ),
                ),
              );
            }
            cursor = math.max(cursor, end);
          }
          if (cursor < len) {
            spans.add(
              TextSpan(
                text: word.text.substring(cursor),
                style: baseStyle.copyWith(
                  color: Colors.white.withValues(
                    alpha: effectivePosMs >= word.endMs ? depth.opacity : 0.42,
                  ),
                ),
              ),
            );
          }
        } else {
          final lit = effectivePosMs >= word.startMs;
          spans.add(
            TextSpan(
              text: word.text,
              style: baseStyle.copyWith(
                color: Colors.white.withValues(
                  alpha: lit ? depth.opacity : 0.42,
                ),
              ),
            ),
          );
        }
        if (wIdx < line.words.length - 1) {
          spans.add(TextSpan(text: ' ', style: baseStyle));
        }
      }
      contentWidget = Text.rich(
        TextSpan(children: spans),
        textAlign: textAlign,
      );
    } else {
      contentWidget = AnimatedDefaultTextStyle(
        duration: const Duration(milliseconds: 220),
        curve: Curves.easeOutCubic,
        style: baseStyle,
        child: Text(line.text, textAlign: textAlign),
      );
    }

    final bgLine = line.backgroundLine;
    Widget lineColumn = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment:
          isRightAligned ? CrossAxisAlignment.end : CrossAxisAlignment.start,
      children: [
        contentWidget,
        if (bgLine != null && bgLine.text.trim().isNotEmpty) ...[
          const SizedBox(height: 4),
          Text(
            bgLine.text,
            textAlign: textAlign,
            style: TextStyle(
              fontFamily: fontFamily,
              fontSize: isActive ? 16 : 14,
              fontWeight: FontWeight.w500,
              height: 1.32,
              color: Colors.white.withValues(
                alpha: (depth.opacity * 0.62).clamp(0.10, 0.72),
              ),
            ),
          ),
        ],
      ],
    );

    if (depth.blurSigma > 0.05) {
      lineColumn = ImageFiltered(
        imageFilter: ImageFilter.blur(
          sigmaX: depth.blurSigma,
          sigmaY: depth.blurSigma,
        ),
        child: lineColumn,
      );
    }

    return RepaintBoundary(
      key: lineKey,
      child: InkWell(
        onTap: () {
          HapticFeedback.selectionClick();
          widget.onSeek(
            Duration(milliseconds: math.max(0, line.startMs - effectiveOffsetMs)),
          );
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
            alignment: scaleAlignment,
            scale: depth.scale,
            child: lineColumn,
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

/// Compact static dark-glass footer showing muted attribution and
/// `-0.5s / 0.0s / +0.5s` timing nudge controls persisted per track.
class LyricsFooterBar extends ConsumerWidget {
  const LyricsFooterBar({
    super.key,
    required this.doc,
    required this.offsetMs,
    this.fontFamily,
  });

  static const MethodChannel _linksChannel = MethodChannel(
    'com.melo.mobile/links',
  );

  final LyricsDocument doc;
  final int offsetMs;
  final String? fontFamily;

  Future<void> _openSourceUrl(BuildContext context, String rawUrl) async {
    var opened = false;
    try {
      opened =
          await _linksChannel.invokeMethod<bool>('openUrl', {'url': rawUrl}) ??
          false;
    } catch (_) {
      opened = false;
    }
    if (!opened) {
      await Clipboard.setData(ClipboardData(text: rawUrl));
      if (context.mounted) {
        ScaffoldMessenger.maybeOf(context)
          ?..hideCurrentSnackBar()
          ..showSnackBar(
            const SnackBar(
              content: Text('Source link copied to clipboard'),
              duration: Duration(seconds: 2),
            ),
          );
      }
    }
  }

  String _formatOffsetLabel(int ms) {
    if (ms == 0) return '0.0s';
    final sec = ms / 1000.0;
    final sign = sec > 0 ? '+' : '';
    return '$sign${sec.toStringAsFixed(1)}s';
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final attribution = doc.attributionLabel;
    final hasAttribution = attribution != null && attribution.isNotEmpty;
    final hasUrl = doc.sourceUrl != null && doc.sourceUrl!.trim().isNotEmpty;
    final showOffset = doc.hasSyncedLyrics && doc.lines.isNotEmpty;
    if (!hasAttribution && !showOffset) {
      return const SizedBox.shrink();
    }

    final hasScope =
        context.findAncestorWidgetOfExactType<UncontrolledProviderScope>() !=
        null;

    return Padding(
      key: const Key('lyrics_footer_bar'),
      padding: const EdgeInsets.fromLTRB(18, 4, 18, 6),
      child: Row(
        children: [
          if (hasAttribution)
            Expanded(
              child: GestureDetector(
                key: const Key('lyrics_source_attribution'),
                onTap: hasUrl
                    ? () {
                        HapticFeedback.selectionClick();
                        unawaited(_openSourceUrl(context, doc.sourceUrl!));
                      }
                    : null,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Flexible(
                      child: Text(
                        'Source: $attribution',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontFamily: fontFamily,
                          fontSize: 11,
                          color: Colors.white.withValues(alpha: 0.45),
                          decoration: hasUrl ? TextDecoration.underline : null,
                          decorationColor: Colors.white.withValues(alpha: 0.28),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            )
          else
            const Spacer(),
          if (showOffset && hasScope) ...[
            const SizedBox(width: 8),
            Container(
              key: const Key('lyrics_offset_pill'),
              decoration: BoxDecoration(
                color: const Color(0xFF18181B),
                borderRadius: BorderRadius.circular(999),
                border: Border.all(
                  color: offsetMs != 0
                      ? const Color(0xFFFBBF24).withValues(alpha: 0.45)
                      : Colors.white.withValues(alpha: 0.10),
                ),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  _OffsetTapChip(
                    key: const Key('lyrics_offset_minus_button'),
                    label: '-0.5s',
                    fontFamily: fontFamily,
                    onTap: () {
                      HapticFeedback.selectionClick();
                      unawaited(
                        ref
                            .read(lyricsOffsetControllerProvider.notifier)
                            .nudge(doc, -500),
                      );
                    },
                  ),
                  _OffsetTapChip(
                    key: const Key('lyrics_offset_reset_button'),
                    label: _formatOffsetLabel(offsetMs),
                    fontFamily: fontFamily,
                    highlight: offsetMs != 0,
                    onTap: () {
                      HapticFeedback.selectionClick();
                      unawaited(
                        ref
                            .read(lyricsOffsetControllerProvider.notifier)
                            .reset(doc),
                      );
                    },
                  ),
                  _OffsetTapChip(
                    key: const Key('lyrics_offset_plus_button'),
                    label: '+0.5s',
                    fontFamily: fontFamily,
                    onTap: () {
                      HapticFeedback.selectionClick();
                      unawaited(
                        ref
                            .read(lyricsOffsetControllerProvider.notifier)
                            .nudge(doc, 500),
                      );
                    },
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _OffsetTapChip extends StatelessWidget {
  const _OffsetTapChip({
    super.key,
    required this.label,
    required this.onTap,
    this.fontFamily,
    this.highlight = false,
  });

  final String label;
  final VoidCallback onTap;
  final String? fontFamily;
  final bool highlight;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(999),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
        child: Text(
          label,
          style: TextStyle(
            fontFamily: fontFamily,
            fontSize: 10.5,
            fontWeight: highlight ? FontWeight.w700 : FontWeight.w600,
            color: highlight
                ? const Color(0xFFFBBF24)
                : Colors.white.withValues(alpha: 0.72),
          ),
        ),
      ),
    );
  }
}
