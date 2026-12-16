import 'package:material_ui/material_ui.dart';

import '../emoji_matcher.dart';
import '../lyric_viewport.dart';
import 'lyric_common.dart';

/// Style 4 — Codestyle Visual: Monospace syntax-highlighted stream combining
/// glowing accent syntax brackets, inline contextual emojis, and terminal bloom.
class CodestyleVisualLyricStyle extends StatelessWidget {
  const CodestyleVisualLyricStyle({
    super.key,
    required this.frame,
    this.isLandscapeDesk = false,
  });

  final LyricFrameState frame;
  final bool isLandscapeDesk;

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

    final idx = frame.activeLineIndex;
    final prevLine = idx > 0 ? frame.lines[idx - 1].text : null;
    final activeWordIdx = frame.activeWordIndex.clamp(0, words.length - 1);
    final activeWord = words[activeWordIdx];
    final typedChars = (activeWord.text.length * frame.wordProgress)
        .ceil()
        .clamp(0, activeWord.text.length);
    final partial = activeWord.text.substring(0, typedChars);

    final activeMatch = EmojiMatcher.matchWord(
      activeWord.text,
      enabled: frame.contextualEmojisEnabled,
    );
    EmojiMatch? emoji = activeMatch;
    if (emoji == null && frame.contextualEmojisEnabled) {
      for (var i = activeWordIdx; i >= 0; i--) {
        final fallback = EmojiMatcher.matchWord(words[i].text, enabled: true);
        if (fallback != null) {
          emoji = fallback;
          break;
        }
      }
    }

    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 24),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 640),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (prevLine != null && prevLine.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(bottom: 14),
                  child: Text(
                    '> [$prevLine]',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontFamily: frame.monoFontFamily,
                      fontSize: 14,
                      color: Colors.white38,
                    ),
                  ),
                ),
              Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  if (emoji != null) ...[
                    Container(
                      padding: const EdgeInsets.all(6),
                      decoration: BoxDecoration(
                        color: emoji.accentColor.withValues(alpha: 0.16),
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(
                          color: emoji.accentColor.withValues(alpha: 0.35),
                        ),
                        boxShadow: [
                          BoxShadow(
                            color: emoji.accentColor.withValues(alpha: 0.25),
                            blurRadius: 14,
                          ),
                        ],
                      ),
                      child: EmojiGlyphText(
                        emoji.emoji,
                        fontSize: 23,
                        shadows: [
                          Shadow(
                            color: emoji.accentColor.withValues(alpha: 0.45),
                            blurRadius: 10,
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 12),
                  ],
                  Expanded(
                    child: Wrap(
                      crossAxisAlignment: WrapCrossAlignment.center,
                      spacing: 8,
                      runSpacing: 6,
                      children: [
                        Text(
                          '//',
                          style: TextStyle(
                            fontFamily: frame.monoFontFamily,
                            fontSize: isLandscapeDesk ? 22 : 19,
                            color: frame.accentColor,
                          ),
                        ),
                        for (var i = 0; i < activeWordIdx; i++)
                          Text(
                            words[i].text,
                            style: TextStyle(
                              fontFamily: frame.monoFontFamily,
                              fontSize: isLandscapeDesk ? 26 : 22,
                              color: Colors.white.withValues(alpha: 0.88),
                            ),
                          ),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 4,
                            vertical: 1,
                          ),
                          decoration: BoxDecoration(
                            color: frame.secondaryColor.withValues(alpha: 0.16),
                            borderRadius: BorderRadius.circular(4),
                          ),
                          child: Text(
                            partial,
                            style: TextStyle(
                              fontFamily: frame.monoFontFamily,
                              fontSize: isLandscapeDesk ? 26 : 22,
                              fontWeight: FontWeight.w700,
                              color: Colors.white,
                              shadows: [
                                Shadow(
                                  color: frame.accentColor.withValues(alpha: 0.55),
                                  blurRadius: 12,
                                ),
                              ],
                            ),
                          ),
                        ),
                        Container(
                          width: 9,
                          height: 22,
                          decoration: BoxDecoration(
                            color: frame.accentColor,
                            borderRadius: BorderRadius.circular(1.5),
                            boxShadow: [
                              BoxShadow(
                                color: frame.accentColor.withValues(alpha: 0.6),
                                blurRadius: 10,
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
