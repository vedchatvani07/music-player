import 'dart:math' as math;

import 'package:flutter/scheduler.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../audio/audio_providers.dart';
import '../../audio/audio_telemetry.dart';
import '../../core/color/palette_extractor.dart';
import '../../data/models/audio_telemetry_frame.dart';
import '../../data/models/lyric_models.dart';
import 'easter_eggs_registry.dart';
import 'lyric_style_id.dart';
import 'styles/lyric_styles_registry.dart';

/// Immutable frame snapshot shared across all 13 animated lyric renderers.
@immutable
class LyricFrameState {
  const LyricFrameState({
    required this.lines,
    required this.activeLineIndex,
    required this.lineProgress,
    required this.activeWordIndex,
    required this.wordProgress,
    required this.smoothBass,
    required this.smoothEnergy,
    required this.smoothHighs,
    required this.beat,
    required this.accentColor,
    required this.secondaryColor,
    required this.trackTitle,
    required this.artistName,
    required this.isInstrumental,
    required this.isInterlude,
    this.interludeProgress = 0.0,
    this.activeEasterEgg,
    this.contextualEmojisEnabled = true,
    this.plainLyrics,
    this.positionMs = 0,
    this.isPlaying = false,
    this.elapsedSeconds = 0.0,
    this.lyricFontFamily = 'Satoshi',
    this.monoFontFamily = 'MeloMono',
  });

  final List<LyricLine> lines;
  final int activeLineIndex;
  final double lineProgress;
  final int activeWordIndex;
  final double wordProgress;
  final double smoothBass;
  final double smoothEnergy;
  final double smoothHighs;
  final double beat;
  final Color accentColor;
  final Color secondaryColor;
  final String trackTitle;
  final String artistName;
  final ActiveEasterEgg? activeEasterEgg;
  final bool isInstrumental;
  final bool isInterlude;
  final double interludeProgress;
  final bool contextualEmojisEnabled;
  final String? plainLyrics;
  final int positionMs;
  final bool isPlaying;
  final double elapsedSeconds;
  final String? lyricFontFamily;
  final String? monoFontFamily;

  LyricLine? get activeLine =>
      (activeLineIndex >= 0 && activeLineIndex < lines.length)
          ? lines[activeLineIndex]
          : null;

  List<LyricWord> get activeWords {
    final line = activeLine;
    if (line == null) return const <LyricWord>[];
    return synthesizeWordsIfEmpty(line);
  }

  /// Ensures any [LyricLine] with missing word timings still yields smooth
  /// proportional character-weighted [LyricWord] segments.
  static List<LyricWord> synthesizeWordsIfEmpty(LyricLine line) {
    if (line.words.isNotEmpty) return line.words;
    final tokens = line.text
        .split(RegExp(r'\s+'))
        .where((t) => t.isNotEmpty)
        .toList(growable: false);
    if (tokens.isEmpty) return const <LyricWord>[];
    final span = math.max(tokens.length * 60, line.endMs - line.startMs);
    final weights = tokens.map((w) => w.length.clamp(1, 24)).toList();
    final weightSum = weights.fold<int>(0, (s, w) => s + w);

    final out = <LyricWord>[];
    var cursor = line.startMs;
    for (var i = 0; i < tokens.length; i++) {
      final isLast = i == tokens.length - 1;
      final slice = isLast
          ? (line.startMs + span - cursor)
          : ((span * weights[i]) / weightSum).round().clamp(40, span);
      final end = (cursor + slice).clamp(cursor + 1, line.startMs + span);
      out.add(LyricWord(text: tokens[i], startMs: cursor, endMs: end));
      cursor = end;
    }
    return out;
  }

  LyricFrameState copyWith({
    List<LyricLine>? lines,
    int? activeLineIndex,
    double? lineProgress,
    int? activeWordIndex,
    double? wordProgress,
    double? smoothBass,
    double? smoothEnergy,
    double? smoothHighs,
    double? beat,
    Color? accentColor,
    Color? secondaryColor,
    String? trackTitle,
    String? artistName,
    ActiveEasterEgg? activeEasterEgg,
    bool? isInstrumental,
    bool? isInterlude,
    double? interludeProgress,
    bool? contextualEmojisEnabled,
    String? plainLyrics,
    int? positionMs,
    bool? isPlaying,
    double? elapsedSeconds,
    String? lyricFontFamily,
    String? monoFontFamily,
  }) {
    return LyricFrameState(
      lines: lines ?? this.lines,
      activeLineIndex: activeLineIndex ?? this.activeLineIndex,
      lineProgress: lineProgress ?? this.lineProgress,
      activeWordIndex: activeWordIndex ?? this.activeWordIndex,
      wordProgress: wordProgress ?? this.wordProgress,
      smoothBass: smoothBass ?? this.smoothBass,
      smoothEnergy: smoothEnergy ?? this.smoothEnergy,
      smoothHighs: smoothHighs ?? this.smoothHighs,
      beat: beat ?? this.beat,
      accentColor: accentColor ?? this.accentColor,
      secondaryColor: secondaryColor ?? this.secondaryColor,
      trackTitle: trackTitle ?? this.trackTitle,
      artistName: artistName ?? this.artistName,
      activeEasterEgg: activeEasterEgg ?? this.activeEasterEgg,
      isInstrumental: isInstrumental ?? this.isInstrumental,
      isInterlude: isInterlude ?? this.isInterlude,
      interludeProgress: interludeProgress ?? this.interludeProgress,
      contextualEmojisEnabled:
          contextualEmojisEnabled ?? this.contextualEmojisEnabled,
      plainLyrics: plainLyrics ?? this.plainLyrics,
      positionMs: positionMs ?? this.positionMs,
      isPlaying: isPlaying ?? this.isPlaying,
      elapsedSeconds: elapsedSeconds ?? this.elapsedSeconds,
      lyricFontFamily: lyricFontFamily ?? this.lyricFontFamily,
      monoFontFamily: monoFontFamily ?? this.monoFontFamily,
    );
  }
}

/// Computes an exact [LyricFrameState] for a playback timestamp [positionMs],
/// synthesizing proportional word progress and detecting > 5s interludes.
LyricFrameState computeLyricFrameState({
  required LyricsDocument? document,
  required int positionMs,
  required AudioTelemetryFrame telemetry,
  required Color accentColor,
  required Color secondaryColor,
  required String trackTitle,
  required String artistName,
  ActiveEasterEgg? easterEgg,
  bool contextualEmojisEnabled = true,
  bool isPlaying = false,
  double elapsedSeconds = 0.0,
  String? lyricFontFamily = 'Satoshi',
  String? monoFontFamily = 'MeloMono',
}) {
  final effAccent = easterEgg?.accentColor ?? accentColor;
  final effSecondary = easterEgg?.secondaryColor ?? secondaryColor;

  if (document == null) {
    return LyricFrameState(
      lines: const <LyricLine>[],
      activeLineIndex: -1,
      lineProgress: 0.0,
      activeWordIndex: -1,
      wordProgress: 0.0,
      smoothBass: telemetry.smoothBass,
      smoothEnergy: telemetry.smoothEnergy,
      smoothHighs: telemetry.smoothHighs,
      beat: telemetry.beat,
      accentColor: effAccent,
      secondaryColor: effSecondary,
      trackTitle: trackTitle,
      artistName: artistName,
      activeEasterEgg: easterEgg,
      isInstrumental: false,
      isInterlude: false,
      contextualEmojisEnabled: contextualEmojisEnabled,
      positionMs: positionMs,
      isPlaying: isPlaying,
      elapsedSeconds: elapsedSeconds,
      lyricFontFamily: lyricFontFamily,
      monoFontFamily: monoFontFamily,
    );
  }

  if (document.isInstrumental) {
    return LyricFrameState(
      lines: document.lines,
      activeLineIndex: -1,
      lineProgress: 0.0,
      activeWordIndex: -1,
      wordProgress: 0.0,
      smoothBass: telemetry.smoothBass,
      smoothEnergy: telemetry.smoothEnergy,
      smoothHighs: telemetry.smoothHighs,
      beat: telemetry.beat,
      accentColor: effAccent,
      secondaryColor: effSecondary,
      trackTitle: trackTitle,
      artistName: artistName,
      activeEasterEgg: easterEgg,
      isInstrumental: true,
      isInterlude: true,
      interludeProgress: ((positionMs % 3000) / 3000.0).clamp(0.0, 1.0),
      contextualEmojisEnabled: contextualEmojisEnabled,
      plainLyrics: document.plainLyrics,
      positionMs: positionMs,
      isPlaying: isPlaying,
      elapsedSeconds: elapsedSeconds,
      lyricFontFamily: lyricFontFamily,
      monoFontFamily: monoFontFamily,
    );
  }

  final lines = document.lines;
  if (lines.isEmpty) {
    return LyricFrameState(
      lines: const <LyricLine>[],
      activeLineIndex: -1,
      lineProgress: 0.0,
      activeWordIndex: -1,
      wordProgress: 0.0,
      smoothBass: telemetry.smoothBass,
      smoothEnergy: telemetry.smoothEnergy,
      smoothHighs: telemetry.smoothHighs,
      beat: telemetry.beat,
      accentColor: effAccent,
      secondaryColor: effSecondary,
      trackTitle: trackTitle,
      artistName: artistName,
      activeEasterEgg: easterEgg,
      isInstrumental: false,
      isInterlude: false,
      contextualEmojisEnabled: contextualEmojisEnabled,
      plainLyrics: document.plainLyrics,
      positionMs: positionMs,
      isPlaying: isPlaying,
      elapsedSeconds: elapsedSeconds,
      lyricFontFamily: lyricFontFamily,
      monoFontFamily: monoFontFamily,
    );
  }

  var activeIdx = -1;
  for (var i = 0; i < lines.length; i++) {
    if (positionMs >= lines[i].startMs) {
      activeIdx = i;
    } else {
      break;
    }
  }

  // Detect instrumental intro before first lyric line (> 5s lead-in or gap).
  if (activeIdx < 0) {
    final introSpan = lines.first.startMs;
    final isIntroInterlude = introSpan >= 5000;
    final introProg = introSpan > 0
        ? (positionMs / introSpan).clamp(0.0, 1.0)
        : 0.0;
    return LyricFrameState(
      lines: lines,
      activeLineIndex: -1,
      lineProgress: 0.0,
      activeWordIndex: -1,
      wordProgress: 0.0,
      smoothBass: telemetry.smoothBass,
      smoothEnergy: telemetry.smoothEnergy,
      smoothHighs: telemetry.smoothHighs,
      beat: telemetry.beat,
      accentColor: effAccent,
      secondaryColor: effSecondary,
      trackTitle: trackTitle,
      artistName: artistName,
      activeEasterEgg: easterEgg,
      isInstrumental: false,
      isInterlude: isIntroInterlude,
      interludeProgress: introProg,
      contextualEmojisEnabled: contextualEmojisEnabled,
      plainLyrics: document.plainLyrics,
      positionMs: positionMs,
      isPlaying: isPlaying,
      elapsedSeconds: elapsedSeconds,
      lyricFontFamily: lyricFontFamily,
      monoFontFamily: monoFontFamily,
    );
  }

  final activeLine = lines[activeIdx];
  final lineSpan = math.max(1, activeLine.endMs - activeLine.startMs);
  final lineProgress =
      ((positionMs - activeLine.startMs) / lineSpan).clamp(0.0, 1.0);
  final words = LyricFrameState.synthesizeWordsIfEmpty(activeLine);

  // Detect > 5s gaps between verses / empty interlude lines.
  var isInterlude = activeLine.text.trim().isEmpty;
  var interludeProgress = ((positionMs % 3000) / 3000.0).clamp(0.0, 1.0);
  if (!isInterlude && lineSpan > 5000 && words.isNotEmpty) {
    final explicitLastEnd = words.last.endMs;
    final hasExplicitTailGap = (activeLine.endMs - explicitLastEnd) > 5000;
    final estimatedVocalEnd = hasExplicitTailGap
        ? explicitLastEnd
        : math.min(
            activeLine.endMs,
            activeLine.startMs + math.max(2600, words.length * 600),
          );
    if ((activeLine.endMs - estimatedVocalEnd) > 5000 &&
        positionMs > estimatedVocalEnd + 600) {
      isInterlude = true;
      final gapSpan = math.max(1, activeLine.endMs - estimatedVocalEnd);
      interludeProgress =
          ((positionMs - estimatedVocalEnd) / gapSpan).clamp(0.0, 1.0);
    }
  }

  var activeWordIdx = -1;
  var wordProgress = 0.0;
  if (words.isNotEmpty && !isInterlude) {
    for (var w = 0; w < words.length; w++) {
      if (positionMs >= words[w].startMs) {
        activeWordIdx = w;
      } else {
        break;
      }
    }
    if (activeWordIdx < 0) activeWordIdx = 0;
    final activeWord = words[activeWordIdx];
    final wSpan = math.max(1, activeWord.endMs - activeWord.startMs);
    wordProgress =
        ((positionMs - activeWord.startMs) / wSpan).clamp(0.0, 1.0);
  }

  return LyricFrameState(
    lines: lines,
    activeLineIndex: activeIdx,
    lineProgress: lineProgress,
    activeWordIndex: activeWordIdx,
    wordProgress: wordProgress,
    smoothBass: telemetry.smoothBass,
    smoothEnergy: telemetry.smoothEnergy,
    smoothHighs: telemetry.smoothHighs,
    beat: telemetry.beat,
    accentColor: effAccent,
    secondaryColor: effSecondary,
    trackTitle: trackTitle,
    artistName: artistName,
    activeEasterEgg: easterEgg,
    isInstrumental: false,
    isInterlude: isInterlude,
    interludeProgress: interludeProgress,
    contextualEmojisEnabled: contextualEmojisEnabled,
    plainLyrics: document.plainLyrics,
    positionMs: positionMs,
    isPlaying: isPlaying,
    elapsedSeconds: elapsedSeconds,
    lyricFontFamily: lyricFontFamily,
    monoFontFamily: monoFontFamily,
  );
}

/// Shared viewport driving any of the 16 animated lyric styles at smooth
/// 60/120fps strictly inside its own `RepaintBoundary`.
class LyricViewportStage extends ConsumerStatefulWidget {
  const LyricViewportStage({
    super.key,
    this.styleOverride,
    this.frameOverride,
    this.onSeek,
    this.isLandscapeDesk = false,
  });

  final LyricStyleId? styleOverride;
  final LyricFrameState? frameOverride;
  final ValueChanged<Duration>? onSeek;
  final bool isLandscapeDesk;

  @override
  ConsumerState<LyricViewportStage> createState() => _LyricViewportStageState();
}

class _LyricViewportStageState extends ConsumerState<LyricViewportStage>
    with SingleTickerProviderStateMixin {
  late final Ticker _ticker;
  int _lastKnownPositionMs = 0;
  DateTime _lastPositionSyncedAt = DateTime.now();
  double _elapsedSec = 0.0;
  Duration? _lastTickElapsed;
  final ValueNotifier<int> _tickVersion = ValueNotifier<int>(0);
  String? _lastLoadedPinTrackId;
  AudioTelemetry? _telemetryRef;

  @override
  void initState() {
    super.initState();
    _ticker = createTicker(_onTick);
    _telemetryRef = ref.read(audioTelemetryProvider);
  }

  @override
  void dispose() {
    _ticker.dispose();
    _tickVersion.dispose();
    super.dispose();
  }

  void _onTick(Duration elapsed) {
    final prev = _lastTickElapsed;
    _lastTickElapsed = elapsed;
    if (prev != null) {
      final dt = ((elapsed - prev).inMicroseconds / 1000000.0).clamp(0.001, 0.1);
      _elapsedSec += dt;
    }
    _tickVersion.value++;
  }

  void _syncTicker(bool shouldRun) {
    if (shouldRun && !_ticker.isActive) {
      _lastTickElapsed = null;
      _ticker.start();
    } else if (!shouldRun && _ticker.isActive) {
      _ticker.stop();
      _lastTickElapsed = null;
    }
  }

  @override
  Widget build(BuildContext context) {
    if (widget.frameOverride != null) {
      final overrideFrame = widget.frameOverride!;
      final styleId = widget.styleOverride ?? LyricStyleId.ship;
      return RepaintBoundary(
        key: Key('lyric_stage_${styleId.storageId}'),
        child: buildLyricStyleWidget(
          styleId,
          overrideFrame,
          onSeek: widget.onSeek,
          isLandscapeDesk: widget.isLandscapeDesk,
        ),
      );
    }

    final track = ref.watch(currentTrackProvider.select((v) => v.valueOrNull));
    final fontPref = ref.watch(appFontControllerProvider);
    final prefs = ref.watch(lyricStyleControllerProvider);
    if (track != null && track.id != _lastLoadedPinTrackId) {
      _lastLoadedPinTrackId = track.id;
      Future.microtask(() {
        if (mounted) {
          ref.read(lyricStyleControllerProvider.notifier).ensureTrackPinLoaded(track.id);
        }
      });
    }

    final lyricsAsync = ref.watch(currentLyricsProvider);
    final offsetOverrides = ref.watch(lyricsOffsetControllerProvider);
    final isPlaying = ref.watch(
      playbackStateProvider.select((v) => v.valueOrNull?.playing ?? false),
    );
    final rawPositionMs = ref.watch(
      positionStreamProvider.select((v) => v.valueOrNull?.inMilliseconds ?? 0),
    );
    if (rawPositionMs != _lastKnownPositionMs) {
      _lastKnownPositionMs = rawPositionMs;
      _lastPositionSyncedAt = DateTime.now();
    }
    final telemetryNotifier =
        (_telemetryRef ?? ref.read(audioTelemetryProvider))?.frameNotifier;
    final palette =
        ref.watch(currentExtractedPaletteProvider).valueOrNull ??
        ExtractedPalette.monochrome;
    final easterEgg = EasterEggsRegistry.matchTrack(
      title: track?.title,
      artist: track?.artist,
      album: track?.album,
    );
    final accentColor = easterEgg?.accentColor ?? palette.accent;
    final secondaryColor = easterEgg?.secondaryColor ?? palette.secondary;

    final styleId =
        widget.styleOverride ??
        ref.watch(lyricStyleControllerProvider.notifier).resolveStyleForTrack(track);

    final isRouteVisible =
        (ModalRoute.of(context)?.isCurrent ?? true) &&
        TickerMode.valuesOf(context).enabled;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        _syncTicker(isPlaying && isRouteVisible);
      }
    });

    return lyricsAsync.when(
      loading: () => const Center(
        child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
      ),
      error: (_, _) => const Center(
        child: Text(
          'Lyrics unavailable right now',
          style: TextStyle(color: Colors.white54, fontSize: 15),
        ),
      ),
      data: (doc) {
        final effectiveOffsetMs = doc == null
            ? 0
            : (offsetOverrides[doc.trackId] ?? doc.offsetMs);
        return RepaintBoundary(
          key: Key('lyric_stage_${styleId.storageId}'),
          child: ValueListenableBuilder<int>(
            valueListenable: _tickVersion,
            builder: (context, _, _) {
              final telemetry =
                  telemetryNotifier?.value ?? const AudioTelemetryFrame.zero();
              final driftMs = isPlaying
                  ? DateTime.now()
                      .difference(_lastPositionSyncedAt)
                      .inMilliseconds
                      .clamp(0, 450)
                  : 0;
              final interpolatedMs = math.max(
                0,
                _lastKnownPositionMs + driftMs + effectiveOffsetMs,
              );

              final frame = computeLyricFrameState(
                document: doc,
                positionMs: interpolatedMs,
                telemetry: telemetry,
                accentColor: accentColor,
                secondaryColor: secondaryColor,
                trackTitle: track?.title ?? 'MELØ',
                artistName: track?.artist ?? '',
                easterEgg: easterEgg,
                contextualEmojisEnabled: prefs.contextualEmojisEnabled,
                isPlaying: isPlaying,
                elapsedSeconds: _elapsedSec,
                lyricFontFamily: fontPref.lyricFontFamily,
                monoFontFamily: fontPref.monoFontFamily,
              );

              return buildLyricStyleWidget(
                styleId,
                frame,
                onSeek: widget.onSeek,
                isLandscapeDesk: widget.isLandscapeDesk,
              );
            },
          ),
        );
      },
    );
  }
}
