import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../../../core/theme/oled_tokens.dart';
import '../lyric_viewport.dart';
import 'lyric_common.dart';

/// Style 7 — Redacted: Declassified-document aesthetic (zero technical jargon)
/// where upcoming words sit behind solid censor bars that retract cleanly as
/// each word is sung.
class RedactedLyricStyle extends StatelessWidget {
  const RedactedLyricStyle({
    super.key,
    required this.frame,
    this.isLandscapeDesk = false,
  });

  final LyricFrameState frame;
  final bool isLandscapeDesk;

  @override
  Widget build(BuildContext context) {
    if (!frame.isInstrumental && !frame.isInterlude && frame.lines.isEmpty) {
      return LyricEmptyOrPlainView(frame: frame);
    }

    final activeIdx = frame.activeLineIndex;
    final center = math.max(0, activeIdx);
    final start = math.max(0, center - 1);
    final end = math.min(frame.lines.length, center + 3);

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 18),
      child: Column(
        children: [
          Container(
            padding: const EdgeInsets.only(bottom: 10),
            decoration: const BoxDecoration(
              border: Border(
                bottom: BorderSide(color: Color(0x14FFFFFF)),
              ),
            ),
            child: Row(
              children: [
                Text(
                  'CLASSIFIED',
                  style: TextStyle(
                    fontFamily: frame.monoFontFamily,
                    fontSize: 10,
                    letterSpacing: 1.8,
                    color: Colors.white38,
                  ),
                ),
                const Spacer(),
                Flexible(
                  child: Text(
                    frame.trackTitle.toUpperCase(),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontFamily: frame.monoFontFamily,
                      fontSize: 10,
                      letterSpacing: 1.4,
                      color: Colors.white38,
                    ),
                  ),
                ),
              ],
            ),
          ),
          Expanded(
            child: Center(
              child: (frame.isInstrumental || frame.isInterlude)
                  ? Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Container(
                          width: 48,
                          height: 14,
                          decoration: BoxDecoration(
                            color: const Color(0xFF16161B),
                            border: Border.all(
                              color: Colors.white.withValues(alpha: 0.16),
                            ),
                            borderRadius: BorderRadius.circular(2),
                          ),
                        ),
                        const SizedBox(width: 12),
                        Flexible(
                          child: Text(
                            'Audio Section Unclassified',
                            style: TextStyle(
                              fontFamily: frame.monoFontFamily,
                              fontSize: 13,
                              letterSpacing: 1.2,
                              color: Colors.white54,
                            ),
                          ),
                        ),
                      ],
                    )
                  : Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        for (var idx = start; idx < end; idx++)
                          _RedactedLineRow(
                            lineIndex: idx,
                            activeLineIndex: activeIdx,
                            activeWordIndex: frame.activeWordIndex,
                            wordProgress: frame.wordProgress,
                            words: LyricFrameState.synthesizeWordsIfEmpty(
                              frame.lines[idx],
                            ).map((w) => w.text).toList(),
                            fontSize: idx == activeIdx
                                ? (isLandscapeDesk ? 22.0 : 19.0)
                                : 15.0,
                            monoFontFamily: frame.monoFontFamily,
                          ),
                      ],
                    ),
            ),
          ),
          Container(
            padding: const EdgeInsets.only(top: 10),
            decoration: const BoxDecoration(
              border: Border(
                top: BorderSide(color: Color(0x10FFFFFF)),
              ),
            ),
            child: Row(
              children: [
                Text(
                  activeIdx >= 0
                      ? 'LINE ${(activeIdx + 1).toString().padLeft(2, '0')}'
                      : 'STANDBY',
                  style: TextStyle(
                    fontFamily: frame.monoFontFamily,
                    fontSize: 10,
                    letterSpacing: 1.6,
                    color: Colors.white30,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
                const Spacer(),
                Text(
                  'LIVE',
                  style: TextStyle(
                    fontFamily: frame.monoFontFamily,
                    fontSize: 10,
                    letterSpacing: 1.6,
                    color: Colors.white30,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _RedactedLineRow extends StatelessWidget {
  const _RedactedLineRow({
    required this.lineIndex,
    required this.activeLineIndex,
    required this.activeWordIndex,
    required this.wordProgress,
    required this.words,
    required this.fontSize,
    required this.monoFontFamily,
  });

  final int lineIndex;
  final int activeLineIndex;
  final int activeWordIndex;
  final double wordProgress;
  final List<String> words;
  final double fontSize;
  final String? monoFontFamily;

  @override
  Widget build(BuildContext context) {
    final isPast = lineIndex < activeLineIndex;
    final isCurrent = lineIndex == activeLineIndex;

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Opacity(
        opacity: isPast ? 0.36 : (isCurrent ? 1.0 : 0.72),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(
              width: 28,
              child: Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text(
                  (lineIndex + 1).toString().padLeft(2, '0'),
                  style: TextStyle(
                    fontFamily: monoFontFamily,
                    fontSize: 10,
                    color: Colors.white30,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ),
            ),
            Expanded(
              child: Wrap(
                spacing: 8,
                runSpacing: 6,
                children: List<Widget>.generate(words.length, (wIdx) {
                  double reveal = 0.0;
                  if (isPast) {
                    reveal = 1.0;
                  } else if (isCurrent) {
                    if (wIdx < activeWordIndex) {
                      reveal = 1.0;
                    } else if (wIdx == activeWordIndex) {
                      reveal = (wordProgress * 1.25).clamp(0.15, 1.0);
                    }
                  }

                  return Stack(
                    alignment: Alignment.centerLeft,
                    children: [
                      Text(
                        words[wIdx],
                        style: TextStyle(
                          fontFamily: monoFontFamily,
                          fontSize: fontSize,
                          fontWeight:
                              isCurrent ? FontWeight.w600 : FontWeight.w400,
                          color: isPast
                              ? Colors.white38
                              : (isCurrent && reveal > 0.1
                                  ? OledTokens.textPrimary
                                  : Colors.transparent),
                        ),
                      ),
                      if (reveal < 1.0)
                        Positioned.fill(
                          child: Align(
                            alignment: Alignment.centerRight,
                            child: FractionallySizedBox(
                              widthFactor: (1.0 - reveal).clamp(0.0, 1.0),
                              heightFactor: 0.88,
                              child: Container(
                                decoration: BoxDecoration(
                                  color: const Color(0xFF16161B),
                                  borderRadius: BorderRadius.circular(2),
                                  border: Border.all(
                                    color: Colors.white.withValues(alpha: 0.12),
                                    width: 0.8,
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                    ],
                  );
                }),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
