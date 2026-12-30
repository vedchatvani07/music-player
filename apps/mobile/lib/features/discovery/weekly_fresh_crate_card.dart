import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../audio/audio_providers.dart';
import '../../core/theme/oled_tokens.dart';
import '../../data/services/discovery_language_guard.dart';
import '../../data/services/discovery_paradise_service.dart';
import '../../theme/oled_theme.dart';
import '../../widgets/track_artwork.dart';
import 'crate_digging_sheet.dart';
import 'unheard_tuner_bar.dart';

/// Monochrome OLED **Weekly Fresh Crate** card cached locally in SQLite for
/// 7 days with transparent reason tags, Play All / Shuffle / Crate Digging.
class WeeklyFreshCrateCard extends ConsumerStatefulWidget {
  const WeeklyFreshCrateCard({super.key});

  @override
  ConsumerState<WeeklyFreshCrateCard> createState() =>
      _WeeklyFreshCrateCardState();
}

class _WeeklyFreshCrateCardState extends ConsumerState<WeeklyFreshCrateCard> {
  List<DiscoveryTrackCandidate> _items = const <DiscoveryTrackCandidate>[];
  bool _loading = false;
  bool _loadedOnce = false;

  @override
  void initState() {
    super.initState();
    unawaited(_load(forceRefresh: false));
  }

  Future<void> _load({required bool forceRefresh}) async {
    if (_loading) return;
    setState(() => _loading = true);
    try {
      final result = await ref
          .read(discoveryParadiseServiceProvider)
          .getOrRefreshWeeklyFreshCrate(
            language: DiscoveryLanguage.any,
            forceRefresh: forceRefresh,
          );
      if (!mounted) return;
      setState(() {
        _items = result;
        _loadedOnce = true;
      });
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  void _playAll({bool shuffle = false}) {
    if (_items.isEmpty) return;
    HapticFeedback.selectionClick();
    final tracks = _items.map((e) => e.track).toList();
    if (shuffle && tracks.length > 1) {
      tracks.shuffle(math.Random());
    }
    unawaited(
      ref
          .read(audioHandlerProvider)
          .playQueueFromSource(
            tracks,
            initialIndex: 0,
            playSource: 'weekly_fresh_crate',
          ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.symmetric(horizontal: 16),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: OledTokens.obsidianSurface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: OledTheme.hairlineColor),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('Weekly Fresh Crate', style: OledTokens.sectionHeader),
                    SizedBox(height: 2),
                    Text(
                      '25 unheard picks · Refreshes every 7 days',
                      style: OledTokens.microLabel,
                    ),
                  ],
                ),
              ),
              IconButton(
                visualDensity: VisualDensity.compact,
                tooltip: 'Refresh crate',
                icon: _loading
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: Colors.white,
                        ),
                      )
                    : const Icon(
                        Icons.refresh_rounded,
                        size: 20,
                        color: OledTokens.textSecondary,
                      ),
                onPressed: _loading
                    ? null
                    : () => unawaited(_load(forceRefresh: true)),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              FilledButton.icon(
                onPressed: _items.isEmpty ? null : () => _playAll(),
                style: FilledButton.styleFrom(
                  backgroundColor: Colors.white,
                  foregroundColor: OledTokens.oledBlack,
                  visualDensity: VisualDensity.compact,
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(OledTokens.radiusPill),
                  ),
                ),
                icon: const Icon(Icons.play_arrow_rounded, size: 17),
                label: const Text(
                  'Play All',
                  style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700),
                ),
              ),
              OutlinedButton.icon(
                onPressed: _items.isEmpty ? null : () => _playAll(shuffle: true),
                style: OutlinedButton.styleFrom(
                  foregroundColor: Colors.white,
                  side: BorderSide(color: OledTheme.hairlineColor),
                  visualDensity: VisualDensity.compact,
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(OledTokens.radiusPill),
                  ),
                ),
                icon: const Icon(Icons.shuffle_rounded, size: 15),
                label: const Text(
                  'Shuffle',
                  style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
                ),
              ),
              OutlinedButton.icon(
                onPressed: () => unawaited(showUnheardTunerSheet(context)),
                style: OutlinedButton.styleFrom(
                  foregroundColor: Colors.white,
                  side: BorderSide(color: OledTheme.hairlineColor),
                  visualDensity: VisualDensity.compact,
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(OledTokens.radiusPill),
                  ),
                ),
                icon: const Icon(Icons.tune_rounded, size: 15),
                label: const Text(
                  'Tuner',
                  style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
                ),
              ),
              OutlinedButton.icon(
                onPressed: () => unawaited(
                  showCrateDiggingSheet(
                    context,
                    candidates: _items.isEmpty ? null : _items,
                  ),
                ),
                style: OutlinedButton.styleFrom(
                  foregroundColor: Colors.white,
                  side: BorderSide(color: OledTheme.hairlineColor),
                  visualDensity: VisualDensity.compact,
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(OledTokens.radiusPill),
                  ),
                ),
                icon: const Icon(Icons.swipe_rounded, size: 15),
                label: const Text(
                  'Crate Dig',
                  style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
                ),
              ),
            ],
          ),
          if (_items.isNotEmpty) ...[
            const SizedBox(height: 12),
            for (var i = 0; i < math.min(4, _items.length); i++)
              InkWell(
                onTap: () {
                  final tracks = _items.map((e) => e.track).toList();
                  unawaited(
                    ref
                        .read(audioHandlerProvider)
                        .playQueueFromSource(
                          tracks,
                          initialIndex: i,
                          playSource: 'weekly_fresh_crate',
                        ),
                  );
                },
                borderRadius: BorderRadius.circular(10),
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 5),
                  child: Row(
                    children: [
                      TrackArtwork(
                        trackId: _items[i].track.id,
                        title: _items[i].track.title,
                        artist: _items[i].track.artist,
                        artworkUrl: _items[i].track.artworkUrl,
                        size: 40,
                        radius: 8,
                        memCacheWidth: 120,
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              _items[i].track.title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: OledTokens.trackTitle.copyWith(fontSize: 13),
                            ),
                            Text(
                              '${_items[i].track.artist} · ${_items[i].reasonTag}',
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
          ] else if (_loadedOnce && !_loading) ...[
            const SizedBox(height: 8),
            const Text(
              'Tap Tuner or Refresh when online to build your next 25 unheard picks.',
              style: OledTokens.microLabel,
            ),
          ],
        ],
      ),
    );
  }
}
