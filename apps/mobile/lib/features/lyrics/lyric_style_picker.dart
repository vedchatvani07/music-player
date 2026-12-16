import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../audio/audio_providers.dart';
import '../../core/theme/oled_tokens.dart';
import '../../core/widgets/smoked_glass_container.dart';
import 'lyric_style_id.dart';
import 'styles/lyric_styles_registry.dart';

/// Opens the 13-style visual Lyric Style Picker sheet with Auto-Variety,
/// Fixed Style, and Per-Song Drift Pinning controls.
Future<void> showLyricStylePicker(BuildContext context) {
  return showModalBottomSheet<void>(
    context: context,
    useRootNavigator: true,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    barrierColor: Colors.black.withValues(alpha: 0.48),
    builder: (_) => const LyricStylePickerSheet(),
  );
}

class LyricStylePickerSheet extends ConsumerWidget {
  const LyricStylePickerSheet({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final track = ref.watch(currentTrackProvider.select((v) => v.valueOrNull));
    final prefs = ref.watch(lyricStyleControllerProvider);
    final controller = ref.read(lyricStyleControllerProvider.notifier);

    final effectiveStyle = controller.resolveStyleForTrack(track);
    final isPinned =
        track != null && prefs.pinnedStyles.containsKey(track.id);
    final maxH = MediaQuery.sizeOf(context).height * 0.78;
    final crossAxisCount = MediaQuery.sizeOf(context).width >= 600 ? 4 : 2;

    return Padding(
      padding: const EdgeInsets.fromLTRB(10, 0, 10, 10),
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: maxH),
        child: SmokedGlassContainer(
          borderRadius: BorderRadius.circular(24),
          tintColor: const Color(0xEB111113),
          padding: EdgeInsets.zero,
          child: SafeArea(
            top: false,
            child: Material(
              type: MaterialType.transparency,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 12, 16, 10),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Center(
                          child: Container(
                            width: 36,
                            height: 4,
                            margin: const EdgeInsets.only(bottom: 12),
                            decoration: BoxDecoration(
                              color: Colors.white.withValues(alpha: 0.16),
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
                                'Pick how the lyrics look',
                                style: OledTokens.sectionHeader,
                              ),
                            ),
                            IconButton(
                              onPressed: () => Navigator.of(context).pop(),
                              icon: const Icon(
                                Icons.close_rounded,
                                color: Colors.white54,
                                size: 20,
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 8),
                        Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            _ModePill(
                              key: const Key('lyric_mode_auto'),
                              label: LyricSelectionMode.auto.label,
                              icon: Icons.auto_awesome_rounded,
                              selected:
                                  prefs.selectionMode == LyricSelectionMode.auto,
                              onTap: () {
                                HapticFeedback.selectionClick();
                                unawaited(
                                  controller.setSelectionMode(
                                    LyricSelectionMode.auto,
                                  ),
                                );
                              },
                            ),
                            _ModePill(
                              key: const Key('lyric_mode_fixed'),
                              label: LyricSelectionMode.fixed.label,
                              icon: Icons.lock_outline_rounded,
                              selected:
                                  prefs.selectionMode == LyricSelectionMode.fixed,
                              onTap: () {
                                HapticFeedback.selectionClick();
                                unawaited(
                                  controller.setSelectionMode(
                                    LyricSelectionMode.fixed,
                                  ),
                                );
                              },
                            ),
                            if (track != null)
                              _ModePill(
                                key: const Key('lyric_pin_song_button'),
                                label: isPinned
                                    ? 'Pinned to this song'
                                    : 'Pin to this song',
                                icon: isPinned
                                    ? Icons.push_pin_rounded
                                    : Icons.push_pin_outlined,
                                selected: isPinned,
                                onTap: () {
                                  HapticFeedback.selectionClick();
                                  if (isPinned) {
                                    unawaited(controller.unpinTrack(track.id));
                                  } else {
                                    unawaited(
                                      controller.pinStyleForTrack(
                                        track,
                                        effectiveStyle,
                                      ),
                                    );
                                  }
                                },
                              ),
                          ],
                        ),
                      ],
                    ),
                  ),
                  Divider(color: Colors.white.withValues(alpha: 0.08), height: 1),
                  Flexible(
                    child: GridView.builder(
                      padding: const EdgeInsets.fromLTRB(16, 12, 16, 18),
                      shrinkWrap: true,
                      physics: const BouncingScrollPhysics(),
                      gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                        crossAxisCount: crossAxisCount,
                        mainAxisSpacing: 10,
                        crossAxisSpacing: 10,
                        childAspectRatio: 1.55,
                      ),
                      itemCount: kAllLyricStyleDescriptors.length,
                      itemBuilder: (context, index) {
                        final desc = kAllLyricStyleDescriptors[index];
                        final isSelected =
                            prefs.selectionMode == LyricSelectionMode.fixed &&
                                    !isPinned
                                ? prefs.fixedStyle == desc.id
                                : effectiveStyle == desc.id;

                        return GestureDetector(
                          key: Key('lyric_style_card_${desc.id.storageId}'),
                          onTap: () {
                            HapticFeedback.selectionClick();
                            if (prefs.selectionMode == LyricSelectionMode.auto) {
                              if (track != null) {
                                unawaited(
                                  controller.pinStyleForTrack(track, desc.id),
                                );
                              } else {
                                unawaited(controller.setFixedStyle(desc.id));
                              }
                            } else {
                              if (isPinned) {
                                unawaited(controller.unpinTrack(track.id));
                              }
                              unawaited(controller.setFixedStyle(desc.id));
                            }
                          },
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Expanded(
                                child: AnimatedContainer(
                                  duration: const Duration(milliseconds: 160),
                                  decoration: BoxDecoration(
                                    gradient: desc.previewGradient,
                                    borderRadius: BorderRadius.circular(12),
                                    border: Border.all(
                                      color: isSelected
                                          ? Colors.white
                                          : Colors.white.withValues(alpha: 0.12),
                                      width: isSelected ? 1.8 : 0.8,
                                    ),
                                    boxShadow: isSelected
                                        ? [
                                            BoxShadow(
                                              color: Colors.white.withValues(
                                                alpha: 0.18,
                                              ),
                                              blurRadius: 12,
                                            ),
                                          ]
                                        : null,
                                  ),
                                  child: Center(child: desc.previewWidget),
                                ),
                              ),
                              const SizedBox(height: 5),
                              Row(
                                children: [
                                  Expanded(
                                    child: Text(
                                      desc.name,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        fontSize: 12,
                                        fontWeight: isSelected
                                            ? FontWeight.w700
                                            : FontWeight.w500,
                                        color: isSelected
                                            ? Colors.white
                                            : OledTokens.textSecondary,
                                      ),
                                    ),
                                  ),
                                  if (isSelected)
                                    Container(
                                      width: 6,
                                      height: 6,
                                      decoration: const BoxDecoration(
                                        color: Colors.white,
                                        shape: BoxShape.circle,
                                      ),
                                    ),
                                ],
                              ),
                            ],
                          ),
                        );
                      },
                    ),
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

class _ModePill extends StatelessWidget {
  const _ModePill({
    super.key,
    required this.label,
    required this.icon,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final IconData icon;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 160),
        padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 7),
        decoration: BoxDecoration(
          color: selected
              ? Colors.white
              : Colors.white.withValues(alpha: 0.07),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(
            color: selected ? Colors.white : OledTokens.hairlineBorder,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              icon,
              size: 14,
              color: selected ? OledTokens.oledBlack : OledTokens.textSecondary,
            ),
            const SizedBox(width: 6),
            Text(
              label,
              style: TextStyle(
                fontSize: 12,
                fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                color: selected ? OledTokens.oledBlack : Colors.white70,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
