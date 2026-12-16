import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../audio/audio_providers.dart';
import '../../core/theme/oled_tokens.dart';
import '../../theme/oled_theme.dart';

const String settingPolicyAcceptedKey = 'melo_policy_accepted_v1';

class PrivacyPolicyScreen extends ConsumerWidget {
  const PrivacyPolicyScreen({super.key, this.isGate = false});

  final bool isGate;

  static const List<({String title, String body})> _sections = [
    (
      title: '1. Local-First Design & What Stays on Your Device',
      body:
          'MELØ stores your listening history, downloaded audio tracks, playlists, and appearance preferences locally on your device. Everything works immediately without requiring an account.',
    ),
    (
      title: '2. Optional Multi-Device Cloud Sync',
      body:
          'If you choose to create an optional MELØ Cloud Sync account, we store only your email address, a securely hashed password, a recovery key verifier, and your synced favorites, playlists, followed artists, music taste, and display preferences so they stay aligned across your Desktop and Android devices.',
    ),
    (
      title: '3. Wavelength Sessions',
      body:
          'When you start or join a shared Wavelength listening room, only your chosen display name, playback state, and live room queue are relayed temporarily while the room is active. Room state is discarded when listeners leave.',
    ),
    (
      title: '4. Fair Use & Third-Party Media Sources',
      body:
          'MELØ does not host, upload, or distribute copyrighted audio files. Streaming metadata, lyrics, and public previews are fetched directly from public third-party catalogs for personal playback and offline caching. Users are responsible for complying with applicable copyright laws and third-party terms in their jurisdiction.',
    ),
    (
      title: '5. No Ads, No Behavioral Tracking & Account Removal',
      body:
          'MELØ contains zero advertisements, sells no personal information, and runs no third-party ad analytics. You can sign out or clear your local library and offline cache at any time in Settings.',
    ),
  ];

  Future<void> _acceptPolicy(BuildContext context, WidgetRef ref) async {
    HapticFeedback.mediumImpact();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(settingPolicyAcceptedKey, true);
    ref.read(policyAcceptedProvider.notifier).state = true;
    if (!context.mounted) return;
    final onboardingDone = ref.read(onboardingCompletedProvider);
    context.go(onboardingDone ? '/home' : '/onboarding');
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return PopScope(
      canPop: !isGate,
      child: Scaffold(
        backgroundColor: OledTokens.oledBlack,
        body: SafeArea(
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
                child: Row(
                  children: [
                    if (!isGate)
                      IconButton(
                        onPressed: () => Navigator.of(context).pop(),
                        icon: const Icon(
                          Icons.arrow_back_rounded,
                          color: Colors.white,
                        ),
                      ),
                    if (isGate)
                      Container(
                        width: 40,
                        height: 40,
                        decoration: BoxDecoration(
                          color: Colors.white.withValues(alpha: 0.10),
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(color: OledTheme.hairlineColor),
                        ),
                        child: const Icon(
                          Icons.verified_user_outlined,
                          color: Colors.white,
                          size: 20,
                        ),
                      ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Privacy Policy & Terms of Use',
                            style: OledTokens.sectionHeader.copyWith(fontSize: 20),
                          ),
                          const SizedBox(height: 2),
                          const Text(
                            'MELØ v1.0.0 · Clear, local-first principles',
                            style: OledTokens.microLabel,
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
              Divider(height: 1, color: OledTheme.hairlineColor),
              Expanded(
                child: ListView.separated(
                  padding: const EdgeInsets.fromLTRB(16, 16, 16, 20),
                  itemCount: _sections.length,
                  separatorBuilder: (_, _) => const SizedBox(height: 12),
                  itemBuilder: (context, index) {
                    final sec = _sections[index];
                    return Container(
                      padding: const EdgeInsets.all(16),
                      decoration: BoxDecoration(
                        color: OledTokens.obsidianElevated,
                        borderRadius: BorderRadius.circular(18),
                        border: Border.all(color: OledTheme.hairlineColor),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(sec.title, style: OledTokens.trackTitle),
                          const SizedBox(height: 6),
                          Text(
                            sec.body,
                            style: OledTokens.trackSubtitle.copyWith(
                              height: 1.45,
                              color: Colors.white70,
                            ),
                          ),
                        ],
                      ),
                    );
                  },
                ),
              ),
              if (isGate)
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
                  child: SizedBox(
                    width: double.infinity,
                    child: FilledButton(
                      key: const Key('privacy_policy_accept_button'),
                      onPressed: () => unawaited(_acceptPolicy(context, ref)),
                      style: FilledButton.styleFrom(
                        backgroundColor: Colors.white,
                        foregroundColor: OledTokens.oledBlack,
                        padding: const EdgeInsets.symmetric(vertical: 15),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(18),
                        ),
                      ),
                      child: const Text(
                        'I Agree & Continue',
                        style: TextStyle(
                          fontWeight: FontWeight.w700,
                          fontSize: 15,
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
