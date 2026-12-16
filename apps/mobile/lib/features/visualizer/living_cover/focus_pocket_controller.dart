import 'dart:math' as math;

/// Lifecycle phases for an organic focus/shimmer pocket in the Living Cover engine.
enum PocketPhase { fadeIn, hold, fadeOut, rest }

/// Mutable state of a single focus pocket window.
class RevealPocketState {
  RevealPocketState({
    required this.phase,
    required this.elapsed,
    required this.fadeInDur,
    required this.holdDur,
    required this.fadeOutDur,
    required this.restDur,
    required this.peakOpacity,
    required this.px,
    required this.py,
    required this.driftTime,
    required this.driftPhaseX,
    required this.driftPhaseY,
    required this.driftAmpX,
    required this.driftAmpY,
  });

  PocketPhase phase;
  double elapsed;
  double fadeInDur;
  double holdDur;
  double fadeOutDur;
  double restDur;
  double peakOpacity;

  /// Normalized focal center percentages (`0..100`).
  double px;
  double py;

  double driftTime;
  double driftPhaseX;
  double driftPhaseY;
  double driftAmpX;
  double driftAmpY;

  /// Current smooth base opacity (`0.0` strictly when in [PocketPhase.rest]).
  double baseOpacity = 0.0;

  /// Normalized sweep progression across fadeIn -> hold -> fadeOut (`0..1`).
  double cycleProgress = 0.0;

  /// Current rendered focus X percentage after subtle parallax drift.
  double renderPx = 50.0;

  /// Current rendered focus Y percentage after subtle parallax drift.
  double renderPy = 45.0;
}

/// Manages 2 asynchronous, non-clumping focus pockets with Portrait safe bounds
/// (`y in [22%, 72%]`) and strict rest-phase coordinate reassignment.
class FocusPocketController {
  FocusPocketController({math.Random? random})
      : _rng = random ?? math.Random() {
    _initPockets();
  }

  static const int pocketCount = 2;
  static const double fadeMinSec = 2.0;
  static const double fadeMaxSec = 3.2;
  static const double pocketOpacityMax = 0.72;
  static const double minPocketDistancePct = 28.0;

  final math.Random _rng;
  final List<RevealPocketState> _pockets = <RevealPocketState>[];

  List<RevealPocketState> get pockets => List<RevealPocketState>.unmodifiable(_pockets);

  static double easeInOutSmooth(double p) {
    final c = p.clamp(0.0, 1.0);
    return c * c * (3.0 - 2.0 * c);
  }

  void _initPockets() {
    _pockets.clear();
    for (var i = 0; i < pocketCount; i++) {
      final p = RevealPocketState(
        phase: i == 0 ? PocketPhase.fadeIn : PocketPhase.rest,
        elapsed: 0.0,
        fadeInDur: fadeMinSec,
        holdDur: 1.8,
        fadeOutDur: fadeMinSec,
        restDur: i == 1 ? 1.1 : (i == 2 ? 2.4 : 1.0),
        peakOpacity: pocketOpacityMax,
        px: 50.0,
        py: 45.0,
        driftTime: 0.0,
        driftPhaseX: 0.0,
        driftPhaseY: 0.0,
        driftAmpX: 2.0,
        driftAmpY: 1.6,
      );
      _assignNewPocketCoordinates(p, i, isPortrait: true);
      if (i == 0) {
        p.elapsed = p.fadeInDur * 0.4;
        p.baseOpacity = easeInOutSmooth(0.4) * p.peakOpacity;
      }
      if (i == 1) p.restDur = 1.1;
      if (i == 2) p.restDur = 2.4;
      p.renderPx = p.px;
      p.renderPy = p.py;
      _pockets.add(p);
    }
  }

  void _assignNewPocketCoordinates(
    RevealPocketState p,
    int selfIndex, {
    required bool isPortrait,
  }) {
    final fadeSpan = math.max(0.1, fadeMaxSec - fadeMinSec);
    final activePeers = <RevealPocketState>[];
    for (var idx = 0; idx < _pockets.length; idx++) {
      if (idx != selfIndex && _pockets[idx].phase != PocketPhase.rest) {
        activePeers.add(_pockets[idx]);
      }
    }

    // Portrait constrains Y to [22%, 72%] so pockets sit inside the feathered cover band.
    // Landscape uses Desktop's [15%, 80%] range.
    final minY = isPortrait ? 22.0 : 15.0;
    final spanY = isPortrait ? 50.0 : 65.0;

    var bestX = 15.0 + _rng.nextDouble() * 70.0;
    var bestY = minY + _rng.nextDouble() * spanY;
    var bestMinDist = -1.0;

    for (var attempt = 0; attempt < 16; attempt++) {
      final cx = 15.0 + _rng.nextDouble() * 70.0;
      final cy = minY + _rng.nextDouble() * spanY;
      if (activePeers.isEmpty) {
        bestX = cx;
        bestY = cy;
        break;
      }
      var minDist = double.infinity;
      for (final peer in activePeers) {
        final dx = cx - peer.px;
        final dy = cy - peer.py;
        final dist = math.sqrt(dx * dx + dy * dy);
        if (dist < minDist) minDist = dist;
      }
      if (minDist >= minPocketDistancePct) {
        bestX = cx;
        bestY = cy;
        break;
      }
      if (minDist > bestMinDist) {
        bestMinDist = minDist;
        bestX = cx;
        bestY = cy;
      }
    }

    p.px = bestX;
    p.py = bestY;
    p.driftTime = 0.0;
    p.driftPhaseX = _rng.nextDouble() * math.pi * 2.0;
    p.driftPhaseY = _rng.nextDouble() * math.pi * 2.0;
    p.driftAmpX = 1.6 + _rng.nextDouble() * 1.4;
    p.driftAmpY = 1.2 + _rng.nextDouble() * 1.2;
    p.fadeInDur = fadeMinSec + _rng.nextDouble() * fadeSpan;
    p.holdDur = 1.4 + _rng.nextDouble() * 1.5;
    p.fadeOutDur = fadeMinSec + _rng.nextDouble() * fadeSpan;
    p.restDur = 0.7 + _rng.nextDouble() * 1.5;
    p.peakOpacity = math.min(
      pocketOpacityMax,
      0.65 + _rng.nextDouble() * math.max(0.05, pocketOpacityMax - 0.65),
    );
    p.renderPx = p.px;
    p.renderPy = p.py;
  }

  /// Advances all 3 focus pockets by [lifeDt] seconds.
  ///
  /// Pocket `(px, py)` coordinates are ONLY reassigned while `baseOpacity == 0`
  /// during [PocketPhase.rest] so windows never jump visibly mid-fade.
  void step(double lifeDt, {required bool isPortrait, required bool hasArt}) {
    if (!hasArt) {
      for (final p in _pockets) {
        p.baseOpacity = 0.0;
        p.cycleProgress = 0.0;
      }
      return;
    }

    for (var i = 0; i < _pockets.length; i++) {
      final p = _pockets[i];
      p.elapsed += lifeDt;

      switch (p.phase) {
        case PocketPhase.fadeIn:
          final prog = (p.elapsed / p.fadeInDur).clamp(0.0, 1.0);
          p.baseOpacity = easeInOutSmooth(prog) * p.peakOpacity;
          p.cycleProgress = prog * 0.35;
          p.driftTime += lifeDt;
          if (prog >= 1.0) {
            p.phase = PocketPhase.hold;
            p.elapsed = 0.0;
          }
        case PocketPhase.hold:
          final prog = (p.elapsed / p.holdDur).clamp(0.0, 1.0);
          p.baseOpacity = p.peakOpacity;
          p.cycleProgress = 0.35 + prog * 0.35;
          p.driftTime += lifeDt;
          if (prog >= 1.0) {
            p.phase = PocketPhase.fadeOut;
            p.elapsed = 0.0;
          }
        case PocketPhase.fadeOut:
          final prog = (p.elapsed / p.fadeOutDur).clamp(0.0, 1.0);
          p.baseOpacity = (1.0 - easeInOutSmooth(prog)) * p.peakOpacity;
          p.cycleProgress = 0.70 + prog * 0.30;
          p.driftTime += lifeDt;
          if (prog >= 1.0) {
            p.phase = PocketPhase.rest;
            p.elapsed = 0.0;
            p.baseOpacity = 0.0;
          }
        case PocketPhase.rest:
          p.baseOpacity = 0.0;
          p.cycleProgress = 0.0;
          final anyOtherVisible = _pockets.asMap().entries.any(
                (entry) => entry.key != i && entry.value.phase != PocketPhase.rest,
              );
          if (p.elapsed >= p.restDur || !anyOtherVisible) {
            // Reassign strictly while opacity == 0 during rest phase.
            assert(p.baseOpacity == 0.0);
            _assignNewPocketCoordinates(p, i, isPortrait: isPortrait);
            p.phase = PocketPhase.fadeIn;
            p.elapsed = 0.0;
          }
      }

      if (p.phase != PocketPhase.rest) {
        final driftDx =
            (math.sin(p.driftTime * 0.65 + p.driftPhaseX) -
                math.sin(p.driftPhaseX)) *
            p.driftAmpX;
        final driftDy =
            (math.sin(p.driftTime * 0.52 + p.driftPhaseY) -
                math.sin(p.driftPhaseY)) *
            p.driftAmpY;
        p.renderPx = (p.px + driftDx).clamp(10.0, 90.0);
        p.renderPy = isPortrait
            ? (p.py + driftDy).clamp(20.0, 74.0)
            : (p.py + driftDy).clamp(10.0, 86.0);
      }
    }
  }
}
