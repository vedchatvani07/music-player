import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';

import '../../../core/color/palette_extractor.dart';
import '../../../data/models/audio_telemetry_frame.dart';
import 'focus_pocket_controller.dart';

/// Calibrated settings for the full-bleed OLED Living Cover atmospheric backdrop.
abstract final class LivingCoverSettings {
  static const double blurBaseSigma = 22.0;
  static const double pocketBlurSigma = 6.0;
  static const double artBaseOpacity = 0.38;
  static const double speed = 1.0;
  static const double cloudMaxOpacity = 0.45;
  static const double vignetteStrength = 0.82;
  static const int pocketCount = FocusPocketController.pocketCount;
  static const double pocketOpacityMax = 0.72;
  static const double artCrossfadeSec = 1.2;
  static const int dustParticleCount = 16;
}

class ArtCoverSlot {
  ArtCoverSlot({
    this.url,
    this.sharpImage,
    this.blurredImage,
    this.pocketImage,
    this.opacity = 0.0,
  });

  String? url;
  ui.Image? sharpImage;
  ui.Image? blurredImage;
  ui.Image? pocketImage;
  double opacity;

  void disposeImages() {
    sharpImage?.dispose();
    blurredImage?.dispose();
    pocketImage?.dispose();
    sharpImage = null;
    blurredImage = null;
    pocketImage = null;
    url = null;
  }
}

class DustParticle {
  DustParticle({
    required this.normX,
    required this.normY,
    required this.vxNorm,
    required this.vyNorm,
    required this.radius,
    required this.alpha,
  });

  double normX;
  double normY;
  double vxNorm;
  double vyNorm;
  double radius;
  double alpha;
}

class BlobSpec {
  const BlobSpec({
    required this.sizeFraction,
    required this.cxRatio,
    required this.cyRatio,
    required this.axFraction,
    required this.ayFraction,
    required this.fx,
    required this.fy,
    required this.phaseX,
    required this.phaseY,
    required this.fs,
    required this.phaseS,
  });

  final double sizeFraction;
  final double cxRatio;
  final double cyRatio;
  final double axFraction;
  final double ayFraction;
  final double fx;
  final double fy;
  final double phaseX;
  final double phaseY;
  final double fs;
  final double phaseS;
}

/// Complete simulation state for the full-bleed Living Cover engine, advancing
/// inside a single `Ticker` with zero widget rebuilds via [paintNotifier].
class LivingCoverEngineState {
  LivingCoverEngineState({math.Random? random})
      : rng = random ?? math.Random(),
        pocketController = FocusPocketController(random: random) {
    _initParticles();
    _initBlobs();
  }

  final math.Random rng;
  final FocusPocketController pocketController;
  final ValueNotifier<int> paintNotifier = ValueNotifier<int>(0);

  // Palette crossfade state (1.2s smooth blend)
  ExtractedPalette fromPalette = ExtractedPalette.monochrome;
  ExtractedPalette currentPalette = ExtractedPalette.monochrome;
  ExtractedPalette targetPalette = ExtractedPalette.monochrome;
  double paletteProgress = 1.0;

  // Base cover A/B crossfade slots
  final ArtCoverSlot slotA = ArtCoverSlot();
  final ArtCoverSlot slotB = ArtCoverSlot();
  bool activeIsA = false;

  // Motion & Audio state
  double motionTime = 0.0;
  double smoothBass = 0.0;
  double smoothEnergy = 0.0;
  double rawBass = 0.0;

  // Minimal ambient dust motes (strictly capped at 16, zero streak bars)
  final List<DustParticle> particles = <DustParticle>[];
  late final List<BlobSpec> blobSpecs;

  void _initParticles() {
    particles.clear();
    for (var i = 0; i < LivingCoverSettings.dustParticleCount; i++) {
      final speed = 0.008 + rng.nextDouble() * 0.024;
      final angle = -math.pi * (0.16 + rng.nextDouble() * 0.22);
      particles.add(
        DustParticle(
          normX: rng.nextDouble(),
          normY: rng.nextDouble(),
          vxNorm: math.cos(angle) * speed,
          vyNorm: math.sin(angle) * speed,
          radius: 0.55 + rng.nextDouble() * 1.15,
          alpha: 0.10 + rng.nextDouble() * 0.28,
        ),
      );
    }
  }

  void _initBlobs() {
    // 3 secondary ambient color clouds pairing with the bass-reactive accent cloud (4 total)
    blobSpecs = [
      BlobSpec(
        sizeFraction: 0.56,
        cxRatio: 0.72,
        cyRatio: 0.34,
        axFraction: 0.22,
        ayFraction: 0.18,
        fx: 0.12,
        fy: 0.10,
        phaseX: rng.nextDouble() * math.pi * 2,
        phaseY: rng.nextDouble() * math.pi * 2,
        fs: 0.16,
        phaseS: rng.nextDouble() * math.pi * 2,
      ),
      BlobSpec(
        sizeFraction: 0.48,
        cxRatio: 0.32,
        cyRatio: 0.66,
        axFraction: 0.24,
        ayFraction: 0.20,
        fx: 0.15,
        fy: 0.13,
        phaseX: rng.nextDouble() * math.pi * 2,
        phaseY: rng.nextDouble() * math.pi * 2,
        fs: 0.20,
        phaseS: rng.nextDouble() * math.pi * 2,
      ),
      BlobSpec(
        sizeFraction: 0.40,
        cxRatio: 0.68,
        cyRatio: 0.68,
        axFraction: 0.18,
        ayFraction: 0.22,
        fx: 0.18,
        fy: 0.15,
        phaseX: rng.nextDouble() * math.pi * 2,
        phaseY: rng.nextDouble() * math.pi * 2,
        fs: 0.24,
        phaseS: rng.nextDouble() * math.pi * 2,
      ),
    ];
  }

  void setTargetPalette(ExtractedPalette next) {
    fromPalette = currentPalette;
    targetPalette = next;
    paletteProgress = 0.0;
  }

  void installArtwork({
    required String? url,
    required ui.Image? sharpImage,
    required ui.Image? blurredImage,
    ui.Image? pocketImage,
  }) {
    if (url == null || sharpImage == null) {
      slotA.opacity = 0.0;
      slotB.opacity = 0.0;
      paintNotifier.value++;
      return;
    }

    final targetIsA = !activeIsA;
    final incoming = targetIsA ? slotA : slotB;
    incoming.disposeImages();
    incoming.url = url;
    incoming.sharpImage = sharpImage;
    incoming.blurredImage = blurredImage;
    incoming.pocketImage = pocketImage;
    incoming.opacity = 0.001;
    activeIsA = targetIsA;
    paintNotifier.value++;
  }

  ArtCoverSlot get activeArtSlot => activeIsA ? slotA : slotB;

  bool get hasRenderableArt =>
      (slotA.sharpImage != null && slotA.opacity > 0.001) ||
      (slotB.sharpImage != null && slotB.opacity > 0.001);

  bool get hasActiveCrossfade {
    if (paletteProgress < 1.0) return true;
    final targetA =
        (activeIsA && slotA.sharpImage != null) ? LivingCoverSettings.artBaseOpacity : 0.0;
    final targetB =
        (!activeIsA && slotB.sharpImage != null) ? LivingCoverSettings.artBaseOpacity : 0.0;
    return (slotA.opacity - targetA).abs() > 0.002 ||
        (slotB.opacity - targetB).abs() > 0.002;
  }

  /// Advances the Living Cover simulation by [dtSeconds].
  void step({
    required double dtSeconds,
    required AudioTelemetryFrame frame,
    required bool isPlaying,
    required bool isPortrait,
    required bool reducedMotion,
  }) {
    final dt = dtSeconds.clamp(0.001, 0.064);

    if (paletteProgress < 1.0) {
      paletteProgress =
          (paletteProgress + dt / LivingCoverSettings.artCrossfadeSec)
              .clamp(0.0, 1.0);
      currentPalette = _lerpPalette(fromPalette, targetPalette, paletteProgress);
    }

    final fadeStep = dt / LivingCoverSettings.artCrossfadeSec;
    if (slotA.sharpImage != null) {
      final targetA = activeIsA ? LivingCoverSettings.artBaseOpacity : 0.0;
      if (slotA.opacity < targetA) {
        slotA.opacity = math.min(targetA, slotA.opacity + fadeStep);
      } else if (slotA.opacity > targetA) {
        slotA.opacity = math.max(0.0, slotA.opacity - fadeStep);
      }
    }
    if (slotB.sharpImage != null) {
      final targetB = !activeIsA ? LivingCoverSettings.artBaseOpacity : 0.0;
      if (slotB.opacity < targetB) {
        slotB.opacity = math.min(targetB, slotB.opacity + fadeStep);
      } else if (slotB.opacity > targetB) {
        slotB.opacity = math.max(0.0, slotB.opacity - fadeStep);
      }
    }

    if (reducedMotion) {
      paintNotifier.value++;
      return;
    }

    final effectiveRawBass = isPlaying
        ? (frame.rawBass > 0.01
              ? frame.rawBass
              : (frame.smoothBass * 0.85 + frame.beat * 0.35))
              .clamp(0.0, 1.0)
        : 0.0;
    final effectiveRawEnergy = isPlaying ? frame.rawEnergy.clamp(0.0, 1.0) : 0.0;
    rawBass = effectiveRawBass;
    smoothBass += (effectiveRawBass - smoothBass) * 0.13;
    smoothEnergy += (effectiveRawEnergy - smoothEnergy) * 0.13;

    final flowDt =
        dt *
        LivingCoverSettings.speed *
        (isPlaying ? (0.65 + 1.15 * smoothEnergy) : 0.25);
    final lifeDt = dt * LivingCoverSettings.speed * (isPlaying ? 1.0 : 0.25);
    motionTime += flowDt;

    pocketController.step(
      lifeDt,
      isPortrait: isPortrait,
      hasArt: hasRenderableArt,
    );

    for (final p in particles) {
      p.normX += p.vxNorm * dt * LivingCoverSettings.speed;
      p.normY += p.vyNorm * dt * LivingCoverSettings.speed;
      if (p.normX > 1.02) p.normX = -0.02;
      if (p.normX < -0.02) p.normX = 1.02;
      if (p.normY < -0.02) p.normY = 1.02;
      if (p.normY > 1.02) p.normY = -0.02;
    }

    paintNotifier.value++;
  }

  static ExtractedPalette _lerpPalette(
    ExtractedPalette a,
    ExtractedPalette b,
    double t,
  ) {
    final k = t.clamp(0.0, 1.0);
    return ExtractedPalette(
      accent: Color.lerp(a.accent, b.accent, k) ?? b.accent,
      secondary: Color.lerp(a.secondary, b.secondary, k) ?? b.secondary,
      c1ToC5: List<Color>.generate(
        5,
        (i) => Color.lerp(a.c1ToC5[i], b.c1ToC5[i], k) ?? b.c1ToC5[i],
        growable: false,
      ),
      isMonochrome: k > 0.5 ? b.isMonochrome : a.isMonochrome,
    );
  }

  void dispose() {
    slotA.disposeImages();
    slotB.disposeImages();
    paintNotifier.dispose();
  }
}

/// Full-bleed atmospheric Living Cover painter (`BoxFit.cover` in both Portrait
/// and Landscape, deep `sigma: 22` base, 2 `sigma: 6` focus pockets, 4 ambient
/// color clouds capped at `0.45`, 16 dust motes, and deep readability scrim).
class LivingCoverPainter extends CustomPainter {
  LivingCoverPainter({
    required this.engine,
    required this.reducedMotion,
  }) : super(repaint: engine.paintNotifier);

  final LivingCoverEngineState engine;
  final bool reducedMotion;

  static final _StaticLivingCoverShaderCache _shaderCache =
      _StaticLivingCoverShaderCache();

  @override
  void paint(Canvas canvas, Size size) {
    if (size.width <= 4 || size.height <= 4) return;
    final bounds = Offset.zero & size;
    final isPortrait = size.height >= size.width;
    final t = engine.motionTime;
    final bass = engine.smoothBass;

    // Pure OLED black base
    canvas.drawRect(bounds, Paint()..color = const Color(0xFF000000));

    final scale = reducedMotion
        ? 1.04
        : 1.04 + 0.02 * math.sin(0.07 * t) + 0.022 * bass;
    final dx = reducedMotion ? 0.0 : size.width * 0.012 * math.sin(0.05 * t);
    final dy = reducedMotion ? 0.0 : size.height * 0.010 * math.cos(0.04 * t);
    final theta = reducedMotion
        ? 0.0
        : (0.7 * math.pi / 180.0) * math.sin(0.03 * t);

    // 1. Deep pre-blurred full-bleed base layer (sigma: 22, 0.38 opacity, A/B crossfade)
    _drawBaseSlot(
      canvas,
      size,
      engine.slotA,
      isPortrait: isPortrait,
      scale: scale,
      dx: dx,
      dy: dy,
      theta: theta,
    );
    _drawBaseSlot(
      canvas,
      size,
      engine.slotB,
      isPortrait: isPortrait,
      scale: scale,
      dx: dx,
      dy: dy,
      theta: theta,
    );

    // 2. 4 Restrained Ambient Color Clouds (BlendMode.screen, <= 0.45 opacity)
    _drawAmbientBlobs(canvas, size, t, bass);

    // 3. 2 Subtle Blur/Unblur Focus Pockets (revealing soft sigma: 6 artwork)
    final activeSlot = engine.activeArtSlot;
    final pocketArt = activeSlot.pocketImage ?? activeSlot.sharpImage;
    if (pocketArt != null && activeSlot.opacity > 0.001) {
      final pockets = engine.pocketController.pockets;
      for (var i = 0; i < pockets.length; i++) {
        final pocket = pockets[i];
        final baseOpacity = reducedMotion
            ? (i == 0 ? 0.42 : 0.0)
            : pocket.baseOpacity;
        if (baseOpacity <= 0.004) continue;

        final px = reducedMotion ? 50.0 : pocket.renderPx;
        final py = reducedMotion ? 44.0 : pocket.renderPy;
        final center = Offset(size.width * (px / 100.0), size.height * (py / 100.0));
        final maxDim = math.max(size.width, size.height);
        final pocketRadius = maxDim * 0.34;
        final pocketBounds = Rect.fromCircle(center: center, radius: pocketRadius)
            .intersect(bounds);
        if (pocketBounds.isEmpty) continue;

        final modOpacity = (baseOpacity * (0.78 + bass * 0.16)).clamp(0.0, 0.85);
        canvas.saveLayer(
          pocketBounds,
          Paint()..color = Color.fromRGBO(255, 255, 255, modOpacity),
        );

        _drawFramedArtwork(
          canvas,
          size,
          pocketArt,
          isPortrait: isPortrait,
          scale: scale,
          dx: dx,
          dy: dy,
          theta: theta,
          opacity: 0.72,
          darkenBase: false,
        );

        final maskRect = Rect.fromCircle(center: center, radius: pocketRadius);
        canvas.drawRect(
          pocketBounds,
          Paint()
            ..blendMode = BlendMode.dstIn
            ..shader = const RadialGradient(
              colors: [
                Color(0xFFFFFFFF),
                Color(0x99FFFFFF),
                Color(0x00FFFFFF),
              ],
              stops: [0.0, 0.45, 1.0],
            ).createShader(maskRect),
        );

        canvas.restore();
      }
    }

    // 4. Minimal Ambient Dust (16 subtle particles, zero streak bars)
    if (!reducedMotion) {
      final dotPaint = Paint()..blendMode = BlendMode.screen;
      for (final p in engine.particles) {
        dotPaint.color = Colors.white.withValues(alpha: p.alpha);
        canvas.drawCircle(
          Offset(p.normX * size.width, p.normY * size.height),
          p.radius,
          dotPaint,
        );
      }
    }

    // 5. Deep Readability Scrim & Vignette (0.82 edge darkness)
    _shaderCache.resolve(bounds);
    canvas.drawRect(bounds, _shaderCache.vignettePaint!);
    canvas.drawRect(bounds, _shaderCache.verticalReadabilityPaint!);
  }

  void _drawBaseSlot(
    Canvas canvas,
    Size size,
    ArtCoverSlot slot, {
    required bool isPortrait,
    required double scale,
    required double dx,
    required double dy,
    required double theta,
  }) {
    final img = slot.blurredImage ?? slot.sharpImage;
    if (img == null || slot.opacity <= 0.001) return;
    _drawFramedArtwork(
      canvas,
      size,
      img,
      isPortrait: isPortrait,
      scale: scale,
      dx: dx,
      dy: dy,
      theta: theta,
      opacity: slot.opacity,
      darkenBase: true,
    );
  }

  void _drawFramedArtwork(
    Canvas canvas,
    Size size,
    ui.Image img, {
    required bool isPortrait,
    required double scale,
    required double dx,
    required double dy,
    required double theta,
    required double opacity,
    required bool darkenBase,
  }) {
    final imgSize = Size(img.width.toDouble(), img.height.toDouble());
    final fitted = applyBoxFit(BoxFit.cover, imgSize, size);
    final align = isPortrait
        ? const Alignment(0.0, -0.15)
        : const Alignment(0.0, -0.24);
    final destRect = align.inscribe(fitted.destination, Offset.zero & size);
    final srcRect = Alignment.center.inscribe(
      fitted.source,
      Offset.zero & imgSize,
    );

    final cx = size.width * 0.5;
    final cy = size.height * 0.5;

    final paint = Paint()
      ..filterQuality = FilterQuality.low
      ..color = Color.fromRGBO(255, 255, 255, opacity.clamp(0.0, 1.0));
    paint.colorFilter = darkenBase
        ? const ColorFilter.matrix(<double>[
            0.66, 0, 0, 0, 0,
            0, 0.66, 0, 0, 0,
            0, 0, 0.66, 0, 0,
            0, 0, 0, 1, 0,
          ])
        : const ColorFilter.matrix(<double>[
            0.78, 0, 0, 0, 0,
            0, 0.78, 0, 0, 0,
            0, 0, 0.78, 0, 0,
            0, 0, 0, 1, 0,
          ]);

    canvas.save();
    canvas.clipRect(Offset.zero & size);
    canvas.translate(cx + dx, cy + dy);
    canvas.rotate(theta);
    canvas.scale(scale, scale);
    canvas.translate(-cx, -cy);
    canvas.drawImageRect(img, srcRect, destRect, paint);
    canvas.restore();
  }

  void _drawAmbientBlobs(
    Canvas canvas,
    Size size,
    double t,
    double smoothBass,
  ) {
    final pal = engine.currentPalette;
    final maxDim = math.max(size.width, size.height);
    const maxCap = LivingCoverSettings.cloudMaxOpacity;

    // Cloud 1 (accent): gentle bass/energy breathing capped at 0.45
    final b1Radius = maxDim * 0.44 * (1.0 + smoothBass * 0.22);
    final b1Cx = size.width * 0.5 + math.sin(t * 0.14) * (maxDim * 0.05);
    final b1Cy = size.height * 0.30 + math.cos(t * 0.11) * (maxDim * 0.035);
    final b1Opacity =
        ((0.32 + smoothBass * 0.13) * (0.9 + 0.1 * math.sin(t * 0.8)))
            .clamp(0.0, maxCap);
    _drawCloudCircle(
      canvas,
      Offset(b1Cx, b1Cy),
      b1Radius,
      pal.accent.withValues(alpha: b1Opacity),
    );

    // Clouds 2..4 (c2..c4): slow drifting Lissajous motion
    final colors = [pal.c2, pal.c3, pal.c4];
    for (var i = 0; i < engine.blobSpecs.length; i++) {
      final spec = engine.blobSpecs[i];
      final sc = 1.0 + 0.14 * math.sin(t * spec.fs + spec.phaseS);
      final radius = maxDim * spec.sizeFraction * 0.60 * sc;
      final cx =
          size.width * spec.cxRatio +
          maxDim * spec.axFraction * math.sin(t * spec.fx + spec.phaseX);
      final cy =
          size.height * spec.cyRatio +
          maxDim * spec.ayFraction * math.cos(t * spec.fy + spec.phaseY);
      _drawCloudCircle(
        canvas,
        Offset(cx, cy),
        radius,
        colors[i].withValues(alpha: maxCap * 0.85),
      );
    }
  }

  void _drawCloudCircle(
    Canvas canvas,
    Offset center,
    double radius,
    Color color,
  ) {
    final rect = Rect.fromCircle(center: center, radius: radius);
    canvas.drawCircle(
      center,
      radius,
      Paint()
        ..blendMode = BlendMode.screen
        ..shader = RadialGradient(
          colors: [
            color,
            color.withValues(alpha: color.a * 0.42),
            color.withValues(alpha: 0.0),
          ],
          stops: const [0.0, 0.45, 1.0],
        ).createShader(rect),
    );
  }

  @override
  bool shouldRepaint(covariant LivingCoverPainter oldDelegate) =>
      oldDelegate.engine != engine || oldDelegate.reducedMotion != reducedMotion;
}

class _StaticLivingCoverShaderCache {
  Rect? _bounds;
  Paint? vignettePaint;
  Paint? verticalReadabilityPaint;

  void resolve(Rect bounds) {
    if (_bounds == bounds &&
        vignettePaint != null &&
        verticalReadabilityPaint != null) {
      return;
    }
    _bounds = bounds;

    vignettePaint = Paint()
      ..shader = RadialGradient(
        center: const Alignment(0.0, -0.18),
        radius: 0.88,
        colors: [
          Colors.transparent,
          Colors.black.withValues(alpha: LivingCoverSettings.vignetteStrength),
        ],
        stops: const [0.32, 1.0],
      ).createShader(bounds);

    verticalReadabilityPaint = Paint()
      ..shader = const LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: [
          Color(0x6B000000),
          Color(0x2E000000),
          Color(0x9E000000),
        ],
        stops: [0.0, 0.46, 1.0],
      ).createShader(bounds);
  }
}
