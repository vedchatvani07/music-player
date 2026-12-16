import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../../../core/theme/oled_tokens.dart';
import '../../../data/models/lyric_models.dart';
import '../emoji_matcher.dart';
import '../lyric_viewport.dart';

/// Breathing `• • •` dots shown during instrumental breaks & > 5s gaps.
class LyricInterludeDots extends StatelessWidget {
  const LyricInterludeDots({
    super.key,
    required this.progress,
    this.color = Colors.white,
    this.label,
  });

  final double progress;
  final Color color;
  final String? label;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            mainAxisSize: MainAxisSize.min,
            children: List<Widget>.generate(3, (idx) {
              final phase = ((progress * 3.0 - idx + 3.0) % 3.0);
              final wave = 0.5 + 0.5 * math.sin(phase * math.pi * 2.0 / 3.0);
              final scale = 0.78 + wave * 0.44;
              final alpha = 0.28 + wave * 0.65;
              return Padding(
                padding: const EdgeInsets.symmetric(horizontal: 6),
                child: Transform.scale(
                  scale: scale,
                  child: Container(
                    width: 10,
                    height: 10,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: color.withValues(alpha: alpha.clamp(0.0, 1.0)),
                    ),
                  ),
                ),
              );
            }),
          ),
          if (label != null && label!.isNotEmpty) ...[
            const SizedBox(height: 14),
            Text(
              label!,
              style: OledTokens.microLabel.copyWith(
                color: Colors.white54,
                letterSpacing: 1.2,
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// Fallback view when a song only has plain unsynced lyrics or none yet.
class LyricEmptyOrPlainView extends StatelessWidget {
  const LyricEmptyOrPlainView({
    super.key,
    required this.frame,
  });

  final LyricFrameState frame;

  @override
  Widget build(BuildContext context) {
    final plain = frame.plainLyrics?.trim();
    if (plain != null && plain.isNotEmpty) {
      return SingleChildScrollView(
        physics: const BouncingScrollPhysics(),
        padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 40),
        child: Text(
          plain,
          textAlign: TextAlign.center,
          style: TextStyle(
            fontFamily: frame.lyricFontFamily,
            fontSize: 20,
            fontWeight: FontWeight.w600,
            height: 1.6,
            color: Colors.white70,
          ),
        ),
      );
    }

    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              frame.trackTitle,
              textAlign: TextAlign.center,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: OledTokens.sectionHeader.copyWith(
                fontFamily: frame.lyricFontFamily,
                color: Colors.white70,
              ),
            ),
            const SizedBox(height: 8),
            Text(
              'No synced lyrics for this song',
              textAlign: TextAlign.center,
              style: OledTokens.trackSubtitle.copyWith(
                fontFamily: frame.lyricFontFamily,
                color: Colors.white38,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

const Set<String> _stopWords = <String>{
  'the', 'a', 'an', 'in', 'on', 'of', 'to', 'and', 'or', 'is', 'are', 'am',
  'was', 'were', 'my', 'your', 'his', 'her', 'its', 'our', 'their', 'for',
  'with', 'at', 'by', 'from', 'up', 'down', 'out', 'it', 'that', 'this',
};

/// Picks one standout emphatic punch word index inside a lyric word list.
int pickEmphaticWordIndex(List<LyricWord> words) {
  if (words.isEmpty) return -1;
  var bestIdx = 0;
  var bestScore = -1;
  for (var i = 0; i < words.length; i++) {
    final clean = EmojiMatcher.normalizeWord(words[i].text);
    if (clean.isEmpty) continue;
    var score = clean.length;
    if (_stopWords.contains(clean)) {
      score -= 8;
    }
    if (EmojiMatcher.matchWord(words[i].text) != null) {
      score += 5;
    }
    if (i == words.length - 1) score += 2;
    if (score > bestScore) {
      bestScore = score;
      bestIdx = i;
    }
  }
  return bestIdx;
}

/// Splits long lines into balanced 3–6 word clusters around the active word.
List<({int index, LyricWord word})> visibleWordCluster(
  List<LyricWord> words,
  int activeWordIndex,
) {
  if (words.isEmpty) return const [];
  if (words.length <= 6) {
    return [
      for (var i = 0; i < words.length; i++) (index: i, word: words[i]),
    ];
  }
  final safeActive = activeWordIndex.clamp(0, words.length - 1);
  const clusterSize = 5;
  final start = (safeActive ~/ clusterSize) * clusterSize;
  final end = math.min(words.length, start + clusterSize);
  return [
    for (var i = start; i < end; i++) (index: i, word: words[i]),
  ];
}

/// Renders an emoji glyph using the platform color emoji font stack without
/// inheriting monospace or stylized display fonts that turn emojis monochrome
/// or render missing-glyph boxes on Android.
class EmojiGlyphText extends StatelessWidget {
  const EmojiGlyphText(
    this.emoji, {
    super.key,
    this.fontSize = 20,
    this.opacity = 1.0,
    this.shadows,
  });

  final String emoji;
  final double fontSize;
  final double opacity;
  final List<Shadow>? shadows;

  static const List<String> colorEmojiFallback = <String>[
    'Noto Color Emoji',
    'Apple Color Emoji',
    'Segoe UI Emoji',
  ];

  static TextStyle styleFor({
    required double fontSize,
    double opacity = 1.0,
    List<Shadow>? shadows,
  }) {
    return TextStyle(
      fontFamily: 'Noto Color Emoji',
      fontFamilyFallback: colorEmojiFallback,
      fontSize: fontSize,
      height: 1.1,
      letterSpacing: 0,
      color: Colors.white.withValues(alpha: opacity.clamp(0.0, 1.0)),
      decoration: TextDecoration.none,
      shadows: shadows,
    );
  }

  @override
  Widget build(BuildContext context) {
    return Text(
      emoji,
      textAlign: TextAlign.center,
      maxLines: 1,
      softWrap: false,
      style: styleFor(
        fontSize: fontSize,
        opacity: opacity,
        shadows: shadows,
      ),
    );
  }
}
