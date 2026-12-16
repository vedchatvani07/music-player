import 'package:material_ui/material_ui.dart';

import '../../../core/theme/oled_tokens.dart';
import '../lyric_viewport.dart';
import 'lyric_common.dart';

/// Style 8 — Glass Lens: Horizontal optical magnifying band centered on the
/// active word using `Transform.scale(1.12)`, chromatic edge highlight, and a
/// crisp top specular hairline (zero per-word BackdropFilter passes).
class GlassLensLyricStyle extends StatelessWidget {
  const GlassLensLyricStyle({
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

    final activeIdx = frame.activeWordIndex.clamp(0, words.length - 1);

    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 24),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 680),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                frame.trackTitle,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: OledTokens.microLabel.copyWith(color: Colors.white38),
              ),
              const SizedBox(height: 28),
              Wrap(
                alignment: WrapAlignment.center,
                crossAxisAlignment: WrapCrossAlignment.center,
                spacing: 10,
                runSpacing: 12,
                children: List<Widget>.generate(words.length, (idx) {
                  final isCurrent = idx == activeIdx;
                  final isPast = idx < activeIdx;
                  final fontSize = isLandscapeDesk ? 29.0 : 25.0;

                  if (!isCurrent) {
                    return Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 4,
                        vertical: 4,
                      ),
                      child: Text(
                        words[idx].text,
                        style: TextStyle(
                          fontSize: fontSize,
                          fontWeight: FontWeight.w600,
                          color: Colors.white.withValues(
                            alpha: isPast ? 0.56 : 0.34,
                          ),
                        ),
                      ),
                    );
                  }

                  return Transform.scale(
                    scale: 1.12,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 6,
                      ),
                      decoration: BoxDecoration(
                        color: Colors.white.withValues(alpha: 0.14),
                        borderRadius: BorderRadius.circular(14),
                        border: Border.all(
                          color: Colors.white.withValues(alpha: 0.34),
                          width: 0.9,
                        ),
                        gradient: LinearGradient(
                          begin: Alignment.topCenter,
                          end: Alignment.bottomCenter,
                          colors: [
                            Colors.white.withValues(alpha: 0.22),
                            frame.accentColor.withValues(alpha: 0.10),
                          ],
                        ),
                        boxShadow: [
                          BoxShadow(
                            color: frame.accentColor.withValues(alpha: 0.22),
                            blurRadius: 18,
                          ),
                        ],
                      ),
                      child: Text(
                        words[idx].text,
                        style: TextStyle(
                          fontSize: fontSize,
                          fontWeight: FontWeight.w800,
                          color: Colors.white,
                          shadows: const [
                            Shadow(
                              color: Color(0x88FF3C5A),
                              offset: Offset(-0.7, 0),
                            ),
                            Shadow(
                              color: Color(0x883CD2FF),
                              offset: Offset(0.7, 0),
                            ),
                          ],
                        ),
                      ),
                    ),
                  );
                }),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
