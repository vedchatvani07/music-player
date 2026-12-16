import 'package:material_ui/material_ui.dart';

import '../../../core/theme/oled_tokens.dart';
import '../emoji_matcher.dart';
import '../lyric_viewport.dart';
import 'lyric_common.dart';

/// Style 5 — Native Design: Mobile chat-bubble thread with clean timestamp
/// header, alternating incoming obsidian and outgoing accent bubbles, and
/// contextual inline emoji reactions.
class NativeDesignLyricStyle extends StatelessWidget {
  const NativeDesignLyricStyle({
    super.key,
    required this.frame,
    this.onSeek,
  });

  final LyricFrameState frame;
  final ValueChanged<Duration>? onSeek;

  @override
  Widget build(BuildContext context) {
    if (frame.isInstrumental || frame.isInterlude) {
      return LyricInterludeDots(
        progress: frame.interludeProgress,
        color: frame.accentColor,
      );
    }
    if (frame.lines.isEmpty || frame.activeLineIndex < 0) {
      return LyricEmptyOrPlainView(frame: frame);
    }

    final now = DateTime.now();
    final hh = now.hour.toString().padLeft(2, '0');
    final mm = now.minute.toString().padLeft(2, '0');

    final activeIdx = frame.activeLineIndex.clamp(0, frame.lines.length - 1);
    final startIdx = (activeIdx - 3).clamp(0, frame.lines.length - 1);
    final visibleLines = frame.lines.sublist(startIdx, activeIdx + 1);

    final outgoingTint = frame.accentColor.computeLuminance() > 0.72
        ? const Color(0xFF0A84FF)
        : frame.accentColor;

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 16),
      child: Column(
        children: [
          Text(
            '$hh:$mm',
            style: const TextStyle(
              fontSize: 36,
              fontWeight: FontWeight.w700,
              letterSpacing: -1.0,
              color: Colors.white70,
              fontFeatures: [FontFeature.tabularFigures()],
            ),
          ),
          const SizedBox(height: 2),
          Text(
            frame.artistName.isNotEmpty
                ? '${frame.trackTitle} · ${frame.artistName}'
                : frame.trackTitle,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: OledTokens.microLabel.copyWith(color: Colors.white38),
          ),
          const Spacer(),
          Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: List<Widget>.generate(visibleLines.length, (i) {
              final lineIdx = startIdx + i;
              final line = visibleLines[i];
              final isCurrent = lineIdx == activeIdx;
              final isOutgoing = lineIdx.isOdd;
              final words = LyricFrameState.synthesizeWordsIfEmpty(line);
              final inlineEmojis = isCurrent
                  ? EmojiMatcher.pickInlineWordEmojis(
                      [for (final w in words) w.text],
                      enabled: frame.contextualEmojisEnabled,
                      maxCount: 2,
                    )
                  : const <int, EmojiMatch>{};

              EmojiMatch? reactionMatch;
              if (frame.contextualEmojisEnabled) {
                for (final w in words) {
                  final match = EmojiMatcher.matchWord(w.text, enabled: true);
                  if (match != null) {
                    reactionMatch = match;
                    break;
                  }
                }
              }

              return Padding(
                padding: const EdgeInsets.only(bottom: 10),
                child: Align(
                  alignment:
                      isOutgoing ? Alignment.centerRight : Alignment.centerLeft,
                  child: GestureDetector(
                    onTap: () => onSeek?.call(Duration(milliseconds: line.startMs)),
                    child: Stack(
                      clipBehavior: Clip.none,
                      children: [
                        AnimatedContainer(
                          duration: const Duration(milliseconds: 220),
                          constraints: const BoxConstraints(maxWidth: 300),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 16,
                            vertical: 10,
                          ),
                          decoration: BoxDecoration(
                            color: isOutgoing
                                ? outgoingTint.withValues(
                                    alpha: isCurrent ? 0.94 : 0.45,
                                  )
                                : Colors.white.withValues(
                                    alpha: isCurrent ? 0.18 : 0.08,
                                  ),
                            borderRadius: BorderRadius.only(
                              topLeft: const Radius.circular(18),
                              topRight: const Radius.circular(18),
                              bottomLeft: Radius.circular(isOutgoing ? 18 : 5),
                              bottomRight: Radius.circular(isOutgoing ? 5 : 18),
                            ),
                            border: isCurrent
                                ? Border.all(
                                    color: Colors.white.withValues(alpha: 0.24),
                                    width: 0.75,
                                  )
                                : null,
                          ),
                          child: isCurrent && words.isNotEmpty
                              ? Wrap(
                                  spacing: 5,
                                  runSpacing: 2,
                                  crossAxisAlignment: WrapCrossAlignment.center,
                                  children: List<Widget>.generate(words.length, (wIdx) {
                                    final spoken = wIdx <= frame.activeWordIndex;
                                    final inlineMatch = inlineEmojis[wIdx];
                                    return Row(
                                      mainAxisSize: MainAxisSize.min,
                                      crossAxisAlignment: CrossAxisAlignment.center,
                                      children: [
                                        Text(
                                          words[wIdx].text,
                                          style: TextStyle(
                                            fontSize: 16.5,
                                            fontWeight: spoken
                                                ? FontWeight.w700
                                                : FontWeight.w500,
                                            color: Colors.white.withValues(
                                              alpha: spoken ? 1.0 : 0.56,
                                            ),
                                          ),
                                        ),
                                        if (inlineMatch != null && spoken) ...[
                                          const SizedBox(width: 4),
                                          EmojiGlyphText(
                                            inlineMatch.emoji,
                                            fontSize: 16,
                                          ),
                                        ],
                                      ],
                                    );
                                  }),
                                )
                              : Text(
                                  line.text,
                                  style: TextStyle(
                                    fontSize: 14.5,
                                    fontWeight: FontWeight.w500,
                                    color: Colors.white.withValues(alpha: 0.65),
                                  ),
                                ),
                        ),
                        if (reactionMatch != null && isCurrent)
                          Positioned(
                            right: isOutgoing ? null : -10,
                            left: isOutgoing ? -10 : null,
                            top: -10,
                            child: Container(
                              padding: const EdgeInsets.all(4),
                              decoration: BoxDecoration(
                                color: OledTokens.obsidianElevated,
                                shape: BoxShape.circle,
                                border: Border.all(color: Colors.white24),
                              ),
                              child: EmojiGlyphText(
                                reactionMatch.emoji,
                                fontSize: 13,
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
              );
            }),
          ),
          const Spacer(flex: 1),
        ],
      ),
    );
  }
}
