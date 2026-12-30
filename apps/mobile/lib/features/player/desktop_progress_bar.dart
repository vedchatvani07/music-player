import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/theme/oled_tokens.dart';
import '../../core/utils/formatters.dart';

/// Direct port of MELØ Desktop's `FluidWavyProgressBar`:
/// - 3-layer track-art adaptive liquid sine waves with Hermite edge dampening
/// - 60fps phase motion while playing (zero ticks when paused & settled)
/// - Drag dampening (`ampMult -> 0.05`) to a sleek precision line while scrubbing
/// - Glowing playhead thumb bead with soft outer halo & crisp accent ring
/// - Inline tabular timestamps (`0:14` left / `-2:41` countdown right) on Now Playing,
///   plus compact `24px` strip on [MiniPlayer].
class DesktopProgressBar extends StatefulWidget {
  const DesktopProgressBar({
    super.key,
    required this.position,
    required this.duration,
    required this.onSeek,
    this.isPlaying = false,
    this.compact = false,
    this.showTimeLabels = true,
    this.accentColor = Colors.white,
    this.secondaryAccentColor,
    this.interactive = true,
    this.mixTriggerFraction,
  });

  final Duration position;
  final Duration duration;
  final ValueChanged<Duration> onSeek;
  final bool isPlaying;
  final bool compact;
  final bool showTimeLabels;
  final Color accentColor;
  final Color? secondaryAccentColor;
  final bool interactive;
  final double? mixTriggerFraction;

  @override
  State<DesktopProgressBar> createState() => _DesktopProgressBarState();
}

class _DesktopProgressBarState extends State<DesktopProgressBar>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  late final Ticker _ticker;
  bool _resumed = true;
  Duration _lastTick = Duration.zero;
  double _phase1 = 0.0;
  double _phase2 = 0.0;
  double _phase3 = 0.0;
  double _currentAmpMult = 1.0;
  double? _dragFraction;

  bool get _isDragging => _dragFraction != null;
  double get _targetAmpMult => _isDragging ? 0.05 : 1.0;

  bool get _needsTick =>
      _resumed &&
      (widget.isPlaying || (_currentAmpMult - _targetAmpMult).abs() > 0.015);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _currentAmpMult = _targetAmpMult;
    _ticker = createTicker(_onTick);
    _syncTicker();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _resumed = state == AppLifecycleState.resumed;
    _syncTicker();
  }

  @override
  void didUpdateWidget(covariant DesktopProgressBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    _syncTicker();
  }

  void _syncTicker() {
    if (_needsTick) {
      if (!_ticker.isActive) {
        _lastTick = Duration.zero;
        _ticker.start();
      }
    } else if (_ticker.isActive) {
      _ticker.stop();
      _lastTick = Duration.zero;
    }
  }

  void _onTick(Duration elapsed) {
    if (!mounted) return;
    final dtSec = _lastTick == Duration.zero
        ? (1.0 / 60.0)
        : ((elapsed - _lastTick).inMicroseconds / 1000000.0).clamp(0.0, 0.05);
    _lastTick = elapsed;

    setState(() {
      if (widget.isPlaying) {
        _phase1 = (_phase1 + dtSec * 2.6) % (math.pi * 200);
        _phase2 = (_phase2 + dtSec * 3.5) % (math.pi * 200);
        _phase3 = (_phase3 + dtSec * 4.8) % (math.pi * 200);
      }
      _currentAmpMult +=
          (_targetAmpMult - _currentAmpMult) * math.min(1.0, dtSec * 14.0);
    });

    if (!_needsTick) {
      _syncTicker();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _ticker.dispose();
    super.dispose();
  }

  double get _streamFraction {
    final durMs = widget.duration.inMilliseconds;
    if (durMs <= 0) return 0.0;
    return (widget.position.inMilliseconds / durMs).clamp(0.0, 1.0);
  }

  double _fractionFromLocalDx(double dx, double width) {
    if (width <= 0) return 0.0;
    return (dx / width).clamp(0.0, 1.0);
  }

  void _updateDrag(double localDx, double width) {
    if (!widget.interactive || widget.duration.inMilliseconds <= 0) return;
    setState(() {
      _dragFraction = _fractionFromLocalDx(localDx, width);
    });
    _syncTicker();
  }

  void _commitSeek(double? localDx, double width) {
    final durMs = widget.duration.inMilliseconds;
    final frac = _dragFraction ??
        (localDx != null
            ? _fractionFromLocalDx(localDx, width)
            : _streamFraction);
    if (mounted) {
      setState(() {
        _dragFraction = null;
      });
      _syncTicker();
    }
    if (!widget.interactive || durMs <= 0) return;
    final targetMs = (frac * durMs).round().clamp(0, durMs);
    widget.onSeek(Duration(milliseconds: targetMs));
  }

  @override
  Widget build(BuildContext context) {
    final shownFraction = _dragFraction ?? _streamFraction;
    final totalMs = math.max(0, widget.duration.inMilliseconds);
    final shownMs = _isDragging
        ? (shownFraction * totalMs).round()
        : widget.position.inMilliseconds.clamp(
            0,
            totalMs > 0 ? totalMs : 1 << 30,
          );
    final remainingMs = math.max(0, totalMs - shownMs);

    final trackHeight = widget.compact ? 24.0 : 34.0;
    final primary = widget.accentColor;
    final secondary =
        widget.secondaryAccentColor ??
        Color.lerp(primary, Colors.white, 0.25) ??
        primary;

    final trackBar = LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        return GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTapDown: widget.interactive
              ? (details) => _updateDrag(details.localPosition.dx, width)
              : null,
          onTapUp: widget.interactive
              ? (details) {
                  HapticFeedback.selectionClick();
                  _commitSeek(details.localPosition.dx, width);
                }
              : null,
          onTapCancel: () {
            if (_isDragging) {
              setState(() => _dragFraction = null);
              _syncTicker();
            }
          },
          onHorizontalDragStart: widget.interactive
              ? (details) => _updateDrag(details.localPosition.dx, width)
              : null,
          onHorizontalDragUpdate: widget.interactive
              ? (details) => _updateDrag(details.localPosition.dx, width)
              : null,
          onHorizontalDragEnd: widget.interactive
              ? (_) {
                  HapticFeedback.selectionClick();
                  _commitSeek(null, width);
                }
              : null,
          onHorizontalDragCancel: () {
            if (_isDragging) {
              setState(() => _dragFraction = null);
              _syncTicker();
            }
          },
          child: RepaintBoundary(
            child: SizedBox(
              height: trackHeight,
              width: double.infinity,
              child: CustomPaint(
                painter: FluidWavyProgressPainter(
                  fraction: shownFraction,
                  hasDuration: totalMs > 0,
                  primaryColor: primary,
                  secondaryColor: secondary,
                  compact: widget.compact,
                  isDragging: _isDragging,
                  phase1: _phase1,
                  phase2: _phase2,
                  phase3: _phase3,
                  ampMult: _currentAmpMult,
                  mixTriggerFraction: widget.mixTriggerFraction,
                ),
              ),
            ),
          ),
        );
      },
    );

    if (!widget.showTimeLabels || widget.compact) {
      return trackBar;
    }

    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        SizedBox(
          width: 40,
          child: Text(
            MeloFormatters.formatDurationMs(shownMs),
            textAlign: TextAlign.right,
            style: OledTokens.tabularTimestamp.copyWith(
              color: _isDragging ? Colors.white : OledTokens.textSecondary,
            ),
          ),
        ),
        const SizedBox(width: 10),
        Expanded(child: trackBar),
        const SizedBox(width: 10),
        SizedBox(
          width: 46,
          child: Text(
            totalMs > 0
                ? '-${MeloFormatters.formatDurationMs(remainingMs)}'
                : '--:--',
            textAlign: TextAlign.left,
            style: OledTokens.tabularTimestamp.copyWith(
              color: OledTokens.textSecondary,
            ),
          ),
        ),
      ],
    );
  }
}

/// Single source-of-truth 3-layer sinusoidal wavy progress painter shared across
/// Now Playing, the hovering [MiniPlayer], and offscreen PNG widget rendering.
class FluidWavyProgressPainter extends CustomPainter {
  const FluidWavyProgressPainter({
    required this.fraction,
    required this.hasDuration,
    required this.primaryColor,
    required this.secondaryColor,
    required this.compact,
    required this.isDragging,
    required this.phase1,
    required this.phase2,
    required this.phase3,
    required this.ampMult,
    this.mixTriggerFraction,
  });

  /// Renders the exact Now Playing wave painter offscreen to crisp high-DPI PNG
  /// bytes for Android Home Screen widgets.
  static Future<Uint8List?> renderWidgetPngBytes({
    required int widthPx,
    required int heightPx,
    required double fraction,
    required bool hasDuration,
    required Color accentColor,
    required bool isPlaying,
    required double wavePhase,
  }) async {
    if (widthPx <= 0 || heightPx <= 0) return null;
    try {
      final recorder = ui.PictureRecorder();
      final canvas = Canvas(
        recorder,
        Rect.fromLTWH(0, 0, widthPx.toDouble(), heightPx.toDouble()),
      );
      canvas.save();
      // Paint in logical DP space (3.0x scale -> crisp anti-aliased strokes)
      const scale = 3.0;
      canvas.scale(scale, scale);
      final logicalSize = Size(widthPx / scale, heightPx / scale);
      final secondary = Color.lerp(accentColor, Colors.white, 0.25) ?? accentColor;
      final painter = FluidWavyProgressPainter(
        fraction: fraction,
        hasDuration: hasDuration,
        primaryColor: accentColor,
        secondaryColor: secondary,
        compact: true,
        isDragging: false,
        phase1: isPlaying ? wavePhase : 0.0,
        phase2: isPlaying ? wavePhase * 1.35 : 0.0,
        phase3: isPlaying ? wavePhase * 1.85 : 0.0,
        ampMult: isPlaying ? 0.92 : 0.0,
      );
      painter.paint(canvas, logicalSize);
      canvas.restore();

      final picture = recorder.endRecording();
      final img = await picture.toImage(widthPx, heightPx);
      final bytes = await img.toByteData(format: ui.ImageByteFormat.png);
      img.dispose();
      picture.dispose();
      return bytes?.buffer.asUint8List();
    } catch (_) {
      return null;
    }
  }

  final double fraction;
  final bool hasDuration;
  final Color primaryColor;
  final Color secondaryColor;
  final bool compact;
  final bool isDragging;
  final double phase1;
  final double phase2;
  final double phase3;
  final double ampMult;
  final double? mixTriggerFraction;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.width <= 0 || size.height <= 0) return;

    final clamped = fraction.clamp(0.0, 1.0);
    final centerY = size.height / 2;
    final baseTrackThickness = compact ? 3.5 : 4.5;
    final thumbX = (clamped * size.width).clamp(0.0, size.width);

    // 1. Inactive Background Track (Glass capsule)
    final inactivePaint = Paint()
      ..color = Colors.white.withValues(alpha: 0.12)
      ..strokeCap = StrokeCap.round
      ..strokeWidth = baseTrackThickness;
    canvas.drawLine(
      Offset(baseTrackThickness / 2, centerY),
      Offset(
        math.max(baseTrackThickness / 2, size.width - baseTrackThickness / 2),
        centerY,
      ),
      inactivePaint,
    );

    // 2. Active 3-Layer Adaptive Fluid Waves + Core Baseline
    if (thumbX > 0.5) {
      canvas.save();
      canvas.clipRect(Rect.fromLTWH(0, 0, thumbX, size.height));

      final baseAmp1 = (compact ? 5.5 : 7.5) * ampMult;
      final baseAmp2 = (compact ? 4.0 : 5.5) * ampMult;
      final baseAmp3 = (compact ? 2.5 : 3.8) * ampMult;

      final waveLen1 = compact ? 90.0 : 130.0;
      final waveLen2 = compact ? 70.0 : 100.0;
      final waveLen3 = compact ? 50.0 : 75.0;

      void drawWaveLayer(
        double wavelength,
        double amplitude,
        double phase,
        Shader shader,
        double strokeWidth,
      ) {
        final paint = Paint()
          ..style = PaintingStyle.stroke
          ..strokeCap = StrokeCap.round
          ..strokeJoin = StrokeJoin.round
          ..strokeWidth = strokeWidth
          ..shader = shader;

        if (amplitude < 0.1) {
          canvas.drawLine(
            Offset(0, centerY),
            Offset(thumbX, centerY),
            paint,
          );
          return;
        }

        final path = Path()..moveTo(0, centerY);
        final invWavelength = (math.pi * 2) / wavelength;
        final transitionZone = math.min(35.0, thumbX * 0.4);

        for (var x = 0.0; x <= thumbX; x += 2.0) {
          var envelope = 1.0;
          if (transitionZone > 0) {
            if (x < transitionZone) {
              final t = x / transitionZone;
              envelope = t * t * (3.0 - 2.0 * t);
            } else if (thumbX - x < transitionZone) {
              final t = (thumbX - x) / transitionZone;
              envelope = t * t * (3.0 - 2.0 * t);
            }
          }
          final angle = x * invWavelength - phase;
          final y = centerY - math.sin(angle) * amplitude * envelope;
          path.lineTo(x, y);
        }
        path.lineTo(thumbX, centerY);
        canvas.drawPath(path, paint);
      }

      // Layer 1: Ambient harmonic glow wave
      drawWaveLayer(
        waveLen1,
        baseAmp1,
        phase1,
        ui.Gradient.linear(
          Offset.zero,
          Offset(thumbX, 0),
          [
            Colors.white.withValues(alpha: 0.25),
            primaryColor.withValues(alpha: 0.35),
          ],
        ),
        1.2,
      );

      // Layer 2: Secondary harmonic wave
      drawWaveLayer(
        waveLen2,
        baseAmp2,
        phase2,
        ui.Gradient.linear(
          Offset.zero,
          Offset(thumbX, 0),
          [
            Colors.white.withValues(alpha: 0.55),
            secondaryColor,
          ],
        ),
        1.6,
      );

      // Layer 3: Vibrant foreground contour wave
      drawWaveLayer(
        waveLen3,
        baseAmp3,
        phase3,
        ui.Gradient.linear(
          Offset.zero,
          Offset(thumbX, 0),
          [
            Colors.white,
            primaryColor,
            primaryColor,
          ],
          const [0.0, 0.7, 1.0],
        ),
        2.4,
      );

      // Layer 4: Center Core Solid Baseline Glow
      final corePaint = Paint()
        ..strokeCap = StrokeCap.round
        ..strokeWidth = baseTrackThickness
        ..shader = ui.Gradient.linear(
          Offset.zero,
          Offset(thumbX, 0),
          [
            Colors.white.withValues(alpha: 0.85),
            primaryColor,
          ],
        );
      canvas.drawLine(
        Offset(baseTrackThickness / 2, centerY),
        Offset(thumbX, centerY),
        corePaint,
      );

      canvas.restore();
    }

    // 3. Crisp 2px monochrome Solstice Mix trigger tick/notch (Now Playing only)
    final mixFrac = mixTriggerFraction;
    if (mixFrac != null && !compact && hasDuration) {
      final notchX = (mixFrac.clamp(0.05, 0.98) * size.width).toDouble();
      final notchPaint = Paint()
        ..color = Colors.white.withValues(alpha: 0.85)
        ..strokeWidth = 2.0
        ..strokeCap = StrokeCap.round;
      canvas.drawLine(
        Offset(notchX, centerY - 6.0),
        Offset(notchX, centerY + 6.0),
        notchPaint,
      );
    }

    // 4. Glowing Playhead Thumb Bead
    if (hasDuration || isDragging) {
      final thumbRadius =
          (compact ? 5.0 : 7.0) * (isDragging ? 1.25 : 1.0);
      final dotX = thumbX
          .clamp(thumbRadius, math.max(thumbRadius, size.width - thumbRadius))
          .toDouble();

      final haloPaint = Paint()
        ..color = primaryColor.withValues(alpha: isDragging ? 0.58 : 0.45)
        ..style = PaintingStyle.fill;
      canvas.drawCircle(
        Offset(dotX, centerY),
        thumbRadius + (compact ? 3.5 : 5.5),
        haloPaint,
      );

      final dotFill = Paint()
        ..color = Colors.white
        ..style = PaintingStyle.fill;
      canvas.drawCircle(Offset(dotX, centerY), thumbRadius, dotFill);

      final dotRing = Paint()
        ..color = primaryColor
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.5;
      canvas.drawCircle(Offset(dotX, centerY), thumbRadius, dotRing);
    }
  }

  @override
  bool shouldRepaint(covariant FluidWavyProgressPainter oldDelegate) {
    return oldDelegate.fraction != fraction ||
        oldDelegate.hasDuration != hasDuration ||
        oldDelegate.primaryColor != primaryColor ||
        oldDelegate.secondaryColor != secondaryColor ||
        oldDelegate.compact != compact ||
        oldDelegate.isDragging != isDragging ||
        oldDelegate.phase1 != phase1 ||
        oldDelegate.phase2 != phase2 ||
        oldDelegate.phase3 != phase3 ||
        oldDelegate.ampMult != ampMult ||
        oldDelegate.mixTriggerFraction != mixTriggerFraction;
  }
}
