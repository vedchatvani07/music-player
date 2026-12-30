import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:dio/dio.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../audio/audio_providers.dart';
import '../../../audio/audio_telemetry.dart';
import '../../../core/color/palette_extractor.dart';
import '../../../data/models/audio_telemetry_frame.dart';
import '../../../widgets/track_artwork.dart';
import 'living_cover_painter.dart';

/// 6-Layer Impeller Living Cover renderer wrapped in a single `RepaintBoundary`
/// and driven by one `Ticker` synced to `AudioTelemetryFrame` and `ExtractedPalette`.
class LivingCoverView extends ConsumerStatefulWidget {
  const LivingCoverView({
    super.key,
    this.artworkUrlOverride,
    this.isPlayingOverride,
    this.telemetryOverride,
    this.paletteOverride,
    this.artworkImageOverride,
    this.blurOnDecode = true,
    this.paused = false,
  });

  final String? artworkUrlOverride;
  final bool? isPlayingOverride;
  final AudioTelemetryFrame? telemetryOverride;
  final ExtractedPalette? paletteOverride;
  final ui.Image? artworkImageOverride;
  final bool blurOnDecode;
  final bool paused;

  @override
  LivingCoverViewState createState() => LivingCoverViewState();
}

class LivingCoverViewState extends ConsumerState<LivingCoverView>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  final LivingCoverEngineState _engine = LivingCoverEngineState();

  late final Ticker _ticker;
  Duration? _lastElapsed;
  bool _isForeground = true;
  bool _isRouteVisible = true;
  bool _isPlaying = false;
  bool _reducedMotion = false;
  bool _isPortrait = true;
  String? _loadedArtworkUrl;
  int _artworkLoadGeneration = 0;

  AudioTelemetry? _telemetryRef;
  AudioTelemetryFrame _latestFrame = const AudioTelemetryFrame.zero();
  ExtractedPalette? _lastPalette;

  /// Exposed for lifecycle and battery-pause verification in tests.
  bool get isTickerActive => _ticker.isActive;

  /// Exposes the underlying engine state cleanly for tests.
  @visibleForTesting
  LivingCoverEngineState get engineState => _engine;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _isForeground =
        (WidgetsBinding.instance.lifecycleState ?? AppLifecycleState.resumed) ==
        AppLifecycleState.resumed;
    _ticker = createTicker(_onTick);
    _telemetryRef = ref.read(audioTelemetryProvider);
    _latestFrame = widget.telemetryOverride ?? _telemetryRef!.currentFrame;
    if (widget.telemetryOverride == null) {
      _telemetryRef!.frameNotifier.addListener(_onTelemetryFrameChanged);
    }
    if (widget.artworkImageOverride != null) {
      _installDecodedImage(
        widget.artworkUrlOverride ?? '__override__',
        widget.artworkImageOverride!,
        cloneForOwner: true,
      );
    }
  }

  @override
  void didUpdateWidget(covariant LivingCoverView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.paused != oldWidget.paused) {
      _syncTickerLifecycle();
    }
    if (widget.telemetryOverride != null) {
      _latestFrame = widget.telemetryOverride!;
    }
    if (widget.artworkImageOverride != oldWidget.artworkImageOverride &&
        widget.artworkImageOverride != null) {
      _installDecodedImage(
        widget.artworkUrlOverride ?? '__override__',
        widget.artworkImageOverride!,
        cloneForOwner: true,
      );
    }
  }

  void _onTelemetryFrameChanged() {
    if (!mounted || widget.telemetryOverride != null) return;
    _latestFrame = _telemetryRef?.frameNotifier.value ?? const AudioTelemetryFrame.zero();
  }

  @override
  void dispose() {
    _artworkLoadGeneration++;
    _telemetryRef?.frameNotifier.removeListener(_onTelemetryFrameChanged);
    WidgetsBinding.instance.removeObserver(this);
    _ticker.dispose();
    _engine.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final active = state == AppLifecycleState.resumed;
    if (active == _isForeground) return;
    _isForeground = active;
    if (!active) {
      _stopTicker();
    } else {
      _syncTickerLifecycle();
    }
  }

  void _syncTickerLifecycle() {
    if (widget.paused || !_isForeground || !_isRouteVisible || _reducedMotion) {
      _stopTicker();
      return;
    }
    if (!_isPlaying && !_engine.hasActiveCrossfade) {
      _stopTicker();
      return;
    }
    if (!_ticker.isActive) {
      _lastElapsed = null;
      _ticker.start();
    }
  }

  void _stopTicker() {
    if (!_ticker.isActive) return;
    _ticker.stop();
    _lastElapsed = null;
  }

  void _onTick(Duration elapsed) {
    if (!_isForeground || !_isRouteVisible || !mounted) {
      _stopTicker();
      return;
    }
    final prev = _lastElapsed;
    _lastElapsed = elapsed;
    final dtSec = prev == null
        ? 0.016
        : ((elapsed - prev).inMicroseconds / 1000000.0).clamp(0.001, 0.064);

    _engine.step(
      dtSeconds: dtSec,
      frame: _latestFrame,
      isPlaying: _isPlaying,
      isPortrait: _isPortrait,
      reducedMotion: _reducedMotion,
    );

    if (!_isPlaying && !_engine.hasActiveCrossfade) {
      _stopTicker();
    }
  }

  void _scheduleArtworkLoad(String? artworkUrl) {
    if (widget.artworkImageOverride != null) return;
    final normalized = artworkUrl?.trim();
    if (normalized == _loadedArtworkUrl) return;
    _loadedArtworkUrl = normalized;
    final gen = ++_artworkLoadGeneration;

    if (normalized == null || normalized.isEmpty) {
      _engine.installArtwork(url: null, sharpImage: null, blurredImage: null);
      return;
    }

    unawaited(_decodeAndPreblurArtwork(normalized, gen));
  }

  Future<void> _decodeAndPreblurArtwork(String url, int generation) async {
    try {
      final bytes = await _fetchArtworkBytes(url);
      if (!mounted || generation != _artworkLoadGeneration || bytes == null) {
        return;
      }
      final codec = await ui.instantiateImageCodec(
        bytes,
        targetWidth: 1080,
      );
      final frame = await codec.getNextFrame();
      codec.dispose();
      final sharp = frame.image;
      if (!mounted || generation != _artworkLoadGeneration) {
        sharp.dispose();
        return;
      }
      await _installDecodedImage(url, sharp, cloneForOwner: false);
    } catch (_) {
      // Allow retry if the next build/toggle happens after a transient error.
      if (_loadedArtworkUrl == url) {
        _loadedArtworkUrl = null;
      }
    }
  }

  Future<void> _installDecodedImage(
    String url,
    ui.Image source, {
    required bool cloneForOwner,
  }) async {
    final sharp = cloneForOwner ? source.clone() : source;
    ui.Image? blurred;
    ui.Image? pocketBlur;
    if (widget.blurOnDecode) {
      blurred = await _buildPreBlurredImage(
        sharp,
        sigma: LivingCoverSettings.blurBaseSigma,
        targetMax: 180.0,
      );
      pocketBlur = await _buildPreBlurredImage(
        sharp,
        sigma: LivingCoverSettings.pocketBlurSigma,
        targetMax: 360.0,
      );
    }
    if (!mounted) {
      sharp.dispose();
      blurred?.dispose();
      pocketBlur?.dispose();
      return;
    }
    _engine.installArtwork(
      url: url,
      sharpImage: sharp,
      blurredImage: blurred,
      pocketImage: pocketBlur,
    );
  }

  /// Generates a downscaled pre-blurred copy once per artwork load so frames
  /// never re-blur full-resolution textures.
  static Future<ui.Image?> _buildPreBlurredImage(
    ui.Image sharp, {
    required double sigma,
    required double targetMax,
  }) async {
    try {
      final w = sharp.width.toDouble();
      final h = sharp.height.toDouble();
      if (w <= 0 || h <= 0) return null;
      final scale = math.min(1.0, targetMax / math.max(w, h));
      final outW = math.max(8, (w * scale).round());
      final outH = math.max(8, (h * scale).round());

      final recorder = ui.PictureRecorder();
      final canvas = Canvas(recorder);
      final blurPaint = Paint()
        ..imageFilter = ui.ImageFilter.blur(
          sigmaX: sigma,
          sigmaY: sigma,
          tileMode: ui.TileMode.clamp,
        );
      canvas.drawImageRect(
        sharp,
        Rect.fromLTWH(0, 0, w, h),
        Rect.fromLTWH(0, 0, outW.toDouble(), outH.toDouble()),
        blurPaint,
      );
      final picture = recorder.endRecording();
      final result = await picture.toImage(outW, outH);
      picture.dispose();
      return result;
    } catch (_) {
      return null;
    }
  }

  Future<Uint8List?> _fetchArtworkBytes(String source) async {
    if (source.startsWith('http://') || source.startsWith('https://')) {
      try {
        final dio = ref.read(sharedDioProvider);
        final resp = await dio.get<List<int>>(
          source,
          options: Options(responseType: ResponseType.bytes),
        );
        final data = resp.data;
        if (data != null && data.isNotEmpty) {
          return Uint8List.fromList(data);
        }
      } catch (_) {
        // Retry once with an isolated short-lived Dio if sharedDio had a dead socket.
      }
      final fresh = Dio(
        BaseOptions(
          connectTimeout: const Duration(seconds: 5),
          receiveTimeout: const Duration(seconds: 6),
        ),
      );
      try {
        final resp = await fresh.get<List<int>>(
          source,
          options: Options(responseType: ResponseType.bytes),
        );
        final data = resp.data;
        if (data == null || data.isEmpty) return null;
        return Uint8List.fromList(data);
      } finally {
        fresh.close(force: true);
      }
    }
    final path = source.startsWith('file://')
        ? Uri.parse(source).toFilePath()
        : source;
    final file = File(path);
    if (!await file.exists()) return null;
    return file.readAsBytes();
  }

  @override
  Widget build(BuildContext context) {
    final track = widget.artworkUrlOverride != null
        ? null
        : ref.watch(currentTrackProvider.select((v) => v.valueOrNull));
    final localCover = track == null
        ? null
        : LocalArtworkIndex.lookup(
            track.id,
            title: track.title,
            artist: track.artist,
          );
    final upgradedUrl = widget.artworkUrlOverride ??
        localCover ??
        (track == null
            ? null
            : (ref.watch(upgradedTrackArtworkProvider(track)).valueOrNull ??
                  ref
                      .read(artworkUpgradeServiceProvider)
                      .getCachedUpgradedUrl(track) ??
                  track.artworkUrl));

    final bool isPlaying = widget.isPlayingOverride ??
        ref.watch(
          playbackStateProvider.select((v) => v.valueOrNull?.playing ?? false),
        );
    final palette = widget.paletteOverride ??
        (ref.watch(currentExtractedPaletteProvider).valueOrNull ??
            ExtractedPalette.monochrome);

    if (widget.telemetryOverride != null) {
      _latestFrame = widget.telemetryOverride!;
    }

    _isPlaying = isPlaying;
    _reducedMotion = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    _isRouteVisible =
        (ModalRoute.of(context)?.isCurrent ?? true) &&
        TickerMode.valuesOf(context).enabled;

    if (_lastPalette != palette) {
      _lastPalette = palette;
      _engine.setTargetPalette(palette);
    }
    _scheduleArtworkLoad(upgradedUrl);

    return LayoutBuilder(
      builder: (context, constraints) {
        _isPortrait = constraints.maxHeight >= constraints.maxWidth;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _syncTickerLifecycle();
        });

        return IgnorePointer(
          child: RepaintBoundary(
            key: const Key('living_cover_view'),
            child: CustomPaint(
              painter: LivingCoverPainter(
                engine: _engine,
                reducedMotion: _reducedMotion,
              ),
              child: const SizedBox.expand(),
            ),
          ),
        );
      },
    );
  }
}
