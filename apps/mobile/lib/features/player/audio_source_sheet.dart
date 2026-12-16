import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../audio/audio_providers.dart';
import '../../core/audio/audio_source_preference.dart';
import '../../core/theme/oled_tokens.dart';
import '../../core/widgets/smoked_glass_container.dart';
import '../../data/models/download_item.dart';
import '../../data/models/track.dart';
import '../../theme/oled_theme.dart';

/// Opens the consumer-friendly Audio Source switcher for [track], letting the
/// listener swap seamlessly between Offline File, Auto, YouTube Music, JioSaavn,
/// and an optional Custom Source while preserving exact playback timestamp.
Future<void> showAudioSourceSheet(BuildContext context, Track track) {
  return showModalBottomSheet<void>(
    context: context,
    useRootNavigator: true,
    backgroundColor: Colors.transparent,
    barrierColor: Colors.black.withValues(alpha: 0.52),
    isScrollControlled: true,
    builder: (_) => AudioSourceSheet(track: track),
  );
}

class AudioSourceSheet extends ConsumerStatefulWidget {
  const AudioSourceSheet({super.key, required this.track});

  final Track track;

  @override
  ConsumerState<AudioSourceSheet> createState() => _AudioSourceSheetState();
}

class _AudioSourceSheetState extends ConsumerState<AudioSourceSheet> {
  String? _switchingId;
  bool _hasCustomSource = false;

  @override
  void initState() {
    super.initState();
    unawaited(_loadCustomFlag());
  }

  Future<void> _loadCustomFlag() async {
    try {
      final hasCustom = await ref
          .read(settingsDaoProvider)
          .hasConfiguredCustomSource();
      if (mounted) {
        setState(() => _hasCustomSource = hasCustom);
      }
    } catch (_) {}
  }

  Future<void> _selectSource(AudioSourcePreference source) async {
    if (_switchingId != null) return;
    HapticFeedback.selectionClick();
    setState(() => _switchingId = source.storageId);
    try {
      await ref.read(audioHandlerProvider).switchAudioSource(source);
      if (mounted) {
        Navigator.of(context).pop();
      }
    } finally {
      if (mounted) {
        setState(() => _switchingId = null);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final resolvedStream =
        ref.watch(currentResolvedStreamProvider).valueOrNull;
    final downloads =
        ref.watch(downloadsListProvider).valueOrNull ?? const <DownloadItem>[];
    final hasOfflineDownload = downloads.any(
      (d) =>
          d.trackId == widget.track.id &&
          d.status == DownloadStatus.completed,
    );
    final isOfflineActive =
        resolvedStream != null &&
        (resolvedStream.resolvedFromTier == 'tier2_download' ||
            resolvedStream.isLocal);
    final activeSource = resolvedStream?.source.toLowerCase() ?? '';

    final options = <AudioSourcePreference>[
      AudioSourcePreference.auto,
      AudioSourcePreference.youtubeMusic,
      AudioSourcePreference.jiosaavn,
      if (_hasCustomSource) AudioSourcePreference.custom,
    ];

    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
      child: SmokedGlassContainer(
        borderRadius: BorderRadius.circular(24),
        tintColor: const Color(0xF2101014),
        padding: EdgeInsets.zero,
        child: SafeArea(
          top: false,
          child: Material(
            type: MaterialType.transparency,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(18, 12, 12, 8),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Center(
                        child: Container(
                          width: 36,
                          height: 4,
                          margin: const EdgeInsets.only(bottom: 12),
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
                              'Audio Source',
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
                      const Text(
                        'Switch seamlessly without losing your place',
                        style: OledTokens.microLabel,
                      ),
                    ],
                  ),
                ),
                Divider(height: 1, color: OledTheme.hairlineColor),
                if (hasOfflineDownload || widget.track.source == 'local')
                  _SourceRow(
                    key: const Key('audio_source_option_offline'),
                    icon: Icons.offline_pin_rounded,
                    title: 'Offline File',
                    subtitle: 'Saved directly on your device',
                    selected: isOfflineActive,
                    busy: _switchingId == 'offline',
                    onTap: () => unawaited(
                      _selectSource(AudioSourcePreference.auto),
                    ),
                  ),
                for (final option in options)
                  _SourceRow(
                    key: Key('audio_source_option_${option.storageId}'),
                    icon: switch (option) {
                      AudioSourcePreference.auto => Icons.auto_awesome_rounded,
                      AudioSourcePreference.youtubeMusic =>
                        Icons.play_circle_outline_rounded,
                      AudioSourcePreference.jiosaavn => Icons.album_outlined,
                      AudioSourcePreference.custom => Icons.tune_rounded,
                    },
                    title: option.label,
                    subtitle: option.description,
                    selected:
                        !isOfflineActive &&
                        ((option == AudioSourcePreference.youtubeMusic &&
                                activeSource == 'youtube') ||
                            (option == AudioSourcePreference.jiosaavn &&
                                activeSource == 'jiosaavn') ||
                            (option == AudioSourcePreference.custom &&
                                (activeSource == 'addon' ||
                                    activeSource == 'lossless_addon'))),
                    busy: _switchingId == option.storageId,
                    onTap: () => unawaited(_selectSource(option)),
                  ),
                const SizedBox(height: 8),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _SourceRow extends StatelessWidget {
  const _SourceRow({
    super.key,
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.selected,
    required this.busy,
    required this.onTap,
  });

  final IconData icon;
  final String title;
  final String subtitle;
  final bool selected;
  final bool busy;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return ListTile(
      onTap: busy ? null : onTap,
      leading: Icon(
        icon,
        color: selected ? Colors.white : OledTokens.textSecondary,
      ),
      title: Text(
        title,
        style: OledTokens.trackTitle.copyWith(
          fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
        ),
      ),
      subtitle: Text(subtitle, style: OledTokens.microLabel),
      trailing: busy
          ? const SizedBox(
              width: 18,
              height: 18,
              child: CircularProgressIndicator(
                strokeWidth: 2,
                color: Colors.white,
              ),
            )
          : (selected
                ? const Icon(Icons.check_rounded, color: Colors.white, size: 20)
                : null),
    );
  }
}
