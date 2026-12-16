import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../core/theme/oled_tokens.dart';
import '../features/settings/app_font_controller.dart';

/// Pitch-black OLED Material 3 theme and edge-to-edge system UI styling.
abstract final class OledTheme {
  static final Color hairlineColor = Colors.white.withValues(alpha: 0.08);
  static final Color secondaryTextColor = Colors.white.withValues(alpha: 0.65);
  static final Color mutedTextColor = Colors.white.withValues(alpha: 0.42);
  static final Color activePillColor = Colors.white.withValues(alpha: 0.12);

  static const SystemUiOverlayStyle systemOverlayStyle = SystemUiOverlayStyle(
    statusBarColor: Colors.transparent,
    statusBarIconBrightness: Brightness.light,
    statusBarBrightness: Brightness.dark,
    systemNavigationBarColor: Colors.transparent,
    systemNavigationBarIconBrightness: Brightness.light,
    systemNavigationBarDividerColor: Colors.transparent,
    systemNavigationBarContrastEnforced: false,
  );

  static void applySystemUiOverlayStyle() {
    SystemChrome.setSystemUIOverlayStyle(systemOverlayStyle);
  }

  static ThemeData get darkTheme => themeFor(AppFontPreference.meloFont);

  static ThemeData themeFor(AppFontPreference fontPref) {
    final fontFamily = fontPref.themeFontFamily;
    final base = ThemeData.dark(useMaterial3: true);
    final appliedBaseTextTheme = fontFamily != null
        ? base.textTheme.apply(fontFamily: fontFamily)
        : base.textTheme;
    return base.copyWith(
      brightness: Brightness.dark,
      scaffoldBackgroundColor: OledTokens.oledBlack,
      canvasColor: OledTokens.oledBlack,
      cardColor: OledTokens.obsidianSurface,
      dividerColor: hairlineColor,
      colorScheme: ColorScheme.dark(
        surface: OledTokens.obsidianSurface,
        primary: Colors.white,
        secondary: OledTokens.defaultAccentSecondary,
        onSurface: Colors.white,
        onPrimary: OledTokens.oledBlack,
        outline: hairlineColor,
        error: OledTokens.statusDanger,
      ),
      textTheme: appliedBaseTextTheme.copyWith(
        headlineLarge: OledTokens.displayTitle.copyWith(
          fontFamily: fontFamily,
          letterSpacing: -0.4,
          color: Colors.white,
        ),
        headlineMedium: OledTokens.displayTitle.copyWith(
          fontFamily: fontFamily,
          letterSpacing: -0.4,
          color: Colors.white,
        ),
        titleLarge: OledTokens.sectionHeader.copyWith(
          fontFamily: fontFamily,
          fontSize: 20,
          fontWeight: FontWeight.w700,
          letterSpacing: -0.3,
          color: Colors.white,
        ),
        titleMedium: OledTokens.trackTitle.copyWith(
          fontFamily: fontFamily,
          fontSize: 14,
          fontWeight: FontWeight.w600,
          color: Colors.white,
        ),
        bodyMedium: OledTokens.trackSubtitle.copyWith(
          fontFamily: fontFamily,
          fontSize: 12,
          fontWeight: FontWeight.w400,
          color: secondaryTextColor,
        ),
        bodySmall: OledTokens.microLabel.copyWith(
          fontFamily: fontFamily,
          color: mutedTextColor,
        ),
      ),
      cardTheme: CardThemeData(
        color: OledTokens.obsidianSurface,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(OledTokens.radiusCard),
          side: BorderSide(color: hairlineColor),
        ),
      ),
      navigationBarTheme: NavigationBarThemeData(
        backgroundColor: OledTokens.obsidianSurface,
        surfaceTintColor: Colors.transparent,
        indicatorColor: activePillColor,
        labelTextStyle: WidgetStateProperty.resolveWith((states) {
          final isSelected = states.contains(WidgetState.selected);
          return TextStyle(
            fontFamily: fontFamily,
            fontSize: 11,
            fontWeight: isSelected ? FontWeight.w600 : FontWeight.w500,
            color: isSelected ? Colors.white : secondaryTextColor,
          );
        }),
        iconTheme: WidgetStateProperty.resolveWith((states) {
          final isSelected = states.contains(WidgetState.selected);
          return IconThemeData(
            color: isSelected ? Colors.white : secondaryTextColor,
            size: 22,
          );
        }),
      ),
      bottomSheetTheme: BottomSheetThemeData(
        backgroundColor: OledTokens.obsidianSurface,
        surfaceTintColor: Colors.transparent,
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
        ),
      ),
      snackBarTheme: SnackBarThemeData(
        backgroundColor: OledTokens.obsidianSurface,
        contentTextStyle: OledTokens.trackSubtitle.copyWith(
          fontFamily: fontFamily,
          color: Colors.white,
        ),
        actionTextColor: Colors.white,
        behavior: SnackBarBehavior.floating,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(OledTokens.radiusCard),
          side: BorderSide(color: hairlineColor),
        ),
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: OledTokens.obsidianSurface,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(OledTokens.radiusCard),
          side: BorderSide(color: hairlineColor),
        ),
      ),
    );
  }
}
