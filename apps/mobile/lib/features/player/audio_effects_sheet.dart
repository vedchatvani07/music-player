import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../audio/audio_providers.dart';
import '../../core/audio/audio_effects_controller.dart';
import '../../core/theme/oled_tokens.dart';
import '../../core/widgets/smoked_glass_container.dart';

/// Opens the Smoked Glass Audio Effects (Equalizer, Loudness, Speed) bottom sheet.
Future<void> showAudioEffectsSheet(BuildContext context) {
  return showModalBottomSheet<void>(
    context: context,
    useRootNavigator: true,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    builder: (_) => const AudioEffectsSheet(),
  );
}

class AudioEffectsSheet extends ConsumerStatefulWidget {
  const AudioEffectsSheet({super.key});

  @override
  ConsumerState<AudioEffectsSheet> createState() => _AudioEffectsSheetState();
}

class _AudioEffectsSheetState extends ConsumerState<AudioEffectsSheet> {
  @override
  void initState() {
    super.initState();
    unawaited(_syncHardwareFrequencies());
  }

  Future<void> _syncHardwareFrequencies() async {
    try {
      final freqs = await ref
          .read(audioHandlerProvider)
          .getEqualizerCenterFreqsHz();
      if (mounted && freqs.isNotEmpty) {
        ref
            .read(audioEffectsControllerProvider.notifier)
            .updateCenterFrequencies(freqs);
      }
    } catch (_) {}
  }

  String _formatHz(double hz) {
    if (hz >= 1000) {
      final k = hz / 1000.0;
      return k == k.roundToDouble() ? '${k.round()} kHz' : '${k.toStringAsFixed(1)} kHz';
    }
    return '${hz.round()} Hz';
  }

  @override
  Widget build(BuildContext context) {
    final fx = ref.watch(audioEffectsControllerProvider);
    final controller = ref.read(audioEffectsControllerProvider.notifier);

    return Padding(
      padding: EdgeInsets.only(
        left: 12,
        right: 12,
        bottom: MediaQuery.viewPaddingOf(context).bottom + 12,
      ),
      child: TopLitHairlineBorder(
        borderRadius: BorderRadius.circular(24),
        child: SmokedGlassContainer(
          borderRadius: BorderRadius.circular(24),
          padding: const EdgeInsets.fromLTRB(18, 12, 18, 20),
          child: SingleChildScrollView(
            child: Material(
              type: MaterialType.transparency,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Center(
                    child: Container(
                      width: 36,
                      height: 4,
                      margin: const EdgeInsets.only(bottom: 14),
                      decoration: BoxDecoration(
                        color: Colors.white.withValues(alpha: 0.18),
                        borderRadius: BorderRadius.circular(
                          OledTokens.radiusPill,
                        ),
                      ),
                    ),
                  ),
                  Row(
                    children: [
                      const Expanded(
                        child: Text(
                          'Sound & Speed',
                          style: OledTokens.sectionHeader,
                        ),
                      ),
                      Switch(
                        key: const Key('eq_master_switch'),
                        value: fx.eqEnabled,
                        activeThumbColor: OledTokens.oledBlack,
                        activeTrackColor: Colors.white,
                        onChanged: (v) {
                          HapticFeedback.selectionClick();
                          unawaited(controller.setEqEnabled(v));
                        },
                      ),
                    ],
                  ),
                  Text(
                    fx.eqEnabled ? 'Equalizer is on' : 'Equalizer bypassed',
                    style: OledTokens.microLabel.copyWith(
                      color: OledTokens.textSecondary,
                    ),
                  ),
                  const SizedBox(height: 12),

                  // EQ Presets
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      for (final preset in EqPreset.values)
                        _PillButton(
                          key: Key('eq_preset_${preset.name}'),
                          label: preset.label,
                          selected: fx.preset == preset,
                          onTap: () {
                            HapticFeedback.selectionClick();
                            unawaited(controller.selectPreset(preset));
                          },
                        ),
                    ],
                  ),
                  const SizedBox(height: 16),

                  // Multi-Band Sliders
                  for (var i = 0; i < fx.bandGainsDb.length; i++) ...[
                    Row(
                      children: [
                        SizedBox(
                          width: 64,
                          child: Text(
                            i < fx.bandCenterHz.length
                                ? _formatHz(fx.bandCenterHz[i])
                                : 'Band ${i + 1}',
                            style: OledTokens.microLabel.copyWith(
                              color: OledTokens.textSecondary,
                              fontFeatures: const [
                                FontFeature.tabularFigures(),
                              ],
                            ),
                          ),
                        ),
                        Expanded(
                          child: SliderTheme(
                            data: SliderTheme.of(context).copyWith(
                              activeTrackColor: fx.eqEnabled
                                  ? Colors.white
                                  : Colors.white.withValues(alpha: 0.30),
                              inactiveTrackColor:
                                  Colors.white.withValues(alpha: 0.14),
                              thumbColor: fx.eqEnabled
                                  ? Colors.white
                                  : OledTokens.textMuted,
                            ),
                            child: Slider(
                              key: Key('eq_band_slider_$i'),
                              min: -12.0,
                              max: 12.0,
                              divisions: 48,
                              value: fx.bandGainsDb[i].clamp(-12.0, 12.0),
                              onChanged: (v) =>
                                  unawaited(controller.setBandGain(i, v)),
                            ),
                          ),
                        ),
                        SizedBox(
                          width: 48,
                          child: Text(
                            '${fx.bandGainsDb[i] >= 0 ? '+' : ''}${fx.bandGainsDb[i].toStringAsFixed(1)}',
                            textAlign: TextAlign.right,
                            style: OledTokens.microLabel.copyWith(
                              color: Colors.white,
                              fontFeatures: const [
                                FontFeature.tabularFigures(),
                              ],
                            ),
                          ),
                        ),
                      ],
                    ),
                  ],

                  const SizedBox(height: 10),
                  Divider(color: Colors.white.withValues(alpha: 0.08)),
                  const SizedBox(height: 8),

                  // Loudness Enhancer Toggle
                  Row(
                    children: [
                      const Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'Loudness Enhancer',
                              style: OledTokens.trackTitle,
                            ),
                            SizedBox(height: 2),
                            Text(
                              'Lift quiet recordings without harsh distortion',
                              style: OledTokens.microLabel,
                            ),
                          ],
                        ),
                      ),
                      Switch(
                        key: const Key('loudness_enhancer_switch'),
                        value: fx.loudnessEnabled,
                        activeThumbColor: OledTokens.oledBlack,
                        activeTrackColor: Colors.white,
                        onChanged: (v) {
                          HapticFeedback.selectionClick();
                          unawaited(controller.setLoudnessEnabled(v));
                        },
                      ),
                    ],
                  ),

                  const SizedBox(height: 14),
                  const Text(
                    'Playback Speed',
                    style: OledTokens.trackTitle,
                  ),
                  const SizedBox(height: 10),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      for (final speed in AudioEffectsState.speedOptions)
                        _PillButton(
                          key: Key('playback_speed_${speed}x'),
                          label: '${speed}x',
                          selected: (fx.playbackSpeed - speed).abs() < 0.01,
                          onTap: () {
                            HapticFeedback.selectionClick();
                            unawaited(controller.setPlaybackSpeed(speed));
                          },
                        ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _PillButton extends StatelessWidget {
  const _PillButton({
    super.key,
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: selected ? Colors.white : Colors.white.withValues(alpha: 0.08),
      borderRadius: BorderRadius.circular(OledTokens.radiusPill),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
          child: Text(
            label,
            style: OledTokens.microLabel.copyWith(
              color: selected ? OledTokens.oledBlack : Colors.white,
              fontWeight: FontWeight.w700,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        ),
      ),
    );
  }
}
