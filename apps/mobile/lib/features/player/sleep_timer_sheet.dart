import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../audio/audio_providers.dart';
import '../../core/theme/oled_tokens.dart';
import '../../core/widgets/smoked_glass_container.dart';
import 'crescent_sleep_timer_icon.dart';
import 'sleep_timer_controller.dart';

/// Opens the OLED Sleep Timer modal bottom sheet (`15/30/45/60 min`, `Custom`,
/// `End of Track`, live countdown, `+5 min` extend, and `Turn Off`).
Future<void> showSleepTimerSheet(BuildContext context) {
  return showModalBottomSheet<void>(
    context: context,
    useRootNavigator: true,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    builder: (_) => const SleepTimerSheet(),
  );
}

class SleepTimerSheet extends ConsumerStatefulWidget {
  const SleepTimerSheet({super.key});

  static const List<int> _presetMinutes = [15, 30, 45, 60];

  @override
  ConsumerState<SleepTimerSheet> createState() => _SleepTimerSheetState();
}

class _SleepTimerSheetState extends ConsumerState<SleepTimerSheet> {
  bool _showCustomPicker = false;
  int _customMinutes = 25;
  late final TextEditingController _customController =
      TextEditingController(text: '25');

  @override
  void dispose() {
    _customController.dispose();
    super.dispose();
  }

  void _setCustomMinutes(int value) {
    final clamped = value.clamp(1, 180);
    setState(() {
      _customMinutes = clamped;
      if (_customController.text != clamped.toString()) {
        _customController.text = clamped.toString();
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final timerState = ref.watch(sleepTimerProvider);
    final controller = ref.read(sleepTimerProvider.notifier);
    final track = ref.watch(currentTrackProvider.select((v) => v.valueOrNull));
    final duration = ref.watch(durationStreamProvider).valueOrNull;
    final position =
        ref.watch(positionStreamProvider).valueOrNull ?? Duration.zero;

    final totalMs = duration?.inMilliseconds ?? track?.durationMs ?? 0;
    final remainingTrackSec =
        ((totalMs - position.inMilliseconds) / 1000).ceil().clamp(0, 86400);

    return SafeArea(
      top: false,
      child: Padding(
        padding: EdgeInsets.fromLTRB(
          12,
          0,
          12,
          MediaQuery.viewInsetsOf(context).bottom + 12,
        ),
        child: SmokedGlassContainer(
          borderRadius: BorderRadius.circular(28),
          padding: const EdgeInsets.fromLTRB(20, 14, 20, 22),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Center(
                  child: Container(
                    width: 38,
                    height: 4,
                    margin: const EdgeInsets.only(bottom: 16),
                    decoration: BoxDecoration(
                      color: Colors.white.withValues(alpha: 0.2),
                      borderRadius: BorderRadius.circular(OledTokens.radiusPill),
                    ),
                  ),
                ),
                Row(
                  children: [
                    CrescentSleepTimerIcon(
                      size: 28,
                      isActive: timerState.isActive,
                      fillFraction: timerState.fillFraction,
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Text(
                            'Sleep Timer',
                            style: OledTokens.sectionHeader,
                          ),
                          Text(
                            timerState.isActive
                                ? 'Gentle volume fade before pausing'
                                : 'Stop playback automatically',
                            style: OledTokens.trackSubtitle,
                          ),
                        ],
                      ),
                    ),
                    IconButton(
                      tooltip: 'Close',
                      onPressed: () => Navigator.of(context).pop(),
                      icon: const Icon(
                        Icons.close_rounded,
                        color: Colors.white,
                        size: 20,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 18),
                if (timerState.isActive) ...[
                  TopLitHairlineBorder(
                    borderRadius: BorderRadius.circular(20),
                    color: OledTokens.obsidianSurface,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 20,
                        vertical: 22,
                      ),
                      child: Column(
                        children: [
                          CrescentSleepTimerIcon(
                            size: 48,
                            isActive: true,
                            fillFraction: timerState.fillFraction,
                          ),
                          const SizedBox(height: 14),
                          Text(
                            timerState.formattedCountdown,
                            style: const TextStyle(
                              fontSize: 34,
                              fontWeight: FontWeight.w800,
                              color: Colors.white,
                              fontFeatures: [FontFeature.tabularFigures()],
                            ),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            timerState.mode == SleepTimerMode.endOfTrack
                                ? 'Stops at end of track'
                                : (timerState.isFadingOut
                                    ? 'Fading volume down...'
                                    : 'Remaining'),
                            style: OledTokens.trackSubtitle,
                          ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: 14),
                  Row(
                    children: [
                      Expanded(
                        child: OutlinedButton.icon(
                          onPressed: () {
                            HapticFeedback.selectionClick();
                            controller.addMinutes(5);
                          },
                          style: OutlinedButton.styleFrom(
                            foregroundColor: Colors.white,
                            side: BorderSide(
                              color: Colors.white.withValues(alpha: 0.16),
                            ),
                            padding: const EdgeInsets.symmetric(vertical: 13),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(14),
                            ),
                          ),
                          icon: const Icon(Icons.add_rounded, size: 18),
                          label: const Text('+5 min'),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: FilledButton(
                          onPressed: () {
                            HapticFeedback.selectionClick();
                            unawaited(controller.cancel());
                            Navigator.of(context).pop();
                          },
                          style: FilledButton.styleFrom(
                            backgroundColor: Colors.white,
                            foregroundColor: OledTokens.oledBlack,
                            padding: const EdgeInsets.symmetric(vertical: 13),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(14),
                            ),
                          ),
                          child: const Text(
                            'Turn Off',
                            style: TextStyle(fontWeight: FontWeight.w700),
                          ),
                        ),
                      ),
                    ],
                  ),
                ] else ...[
                  Wrap(
                    spacing: 10,
                    runSpacing: 10,
                    children: [
                      for (final mins in SleepTimerSheet._presetMinutes)
                        SizedBox(
                          width: (MediaQuery.sizeOf(context).width - 74) / 2,
                          child: _TimerOptionTile(
                            label: '$mins min',
                            subtitle: 'Fade out smoothly',
                            onTap: () {
                              HapticFeedback.selectionClick();
                              controller.startDuration(mins);
                              Navigator.of(context).pop();
                            },
                          ),
                        ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  _TimerOptionTile(
                    key: const Key('sleep_timer_custom_tile'),
                    label: 'Custom',
                    subtitle: 'Choose 1 to 180 minutes',
                    icon: Icons.edit_calendar_rounded,
                    onTap: () {
                      HapticFeedback.selectionClick();
                      setState(() => _showCustomPicker = !_showCustomPicker);
                    },
                  ),
                  if (_showCustomPicker) ...[
                    const SizedBox(height: 10),
                    TopLitHairlineBorder(
                      borderRadius: BorderRadius.circular(16),
                      color: OledTokens.obsidianSurface,
                      child: Padding(
                        padding: const EdgeInsets.all(14),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Row(
                              children: [
                                IconButton(
                                  key: const Key('sleep_custom_minus_button'),
                                  tooltip: 'Decrease minutes',
                                  onPressed: () {
                                    HapticFeedback.selectionClick();
                                    _setCustomMinutes(_customMinutes - 5);
                                  },
                                  icon: const Icon(
                                    Icons.remove_circle_outline_rounded,
                                    color: Colors.white,
                                  ),
                                ),
                                Expanded(
                                  child: TextField(
                                    key: const Key('sleep_custom_minutes_input'),
                                    controller: _customController,
                                    keyboardType: TextInputType.number,
                                    textAlign: TextAlign.center,
                                    inputFormatters: [
                                      FilteringTextInputFormatter.digitsOnly,
                                    ],
                                    style: const TextStyle(
                                      fontSize: 22,
                                      fontWeight: FontWeight.w800,
                                      color: Colors.white,
                                      fontFeatures: [
                                        FontFeature.tabularFigures(),
                                      ],
                                    ),
                                    decoration: const InputDecoration(
                                      border: InputBorder.none,
                                      suffixText: 'min',
                                      suffixStyle: OledTokens.trackSubtitle,
                                    ),
                                    onChanged: (raw) {
                                      final parsed = int.tryParse(raw.trim());
                                      if (parsed != null) {
                                        _customMinutes = parsed.clamp(1, 180);
                                      }
                                    },
                                  ),
                                ),
                                IconButton(
                                  key: const Key('sleep_custom_plus_button'),
                                  tooltip: 'Increase minutes',
                                  onPressed: () {
                                    HapticFeedback.selectionClick();
                                    _setCustomMinutes(_customMinutes + 5);
                                  },
                                  icon: const Icon(
                                    Icons.add_circle_outline_rounded,
                                    color: Colors.white,
                                  ),
                                ),
                              ],
                            ),
                            SliderTheme(
                              data: SliderTheme.of(context).copyWith(
                                activeTrackColor: Colors.white,
                                inactiveTrackColor: Colors.white.withValues(
                                  alpha: 0.16,
                                ),
                                thumbColor: Colors.white,
                              ),
                              child: Slider(
                                min: 1,
                                max: 180,
                                value: _customMinutes.toDouble(),
                                onChanged: (v) => _setCustomMinutes(v.round()),
                              ),
                            ),
                            const SizedBox(height: 4),
                            FilledButton(
                              key: const Key('sleep_custom_start_button'),
                              onPressed: () {
                                HapticFeedback.selectionClick();
                                final parsed =
                                    int.tryParse(_customController.text.trim()) ??
                                    _customMinutes;
                                controller.startDuration(parsed.clamp(1, 180));
                                Navigator.of(context).pop();
                              },
                              style: FilledButton.styleFrom(
                                backgroundColor: Colors.white,
                                foregroundColor: OledTokens.oledBlack,
                                padding: const EdgeInsets.symmetric(
                                  vertical: 12,
                                ),
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(12),
                                ),
                              ),
                              child: Text(
                                'Start $_customMinutes min timer',
                                style: const TextStyle(
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                  if (track != null && remainingTrackSec > 1) ...[
                    const SizedBox(height: 10),
                    _TimerOptionTile(
                      label: 'End of Track',
                      subtitle: track.title,
                      icon: Icons.music_note_rounded,
                      onTap: () {
                        HapticFeedback.selectionClick();
                        controller.startEndOfTrack(
                          remainingTrackSeconds: remainingTrackSec,
                        );
                        Navigator.of(context).pop();
                      },
                    ),
                  ],
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _TimerOptionTile extends StatelessWidget {
  const _TimerOptionTile({
    super.key,
    required this.label,
    required this.subtitle,
    required this.onTap,
    this.icon = Icons.schedule_rounded,
  });

  final String label;
  final String subtitle;
  final VoidCallback onTap;
  final IconData icon;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: OledTokens.obsidianSurface,
      borderRadius: BorderRadius.circular(16),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: TopLitHairlineBorder(
          borderRadius: BorderRadius.circular(16),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
            child: Row(
              children: [
                Icon(icon, size: 18, color: Colors.white),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: OledTokens.trackTitle,
                      ),
                      Text(
                        subtitle,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: OledTokens.microLabel,
                      ),
                    ],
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
