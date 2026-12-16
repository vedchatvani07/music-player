import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/constants/app_constants.dart';
import '../../data/db/daos/settings_dao.dart';

/// User-selectable app typography mode persisted offline in Drift.
enum AppFontPreference {
  meloFont('melo', 'MELØ Font'),
  systemFont('system', 'System Font');

  const AppFontPreference(this.storageId, this.label);

  final String storageId;
  final String label;

  /// Font family passed into `ThemeData`, Cinema HUD, Share Card, and proportional
  /// lyric styles: bundled multi-weight `Satoshi` when [meloFont] is selected,
  /// or `null` to inherit the device's system font everywhere.
  String? get themeFontFamily =>
      this == AppFontPreference.meloFont ? 'Satoshi' : null;

  /// Effective font family for proportional animated lyric styles.
  String? get lyricFontFamily => themeFontFamily;

  /// Effective font family for monospace/mechanical lyric styles (`MeloMono`
  /// when MELØ Font is active, or `null` to follow System Font cleanly).
  String? get monoFontFamily =>
      this == AppFontPreference.meloFont ? 'MeloMono' : null;

  static AppFontPreference fromStorage(String? raw) {
    if (raw?.trim() == AppFontPreference.systemFont.storageId) {
      return AppFontPreference.systemFont;
    }
    return AppFontPreference.meloFont;
  }
}

class AppFontController extends StateNotifier<AppFontPreference> {
  AppFontController(this._settingsDao) : super(AppFontPreference.meloFont) {
    unawaited(_load());
  }

  final SettingsDao _settingsDao;
  bool _dirty = false;

  Future<void> _load() async {
    try {
      final raw = await _settingsDao.getSetting(AppConstants.settingAppFont);
      if (!mounted || _dirty) return;
      state = AppFontPreference.fromStorage(raw);
    } catch (_) {}
  }

  Future<void> setFontPreference(AppFontPreference pref) async {
    _dirty = true;
    state = pref;
    await _settingsDao.setSetting(AppConstants.settingAppFont, pref.storageId);
  }
}
