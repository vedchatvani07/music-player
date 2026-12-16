import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../lyric_viewport.dart';
import 'lyric_common.dart';

/// Style 10 — Branches: Organic horizontal botanical/circuit vine growing with
/// `lineProgress`, sprouting word twigs and glowing node junctions.
class BranchesLyricStyle extends StatelessWidget {
  const BranchesLyricStyle({super.key, required this.frame});

  final LyricFrameState frame;

  @override
  Widget build(BuildContext context) {
    if (!frame.isInstrumental && !frame.isInterlude && frame.lines.isEmpty) {
      return LyricEmptyOrPlainView(frame: frame);
    }

    return SizedBox.expand(
      child: RepaintBoundary(
        child: CustomPaint(
          painter: _BranchesPainter(frame: frame),
        ),
      ),
    );
  }
}

class _BranchesPainter extends CustomPainter {
  const _BranchesPainter({required this.frame});

  final LyricFrameState frame;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.width <= 0 || size.height <= 0) return;

    final stemY = size.height * 0.52;

    if (frame.isInstrumental || frame.isInterlude || frame.activeWords.isEmpty) {
      final path = Path()
        ..moveTo(size.width * 0.18, stemY)
        ..cubicTo(
          size.width * 0.38,
          stemY - size.height * 0.04,
          size.width * 0.62,
          stemY + size.height * 0.04,
          size.width * 0.82,
          stemY,
        );
      canvas.drawPath(
        path,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.6
          ..color = Colors.white.withValues(alpha: 0.22),
      );
      return;
    }

    final words = frame.activeWords;
    final count = words.length;
    final startX = size.width * 0.10;
    final endX = size.width * 0.90;
    final minTwig = size.height * 0.16;
    final maxTwig = size.height * 0.24;

    final activeIdx = frame.activeWordIndex.clamp(0, count - 1);
    final progress =
        ((activeIdx + frame.wordProgress) / math.max(1, count)).clamp(0.0, 1.0);
    final headX = startX + (endX - startX) * progress;

    // Base vine stem
    final baseStem = Path()
      ..moveTo(startX, stemY)
      ..cubicTo(
        startX + (endX - startX) * 0.33,
        stemY - 9,
        startX + (endX - startX) * 0.66,
        stemY + 9,
        endX,
        stemY,
      );
    canvas.drawPath(
      baseStem,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.5
        ..color = Colors.white.withValues(alpha: 0.22),
    );

    // Lit active progress stem
    final litStem = Path()
      ..moveTo(startX, stemY)
      ..quadraticBezierTo((startX + headX) * 0.5, stemY - 5, headX, stemY);
    canvas.drawPath(
      litStem,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.2
        ..color = frame.accentColor.withValues(alpha: 0.90),
    );

    for (var i = 0; i < count; i++) {
      final t = (i + 0.5) / count;
      final rootX = startX + (endX - startX) * t;
      final isAbove = i.isEven;
      final ratio = ((i * 37) % 100) / 100.0;
      final twigLen = minTwig + ratio * (maxTwig - minTwig);
      final targetY = (isAbove ? stemY - twigLen : stemY + twigLen)
          .clamp(28.0, size.height - 28.0);
      final targetX = (rootX + (isAbove ? 14 : -14)).clamp(40.0, size.width - 40.0);

      final isPast = i < activeIdx;
      final isCurrent = i == activeIdx;
      final opacity = isCurrent ? 1.0 : (isPast ? 0.48 : 0.20);

      final twig = Path()
        ..moveTo(rootX, stemY)
        ..quadraticBezierTo(
          rootX + (targetX - rootX) * 0.25,
          stemY,
          targetX,
          targetY,
        );
      canvas.drawPath(
        twig,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = isCurrent ? 2.1 : 1.2
          ..color = (isCurrent ? Colors.white : frame.secondaryColor)
              .withValues(alpha: opacity * 0.78),
      );

      if (isCurrent) {
        canvas.drawCircle(
          Offset(targetX, targetY),
          10.0,
          Paint()
            ..color = frame.accentColor.withValues(alpha: 0.28)
            ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 5),
        );
      }

      canvas.drawCircle(
        Offset(targetX, targetY),
        isCurrent ? 4.5 : 2.5,
        Paint()..color = Colors.white.withValues(alpha: opacity),
      );

      final tp = TextPainter(
        text: TextSpan(
          text: words[i].text,
          style: TextStyle(
            fontFamily: frame.lyricFontFamily,
            fontSize: isCurrent ? 18 : 13.5,
            fontWeight: isCurrent ? FontWeight.w700 : FontWeight.w400,
            color: Colors.white.withValues(alpha: opacity),
          ),
        ),
        textDirection: TextDirection.ltr,
      )..layout(maxWidth: size.width * 0.38);

      final labelY = (isAbove ? targetY - tp.height - 6 : targetY + 6)
          .clamp(8.0, math.max(8.0, size.height - tp.height - 8.0))
          .toDouble();
      final labelX =
          (targetX - tp.width * 0.5).clamp(12.0, size.width - tp.width - 12.0).toDouble();
      tp.paint(canvas, Offset(labelX, labelY));
    }
  }

  @override
  bool shouldRepaint(covariant _BranchesPainter oldDelegate) => true;
}
