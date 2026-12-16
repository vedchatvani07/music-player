import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/scheduler.dart';
import 'package:material_ui/material_ui.dart';

import '../emoji_matcher.dart';
import '../lyric_viewport.dart';
import 'lyric_common.dart';

/// Style 13 — HYPERSPACE: Zero-glitch 60/120fps Desktop-parity 3D diagonal word
/// tunnel descending from an upper-right 45-degree vanishing point toward the
/// lower-left foreground exit.
///
/// Key rendering guarantees:
/// - Smooth monotonic `interpolatedPosMs` updated every frame by a single Ticker
///   (softly blends `< 250ms` stream jitter; hard-snaps only on user seeks).
/// - Fixed-resolution [TextPainter] layout cached once per line (zero per-frame
///   font-size changes, eliminating subpixel kerning jitter).
/// - Pure GPU `Matrix4` 3D perspective & transform projection inside a single
///   [RepaintBoundary] and [CustomPainter].
class HyperspaceLyricStyle extends StatefulWidget {
  const HyperspaceLyricStyle({
    super.key,
    required this.frame,
    this.isLandscapeDesk = false,
  });

  final LyricFrameState frame;
  final bool isLandscapeDesk;

  @override
  State<HyperspaceLyricStyle> createState() => _HyperspaceLyricStyleState();
}

class _HyperspaceLyricStyleState extends State<HyperspaceLyricStyle>
    with SingleTickerProviderStateMixin {
  late final Ticker _ticker;
  final ValueNotifier<int> _paintTick = ValueNotifier<int>(0);
  final List<_WarpStreak> _streaks = List<_WarpStreak>.generate(36, (i) {
    return _WarpStreak(
      u: ((i * 37) % 100) / 100.0 - 0.5,
      v: ((i * 53) % 100) / 100.0 - 0.5,
      progress: (i * 0.13) % 1.0,
      speed: 0.36 + (i % 5) * 0.12,
      length: 20.0 + (i % 4) * 14.0,
      alpha: 0.10 + (i % 3) * 0.06,
      accentTint: i % 7 == 0,
    );
  });

  Duration? _lastTick;
  double _interpolatedPosMs = 0.0;
  double _smoothBeat = 0.0;
  double _smoothEnergy = 0.0;
  String _lastTrackKey = '';
  int _lastWidgetPosMs = 0;

  String _cachedLineSignature = '';
  double _cachedMaxWidth = 0.0;
  bool _cachedLandscape = false;
  List<_CachedWordPaint> _cachedWords = const [];

  @override
  void initState() {
    super.initState();
    _syncClock(widget.frame, snapImmediately: true);
    _ensureWordCache(400.0);
    _ticker = createTicker(_onTick)..start();
  }

  @override
  void didUpdateWidget(covariant HyperspaceLyricStyle oldWidget) {
    super.didUpdateWidget(oldWidget);
    final trackChanged =
        oldWidget.frame.trackTitle != widget.frame.trackTitle ||
        oldWidget.frame.artistName != widget.frame.artistName;
    _syncClock(widget.frame, snapImmediately: trackChanged);
    _ensureWordCache(_cachedMaxWidth > 0 ? _cachedMaxWidth : 400.0);
  }

  void _syncClock(LyricFrameState frame, {bool snapImmediately = false}) {
    final trackKey = '${frame.trackTitle}::${frame.artistName}';
    final rawPos = frame.positionMs.toDouble();
    final drift = rawPos - _interpolatedPosMs;
    if (snapImmediately ||
        trackKey != _lastTrackKey ||
        drift.abs() >= 250.0 ||
        !frame.isPlaying && (rawPos - _lastWidgetPosMs).abs() > 20) {
      _interpolatedPosMs = rawPos;
      _lastTrackKey = trackKey;
    }
    _lastWidgetPosMs = frame.positionMs;
  }

  void _onTick(Duration elapsed) {
    final prev = _lastTick;
    _lastTick = elapsed;
    final dt = prev == null
        ? (1.0 / 60.0)
        : ((elapsed - prev).inMicroseconds / 1000000.0).clamp(0.001, 0.05);

    final frame = widget.frame;
    if (frame.isPlaying) {
      _interpolatedPosMs += dt * 1000.0;
      final drift = frame.positionMs - _interpolatedPosMs;
      if (drift.abs() >= 250.0) {
        _interpolatedPosMs = frame.positionMs.toDouble();
      } else {
        // Gentle phase-locked blend eliminates 200ms step snaps cleanly.
        _interpolatedPosMs += drift * math.min(1.0, dt * 6.5);
      }
    } else {
      final drift = frame.positionMs - _interpolatedPosMs;
      if (drift.abs() >= 2.0) {
        _interpolatedPosMs += drift * math.min(1.0, dt * 14.0);
      }
    }

    final targetBeat = frame.isPlaying ? frame.beat : 0.0;
    final targetEnergy = frame.isPlaying ? frame.smoothEnergy : 0.0;
    _smoothBeat += (targetBeat - _smoothBeat) * math.min(1.0, dt * 14.0);
    _smoothEnergy += (targetEnergy - _smoothEnergy) * math.min(1.0, dt * 10.0);

    final velocityBoost = 1.0 + _smoothEnergy * 0.75 + _smoothBeat * 0.95;
    for (final s in _streaks) {
      s.progress += s.speed * velocityBoost * dt;
      if (s.progress > 1.0) {
        s.progress -= 1.0;
      }
    }

    _paintTick.value++;
  }

  void _ensureWordCache(double maxWidth) {
    final frame = widget.frame;
    final line = frame.activeLine;
    final words = frame.activeWords;
    final sig =
        '${frame.activeLineIndex}|${line?.startMs ?? -1}|${words.map((w) => w.text).join('\u0001')}|${frame.contextualEmojisEnabled}|${frame.lyricFontFamily ?? '<sys>'}|${frame.monoFontFamily ?? '<sys>'}';

    if (sig == _cachedLineSignature &&
        (maxWidth - _cachedMaxWidth).abs() < 4.0 &&
        widget.isLandscapeDesk == _cachedLandscape) {
      return;
    }

    _cachedLineSignature = sig;
    _cachedMaxWidth = maxWidth;
    _cachedLandscape = widget.isLandscapeDesk;

    final baseFontSize = widget.isLandscapeDesk ? 46.0 : 40.0;
    final wordMaxW = (maxWidth * 0.78).clamp(160.0, 520.0);
    final emojiSize = widget.isLandscapeDesk ? 40.0 : 34.0;

    final built = <_CachedWordPaint>[];
    for (var i = 0; i < words.length; i++) {
      final word = words[i];
      final tp = TextPainter(
        text: TextSpan(
          text: word.text,
          style: TextStyle(
            fontFamily: frame.lyricFontFamily,
            fontSize: baseFontSize,
            fontWeight: FontWeight.w800,
            letterSpacing: -0.7,
            height: 1.05,
            color: Colors.white,
          ),
        ),
        textAlign: TextAlign.center,
        textDirection: TextDirection.ltr,
      )..layout(maxWidth: wordMaxW);

      TextPainter? emojiTp;
      Color glowColor = frame.accentColor;
      final match = EmojiMatcher.matchWord(
        word.text,
        enabled: frame.contextualEmojisEnabled,
      );
      if (match != null) {
        glowColor = match.accentColor;
        emojiTp = TextPainter(
          text: TextSpan(
            text: match.emoji,
            style: EmojiGlyphText.styleFor(fontSize: emojiSize),
          ),
          textDirection: TextDirection.ltr,
        )..layout();
      }

      built.add(
        _CachedWordPaint(
          textPainter: tp,
          emojiPainter: emojiTp,
          glowColor: glowColor,
          startMs: word.startMs,
          endMs: word.endMs,
        ),
      );
    }
    _cachedWords = built;
  }

  double _computeContinuousWordCursor(LyricFrameState frame) {
    final words = _cachedWords;
    if (words.isEmpty) return 0.0;

    final pos = _interpolatedPosMs;
    // Check whether words carry monotonic synced timestamps.
    final hasWordTimes =
        words.length > 1 && words.last.startMs > words.first.startMs;

    if (hasWordTimes) {
      for (var i = 0; i < words.length; i++) {
        final w = words[i];
        final nextStart = i + 1 < words.length
            ? words[i + 1].startMs.toDouble()
            : math.max(w.endMs.toDouble(), w.startMs + 420.0);
        if (pos <= w.startMs && i == 0) {
          return 0.0;
        }
        if (pos < nextStart || i == words.length - 1) {
          final span = math.max(120.0, nextStart - w.startMs);
          final localFrac = ((pos - w.startMs) / span).clamp(0.0, 1.0);
          // Smooth easing right as activation passes to the next word.
          final glide = localFrac < 0.72
              ? 0.0
              : Curves.easeInOutCubic.transform((localFrac - 0.72) / 0.28);
          return (i + glide).clamp(0.0, (words.length - 1).toDouble());
        }
      }
      return (words.length - 1).toDouble();
    }

    // Fallback: line-level continuous progression when words share line timing.
    final line = frame.activeLine;
    if (line != null && line.endMs > line.startMs) {
      final lineFrac =
          ((pos - line.startMs) / (line.endMs - line.startMs)).clamp(0.0, 1.0);
      return (lineFrac * (words.length - 1)).clamp(
        0.0,
        (words.length - 1).toDouble(),
      );
    }

    return frame.activeWordIndex
        .clamp(0, words.length - 1)
        .toDouble();
  }

  @override
  void dispose() {
    _ticker.dispose();
    _paintTick.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final frame = widget.frame;
    if (!frame.isInstrumental &&
        !frame.isInterlude &&
        frame.lines.isEmpty &&
        frame.activeWords.isEmpty) {
      return LyricEmptyOrPlainView(frame: frame);
    }

    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.hasBoundedWidth
            ? constraints.maxWidth
            : MediaQuery.sizeOf(context).width;
        _ensureWordCache(width);

        return Stack(
          children: [
            Positioned.fill(
              child: RepaintBoundary(
                child: CustomPaint(
                  painter: _HyperspaceStagePainter(
                    repaint: _paintTick,
                    streaks: _streaks,
                    wordsProvider: () => _cachedWords,
                    cursorProvider: () => _computeContinuousWordCursor(widget.frame),
                    beatProvider: () => _smoothBeat,
                    isInterlude: frame.isInstrumental || frame.isInterlude,
                    accent: frame.accentColor,
                  ),
                ),
              ),
            ),
            if (frame.isInstrumental || frame.isInterlude)
              LyricInterludeDots(
                progress: frame.interludeProgress,
                color: Colors.white,
              ),
          ],
        );
      },
    );
  }
}

class _WarpStreak {
  _WarpStreak({
    required this.u,
    required this.v,
    required this.progress,
    required this.speed,
    required this.length,
    required this.alpha,
    required this.accentTint,
  });

  final double u;
  final double v;
  double progress;
  final double speed;
  final double length;
  final double alpha;
  final bool accentTint;
}

class _CachedWordPaint {
  const _CachedWordPaint({
    required this.textPainter,
    required this.emojiPainter,
    required this.glowColor,
    required this.startMs,
    required this.endMs,
  });

  final TextPainter textPainter;
  final TextPainter? emojiPainter;
  final Color glowColor;
  final int startMs;
  final int endMs;
}

class _HyperspaceStagePainter extends CustomPainter {
  _HyperspaceStagePainter({
    required Listenable repaint,
    required this.streaks,
    required this.wordsProvider,
    required this.cursorProvider,
    required this.beatProvider,
    required this.isInterlude,
    required this.accent,
  }) : super(repaint: repaint);

  final List<_WarpStreak> streaks;
  final List<_CachedWordPaint> Function() wordsProvider;
  final double Function() cursorProvider;
  final double Function() beatProvider;
  final bool isInterlude;
  final Color accent;

  static final Paint _streakPaint = Paint()..strokeCap = StrokeCap.round;
  static final Paint _glowPaint = Paint();
  static final Paint _layerPaint = Paint();

  // Normalized 45-degree upper-right -> lower-left exit unit vector.
  static const double _dirX = -0.70710678;
  static const double _dirY = 0.70710678;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.width <= 0 || size.height <= 0) return;

    final beat = beatProvider();
    // 1. Diagonal warp-speed streaks originating from upper-right 45-deg anchor.
    final originX = size.width * 0.76;
    final originY = size.height * 0.24;
    final travelDist = math.max(size.width, size.height) * 0.92;

    for (var i = 0; i < streaks.length; i++) {
      final s = streaks[i];
      final radialOffsetX = s.u * size.width * 0.56;
      final radialOffsetY = s.v * size.height * 0.56;
      final headDist = s.progress * travelDist;
      final tailDist = math.max(
        0.0,
        headDist - s.length * (0.65 + s.progress * 1.65),
      );

      final x1 = originX + radialOffsetX * s.progress + _dirX * tailDist;
      final y1 = originY + radialOffsetY * s.progress + _dirY * tailDist;
      final x2 = originX + radialOffsetX * s.progress + _dirX * headDist;
      final y2 = originY + radialOffsetY * s.progress + _dirY * headDist;

      final fade = math.sin(s.progress * math.pi).clamp(0.0, 1.0);
      final alpha = (s.alpha * fade * (0.9 + beat * 0.5)).clamp(0.0, 0.72);
      _streakPaint
        ..strokeWidth = 0.8 + s.progress * 1.15
        ..color = (s.accentTint ? accent : Colors.white).withValues(alpha: alpha);
      canvas.drawLine(Offset(x1, y1), Offset(x2, y2), _streakPaint);
    }

    if (isInterlude) return;
    final words = wordsProvider();
    if (words.isEmpty) return;

    final cursor = cursorProvider();
    final centerIdx = cursor.round().clamp(0, words.length - 1);
    final windowStart = math.max(0, centerIdx - 1);
    final windowEnd = math.min(words.length - 1, centerIdx + 3);

    final fgCenterX = size.width * 0.50;
    final fgCenterY = size.height * 0.55;
    // Upper-right 45-deg depth axis step vectors (Z-depth emergence toward upright center).
    final depthSpanX = math.min(size.width * 0.16, 92.0);
    final depthSpanY = math.min(size.height * 0.16, 108.0);
    final safeLeft = size.width * 0.12;
    final safeRight = size.width * 0.88;

    // Paint far-to-near so active focal word always sits cleanly on top.
    for (var idx = windowEnd; idx >= windowStart; idx--) {
      final slotOffset = idx - cursor;
      final w = words[idx];

      final double dx;
      final double dy;
      final double scale;
      final double opacity;

      if (slotOffset < 0.0) {
        // Exiting past word gliding downward toward camera plane while staying upright.
        final exitT = (-slotOffset).clamp(0.0, 1.0);
        final eased = Curves.easeInQuad.transform(exitT);
        dx = -depthSpanX * 0.55 * eased;
        dy = depthSpanY * 1.15 * eased;
        scale = 1.0 + eased * 0.42;
        opacity = (1.0 - exitT * 1.15).clamp(0.0, 1.0);
      } else {
        // Receding upper-right Z-depth trajectory gliding smoothly into upright center.
        final t = slotOffset.clamp(0.0, 3.2);
        dx = depthSpanX * math.pow(t, 0.85);
        dy = -depthSpanY * math.pow(t, 0.90);
        scale = (1.0 / (1.0 + t * 0.46)).clamp(0.24, 1.06);
        opacity = (t <= 0.12)
            ? 1.0
            : (0.48 * math.exp(-0.58 * (t - 0.12))).clamp(0.06, 1.0);
      }

      if (opacity <= 0.02) continue;

      final focalBoost = (1.0 - slotOffset.abs().clamp(0.0, 1.0));
      final finalScale = scale * (1.0 + focalBoost * beat * 0.055);

      final tp = w.textPainter;
      final emojiTp = w.emojiPainter;
      final hasEmoji = emojiTp != null;
      final totalW = tp.width + (hasEmoji ? emojiTp.width + 10.0 : 0.0);
      final scaledHalfW = totalW * finalScale * 0.5;
      final minCenterX = math.min(size.width * 0.5, safeLeft + scaledHalfW);
      final maxCenterX = math.max(minCenterX, safeRight - scaledHalfW);
      final clampedCenterX = (fgCenterX + dx)
          .clamp(minCenterX, maxCenterX)
          .toDouble();

      // Upright readable typography (barely perceptible 2 deg tilt, zero 25-30 deg sideways skew).
      final m = Matrix4.identity()
        ..setEntry(3, 2, 0.0014)
        ..translateByDouble(clampedCenterX, fgCenterY + dy, 0.0, 1.0)
        ..rotateX(0.035)   // +2 deg subtle depth lean
        ..rotateY(-0.035)  // -2 deg subtle depth lean
        ..scaleByDouble(finalScale, finalScale, 1.0, 1.0);

      canvas.save();
      canvas.transform(Float64List.fromList(m.storage));

      final left = -totalW * 0.5;
      final textTop = -tp.height * 0.5;

      if (focalBoost > 0.25) {
        _glowPaint
          ..color = w.glowColor.withValues(alpha: 0.22 * focalBoost * opacity)
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 18);
        canvas.drawRRect(
          RRect.fromRectAndRadius(
            Rect.fromCenter(
              center: Offset.zero,
              width: totalW + 28,
              height: tp.height + 16,
            ),
            const Radius.circular(18),
          ),
          _glowPaint,
        );
      }

      if (opacity < 0.99) {
        final bounds = Rect.fromLTWH(
          left - 12,
          -math.max(tp.height, emojiTp?.height ?? 0) * 0.5 - 12,
          totalW + 24,
          math.max(tp.height, emojiTp?.height ?? 0) + 24,
        );
        _layerPaint.color = Color.fromRGBO(255, 255, 255, opacity);
        canvas.saveLayer(bounds, _layerPaint);
        tp.paint(canvas, Offset(left, textTop));
        if (hasEmoji) {
          emojiTp.paint(
            canvas,
            Offset(left + tp.width + 10.0, -emojiTp.height * 0.5),
          );
        }
        canvas.restore();
      } else {
        tp.paint(canvas, Offset(left, textTop));
        if (hasEmoji) {
          emojiTp.paint(
            canvas,
            Offset(left + tp.width + 10.0, -emojiTp.height * 0.5),
          );
        }
      }

      canvas.restore();
    }
  }

  @override
  bool shouldRepaint(covariant _HyperspaceStagePainter oldDelegate) =>
      oldDelegate.isInterlude != isInterlude || oldDelegate.accent != accent;
}
