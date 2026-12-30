import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../audio/audio_providers.dart';
import '../../audio/solstice_engine.dart';
import '../../core/audio/osmosis_transition_engine.dart';
import '../../core/theme/oled_tokens.dart';
import '../../core/widgets/smoked_glass_container.dart';

/// Opens the Smoked Glass 4-mode Track Transition selector sheet.
Future<void> showTransitionModeSheet(BuildContext context) {
  return showModalBottomSheet<void>(
    context: context,
    useRootNavigator: true,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    builder: (_) => const TransitionModeSheet(),
  );
}

class TransitionModeSheet extends ConsumerStatefulWidget {
  const TransitionModeSheet({super.key});

  @override
  ConsumerState<TransitionModeSheet> createState() =>
      _TransitionModeSheetState();
}

class _TransitionModeSheetState extends ConsumerState<TransitionModeSheet> {
  static const List<int> _presets = [3, 5, 7, 10];
  bool _showCustomSlider = false;

  @override
  void initState() {
    super.initState();
    final sec = ref.read(transitionControllerProvider).clampedTimedSeconds;
    _showCustomSlider = !_presets.contains(sec);
  }

  @override
  Widget build(BuildContext context) {
    final prefs = ref.watch(transitionControllerProvider);
    final controller = ref.read(transitionControllerProvider.notifier);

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
                const Text(
                  'Track Transitions',
                  style: OledTokens.sectionHeader,
                ),
                const SizedBox(height: 4),
                Text(
                  'Choose how songs blend from one track to the next',
                  style: OledTokens.microLabel.copyWith(
                    color: OledTokens.textSecondary,
                  ),
                ),
                const SizedBox(height: 12),
                _TransitionPillBar(
                  selected: prefs.mode,
                  onSelected: (mode) {
                    HapticFeedback.selectionClick();
                    unawaited(controller.setMode(mode));
                  },
                ),
                const SizedBox(height: 14),
                _ModeCard(
                  key: const Key('transition_mode_solstice'),
                  icon: Icons.blur_on_rounded,
                  title: TransitionMode.solstice.title,
                  subtitle: TransitionMode.solstice.subtitle,
                  selected: prefs.mode == TransitionMode.solstice,
                  onTap: () {
                    HapticFeedback.selectionClick();
                    unawaited(controller.setMode(TransitionMode.solstice));
                  },
                  extra: prefs.mode == TransitionMode.solstice
                      ? Consumer(
                          builder: (context, statusRef, _) {
                            final status =
                                statusRef
                                    .watch(solsticeStatusProvider)
                                    .valueOrNull ??
                                const SolsticeTransitionStatus.analyzing();
                            return Padding(
                              padding: const EdgeInsets.only(top: 10),
                              child: GestureDetector(
                                key: const Key('solstice_status_long_press'),
                                behavior: HitTestBehavior.opaque,
                                onLongPress: () {
                                  final summary = statusRef
                                      .read(solsticeDiagnosticProvider)();
                                  unawaited(
                                    Clipboard.setData(
                                      ClipboardData(text: summary),
                                    ),
                                  );
                                  HapticFeedback.lightImpact();
                                  ScaffoldMessenger.maybeOf(context)
                                    ?..hideCurrentSnackBar()
                                    ..showSnackBar(
                                      const SnackBar(
                                        content: Text(
                                          'Solstice diagnostics copied',
                                        ),
                                        duration: Duration(milliseconds: 1500),
                                      ),
                                    );
                                },
                                child: Container(
                                  key: const Key('solstice_status_readout'),
                                  width: double.infinity,
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 10,
                                    vertical: 7,
                                  ),
                                  decoration: BoxDecoration(
                                    color: Colors.white.withValues(alpha: 0.05),
                                    borderRadius: BorderRadius.circular(10),
                                    border: Border.all(
                                      color: Colors.white.withValues(
                                        alpha: 0.12,
                                      ),
                                    ),
                                  ),
                                  child: Text(
                                    status.displayLabel,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: OledTokens.microLabel.copyWith(
                                      color: Colors.white.withValues(
                                        alpha: 0.85,
                                      ),
                                      fontWeight: FontWeight.w600,
                                      letterSpacing: 0.4,
                                      fontFeatures: const [
                                        FontFeature.tabularFigures(),
                                      ],
                                    ),
                                  ),
                                ),
                              ),
                            );
                          },
                        )
                      : null,
                ),
                const SizedBox(height: 10),
                _ModeCard(
                  key: const Key('transition_mode_osmosis'),
                  icon: Icons.auto_awesome_rounded,
                  title: TransitionMode.osmosis.title,
                  subtitle: TransitionMode.osmosis.subtitle,
                  selected: prefs.mode == TransitionMode.osmosis,
                  onTap: () {
                    HapticFeedback.selectionClick();
                    unawaited(controller.setMode(TransitionMode.osmosis));
                  },
                ),
                const SizedBox(height: 10),
                _ModeCard(
                  key: const Key('transition_mode_timed'),
                  icon: Icons.tune_rounded,
                  title: TransitionMode.timed.title,
                  subtitle: TransitionMode.timed.subtitle,
                  selected: prefs.mode == TransitionMode.timed,
                  onTap: () {
                    HapticFeedback.selectionClick();
                    unawaited(controller.setMode(TransitionMode.timed));
                  },
                  extra: prefs.mode == TransitionMode.timed
                      ? Padding(
                          padding: const EdgeInsets.only(top: 12),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Wrap(
                                spacing: 8,
                                runSpacing: 8,
                                children: [
                                  for (final sec in _presets)
                                    _DurationChip(
                                      key: Key('crossfade_preset_${sec}s'),
                                      label: '${sec}s',
                                      selected:
                                          !_showCustomSlider &&
                                          prefs.clampedTimedSeconds == sec,
                                      onTap: () {
                                        HapticFeedback.selectionClick();
                                        setState(() => _showCustomSlider = false);
                                        unawaited(controller.setTimedSeconds(sec));
                                      },
                                    ),
                                  _DurationChip(
                                    key: const Key('crossfade_preset_custom'),
                                    label: 'Custom',
                                    selected: _showCustomSlider ||
                                        !_presets.contains(
                                          prefs.clampedTimedSeconds,
                                        ),
                                    onTap: () {
                                      HapticFeedback.selectionClick();
                                      setState(() => _showCustomSlider = true);
                                    },
                                  ),
                                ],
                              ),
                              if (_showCustomSlider ||
                                  !_presets.contains(prefs.clampedTimedSeconds)) ...[
                                const SizedBox(height: 10),
                                Row(
                                  children: [
                                    Text(
                                      'Overlap',
                                      style: OledTokens.microLabel.copyWith(
                                        color: OledTokens.textSecondary,
                                      ),
                                    ),
                                    const Spacer(),
                                    Text(
                                      '${prefs.clampedTimedSeconds}s',
                                      style: OledTokens.trackTitle.copyWith(
                                        fontFeatures: const [
                                          FontFeature.tabularFigures(),
                                        ],
                                      ),
                                    ),
                                  ],
                                ),
                                SliderTheme(
                                  data: SliderTheme.of(context).copyWith(
                                    activeTrackColor: Colors.white,
                                    inactiveTrackColor:
                                        Colors.white.withValues(alpha: 0.16),
                                    thumbColor: Colors.white,
                                  ),
                                  child: Slider(
                                    key: const Key('crossfade_custom_slider'),
                                    min: 1,
                                    max: 15,
                                    divisions: 14,
                                    value: prefs.clampedTimedSeconds.toDouble(),
                                    onChanged: (v) => unawaited(
                                      controller.setTimedSeconds(v.round()),
                                    ),
                                  ),
                                ),
                              ],
                            ],
                          ),
                        )
                      : null,
                ),
                const SizedBox(height: 10),
                _ModeCard(
                  key: const Key('transition_mode_off'),
                  icon: Icons.skip_next_rounded,
                  title: TransitionMode.off.title,
                  subtitle: TransitionMode.off.subtitle,
                  selected: prefs.mode == TransitionMode.off,
                  onTap: () {
                    HapticFeedback.selectionClick();
                    unawaited(controller.setMode(TransitionMode.off));
                  },
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _TransitionPillBar extends StatelessWidget {
  const _TransitionPillBar({
    required this.selected,
    required this.onSelected,
  });

  final TransitionMode selected;
  final ValueChanged<TransitionMode> onSelected;

  @override
  Widget build(BuildContext context) {
    return Wrap(
      key: const Key('transition_mode_pill_bar'),
      spacing: 6,
      runSpacing: 6,
      children: [
        for (final mode in TransitionMode.values)
          _DurationChip(
            key: Key('transition_pill_${mode.name}'),
            label: mode.shortLabel,
            selected: selected == mode,
            onTap: () => onSelected(mode),
          ),
      ],
    );
  }
}

class _ModeCard extends StatelessWidget {
  const _ModeCard({
    super.key,
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.selected,
    required this.onTap,
    this.extra,
  });

  final IconData icon;
  final String title;
  final String subtitle;
  final bool selected;
  final VoidCallback onTap;
  final Widget? extra;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: selected
          ? Colors.white.withValues(alpha: 0.08)
          : OledTokens.oledBlack.withValues(alpha: 0.55),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(
          color: selected
              ? Colors.white.withValues(alpha: 0.42)
              : Colors.white.withValues(alpha: 0.10),
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(
                    icon,
                    size: 20,
                    color: selected ? Colors.white : OledTokens.textSecondary,
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      title,
                      style: OledTokens.trackTitle.copyWith(
                        color: Colors.white,
                      ),
                    ),
                  ),
                  Icon(
                    selected
                        ? Icons.check_circle_rounded
                        : Icons.radio_button_unchecked_rounded,
                    size: 20,
                    color: selected ? Colors.white : OledTokens.textMuted,
                  ),
                ],
              ),
              const SizedBox(height: 5),
              Text(
                subtitle,
                style: OledTokens.microLabel.copyWith(
                  color: OledTokens.textSecondary,
                  height: 1.35,
                ),
              ),
              ?extra,
            ],
          ),
        ),
      ),
    );
  }
}

class _DurationChip extends StatelessWidget {
  const _DurationChip({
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
      color: selected ? Colors.white : Colors.white.withValues(alpha: 0.07),
      borderRadius: BorderRadius.circular(OledTokens.radiusPill),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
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
