import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/constants/app_constants.dart';
import '../../../data/db/daos/settings_dao.dart';

/// Default visual backdrop style for the Now Playing screen.
enum NowPlayingBackdropMode {
  livingCover('living_cover', 'Living Cover'),
  oledMinimal('oled_minimal', 'OLED Minimal');

  const NowPlayingBackdropMode(this.storageId, this.label);
  final String storageId;
  final String label;

  static NowPlayingBackdropMode fromStorage(String? raw) {
    for (final mode in NowPlayingBackdropMode.values) {
      if (mode.storageId == raw) return mode;
    }
    return NowPlayingBackdropMode.livingCover;
  }
}

/// Visual background style for OLED Cinema Mode.
enum CinemaBackdropMode {
  livingCover('living_cover', 'Living Cover'),
  pureOled('pure_oled', 'Pure OLED');

  const CinemaBackdropMode(this.storageId, this.label);
  final String storageId;
  final String label;

  static CinemaBackdropMode fromStorage(String? raw) {
    for (final mode in CinemaBackdropMode.values) {
      if (mode.storageId == raw) return mode;
    }
    return CinemaBackdropMode.livingCover;
  }
}

class NowPlayingBackdropNotifier extends StateNotifier<NowPlayingBackdropMode> {
  NowPlayingBackdropNotifier(this._settingsDao)
      : super(NowPlayingBackdropMode.livingCover) {
    unawaited(_loadSaved());
  }

  final SettingsDao _settingsDao;
  bool _userChanged = false;

  Future<void> _loadSaved() async {
    try {
      final raw = await _settingsDao.getSetting(
        AppConstants.settingNowPlayingBackdropMode,
      );
      if (!_userChanged && mounted && raw != null) {
        state = NowPlayingBackdropMode.fromStorage(raw);
      }
    } catch (_) {}
  }

  Future<void> setMode(NowPlayingBackdropMode mode) async {
    _userChanged = true;
    state = mode;
    try {
      await _settingsDao.setSetting(
        AppConstants.settingNowPlayingBackdropMode,
        mode.storageId,
      );
    } catch (_) {}
  }

  Future<void> toggle() {
    final next = state == NowPlayingBackdropMode.livingCover
        ? NowPlayingBackdropMode.oledMinimal
        : NowPlayingBackdropMode.livingCover;
    return setMode(next);
  }
}

class CinemaBackdropNotifier extends StateNotifier<CinemaBackdropMode> {
  CinemaBackdropNotifier(this._settingsDao)
      : super(CinemaBackdropMode.livingCover) {
    unawaited(_loadSaved());
  }

  final SettingsDao _settingsDao;
  bool _userChanged = false;

  Future<void> _loadSaved() async {
    try {
      final raw = await _settingsDao.getSetting(
        AppConstants.settingCinemaBackdropMode,
      );
      if (!_userChanged && mounted && raw != null) {
        state = CinemaBackdropMode.fromStorage(raw);
      }
    } catch (_) {}
  }

  Future<void> setMode(CinemaBackdropMode mode) async {
    _userChanged = true;
    state = mode;
    try {
      await _settingsDao.setSetting(
        AppConstants.settingCinemaBackdropMode,
        mode.storageId,
      );
    } catch (_) {}
  }

  Future<void> toggle() {
    final next = state == CinemaBackdropMode.livingCover
        ? CinemaBackdropMode.pureOled
        : CinemaBackdropMode.livingCover;
    return setMode(next);
  }
}
