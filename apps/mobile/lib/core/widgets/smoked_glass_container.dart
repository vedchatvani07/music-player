import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

/// Top-lit `0.75px` gradient hairline border painter simulating overhead studio
/// light catching a chamfered smoked-glass edge (`0.16` top -> `0.06` sides -> `0.02` bottom).
class TopLitHairlineBorder extends StatelessWidget {
  const TopLitHairlineBorder({
    super.key,
    required this.child,
    this.borderRadius = const BorderRadius.all(Radius.circular(16)),
    this.strokeWidth = 0.75,
    this.topAlpha = 0.16,
    this.midAlpha = 0.06,
    this.bottomAlpha = 0.02,
    this.color,
    this.shadows,
  });

  final Widget child;
  final BorderRadius borderRadius;
  final double strokeWidth;
  final double topAlpha;
  final double midAlpha;
  final double bottomAlpha;
  final Color? color;
  final List<BoxShadow>? shadows;

  @override
  Widget build(BuildContext context) {
    return CustomPaint(
      foregroundPainter: _TopLitBorderPainter(
        borderRadius: borderRadius,
        strokeWidth: strokeWidth,
        topAlpha: topAlpha,
        midAlpha: midAlpha,
        bottomAlpha: bottomAlpha,
      ),
      child: Container(
        decoration: BoxDecoration(
          color: color,
          borderRadius: borderRadius,
          boxShadow: shadows,
        ),
        child: ClipRRect(
          borderRadius: borderRadius,
          child: child,
        ),
      ),
    );
  }
}

class _TopLitBorderPainter extends CustomPainter {
  const _TopLitBorderPainter({
    required this.borderRadius,
    required this.strokeWidth,
    required this.topAlpha,
    required this.midAlpha,
    required this.bottomAlpha,
  });

  final BorderRadius borderRadius;
  final double strokeWidth;
  final double topAlpha;
  final double midAlpha;
  final double bottomAlpha;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.width <= 0 || size.height <= 0) return;
    final rect = Offset.zero & size;
    final rrect = borderRadius.toRRect(rect).deflate(strokeWidth / 2);

    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = strokeWidth
      ..shader = LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        stops: const [0.0, 0.45, 1.0],
        colors: [
          Colors.white.withValues(alpha: topAlpha),
          Colors.white.withValues(alpha: midAlpha),
          Colors.white.withValues(alpha: bottomAlpha),
        ],
      ).createShader(rect);

    canvas.drawRRect(rrect, paint);
  }

  @override
  bool shouldRepaint(covariant _TopLitBorderPainter oldDelegate) {
    return oldDelegate.borderRadius != borderRadius ||
        oldDelegate.strokeWidth != strokeWidth ||
        oldDelegate.topAlpha != topAlpha ||
        oldDelegate.midAlpha != midAlpha ||
        oldDelegate.bottomAlpha != bottomAlpha;
  }
}

/// Zero-blur high-craft smoked acrylic surface (`Color(0xF0111113)`) with
/// deterministic static monochromatic film-grain micro-noise (`~2.5%` opacity)
/// and a `0.75px` [TopLitHairlineBorder]. Avoids live `BackdropFilter` passes over
/// dynamic scrolling lists so HyperOS/Android stays locked at 60/120fps.
class SmokedGlassContainer extends StatelessWidget {
  const SmokedGlassContainer({
    super.key,
    required this.child,
    this.borderRadius = const BorderRadius.all(Radius.circular(20)),
    this.padding,
    this.tintColor = const Color(0xF20E0E11),
    this.grainOpacity = 0.02,
    this.borderWidth = 0.5,
    this.shadows,
  });

  final Widget child;
  final BorderRadius borderRadius;
  final EdgeInsetsGeometry? padding;
  final Color tintColor;
  final double grainOpacity;
  final double borderWidth;
  final List<BoxShadow>? shadows;

  @override
  Widget build(BuildContext context) {
    final Widget body = Stack(
      fit: StackFit.passthrough,
      children: [
        if (grainOpacity > 0)
          Positioned.fill(
            child: IgnorePointer(
              child: CustomPaint(
                painter: _StaticMicroGrainPainter(opacity: grainOpacity),
              ),
            ),
          ),
        if (padding != null) Padding(padding: padding!, child: child) else child,
      ],
    );

    return RepaintBoundary(
      child: TopLitHairlineBorder(
        borderRadius: borderRadius,
        strokeWidth: borderWidth,
        topAlpha: 0.10,
        midAlpha: 0.04,
        bottomAlpha: 0.02,
        color: tintColor,
        shadows: shadows,
        child: body,
      ),
    );
  }
}

class _StaticMicroGrainPainter extends CustomPainter {
  _StaticMicroGrainPainter({required this.opacity});

  final double opacity;

  static final List<Offset> _normalizedDots = _generateDots();
  static final List<double> _dotAlphas = _generateAlphas();

  static List<Offset> _generateDots() {
    final rng = math.Random(1337);
    return List<Offset>.generate(
      140,
      (_) => Offset(rng.nextDouble(), rng.nextDouble()),
      growable: false,
    );
  }

  static List<double> _generateAlphas() {
    final rng = math.Random(4242);
    return List<double>.generate(
      140,
      (_) => 0.45 + rng.nextDouble() * 0.55,
      growable: false,
    );
  }

  @override
  void paint(Canvas canvas, Size size) {
    if (size.width <= 0 || size.height <= 0 || opacity <= 0) return;

    // Subtle overhead inner highlight wash.
    final sheenPaint = Paint()
      ..shader = LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        stops: const [0.0, 0.35, 1.0],
        colors: [
          Colors.white.withValues(alpha: 0.045),
          Colors.white.withValues(alpha: 0.01),
          Colors.transparent,
        ],
      ).createShader(Offset.zero & size);
    canvas.drawRect(Offset.zero & size, sheenPaint);

    // Deterministic monochromatic micro-grain specks (~2.5% max opacity).
    final paint = Paint()..style = PaintingStyle.fill;
    for (var i = 0; i < _normalizedDots.length; i++) {
      final norm = _normalizedDots[i];
      paint.color = Colors.white.withValues(
        alpha: (opacity * _dotAlphas[i]).clamp(0.0, 0.06),
      );
      canvas.drawRect(
        Rect.fromLTWH(
          norm.dx * size.width,
          norm.dy * size.height,
          1.2,
          1.2,
        ),
        paint,
      );
    }
  }

  @override
  bool shouldRepaint(covariant _StaticMicroGrainPainter oldDelegate) =>
      oldDelegate.opacity != opacity;
}
