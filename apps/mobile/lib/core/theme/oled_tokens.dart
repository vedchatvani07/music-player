import 'package:flutter/painting.dart';

/// Pure OLED & smoked-glass design tokens for MELØ Mobile.
abstract final class OledTokens {
  // Core OLED Surfaces
  static const Color oledBlack = Color(0xFF000000);
  static const Color obsidianSurface = Color(0xFF0D0D0F);
  static const Color obsidianElevated = Color(0xFF16161A);
  static const Color glassTint = Color(0xB80E0E11); // #0E0E11 @ 72%
  static const Color hairlineBorder = Color(0x14FFFFFF); // #FFFFFF @ 8%
  static const Color glassSpecularTop = Color(0x1FFFFFFF); // #FFFFFF @ 12%
  static const Color glassSpecularBottom = Color(0x0AFFFFFF); // #FFFFFF @ 4%

  // Typography Colors
  static const Color textPrimary = Color(0xFFF5F5F7);
  static const Color textSecondary = Color(0xFFA1A1AA);
  static const Color textMuted = Color(0xFF63636B);

  // Neutral / Monochrome Fallback Dynamic Accents
  static const Color defaultAccentPrimary = Color(0xFFFFFFFF);
  static const Color defaultAccentSecondary = Color(0xFFD4D4D8);

  // Semantic Accents
  static const Color spiderManRed = Color(0xFFE11D48);
  static const Color spiderManBlue = Color(0xFF2563EB);
  static const Color statusSuccess = Color(0xFF34D399);
  static const Color statusDanger = Color(0xFFEF4444);

  // Radii & Spacing
  static const double radiusPill = 999.0;
  static const double radiusCard = 16.0;
  static const double radiusArtwork = 12.0;
  static const double radiusThumb = 8.0;

  // Typography Styles (inherit ThemeData fontFamily so MELØ Font / System Font
  // switches apply live across every screen)
  static const TextStyle displayTitle = TextStyle(
    fontSize: 28,
    fontWeight: FontWeight.w700,
    letterSpacing: -0.4,
    color: textPrimary,
  );

  static const TextStyle sectionHeader = TextStyle(
    fontSize: 20,
    fontWeight: FontWeight.w700,
    letterSpacing: -0.3,
    color: textPrimary,
  );

  static const TextStyle trackTitle = TextStyle(
    fontSize: 14,
    fontWeight: FontWeight.w600,
    color: textPrimary,
  );

  static const TextStyle trackSubtitle = TextStyle(
    fontSize: 12,
    fontWeight: FontWeight.w400,
    color: textSecondary,
  );

  static const TextStyle microLabel = TextStyle(
    fontSize: 11,
    fontWeight: FontWeight.w500,
    color: textMuted,
  );

  static const TextStyle tabularTimestamp = TextStyle(
    fontSize: 11,
    fontWeight: FontWeight.w500,
    color: textSecondary,
    fontFeatures: [FontFeature.tabularFigures()],
  );
}
