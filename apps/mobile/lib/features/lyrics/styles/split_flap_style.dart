import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../../../core/theme/oled_tokens.dart';
import '../lyric_viewport.dart';
import 'lyric_common.dart';

/// Style 6 — Split-Flap: Mechanical airport-board flip cards using
/// `Matrix4.rotationX` perspective transforms with top/bottom split halves and
/// a subtle hinge shadow.
class SplitFlapLyricStyle extends StatelessWidget {
  const SplitFlapLyricStyle({
    super.key,
    required this.frame,
    this.isLandscapeDesk = false,
  });

  final LyricFrameState frame;
  final bool isLandscapeDesk;

  static const String _alphabet = 'ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-!?';

  List<String> _splitRows(String text, int maxPerRow) {
    final words = text.trim().toUpperCase().split(RegExp(r'\s+')).where((w) => w.isNotEmpty);
    if (words.isEmpty) return const [' '];
    final rows = <String>[];
    var current = '';
    for (final word in words) {
      if (current.isEmpty) {
        current = word.substring(0, math.min(word.length, maxPerRow));
      } else if (current.length + 1 + word.length <= maxPerRow) {
        current = '$current $word';
      } else {
        rows.add(current);
        current = word.substring(0, math.min(word.length, maxPerRow));
      }
    }
    if (current.isNotEmpty) rows.add(current);
    return rows.take(3).toList();
  }

  @override
  Widget build(BuildContext context) {
    final activeLine = frame.activeLine;
    final targetText = frame.isInstrumental || frame.isInterlude
        ? 'INSTRUMENTAL'
        : (activeLine?.text.trim().isNotEmpty == true
            ? activeLine!.text
            : frame.trackTitle);
    if (targetText.trim().isEmpty) {
      return LyricEmptyOrPlainView(frame: frame);
    }

    final maxChars = isLandscapeDesk ? 18 : 13;
    final rows = _splitRows(targetText, maxChars);
    final elapsedMs = activeLine != null
        ? math.max(0, frame.positionMs - activeLine.startMs)
        : 500;
    final flipStep = (elapsedMs ~/ 72).clamp(0, 4);
    final flipAngle = flipStep < 4 ? (-0.28 + (flipStep % 2) * 0.14) : 0.0;

    final lineNum = (math.max(0, frame.activeLineIndex) + 1).toString().padLeft(2, '0');
    final totalNum = math.max(1, frame.lines.length).toString().padLeft(2, '0');

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 18),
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
                Container(
                  width: 6,
                  height: 6,
                  decoration: BoxDecoration(
                    color: const Color(0xFFFBBF24),
                    borderRadius: BorderRadius.circular(1.5),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    frame.trackTitle.toUpperCase(),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontFamily: frame.monoFontFamily,
                      fontSize: 10,
                      letterSpacing: 1.8,
                      color: Colors.white54,
                    ),
                  ),
                ),
                Text(
                  '$lineNum / $totalNum',
                  style: TextStyle(
                    fontFamily: frame.monoFontFamily,
                    fontSize: 10,
                    letterSpacing: 1.4,
                    color: Colors.white54,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ],
            ),
          ),
          const Spacer(),
          Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (var rIdx = 0; rIdx < rows.length; rIdx++)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 5),
                  child: Wrap(
                    alignment: WrapAlignment.center,
                    spacing: 4,
                    runSpacing: 4,
                    children: [
                      for (var cIdx = 0; cIdx < rows[rIdx].length; cIdx++)
                        _buildFlapTile(
                          targetChar: rows[rIdx][cIdx],
                          rowIdx: rIdx,
                          colIdx: cIdx,
                          lineIndex: frame.activeLineIndex,
                          flipStep: flipStep,
                          flipAngle: flipAngle,
                          tileW: isLandscapeDesk ? 28.0 : 23.0,
                          tileH: isLandscapeDesk ? 42.0 : 35.0,
                          monoFontFamily: frame.monoFontFamily,
                        ),
                    ],
                  ),
                ),
            ],
          ),
          const Spacer(),
        ],
      ),
    );
  }

  Widget _buildFlapTile({
    required String targetChar,
    required int rowIdx,
    required int colIdx,
    required int lineIndex,
    required int flipStep,
    required double flipAngle,
    required double tileW,
    required double tileH,
    required String? monoFontFamily,
  }) {
    if (targetChar == ' ') {
      return SizedBox(width: tileW * 0.45, height: tileH);
    }

    final displayChar = flipStep >= 4
        ? targetChar
        : _alphabet[(lineIndex.abs() * 31 + rowIdx * 17 + colIdx * 13 + flipStep * 7) %
            _alphabet.length];

    return Transform(
      alignment: Alignment.center,
      transform: Matrix4.identity()
        ..setEntry(3, 2, 0.004)
        ..rotateX(flipAngle),
      child: Container(
        width: tileW,
        height: tileH,
        decoration: BoxDecoration(
          color: const Color(0xFF111115),
          borderRadius: BorderRadius.circular(5),
          border: Border.all(color: Colors.white.withValues(alpha: 0.10)),
          boxShadow: const [
            BoxShadow(color: Colors.black87, blurRadius: 4, offset: Offset(0, 2)),
          ],
        ),
        child: Stack(
          alignment: Alignment.center,
          children: [
            Text(
              displayChar,
              style: TextStyle(
                fontFamily: monoFontFamily,
                fontSize: tileW * 0.72,
                fontWeight: FontWeight.w800,
                color: OledTokens.textPrimary,
                height: 1.0,
              ),
            ),
            Positioned.fill(
              child: Align(
                alignment: Alignment.center,
                child: Container(
                  height: 1.5,
                  color: Colors.black.withValues(alpha: 0.85),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
