import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../audio/audio_providers.dart';
import '../../core/audio/audio_source_preference.dart';
import '../../core/constants/app_constants.dart';
import '../../core/services/app_update_service.dart';
import '../../core/sync/cloud_sync_models.dart';
import '../../core/theme/oled_tokens.dart';
import '../legal/privacy_policy_screen.dart';
import '../../core/utils/formatters.dart';
import '../../core/utils/username_formatter.dart';
import '../../data/models/download_item.dart';
import '../../data/vault/melo_vault_backup.dart';
import '../../theme/oled_theme.dart';
import '../lyrics/lyric_style_id.dart';
import '../lyrics/lyric_style_picker.dart';
import '../onboarding/onboarding_screen.dart';
import '../player/audio_effects_sheet.dart';
import '../sync/cloud_sync_sheet.dart';
import '../visualizer/living_cover/living_cover_backdrop_prefs.dart';
import 'app_font_controller.dart';

/// Opens the full-screen `#000000` OLED Settings page with native back arrow
/// and Android back-gesture support.
Future<void> showSettingsScreen(BuildContext context) {
  return Navigator.of(context, rootNavigator: true).push<void>(
    MaterialPageRoute<void>(
      builder: (_) => const SettingsScreen(),
    ),
  );
}

class SettingsScreen extends ConsumerStatefulWidget {
  const SettingsScreen({super.key});

  @override
  ConsumerState<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends ConsumerState<SettingsScreen> {
  static const List<String> _qualityOptions = <String>[
    'High',
    'Balanced',
    'Lossless',
  ];

  bool _encryptEnabled = true;
  bool _sponsorSkipEnabled = true;
  bool _hasCustomSource = false;
  String _wifiQuality = 'High';
  String _cellularQuality = 'High';
  String _downloadQuality = 'High';
  int _streamCacheMaxMb = 500;
  int _downloadsSizeBytes = 0;
  int _streamCacheSizeBytes = 0;

  bool _busy = false;
  bool _loadingBackups = false;
  List<BackupFolderSummary>? _discoveredBackups;

  final TextEditingController _addonController = TextEditingController();
  final TextEditingController _usernameController = TextEditingController();
  bool _checkingAddon = false;
  String? _addonStatus;

  @override
  void initState() {
    super.initState();
    unawaited(_loadState());
  }

  @override
  void dispose() {
    _addonController.dispose();
    _usernameController.dispose();
    super.dispose();
  }

  String _formatCloudSyncTime(int? tsMs) {
    if (tsMs == null || tsMs <= 0) return 'Never';
    final diffSec =
        ((DateTime.now().millisecondsSinceEpoch - tsMs) / 1000).floor();
    if (diffSec < 60) return 'Just now';
    final mins = diffSec ~/ 60;
    if (mins < 60) return '${mins}m ago';
    final hrs = mins ~/ 60;
    if (hrs < 24) return '${hrs}h ago';
    final dt = DateTime.fromMillisecondsSinceEpoch(tsMs);
    return '${dt.month}/${dt.day}/${dt.year}';
  }

  String _normalizeQuality(String? raw, String fallback) {
    final clean = raw?.trim().toLowerCase() ?? '';
    if (clean == 'lossless' || clean == 'max') return 'Lossless';
    if (clean == 'balanced' || clean == 'medium' || clean == 'normal') {
      return 'Balanced';
    }
    if (clean == 'high') return 'High';
    return fallback;
  }

  Future<void> _loadState() async {
    final cache = ref.read(cacheManagerProvider);
    final settings = ref.read(settingsDaoProvider);
    final addonUrl = await settings.getExternalAddonUrl();
    final savedUsername = await settings.getSetting(AppConstants.settingUsername);
    final hasCustom = await settings.hasConfiguredCustomSource();
    final encrypt = await cache.isEncryptDownloadsEnabled().catchError((_) => true);
    final sponsorSkip = await settings.getBoolSetting(
      AppConstants.settingSponsorBlockEnabled,
      defaultValue: false,
    );
    final wifiQ = _normalizeQuality(
      await settings.getSetting(AppConstants.settingWifiQuality),
      'High',
    );
    final cellQ = _normalizeQuality(
      await settings.getSetting(AppConstants.settingCellularQuality),
      'High',
    );
    final dlQ = _normalizeQuality(
      await settings.getSetting(AppConstants.settingDownloadQuality),
      'High',
    );
    final cacheCap = await settings.getIntSetting(
      AppConstants.settingStreamCacheMaxMb,
      defaultValue: 500,
    );

    if (!mounted) return;
    final cleanUsername = formatUsername(savedUsername ?? '');
    if (cleanUsername.isNotEmpty) {
      _usernameController.text = cleanUsername;
    }
    setState(() {
      _encryptEnabled = encrypt;
      _sponsorSkipEnabled = sponsorSkip;
      _hasCustomSource = hasCustom;
      _wifiQuality = wifiQ;
      _cellularQuality = cellQ;
      _downloadQuality = dlQ;
      _streamCacheMaxMb = AppConstants.streamCacheCapOptionsMb.contains(cacheCap)
          ? cacheCap
          : 500;
      _addonController.text = addonUrl;
      if (addonUrl.isEmpty) {
        _addonStatus = AppConstants.copyStatusOff;
      }
    });

    try {
      final dlSize = await cache.getOfflineVaultSizeBytes();
      final scSize = await cache.getStreamCacheSizeBytes();
      if (!mounted) return;
      setState(() {
        _downloadsSizeBytes = dlSize;
        _streamCacheSizeBytes = scSize;
      });
    } catch (_) {}
  }

  void _showNotice(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.maybeOf(context)
      ?..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(msg)));
  }

  Future<void> _cycleQuality(String settingKey, String currentValue) async {
    HapticFeedback.selectionClick();
    final idx = _qualityOptions.indexOf(currentValue);
    final next = _qualityOptions[(idx + 1) % _qualityOptions.length];
    setState(() {
      if (settingKey == AppConstants.settingWifiQuality) _wifiQuality = next;
      if (settingKey == AppConstants.settingCellularQuality) {
        _cellularQuality = next;
      }
      if (settingKey == AppConstants.settingDownloadQuality) {
        _downloadQuality = next;
      }
    });
    await ref.read(settingsDaoProvider).setSetting(settingKey, next.toLowerCase());
  }

  Future<void> _setStreamCacheCap(int mb) async {
    HapticFeedback.selectionClick();
    setState(() => _streamCacheMaxMb = mb);
    await ref
        .read(settingsDaoProvider)
        .setIntSetting(AppConstants.settingStreamCacheMaxMb, mb);
  }

  Future<void> _toggleSponsorSkip(bool value) async {
    HapticFeedback.selectionClick();
    setState(() => _sponsorSkipEnabled = value);
    await ref
        .read(settingsDaoProvider)
        .setBoolSetting(AppConstants.settingSponsorBlockEnabled, value);
  }

  Future<void> _toggleEncryption(bool value) async {
    HapticFeedback.selectionClick();
    setState(() {
      _encryptEnabled = value;
      _busy = true;
    });
    final cache = ref.read(cacheManagerProvider);
    await cache.setEncryptDownloadsEnabled(value);
    if (value) {
      await cache.migrateLegacyCacheToVault();
    }
    final updatedBytes = await cache.getOfflineVaultSizeBytes();
    if (!mounted) return;
    setState(() {
      _downloadsSizeBytes = updatedBytes;
      _busy = false;
    });
  }

  Future<void> _exportBackup() async {
    if (_busy) return;
    HapticFeedback.lightImpact();
    setState(() => _busy = true);
    try {
      final result = await ref
          .read(meloVaultBackupServiceProvider)
          .exportOfflineBackup();
      if (!mounted) return;
      _showNotice(
        'Backup saved to ${result.folderName} (${result.trackCount} songs)',
      );
    } catch (_) {
      if (!mounted) return;
      _showNotice('Unable to create offline backup right now');
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  Future<void> _findBackups() async {
    if (_busy || _loadingBackups) return;
    HapticFeedback.selectionClick();
    setState(() => _loadingBackups = true);
    try {
      final list = await ref
          .read(meloVaultBackupServiceProvider)
          .listAvailableBackups();
      if (!mounted) return;
      setState(() {
        _discoveredBackups = list;
        _loadingBackups = false;
      });
      if (list.isEmpty) {
        _showNotice('No offline backup folders found');
      }
    } catch (_) {
      if (!mounted) return;
      setState(() => _loadingBackups = false);
      _showNotice('Unable to check backup folders right now');
    }
  }

  Future<void> _restoreBackup(BackupFolderSummary summary) async {
    if (_busy) return;
    HapticFeedback.lightImpact();
    setState(() => _busy = true);
    try {
      final res = await ref
          .read(meloVaultBackupServiceProvider)
          .restoreOfflineBackup(summary.directory);
      final updatedBytes = await ref
          .read(cacheManagerProvider)
          .getOfflineVaultSizeBytes();
      if (!mounted) return;
      setState(() {
        _downloadsSizeBytes = updatedBytes;
        _busy = false;
      });
      _showNotice(
        'Restored ${res.restoredTracks} songs & ${res.restoredPlaylists} playlists',
      );
    } catch (_) {
      if (!mounted) return;
      setState(() => _busy = false);
      _showNotice('Unable to restore this backup folder');
    }
  }

  Future<void> _clearStreamCache() async {
    HapticFeedback.selectionClick();
    setState(() => _busy = true);
    await ref.read(cacheManagerProvider).clearStreamCache();
    final scSize = await ref.read(cacheManagerProvider).getStreamCacheSizeBytes();
    if (!mounted) return;
    setState(() {
      _streamCacheSizeBytes = scSize;
      _busy = false;
    });
    _showNotice('Stream cache cleared');
  }

  Future<void> _confirmAndClearDownloads() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) {
        return AlertDialog(
          backgroundColor: OledTokens.obsidianSurface,
          title: const Text(
            'Remove all offline downloads?',
            style: OledTokens.sectionHeader,
          ),
          content: const Text(
            'Saved songs and offline artwork will be cleared from this device.',
            style: OledTokens.trackSubtitle,
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(ctx).pop(true),
              style: FilledButton.styleFrom(
                backgroundColor: OledTokens.statusDanger,
                foregroundColor: Colors.white,
              ),
              child: const Text(AppConstants.copyClearOfflineCache),
            ),
          ],
        );
      },
    );
    if (confirmed != true || !mounted) return;

    setState(() => _busy = true);
    await ref.read(cacheManagerProvider).clearOfflineVault();
    final updatedBytes = await ref
        .read(cacheManagerProvider)
        .getOfflineVaultSizeBytes();
    if (!mounted) return;
    setState(() {
      _downloadsSizeBytes = updatedBytes;
      _busy = false;
    });
    _showNotice('Offline downloads cleared');
  }

  Future<void> _showEditUsernameDialog() async {
    final result = await showDialog<bool>(
      context: context,
      builder: (ctx) {
        return AlertDialog(
          backgroundColor: OledTokens.obsidianSurface,
          title: const Text('Your Name', style: OledTokens.sectionHeader),
          content: TextField(
            key: const Key('settings_username_input'),
            controller: _usernameController,
            autofocus: true,
            textCapitalization: TextCapitalization.words,
            inputFormatters: [
              LengthLimitingTextInputFormatter(24),
              UsernameFirstCapFormatter(),
            ],
            decoration: const InputDecoration(
              hintText: 'Enter your name',
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              key: const Key('settings_username_save'),
              onPressed: () => Navigator.of(ctx).pop(true),
              child: const Text('Apply'),
            ),
          ],
        );
      },
    );
    if (result == true && mounted) {
      await _saveUsername();
      if (mounted) setState(() {});
    }
  }

  Future<void> _saveUsername() async {
    final clean = formatUsername(_usernameController.text);
    FocusScope.of(context).unfocus();
    _usernameController.value = TextEditingValue(
      text: clean,
      selection: TextSelection.collapsed(offset: clean.length),
    );
    await ref
        .read(settingsDaoProvider)
        .setSetting(AppConstants.settingUsername, clean);
    ref.invalidate(usernameProvider);
    if (!mounted) return;
    _showNotice(clean.isEmpty ? 'Username cleared' : 'Saved as $clean');
  }

  Future<void> _saveAndCheckAddon() async {
    final raw = _addonController.text.trim();
    FocusScope.of(context).unfocus();
    setState(() => _checkingAddon = true);

    final settings = ref.read(settingsDaoProvider);
    final addon = ref.read(losslessAddonProvider);
    await settings.setExternalAddonUrl(raw);
    addon.clearCache();

    final persisted = await settings.getExternalAddonUrl();
    final hasCustom = await settings.hasConfiguredCustomSource();
    if (!mounted) return;
    _addonController.text = persisted;

    if (persisted.isEmpty) {
      if (ref.read(audioSourceControllerProvider) ==
          AudioSourcePreference.custom) {
        unawaited(
          ref
              .read(audioSourceControllerProvider.notifier)
              .setPreferredSource(AudioSourcePreference.auto),
        );
      }
      setState(() {
        _hasCustomSource = hasCustom;
        _checkingAddon = false;
        _addonStatus = AppConstants.copyStatusOff;
      });
      return;
    }

    final manifest = await addon.validateConnection(persisted);
    if (!mounted) return;
    setState(() {
      _hasCustomSource = hasCustom;
      _checkingAddon = false;
      _addonStatus = manifest != null
          ? AppConstants.copyStatusConnected
          : AppConstants.copyStatusUnavailable;
    });
  }

  @override
  Widget build(BuildContext context) {
    final fontPref = ref.watch(appFontControllerProvider);
    final fontCtrl = ref.read(appFontControllerProvider.notifier);
    final lyricPrefs = ref.watch(lyricStyleControllerProvider);
    final lyricCtrl = ref.read(lyricStyleControllerProvider.notifier);
    final npBackdrop = ref.watch(nowPlayingBackdropModeProvider);
    final npBackdropCtrl = ref.read(nowPlayingBackdropModeProvider.notifier);
    final cinemaBg = ref.watch(cinemaBackdropModeProvider);
    final cinemaBgCtrl = ref.read(cinemaBackdropModeProvider.notifier);
    final downloads =
        ref.watch(downloadsListProvider).valueOrNull ?? const <DownloadItem>[];
    final savedCount =
        downloads.where((d) => d.status == DownloadStatus.completed).length;

    return Scaffold(
      key: const Key('settings_screen'),
      backgroundColor: OledTokens.oledBlack,
      body: SafeArea(
        child: Column(
          children: [
            // Sticky Header with crisp Back Arrow & Settings title
            Padding(
              padding: const EdgeInsets.fromLTRB(8, 8, 16, 6),
              child: Row(
                children: [
                  IconButton(
                    key: const Key('settings_back_button'),
                    tooltip: 'Back',
                    icon: const Icon(
                      Icons.arrow_back_rounded,
                      color: Colors.white,
                      size: 24,
                    ),
                    onPressed: () => Navigator.of(context).maybePop(),
                  ),
                  const SizedBox(width: 4),
                  const Expanded(
                    child: Text(
                      AppConstants.copySettings,
                      style: OledTokens.displayTitle,
                    ),
                  ),
                  if (_busy)
                    const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: Colors.white,
                      ),
                    ),
                ],
              ),
            ),
            Divider(color: OledTheme.hairlineColor, height: 1),
            Expanded(
              child: ListView(
                physics: const BouncingScrollPhysics(),
                padding: const EdgeInsets.fromLTRB(16, 16, 16, 40),
                children: [
                  // 0. PROFILE & PRIVACY
                  const _SectionHeading(title: 'Profile & Privacy'),
                  const SizedBox(height: 10),
                  _GroupCard(
                    child: Column(
                      children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(14, 10, 14, 6),
                    child: ListTile(
                      key: const Key('settings_username_edit_tile'),
                      contentPadding: EdgeInsets.zero,
                      leading: Container(
                        width: 36,
                        height: 36,
                        decoration: BoxDecoration(
                          color: Colors.white.withValues(alpha: 0.08),
                          borderRadius: BorderRadius.circular(11),
                          border: Border.all(color: OledTheme.hairlineColor),
                        ),
                        child: const Icon(
                          Icons.person_outline_rounded,
                          size: 19,
                          color: Colors.white,
                        ),
                      ),
                      title: const Text('Your Name', style: OledTokens.trackTitle),
                      subtitle: Text(
                        _usernameController.text.trim().isEmpty
                            ? 'Tap to set your display name'
                            : _usernameController.text.trim(),
                        style: OledTokens.microLabel,
                      ),
                      trailing: const Icon(
                        Icons.edit_outlined,
                        size: 18,
                        color: OledTokens.textSecondary,
                      ),
                      onTap: () => unawaited(_showEditUsernameDialog()),
                    ),
                  ),
                        Divider(height: 1, color: OledTheme.hairlineColor),
                        Consumer(
                          builder: (context, pRef, _) {
                            final isPrivate = pRef.watch(privateSessionProvider);
                            return SwitchListTile.adaptive(
                              key: const Key('settings_private_session_toggle'),
                              title: const Text(
                                'Private Session',
                                style: OledTokens.trackTitle,
                              ),
                              subtitle: const Text(
                                'Pause history, stats, and recommendations until turned off or reopened',
                                style: OledTokens.microLabel,
                              ),
                              value: isPrivate,
                              activeTrackColor: const Color(0xFFA78BFA),
                              onChanged: (val) {
                                HapticFeedback.selectionClick();
                                setPrivateSessionEnabled(pRef, val);
                              },
                            );
                          },
                        ),
                      ],
                    ),
                  ),

                  const SizedBox(height: 24),

                  // 1. APPEARANCE
                  const _SectionHeading(title: 'Appearance'),
                  const SizedBox(height: 10),
                  _GroupCard(
                    child: Padding(
                      padding: const EdgeInsets.all(14),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Text('App Font', style: OledTokens.trackTitle),
                          const SizedBox(height: 4),
                          const Text(
                            'Choose MELØ typography or follow your phone font',
                            style: OledTokens.microLabel,
                          ),
                          const SizedBox(height: 10),
                          Wrap(
                            spacing: 8,
                            runSpacing: 8,
                            children: AppFontPreference.values.map((pref) {
                              final selected = fontPref == pref;
                              return ChoiceChip(
                                key: Key('settings_font_${pref.storageId}'),
                                label: Text(pref.label),
                                selected: selected,
                                onSelected: (_) {
                                  HapticFeedback.selectionClick();
                                  unawaited(fontCtrl.setFontPreference(pref));
                                },
                                selectedColor: Colors.white,
                                backgroundColor: OledTokens.obsidianSurface,
                                labelStyle: TextStyle(
                                  fontSize: 12.5,
                                  fontWeight: selected
                                      ? FontWeight.w700
                                      : FontWeight.w500,
                                  color: selected
                                      ? OledTokens.oledBlack
                                      : Colors.white,
                                ),
                                side: BorderSide(
                                  color: selected
                                      ? Colors.white
                                      : OledTheme.hairlineColor,
                                ),
                                showCheckmark: false,
                              );
                            }).toList(),
                          ),
                          const SizedBox(height: 16),
                          const Text(
                            'Now Playing Backdrop',
                            style: OledTokens.trackTitle,
                          ),
                          const SizedBox(height: 8),
                          Wrap(
                            spacing: 8,
                            runSpacing: 8,
                            children: NowPlayingBackdropMode.values.map((mode) {
                              final selected = npBackdrop == mode;
                              return ChoiceChip(
                                key: Key(
                                  'settings_np_backdrop_${mode.storageId}',
                                ),
                                label: Text(mode.label),
                                selected: selected,
                                onSelected: (_) {
                                  HapticFeedback.selectionClick();
                                  unawaited(npBackdropCtrl.setMode(mode));
                                },
                                selectedColor: Colors.white,
                                backgroundColor: OledTokens.obsidianSurface,
                                labelStyle: TextStyle(
                                  fontSize: 12,
                                  fontWeight: selected
                                      ? FontWeight.w700
                                      : FontWeight.w500,
                                  color: selected
                                      ? OledTokens.oledBlack
                                      : Colors.white,
                                ),
                                side: BorderSide(
                                  color: selected
                                      ? Colors.white
                                      : OledTheme.hairlineColor,
                                ),
                                showCheckmark: false,
                              );
                            }).toList(),
                          ),
                          const SizedBox(height: 16),
                          const Text(
                            'Cinema Background',
                            style: OledTokens.trackTitle,
                          ),
                          const SizedBox(height: 8),
                          Wrap(
                            spacing: 8,
                            runSpacing: 8,
                            children: CinemaBackdropMode.values.map((mode) {
                              final selected = cinemaBg == mode;
                              return ChoiceChip(
                                key: Key(
                                  'settings_cinema_backdrop_${mode.storageId}',
                                ),
                                label: Text(mode.label),
                                selected: selected,
                                onSelected: (_) {
                                  HapticFeedback.selectionClick();
                                  unawaited(cinemaBgCtrl.setMode(mode));
                                },
                                selectedColor: Colors.white,
                                backgroundColor: OledTokens.obsidianSurface,
                                labelStyle: TextStyle(
                                  fontSize: 12,
                                  fontWeight: selected
                                      ? FontWeight.w700
                                      : FontWeight.w500,
                                  color: selected
                                      ? OledTokens.oledBlack
                                      : Colors.white,
                                ),
                                side: BorderSide(
                                  color: selected
                                      ? Colors.white
                                      : OledTheme.hairlineColor,
                                ),
                                showCheckmark: false,
                              );
                            }).toList(),
                          ),
                        ],
                      ),
                    ),
                  ),

                  const SizedBox(height: 24),

                  // 2. LYRICS & CINEMA
                  const _SectionHeading(title: 'Lyrics & Cinema'),
                  const SizedBox(height: 10),
                  _GroupCard(
                    child: Column(
                      children: [
                        ListTile(
                          key: const Key('settings_lyric_style_tile'),
                          leading: const Icon(
                            Icons.auto_awesome_rounded,
                            color: Colors.white,
                          ),
                          title: const Text(
                            'Default Lyric Style',
                            style: OledTokens.trackTitle,
                          ),
                          subtitle: Text(
                            lyricPrefs.selectionMode == LyricSelectionMode.auto
                                ? 'Auto-Variety across 13 styles'
                                : 'Fixed · ${lyricPrefs.fixedStyle.displayName}',
                            style: OledTokens.microLabel,
                          ),
                          trailing: const Icon(
                            Icons.chevron_right_rounded,
                            color: OledTokens.textSecondary,
                          ),
                          onTap: () {
                            HapticFeedback.selectionClick();
                            unawaited(showLyricStylePicker(context));
                          },
                        ),
                        Divider(height: 1, color: OledTheme.hairlineColor),
                        SwitchListTile(
                          key: const Key('settings_contextual_emojis_switch'),
                          value: lyricPrefs.contextualEmojisEnabled,
                          onChanged: (val) {
                            HapticFeedback.selectionClick();
                            unawaited(
                              lyricCtrl.setContextualEmojisEnabled(val),
                            );
                          },
                          activeThumbColor: OledTokens.oledBlack,
                          activeTrackColor: Colors.white,
                          title: const Text(
                            'Contextual Emojis',
                            style: OledTokens.trackTitle,
                          ),
                          subtitle: const Text(
                            'Highlight expressive words with subtle inline emojis',
                            style: OledTokens.microLabel,
                          ),
                        ),
                        Divider(height: 1, color: OledTheme.hairlineColor),
                        SwitchListTile(
                          key: const Key(
                            'settings_auto_landscape_cinema_switch',
                          ),
                          value: lyricPrefs.autoLandscapeCinema,
                          onChanged: (val) {
                            HapticFeedback.selectionClick();
                            unawaited(lyricCtrl.setAutoLandscapeCinema(val));
                          },
                          activeThumbColor: OledTokens.oledBlack,
                          activeTrackColor: Colors.white,
                          title: const Text(
                            'Auto-Rotate to Cinema',
                            style: OledTokens.trackTitle,
                          ),
                          subtitle: const Text(
                            'Enter Landscape Desk Mode when rotating the player',
                            style: OledTokens.microLabel,
                          ),
                        ),
                        Divider(height: 1, color: OledTheme.hairlineColor),
                        SwitchListTile(
                          key: const Key('settings_cinema_desk_clock_switch'),
                          value: lyricPrefs.showDeskClock,
                          onChanged: (val) {
                            HapticFeedback.selectionClick();
                            unawaited(lyricCtrl.setShowDeskClock(val));
                          },
                          activeThumbColor: OledTokens.oledBlack,
                          activeTrackColor: Colors.white,
                          title: const Text(
                            'Desk Clock in Landscape',
                            style: OledTokens.trackTitle,
                          ),
                          subtitle: const Text(
                            'Display a clean clock alongside artwork in Desk Mode',
                            style: OledTokens.microLabel,
                          ),
                        ),
                      ],
                    ),
                  ),

                  const SizedBox(height: 24),

                  // 3. PLAYBACK & AUDIO
                  const _SectionHeading(title: 'Playback & Audio'),
                  const SizedBox(height: 10),
                  _GroupCard(
                    child: Column(
                      children: [
                        Consumer(
                          builder: (context, prefRef, _) {
                            final preferredSource = prefRef.watch(
                              audioSourceControllerProvider,
                            );
                            final sourceCtrl = prefRef.read(
                              audioSourceControllerProvider.notifier,
                            );
                            final sourceChoices = <AudioSourcePreference>[
                              AudioSourcePreference.auto,
                              AudioSourcePreference.youtubeMusic,
                              AudioSourcePreference.jiosaavn,
                              if (_hasCustomSource ||
                                  preferredSource ==
                                      AudioSourcePreference.custom)
                                AudioSourcePreference.custom,
                            ];
                            return Padding(
                              padding: const EdgeInsets.fromLTRB(16, 14, 16, 12),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  const Text(
                                    'Preferred Audio Source',
                                    style: OledTokens.trackTitle,
                                  ),
                                  const SizedBox(height: 4),
                                  const Text(
                                    'Choose which source plays by default',
                                    style: OledTokens.microLabel,
                                  ),
                                  const SizedBox(height: 10),
                                  Wrap(
                                    spacing: 8,
                                    runSpacing: 8,
                                    children: sourceChoices.map((src) {
                                      final selected = preferredSource == src;
                                      return ChoiceChip(
                                        key: Key(
                                          'settings_preferred_source_${src.storageId}',
                                        ),
                                        label: Text(src.label),
                                        selected: selected,
                                        onSelected: (_) {
                                          HapticFeedback.selectionClick();
                                          unawaited(
                                            sourceCtrl.setPreferredSource(src),
                                          );
                                        },
                                        selectedColor: Colors.white,
                                        backgroundColor:
                                            OledTokens.obsidianSurface,
                                        labelStyle: TextStyle(
                                          fontSize: 12,
                                          fontWeight: selected
                                              ? FontWeight.w700
                                              : FontWeight.w500,
                                          color: selected
                                              ? OledTokens.oledBlack
                                              : Colors.white,
                                        ),
                                        side: BorderSide(
                                          color: selected
                                              ? Colors.white
                                              : OledTheme.hairlineColor,
                                        ),
                                        showCheckmark: false,
                                      );
                                    }).toList(),
                                  ),
                                ],
                              ),
                            );
                          },
                        ),
                        Divider(height: 1, color: OledTheme.hairlineColor),
                        ListTile(
                          title: const Text(
                            'Wi-Fi Streaming Quality',
                            style: OledTokens.trackTitle,
                          ),
                          subtitle: const Text(
                            'Tap to switch quality tier',
                            style: OledTokens.microLabel,
                          ),
                          trailing: _SettingBadge(label: _wifiQuality),
                          onTap: () => unawaited(
                            _cycleQuality(
                              AppConstants.settingWifiQuality,
                              _wifiQuality,
                            ),
                          ),
                        ),
                        Divider(height: 1, color: OledTheme.hairlineColor),
                        ListTile(
                          title: const Text(
                            'Mobile Data Quality',
                            style: OledTokens.trackTitle,
                          ),
                          subtitle: const Text(
                            'Tap to switch quality tier',
                            style: OledTokens.microLabel,
                          ),
                          trailing: _SettingBadge(label: _cellularQuality),
                          onTap: () => unawaited(
                            _cycleQuality(
                              AppConstants.settingCellularQuality,
                              _cellularQuality,
                            ),
                          ),
                        ),
                        Divider(height: 1, color: OledTheme.hairlineColor),
                        ListTile(
                          title: const Text(
                            'Download Quality',
                            style: OledTokens.trackTitle,
                          ),
                          subtitle: const Text(
                            'Preferred quality when saving offline',
                            style: OledTokens.microLabel,
                          ),
                          trailing: _SettingBadge(label: _downloadQuality),
                          onTap: () => unawaited(
                            _cycleQuality(
                              AppConstants.settingDownloadQuality,
                              _downloadQuality,
                            ),
                          ),
                        ),
                        Divider(height: 1, color: OledTheme.hairlineColor),
                        ListTile(
                          key: const Key('settings_audio_effects_tile'),
                          leading: const Icon(
                            Icons.graphic_eq_rounded,
                            color: Colors.white,
                          ),
                          title: const Text(
                            'Sound & Speed',
                            style: OledTokens.trackTitle,
                          ),
                          subtitle: const Text(
                            'Equalizer, loudness enhancer & playback speed',
                            style: OledTokens.microLabel,
                          ),
                          trailing: const Icon(
                            Icons.chevron_right_rounded,
                            color: OledTokens.textSecondary,
                          ),
                          onTap: () {
                            HapticFeedback.selectionClick();
                            unawaited(showAudioEffectsSheet(context));
                          },
                        ),
                        Divider(height: 1, color: OledTheme.hairlineColor),
                        SwitchListTile(
                          value: _sponsorSkipEnabled,
                          onChanged: _toggleSponsorSkip,
                          activeThumbColor: OledTokens.oledBlack,
                          activeTrackColor: Colors.white,
                          title: const Text(
                            'Skip Non-Music Intros',
                            style: OledTokens.trackTitle,
                          ),
                          subtitle: const Text(
                            'Automatically jump past long spoken breaks',
                            style: OledTokens.microLabel,
                          ),
                        ),
                        Divider(height: 1, color: OledTheme.hairlineColor),
                        Consumer(
                          builder: (context, autoRef, _) {
                            final handler = () {
                              try {
                                return autoRef.read(audioHandlerProvider);
                              } catch (_) {
                                return null;
                              }
                            }();
                            final enabled = handler != null
                                ? (autoRef
                                          .watch(autoplayEnabledProvider)
                                          .valueOrNull ??
                                      handler.isAutoplayEnabled)
                                : true;
                            return SwitchListTile(
                              key: const Key('settings_autoplay_radio_switch'),
                              value: enabled,
                              onChanged: (next) {
                                HapticFeedback.selectionClick();
                                if (handler != null) {
                                  unawaited(handler.setAutoplayEnabled(next));
                                } else {
                                  unawaited(
                                    autoRef
                                        .read(settingsDaoProvider)
                                        .setBoolSetting(
                                          AppConstants.settingAutoplayRadioEnabled,
                                          next,
                                        ),
                                  );
                                }
                              },
                              activeThumbColor: OledTokens.oledBlack,
                              activeTrackColor: Colors.white,
                              title: const Text(
                                'Autoplay Radio Mix',
                                style: OledTokens.trackTitle,
                              ),
                              subtitle: const Text(
                                'Keep playing similar songs when a track ends',
                                style: OledTokens.microLabel,
                              ),
                            );
                          },
                        ),
                      ],
                    ),
                  ),

                  const SizedBox(height: 24),

                  // 4. CLOUD SYNC (OPTIONAL MULTI-DEVICE)
                  const _SectionHeading(title: 'Cloud Sync'),
                  const SizedBox(height: 10),
                  Consumer(
                    builder: (context, syncRef, _) {
                      final cloud = syncRef.watch(cloudSyncControllerProvider);
                      final cloudCtrl = syncRef.read(
                        cloudSyncControllerProvider.notifier,
                      );
                      final lastSyncedLabel = _formatCloudSyncTime(
                        cloud.lastSyncedAtMs,
                      );
                      return _GroupCard(
                        child: Padding(
                          padding: const EdgeInsets.all(14),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              Row(
                                children: [
                                  Container(
                                    width: 36,
                                    height: 36,
                                    decoration: BoxDecoration(
                                      color: (cloud.isSignedIn
                                              ? OledTokens.statusSuccess
                                              : Colors.white)
                                          .withValues(alpha: 0.1),
                                      borderRadius: BorderRadius.circular(11),
                                      border: Border.all(
                                        color: cloud.isSignedIn
                                            ? OledTokens.statusSuccess
                                                  .withValues(alpha: 0.35)
                                            : OledTheme.hairlineColor,
                                      ),
                                    ),
                                    child: Icon(
                                      Icons.cloud_outlined,
                                      size: 19,
                                      color: cloud.isSignedIn
                                          ? OledTokens.statusSuccess
                                          : Colors.white,
                                    ),
                                  ),
                                  const SizedBox(width: 12),
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Row(
                                          children: [
                                            const Text(
                                              'MELØ Cloud Sync',
                                              style: OledTokens.trackTitle,
                                            ),
                                            const SizedBox(width: 8),
                                            Container(
                                              key: const Key(
                                                'settings_cloud_sync_badge',
                                              ),
                                              padding:
                                                  const EdgeInsets.symmetric(
                                                    horizontal: 8,
                                                    vertical: 2,
                                                  ),
                                              decoration: BoxDecoration(
                                                color: cloud.isSignedIn
                                                    ? OledTokens.statusSuccess
                                                          .withValues(
                                                            alpha: 0.14,
                                                          )
                                                    : Colors.white.withValues(
                                                        alpha: 0.08,
                                                      ),
                                                borderRadius:
                                                    BorderRadius.circular(
                                                      OledTokens.radiusPill,
                                                    ),
                                                border: Border.all(
                                                  color: cloud.isSignedIn
                                                      ? OledTokens.statusSuccess
                                                            .withValues(
                                                              alpha: 0.35,
                                                            )
                                                      : OledTheme.hairlineColor,
                                                ),
                                              ),
                                              child: Text(
                                                cloud.isSignedIn
                                                    ? 'Connected'
                                                    : 'Not signed in',
                                                style: OledTokens.microLabel
                                                    .copyWith(
                                                      fontSize: 10,
                                                      fontWeight:
                                                          FontWeight.w700,
                                                      color: cloud.isSignedIn
                                                          ? OledTokens
                                                                .statusSuccess
                                                          : OledTokens
                                                                .textSecondary,
                                                    ),
                                              ),
                                            ),
                                          ],
                                        ),
                                        const SizedBox(height: 3),
                                        Text(
                                          cloud.isSignedIn
                                              ? 'Signed in as ${cloud.email ?? 'account'} · Last synced $lastSyncedLabel'
                                              : 'Optional sync for favorites, followed artists, playlists, taste & styles',
                                          style: OledTokens.microLabel,
                                        ),
                                        if (cloud.isSignedIn && cloud.quota != null) ...[
                                          const SizedBox(height: 2),
                                          Text(
                                            '${cloud.quota!.manualRemaining} of ${cloud.quota!.manualLimit} manual syncs left today',
                                            style: OledTokens.microLabel.copyWith(
                                              color: OledTokens.textMuted,
                                            ),
                                          ),
                                        ],
                                      ],
                                    ),
                                  ),
                                ],
                              ),
                              if (cloud.statusHint != null &&
                                  cloud.statusHint!.isNotEmpty) ...[
                                const SizedBox(height: 8),
                                Text(
                                  cloud.statusHint!,
                                  style: OledTokens.microLabel.copyWith(
                                    color: cloud.hasSyncError
                                        ? const Color(0xFFF87171)
                                        : Colors.white70,
                                  ),
                                ),
                              ],
                              const SizedBox(height: 12),
                              if (!cloud.isSignedIn)
                                Row(
                                  children: [
                                    Expanded(
                                      child: FilledButton(
                                        key: const Key(
                                          'settings_cloud_sync_sign_in_button',
                                        ),
                                        onPressed: () {
                                          HapticFeedback.selectionClick();
                                          unawaited(
                                            showCloudSyncSheet(
                                              context,
                                              syncRef,
                                            ),
                                          );
                                        },
                                        style: FilledButton.styleFrom(
                                          backgroundColor: Colors.white,
                                          foregroundColor: OledTokens.oledBlack,
                                          padding: const EdgeInsets.symmetric(
                                            vertical: 11,
                                          ),
                                        ),
                                        child: const Text('Sign In'),
                                      ),
                                    ),
                                    const SizedBox(width: 8),
                                    Expanded(
                                      child: OutlinedButton(
                                        key: const Key(
                                          'settings_cloud_sync_manage_button',
                                        ),
                                        onPressed: () {
                                          HapticFeedback.selectionClick();
                                          unawaited(
                                            showCloudSyncSheet(
                                              context,
                                              syncRef,
                                              startInRecovery: true,
                                            ),
                                          );
                                        },
                                        style: OutlinedButton.styleFrom(
                                          foregroundColor: Colors.white,
                                          side: BorderSide(
                                            color: OledTheme.hairlineColor,
                                          ),
                                          padding: const EdgeInsets.symmetric(
                                            vertical: 11,
                                            horizontal: 8,
                                          ),
                                        ),
                                        child: const Text(
                                          'Manage Account & Recovery',
                                          overflow: TextOverflow.ellipsis,
                                        ),
                                      ),
                                    ),
                                  ],
                                )
                              else
                                Wrap(
                                  spacing: 8,
                                  runSpacing: 8,
                                  children: [
                                    FilledButton.icon(
                                      key: const Key(
                                        'settings_cloud_sync_now_button',
                                      ),
                                      onPressed: cloud.isSyncing
                                          ? null
                                          : () async {
                                              HapticFeedback.selectionClick();
                                              final res = await cloudCtrl
                                                  .syncNow(
                                                    trigger: SyncTrigger.manual,
                                                  );
                                              if (!context.mounted) return;
                                              ScaffoldMessenger.maybeOf(context)
                                                ?..hideCurrentSnackBar()
                                                ..showSnackBar(
                                                  SnackBar(
                                                    content: Text(
                                                      res.ok
                                                          ? 'Library synced across devices'
                                                          : (res.error ??
                                                              'Could not sync right now. Please try again.'),
                                                    ),
                                                  ),
                                                );
                                            },
                                      style: FilledButton.styleFrom(
                                        backgroundColor: Colors.white,
                                        foregroundColor: OledTokens.oledBlack,
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 14,
                                          vertical: 10,
                                        ),
                                      ),
                                      icon: cloud.isSyncing
                                          ? const SizedBox(
                                              width: 14,
                                              height: 14,
                                              child: CircularProgressIndicator(
                                                strokeWidth: 2,
                                                color: OledTokens.oledBlack,
                                              ),
                                            )
                                          : const Icon(
                                              Icons.sync_rounded,
                                              size: 16,
                                            ),
                                      label: Text(
                                        cloud.isSyncing
                                            ? 'Syncing...'
                                            : 'Sync Now',
                                      ),
                                    ),
                                    OutlinedButton(
                                      key: const Key(
                                        'settings_cloud_sync_manage_button',
                                      ),
                                      onPressed: () {
                                        HapticFeedback.selectionClick();
                                        unawaited(
                                          showCloudSyncSheet(context, syncRef),
                                        );
                                      },
                                      style: OutlinedButton.styleFrom(
                                        foregroundColor: Colors.white,
                                        side: BorderSide(
                                          color: OledTheme.hairlineColor,
                                        ),
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 14,
                                          vertical: 10,
                                        ),
                                      ),
                                      child: const Text(
                                        'Manage Account & Recovery',
                                      ),
                                    ),
                                    OutlinedButton(
                                      key: const Key(
                                        'settings_cloud_sync_sign_out_button',
                                      ),
                                      onPressed: () {
                                        HapticFeedback.selectionClick();
                                        unawaited(cloudCtrl.signOut());
                                      },
                                      style: OutlinedButton.styleFrom(
                                        foregroundColor:
                                            OledTokens.statusDanger,
                                        side: BorderSide(
                                          color: OledTokens.statusDanger
                                              .withValues(alpha: 0.4),
                                        ),
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 14,
                                          vertical: 10,
                                        ),
                                      ),
                                      child: const Text('Sign Out'),
                                    ),
                                  ],
                                ),
                            ],
                          ),
                        ),
                      );
                    },
                  ),

                  const SizedBox(height: 24),

                  // 5. STORAGE & DOWNLOADS
                  const _SectionHeading(title: 'Storage & Downloads'),
                  const SizedBox(height: 10),
                  _GroupCard(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Padding(
                          padding: const EdgeInsets.fromLTRB(16, 14, 16, 6),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                '$savedCount songs saved · ${MeloFormatters.formatBytes(_downloadsSizeBytes)} used',
                                style: OledTokens.trackTitle,
                              ),
                              const SizedBox(height: 4),
                              Text(
                                'Stream cache · ${MeloFormatters.formatBytes(_streamCacheSizeBytes)} used',
                                style: OledTokens.microLabel,
                              ),
                              const SizedBox(height: 10),
                              Wrap(
                                spacing: 6,
                                runSpacing: 6,
                                children: AppConstants.streamCacheCapOptionsMb
                                    .map((mb) {
                                      final selected = _streamCacheMaxMb == mb;
                                      final label = mb >= 1024
                                          ? '${mb ~/ 1024} GB'
                                          : '$mb MB';
                                      return ChoiceChip(
                                        label: Text(label),
                                        selected: selected,
                                        onSelected: (_) => unawaited(
                                          _setStreamCacheCap(mb),
                                        ),
                                        selectedColor: Colors.white,
                                        backgroundColor:
                                            OledTokens.obsidianSurface,
                                        labelStyle: TextStyle(
                                          fontSize: 11.5,
                                          fontWeight: selected
                                              ? FontWeight.w700
                                              : FontWeight.w500,
                                          color: selected
                                              ? OledTokens.oledBlack
                                              : Colors.white,
                                        ),
                                        side: BorderSide(
                                          color: selected
                                              ? Colors.white
                                              : OledTheme.hairlineColor,
                                        ),
                                        showCheckmark: false,
                                      );
                                    })
                                    .toList(),
                              ),
                            ],
                          ),
                        ),
                        Divider(height: 1, color: OledTheme.hairlineColor),
                        SwitchListTile(
                          value: _encryptEnabled,
                          onChanged: _busy ? null : _toggleEncryption,
                          activeThumbColor: OledTokens.oledBlack,
                          activeTrackColor: Colors.white,
                          title: const Text(
                            AppConstants.copyEncryptOfflineDownloads,
                            style: OledTokens.trackTitle,
                          ),
                          subtitle: const Text(
                            'Keep downloaded songs locked in private offline storage',
                            style: OledTokens.microLabel,
                          ),
                        ),
                        Divider(height: 1, color: OledTheme.hairlineColor),
                        ListTile(
                          leading: const Icon(
                            Icons.upload_file_rounded,
                            color: Colors.white,
                          ),
                          title: const Text(
                            AppConstants.copyExportOfflineBackup,
                            style: OledTokens.trackTitle,
                          ),
                          subtitle: const Text(
                            'Save offline songs and playlists to your Downloads folder',
                            style: OledTokens.microLabel,
                          ),
                          onTap: _busy ? null : _exportBackup,
                        ),
                        Divider(height: 1, color: OledTheme.hairlineColor),
                        ListTile(
                          leading: _loadingBackups
                              ? const SizedBox(
                                  width: 22,
                                  height: 22,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                    color: Colors.white,
                                  ),
                                )
                              : const Icon(
                                  Icons.restore_rounded,
                                  color: Colors.white,
                                ),
                          title: const Text(
                            AppConstants.copyRestoreOfflineBackup,
                            style: OledTokens.trackTitle,
                          ),
                          subtitle: const Text(
                            'Recover offline songs and playlists from a backup folder',
                            style: OledTokens.microLabel,
                          ),
                          onTap: _busy ? null : _findBackups,
                        ),
                        if (_discoveredBackups != null &&
                            _discoveredBackups!.isNotEmpty) ...[
                          Divider(height: 1, color: OledTheme.hairlineColor),
                          ..._discoveredBackups!.map(
                            (b) => ListTile(
                              title: Text(b.name, style: OledTokens.trackTitle),
                              subtitle: Text(
                                '${b.trackCount} songs · ${b.playlistCount} playlists',
                                style: OledTokens.microLabel,
                              ),
                              trailing: TextButton(
                                onPressed: _busy ? null : () => _restoreBackup(b),
                                child: const Text('Restore'),
                              ),
                            ),
                          ),
                        ],
                        Divider(height: 1, color: OledTheme.hairlineColor),
                        ListTile(
                          leading: const Icon(
                            Icons.cleaning_services_outlined,
                            color: Colors.white70,
                          ),
                          title: const Text(
                            'Clear Stream Cache',
                            style: OledTokens.trackTitle,
                          ),
                          onTap: _busy ? null : _clearStreamCache,
                        ),
                        Divider(height: 1, color: OledTheme.hairlineColor),
                        ListTile(
                          leading: const Icon(
                            Icons.delete_sweep_outlined,
                            color: OledTokens.statusDanger,
                          ),
                          title: Text(
                            AppConstants.copyClearOfflineCache,
                            style: OledTokens.trackTitle.copyWith(
                              color: OledTokens.statusDanger,
                            ),
                          ),
                          onTap: _busy ? null : _confirmAndClearDownloads,
                        ),
                      ],
                    ),
                  ),

                  const SizedBox(height: 24),

                  // 5. EXTERNAL AUDIO SOURCE
                  const _SectionHeading(title: AppConstants.copyExternalAudioSource),
                  const SizedBox(height: 10),
                  _GroupCard(
                    child: Padding(
                      padding: const EdgeInsets.all(14),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              const Expanded(
                                child: Text(
                                  AppConstants.copyExternalAudioSource,
                                  style: OledTokens.trackTitle,
                                ),
                              ),
                              if (_addonStatus != null)
                                Text(
                                  _addonStatus!,
                                  style: OledTokens.microLabel.copyWith(
                                    color:
                                        _addonStatus ==
                                            AppConstants.copyStatusConnected
                                        ? OledTokens.statusSuccess
                                        : OledTokens.textMuted,
                                  ),
                                ),
                            ],
                          ),
                          const SizedBox(height: 10),
                          Row(
                            children: [
                              Expanded(
                                child: TextField(
                                  controller: _addonController,
                                  style: OledTokens.trackSubtitle.copyWith(
                                    color: Colors.white,
                                  ),
                                  decoration: InputDecoration(
                                    hintText:
                                        'Enter audio source address or leave empty',
                                    hintStyle: OledTokens.microLabel,
                                    filled: true,
                                    fillColor: OledTokens.obsidianSurface,
                                    isDense: true,
                                    contentPadding: const EdgeInsets.symmetric(
                                      horizontal: 12,
                                      vertical: 10,
                                    ),
                                    suffixIcon: IconButton(
                                      tooltip: 'Clear',
                                      icon: const Icon(
                                        Icons.close,
                                        size: 18,
                                        color: OledTokens.textSecondary,
                                      ),
                                      onPressed: () {
                                        setState(() {
                                          _addonController.clear();
                                        });
                                      },
                                    ),
                                    enabledBorder: OutlineInputBorder(
                                      borderRadius: BorderRadius.circular(12),
                                      borderSide: BorderSide(
                                        color: OledTheme.hairlineColor,
                                      ),
                                    ),
                                    focusedBorder: OutlineInputBorder(
                                      borderRadius: BorderRadius.circular(12),
                                      borderSide: const BorderSide(
                                        color: Colors.white,
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                              const SizedBox(width: 8),
                              FilledButton(
                                onPressed: _checkingAddon
                                    ? null
                                    : _saveAndCheckAddon,
                                style: FilledButton.styleFrom(
                                  backgroundColor: Colors.white,
                                  foregroundColor: OledTokens.oledBlack,
                                ),
                                child: _checkingAddon
                                    ? const SizedBox(
                                        width: 16,
                                        height: 16,
                                        child: CircularProgressIndicator(
                                          strokeWidth: 2,
                                          color: OledTokens.oledBlack,
                                        ),
                                      )
                              : const Text('Save'),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ),

                  const SizedBox(height: 18),
                  _GroupCard(
                    child: Column(
                      children: [
                        ListTile(
                          key: const Key('settings_edit_music_taste_button'),
                          leading: const Icon(
                            Icons.music_note_rounded,
                            color: Colors.white,
                          ),
                          title: const Text(
                            'Edit Music Taste',
                            style: OledTokens.trackTitle,
                          ),
                          subtitle: const Text(
                            'Update favorite languages and artists for Home',
                            style: OledTokens.microLabel,
                          ),
                          trailing: const Icon(
                            Icons.chevron_right_rounded,
                            color: OledTokens.textSecondary,
                          ),
                          onTap: () {
                            HapticFeedback.selectionClick();
                            unawaited(showEditMusicTasteSheet(context));
                          },
                        ),
                        Divider(height: 1, color: OledTheme.hairlineColor),
                        ListTile(
                          key: const Key('settings_replay_onboarding_button'),
                          leading: const Icon(
                            Icons.auto_fix_high_rounded,
                            color: Colors.white,
                          ),
                          title: const Text(
                            'Replay Welcome Setup',
                            style: OledTokens.trackTitle,
                          ),
                          subtitle: const Text(
                            'Revisit fonts, lyrics & audio defaults',
                            style: OledTokens.microLabel,
                          ),
                          trailing: const Icon(
                            Icons.chevron_right_rounded,
                            color: OledTokens.textSecondary,
                          ),
                          onTap: () {
                            HapticFeedback.selectionClick();
                            unawaited(showOnboardingReplay(context));
                          },
                        ),
                      ],
                    ),
                  ),

                  const SizedBox(height: 18),
                  const _SectionHeading(title: 'About'),
                  const SizedBox(height: 10),
                  _GroupCard(
                    child: Column(
                      children: [
                        ListTile(
                          key: const Key('settings_check_updates_button'),
                          leading: const Icon(
                            Icons.system_update_rounded,
                            color: Colors.white,
                          ),
                          title: const Text(
                            'Check for Updates',
                            style: OledTokens.trackTitle,
                          ),
                          subtitle: const Text(
                            'MELØ v${AppUpdateService.currentVersion}',
                            style: OledTokens.microLabel,
                          ),
                          trailing: const Icon(
                            Icons.chevron_right_rounded,
                            color: OledTokens.textSecondary,
                          ),
                          onTap: () async {
                            HapticFeedback.selectionClick();
                            final svc = ref.read(appUpdateServiceProvider);
                            try {
                              final release = await svc.checkForUpdate(manual: true);
                              if (!context.mounted) return;
                              if (release == null) {
                                _showNotice(
                                  'MELØ v${AppUpdateService.currentVersion} is up to date',
                                );
                              } else {
                                await showMobileUpdateSheet(context, svc, release);
                              }
                            } catch (_) {
                              if (!context.mounted) return;
                              _showNotice(
                                'Could not check for updates right now.',
                              );
                            }
                          },
                        ),
                        Divider(height: 1, color: OledTheme.hairlineColor),
                        ListTile(
                          key: const Key('settings_privacy_terms_button'),
                          leading: const Icon(
                            Icons.verified_user_outlined,
                            color: Colors.white,
                          ),
                          title: const Text(
                            'Privacy & Terms',
                            style: OledTokens.trackTitle,
                          ),
                          subtitle: const Text(
                            'Local-first privacy policy and terms of use',
                            style: OledTokens.microLabel,
                          ),
                          trailing: const Icon(
                            Icons.chevron_right_rounded,
                            color: OledTokens.textSecondary,
                          ),
                          onTap: () {
                            HapticFeedback.selectionClick();
                            unawaited(
                              Navigator.of(context, rootNavigator: true).push<void>(
                                MaterialPageRoute<void>(
                                  builder: (_) =>
                                      const PrivacyPolicyScreen(isGate: false),
                                ),
                              ),
                            );
                          },
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _SectionHeading extends StatelessWidget {
  const _SectionHeading({required this.title});

  final String title;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(left: 4),
      child: Text(title, style: OledTokens.sectionHeader),
    );
  }
}

class _GroupCard extends StatelessWidget {
  const _GroupCard({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: OledTokens.obsidianElevated,
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(OledTokens.radiusCard),
        side: BorderSide(color: OledTheme.hairlineColor),
      ),
      child: child,
    );
  }
}

class _SettingBadge extends StatelessWidget {
  const _SettingBadge({required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: OledTokens.obsidianSurface,
        borderRadius: BorderRadius.circular(OledTokens.radiusPill),
        border: Border.all(color: OledTheme.hairlineColor),
      ),
      child: Text(
        label,
        style: OledTokens.microLabel.copyWith(
          color: Colors.white,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }
}
