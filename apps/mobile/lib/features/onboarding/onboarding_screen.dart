import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../audio/audio_providers.dart';
import '../../core/audio/audio_source_preference.dart';
import '../../core/constants/app_constants.dart';
import '../../core/recommendations/recommendation_engine.dart';
import '../../core/services/artwork_upgrade_service.dart';
import '../../core/sync/cloud_sync_models.dart';
import '../../core/theme/oled_tokens.dart';
import '../../core/utils/track_normalization.dart';
import '../../core/utils/username_formatter.dart';
import '../../theme/oled_theme.dart';
import '../../widgets/track_artwork.dart';
import '../lyrics/lyric_style_id.dart';
import '../lyrics/styles/lyric_styles_registry.dart';
import '../settings/app_font_controller.dart';

/// Opens the 4-step Onboarding flow as a full-screen replayable experience.
Future<void> showOnboardingReplay(BuildContext context) {
  return Navigator.of(context, rootNavigator: true).push<void>(
    MaterialPageRoute<void>(
      builder: (_) => const OnboardingScreen(isReplay: true),
    ),
  );
}

/// Opens the reusable Language & Favorite Artist Taste Editor sheet from Settings.
Future<void> showEditMusicTasteSheet(BuildContext context) {
  return showModalBottomSheet<void>(
    context: context,
    useRootNavigator: true,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    builder: (_) => const _EditMusicTasteSheet(),
  );
}

/// Crisp 3-step OLED Onboarding flow (`Welcome` -> `Look & Feel` -> `Quick Setup`)
/// wired directly into MELØ's live font, lyric style, source, quality, and
/// SponsorBlock preferences.
class OnboardingScreen extends ConsumerStatefulWidget {
  const OnboardingScreen({
    super.key,
    this.isReplay = false,
    this.onFinished,
  });

  final bool isReplay;
  final VoidCallback? onFinished;

  @override
  ConsumerState<OnboardingScreen> createState() => _OnboardingScreenState();
}

class _OnboardingScreenState extends ConsumerState<OnboardingScreen> {
  final PageController _pageController = PageController();
  final TextEditingController _usernameController = TextEditingController();
  int _pageIndex = 0;
  String _selectedQuality = 'High';
  bool _sponsorBlockEnabled = true;
  bool _autoplayRadioEnabled = true;
  bool _scanningLocal = false;
  String? _localScanMessage;
  final Set<String> _selectedLanguages = <String>{'English'};
  final List<({String name, String artworkUrl})> _pickedCustomArtists =
      <({String name, String artworkUrl})>[];
  final Set<String> _selectedArtists = <String>{};

  @override
  void initState() {
    super.initState();
    unawaited(_hydrateQuickSetup());
  }

  Future<void> _hydrateQuickSetup() async {
    try {
      final settings = ref.read(settingsDaoProvider);
      final rawWifi = await settings.getSetting(AppConstants.settingWifiQuality);
      final skip = await settings.getBoolSetting(
        AppConstants.settingSponsorBlockEnabled,
        defaultValue: true,
      );
      final autoplayRadio = await settings.getBoolSetting(
        AppConstants.settingAutoplayRadioEnabled,
        defaultValue: true,
      );
      final savedUsername = await settings.getSetting(
        AppConstants.settingUsername,
      );
      final taste = await ref.read(recommendationEngineProvider).getTasteProfile();
      if (!mounted) return;
      final formattedUsername = formatUsername(savedUsername ?? '');
      if (formattedUsername.isNotEmpty) {
        _usernameController.text = formattedUsername;
      }
      final cleanQ = rawWifi?.trim().toLowerCase() ?? 'high';
      setState(() {
        _selectedQuality = switch (cleanQ) {
          'lossless' => 'Lossless',
          'balanced' => 'Balanced',
          _ => 'High',
        };
        _sponsorBlockEnabled = skip;
        _autoplayRadioEnabled = autoplayRadio;
        if (taste.languages.isNotEmpty) {
          _selectedLanguages
            ..clear()
            ..addAll(taste.languages);
        }
        if (taste.seedArtists.isNotEmpty) {
          _selectedArtists
            ..clear()
            ..addAll(taste.seedArtists);
        }
      });
    } catch (_) {}
  }

  @override
  void dispose() {
    _pageController.dispose();
    _usernameController.dispose();
    super.dispose();
  }

  Future<void> _saveUsername() async {
    final clean = formatUsername(_usernameController.text);
    _usernameController.value = TextEditingValue(
      text: clean,
      selection: TextSelection.collapsed(offset: clean.length),
    );
    try {
      await ref
          .read(settingsDaoProvider)
          .setSetting(AppConstants.settingUsername, clean);
      ref.invalidate(usernameProvider);
    } catch (_) {}
  }

  Future<void> _saveTasteProfile() async {
    try {
      await ref.read(recommendationEngineProvider).saveTasteProfile(
        languages: _selectedLanguages.toList(growable: false),
        seedArtists: _selectedArtists.toList(growable: false),
      );
      await CloudSyncDirtyTracker.instance.markItemDirty(
        ref.read(settingsDaoProvider),
        'taste_profile',
        'profile',
      );
      ref.read(recommendationServiceProvider).invalidateCache();
      ref.read(homeRefreshNonceProvider.notifier).state++;
      ref.invalidate(userTasteProfileProvider);
      ref.invalidate(homeFeedProvider);
    } catch (_) {}
  }

  Future<void> _completeAndExit() async {
    HapticFeedback.mediumImpact();
    await _saveUsername();
    if (_selectedArtists.isNotEmpty || _selectedLanguages.isNotEmpty) {
      await _saveTasteProfile();
    }
    if (!widget.isReplay) {
      try {
        await ref.read(settingsDaoProvider).setCompletedOnboarding(true);
      } catch (_) {}
      if (!mounted) return;
      ref.read(onboardingCompletedProvider.notifier).state = true;
    }

    if (widget.onFinished != null) {
      widget.onFinished!();
      return;
    }
    if (!mounted) return;
    if (widget.isReplay) {
      await Navigator.of(context).maybePop();
    } else {
      GoRouter.of(context).go('/home');
    }
  }

  void _nextStep() {
    HapticFeedback.selectionClick();
    if (_pageIndex < 3) {
      unawaited(
        _pageController.animateToPage(
          _pageIndex + 1,
          duration: const Duration(milliseconds: 280),
          curve: Curves.easeOutCubic,
        ),
      );
    } else {
      unawaited(_completeAndExit());
    }
  }

  Future<void> _setStreamingQuality(String label) async {
    HapticFeedback.selectionClick();
    setState(() => _selectedQuality = label);
    final value = label.toLowerCase();
    try {
      final dao = ref.read(settingsDaoProvider);
      await dao.setSetting(AppConstants.settingWifiQuality, value);
      await dao.setSetting(AppConstants.settingCellularQuality, value);
    } catch (_) {}
  }

  Future<void> _toggleSponsorBlock(bool enabled) async {
    HapticFeedback.selectionClick();
    setState(() => _sponsorBlockEnabled = enabled);
    try {
      await ref
          .read(settingsDaoProvider)
          .setBoolSetting(AppConstants.settingSponsorBlockEnabled, enabled);
    } catch (_) {}
  }

  Future<void> _toggleAutoplayRadio(bool enabled) async {
    HapticFeedback.selectionClick();
    setState(() => _autoplayRadioEnabled = enabled);
    try {
      await ref.read(audioHandlerProvider).setAutoplayEnabled(enabled);
    } catch (_) {}
  }

  Future<void> _scanLocalMusic() async {
    if (_scanningLocal) return;
    HapticFeedback.lightImpact();
    setState(() {
      _scanningLocal = true;
      _localScanMessage = null;
    });
    try {
      final res = await ref.read(localAudioScannerProvider).scanDeviceAudio();
      if (!mounted) return;
      setState(() {
        _localScanMessage = res.permissionDenied
            ? 'Allow audio access in settings to scan device songs'
            : 'Found ${res.scannedCount} songs on your device';
      });
    } finally {
      if (mounted) {
        setState(() => _scanningLocal = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final fontPref = ref.watch(appFontControllerProvider);
    final lyricPrefs = ref.watch(lyricStyleControllerProvider);
    final sourcePref = ref.watch(audioSourceControllerProvider);

    return Scaffold(
      key: const Key('onboarding_screen'),
      backgroundColor: OledTokens.oledBlack,
      body: Stack(
        children: [
          // Subtle static ambient OLED radial glow (zero animated blur passes)
          Positioned.fill(
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: RadialGradient(
                  center: const Alignment(0, -0.55),
                  radius: 1.05,
                  colors: [
                    const Color(0xFF60A5FA).withValues(alpha: 0.14),
                    const Color(0xFFA78BFA).withValues(alpha: 0.06),
                    OledTokens.oledBlack,
                  ],
                  stops: const [0.0, 0.45, 1.0],
                ),
              ),
            ),
          ),
          SafeArea(
            child: Column(
              children: [
                // Top progress dots & Skip action on Steps 1-2
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 12, 16, 4),
                  child: Row(
                    children: [
                      Row(
                        children: [
                          for (var i = 0; i < 4; i++)
                            AnimatedContainer(
                              duration: const Duration(milliseconds: 200),
                              margin: const EdgeInsets.only(right: 6),
                              width: i == _pageIndex ? 22 : 7,
                              height: 7,
                              decoration: BoxDecoration(
                                color: i == _pageIndex
                                    ? Colors.white
                                    : Colors.white.withValues(alpha: 0.24),
                                borderRadius: BorderRadius.circular(
                                  OledTokens.radiusPill,
                                ),
                              ),
                            ),
                        ],
                      ),
                      const Spacer(),
                      if (_pageIndex < 3)
                        TextButton(
                          key: const Key('onboarding_skip_button'),
                          onPressed: _completeAndExit,
                          child: const Text(
                            'Skip',
                            style: TextStyle(
                              color: OledTokens.textSecondary,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        )
                      else if (widget.isReplay)
                        IconButton(
                          onPressed: () => Navigator.of(context).maybePop(),
                          icon: const Icon(
                            Icons.close_rounded,
                            color: OledTokens.textSecondary,
                          ),
                        ),
                    ],
                  ),
                ),

                Expanded(
                  child: PageView(
                    controller: _pageController,
                    onPageChanged: (idx) => setState(() => _pageIndex = idx),
                    children: [
                      _WelcomeStep(
                        usernameController: _usernameController,
                        onGetStarted: () {
                          unawaited(_saveUsername());
                          _nextStep();
                        },
                      ),
                      _MusicTasteStep(
                        selectedLanguages: _selectedLanguages,
                        selectedArtists: _selectedArtists,
                        extraArtists: _pickedCustomArtists,
                        onToggleLanguage: (lang) {
                          HapticFeedback.selectionClick();
                          setState(() {
                            if (_selectedLanguages.contains(lang)) {
                              if (_selectedLanguages.length > 1) {
                                _selectedLanguages.remove(lang);
                              }
                            } else {
                              _selectedLanguages.add(lang);
                            }
                          });
                        },
                        onToggleArtist: (name, artworkUrl) {
                          HapticFeedback.selectionClick();
                          setState(() {
                            if (_selectedArtists.contains(name)) {
                              _selectedArtists.remove(name);
                            } else {
                              _selectedArtists.add(name);
                              final exists = _pickedCustomArtists.any(
                                (e) => e.name.toLowerCase() == name.toLowerCase(),
                              );
                              if (!exists) {
                                _pickedCustomArtists.add((
                                  name: name,
                                  artworkUrl: artworkUrl,
                                ));
                              }
                            }
                          });
                        },
                        onSearchArtists: (query) => ref
                            .read(streamResolverProvider)
                            .searchAll('$query artist'),
                        onSkip: _nextStep,
                        onContinue: () {
                          unawaited(_saveTasteProfile());
                          _nextStep();
                        },
                      ),
                      _LookAndFeelStep(
                        fontPref: fontPref,
                        lyricPrefs: lyricPrefs,
                        onSelectFont: (pref) => ref
                            .read(appFontControllerProvider.notifier)
                            .setFontPreference(pref),
                        onToggleAutoVariety: (auto) => ref
                            .read(lyricStyleControllerProvider.notifier)
                            .setSelectionMode(
                              auto
                                  ? LyricSelectionMode.auto
                                  : LyricSelectionMode.fixed,
                            ),
                        onSelectStyle: (style) async {
                          final ctrl = ref.read(
                            lyricStyleControllerProvider.notifier,
                          );
                          await ctrl.setSelectionMode(LyricSelectionMode.fixed);
                          await ctrl.setFixedStyle(style);
                        },
                        onContinue: _nextStep,
                      ),
                      _QuickSetupStep(
                        sourcePref: sourcePref,
                        selectedQuality: _selectedQuality,
                        autoplayRadioEnabled: _autoplayRadioEnabled,
                        sponsorBlockEnabled: _sponsorBlockEnabled,
                        scanningLocal: _scanningLocal,
                        localScanMessage: _localScanMessage,
                        onSelectSource: (src) => ref
                            .read(audioSourceControllerProvider.notifier)
                            .setPreferredSource(src),
                        onSelectQuality: _setStreamingQuality,
                        onToggleAutoplayRadio: (v) =>
                            unawaited(_toggleAutoplayRadio(v)),
                        onToggleSponsorBlock: _toggleSponsorBlock,
                        onScanLocal: _scanLocalMusic,
                        onStartListening: _completeAndExit,
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _WelcomeStep extends StatelessWidget {
  const _WelcomeStep({
    required this.usernameController,
    required this.onGetStarted,
  });

  final TextEditingController usernameController;
  final VoidCallback onGetStarted;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(28, 12, 28, 32),
      child: Column(
        children: [
          const Spacer(flex: 2),
          Container(
            width: 84,
            height: 84,
            decoration: BoxDecoration(
              color: OledTokens.obsidianElevated,
              borderRadius: BorderRadius.circular(24),
              border: Border.all(color: Colors.white.withValues(alpha: 0.14)),
            ),
            child: const Center(
              child: Text(
                'M',
                style: TextStyle(
                  fontSize: 40,
                  fontWeight: FontWeight.w800,
                  color: Colors.white,
                ),
              ),
            ),
          ),
          const SizedBox(height: 26),
          const Text(
            'MELØ',
            style: TextStyle(
              fontSize: 40,
              fontWeight: FontWeight.w800,
              letterSpacing: 3.5,
              color: Colors.white,
            ),
          ),
          const SizedBox(height: 12),
          const Text(
            '100% Free • No Ads • No Account Needed',
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 15,
              fontWeight: FontWeight.w500,
              color: OledTokens.textSecondary,
            ),
          ),
          const SizedBox(height: 10),
          Text(
            'Pitch-black OLED music crafted for seamless playback, live lyrics, and offline freedom.',
            textAlign: TextAlign.center,
            style: OledTokens.microLabel.copyWith(fontSize: 13),
          ),
          const SizedBox(height: 24),
          TextField(
            key: const Key('onboarding_username_input'),
            controller: usernameController,
            textCapitalization: TextCapitalization.words,
            inputFormatters: [
              LengthLimitingTextInputFormatter(24),
              UsernameFirstCapFormatter(),
            ],
            style: const TextStyle(
              color: Colors.white,
              fontSize: 15,
              fontWeight: FontWeight.w600,
            ),
            decoration: InputDecoration(
              labelText: 'Your Name (Optional)',
              hintText: 'e.g. Ved',
              labelStyle: const TextStyle(color: OledTokens.textSecondary),
              hintStyle: TextStyle(
                color: OledTokens.textSecondary.withValues(alpha: 0.6),
              ),
              filled: true,
              fillColor: OledTokens.obsidianElevated,
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(14),
                borderSide: BorderSide(color: OledTheme.hairlineColor),
              ),
              enabledBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(14),
                borderSide: BorderSide(color: OledTheme.hairlineColor),
              ),
              focusedBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(14),
                borderSide: const BorderSide(color: Colors.white),
              ),
              contentPadding: const EdgeInsets.symmetric(
                horizontal: 16,
                vertical: 14,
              ),
            ),
          ),
          const Spacer(flex: 3),
          SizedBox(
            width: double.infinity,
            height: 54,
            child: FilledButton(
              key: const Key('onboarding_get_started_button'),
              onPressed: onGetStarted,
              style: FilledButton.styleFrom(
                backgroundColor: Colors.white,
                foregroundColor: OledTokens.oledBlack,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(OledTokens.radiusPill),
                ),
              ),
              child: const Text(
                'Get Started',
                style: TextStyle(fontSize: 15.5, fontWeight: FontWeight.w700),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _LookAndFeelStep extends StatelessWidget {
  const _LookAndFeelStep({
    required this.fontPref,
    required this.lyricPrefs,
    required this.onSelectFont,
    required this.onToggleAutoVariety,
    required this.onSelectStyle,
    required this.onContinue,
  });

  final AppFontPreference fontPref;
  final dynamic lyricPrefs;
  final ValueChanged<AppFontPreference> onSelectFont;
  final ValueChanged<bool> onToggleAutoVariety;
  final ValueChanged<LyricStyleId> onSelectStyle;
  final VoidCallback onContinue;

  @override
  Widget build(BuildContext context) {
    final isAuto = lyricPrefs.selectionMode == LyricSelectionMode.auto;
    final fixedStyle = lyricPrefs.fixedStyle as LyricStyleId;

    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 8, 20, 24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text('Look & Feel', style: OledTokens.displayTitle),
          const SizedBox(height: 4),
          const Text(
            'Preview typography and your signature lyric stage live',
            style: OledTokens.microLabel,
          ),
          const SizedBox(height: 16),
          Expanded(
            child: ListView(
              physics: const BouncingScrollPhysics(),
              children: [
                // Live interactive preview card
                Container(
                  padding: const EdgeInsets.all(16),
                  decoration: BoxDecoration(
                    color: OledTokens.obsidianElevated,
                    borderRadius: BorderRadius.circular(OledTokens.radiusCard),
                    border: Border.all(color: OledTheme.hairlineColor),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'LIVE PREVIEW',
                        style: OledTokens.microLabel.copyWith(
                          letterSpacing: 1.1,
                          fontSize: 10.5,
                        ),
                      ),
                      const SizedBox(height: 10),
                      Text(
                        'Midnight City',
                        style: TextStyle(
                          fontFamily: fontPref.themeFontFamily,
                          fontSize: 20,
                          fontWeight: FontWeight.w800,
                          color: Colors.white,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        isAuto
                            ? 'M83 · Auto-Variety Lyrics'
                            : 'M83 · ${fixedStyle.displayName}',
                        style: OledTokens.trackSubtitle.copyWith(
                          fontFamily: fontPref.themeFontFamily,
                        ),
                      ),
                      const SizedBox(height: 14),
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: AppFontPreference.values.map((pref) {
                          final selected = fontPref == pref;
                          return ChoiceChip(
                            key: Key('onboarding_font_${pref.storageId}'),
                            label: Text(pref.label),
                            selected: selected,
                            onSelected: (_) => onSelectFont(pref),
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
                    ],
                  ),
                ),
                const SizedBox(height: 14),
                Material(
                  color: OledTokens.obsidianElevated,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(OledTokens.radiusCard),
                    side: BorderSide(color: OledTheme.hairlineColor),
                  ),
                  clipBehavior: Clip.antiAlias,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      SwitchListTile(
                        key: const Key('onboarding_auto_variety_switch'),
                        value: isAuto,
                        onChanged: onToggleAutoVariety,
                        activeThumbColor: OledTokens.oledBlack,
                        activeTrackColor: Colors.white,
                        title: const Text(
                          'Auto-Variety Lyrics',
                          style: OledTokens.trackTitle,
                        ),
                        subtitle: const Text(
                          'Match each track cleanly across 13 animated styles',
                          style: OledTokens.microLabel,
                        ),
                      ),
                      Divider(height: 1, color: OledTheme.hairlineColor),
                      Padding(
                        padding: const EdgeInsets.all(14),
                        child: Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          children: kAllLyricStyleDescriptors.map((desc) {
                            final selected = !isAuto && fixedStyle == desc.id;
                            return ChoiceChip(
                              key: Key('onboarding_lyric_${desc.id.storageId}'),
                              label: Text(desc.name),
                              selected: selected,
                              onSelected: (_) => onSelectStyle(desc.id),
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
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 14),
          SizedBox(
            width: double.infinity,
            height: 52,
            child: FilledButton(
              key: const Key('onboarding_look_continue_button'),
              onPressed: onContinue,
              style: FilledButton.styleFrom(
                backgroundColor: Colors.white,
                foregroundColor: OledTokens.oledBlack,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(OledTokens.radiusPill),
                ),
              ),
              child: const Text(
                'Continue',
                style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _QuickSetupStep extends StatelessWidget {
  const _QuickSetupStep({
    required this.sourcePref,
    required this.selectedQuality,
    required this.autoplayRadioEnabled,
    required this.sponsorBlockEnabled,
    required this.scanningLocal,
    required this.localScanMessage,
    required this.onSelectSource,
    required this.onSelectQuality,
    required this.onToggleAutoplayRadio,
    required this.onToggleSponsorBlock,
    required this.onScanLocal,
    required this.onStartListening,
  });

  final AudioSourcePreference sourcePref;
  final String selectedQuality;
  final bool autoplayRadioEnabled;
  final bool sponsorBlockEnabled;
  final bool scanningLocal;
  final String? localScanMessage;
  final ValueChanged<AudioSourcePreference> onSelectSource;
  final ValueChanged<String> onSelectQuality;
  final ValueChanged<bool> onToggleAutoplayRadio;
  final ValueChanged<bool> onToggleSponsorBlock;
  final VoidCallback onScanLocal;
  final VoidCallback onStartListening;

  @override
  Widget build(BuildContext context) {
    const quickSources = <AudioSourcePreference>[
      AudioSourcePreference.auto,
      AudioSourcePreference.youtubeMusic,
      AudioSourcePreference.jiosaavn,
    ];
    const qualityOptions = <String>['High', 'Balanced', 'Lossless'];

    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 8, 20, 24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text('Quick Setup', style: OledTokens.displayTitle),
          const SizedBox(height: 4),
          const Text(
            'Tuned cleanly out of the box — adjust anytime in Settings',
            style: OledTokens.microLabel,
          ),
          const SizedBox(height: 16),
          Expanded(
            child: ListView(
              physics: const BouncingScrollPhysics(),
              children: [
                Container(
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    color: OledTokens.obsidianElevated,
                    borderRadius: BorderRadius.circular(OledTokens.radiusCard),
                    border: Border.all(color: OledTheme.hairlineColor),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text(
                        'Preferred Audio Source',
                        style: OledTokens.trackTitle,
                      ),
                      const SizedBox(height: 4),
                      const Text(
                        'Auto chooses the fastest reliable stream for every track',
                        style: OledTokens.microLabel,
                      ),
                      const SizedBox(height: 10),
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: quickSources.map((src) {
                          final selected = sourcePref == src;
                          return ChoiceChip(
                            key: Key('onboarding_source_${src.storageId}'),
                            label: Text(src.label),
                            selected: selected,
                            onSelected: (_) => onSelectSource(src),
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
                        'Streaming Quality',
                        style: OledTokens.trackTitle,
                      ),
                      const SizedBox(height: 10),
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: qualityOptions.map((q) {
                          final selected = selectedQuality == q;
                          return ChoiceChip(
                            key: Key('onboarding_quality_${q.toLowerCase()}'),
                            label: Text(q),
                            selected: selected,
                            onSelected: (_) => onSelectQuality(q),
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
                    ],
                  ),
                ),
                const SizedBox(height: 14),
                Material(
                  color: OledTokens.obsidianElevated,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(OledTokens.radiusCard),
                    side: BorderSide(color: OledTheme.hairlineColor),
                  ),
                  clipBehavior: Clip.antiAlias,
                  child: Column(
                    children: [
                      SwitchListTile(
                        key: const Key('onboarding_autoplay_radio_switch'),
                        value: autoplayRadioEnabled,
                        onChanged: onToggleAutoplayRadio,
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
                      ),
                      Divider(height: 1, color: OledTheme.hairlineColor),
                      SwitchListTile(
                        key: const Key('onboarding_sponsorblock_switch'),
                        value: sponsorBlockEnabled,
                        onChanged: onToggleSponsorBlock,
                        activeThumbColor: OledTokens.oledBlack,
                        activeTrackColor: Colors.white,
                        title: const Text(
                          'Skip Non-Music Intros',
                          style: OledTokens.trackTitle,
                        ),
                        subtitle: const Text(
                          'SponsorBlock auto-skip for clean uninterrupted listening',
                          style: OledTokens.microLabel,
                        ),
                      ),
                      Divider(height: 1, color: OledTheme.hairlineColor),
                      ListTile(
                        key: const Key('onboarding_scan_local_button'),
                        leading: scanningLocal
                            ? const SizedBox(
                                width: 20,
                                height: 20,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                  color: Colors.white,
                                ),
                              )
                            : const Icon(
                                Icons.library_music_outlined,
                                color: Colors.white,
                              ),
                        title: const Text(
                          'Scan Local Music',
                          style: OledTokens.trackTitle,
                        ),
                        subtitle: Text(
                          localScanMessage ??
                              'Optional — include songs saved on your phone',
                          style: OledTokens.microLabel,
                        ),
                        trailing: const Icon(
                          Icons.chevron_right_rounded,
                          color: OledTokens.textSecondary,
                        ),
                        onTap: scanningLocal ? null : onScanLocal,
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 14),
          SizedBox(
            width: double.infinity,
            height: 54,
            child: FilledButton(
              key: const Key('onboarding_start_listening_button'),
              onPressed: onStartListening,
              style: FilledButton.styleFrom(
                backgroundColor: Colors.white,
                foregroundColor: OledTokens.oledBlack,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(OledTokens.radiusPill),
                ),
              ),
              child: const Text(
                'Start Listening',
                style: TextStyle(fontSize: 15.5, fontWeight: FontWeight.w700),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _MusicTasteStep extends StatelessWidget {
  const _MusicTasteStep({
    required this.selectedLanguages,
    required this.selectedArtists,
    required this.extraArtists,
    required this.onToggleLanguage,
    required this.onToggleArtist,
    required this.onSearchArtists,
    required this.onSkip,
    required this.onContinue,
  });

  final Set<String> selectedLanguages;
  final Set<String> selectedArtists;
  final List<({String name, String artworkUrl})> extraArtists;
  final ValueChanged<String> onToggleLanguage;
  final void Function(String name, String artworkUrl) onToggleArtist;
  final Future<List<dynamic>> Function(String query) onSearchArtists;
  final VoidCallback onSkip;
  final VoidCallback onContinue;

  @override
  Widget build(BuildContext context) {
    final artistCount = selectedArtists.length;
    final statusText = artistCount >= 3
        ? '$artistCount artists selected — ready for Home'
        : 'Pick 3 or more artists to personalize your Home ($artistCount/3)';

    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 8, 20, 20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text('Tune Your Taste', style: OledTokens.displayTitle),
          const SizedBox(height: 4),
          Text(statusText, style: OledTokens.microLabel),
          const SizedBox(height: 12),
          Expanded(
            child: _MusicTasteSelectorPanel(
              selectedLanguages: selectedLanguages,
              selectedArtists: selectedArtists,
              extraArtists: extraArtists,
              onToggleLanguage: onToggleLanguage,
              onToggleArtist: onToggleArtist,
              onSearchArtists: onSearchArtists,
            ),
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              TextButton(
                key: const Key('onboarding_taste_skip_button'),
                onPressed: onSkip,
                child: const Text(
                  'Skip for now',
                  style: TextStyle(color: OledTokens.textSecondary),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: SizedBox(
                  height: 52,
                  child: FilledButton(
                    key: const Key('onboarding_taste_continue_button'),
                    onPressed: onContinue,
                    style: FilledButton.styleFrom(
                      backgroundColor: Colors.white,
                      foregroundColor: OledTokens.oledBlack,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(
                          OledTokens.radiusPill,
                        ),
                      ),
                    ),
                    child: const Text(
                      'Continue',
                      style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _MusicTasteSelectorPanel extends StatefulWidget {
  const _MusicTasteSelectorPanel({
    required this.selectedLanguages,
    required this.selectedArtists,
    required this.extraArtists,
    required this.onToggleLanguage,
    required this.onToggleArtist,
    required this.onSearchArtists,
  });

  final Set<String> selectedLanguages;
  final Set<String> selectedArtists;
  final List<({String name, String artworkUrl})> extraArtists;
  final ValueChanged<String> onToggleLanguage;
  final void Function(String name, String artworkUrl) onToggleArtist;
  final Future<List<dynamic>> Function(String query) onSearchArtists;

  @override
  State<_MusicTasteSelectorPanel> createState() =>
      _MusicTasteSelectorPanelState();
}

class _MusicTasteSelectorPanelState extends State<_MusicTasteSelectorPanel> {
  final TextEditingController _searchController = TextEditingController();
  Timer? _debounce;
  bool _searching = false;
  List<({String name, String artworkUrl})> _searchResults = const [];

  @override
  void dispose() {
    _debounce?.cancel();
    _searchController.dispose();
    super.dispose();
  }

  void _onQueryChanged(String raw) {
    _debounce?.cancel();
    final q = raw.trim();
    if (q.isEmpty) {
      setState(() {
        _searching = false;
        _searchResults = const [];
      });
      return;
    }
    _debounce = Timer(const Duration(milliseconds: 280), () async {
      if (!mounted) return;
      setState(() => _searching = true);
      try {
        final rawTracks = await widget.onSearchArtists(q);
        if (!mounted) return;
        final seen = <String>{};
        final extracted = <({String name, String artworkUrl})>[];
        for (final item in rawTracks) {
          final dynamic d = item;
          final rawArtist = (d.artist as String?) ?? '';
          final primary = extractPrimaryArtist(rawArtist);
          final name = primary.isNotEmpty ? primary : rawArtist.trim();
          if (name.isEmpty) continue;
          final key = name.toLowerCase();
          if (seen.add(key)) {
            extracted.add((
              name: name,
              artworkUrl: (d.artworkUrl as String?) ?? '',
            ));
          }
          if (extracted.length >= 9) break;
        }
        if (extracted.isEmpty) {
          extracted.add((name: q, artworkUrl: ''));
        }
        setState(() {
          _searchResults = extracted;
          _searching = false;
        });
      } catch (_) {
        if (!mounted) return;
        setState(() {
          _searchResults = [(name: q, artworkUrl: '')];
          _searching = false;
        });
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final curated = OnboardingTasteCatalog.curatedArtistsForLanguages(
      widget.selectedLanguages.toList(growable: false),
    );
    final byLower = <String, ({String name, String artworkUrl})>{};
    for (final item in _searchResults) {
      byLower.putIfAbsent(item.name.toLowerCase(), () => item);
    }
    for (final item in widget.extraArtists) {
      byLower.putIfAbsent(item.name.toLowerCase(), () => item);
    }
    for (final item in curated) {
      byLower.putIfAbsent(item.name.toLowerCase(), () => item);
    }
    final displayArtists = byLower.values.take(24).toList(growable: false);

    return ListView(
      physics: const BouncingScrollPhysics(),
      children: [
        const Text('Languages & Vibes', style: OledTokens.trackTitle),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: OnboardingTasteCatalog.languages.map((lang) {
            final selected = widget.selectedLanguages.contains(lang);
            return FilterChip(
              key: Key('taste_lang_$lang'),
              label: Text(lang),
              selected: selected,
              onSelected: (_) => widget.onToggleLanguage(lang),
              selectedColor: Colors.white,
              backgroundColor: OledTokens.obsidianElevated,
              labelStyle: TextStyle(
                fontSize: 12.5,
                fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                color: selected ? OledTokens.oledBlack : Colors.white,
              ),
              side: BorderSide(
                color: selected ? Colors.white : OledTheme.hairlineColor,
              ),
              showCheckmark: false,
            );
          }).toList(growable: false),
        ),
        const SizedBox(height: 16),
        TextField(
          key: const Key('onboarding_artist_search_field'),
          controller: _searchController,
          onChanged: _onQueryChanged,
          style: OledTokens.trackTitle,
          decoration: InputDecoration(
            hintText: 'Search any artist...',
            hintStyle: OledTokens.microLabel,
            prefixIcon: Icon(
              Icons.search_rounded,
              color: Colors.white.withValues(alpha: 0.65),
              size: 20,
            ),
            suffixIcon: _searching
                ? const Padding(
                    padding: EdgeInsets.all(12),
                    child: SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: Colors.white,
                      ),
                    ),
                  )
                : (_searchController.text.isNotEmpty
                      ? IconButton(
                          icon: const Icon(
                            Icons.close_rounded,
                            size: 18,
                            color: OledTokens.textSecondary,
                          ),
                          onPressed: () {
                            _searchController.clear();
                            _onQueryChanged('');
                          },
                        )
                      : null),
            filled: true,
            fillColor: OledTokens.obsidianElevated,
            isDense: true,
            contentPadding: const EdgeInsets.symmetric(
              horizontal: 14,
              vertical: 12,
            ),
            border: OutlineInputBorder(
              borderRadius: BorderRadius.circular(14),
              borderSide: BorderSide(color: OledTheme.hairlineColor),
            ),
            enabledBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(14),
              borderSide: BorderSide(color: OledTheme.hairlineColor),
            ),
            focusedBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(14),
              borderSide: const BorderSide(color: Colors.white, width: 1.2),
            ),
          ),
        ),
        const SizedBox(height: 14),
        const Text('Favorite Artists', style: OledTokens.trackTitle),
        const SizedBox(height: 10),
        GridView.builder(
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          itemCount: displayArtists.length,
          gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: 3,
            mainAxisSpacing: 14,
            crossAxisSpacing: 10,
            childAspectRatio: 0.84,
          ),
          itemBuilder: (context, index) {
            final artist = displayArtists[index];
            final selected = widget.selectedArtists.contains(artist.name);
            return InkWell(
              key: Key('taste_artist_${artist.name}'),
              borderRadius: BorderRadius.circular(14),
              onTap: () => widget.onToggleArtist(artist.name, artist.artworkUrl),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Stack(
                    alignment: Alignment.center,
                    children: [
                      AnimatedContainer(
                        duration: const Duration(milliseconds: 160),
                        padding: const EdgeInsets.all(2.5),
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          border: Border.all(
                            color: selected
                                ? Colors.white
                                : Colors.white.withValues(alpha: 0.14),
                            width: selected ? 2.2 : 0.8,
                          ),
                        ),
                        child: _ArtistPortraitAvatar(
                          artistName: artist.name,
                          initialArtworkUrl: artist.artworkUrl,
                          size: 68,
                        ),
                      ),
                      if (selected)
                        Positioned(
                          right: 2,
                          bottom: 2,
                          child: Container(
                            padding: const EdgeInsets.all(3),
                            decoration: const BoxDecoration(
                              color: Colors.white,
                              shape: BoxShape.circle,
                            ),
                            child: const Icon(
                              Icons.check_rounded,
                              size: 13,
                              color: OledTokens.oledBlack,
                            ),
                          ),
                        ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  Text(
                    artist.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    textAlign: TextAlign.center,
                    style: OledTokens.microLabel.copyWith(
                      color: selected
                          ? Colors.white
                          : OledTokens.textSecondary,
                      fontWeight:
                          selected ? FontWeight.w700 : FontWeight.w500,
                    ),
                  ),
                ],
              ),
            );
          },
        ),
      ],
    );
  }
}

class _EditMusicTasteSheet extends ConsumerStatefulWidget {
  const _EditMusicTasteSheet();

  @override
  ConsumerState<_EditMusicTasteSheet> createState() =>
      _EditMusicTasteSheetState();
}

class _EditMusicTasteSheetState extends ConsumerState<_EditMusicTasteSheet> {
  final Set<String> _languages = <String>{'English'};
  final Set<String> _artists = <String>{};
  final List<({String name, String artworkUrl})> _customArtists =
      <({String name, String artworkUrl})>[];
  bool _loaded = false;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    unawaited(_loadProfile());
  }

  Future<void> _loadProfile() async {
    try {
      final profile =
          await ref.read(recommendationEngineProvider).getTasteProfile();
      if (!mounted) return;
      setState(() {
        if (profile.languages.isNotEmpty) {
          _languages
            ..clear()
            ..addAll(profile.languages);
        }
        _artists
          ..clear()
          ..addAll(profile.seedArtists);
        for (final name in profile.seedArtists) {
          _customArtists.add((name: name, artworkUrl: ''));
        }
        _loaded = true;
      });
    } catch (_) {
      if (mounted) setState(() => _loaded = true);
    }
  }

  Future<void> _save() async {
    if (_saving) return;
    setState(() => _saving = true);
    try {
      await ref.read(recommendationEngineProvider).saveTasteProfile(
        languages: _languages.toList(growable: false),
        seedArtists: _artists.toList(growable: false),
      );
      await CloudSyncDirtyTracker.instance.markItemDirty(
        ref.read(settingsDaoProvider),
        'taste_profile',
        'profile',
      );
      ref.read(recommendationServiceProvider).invalidateCache();
      ref.read(homeRefreshNonceProvider.notifier).state++;
      ref.invalidate(userTasteProfileProvider);
      ref.invalidate(homeFeedProvider);
      if (mounted) {
        Navigator.of(context).pop();
        ScaffoldMessenger.maybeOf(context)
          ?..hideCurrentSnackBar()
          ..showSnackBar(const SnackBar(content: Text('Music taste updated')));
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      height: MediaQuery.sizeOf(context).height * 0.86,
      decoration: BoxDecoration(
        color: OledTokens.obsidianSurface,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
        border: Border(
          top: BorderSide(color: Colors.white.withValues(alpha: 0.12)),
        ),
      ),
      child: SafeArea(
        top: false,
        child: Material(
          type: MaterialType.transparency,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 16, 20, 18),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    const Expanded(
                      child: Text(
                        'Edit Music Taste',
                        style: OledTokens.sectionHeader,
                      ),
                    ),
                    IconButton(
                      onPressed: () => Navigator.of(context).pop(),
                      icon: const Icon(
                        Icons.close_rounded,
                        color: OledTokens.textSecondary,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                Expanded(
                  child: _loaded
                      ? _MusicTasteSelectorPanel(
                          selectedLanguages: _languages,
                          selectedArtists: _artists,
                          extraArtists: _customArtists,
                          onToggleLanguage: (lang) {
                            HapticFeedback.selectionClick();
                            setState(() {
                              if (_languages.contains(lang)) {
                                if (_languages.length > 1) {
                                  _languages.remove(lang);
                                }
                              } else {
                                _languages.add(lang);
                              }
                            });
                          },
                          onToggleArtist: (name, artworkUrl) {
                            HapticFeedback.selectionClick();
                            setState(() {
                              if (_artists.contains(name)) {
                                _artists.remove(name);
                              } else {
                                _artists.add(name);
                                _customArtists.add((
                                  name: name,
                                  artworkUrl: artworkUrl,
                                ));
                              }
                            });
                          },
                          onSearchArtists: (q) => ref
                              .read(streamResolverProvider)
                              .searchAll('$q artist'),
                        )
                      : const Center(
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: Colors.white,
                          ),
                        ),
                ),
                const SizedBox(height: 12),
                SizedBox(
                  width: double.infinity,
                  height: 50,
                  child: FilledButton(
                    key: const Key('edit_taste_save_button'),
                    onPressed: _saving ? null : () => unawaited(_save()),
                    style: FilledButton.styleFrom(
                      backgroundColor: Colors.white,
                      foregroundColor: OledTokens.oledBlack,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(
                          OledTokens.radiusPill,
                        ),
                      ),
                    ),
                    child: Text(
                      _saving ? 'Saving...' : 'Save Taste',
                      style: const TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _ArtistPortraitAvatar extends ConsumerWidget {
  const _ArtistPortraitAvatar({
    required this.artistName,
    required this.initialArtworkUrl,
    required this.size,
  });

  final String artistName;
  final String initialArtworkUrl;
  final double size;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final hasValid = ArtworkUpgradeService.isOfficialSquareArtwork(
      initialArtworkUrl,
    );
    final resolved = hasValid
        ? initialArtworkUrl
        : ref.watch(artistPortraitUrlProvider(artistName)).valueOrNull;

    return TrackArtwork(
      artworkUrl: resolved ?? (hasValid ? initialArtworkUrl : null),
      size: size,
      radius: size / 2,
      isCircular: true,
      requireSquareArtwork: true,
      fallbackIcon: Icons.person_rounded,
      placeholderText: artistName,
    );
  }
}
