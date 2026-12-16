import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../../../core/theme/oled_tokens.dart';
import '../lyric_viewport.dart';
import 'lyric_common.dart';

/// Style 1 — Ship: Vertical centered word-stack spotlight where the active word
/// pops inside a high-contrast pill box over gentle translucent swells.
class ShipLyricStyle extends StatelessWidget {
  const ShipLyricStyle({
    super.key,
    required this.frame,
    this.isLandscapeDesk = false,
  });

  final LyricFrameState frame;
  final bool isLandscapeDesk;

  @override
  Widget build(BuildContext context) {
    if (frame.isInstrumental || frame.isInterlude) {
      return LyricInterludeDots(
        progress: frame.interludeProgress,
        color: frame.accentColor,
      );
    }
    final words = frame.activeWords;
    if (words.isEmpty) {
      return LyricEmptyOrPlainView(frame: frame);
    }

    final cluster = visibleWordCluster(words, frame.activeWordIndex);
    final activeIdx = frame.activeWordIndex.clamp(0, words.length - 1);
    final emphIdx = pickEmphaticWordIndex(words);
    final sec = frame.elapsedSeconds;

    return Stack(
      children: [
        Positioned.fill(
          child: CustomPaint(
            painter: _ShipWavePainter(
              sec: sec,
              energy: frame.smoothEnergy,
              accent: frame.accentColor,
            ),
          ),
        ),
        Center(
          child: Transform(
            alignment: Alignment.center,
            transform: Matrix4.identity()
              ..rotateZ((-2.2 + math.sin(sec * 0.45) * 0.9) * math.pi / 180.0),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 24),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: cluster.map((entry) {
                  final idx = entry.index;
                  final isCurrent = idx == activeIdx;
                  final isPast = idx < activeIdx;
                  final isFuture = idx > activeIdx;
                  final isEmph = idx == emphIdx || isCurrent;
                  final bobY = isCurrent ? math.sin(sec * 2.1) * 2.5 : 0.0;

                  return AnimatedOpacity(
                    duration: const Duration(milliseconds: 180),
                    opacity: isCurrent
                        ? 1.0
                        : isPast
                            ? 0.62
                            : 0.24,
                    child: Transform.translate(
                      offset: Offset(0, bobY),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(vertical: 3),
                        child: isCurrent && isEmph
                            ? Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 14,
                                  vertical: 4,
                                ),
                                decoration: BoxDecoration(
                                  color: Colors.white,
                                  borderRadius: BorderRadius.circular(4),
                                  boxShadow: [
                                    BoxShadow(
                                      color: frame.accentColor.withValues(
                                        alpha: 0.35,
                                      ),
                                      blurRadius: 18,
                                    ),
                                  ],
                                ),
                                child: Text(
                                  entry.word.text,
                                  textAlign: TextAlign.center,
                                  style: TextStyle(
                                    fontSize: isLandscapeDesk ? 34 : 30,
                                    fontWeight: FontWeight.w800,
                                    letterSpacing: -0.5,
                                    color: OledTokens.oledBlack,
                                  ),
                                ),
                              )
                            : Text(
                                entry.word.text,
                                textAlign: TextAlign.center,
                                style: TextStyle(
                                  fontSize: isCurrent
                                      ? (isLandscapeDesk ? 32 : 28)
                                      : isFuture
                                          ? 18
                                          : 22,
                                  fontWeight: isCurrent
                                      ? FontWeight.w700
                                      : FontWeight.w500,
                                  color: Colors.white,
                                ),
                              ),
                      ),
                    ),
                  );
                }).toList(),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

class _ShipWavePainter extends CustomPainter {
  const _ShipWavePainter({
    required this.sec,
    required this.energy,
    required this.accent,
  });

  final double sec;
  final double energy;
  final Color accent;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.width <= 0 || size.height <= 0) return;
    final eMod = 1.0 + energy * 0.45;
    final configs = [
      (baseY: 0.54, amp: 9.0 * eMod, freq: 0.008, speed: 0.7, alpha: 0.09),
      (baseY: 0.66, amp: 13.0 * eMod, freq: 0.011, speed: -0.95, alpha: 0.14),
      (baseY: 0.78, amp: 16.0 * eMod, freq: 0.013, speed: 1.2, alpha: 0.18),
    ];

    for (final cfg in configs) {
      final path = Path();
      final y0 = size.height * cfg.baseY;
      path.moveTo(0, size.height);
      path.lineTo(0, y0);
      for (var x = 0.0; x <= size.width; x += 12) {
        final y = y0 +
            math.sin(x * cfg.freq + sec * cfg.speed) * cfg.amp +
            math.cos(x * cfg.freq * 0.5 - sec * 0.4) * (cfg.amp * 0.35);
        path.lineTo(x, y);
      }
      path.lineTo(size.width, size.height);
      path.close();

      canvas.drawPath(
        path,
        Paint()..color = accent.withValues(alpha: cfg.alpha * 0.25),
      );
      canvas.drawPath(
        path,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.3
          ..color = Colors.white.withValues(alpha: cfg.alpha),
      );
    }
  }

  @override
  bool shouldRepaint(covariant _ShipWavePainter oldDelegate) {
    return oldDelegate.sec != sec ||
        oldDelegate.energy != energy ||
        oldDelegate.accent != accent;
  }
}
