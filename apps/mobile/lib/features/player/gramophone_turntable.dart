import 'dart:math' as math;

import 'package:flutter/scheduler.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/theme/oled_tokens.dart';
import '../../widgets/track_artwork.dart';

/// Desktop-inspired spinning vinyl turntable (`CustomPainter` grooves, center
/// album label, stationary 45-degree specular light sweep, smooth motor spin-up
/// / friction spin-down, and animated progress-tracking tonearm).
class GramophoneTurntable extends StatefulWidget {
  const GramophoneTurntable({
    super.key,
    required this.artworkUrl,
    required this.isPlaying,
    this.progress = 0.0,
    this.size = 276.0,
    this.accentColor = Colors.white,
  });

  final String? artworkUrl;
  final bool isPlaying;
  final double progress;
  final double size;
  final Color accentColor;

  @override
  State<GramophoneTurntable> createState() => _GramophoneTurntableState();
}

class _GramophoneTurntableState extends State<GramophoneTurntable>
    with SingleTickerProviderStateMixin {
  late final Ticker _ticker;
  final ValueNotifier<double> _angleNotifier = ValueNotifier<double>(0.0);

  Duration _lastElapsed = Duration.zero;
  double _velocityRadPerSec = 0.0;

  // Desktop 33.3 RPM motor feel (~105 deg/sec = 1.8326 rad/sec).
  static const double _targetSpeedRad = 105.0 * math.pi / 180.0;

  @override
  void initState() {
    super.initState();
    _velocityRadPerSec = widget.isPlaying ? _targetSpeedRad : 0.0;
    _ticker = createTicker(_onTick);
    if (widget.isPlaying) {
      _ticker.start();
    }
  }

  @override
  void didUpdateWidget(covariant GramophoneTurntable oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.isPlaying != oldWidget.isPlaying) {
      if (!_ticker.isActive) {
        _lastElapsed = Duration.zero;
        _ticker.start();
      }
    }
  }

  void _onTick(Duration elapsed) {
    final dtRaw = _lastElapsed == Duration.zero
        ? 0.016
        : (elapsed - _lastElapsed).inMicroseconds / 1000000.0;
    _lastElapsed = elapsed;
    final dt = dtRaw.clamp(0.0, 0.06);

    final target = widget.isPlaying ? _targetSpeedRad : 0.0;
    final accelRate = widget.isPlaying ? 5.5 : 3.8;
    _velocityRadPerSec += (target - _velocityRadPerSec) * math.min(1.0, dt * accelRate);

    if (_velocityRadPerSec > 0.004) {
      _angleNotifier.value =
          (_angleNotifier.value + _velocityRadPerSec * dt) % (2 * math.pi);
    } else if (!widget.isPlaying) {
      _velocityRadPerSec = 0.0;
      _ticker.stop();
      _lastElapsed = Duration.zero;
    }
  }

  @override
  void dispose() {
    _ticker.dispose();
    _angleNotifier.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final boxSize = widget.size;
    final platterSize = boxSize * 0.88;
    final vinylSize = boxSize * 0.82;
    final labelSize = vinylSize * 0.37;

    // Tonearm angle: -32 deg parked when paused; 14 deg (outer) -> 25 deg (inner).
    final armDeg = widget.isPlaying
        ? 14.0 + widget.progress.clamp(0.0, 1.0) * 11.0
        : -32.0;

    return RepaintBoundary(
      child: SizedBox(
        width: boxSize,
        height: boxSize,
        child: Stack(
          alignment: Alignment.center,
          clipBehavior: Clip.none,
          children: [
            // Subtle 10% accent halo localized behind the platter.
            Container(
              width: vinylSize * 0.96,
              height: vinylSize * 0.96,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                boxShadow: [
                  BoxShadow(
                    color: widget.accentColor.withValues(alpha: 0.11),
                    blurRadius: 42,
                    spreadRadius: 6,
                  ),
                ],
              ),
            ),

            // Brushed metal turntable platter rim
            Container(
              width: platterSize,
              height: platterSize,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                gradient: const RadialGradient(
                  colors: [
                    Color(0xFF0A0A0C),
                    Color(0xFF1A1A1F),
                    Color(0xFF2B2B32),
                  ],
                  stops: [0.85, 0.95, 1.0],
                ),
                border: Border.all(
                  color: Colors.white.withValues(alpha: 0.14),
                  width: 1.0,
                ),
                boxShadow: const [
                  BoxShadow(
                    color: Colors.black,
                    blurRadius: 24,
                    offset: Offset(0, 12),
                  ),
                ],
              ),
            ),

            // Rotating grooved vinyl disc + centered artwork label
            ValueListenableBuilder<double>(
              valueListenable: _angleNotifier,
              builder: (context, angle, child) {
                return Transform.rotate(
                  angle: angle,
                  child: child,
                );
              },
              child: SizedBox(
                width: vinylSize,
                height: vinylSize,
                child: CustomPaint(
                  painter: const _VinylGroovesPainter(),
                  child: Center(
                    child: Container(
                      width: labelSize,
                      height: labelSize,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        border: Border.all(
                          color: const Color(0xFF27272A),
                          width: 3,
                        ),
                      ),
                      child: Stack(
                        alignment: Alignment.center,
                        children: [
                          TrackArtwork(
                            artworkUrl: widget.artworkUrl,
                            size: labelSize - 6,
                            radius: labelSize / 2,
                            isCircular: true,
                          ),
                          // Center spindle hub
                          Container(
                            width: 12,
                            height: 12,
                            decoration: BoxDecoration(
                              color: OledTokens.oledBlack,
                              shape: BoxShape.circle,
                              border: Border.all(
                                color: Colors.white.withValues(alpha: 0.55),
                                width: 1.4,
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

            // Stationary 45-degree specular light reflection over the rotating disc
            IgnorePointer(
              child: ClipOval(
                child: SizedBox(
                  width: vinylSize,
                  height: vinylSize,
                  child: const CustomPaint(
                    painter: _StationarySpecularReflectionPainter(),
                  ),
                ),
              ),
            ),

            // Animated articulated tonearm positioned on the top-right shoulder
            Positioned(
              top: boxSize * 0.05,
              right: boxSize * 0.02,
              child: TweenAnimationBuilder<double>(
                tween: Tween<double>(end: armDeg),
                duration: const Duration(milliseconds: 560),
                curve: Curves.easeOutCubic,
                builder: (context, currentDeg, child) {
                  return Transform.rotate(
                    alignment: const Alignment(0.18, -0.78),
                    angle: currentDeg * math.pi / 180.0,
                    child: child,
                  );
                },
                child: SizedBox(
                  width: boxSize * 0.22,
                  height: boxSize * 0.64,
                  child: const CustomPaint(
                    painter: _TonearmPainter(),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _VinylGroovesPainter extends CustomPainter {
  const _VinylGroovesPainter();

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    final outerRadius = size.width / 2;
    final labelRadius = outerRadius * 0.37;

    final basePaint = Paint()
      ..shader = const RadialGradient(
        colors: [
          Color(0xFF171615),
          Color(0xFF0A0909),
          Color(0xFF131316),
        ],
        stops: [0.35, 0.78, 1.0],
      ).createShader(Rect.fromCircle(center: center, radius: outerRadius));
    canvas.drawCircle(center, outerRadius, basePaint);

    // Subtle concentric LP grooves every ~4px
    final groovePaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 0.7
      ..color = Colors.white.withValues(alpha: 0.048);

    for (var r = labelRadius + 4; r < outerRadius - 3; r += 4.2) {
      canvas.drawCircle(center, r, groovePaint);
    }

    // Outer bevel highlight
    final rimPaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.0
      ..color = Colors.white.withValues(alpha: 0.16);
    canvas.drawCircle(center, outerRadius - 0.5, rimPaint);
  }

  @override
  bool shouldRepaint(covariant _VinylGroovesPainter oldDelegate) => false;
}

class _StationarySpecularReflectionPainter extends CustomPainter {
  const _StationarySpecularReflectionPainter();

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    // Narrow 45-degree specular highlight cone anchored statically in space.
    final glintPaint = Paint()
      ..shader = const LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        stops: [0.32, 0.47, 0.50, 0.53, 0.68],
        colors: [
          Color(0x00FFFFFF),
          Color(0x0EFFFFFF),
          Color(0x28FFFFFF),
          Color(0x0EFFFFFF),
          Color(0x00FFFFFF),
        ],
      ).createShader(rect);
    canvas.drawRect(rect, glintPaint);

    // Counter-glint softer reflection
    final secondaryPaint = Paint()
      ..shader = const LinearGradient(
        begin: Alignment.topRight,
        end: Alignment.bottomLeft,
        stops: [0.40, 0.50, 0.60],
        colors: [
          Color(0x00FFFFFF),
          Color(0x0CFFFFFF),
          Color(0x00FFFFFF),
        ],
      ).createShader(rect);
    canvas.drawRect(rect, secondaryPaint);
  }

  @override
  bool shouldRepaint(covariant _StationarySpecularReflectionPainter oldDelegate) =>
      false;
}

class _TonearmPainter extends CustomPainter {
  const _TonearmPainter();

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    final h = size.height;
    final pivot = Offset(w * 0.64, h * 0.14);

    // Gimbal housing
    final housingPaint = Paint()
      ..shader = const LinearGradient(
        colors: [Color(0xFF52525B), Color(0xFF18181B), Color(0xFF3F3F46)],
      ).createShader(Rect.fromCircle(center: pivot, radius: w * 0.30));
    canvas.drawCircle(pivot, w * 0.30, housingPaint);

    final housingRim = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.2
      ..color = Colors.white.withValues(alpha: 0.45);
    canvas.drawCircle(pivot, w * 0.30, housingRim);

    final innerCap = Paint()..color = const Color(0xFF09090B);
    canvas.drawCircle(pivot, w * 0.14, innerCap);

    // Brushed aluminum arm tube curving into headshell
    final elbow = Offset(w * 0.56, h * 0.72);
    final tipBase = Offset(w * 0.36, h * 0.89);

    final armShadow = Paint()
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round
      ..strokeWidth = 5.5
      ..color = Colors.black.withValues(alpha: 0.55);
    final armPath = Path()
      ..moveTo(pivot.dx, pivot.dy)
      ..lineTo(elbow.dx, elbow.dy)
      ..lineTo(tipBase.dx, tipBase.dy);
    canvas.drawPath(armPath.shift(const Offset(2, 2)), armShadow);

    final armTube = Paint()
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..strokeWidth = 4.2
      ..shader = const LinearGradient(
        colors: [Color(0xFFE4E4E7), Color(0xFFA1A1AA), Color(0xFF52525B)],
      ).createShader(Rect.fromLTWH(0, 0, w, h));
    canvas.drawPath(armPath, armTube);

    // Angled matte black headshell cartridge
    canvas.save();
    canvas.translate(tipBase.dx, tipBase.dy);
    canvas.rotate(0.45);
    final cartridgeRect = RRect.fromRectAndRadius(
      const Rect.fromLTWH(-7, -2, 14, 22),
      const Radius.circular(3),
    );
    canvas.drawRRect(
      cartridgeRect,
      Paint()..color = const Color(0xFF18181B),
    );
    canvas.drawRRect(
      cartridgeRect,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.0
        ..color = Colors.white.withValues(alpha: 0.35),
    );
    canvas.drawCircle(
      const Offset(0, 17),
      2.0,
      Paint()..color = Colors.white.withValues(alpha: 0.85),
    );
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _TonearmPainter oldDelegate) => false;
}
