import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';

import '../lyric_viewport.dart';
import '../spider_man_easter_egg.dart';
import 'lyric_common.dart';

/// Style 11 — Web: Radial + catenary-sagged orb-weaver silk geometry with
/// bass-reactive spoke sway, hub-to-node photon light beams, clamped intersection
/// lyrics, and 4 era-authentic mirrored Spider-Man emblems (`tasm2`, `raimi`,
/// `mcu`, and RGB-glitched `spiderverse`).
class WebSilkLyricStyle extends StatelessWidget {
  const WebSilkLyricStyle({
    super.key,
    required this.frame,
    this.isLandscapeDesk = false,
  });

  final LyricFrameState frame;
  final bool isLandscapeDesk;

  @override
  Widget build(BuildContext context) {
    if (!frame.isInstrumental && !frame.isInterlude && frame.lines.isEmpty) {
      return LyricEmptyOrPlainView(frame: frame);
    }

    return SizedBox.expand(
      child: RepaintBoundary(
        child: CustomPaint(
          painter: _WebSilkPainter(
            frame: frame,
            isLandscapeDesk: isLandscapeDesk,
          ),
        ),
      ),
    );
  }
}

@immutable
class _LegSpec {
  const _LegSpec({
    required this.p0,
    required this.p1,
    required this.p2,
    required this.baseWidth,
    required this.tipWidth,
  });

  final Offset p0;
  final Offset p1;
  final Offset p2;
  final double baseWidth;
  final double tipWidth;
}

@immutable
class _EmblemSpec {
  const _EmblemSpec({
    required this.halfBody,
    required this.legs,
    this.head,
    this.dorsalRidge = false,
    this.sharpKnees = false,
  });

  final List<Offset>? head;
  final List<Offset> halfBody;
  final List<_LegSpec> legs;
  final bool dorsalRidge;
  final bool sharpKnees;
}

const Map<SpiderManEra, _EmblemSpec> _eraEmblems = <SpiderManEra, _EmblemSpec>{
  SpiderManEra.tasm2: _EmblemSpec(
    halfBody: <Offset>[
      Offset(0, -18),
      Offset(4.5, -13),
      Offset(6.2, -7),
      Offset(2.8, -3),
      Offset(7.4, 4),
      Offset(5.5, 16),
      Offset(0, 32),
    ],
    legs: <_LegSpec>[
      _LegSpec(p0: Offset(5.2, -10.5), p1: Offset(13.5, -24), p2: Offset(10.5, -42), baseWidth: 2.3, tipWidth: 0.4),
      _LegSpec(p0: Offset(6.0, -7.5), p1: Offset(22.0, -18), p2: Offset(26.5, -36), baseWidth: 2.3, tipWidth: 0.4),
      _LegSpec(p0: Offset(6.4, -3.5), p1: Offset(25.0, 9), p2: Offset(28.0, 34), baseWidth: 2.4, tipWidth: 0.4),
      _LegSpec(p0: Offset(5.0, 0.5), p1: Offset(17.0, 17), p2: Offset(15.5, 45), baseWidth: 2.4, tipWidth: 0.4),
    ],
  ),
  SpiderManEra.raimi: _EmblemSpec(
    dorsalRidge: true,
    sharpKnees: true,
    halfBody: <Offset>[
      Offset(0, -19),
      Offset(7.2, -13.5),
      Offset(11.4, -6.5),
      Offset(5.0, -1.5),
      Offset(10.2, 6),
      Offset(6.5, 19),
      Offset(0, 39),
    ],
    legs: <_LegSpec>[
      _LegSpec(p0: Offset(8.5, -10.5), p1: Offset(21.5, -26), p2: Offset(15.5, -45.5), baseWidth: 3.6, tipWidth: 0.35),
      _LegSpec(p0: Offset(10.5, -6.5), p1: Offset(32.0, -17.5), p2: Offset(36.5, -33), baseWidth: 3.5, tipWidth: 0.35),
      _LegSpec(p0: Offset(10.0, -2.0), p1: Offset(36.0, 6), p2: Offset(31.5, 34), baseWidth: 3.6, tipWidth: 0.35),
      _LegSpec(p0: Offset(6.8, 2.5), p1: Offset(25.5, 22), p2: Offset(18.5, 47), baseWidth: 3.6, tipWidth: 0.35),
    ],
  ),
  SpiderManEra.mcu: _EmblemSpec(
    head: <Offset>[
      Offset(0, -11.5),
      Offset(4.5, -9.5),
      Offset(5.5, -5),
      Offset(2.6, -2.4),
      Offset(0, -2.4),
    ],
    halfBody: <Offset>[
      Offset(0, 0.2),
      Offset(4.8, 1),
      Offset(6.6, 5.2),
      Offset(5.0, 11.2),
      Offset(0, 16.5),
    ],
    legs: <_LegSpec>[
      _LegSpec(p0: Offset(4.4, -7.2), p1: Offset(11.5, -14.3), p2: Offset(11.5, -22), baseWidth: 2.3, tipWidth: 2.1),
      _LegSpec(p0: Offset(5.2, -4.5), p1: Offset(16.5, -4.5), p2: Offset(20.5, -12.5), baseWidth: 2.3, tipWidth: 2.1),
      _LegSpec(p0: Offset(5.8, 2.2), p1: Offset(17.0, 2.2), p2: Offset(20.5, 11), baseWidth: 2.3, tipWidth: 2.1),
      _LegSpec(p0: Offset(4.6, 6.2), p1: Offset(12.0, 13.6), p2: Offset(12.0, 22.5), baseWidth: 2.3, tipWidth: 2.1),
    ],
  ),
  SpiderManEra.spiderverse: _EmblemSpec(
    sharpKnees: true,
    halfBody: <Offset>[
      Offset(0, -20.5),
      Offset(3.8, -14.5),
      Offset(8.2, -8.5),
      Offset(2.2, -2),
      Offset(8.8, 5.5),
      Offset(3.5, 18),
      Offset(0, 34),
    ],
    legs: <_LegSpec>[
      _LegSpec(p0: Offset(6.4, -10.5), p1: Offset(15.5, -28), p2: Offset(11.0, -47), baseWidth: 2.9, tipWidth: 0.25),
      _LegSpec(p0: Offset(7.5, -7.0), p1: Offset(28.0, -22.5), p2: Offset(39.5, -39), baseWidth: 2.8, tipWidth: 0.25),
      _LegSpec(p0: Offset(7.0, -2.5), p1: Offset(32.0, 8), p2: Offset(39.0, 31), baseWidth: 2.9, tipWidth: 0.25),
      _LegSpec(p0: Offset(4.5, 1.5), p1: Offset(21.5, 22.5), p2: Offset(15.0, 49), baseWidth: 2.9, tipWidth: 0.25),
    ],
  ),
};

class _Spoke {
  const _Spoke(this.angle, this.ux, this.uy);
  final double angle;
  final double ux;
  final double uy;
}

class _WordNode {
  const _WordNode({
    required this.x,
    required this.y,
    required this.angle,
    required this.radius,
    required this.spokeIdx,
    required this.text,
  });

  final double x;
  final double y;
  final double angle;
  final double radius;
  final int spokeIdx;
  final String text;
}

class _WebSilkPainter extends CustomPainter {
  const _WebSilkPainter({
    required this.frame,
    required this.isLandscapeDesk,
  });

  final LyricFrameState frame;
  final bool isLandscapeDesk;

  static const int _spokeCount = 14;
  static const List<double> _spokeJitter = <double>[
    0.025, -0.032, 0.018, -0.022, 0.036, -0.015, 0.028,
    -0.026, 0.014, -0.035, 0.022, -0.019, 0.031, -0.024,
  ];
  static const List<double> _ringFracs = <double>[
    0.13, 0.25, 0.39, 0.54, 0.71, 0.89,
  ];

  static const Color _smRed = Color(0xFFE11D48);
  static const Color _smBlue = Color(0xFF2563EB);
  static const Color _svCyan = Color(0xFF06B6D4);

  static double _hypot(double a, double b) => math.sqrt(a * a + b * b);

  @override
  void paint(Canvas canvas, Size size) {
    final width = size.width;
    final height = size.height;
    if (width <= 0 || height <= 0) return;

    final cx = width * 0.5;
    final cy = height * 0.5;
    final minDim = math.min(width, height);
    final maxR = _hypot(cx, cy) * 1.05;
    final tSec = frame.elapsedSeconds;

    final egg = frame.activeEasterEgg;
    final spiderActive = egg != null;
    final era = egg?.era ?? SpiderManEra.tasm2;

    // 1. Subtle Ambient Radial Glow
    final bgShader = ui.Gradient.radial(
      Offset(cx, cy),
      minDim * 0.58,
      spiderActive
          ? <Color>[
              _smRed.withValues(alpha: 0.08 + frame.smoothBass * 0.08),
              _smBlue.withValues(alpha: 0.04),
              Colors.transparent,
            ]
          : <Color>[
              frame.accentColor.withValues(alpha: 0.065),
              frame.secondaryColor.withValues(alpha: 0.025),
              Colors.transparent,
            ],
      const <double>[0.0, 0.45, 1.0],
    );
    canvas.drawRect(
      Offset.zero & size,
      Paint()..shader = bgShader,
    );

    // 2. Build 14 Organic Anchor Spokes
    final spokes = List<_Spoke>.generate(_spokeCount, (i) {
      final angle = (i / _spokeCount) * math.pi * 2 - math.pi * 0.5 + _spokeJitter[i];
      return _Spoke(angle, math.cos(angle), math.sin(angle));
    });

    // Compute Lyric Intersection Nodes on Mid/Outer Spiral Rings
    final words = frame.activeWords;
    final activeWordIdx = words.isEmpty
        ? -1
        : frame.activeWordIndex.clamp(0, words.length - 1);
    final wordNodes = <_WordNode>[];
    _WordNode? activeNode;

    if (words.isNotEmpty && !frame.isInstrumental && !frame.isInterlude) {
      final usableInnerR = math.max(82.0, minDim * 0.18);
      final usableOuterR = math.max(usableInnerR + 40.0, minDim * 0.40);

      for (var i = 0; i < words.length; i++) {
        final frac = (i + 0.5) / words.length;
        final spokeIdx = (frac * _spokeCount).floor() % _spokeCount;
        final spoke = spokes[spokeIdx];

        final ringChoice = i.isEven ? 4 : 3;
        final baseRadius = usableInnerR +
            ((_ringFracs[ringChoice] - 0.13) / 0.76) * (usableOuterR - usableInnerR);
        final radius = baseRadius.clamp(usableInnerR, minDim * 0.43);

        final node = _WordNode(
          x: cx + spoke.ux * radius,
          y: cy + spoke.uy * radius,
          angle: spoke.angle,
          radius: radius,
          spokeIdx: spokeIdx,
          text: words[i].text,
        );
        wordNodes.add(node);
        if (i == activeWordIdx) {
          activeNode = node;
        }
      }
    }

    // Spider-Verse periodic dimensional glitch burst (deterministic ~every 2.1s or beat)
    var glitchX = 0.0;
    var glitchY = 0.0;
    var showGlitch = false;
    if (era == SpiderManEra.spiderverse && spiderActive) {
      final cycle = tSec % 2.15;
      if (cycle < 0.125 || frame.beat > 0.62) {
        showGlitch = true;
        final osc = math.sin(tSec * 120.0) >= 0 ? 1.0 : -0.7;
        final shiftBase = (5.2 + math.sin(tSec * 41.0).abs() * 2.6) *
            (math.sin(tSec * 17.0) >= 0 ? 1.0 : -1.0);
        glitchX = shiftBase * osc;
        glitchY = math.cos(tSec * 85.0) * 1.5;
      }
    }

    // 3. Radial Anchor Spokes (Hairline silver-grey fading cleanly to black edges)
    final spokeInnerR = math.max(24.0, minDim * 0.045);
    final vibAmp = (frame.smoothBass * 0.6 + frame.beat * 0.8).clamp(0.0, 1.0);

    for (var i = 0; i < _spokeCount; i++) {
      final sp = spokes[i];
      final isActiveSpoke = activeNode != null && activeNode.spokeIdx == i;
      final isGlitchSpoke = showGlitch && (i == 1 || i == 6 || i == 10);
      final vibOffset = isActiveSpoke && vibAmp > 0.01
          ? math.sin(tSec * 52.0) * vibAmp * 2.2
          : 0.0;

      final perpX = -sp.uy;
      final perpY = sp.ux;
      final sx = cx + sp.ux * spokeInnerR;
      final sy = cy + sp.uy * spokeInnerR;
      final ex = cx + sp.ux * maxR;
      final ey = cy + sp.uy * maxR;
      final midX = cx + sp.ux * (minDim * 0.34) + perpX * vibOffset;
      final midY = cy + sp.uy * (minDim * 0.34) + perpY * vibOffset;

      final List<Color> stops;
      final List<double> pos;
      if (isGlitchSpoke) {
        final gc = i.isEven ? _svCyan : _smRed;
        stops = [gc.withValues(alpha: 0.85), gc.withValues(alpha: 0.42), gc.withValues(alpha: 0)];
        pos = const [0.0, 0.5, 1.0];
      } else if (isActiveSpoke) {
        final headC = spiderActive
            ? _smRed.withValues(alpha: 0.55)
            : frame.accentColor.withValues(alpha: 0.52);
        stops = [
          headC,
          const Color(0xFFCBD5E1).withValues(alpha: 0.28),
          const Color(0xFFCBD5E1).withValues(alpha: 0.0),
        ];
        pos = const [0.0, 0.55, 1.0];
      } else {
        stops = [
          const Color(0xFFCBD5E1).withValues(alpha: 0.24),
          const Color(0xFF94A3B8).withValues(alpha: 0.14),
          const Color(0xFF94A3B8).withValues(alpha: 0.0),
        ];
        pos = const [0.0, 0.55, 1.0];
      }

      final path = Path()
        ..moveTo(sx, sy)
        ..quadraticBezierTo(midX, midY, ex, ey);
      canvas.drawPath(
        path,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = isGlitchSpoke ? 1.35 : isActiveSpoke ? 1.0 : 0.72
          ..shader = ui.Gradient.linear(Offset(sx, sy), Offset(ex, ey), stops, pos),
      );
    }

    // 4. Concentric Catenary-Sagged Spiral Web Rings
    final ringBaseR = minDim * 0.53;
    for (var rIdx = 0; rIdx < _ringFracs.length; rIdx++) {
      final ringR = _ringFracs[rIdx] * ringBaseR;
      final outerFade = 1.0 - rIdx / (_ringFracs.length + 0.8);
      final alpha = 0.08 + outerFade * 0.17;

      final ringPath = Path();
      for (var i = 0; i < _spokeCount; i++) {
        final s1 = spokes[i];
        final s2 = spokes[(i + 1) % _spokeCount];
        final p1x = cx + s1.ux * ringR;
        final p1y = cy + s1.uy * ringR;
        final p2x = cx + s2.ux * ringR;
        final p2y = cy + s2.uy * ringR;

        var midAngle = (s1.angle + s2.angle) * 0.5;
        if (s2.angle < s1.angle) midAngle += math.pi;
        final cellSag = 0.84 + ((i * 7 + rIdx * 3) % 5) * 0.012;
        final ctrlR = ringR * cellSag;
        final ctrlX = cx + math.cos(midAngle) * ctrlR;
        final ctrlY = cy + math.sin(midAngle) * ctrlR;

        if (i == 0) ringPath.moveTo(p1x, p1y);
        ringPath.quadraticBezierTo(ctrlX, ctrlY, p2x, p2y);
      }
      ringPath.close();

      canvas.drawPath(
        ringPath,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = rIdx <= 1 ? 0.65 : 0.82
          ..color = const Color(0xFFCBD5E1).withValues(alpha: alpha),
      );
    }

    // 5. Fast Silk Light Pulse Shooting Hub -> Active Word Intersection
    if (activeNode != null) {
      final tPulse = (frame.wordProgress * 1.45).clamp(0.0, 1.0);
      final headDist = math.max(spokeInnerR, activeNode.radius * tPulse);
      final tailDist = math.max(spokeInnerR, headDist - 64.0);
      final ux = math.cos(activeNode.angle);
      final uy = math.sin(activeNode.angle);

      final hx = cx + ux * headDist;
      final hy = cy + uy * headDist;
      final tx = cx + ux * tailDist;
      final ty = cy + uy * tailDist;

      final pulseColor = spiderActive ? _smRed : frame.accentColor;
      final coreColor = spiderActive ? const Color(0xFF60A5FA) : frame.secondaryColor;

      canvas.drawLine(
        Offset(tx, ty),
        Offset(hx, hy),
        Paint()
          ..strokeCap = StrokeCap.round
          ..strokeWidth = 3.8
          ..color = pulseColor.withValues(alpha: 0.35)
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 5),
      );
      canvas.drawLine(
        Offset(tx, ty),
        Offset(hx, hy),
        Paint()
          ..strokeCap = StrokeCap.round
          ..strokeWidth = 1.65
          ..shader = ui.Gradient.linear(
            Offset(tx, ty),
            Offset(hx, hy),
            [
              pulseColor.withValues(alpha: 0),
              pulseColor.withValues(alpha: 0.85),
              coreColor,
            ],
            const [0.0, 0.65, 1.0],
          ),
      );
      canvas.drawCircle(
        Offset(hx, hy),
        2.2,
        Paint()..color = Colors.white,
      );
    }

    // 6. Horizontally-Mirrored Era Spider Emblem at Center Hub
    final emblemScale = (minDim / 560.0).clamp(0.78, 1.22);
    canvas.save();
    canvas.translate(cx + glitchX, cy + glitchY);

    if (era == SpiderManEra.spiderverse && spiderActive) {
      // Cyan chromatic ghost
      canvas.save();
      canvas.translate(showGlitch ? 4.0 : 2.2, showGlitch ? -1.0 : 0.6);
      _drawMirroredSpiderEmblem(
        canvas,
        SpiderManEra.spiderverse,
        emblemScale,
        fillPaint: Paint()..color = _svCyan.withValues(alpha: showGlitch ? 0.72 : 0.42),
      );
      canvas.restore();

      // Crimson dimensional split ghost
      if (showGlitch) {
        canvas.save();
        canvas.translate(-4.0, 1.0);
        _drawMirroredSpiderEmblem(
          canvas,
          SpiderManEra.spiderverse,
          emblemScale,
          fillPaint: Paint()..color = _smRed.withValues(alpha: 0.70),
        );
        canvas.restore();
      }

      final coreBounds = Rect.fromLTRB(
        -32 * emblemScale,
        -36 * emblemScale,
        32 * emblemScale,
        40 * emblemScale,
      );
      final milesCore = Paint()
        ..shader = ui.Gradient.linear(
          coreBounds.topLeft,
          coreBounds.bottomRight,
          const [Color(0xFF1F2937), Color(0xFF111827), Color(0xFF030712)],
          const [0.0, 0.5, 1.0],
        );
      _drawMirroredSpiderEmblem(
        canvas,
        SpiderManEra.spiderverse,
        emblemScale,
        fillPaint: milesCore,
        strokeColor: _smRed,
        outlineWidthOverride: 1.9,
        glowColor: _smRed.withValues(alpha: 0.55 + frame.smoothBass * 0.4),
        glowBlur: 16 + frame.smoothBass * 18,
      );

      if (showGlitch) {
        canvas.drawRect(
          Rect.fromLTWH(-52 * emblemScale, -12 * emblemScale, 104 * emblemScale, 2),
          Paint()..color = _svCyan.withValues(alpha: 0.75),
        );
        canvas.drawRect(
          Rect.fromLTWH(-44 * emblemScale, 9 * emblemScale, 88 * emblemScale, 2.5),
          Paint()..color = _smRed.withValues(alpha: 0.8),
        );
      }
    } else if (era == SpiderManEra.raimi) {
      final bounds = Rect.fromLTRB(
        -34 * emblemScale,
        -40 * emblemScale,
        34 * emblemScale,
        42 * emblemScale,
      );
      final raimiMetal = Paint()
        ..shader = ui.Gradient.linear(
          bounds.topLeft,
          bounds.bottomRight,
          const [
            Color(0xFF64748B),
            Color(0xFFCBD5E1),
            Color(0xFFE2E8F0),
            Color(0xFF94A3B8),
            Color(0xFF475569),
          ],
          const [0.0, 0.28, 0.5, 0.76, 1.0],
        );
      _drawMirroredSpiderEmblem(
        canvas,
        SpiderManEra.raimi,
        emblemScale,
        fillPaint: raimiMetal,
        strokeColor: Colors.white.withValues(alpha: 0.45),
        glowColor: _smRed.withValues(alpha: 0.45 + frame.smoothBass * 0.45),
        glowBlur: 15 + frame.smoothBass * 20,
      );
    } else if (era == SpiderManEra.mcu) {
      final bounds = Rect.fromLTRB(
        -24 * emblemScale,
        -26 * emblemScale,
        24 * emblemScale,
        28 * emblemScale,
      );
      final mcuMetal = Paint()
        ..shader = ui.Gradient.linear(
          bounds.topLeft,
          bounds.bottomRight,
          const [
            Color(0xFFCBD5E1),
            Color(0xFFF8FAFC),
            Color(0xFFE2E8F0),
            Color(0xFF94A3B8),
          ],
          const [0.0, 0.45, 0.7, 1.0],
        );
      _drawMirroredSpiderEmblem(
        canvas,
        SpiderManEra.mcu,
        emblemScale,
        fillPaint: mcuMetal,
        strokeColor: Colors.white.withValues(alpha: 0.55),
        glowColor: frame.beat > 0.45
            ? _smBlue.withValues(alpha: 0.8)
            : _smRed.withValues(alpha: 0.4 + frame.smoothBass * 0.42),
        glowBlur: 14 + frame.smoothBass * 16,
      );
    } else {
      final bounds = Rect.fromLTRB(
        -32 * emblemScale,
        -36 * emblemScale,
        32 * emblemScale,
        40 * emblemScale,
      );
      final tasmMetal = Paint()
        ..shader = ui.Gradient.linear(
          bounds.topLeft,
          bounds.bottomRight,
          const [
            Color(0xFF94A3B8),
            Color(0xFFE2E8F0),
            Color(0xFFF8FAFC),
            Color(0xFFCBD5E1),
            Color(0xFF64748B),
          ],
          const [0.0, 0.28, 0.5, 0.75, 1.0],
        );
      _drawMirroredSpiderEmblem(
        canvas,
        SpiderManEra.tasm2,
        emblemScale,
        fillPaint: tasmMetal,
        strokeColor: Colors.white.withValues(alpha: 0.42),
        glowColor: (spiderActive ? _smRed : frame.accentColor)
            .withValues(alpha: spiderActive ? 0.45 + frame.smoothBass * 0.4 : 0.24 + frame.smoothBass * 0.22),
        glowBlur: spiderActive ? 14 + frame.smoothBass * 18 : 10 + frame.smoothBass * 10,
      );
    }
    canvas.restore();

    // 7. Web Intersection Lyric Words + Knot Beads with Boundary Clamping
    for (var idx = 0; idx < wordNodes.length; idx++) {
      final node = wordNodes[idx];
      final isCurrent = idx == activeWordIdx;
      final isPast = idx < activeWordIdx;

      if (isCurrent) {
        final glowColor = spiderActive ? _smRed : frame.accentColor;
        canvas.drawCircle(
          Offset(node.x, node.y),
          7,
          Paint()
            ..color = glowColor.withValues(alpha: 0.55)
            ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 6),
        );
        canvas.drawCircle(
          Offset(node.x, node.y),
          3.6,
          Paint()..color = spiderActive ? const Color(0xFFFF4D6D) : frame.accentColor,
        );
      } else if (isPast) {
        canvas.drawCircle(
          Offset(node.x, node.y),
          2.0,
          Paint()..color = const Color(0xFFE2E8F0).withValues(alpha: 0.55),
        );
      } else {
        canvas.drawCircle(
          Offset(node.x, node.y),
          1.4,
          Paint()..color = const Color(0xFFCBD5E1).withValues(alpha: 0.25),
        );
      }

      final labelDist = isCurrent ? 24.0 : 18.0;
      final rawLx = node.x + math.cos(node.angle) * labelDist;
      final rawLy = node.y + math.sin(node.angle) * labelDist;
      final double ly =
          rawLy.clamp(28.0, math.max(28.0, height - 28.0)).toDouble();

      final double fontSize;
      final FontWeight weight;
      final double safeInset;
      if (isCurrent) {
        final popScale = 1.0 + math.sin(frame.wordProgress.clamp(0.0, 1.0) * math.pi) * 0.28;
        fontSize = (isLandscapeDesk ? 24.0 : 21.0) * popScale;
        weight = FontWeight.w700;
        safeInset = 24.0;
      } else if (isPast) {
        fontSize = 15.0;
        weight = FontWeight.w500;
        safeInset = 18.0;
      } else {
        fontSize = 13.5;
        weight = FontWeight.w400;
        safeInset = 18.0;
      }

      final baseStyle = TextStyle(
        fontFamily: frame.lyricFontFamily,
        fontSize: fontSize,
        fontWeight: weight,
        color: isCurrent
            ? Colors.white
            : Colors.white.withValues(alpha: isPast ? 0.72 : 0.36),
      );
      final tp = TextPainter(
        text: TextSpan(text: node.text, style: baseStyle),
        textDirection: TextDirection.ltr,
      )..layout();

      final halfW = tp.width * 0.5;
      final double minSafeX = halfW + safeInset;
      final double maxSafeX =
          math.max(minSafeX, width - halfW - safeInset).toDouble();
      final double lxBase = rawLx.clamp(minSafeX, maxSafeX).toDouble();
      final lx = era == SpiderManEra.spiderverse && spiderActive && showGlitch
          ? lxBase + glitchX * 0.85
          : lxBase;

      if (isCurrent && era == SpiderManEra.spiderverse && spiderActive) {
        final splitOffset = showGlitch ? 5.0 : 3.4;
        _paintTextAt(
          canvas,
          node.text,
          baseStyle.copyWith(color: _smRed.withValues(alpha: 0.92)),
          Offset(lx - splitOffset, ly + 0.5),
        );
        _paintTextAt(
          canvas,
          node.text,
          baseStyle.copyWith(color: _svCyan.withValues(alpha: 0.92)),
          Offset(lx + splitOffset, ly - 0.5),
        );
        _paintTextAt(
          canvas,
          node.text,
          baseStyle.copyWith(
            color: Colors.white,
            shadows: const [Shadow(color: Color(0xA6FFFFFF), blurRadius: 10)],
          ),
          Offset(lx, ly),
        );
      } else if (isCurrent && spiderActive) {
        _paintTextAt(
          canvas,
          node.text,
          baseStyle.copyWith(
            foreground: Paint()
              ..shader = ui.Gradient.linear(
                Offset(lx - 26, ly - 10),
                Offset(lx + 26, ly + 10),
                const [Color(0xFFFF4D6D), Color(0xFF60A5FA)],
              ),
            color: null,
            shadows: const [
              Shadow(color: Color(0xD9E11D48), blurRadius: 14),
              Shadow(color: Color(0xB32563EB), blurRadius: 8),
            ],
          ),
          Offset(lx, ly),
        );
      } else if (isCurrent) {
        _paintTextAt(
          canvas,
          node.text,
          baseStyle.copyWith(
            shadows: [
              Shadow(
                color: frame.accentColor.withValues(alpha: 0.72),
                blurRadius: 12,
              ),
            ],
          ),
          Offset(lx, ly),
        );
      } else {
        tp.paint(canvas, Offset(lx - halfW, ly - tp.height * 0.5));
      }
    }
  }

  void _paintTextAt(Canvas canvas, String text, TextStyle style, Offset center) {
    final tp = TextPainter(
      text: TextSpan(text: text, style: style),
      textDirection: TextDirection.ltr,
    )..layout();
    tp.paint(canvas, Offset(center.dx - tp.width * 0.5, center.dy - tp.height * 0.5));
  }

  void _drawMirroredSpiderEmblem(
    Canvas canvas,
    SpiderManEra era,
    double scale, {
    required Paint fillPaint,
    Color? strokeColor,
    double? outlineWidthOverride,
    Color? glowColor,
    double glowBlur = 0,
  }) {
    final spec = _eraEmblems[era]!;
    final outlineWidth = (outlineWidthOverride ?? 0.7) / math.max(0.5, scale);

    canvas.save();
    canvas.scale(scale, scale);

    if (glowColor != null && glowBlur > 0) {
      final glowPaint = Paint()
        ..color = glowColor
        ..maskFilter = MaskFilter.blur(BlurStyle.normal, glowBlur / scale);
      if (spec.head != null) {
        _drawSymmetricPolygon(canvas, spec.head!, glowPaint, null, outlineWidth);
      }
      _drawSymmetricPolygon(canvas, spec.halfBody, glowPaint, null, outlineWidth);
    }

    if (spec.head != null) {
      _drawSymmetricPolygon(canvas, spec.head!, fillPaint, strokeColor, outlineWidth);
    }
    _drawSymmetricPolygon(canvas, spec.halfBody, fillPaint, strokeColor, outlineWidth);

    if (spec.dorsalRidge) {
      canvas.drawLine(
        const Offset(0, -17.5),
        const Offset(0, 36.5),
        Paint()
          ..color = Colors.white.withValues(alpha: 0.52)
          ..strokeWidth = 0.85 / math.max(0.5, scale),
      );
    }

    void renderHalfLegs() {
      for (final leg in spec.legs) {
        final midW = (leg.baseWidth + leg.tipWidth) * 0.52;
        _drawTaperedSegment(canvas, leg.p0, leg.p1, leg.baseWidth, midW, fillPaint);
        _drawTaperedSegment(canvas, leg.p1, leg.p2, midW, leg.tipWidth, fillPaint);

        if (strokeColor != null && outlineWidthOverride != null && outlineWidthOverride > 1.0) {
          final legPath = Path()
            ..moveTo(leg.p0.dx, leg.p0.dy)
            ..lineTo(leg.p1.dx, leg.p1.dy)
            ..lineTo(leg.p2.dx, leg.p2.dy);
          canvas.drawPath(
            legPath,
            Paint()
              ..style = PaintingStyle.stroke
              ..color = strokeColor
              ..strokeWidth = outlineWidth
              ..strokeJoin = StrokeJoin.miter,
          );
        }

        if (spec.sharpKnees) {
          canvas.drawCircle(leg.p1, midW * 0.44, fillPaint);
        }
      }
    }

    renderHalfLegs();
    canvas.save();
    canvas.scale(-1.0, 1.0);
    renderHalfLegs();
    canvas.restore();

    canvas.restore();
  }

  void _drawSymmetricPolygon(
    Canvas canvas,
    List<Offset> rightPts,
    Paint fillPaint,
    Color? strokeColor,
    double outlineWidth,
  ) {
    final path = Path()..moveTo(rightPts[0].dx, rightPts[0].dy);
    for (var i = 1; i < rightPts.length; i++) {
      path.lineTo(rightPts[i].dx, rightPts[i].dy);
    }
    for (var i = rightPts.length - 1; i >= 0; i--) {
      if ((i == rightPts.length - 1 || i == 0) && rightPts[i].dx == 0) {
        continue;
      }
      path.lineTo(-rightPts[i].dx, rightPts[i].dy);
    }
    path.close();
    canvas.drawPath(path, fillPaint);

    if (strokeColor != null) {
      canvas.drawPath(
        path,
        Paint()
          ..style = PaintingStyle.stroke
          ..color = strokeColor
          ..strokeWidth = outlineWidth
          ..strokeJoin = StrokeJoin.miter,
      );
    }
  }

  void _drawTaperedSegment(
    Canvas canvas,
    Offset a,
    Offset b,
    double w1,
    double w2,
    Paint fillPaint,
  ) {
    final dx = b.dx - a.dx;
    final dy = b.dy - a.dy;
    final len = _hypot(dx, dy);
    if (len < 0.001) return;
    final nx = -dy / len;
    final ny = dx / len;

    final path = Path()
      ..moveTo(a.dx + nx * w1 * 0.5, a.dy + ny * w1 * 0.5)
      ..lineTo(b.dx + nx * w2 * 0.5, b.dy + ny * w2 * 0.5)
      ..lineTo(b.dx - nx * w2 * 0.5, b.dy - ny * w2 * 0.5)
      ..lineTo(a.dx - nx * w1 * 0.5, a.dy - ny * w1 * 0.5)
      ..close();
    canvas.drawPath(path, fillPaint);
  }

  @override
  bool shouldRepaint(covariant _WebSilkPainter oldDelegate) => true;
}
