import 'dart:math' as math;

import 'package:flutter/scheduler.dart';
import 'package:material_ui/material_ui.dart';

import '../lyric_viewport.dart';
import 'lyric_common.dart';

/// Immutable astronomical star-chart silhouette matching Desktop's
/// `REAL_CONSTELLATIONS` catalog 1:1.
@immutable
class ConstellationDef {
  const ConstellationDef({
    required this.id,
    required this.name,
    required this.subtitle,
    required this.stars,
    required this.edges,
    this.magnitudes = const <double>[],
  });

  final String id;
  final String name;
  final String subtitle;
  final List<Offset> stars;
  final List<(int, int)> edges;
  final List<double> magnitudes;

  /// Deterministic star radius multiplier for star [index] (subtle primary vs
  /// secondary star hierarchy).
  double starScaleAt(int index) {
    if (index < magnitudes.length) return magnitudes[index];
    return index == 0 ? 1.25 : (index % 3 == 0 ? 1.12 : 0.92);
  }
}

/// Complete 25-constellation astronomical catalog ported 1:1 from Desktop
/// (`packages/ui/src/lyrics/styles/constellations.ts`).
const List<ConstellationDef> kRealConstellations = <ConstellationDef>[
  // ── Short (3–5 stars) ────────────────────────────────────────────────────────
  ConstellationDef(
    id: 'crux',
    name: 'CRUX',
    subtitle: 'Southern Cross',
    stars: [
      Offset(0.50, 0.22),
      Offset(0.50, 0.78),
      Offset(0.32, 0.46),
      Offset(0.68, 0.46),
      Offset(0.58, 0.58),
    ],
    edges: [(0, 1), (2, 3), (0, 2), (2, 1), (1, 3), (3, 0)],
    magnitudes: [1.3, 1.35, 1.2, 1.15, 0.85],
  ),
  ConstellationDef(
    id: 'fornax',
    name: 'FORNAX',
    subtitle: 'Furnace',
    stars: [
      Offset(0.30, 0.35),
      Offset(0.44, 0.42),
      Offset(0.58, 0.52),
      Offset(0.70, 0.65),
    ],
    edges: [(0, 1), (1, 2), (2, 3)],
  ),
  ConstellationDef(
    id: 'indus',
    name: 'INDUS',
    subtitle: 'Indian',
    stars: [
      Offset(0.35, 0.25),
      Offset(0.42, 0.45),
      Offset(0.58, 0.55),
      Offset(0.65, 0.75),
    ],
    edges: [(0, 1), (1, 2), (2, 3)],
  ),
  ConstellationDef(
    id: 'equuleus',
    name: 'EQUULEUS',
    subtitle: 'Little Horse',
    stars: [
      Offset(0.42, 0.32),
      Offset(0.58, 0.32),
      Offset(0.64, 0.62),
      Offset(0.36, 0.62),
    ],
    edges: [(0, 1), (1, 2), (2, 3), (3, 0)],
  ),
  ConstellationDef(
    id: 'leo_minor',
    name: 'LEO MINOR',
    subtitle: 'Lion Cub',
    stars: [
      Offset(0.32, 0.52),
      Offset(0.50, 0.35),
      Offset(0.62, 0.52),
      Offset(0.75, 0.44),
    ],
    edges: [(0, 1), (1, 2), (2, 0), (2, 3)],
  ),
  ConstellationDef(
    id: 'corvus',
    name: 'CORVUS',
    subtitle: 'Crow',
    stars: [
      Offset(0.38, 0.34),
      Offset(0.62, 0.34),
      Offset(0.66, 0.64),
      Offset(0.34, 0.60),
      Offset(0.75, 0.72),
    ],
    edges: [(0, 1), (1, 2), (2, 3), (3, 0), (2, 4)],
  ),
  ConstellationDef(
    id: 'delphinus',
    name: 'DELPHINUS',
    subtitle: 'Dolphin',
    stars: [
      Offset(0.45, 0.30),
      Offset(0.58, 0.38),
      Offset(0.52, 0.52),
      Offset(0.39, 0.44),
      Offset(0.32, 0.68),
    ],
    edges: [(0, 1), (1, 2), (2, 3), (3, 0), (2, 4)],
  ),
  ConstellationDef(
    id: 'dorado',
    name: 'DORADO',
    subtitle: 'Swordfish',
    stars: [
      Offset(0.26, 0.48),
      Offset(0.40, 0.36),
      Offset(0.55, 0.52),
      Offset(0.68, 0.40),
      Offset(0.80, 0.54),
    ],
    edges: [(0, 1), (1, 2), (2, 3), (3, 4)],
  ),
  ConstellationDef(
    id: 'hydrus',
    name: 'HYDRUS',
    subtitle: 'Lesser Water Snake',
    stars: [
      Offset(0.32, 0.28),
      Offset(0.48, 0.36),
      Offset(0.44, 0.54),
      Offset(0.60, 0.62),
      Offset(0.74, 0.72),
    ],
    edges: [(0, 1), (1, 2), (2, 3), (3, 4)],
  ),

  // ── Medium (6–9 stars) ───────────────────────────────────────────────────────
  ConstellationDef(
    id: 'corona_australis',
    name: 'CORONA AUSTRALIS',
    subtitle: 'Southern Crown',
    stars: [
      Offset(0.28, 0.54),
      Offset(0.35, 0.64),
      Offset(0.45, 0.68),
      Offset(0.55, 0.68),
      Offset(0.65, 0.64),
      Offset(0.72, 0.54),
      Offset(0.50, 0.50),
    ],
    edges: [(0, 1), (1, 2), (2, 3), (3, 4), (4, 5)],
  ),
  ConstellationDef(
    id: 'corona_borealis',
    name: 'CORONA BOREALIS',
    subtitle: 'Northern Crown',
    stars: [
      Offset(0.26, 0.46),
      Offset(0.34, 0.58),
      Offset(0.44, 0.64),
      Offset(0.50, 0.66),
      Offset(0.56, 0.64),
      Offset(0.66, 0.58),
      Offset(0.74, 0.46),
    ],
    edges: [(0, 1), (1, 2), (2, 3), (3, 4), (4, 5), (5, 6)],
    magnitudes: [0.95, 1.0, 1.05, 1.32, 1.0, 0.95, 0.9],
  ),
  ConstellationDef(
    id: 'crater',
    name: 'CRATER',
    subtitle: 'Cup',
    stars: [
      Offset(0.32, 0.34),
      Offset(0.68, 0.34),
      Offset(0.62, 0.58),
      Offset(0.38, 0.58),
      Offset(0.50, 0.58),
      Offset(0.50, 0.74),
      Offset(0.42, 0.74),
    ],
    edges: [(0, 1), (1, 2), (2, 3), (3, 0), (4, 5), (5, 6)],
  ),
  ConstellationDef(
    id: 'cygnus',
    name: 'CYGNUS',
    subtitle: 'Swan',
    stars: [
      Offset(0.50, 0.20), // Deneb
      Offset(0.50, 0.50), // Sadr
      Offset(0.50, 0.80), // Albireo
      Offset(0.24, 0.46),
      Offset(0.76, 0.46),
      Offset(0.16, 0.42),
      Offset(0.84, 0.42),
    ],
    edges: [(0, 1), (1, 2), (3, 1), (1, 4), (5, 3), (4, 6)],
    magnitudes: [1.38, 1.2, 1.24, 1.05, 1.05, 0.9, 0.9],
  ),
  ConstellationDef(
    id: 'grus',
    name: 'GRUS',
    subtitle: 'Crane',
    stars: [
      Offset(0.50, 0.18),
      Offset(0.48, 0.36),
      Offset(0.46, 0.54),
      Offset(0.58, 0.62),
      Offset(0.28, 0.46),
      Offset(0.18, 0.42),
      Offset(0.68, 0.72),
      Offset(0.78, 0.80),
    ],
    edges: [(0, 1), (1, 2), (2, 3), (2, 4), (4, 5), (3, 6), (6, 7)],
  ),
  ConstellationDef(
    id: 'horologium',
    name: 'HOROLOGIUM',
    subtitle: 'Pendulum Clock',
    stars: [
      Offset(0.46, 0.22),
      Offset(0.54, 0.22),
      Offset(0.50, 0.34),
      Offset(0.50, 0.54),
      Offset(0.44, 0.72),
      Offset(0.56, 0.72),
    ],
    edges: [(0, 1), (0, 2), (1, 2), (2, 3), (3, 4), (3, 5)],
  ),
  ConstellationDef(
    id: 'lacerta',
    name: 'LACERTA',
    subtitle: 'Lizard',
    stars: [
      Offset(0.36, 0.22),
      Offset(0.44, 0.34),
      Offset(0.38, 0.48),
      Offset(0.52, 0.56),
      Offset(0.46, 0.68),
      Offset(0.58, 0.76),
      Offset(0.64, 0.82),
    ],
    edges: [(0, 1), (1, 2), (2, 3), (3, 4), (4, 5), (5, 6)],
  ),
  ConstellationDef(
    id: 'leo',
    name: 'LEO',
    subtitle: 'Lion',
    stars: [
      Offset(0.72, 0.32), // Regulus
      Offset(0.66, 0.22),
      Offset(0.56, 0.26),
      Offset(0.54, 0.38), // Algieba
      Offset(0.46, 0.48),
      Offset(0.46, 0.64),
      Offset(0.24, 0.64), // Denebola
      Offset(0.18, 0.52),
      Offset(0.38, 0.48),
    ],
    edges: [(0, 1), (1, 2), (2, 3), (3, 4), (4, 5), (5, 6), (6, 7), (7, 8), (8, 4)],
    magnitudes: [1.38, 1.0, 0.95, 1.18, 1.0, 0.95, 1.28, 0.9, 0.95],
  ),
  ConstellationDef(
    id: 'lepus',
    name: 'LEPUS',
    subtitle: 'Hare',
    stars: [
      Offset(0.40, 0.24),
      Offset(0.52, 0.22),
      Offset(0.44, 0.38),
      Offset(0.56, 0.38),
      Offset(0.36, 0.54),
      Offset(0.64, 0.54),
      Offset(0.40, 0.72),
      Offset(0.60, 0.72),
    ],
    edges: [(0, 2), (1, 3), (2, 3), (2, 4), (3, 5), (4, 6), (5, 7), (6, 7)],
  ),
  ConstellationDef(
    id: 'libra',
    name: 'LIBRA',
    subtitle: 'Balance',
    stars: [
      Offset(0.50, 0.30),
      Offset(0.32, 0.44),
      Offset(0.68, 0.44),
      Offset(0.40, 0.68),
      Offset(0.60, 0.68),
      Offset(0.50, 0.52),
    ],
    edges: [(0, 1), (0, 2), (1, 3), (2, 4), (1, 5), (2, 5)],
  ),
  ConstellationDef(
    id: 'lupus',
    name: 'LUPUS',
    subtitle: 'Wolf',
    stars: [
      Offset(0.34, 0.28),
      Offset(0.42, 0.22),
      Offset(0.50, 0.34),
      Offset(0.58, 0.44),
      Offset(0.66, 0.56),
      Offset(0.56, 0.70),
      Offset(0.42, 0.68),
      Offset(0.36, 0.52),
    ],
    edges: [(0, 1), (1, 2), (2, 3), (3, 4), (4, 5), (5, 6), (6, 7), (7, 2)],
  ),

  // ── Long (10+ stars) ─────────────────────────────────────────────────────────
  ConstellationDef(
    id: 'draco',
    name: 'DRACO',
    subtitle: 'Dragon',
    stars: [
      Offset(0.28, 0.24),
      Offset(0.38, 0.20),
      Offset(0.42, 0.30),
      Offset(0.32, 0.34),
      Offset(0.46, 0.42),
      Offset(0.58, 0.38),
      Offset(0.68, 0.46),
      Offset(0.72, 0.58),
      Offset(0.62, 0.68),
      Offset(0.48, 0.68),
      Offset(0.36, 0.74),
      Offset(0.24, 0.78),
    ],
    edges: [
      (0, 1), (1, 2), (2, 3), (3, 0),
      (2, 4), (4, 5), (5, 6), (6, 7),
      (7, 8), (8, 9), (9, 10), (10, 11),
    ],
  ),
  ConstellationDef(
    id: 'eridanus',
    name: 'ERIDANUS',
    subtitle: 'Mythical River',
    stars: [
      Offset(0.68, 0.20),
      Offset(0.58, 0.26),
      Offset(0.52, 0.36),
      Offset(0.62, 0.44),
      Offset(0.66, 0.54),
      Offset(0.54, 0.58),
      Offset(0.42, 0.54),
      Offset(0.34, 0.62),
      Offset(0.36, 0.72),
      Offset(0.46, 0.76),
      Offset(0.56, 0.74),
      Offset(0.64, 0.80),
      Offset(0.72, 0.84),
    ],
    edges: [
      (0, 1), (1, 2), (2, 3), (3, 4), (4, 5), (5, 6),
      (6, 7), (7, 8), (8, 9), (9, 10), (10, 11), (11, 12),
    ],
    magnitudes: [
      1.15, 0.95, 1.0, 0.92, 0.95, 0.9, 1.0,
      0.95, 0.9, 0.95, 1.0, 1.05, 1.4,
    ],
  ),
  ConstellationDef(
    id: 'gemini',
    name: 'GEMINI',
    subtitle: 'Twins',
    stars: [
      Offset(0.38, 0.22), // Castor
      Offset(0.62, 0.22), // Pollux
      Offset(0.40, 0.36),
      Offset(0.60, 0.36),
      Offset(0.36, 0.52),
      Offset(0.64, 0.52),
      Offset(0.32, 0.68),
      Offset(0.68, 0.68),
      Offset(0.26, 0.80),
      Offset(0.38, 0.80),
      Offset(0.62, 0.80),
      Offset(0.74, 0.80),
    ],
    edges: [
      (0, 1), (0, 2), (1, 3), (2, 3), (2, 4), (3, 5),
      (4, 6), (5, 7), (6, 8), (6, 9), (7, 10), (7, 11),
    ],
    magnitudes: [1.32, 1.38, 1.0, 1.05, 0.95, 1.0, 1.05, 1.0, 0.9, 0.9, 0.92, 0.95],
  ),
  ConstellationDef(
    id: 'hercules',
    name: 'HERCULES',
    subtitle: 'Hercules',
    stars: [
      Offset(0.44, 0.42),
      Offset(0.56, 0.42),
      Offset(0.60, 0.58),
      Offset(0.40, 0.58),
      Offset(0.32, 0.30),
      Offset(0.22, 0.24),
      Offset(0.68, 0.30),
      Offset(0.78, 0.24),
      Offset(0.30, 0.72),
      Offset(0.22, 0.80),
      Offset(0.70, 0.72),
      Offset(0.78, 0.80),
    ],
    edges: [
      (0, 1), (1, 2), (2, 3), (3, 0),
      (0, 4), (4, 5), (1, 6), (6, 7),
      (3, 8), (8, 9), (2, 10), (10, 11),
    ],
  ),
  ConstellationDef(
    id: 'hydra',
    name: 'HYDRA',
    subtitle: 'Water Snake',
    stars: [
      Offset(0.22, 0.38),
      Offset(0.28, 0.32),
      Offset(0.36, 0.34),
      Offset(0.34, 0.44),
      Offset(0.26, 0.46),
      Offset(0.44, 0.48), // Alphard
      Offset(0.52, 0.42),
      Offset(0.60, 0.46),
      Offset(0.66, 0.56),
      Offset(0.58, 0.66),
      Offset(0.68, 0.72),
      Offset(0.76, 0.70),
      Offset(0.84, 0.76),
    ],
    edges: [
      (0, 1), (1, 2), (2, 3), (3, 4), (4, 0),
      (2, 5), (5, 6), (6, 7), (7, 8), (8, 9),
      (9, 10), (10, 11), (11, 12),
    ],
  ),
];

/// FNV-1a 32-bit hash matching Desktop's deterministic seed generator 1:1.
int fnv1aConstellationSeed(String input) {
  var hash = 0x811c9dc5;
  for (var i = 0; i < input.length; i++) {
    hash ^= input.codeUnitAt(i);
    hash = (hash * 0x01000193) & 0xFFFFFFFF;
  }
  return hash;
}

class _LayoutStar {
  const _LayoutStar({
    required this.normX,
    required this.normY,
    required this.scale,
    required this.wordText,
    required this.isAnchor,
  });

  final double normX;
  final double normY;
  final double scale;
  final String? wordText;
  final bool isAnchor;
}

class _ConstellationLayout {
  const _ConstellationLayout({
    required this.stars,
    required this.edges,
    required this.constellation,
  });

  final List<_LayoutStar> stars;
  final List<(int, int)> edges;
  final ConstellationDef? constellation;
}

class _CachedStarTextPainters {
  const _CachedStarTextPainters({
    required this.activePainter,
    required this.pastPainter,
    required this.futurePainter,
    required this.text,
  });

  final TextPainter activePainter;
  final TextPainter pastPainter;
  final TextPainter futurePainter;
  final String text;
}

/// Style 7 — Constellation: 1:1 Desktop astronomical star-chart engine featuring
/// all 25 real constellations, multi-ring star halos with subtle twinkle,
/// continuous word-synced edge illumination, radiant 4-point active flare, and
/// observatory legend label.
class ConstellationLyricStyle extends StatefulWidget {
  const ConstellationLyricStyle({
    super.key,
    required this.frame,
    this.isLandscapeDesk = false,
  });

  final LyricFrameState frame;
  final bool isLandscapeDesk;

  @override
  State<ConstellationLyricStyle> createState() => _ConstellationLyricStyleState();
}

class _ConstellationLyricStyleState extends State<ConstellationLyricStyle>
    with SingleTickerProviderStateMixin {
  late final Ticker _ticker;
  final ValueNotifier<int> _paintTick = ValueNotifier<int>(0);

  Duration? _lastTick;
  double _phaseTime = 0.0;
  double _transitionFade = 1.0;
  String? _prevConstellationId;

  String _cachedLineSignature = '';
  double _cachedWidth = 0.0;
  bool _cachedLandscape = false;
  _ConstellationLayout _layout = const _ConstellationLayout(
    stars: [],
    edges: [],
    constellation: null,
  );
  List<_CachedStarTextPainters?> _cachedWordPainters = const [];
  TextPainter? _cachedLegendPainter;

  @override
  void initState() {
    super.initState();
    _rebuildLayoutAndPainters(widget.frame, maxWidth: 400.0, snapFade: true);
    _ticker = createTicker(_onTick)..start();
  }

  @override
  void didUpdateWidget(covariant ConstellationLyricStyle oldWidget) {
    super.didUpdateWidget(oldWidget);
    final lineChanged =
        oldWidget.frame.activeLineIndex != widget.frame.activeLineIndex ||
        oldWidget.frame.trackTitle != widget.frame.trackTitle;
    _rebuildLayoutAndPainters(
      widget.frame,
      maxWidth: _cachedWidth > 0 ? _cachedWidth : 400.0,
      snapFade: false,
      triggerFadeOnLineChange: lineChanged,
    );
  }

  void _onTick(Duration elapsed) {
    final prev = _lastTick;
    _lastTick = elapsed;
    final dt = prev == null
        ? (1.0 / 60.0)
        : ((elapsed - prev).inMicroseconds / 1000000.0).clamp(0.001, 0.05);

    _phaseTime += dt;
    if (_transitionFade < 1.0) {
      _transitionFade = math.min(1.0, _transitionFade + dt * 3.8);
    }
    _paintTick.value++;
  }

  _ConstellationLayout _selectLayout(LyricFrameState frame) {
    if (frame.isInstrumental || frame.isInterlude) {
      return const _ConstellationLayout(
        stars: [],
        edges: [],
        constellation: null,
      );
    }
    final words = frame.activeWords;
    if (words.isEmpty) {
      return const _ConstellationLayout(
        stars: [],
        edges: [],
        constellation: null,
      );
    }

    final wordCount = words.length;
    final trackKey = frame.trackTitle.isNotEmpty
        ? frame.trackTitle
        : (frame.lines.isNotEmpty ? frame.lines.first.text : 'constellation');
    final lineKey =
        '$trackKey:${frame.activeLineIndex >= 0 ? frame.activeLineIndex : (frame.activeLine?.text ?? '')}';
    final seed = fnv1aConstellationSeed(lineKey);

    // Hybrid selection: ~65% real constellation when 3..13 words, otherwise procedural arc.
    final isEligible = wordCount >= 3 && wordCount <= 13;
    final isReal = isEligible && (seed % 100) < 65;

    if (isReal) {
      var candidates = kRealConstellations
          .where((c) => c.stars.length >= wordCount && c.stars.length <= wordCount + 3)
          .toList(growable: false);
      if (candidates.isEmpty) {
        final sorted = kRealConstellations
            .where((c) => c.stars.length >= wordCount)
            .toList()
          ..sort(
            (a, b) => (a.stars.length - wordCount)
                .abs()
                .compareTo((b.stars.length - wordCount).abs()),
          );
        candidates = sorted.take(3).toList(growable: false);
      }
      if (candidates.isEmpty) {
        candidates = kRealConstellations;
      }

      final nonRepeating = candidates
          .where((c) => c.id != _prevConstellationId)
          .toList(growable: false);
      final pool = nonRepeating.isNotEmpty ? nonRepeating : candidates;
      final chosen = pool[((seed >> 8) & 0xFFFFFF) % pool.length];
      _prevConstellationId = chosen.id;

      final mappedStars = List<_LayoutStar>.generate(chosen.stars.length, (i) {
        final pt = chosen.stars[i];
        return _LayoutStar(
          normX: pt.dx,
          normY: pt.dy,
          scale: chosen.starScaleAt(i),
          wordText: i < wordCount ? words[i].text : null,
          isAnchor: i >= wordCount,
        );
      });
      return _ConstellationLayout(
        stars: mappedStars,
        edges: chosen.edges,
        constellation: chosen,
      );
    }

    _prevConstellationId = null;
    final procEdges = <(int, int)>[
      for (var i = 0; i < wordCount - 1; i++) (i, i + 1),
    ];
    final procStars = List<_LayoutStar>.generate(wordCount, (idx) {
      final t = (idx + 0.5) / wordCount;
      final angle = t * math.pi * 1.4 - math.pi * 0.7;
      final jitterX = math.sin(idx * 4.3 + (seed % 17)) * 0.04;
      final jitterY = math.cos(idx * 3.7 + (seed % 23)) * 0.05;
      return _LayoutStar(
        normX: (0.5 + math.sin(angle) * 0.35 + jitterX).clamp(0.15, 0.85),
        normY: (0.48 - math.cos(angle) * 0.16 + jitterY).clamp(0.18, 0.82),
        scale: idx == 0 ? 1.15 : 1.0,
        wordText: words[idx].text,
        isAnchor: false,
      );
    });
    return _ConstellationLayout(
      stars: procStars,
      edges: procEdges,
      constellation: null,
    );
  }

  void _rebuildLayoutAndPainters(
    LyricFrameState frame, {
    required double maxWidth,
    bool snapFade = false,
    bool triggerFadeOnLineChange = false,
  }) {
    final words = frame.activeWords;
    final sig =
        '${frame.trackTitle}|${frame.activeLineIndex}|${frame.isInstrumental}|${frame.isInterlude}|${words.map((w) => w.text).join('\u0001')}|${frame.lyricFontFamily ?? '<sys>'}|${frame.monoFontFamily ?? '<sys>'}';

    if (sig == _cachedLineSignature &&
        (maxWidth - _cachedWidth).abs() < 4.0 &&
        widget.isLandscapeDesk == _cachedLandscape) {
      return;
    }

    final lineActuallyChanged =
        triggerFadeOnLineChange ||
        (_cachedLineSignature.isNotEmpty &&
            !_cachedLineSignature.startsWith('${frame.trackTitle}|${frame.activeLineIndex}|'));
    if (snapFade) {
      _transitionFade = 1.0;
    } else if (lineActuallyChanged) {
      _transitionFade = 0.05;
    }

    _cachedLineSignature = sig;
    _cachedWidth = maxWidth;
    _cachedLandscape = widget.isLandscapeDesk;
    _layout = _selectLayout(frame);

    final activeFontSize = widget.isLandscapeDesk
        ? (maxWidth * 0.038).clamp(24.0, 34.0)
        : (maxWidth * 0.056).clamp(20.0, 27.0);
    final labelFontSize = widget.isLandscapeDesk ? 13.5 : 12.5;

    _cachedWordPainters = _layout.stars.map((s) {
      final text = s.wordText;
      if (s.isAnchor || text == null || text.isEmpty) return null;

      final activeTp = TextPainter(
        text: TextSpan(
          text: text,
          style: TextStyle(
            fontFamily: frame.lyricFontFamily,
            fontSize: activeFontSize,
            fontWeight: FontWeight.w700,
            letterSpacing: -0.3,
            color: Colors.white,
            shadows: [
              Shadow(
                color: Colors.white.withValues(alpha: 0.6),
                blurRadius: 14,
              ),
              Shadow(
                color: frame.accentColor.withValues(alpha: 0.45),
                blurRadius: 18,
              ),
            ],
          ),
        ),
        textDirection: TextDirection.ltr,
      )..layout();

      final pastTp = TextPainter(
        text: TextSpan(
          text: text,
          style: TextStyle(
            fontFamily: frame.lyricFontFamily,
            fontSize: labelFontSize,
            fontWeight: FontWeight.w500,
            color: Colors.white.withValues(alpha: 0.56),
          ),
        ),
        textDirection: TextDirection.ltr,
      )..layout();

      final futureTp = TextPainter(
        text: TextSpan(
          text: text,
          style: TextStyle(
            fontFamily: frame.lyricFontFamily,
            fontSize: labelFontSize,
            fontWeight: FontWeight.w400,
            color: Colors.white.withValues(alpha: 0.24),
          ),
        ),
        textDirection: TextDirection.ltr,
      )..layout();

      return _CachedStarTextPainters(
        activePainter: activeTp,
        pastPainter: pastTp,
        futurePainter: futureTp,
        text: text,
      );
    }).toList(growable: false);

    final con = _layout.constellation;
    if (con != null) {
      _cachedLegendPainter = TextPainter(
        text: TextSpan(
          text: '✦ ${con.name} · ${con.subtitle}',
          style: TextStyle(
            fontFamily: frame.monoFontFamily,
            fontSize: widget.isLandscapeDesk ? 11.0 : 10.0,
            letterSpacing: 2.1,
            fontWeight: FontWeight.w500,
            color: Colors.white.withValues(alpha: 0.36),
          ),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
    } else {
      _cachedLegendPainter = null;
    }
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
    if (!frame.isInstrumental && !frame.isInterlude && frame.lines.isEmpty) {
      return LyricEmptyOrPlainView(frame: frame);
    }

    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.hasBoundedWidth
            ? constraints.maxWidth
            : MediaQuery.sizeOf(context).width;
        _rebuildLayoutAndPainters(frame, maxWidth: width);

        return SizedBox.expand(
          child: RepaintBoundary(
            child: CustomPaint(
              painter: _ConstellationStagePainter(
                repaint: _paintTick,
                frameProvider: () => widget.frame,
                layoutProvider: () => _layout,
                paintersProvider: () => _cachedWordPainters,
                legendProvider: () => _cachedLegendPainter,
                phaseProvider: () => _phaseTime,
                fadeProvider: () => _transitionFade,
              ),
            ),
          ),
        );
      },
    );
  }
}

class _ConstellationStagePainter extends CustomPainter {
  _ConstellationStagePainter({
    required Listenable repaint,
    required this.frameProvider,
    required this.layoutProvider,
    required this.paintersProvider,
    required this.legendProvider,
    required this.phaseProvider,
    required this.fadeProvider,
  }) : super(repaint: repaint);

  final LyricFrameState Function() frameProvider;
  final _ConstellationLayout Function() layoutProvider;
  final List<_CachedStarTextPainters?> Function() paintersProvider;
  final TextPainter? Function() legendProvider;
  final double Function() phaseProvider;
  final double Function() fadeProvider;

  static final Paint _edgeBasePaint = Paint()..strokeWidth = 1.0;
  static final Paint _edgeLitPaint = Paint()
    ..strokeWidth = 1.9
    ..strokeCap = StrokeCap.round;
  static final Paint _dotPaint = Paint();
  static final Paint _haloPaint = Paint();
  static final Paint _sparklePaint = Paint()..color = Colors.white;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.width <= 0 || size.height <= 0) return;

    final frame = frameProvider();
    final phase = phaseProvider();
    final layout = layoutProvider();
    final fade = fadeProvider();

    // Subtle astronomical deep-field starlight with gentle twinkle.
    for (var i = 0; i < 32; i++) {
      final bx = ((i * 137.5) % 1000.0) / 1000.0 * size.width;
      final by = ((i * 89.2) % 1000.0) / 1000.0 * size.height;
      final twinkle = 0.45 + 0.55 * math.sin(phase * (1.2 + (i % 4) * 0.45) + i);
      final alpha = (0.08 + 0.16 * twinkle) * (0.85 + frame.smoothHighs * 0.25);
      _dotPaint.color = Colors.white.withValues(alpha: alpha.clamp(0.03, 0.34));
      canvas.drawCircle(Offset(bx, by), i % 5 == 0 ? 1.5 : 1.0, _dotPaint);
    }

    if (frame.isInstrumental || frame.isInterlude || layout.stars.isEmpty) {
      return;
    }

    final wordCount = frame.activeWords.length;
    final activeWordIdx = frame.activeWordIndex.clamp(0, math.max(0, wordCount - 1));
    final wordProgress = frame.wordProgress.clamp(0.0, 1.0);
    final stars = layout.stars;
    final cachedPainters = paintersProvider();

    final px = List<Offset>.generate(
      stars.length,
      (i) => Offset(stars[i].normX * size.width, stars[i].normY * size.height),
      growable: false,
    );

    // 1. Constellation edges: base celestial chart + illuminated progressive trace
    for (final (fromIdx, toIdx) in layout.edges) {
      if (fromIdx >= px.length || toIdx >= px.length) continue;
      final p1 = px[fromIdx];
      final p2 = px[toIdx];

      _edgeBasePaint.color = Colors.white.withValues(alpha: 0.16 * fade);
      canvas.drawLine(p1, p2, _edgeBasePaint);

      final maxIdx = math.max(fromIdx, toIdx);
      double drawProgress = 0.0;
      if (maxIdx < activeWordIdx) {
        drawProgress = 1.0;
      } else if (maxIdx == activeWordIdx) {
        drawProgress = wordProgress;
      }

      if (drawProgress > 0.005) {
        final target = Offset.lerp(p1, p2, drawProgress)!;
        _edgeLitPaint.color = Colors.white.withValues(alpha: 0.88 * fade);
        canvas.drawLine(p1, target, _edgeLitPaint);
      }
    }

    // 2. Stars (anchor silhouette stars + voiced word stars + active 4-point flare)
    for (var idx = 0; idx < stars.length; idx++) {
      final star = stars[idx];
      final pos = px[idx];
      final starScale = star.scale;

      if (star.isAnchor || star.wordText == null) {
        final twinkle = 0.78 + 0.22 * math.sin(phase * 1.9 + idx * 1.7);
        _haloPaint.color = Colors.white.withValues(alpha: 0.11 * fade * twinkle);
        canvas.drawCircle(pos, 5.2 * starScale, _haloPaint);
        _dotPaint.color = Colors.white.withValues(alpha: 0.42 * fade * twinkle);
        canvas.drawCircle(pos, 2.0 * starScale, _dotPaint);
        continue;
      }

      final isCurrent = idx == activeWordIdx;
      final isPast = idx < activeWordIdx;

      if (isCurrent) {
        final beatPulse = 1.0 + frame.beat * 0.18;
        // Multi-ring radial celestial halo (white core -> indigo/accent aura)
        _haloPaint.shader = RadialGradient(
          colors: [
            Colors.white.withValues(alpha: 0.85 * fade),
            Color.lerp(
              const Color(0xFFA5B4FC),
              frame.accentColor,
              0.42,
            )!.withValues(alpha: 0.42 * fade),
            Colors.transparent,
          ],
          stops: const [0.0, 0.36, 1.0],
        ).createShader(Rect.fromCircle(center: pos, radius: 28 * beatPulse));
        canvas.drawCircle(pos, 28 * beatPulse, _haloPaint);
        _haloPaint.shader = null;

        // Radiant 4-point concave diamond sparkle
        final flarePath = Path();
        final rOuter = 9.5 * starScale * beatPulse;
        final rInner = 2.6 * starScale;
        for (var k = 0; k < 8; k++) {
          final r = k.isEven ? rOuter : rInner;
          final a = (k * math.pi) / 4.0;
          final vx = pos.dx + math.cos(a) * r;
          final vy = pos.dy + math.sin(a) * r;
          if (k == 0) {
            flarePath.moveTo(vx, vy);
          } else {
            flarePath.lineTo(vx, vy);
          }
        }
        flarePath.close();
        _sparklePaint.color = Colors.white.withValues(alpha: fade);
        canvas.drawPath(flarePath, _sparklePaint);
      } else {
        final alpha = (isPast ? 0.64 : 0.28) * fade;
        _haloPaint.color =
            frame.accentColor.withValues(alpha: (isPast ? 0.16 : 0.06) * fade);
        canvas.drawCircle(pos, (isPast ? 7.0 : 4.5) * starScale, _haloPaint);
        _dotPaint.color = Colors.white.withValues(alpha: alpha);
        canvas.drawCircle(pos, (isPast ? 3.1 : 2.2) * starScale, _dotPaint);
      }

      if (idx < cachedPainters.length && cachedPainters[idx] != null) {
        final pair = cachedPainters[idx]!;
        final tp = isCurrent
            ? pair.activePainter
            : (isPast ? pair.pastPainter : pair.futurePainter);
        final margin = isCurrent ? 18.0 : 12.0;
        final double clampedLeft = (pos.dx - tp.width * 0.5)
            .clamp(margin, math.max(margin, size.width - tp.width - margin))
            .toDouble();
        final double top = (pos.dy - tp.height - (isCurrent ? 15.0 : 9.0))
            .clamp(8.0, math.max(8.0, size.height - tp.height - 24.0))
            .toDouble();
        if (fade >= 0.98) {
          tp.paint(canvas, Offset(clampedLeft, top));
        } else {
          canvas.saveLayer(
            Rect.fromLTWH(clampedLeft - 8, top - 8, tp.width + 16, tp.height + 16),
            Paint()..color = Color.fromRGBO(255, 255, 255, fade),
          );
          tp.paint(canvas, Offset(clampedLeft, top));
          canvas.restore();
        }
      }
    }

    // 3. Bottom-right observatory chart label (rendered with cached TextPainter)
    final legendTp = legendProvider();
    if (legendTp != null) {
      final lx = math.max(16.0, size.width - legendTp.width - 20.0);
      final ly = math.max(12.0, size.height - legendTp.height - 14.0);
      legendTp.paint(canvas, Offset(lx, ly));
    }
  }

  @override
  bool shouldRepaint(covariant _ConstellationStagePainter oldDelegate) => true;
}
