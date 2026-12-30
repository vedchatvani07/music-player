import 'dart:convert';

import 'package:drift/drift.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../core/audio/audio_source_preference.dart';
import '../../../core/constants/app_constants.dart';
import '../../../core/sync/cloud_sync_models.dart';
import '../../providers/lossless_addon_provider.dart';
import '../../providers/opensubsonic_provider.dart';
import '../app_database.dart';

part 'settings_dao.g.dart';

@DriftAccessor(tables: [AppSettings, SponsorBlockCache])
class SettingsDao extends DatabaseAccessor<AppDatabase>
    with _$SettingsDaoMixin {
  SettingsDao(super.db);

  Future<String?> getSetting(String key) async {
    final row = await (select(
      appSettings,
    )..where((s) => s.key.equals(key))).getSingleOrNull();
    return row?.value;
  }

  static const Map<String, String> _syncedSettingsKeys = <String, String>{
    AppConstants.settingAppFont: 'appFont',
    AppConstants.settingExternalAddonUrl: 'externalLosslessUrl',
    AppConstants.settingLyricStyleMode: 'lyricSelectionMode',
    AppConstants.settingFixedLyricStyle: 'fixedLyricStyle',
    AppConstants.settingNowPlayingArtworkMode: 'nowPlayingArtworkMode',
    AppConstants.settingNowPlayingBackdropMode: 'nowPlayingBackdropMode',
    AppConstants.settingCinemaBackdropMode: 'cinemaBackdropMode',
    'wavelength_display_name': 'wavelengthName',
  };

  Future<void> setSetting(String key, String value) async {
    await into(appSettings).insertOnConflictUpdate(
      AppSettingsCompanion(
        key: Value(key),
        value: Value(value),
      ),
    );
    final mapped = _syncedSettingsKeys[key];
    if (mapped != null) {
      await CloudSyncDirtyTracker.instance.markItemDirty(
        this,
        'settings',
        mapped,
      );
    }
  }

  Future<bool> getBoolSetting(String key, {required bool defaultValue}) async {
    final raw = await getSetting(key);
    if (raw == null) return defaultValue;
    return raw.toLowerCase() == 'true';
  }

  Future<void> setBoolSetting(String key, bool value) =>
      setSetting(key, value ? 'true' : 'false');

  Future<int> getIntSetting(String key, {required int defaultValue}) async {
    final raw = await getSetting(key);
    if (raw == null) return defaultValue;
    return int.tryParse(raw) ?? defaultValue;
  }

  Future<void> setIntSetting(String key, int value) =>
      setSetting(key, value.toString());

  /// Returns the saved external audio source URL, falling back to
  /// [AppConstants.defaultExternalAddonUrl] ONLY when never persisted (`null`).
  /// An explicitly saved `""` stays disabled across restarts.
  Future<String> getExternalAddonUrl() async {
    final primary = await getSetting(AppConstants.settingExternalAddonUrl);
    if (primary != null) {
      return primary.trim();
    }
    final legacy = await getSetting(AppConstants.settingLosslessAddonUrl);
    if (legacy != null) {
      return legacy.trim();
    }
    return AppConstants.defaultExternalAddonUrl;
  }

  /// Persists the external audio source URL (`""` disables it permanently
  /// until the user enters a new URL).
  Future<void> setExternalAddonUrl(String rawUrl) async {
    final normalized = rawUrl.trim().replaceAll(RegExp(r'/+$'), '');
    await setSetting(AppConstants.settingExternalAddonUrl, normalized);
    await setSetting(AppConstants.settingLosslessAddonUrl, normalized);
  }

  /// Returns true only when the user has explicitly saved a non-empty external
  /// audio source URL (multi-URL addon, legacy custom URL, or OpenSubsonic).
  Future<bool> hasConfiguredCustomSource() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final multiRaw = prefs.getString(LosslessAddonProvider.prefsKeyAddons);
      if (multiRaw != null && multiRaw.trim().isNotEmpty) {
        final decoded = jsonDecode(multiRaw);
        if (decoded is List) {
          for (final item in decoded) {
            if (item is Map &&
                item['enabled'] != false &&
                item['requiresBitchordAuth'] != true &&
                (item['url'] as String? ?? '').trim().isNotEmpty) {
              return true;
            }
          }
        }
      }
      final subRaw = prefs.getString(OpenSubsonicProvider.prefsKey);
      if (subRaw != null && subRaw.trim().isNotEmpty) {
        final decoded = jsonDecode(subRaw);
        if (decoded is Map &&
            OpenSubsonicConfig.fromJson(
              decoded.cast<String, dynamic>(),
            ).isConfigured) {
          return true;
        }
      }
    } catch (_) {}

    final primary = await getSetting(AppConstants.settingExternalAddonUrl);
    if (primary != null) return primary.trim().isNotEmpty;
    final legacy = await getSetting(AppConstants.settingLosslessAddonUrl);
    if (legacy != null) return legacy.trim().isNotEmpty;
    return false;
  }

  Future<AudioSourcePreference> getPreferredAudioSource() async {
    final raw = await getSetting(AppConstants.settingPreferredAudioSource);
    return AudioSourcePreference.fromStorage(raw);
  }

  Future<void> setPreferredAudioSource(AudioSourcePreference source) {
    return setSetting(AppConstants.settingPreferredAudioSource, source.storageId);
  }

  Future<bool> hasCompletedOnboarding() async {
    return getBoolSetting(
      AppConstants.settingHasCompletedOnboarding,
      defaultValue: false,
    );
  }

  Future<void> setCompletedOnboarding(bool completed) {
    return setBoolSetting(
      AppConstants.settingHasCompletedOnboarding,
      completed,
    );
  }

  Stream<String?> watchSetting(String key) {
    return (select(appSettings)..where((s) => s.key.equals(key)))
        .watchSingleOrNull()
        .map((row) => row?.value);
  }

  // ── SponsorBlock 14-day Cache ──────────────────────────────────────────────

  Future<SponsorBlockCacheRow?> getValidSponsorBlockCache(
    String youtubeId, {
    DateTime? now,
  }) async {
    final row = await (select(
      sponsorBlockCache,
    )..where((c) => c.youtubeId.equals(youtubeId))).getSingleOrNull();
    if (row == null) return null;
    final current = now ?? DateTime.now();
    if (current.difference(row.fetchedAt) > AppConstants.sponsorBlockCacheTtl) {
      return null;
    }
    return row;
  }

  Future<void> saveSponsorBlockCache({
    required String youtubeId,
    required String segmentsJson,
    DateTime? fetchedAt,
  }) {
    return into(sponsorBlockCache).insertOnConflictUpdate(
      SponsorBlockCacheCompanion(
        youtubeId: Value(youtubeId),
        segmentsJson: Value(segmentsJson),
        fetchedAt: Value(fetchedAt ?? DateTime.now()),
      ),
    );
  }
}
