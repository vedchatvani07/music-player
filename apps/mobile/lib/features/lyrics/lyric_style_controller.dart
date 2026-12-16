import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/constants/app_constants.dart';
import '../../data/db/daos/lyrics_dao.dart';
import '../../data/db/daos/settings_dao.dart';
import '../../data/db/daos/tracks_dao.dart';
import '../../data/models/track.dart';
import 'easter_eggs_registry.dart';
import 'lyric_style_id.dart';

@immutable
class LyricPreferencesState {
  const LyricPreferencesState({
    this.selectionMode = LyricSelectionMode.auto,
    this.fixedStyle = LyricStyleId.ship,
    this.pinnedStyles = const <String, LyricStyleId>{},
    this.contextualEmojisEnabled = true,
    this.autoLandscapeCinema = true,
    this.showDeskClock = true,
    this.cinemaClassicView = false,
    this.nowPlayingAnimatedMode = false,
  });

  final LyricSelectionMode selectionMode;
  final LyricStyleId fixedStyle;
  final Map<String, LyricStyleId> pinnedStyles;
  final bool contextualEmojisEnabled;
  final bool autoLandscapeCinema;
  final bool showDeskClock;
  final bool cinemaClassicView;
  final bool nowPlayingAnimatedMode;

  LyricPreferencesState copyWith({
    LyricSelectionMode? selectionMode,
    LyricStyleId? fixedStyle,
    Map<String, LyricStyleId>? pinnedStyles,
    bool? contextualEmojisEnabled,
    bool? autoLandscapeCinema,
    bool? showDeskClock,
    bool? cinemaClassicView,
    bool? nowPlayingAnimatedMode,
  }) {
    return LyricPreferencesState(
      selectionMode: selectionMode ?? this.selectionMode,
      fixedStyle: fixedStyle ?? this.fixedStyle,
      pinnedStyles: pinnedStyles ?? this.pinnedStyles,
      contextualEmojisEnabled:
          contextualEmojisEnabled ?? this.contextualEmojisEnabled,
      autoLandscapeCinema: autoLandscapeCinema ?? this.autoLandscapeCinema,
      showDeskClock: showDeskClock ?? this.showDeskClock,
      cinemaClassicView: cinemaClassicView ?? this.cinemaClassicView,
      nowPlayingAnimatedMode:
          nowPlayingAnimatedMode ?? this.nowPlayingAnimatedMode,
    );
  }
}

/// Manages Auto-Variety, Fixed Style, and Drift-persisted Per-Song Pinning,
/// alongside Contextual Emojis & Auto-Landscape Cinema preferences.
class LyricStyleController extends StateNotifier<LyricPreferencesState> {
  LyricStyleController(
    this._settingsDao,
    this._lyricsDao,
    this._tracksDao,
  ) : super(const LyricPreferencesState()) {
    unawaited(_loadSaved());
  }

  final SettingsDao _settingsDao;
  final LyricsDao _lyricsDao;
  final TracksDao _tracksDao;

  final Set<String> _dirtyKeys = <String>{};
  String? _lastResolvedTrackId;
  LyricStyleId? _lastAutoVarietyStyle;

  Future<void> _loadSaved() async {
    try {
      final rawMode = await _settingsDao.getSetting(
        AppConstants.settingLyricStyleMode,
      );
      final rawFixed = await _settingsDao.getSetting(
        AppConstants.settingFixedLyricStyle,
      );
      final emojis = await _settingsDao.getBoolSetting(
        AppConstants.settingContextualEmojisEnabled,
        defaultValue: true,
      );
      final autoLandscape = await _settingsDao.getBoolSetting(
        AppConstants.settingAutoLandscapeCinema,
        defaultValue: true,
      );
      final showClock = await _settingsDao.getBoolSetting(
        AppConstants.settingCinemaShowClock,
        defaultValue: true,
      );
      final trimmedFixed = rawFixed?.trim();
      final wasRemovedLegacy =
          trimmedFixed == 'liquid_morph' ||
          trimmedFixed == 'liquidMorph' ||
          trimmedFixed == 'ink_water' ||
          trimmedFixed == 'inkInWater' ||
          trimmedFixed == 'ink_in_water' ||
          trimmedFixed == 'starlight';
      if (wasRemovedLegacy) {
        if (!_dirtyKeys.contains(AppConstants.settingLyricStyleMode)) {
          await _settingsDao.setSetting(
            AppConstants.settingLyricStyleMode,
            LyricSelectionMode.auto.storageId,
          );
        }
        if (!_dirtyKeys.contains(AppConstants.settingFixedLyricStyle)) {
          await _settingsDao.setSetting(
            AppConstants.settingFixedLyricStyle,
            LyricStyleId.nativeDesign.storageId,
          );
        }
      }
      if (!mounted) return;
      state = state.copyWith(
        selectionMode: _dirtyKeys.contains(AppConstants.settingLyricStyleMode)
            ? null
            : (wasRemovedLegacy
                ? LyricSelectionMode.auto
                : LyricSelectionMode.fromStorage(rawMode)),
        fixedStyle: _dirtyKeys.contains(AppConstants.settingFixedLyricStyle)
            ? null
            : (wasRemovedLegacy
                ? LyricStyleId.nativeDesign
                : (rawFixed != null
                    ? LyricStyleId.sanitize(rawFixed)
                    : LyricStyleId.ship)),
        contextualEmojisEnabled:
            _dirtyKeys.contains(AppConstants.settingContextualEmojisEnabled)
                ? null
                : emojis,
        autoLandscapeCinema:
            _dirtyKeys.contains(AppConstants.settingAutoLandscapeCinema)
                ? null
                : autoLandscape,
        showDeskClock: _dirtyKeys.contains(AppConstants.settingCinemaShowClock)
            ? null
            : showClock,
      );
    } catch (_) {}
  }

  /// Hydrates a specific track's Drift-persisted pin into memory if present.
  Future<void> ensureTrackPinLoaded(String trackId) async {
    if (trackId.trim().isEmpty || state.pinnedStyles.containsKey(trackId)) {
      return;
    }
    try {
      final raw = await _lyricsDao.getPinnedLyricStyle(trackId);
      if (!mounted || raw == null || raw.trim().isEmpty) return;
      final style = LyricStyleId.sanitize(raw);
      final next = Map<String, LyricStyleId>.from(state.pinnedStyles);
      next[trackId] = style;
      state = state.copyWith(pinnedStyles: next);
    } catch (_) {}
  }

  Future<void> setSelectionMode(LyricSelectionMode mode) async {
    _dirtyKeys.add(AppConstants.settingLyricStyleMode);
    state = state.copyWith(selectionMode: mode);
    try {
      await _settingsDao.setSetting(
        AppConstants.settingLyricStyleMode,
        mode.storageId,
      );
    } catch (_) {}
  }

  Future<void> setFixedStyle(LyricStyleId style) async {
    _dirtyKeys.add(AppConstants.settingFixedLyricStyle);
    state = state.copyWith(fixedStyle: style);
    try {
      await _settingsDao.setSetting(
        AppConstants.settingFixedLyricStyle,
        style.storageId,
      );
    } catch (_) {}
  }

  Future<void> pinStyleForTrack(Track track, LyricStyleId style) async {
    if (track.id.trim().isEmpty) return;
    final next = Map<String, LyricStyleId>.from(state.pinnedStyles);
    next[track.id] = style;
    state = state.copyWith(pinnedStyles: next);
    try {
      await _tracksDao.upsertTrack(track);
      await _lyricsDao.setPinnedLyricStyle(
        trackId: track.id,
        styleId: style.storageId,
      );
    } catch (_) {}
  }

  Future<void> unpinTrack(String trackId) async {
    if (trackId.trim().isEmpty) return;
    final next = Map<String, LyricStyleId>.from(state.pinnedStyles);
    next.remove(trackId);
    state = state.copyWith(pinnedStyles: next);
    try {
      await _lyricsDao.setPinnedLyricStyle(trackId: trackId, styleId: null);
    } catch (_) {}
  }

  Future<void> setContextualEmojisEnabled(bool enabled) async {
    _dirtyKeys.add(AppConstants.settingContextualEmojisEnabled);
    state = state.copyWith(contextualEmojisEnabled: enabled);
    try {
      await _settingsDao.setBoolSetting(
        AppConstants.settingContextualEmojisEnabled,
        enabled,
      );
    } catch (_) {}
  }

  Future<void> setAutoLandscapeCinema(bool enabled) async {
    _dirtyKeys.add(AppConstants.settingAutoLandscapeCinema);
    state = state.copyWith(autoLandscapeCinema: enabled);
    try {
      await _settingsDao.setBoolSetting(
        AppConstants.settingAutoLandscapeCinema,
        enabled,
      );
    } catch (_) {}
  }

  Future<void> setShowDeskClock(bool enabled) async {
    _dirtyKeys.add(AppConstants.settingCinemaShowClock);
    state = state.copyWith(showDeskClock: enabled);
    try {
      await _settingsDao.setBoolSetting(
        AppConstants.settingCinemaShowClock,
        enabled,
      );
    } catch (_) {}
  }

  void setNowPlayingAnimatedMode(bool animated) {
    state = state.copyWith(nowPlayingAnimatedMode: animated);
  }

  void setCinemaClassicView(bool classic) {
    state = state.copyWith(cinemaClassicView: classic);
  }

  /// Resolves the active lyric style for [track] in priority order:
  /// 1. Per-Song Drift Pin (`track_preferences`)
  /// 2. Fixed Style (when `selectionMode == fixed`)
  /// 3. Spider-Man Easter Egg -> `Web`
  /// 4. Auto-Variety (deterministic non-repeating across all 16 styles)
  LyricStyleId resolveStyleForTrack(Track? track) {
    if (track == null || track.id.trim().isEmpty) {
      return state.fixedStyle;
    }

    final pinned = state.pinnedStyles[track.id];
    if (pinned != null) {
      return pinned;
    }

    if (state.selectionMode == LyricSelectionMode.fixed) {
      return state.fixedStyle;
    }

    final easterEgg = EasterEggsRegistry.matchTrack(
      title: track.title,
      artist: track.artist,
      album: track.album,
    );
    if (easterEgg != null) {
      if (_lastResolvedTrackId != track.id) {
        _lastResolvedTrackId = track.id;
        _lastAutoVarietyStyle = easterEgg.autoVarietyStyle;
      }
      return easterEgg.autoVarietyStyle;
    }

    final styles = LyricStyleId.values;
    final hash = _fnv1a(track.id);
    var resolved = styles[hash % styles.length];

    // Prevent back-to-back repeats across consecutive songs.
    if (_lastResolvedTrackId != null &&
        _lastResolvedTrackId != track.id &&
        _lastAutoVarietyStyle == resolved) {
      resolved = styles[(hash + 1) % styles.length];
    }

    if (_lastResolvedTrackId != track.id) {
      _lastResolvedTrackId = track.id;
      _lastAutoVarietyStyle = resolved;
    }
    return resolved;
  }

  static int _fnv1a(String input) {
    var hash = 0x811c9dc5;
    for (var i = 0; i < input.length; i++) {
      hash ^= input.codeUnitAt(i);
      hash = (hash * 0x01000193) & 0xFFFFFFFF;
    }
    return hash;
  }
}
