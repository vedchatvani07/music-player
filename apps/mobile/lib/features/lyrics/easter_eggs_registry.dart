import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';

import '../../core/theme/oled_tokens.dart';
import 'lyric_style_id.dart';
import 'spider_man_easter_egg.dart';

/// Non-destructive track-triggered Easter egg visual motif injected into
/// `LyricFrameState` and Auto-Variety style resolution.
@immutable
class ActiveEasterEgg {
  const ActiveEasterEgg({
    required this.era,
    required this.accentColor,
    required this.secondaryColor,
    this.autoVarietyStyle = LyricStyleId.web,
  });

  final SpiderManEra era;
  final Color accentColor;
  final Color secondaryColor;
  final LyricStyleId autoVarietyStyle;
}

/// Evaluates whether a playing track activates a hidden visual motif.
abstract final class EasterEggsRegistry {
  static ActiveEasterEgg? matchTrack({
    String? title,
    String? artist,
    String? album,
  }) {
    final era = getSpiderManEra(title: title, artist: artist, album: album);
    if (era == null) return null;
    return ActiveEasterEgg(
      era: era,
      accentColor: OledTokens.spiderManRed,
      secondaryColor: OledTokens.spiderManBlue,
      autoVarietyStyle: LyricStyleId.web,
    );
  }
}
