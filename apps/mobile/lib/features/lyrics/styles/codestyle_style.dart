import 'package:material_ui/material_ui.dart';

import '../../../core/theme/oled_tokens.dart';
import '../lyric_viewport.dart';
import 'lyric_common.dart';

/// Style 3 — Codestyle: Monospace terminal stream (`> on the road`, `//` prefix,
/// dimmed receding history above, and a glowing block cursor tracking `wordProgress`).
class CodestyleLyricStyle extends StatelessWidget {
  const CodestyleLyricStyle({
    super.key,
    required this.frame,
    this.isLandscapeDesk = false,
  });

  final LyricFrameState frame;
  final bool isLandscapeDesk;

  @override
  Widget build(BuildContext context) {
    if (frame.isInstrumental || frame.isInterlude) {
      return Center(
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              '// instrumental break',
              style: TextStyle(
                fontFamily: frame.monoFontFamily,
                fontSize: 15,
                color: Colors.white38,
              ),
            ),
            const SizedBox(width: 8),
            _CaretBlock(visible: ((frame.elapsedSeconds * 2.2).floor().isEven)),
          ],
        ),
      );
    }

    final words = frame.activeWords;
    if (words.isEmpty) {
      return LyricEmptyOrPlainView(frame: frame);
    }

    final idx = frame.activeLineIndex;
    final prevLine2 = idx > 1 ? frame.lines[idx - 2].text : null;
    final prevLine1 = idx > 0 ? frame.lines[idx - 1].text : null;

    final activeWordIdx = frame.activeWordIndex.clamp(0, words.length - 1);
    final emphIdx = pickEmphaticWordIndex(words);
    final activeWord = words[activeWordIdx];
    final typedChars = (activeWord.text.length * frame.wordProgress)
        .ceil()
        .clamp(0, activeWord.text.length);
    final partial = activeWord.text.substring(0, typedChars);
    final caretVisible = ((frame.elapsedSeconds * 2.4).floor().isEven);

    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 24),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 640),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (prevLine2 != null && prevLine2.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(bottom: 10),
                  child: Text(
                    '> $prevLine2',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontFamily: frame.monoFontFamily,
                      fontSize: 13,
                      color: Colors.white24,
                    ),
                  ),
                ),
              if (prevLine1 != null && prevLine1.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(bottom: 14),
                  child: Text(
                    '> $prevLine1',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontFamily: frame.monoFontFamily,
                      fontSize: 15,
                      color: Colors.white38,
                    ),
                  ),
                ),
              Wrap(
                crossAxisAlignment: WrapCrossAlignment.center,
                spacing: 8,
                runSpacing: 6,
                children: [
                  Text(
                    '//',
                    style: TextStyle(
                      fontFamily: frame.monoFontFamily,
                      fontSize: isLandscapeDesk ? 22 : 19,
                      color: const Color(0xFF38BDF8).withValues(alpha: 0.82),
                    ),
                  ),
                  for (var i = 0; i < activeWordIdx; i++)
                    Text(
                      words[i].text,
                      style: TextStyle(
                        fontFamily: frame.monoFontFamily,
                        fontSize: isLandscapeDesk ? 26 : 22,
                        fontWeight: FontWeight.w500,
                        color: Colors.white.withValues(alpha: 0.9),
                      ),
                    ),
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (activeWordIdx == emphIdx)
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 6,
                            vertical: 2,
                          ),
                          decoration: BoxDecoration(
                            color: Colors.white,
                            borderRadius: BorderRadius.circular(3),
                          ),
                          child: Text(
                            partial,
                            style: TextStyle(
                              fontFamily: frame.monoFontFamily,
                              fontSize: isLandscapeDesk ? 26 : 22,
                              fontWeight: FontWeight.w700,
                              color: OledTokens.oledBlack,
                            ),
                          ),
                        )
                      else
                        Text(
                          partial,
                          style: TextStyle(
                            fontFamily: frame.monoFontFamily,
                            fontSize: isLandscapeDesk ? 26 : 22,
                            fontWeight: FontWeight.w600,
                            color: Colors.white,
                          ),
                        ),
                      const SizedBox(width: 3),
                      _CaretBlock(visible: caretVisible),
                    ],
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

class _CaretBlock extends StatelessWidget {
  const _CaretBlock({required this.visible});

  final bool visible;

  @override
  Widget build(BuildContext context) {
    return AnimatedOpacity(
      opacity: visible ? 1.0 : 0.25,
      duration: const Duration(milliseconds: 120),
      child: Container(
        width: 10,
        height: 24,
        decoration: BoxDecoration(
          color: const Color(0xFFFF2A1F),
          borderRadius: BorderRadius.circular(1.5),
          boxShadow: [
            BoxShadow(
              color: const Color(0xFFFF2A1F).withValues(alpha: 0.65),
              blurRadius: 10,
            ),
          ],
        ),
      ),
    );
  }
}
