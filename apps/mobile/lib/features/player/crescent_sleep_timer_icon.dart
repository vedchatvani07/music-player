import 'package:material_ui/material_ui.dart';

/// Builds a custom fat reversed-`C` crescent moon path inside [size]:
/// concave mouth opening to the left, thick curved belly on the right.
Path buildReversedCrescentPath(Size size) {
  final w = size.width;
  final h = size.height;
  return Path()
    ..moveTo(0.36 * w, 0.14 * h)
    ..cubicTo(0.88 * w, 0.14 * h, 0.94 * w, 0.86 * h, 0.36 * w, 0.86 * h)
    ..cubicTo(0.58 * w, 0.68 * h, 0.58 * w, 0.32 * h, 0.36 * w, 0.14 * h)
    ..close();
}

/// Custom fat reversed-`C` crescent moon painted from scratch (`CustomPainter`).
/// Renders a crisp `1.6px` hollow outline when idle, and clips bottom-to-top
/// liquid fill proportional to [fillFraction] when a sleep timer is running.
class CrescentSleepTimerIcon extends StatelessWidget {
  const CrescentSleepTimerIcon({
    super.key,
    this.size = 24,
    this.isActive = false,
    this.fillFraction = 0.0,
    this.outlineColor = Colors.white,
    this.fillColor = Colors.white,
    this.strokeWidth = 1.6,
  });

  final double size;
  final bool isActive;
  final double fillFraction;
  final Color outlineColor;
  final Color fillColor;
  final double strokeWidth;

  @override
  Widget build(BuildContext context) {
    return RepaintBoundary(
      child: SizedBox(
        width: size,
        height: size,
        child: CustomPaint(
          painter: CrescentSleepTimerPainter(
            isActive: isActive,
            fillFraction: fillFraction,
            outlineColor: outlineColor,
            fillColor: fillColor,
            strokeWidth: strokeWidth,
          ),
        ),
      ),
    );
  }
}

class CrescentSleepTimerPainter extends CustomPainter {
  const CrescentSleepTimerPainter({
    required this.isActive,
    required this.fillFraction,
    this.outlineColor = Colors.white,
    this.fillColor = Colors.white,
    this.strokeWidth = 1.6,
  });

  final bool isActive;
  final double fillFraction;
  final Color outlineColor;
  final Color fillColor;
  final double strokeWidth;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.width <= 0 || size.height <= 0) return;

    final path = buildReversedCrescentPath(size);

    if (isActive && fillFraction > 0.0) {
      final clamped = fillFraction.clamp(0.0, 1.0);
      final fillTop = size.height * (1.0 - clamped);
      canvas.save();
      canvas.clipPath(path);
      final fillPaint = Paint()
        ..color = fillColor.withValues(alpha: 0.90)
        ..style = PaintingStyle.fill;
      canvas.drawRect(
        Rect.fromLTRB(0, fillTop, size.width, size.height),
        fillPaint,
      );
      canvas.restore();
    }

    final strokePaint = Paint()
      ..color = outlineColor
      ..style = PaintingStyle.stroke
      ..strokeWidth = strokeWidth
      ..strokeJoin = StrokeJoin.round
      ..strokeCap = StrokeCap.round
      ..isAntiAlias = true;
    canvas.drawPath(path, strokePaint);
  }

  @override
  bool shouldRepaint(covariant CrescentSleepTimerPainter oldDelegate) {
    return oldDelegate.isActive != isActive ||
        oldDelegate.fillFraction != fillFraction ||
        oldDelegate.outlineColor != outlineColor ||
        oldDelegate.fillColor != fillColor ||
        oldDelegate.strokeWidth != strokeWidth;
  }
}
