import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';

import '../../audio/audio_providers.dart';
import '../../core/color/palette_extractor.dart';
import '../../core/theme/oled_tokens.dart';
import '../../core/utils/track_normalization.dart';
import '../../core/widgets/smoked_glass_container.dart';
import '../../data/models/lyric_models.dart';
import '../../data/models/track.dart';
import '../../theme/oled_theme.dart';
import '../../widgets/track_artwork.dart';
import '../player/depth_lyrics_view.dart';

enum LyricCardStyle {
  matteObsidian('Matte Obsidian'),
  softCoverGlow('Soft Cover Glow');

  const LyricCardStyle(this.label);
  final String label;
}

typedef ShareCardFileHandler = Future<void> Function(File file);

/// Deletes temporary share cards from previous sessions cleanly.
Future<void> pruneShareCardsCache({
  Future<Directory> Function()? tempDirProvider,
}) async {
  try {
    final tmp = await (tempDirProvider ?? getTemporaryDirectory)();
    final dir = Directory(p.join(tmp.path, 'share_cards'));
    if (!await dir.exists()) return;
    await for (final entity in dir.list()) {
      if (entity is File) {
        try {
          await entity.delete();
        } catch (_) {}
      }
    }
  } catch (_) {}
}

/// Opens the interactive 1080x1350 Lyric Card creator & native Share sheet.
Future<void> showLyricCardSheet(
  BuildContext context, {
  required Track track,
  LyricsDocument? lyrics,
  int positionMs = 0,
  ShareCardFileHandler? onShareFileOverride,
  Future<Directory> Function()? tempDirProvider,
}) {
  return showModalBottomSheet<void>(
    context: context,
    useRootNavigator: true,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    barrierColor: Colors.black.withValues(alpha: 0.60),
    builder: (_) => LyricCardSheet(
      track: track,
      lyrics: lyrics,
      positionMs: positionMs,
      onShareFileOverride: onShareFileOverride,
      tempDirProvider: tempDirProvider,
    ),
  );
}

class LyricCardSheet extends ConsumerStatefulWidget {
  const LyricCardSheet({
    super.key,
    required this.track,
    this.lyrics,
    this.positionMs = 0,
    this.onShareFileOverride,
    this.tempDirProvider,
  });

  final Track track;
  final LyricsDocument? lyrics;
  final int positionMs;
  final ShareCardFileHandler? onShareFileOverride;
  final Future<Directory> Function()? tempDirProvider;

  @override
  ConsumerState<LyricCardSheet> createState() => _LyricCardSheetState();
}

class _LyricCardSheetState extends ConsumerState<LyricCardSheet> {
  final GlobalKey _exportBoundaryKey = GlobalKey();
  late final List<String> _availableLines;
  final Set<int> _selectedIndices = <int>{};
  LyricCardStyle _cardStyle = LyricCardStyle.matteObsidian;
  bool _coverOnly = false;
  bool _sharing = false;

  @override
  void initState() {
    super.initState();
    _availableLines = _extractLines(widget.lyrics);
    if (_availableLines.isEmpty) {
      _coverOnly = true;
    } else {
      final synced = widget.lyrics?.lines ?? const <LyricLine>[];
      final activeIdx = synced.isNotEmpty
          ? resolveActiveLyricIndex(synced, widget.positionMs)
          : 0;
      final center = activeIdx < 0 ? 0 : activeIdx;
      final start = math.max(0, center - 1);
      final end = math.min(_availableLines.length - 1, start + 2);
      for (var i = start; i <= end; i++) {
        _selectedIndices.add(i);
      }
      if (_selectedIndices.isEmpty && _availableLines.isNotEmpty) {
        _selectedIndices.add(0);
      }
    }
  }

  List<String> _extractLines(LyricsDocument? doc) {
    if (doc == null || doc.isInstrumental) return const [];
    if (doc.hasSyncedLyrics && doc.lines.isNotEmpty) {
      return doc.lines
          .map((l) => l.text.trim())
          .where((t) => t.isNotEmpty)
          .toList(growable: false);
    }
    final plain = doc.plainLyrics?.trim() ?? '';
    if (plain.isEmpty) return const [];
    return plain
        .split('\n')
        .map((l) => l.trim())
        .where((t) => t.isNotEmpty)
        .toList(growable: false);
  }

  void _toggleLine(int index) {
    HapticFeedback.selectionClick();
    setState(() {
      if (_selectedIndices.contains(index)) {
        if (_selectedIndices.length > 1) {
          _selectedIndices.remove(index);
        }
      } else {
        if (_selectedIndices.length >= 4) {
          final sorted = _selectedIndices.toList()..sort();
          _selectedIndices.remove(sorted.first);
        }
        _selectedIndices.add(index);
      }
      _coverOnly = false;
    });
  }

  Future<void> _exportAndShare() async {
    if (_sharing) return;
    HapticFeedback.mediumImpact();
    setState(() => _sharing = true);
    try {
      final boundary =
          _exportBoundaryKey.currentContext?.findRenderObject()
              as RenderRepaintBoundary?;
      if (boundary == null) return;

      final ui.Image image = await boundary.toImage(pixelRatio: 1.0);
      final byteData = await image.toByteData(format: ui.ImageByteFormat.png);
      image.dispose();
      if (byteData == null) return;

      final tmp = await (widget.tempDirProvider ?? getTemporaryDirectory)();
      final dir = Directory(p.join(tmp.path, 'share_cards'));
      if (!await dir.exists()) {
        await dir.create(recursive: true);
      }
      final file = File(
        p.join(
          dir.path,
          'melo_card_${DateTime.now().millisecondsSinceEpoch}.png',
        ),
      );
      await file.writeAsBytes(
        byteData.buffer.asUint8List(),
        flush: true,
      );

      if (widget.onShareFileOverride != null) {
        await widget.onShareFileOverride!(file);
      } else {
        await SharePlus.instance.share(
          ShareParams(
            files: [XFile(file.path)],
            fileNameOverrides: const ['melo-card.png'],
          ),
        );
      }

      if (mounted) {
        Navigator.of(context).pop();
      }
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.maybeOf(context)
          ?..hideCurrentSnackBar()
          ..showSnackBar(
            const SnackBar(content: Text("Couldn't prepare share card right now")),
          );
      }
    } finally {
      if (mounted) {
        setState(() => _sharing = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final palette =
        ref.watch(currentExtractedPaletteProvider).valueOrNull ??
        ExtractedPalette.monochrome;
    final accentColor = palette.accent;
    final secondaryColor = palette.secondary;
    final upgradedArt = ref
        .watch(upgradedTrackArtworkProvider(widget.track))
        .valueOrNull;
    final artworkUrl = upgradedArt ?? widget.track.artworkUrl;
    final fontPref = ref.watch(appFontControllerProvider);
    final selectedSorted = _selectedIndices.toList()..sort();
    final chosenLines = _coverOnly
        ? const <String>[]
        : [for (final idx in selectedSorted) _availableLines[idx]];

    final maxH = MediaQuery.sizeOf(context).height * 0.90;

    return Padding(
      padding: const EdgeInsets.fromLTRB(10, 0, 10, 10),
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: maxH),
        child: SmokedGlassContainer(
          borderRadius: BorderRadius.circular(26),
          tintColor: const Color(0xF50E0E12),
          padding: EdgeInsets.zero,
          child: SafeArea(
            top: false,
            child: Material(
              type: MaterialType.transparency,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(18, 12, 12, 8),
                    child: Column(
                      children: [
                        Center(
                          child: Container(
                            width: 36,
                            height: 4,
                            margin: const EdgeInsets.only(bottom: 10),
                            decoration: BoxDecoration(
                              color: Colors.white.withValues(alpha: 0.18),
                              borderRadius: BorderRadius.circular(
                                OledTokens.radiusPill,
                              ),
                            ),
                          ),
                        ),
                        Row(
                          children: [
                            const Expanded(
                              child: Text(
                                'Share Lyric Card',
                                style: OledTokens.sectionHeader,
                              ),
                            ),
                            IconButton(
                              onPressed: () => Navigator.of(context).pop(),
                              icon: const Icon(
                                Icons.close_rounded,
                                color: Colors.white54,
                                size: 20,
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                  Flexible(
                    child: SingleChildScrollView(
                      physics: const BouncingScrollPhysics(),
                      padding: const EdgeInsets.fromLTRB(18, 4, 18, 12),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          // Live 4:5 (1080x1350) card preview & capture boundary
                          Center(
                            child: ConstrainedBox(
                              constraints: const BoxConstraints(maxWidth: 230),
                              child: AspectRatio(
                                aspectRatio: 1080 / 1350,
                                child: ClipRRect(
                                  borderRadius: BorderRadius.circular(18),
                                  child: FittedBox(
                                    fit: BoxFit.contain,
                                    child: SizedBox(
                                      width: 1080,
                                      height: 1350,
                                      child: RepaintBoundary(
                                        key: _exportBoundaryKey,
                                        child: _LyricShareCardCanvas(
                                          track: widget.track,
                                          artworkUrl: artworkUrl,
                                          lines: chosenLines,
                                          style: _cardStyle,
                                          accentColor: accentColor,
                                          secondaryColor: secondaryColor,
                                          fontFamily: fontPref.themeFontFamily,
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ),
                          const SizedBox(height: 16),

                          // Card Appearance Controls
                          Wrap(
                            spacing: 8,
                            runSpacing: 8,
                            children: [
                              for (final style in LyricCardStyle.values)
                                ChoiceChip(
                                  key: Key(
                                    style == LyricCardStyle.matteObsidian
                                        ? 'lyric_card_style_obsidian'
                                        : 'lyric_card_style_glow',
                                  ),
                                  label: Text(style.label),
                                  selected: _cardStyle == style,
                                  onSelected: (_) {
                                    HapticFeedback.selectionClick();
                                    setState(() => _cardStyle = style);
                                  },
                                  selectedColor: Colors.white,
                                  backgroundColor: OledTokens.obsidianSurface,
                                  labelStyle: TextStyle(
                                    fontSize: 12,
                                    fontWeight: _cardStyle == style
                                        ? FontWeight.w700
                                        : FontWeight.w500,
                                    color: _cardStyle == style
                                        ? OledTokens.oledBlack
                                        : Colors.white,
                                  ),
                                  side: BorderSide(
                                    color: _cardStyle == style
                                        ? Colors.white
                                        : OledTheme.hairlineColor,
                                  ),
                                  showCheckmark: false,
                                ),
                              if (_availableLines.isNotEmpty)
                                ChoiceChip(
                                  key: const Key('lyric_card_cover_only_toggle'),
                                  label: const Text('Cover Only'),
                                  selected: _coverOnly,
                                  onSelected: (val) {
                                    HapticFeedback.selectionClick();
                                    setState(() {
                                      _coverOnly = val;
                                      if (!val && _selectedIndices.isEmpty) {
                                        _selectedIndices.add(0);
                                      }
                                    });
                                  },
                                  selectedColor: Colors.white,
                                  backgroundColor: OledTokens.obsidianSurface,
                                  labelStyle: TextStyle(
                                    fontSize: 12,
                                    fontWeight: _coverOnly
                                        ? FontWeight.w700
                                        : FontWeight.w500,
                                    color: _coverOnly
                                        ? OledTokens.oledBlack
                                        : Colors.white,
                                  ),
                                  side: BorderSide(
                                    color: _coverOnly
                                        ? Colors.white
                                        : OledTheme.hairlineColor,
                                  ),
                                  showCheckmark: false,
                                ),
                            ],
                          ),

                          if (_availableLines.isNotEmpty) ...[
                            const SizedBox(height: 14),
                            const Text(
                              'Tap 1 to 4 lines to feature',
                              style: OledTokens.microLabel,
                            ),
                            const SizedBox(height: 8),
                            Container(
                              constraints: const BoxConstraints(maxHeight: 190),
                              decoration: BoxDecoration(
                                color: OledTokens.obsidianSurface,
                                borderRadius: BorderRadius.circular(14),
                                border: Border.all(
                                  color: OledTheme.hairlineColor,
                                ),
                              ),
                              child: ListView.separated(
                                shrinkWrap: true,
                                padding: const EdgeInsets.symmetric(vertical: 6),
                                itemCount: _availableLines.length,
                                separatorBuilder: (_, _) => Divider(
                                  height: 1,
                                  color: OledTheme.hairlineColor,
                                ),
                                itemBuilder: (context, idx) {
                                  final selected =
                                      !_coverOnly &&
                                      _selectedIndices.contains(idx);
                                  return InkWell(
                                    key: Key('lyric_card_line_$idx'),
                                    onTap: () => _toggleLine(idx),
                                    child: Padding(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 14,
                                        vertical: 10,
                                      ),
                                      child: Row(
                                        children: [
                                          Expanded(
                                            child: Text(
                                              _availableLines[idx],
                                              maxLines: 2,
                                              overflow: TextOverflow.ellipsis,
                                              style: TextStyle(
                                                fontSize: 13.5,
                                                fontWeight: selected
                                                    ? FontWeight.w700
                                                    : FontWeight.w400,
                                                color: selected
                                                    ? Colors.white
                                                    : OledTokens.textSecondary,
                                              ),
                                            ),
                                          ),
                                          if (selected)
                                            const Padding(
                                              padding: EdgeInsets.only(left: 8),
                                              child: Icon(
                                                Icons.check_circle_rounded,
                                                size: 18,
                                                color: Colors.white,
                                              ),
                                            ),
                                        ],
                                      ),
                                    ),
                                  );
                                },
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(18, 6, 18, 16),
                    child: SizedBox(
                      width: double.infinity,
                      height: 50,
                      child: FilledButton.icon(
                        key: const Key('lyric_card_share_button'),
                        onPressed: _sharing ? null : _exportAndShare,
                        style: FilledButton.styleFrom(
                          backgroundColor: Colors.white,
                          foregroundColor: OledTokens.oledBlack,
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(
                              OledTokens.radiusPill,
                            ),
                          ),
                        ),
                        icon: _sharing
                            ? const SizedBox(
                                width: 18,
                                height: 18,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                  color: OledTokens.oledBlack,
                                ),
                              )
                            : const Icon(Icons.ios_share_rounded, size: 19),
                        label: Text(
                          _sharing ? 'Preparing Card...' : 'Share Card',
                          style: const TextStyle(
                            fontSize: 15,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _LyricShareCardCanvas extends StatelessWidget {
  const _LyricShareCardCanvas({
    required this.track,
    required this.artworkUrl,
    required this.lines,
    required this.style,
    required this.accentColor,
    required this.secondaryColor,
    required this.fontFamily,
  });

  final Track track;
  final String? artworkUrl;
  final List<String> lines;
  final LyricCardStyle style;
  final Color accentColor;
  final Color secondaryColor;
  final String? fontFamily;

  @override
  Widget build(BuildContext context) {
    final isGlow = style == LyricCardStyle.softCoverGlow;

    return Container(
      width: 1080,
      height: 1350,
      decoration: BoxDecoration(
        color: const Color(0xFF0B0B0E),
        border: Border.all(
          color: accentColor.withValues(alpha: isGlow ? 0.32 : 0.22),
          width: 3,
        ),
      ),
      child: Stack(
        fit: StackFit.expand,
        children: [
          if (isGlow) ...[
            DecoratedBox(
              decoration: BoxDecoration(
                gradient: RadialGradient(
                  center: const Alignment(-0.25, -0.35),
                  radius: 1.15,
                  colors: [
                    accentColor.withValues(alpha: 0.42),
                    secondaryColor.withValues(alpha: 0.22),
                    const Color(0xFF09090D),
                  ],
                  stops: const [0.0, 0.48, 1.0],
                ),
              ),
            ),
            DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [
                    Colors.black.withValues(alpha: 0.28),
                    Colors.black.withValues(alpha: 0.65),
                    Colors.black.withValues(alpha: 0.88),
                  ],
                ),
              ),
            ),
          ] else
            DecoratedBox(
              decoration: BoxDecoration(
                gradient: RadialGradient(
                  center: const Alignment(0, -0.75),
                  radius: 1.0,
                  colors: [
                    accentColor.withValues(alpha: 0.14),
                    const Color(0xFF0B0B0E),
                  ],
                ),
              ),
            ),

          Padding(
            padding: const EdgeInsets.fromLTRB(84, 92, 84, 80),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // Header: rounded album artwork + song title & artist
                Row(
                  children: [
                    Container(
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(28),
                        boxShadow: [
                          BoxShadow(
                            color: Colors.black.withValues(alpha: 0.55),
                            blurRadius: 36,
                            offset: const Offset(0, 16),
                          ),
                        ],
                      ),
                      child: TrackArtwork(
                        artworkUrl: artworkUrl,
                        fallbackUrl: fallbackYouTubeArtworkUrl(track),
                        size: lines.isEmpty ? 340 : 176,
                        radius: 28,
                        memCacheWidth: 512,
                      ),
                    ),
                    if (lines.isNotEmpty) ...[
                      const SizedBox(width: 34),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              track.title,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontFamily: fontFamily,
                                fontSize: 44,
                                fontWeight: FontWeight.w800,
                                height: 1.12,
                                color: Colors.white,
                              ),
                            ),
                            const SizedBox(height: 10),
                            Text(
                              track.artist,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontFamily: fontFamily,
                                fontSize: 32,
                                fontWeight: FontWeight.w500,
                                color: Colors.white.withValues(alpha: 0.70),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ],
                ),

                if (lines.isEmpty) ...[
                  const Spacer(),
                  Text(
                    track.title,
                    maxLines: 3,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontFamily: fontFamily,
                      fontSize: 72,
                      fontWeight: FontWeight.w800,
                      height: 1.1,
                      letterSpacing: -1.2,
                      color: Colors.white,
                    ),
                  ),
                  const SizedBox(height: 18),
                  Text(
                    track.artist,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontFamily: fontFamily,
                      fontSize: 44,
                      fontWeight: FontWeight.w500,
                      color: Colors.white.withValues(alpha: 0.74),
                    ),
                  ),
                  const Spacer(),
                ] else ...[
                  const Spacer(),
                  for (var i = 0; i < lines.length; i++) ...[
                    Text(
                      lines[i],
                      style: TextStyle(
                        fontFamily: fontFamily,
                        fontSize: lines.length >= 4 ? 54 : 62,
                        fontWeight: FontWeight.w800,
                        height: 1.24,
                        letterSpacing: -0.9,
                        color: Colors.white,
                      ),
                    ),
                    if (i < lines.length - 1) const SizedBox(height: 22),
                  ],
                  const Spacer(),
                ],

                // Footer MELØ mark
                Row(
                  children: [
                    Container(
                      width: 14,
                      height: 14,
                      decoration: BoxDecoration(
                        color: accentColor,
                        shape: BoxShape.circle,
                      ),
                    ),
                    const SizedBox(width: 16),
                    Text(
                      'MELØ',
                      style: TextStyle(
                        fontFamily: fontFamily,
                        fontSize: 30,
                        fontWeight: FontWeight.w800,
                        letterSpacing: 6.0,
                        color: Colors.white.withValues(alpha: 0.84),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
