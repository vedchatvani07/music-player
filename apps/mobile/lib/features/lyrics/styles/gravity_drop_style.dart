import 'dart:math' as math;

import 'package:flutter/physics.dart';
import 'package:material_ui/material_ui.dart';

import '../lyric_viewport.dart';
import 'lyric_common.dart';

/// Style 9 — Gravity Drop: Active words fall onto a lit accent stage floor via
/// Flutter `SpringSimulation(mass: 1.0, stiffness: 220, damping: 16)` with slight
/// staggered tilts (`±3°`), while the outgoing line drops smoothly below.
class GravityDropLyricStyle extends StatelessWidget {
  const GravityDropLyricStyle({
    super.key,
    required this.frame,
    this.isLandscapeDesk = false,
  });

  final LyricFrameState frame;
  final bool isLandscapeDesk;

  static final SpringSimulation _dropSpring = SpringSimulation(
    const SpringDescription(mass: 1.0, stiffness: 220.0, damping: 16.0),
    -110.0,
    0.0,
    0.0,
  );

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

    final activeLine = frame.activeLine;
    final rawLineDurationSec =
        activeLine != null && activeLine.endMs > activeLine.startMs
            ? (activeLine.endMs - activeLine.startMs) / 1000.0
            : 2.5;
    final lineElapsedSec = (activeLine != null && frame.positionMs >= activeLine.startMs)
        ? math.max(
            (frame.positionMs - activeLine.startMs) / 1000.0,
            frame.lineProgress * rawLineDurationSec,
          )
        : frame.lineProgress * rawLineDurationSec;
    final prevLine =
        frame.activeLineIndex > 0 ? frame.lines[frame.activeLineIndex - 1] : null;
    // Floor impact flash peaks briefly right as words land (~0.18s-0.36s after drop).
    final impactBoost = lineElapsedSec >= 0.14 && lineElapsedSec <= 0.48
        ? math.sin(((lineElapsedSec - 0.14) / 0.34) * math.pi) * 0.45
        : 0.0;

    // Outgoing line falls under gravity during first 450ms of new line.
    final exitProgress = (lineElapsedSec / 0.45).clamp(0.0, 1.0);
    final showExiting = prevLine != null && lineElapsedSec < 0.45;
    final exitDropY = 0.5 * 1400.0 * lineElapsedSec * lineElapsedSec;
    final fontSize = isLandscapeDesk ? 32.0 : 27.0;

    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            SizedBox(
              height: 150,
              child: Stack(
                alignment: Alignment.bottomCenter,
                clipBehavior: Clip.none,
                children: [
                  if (showExiting)
                    Transform.translate(
                      offset: Offset(0, exitDropY),
                      child: Opacity(
                        opacity: (1.0 - exitProgress).clamp(0.0, 1.0),
                        child: Text(
                          prevLine.text,
                          textAlign: TextAlign.center,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: fontSize * 0.85,
                            fontWeight: FontWeight.w700,
                            color: Colors.white54,
                          ),
                        ),
                      ),
                    ),
                  Wrap(
                    alignment: WrapAlignment.center,
                    spacing: 10,
                    runSpacing: 8,
                    children: List<Widget>.generate(words.length, (idx) {
                      final delaySec = idx * 0.045;
                      final localT = math.max(0.0, lineElapsedSec - delaySec);
                      final visible = lineElapsedSec >= delaySec;
                      final yOffset = visible ? _dropSpring.x(localT) : -110.0;
                      final tiltDir = idx.isEven ? -1.0 : 1.0;
                      final maxTiltDeg = 2.4 + (idx % 2) * 0.6; // within ±3°
                      final settleT = (localT / 0.42).clamp(0.0, 1.0);
                      final angleRad =
                          tiltDir * maxTiltDeg * (1.0 - settleT) * math.pi / 180.0;
                      final isCurrent = idx == frame.activeWordIndex;

                      return Opacity(
                        opacity: visible ? 1.0 : 0.0,
                        child: Transform.translate(
                          offset: Offset(0, yOffset),
                          child: Transform.rotate(
                            angle: angleRad,
                            child: Text(
                              words[idx].text,
                              style: TextStyle(
                                fontSize: fontSize,
                                fontWeight: isCurrent
                                    ? FontWeight.w800
                                    : FontWeight.w600,
                                color: isCurrent
                                    ? Colors.white
                                    : Colors.white.withValues(alpha: 0.78),
                                shadows: isCurrent
                                    ? [
                                        Shadow(
                                          color: frame.accentColor
                                              .withValues(alpha: 0.55),
                                          blurRadius: 12,
                                        ),
                                      ]
                                    : null,
                              ),
                            ),
                          ),
                        ),
                      );
                    }),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 10),
            Container(
              width: 240,
              height: 2,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(2),
                gradient: LinearGradient(
                  colors: [
                    Colors.transparent,
                    frame.accentColor.withValues(
                      alpha: (0.40 + frame.beat * 0.45 + impactBoost).clamp(0.0, 1.0),
                    ),
                    Colors.transparent,
                  ],
                ),
                boxShadow: [
                  BoxShadow(
                    color: frame.accentColor.withValues(
                      alpha: (0.45 + impactBoost).clamp(0.0, 1.0),
                    ),
                    blurRadius: 14 + impactBoost * 14,
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
