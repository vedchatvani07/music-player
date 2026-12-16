import 'package:material_ui/material_ui.dart';

import '../../../core/theme/oled_tokens.dart';
import '../emoji_matcher.dart';
import '../lyric_viewport.dart';
import 'lyric_common.dart';

/// Style 2 — Visual: Expressive kinetic typography with bold weight shifts
/// and contextual inline emojis animating beside key spoken words.
class VisualLyricStyle extends StatelessWidget {
  const VisualLyricStyle({
    super.key,
    required this.frame,
    this.isLandscapeDesk = false,
  });

  final LyricFrameState frame;
  final bool isLandscapeDesk;

  static const List<double> _staggers = <double>[-16, 14, -10, 16, -12, 10];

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

    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 28),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: cluster.where((e) => e.index <= activeIdx).map((entry) {
            final idx = entry.index;
            final isCurrent = idx == activeIdx;
            final isEmph = idx == emphIdx;
            final staggerX = _staggers[idx % _staggers.length];
            final emoji = EmojiMatcher.matchWord(
              entry.word.text,
              enabled: frame.contextualEmojisEnabled,
            );

            return Padding(
              padding: const EdgeInsets.symmetric(vertical: 4),
              child: Transform.translate(
                offset: Offset(staggerX, 0),
                child: AnimatedScale(
                  scale: isCurrent ? 1.0 : 0.85,
                  duration: const Duration(milliseconds: 220),
                  curve: Curves.easeOutCubic,
                  child: AnimatedOpacity(
                    opacity: isCurrent ? 1.0 : 0.68,
                    duration: const Duration(milliseconds: 200),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (emoji != null) ...[
                          AnimatedScale(
                            scale: isCurrent ? 1.18 : 0.92,
                            duration: const Duration(milliseconds: 200),
                            child: EmojiGlyphText(
                              emoji.emoji,
                              fontSize: isCurrent
                                  ? (isLandscapeDesk ? 36 : 31)
                                  : 23,
                              shadows: [
                                Shadow(
                                  color: emoji.accentColor.withValues(alpha: 0.45),
                                  blurRadius: 12,
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(width: 10),
                        ],
                        if (isEmph)
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 12,
                              vertical: 3,
                            ),
                            decoration: BoxDecoration(
                              color: Colors.white,
                              borderRadius: BorderRadius.circular(3),
                            ),
                            child: Text(
                              entry.word.text,
                              style: TextStyle(
                                fontSize: isLandscapeDesk ? 34 : 29,
                                fontWeight: FontWeight.w800,
                                color: OledTokens.oledBlack,
                              ),
                            ),
                          )
                        else
                          Text(
                            entry.word.text,
                            style: TextStyle(
                              fontSize: isLandscapeDesk ? 33 : 28,
                              fontWeight: isCurrent
                                  ? FontWeight.w700
                                  : FontWeight.w500,
                              color: Colors.white,
                              shadows: isCurrent
                                  ? [
                                      Shadow(
                                        color: frame.accentColor.withValues(
                                          alpha: 0.45,
                                        ),
                                        blurRadius: 16,
                                      ),
                                    ]
                                  : null,
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
              ),
            );
          }).toList(),
        ),
      ),
    );
  }
}
