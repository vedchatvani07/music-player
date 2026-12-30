import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../audio/audio_providers.dart';
import '../../core/theme/oled_tokens.dart';
import '../../data/services/discovery_language_guard.dart';
import '../../data/services/discovery_paradise_service.dart';
import '../../theme/oled_theme.dart';
import '../../widgets/melo_shell.dart';
import '../../widgets/track_artwork.dart';
import '../../widgets/track_options_sheet.dart';
import 'unheard_tuner_bar.dart';

/// Live, reactive monochrome OLED **Unheard Discovery** hub on Home.
///
/// Updates immediately outside whenever the user taps a Language or Vibe pill
/// or applies new dials in [UnheardTunerSheet] — no frozen 7-day lock!
class UnheardDiscoverySection extends ConsumerWidget {
  const UnheardDiscoverySection({super.key});

  static const List<({String id, String label, DiscoveryEra era, String? mood, bool weekly})>
  _quickVibeChips = [
    (id: 'instant', label: 'Instant Mix', era: DiscoveryEra.any, mood: null, weekly: false),
    (id: 'fresh', label: 'Fresh <90d', era: DiscoveryEra.freshDrops, mood: null, weekly: false),
    (id: 'deep', label: 'Deep Cuts', era: DiscoveryEra.deepCuts, mood: null, weekly: false),
    (id: 'late_night', label: 'Late Night', era: DiscoveryEra.any, mood: 'Late Night', weekly: false),
    (id: 'indie', label: 'Indie', era: DiscoveryEra.any, mood: 'Indie', weekly: false),
    (id: 'dhh', label: 'DHH', era: DiscoveryEra.any, mood: 'DHH', weekly: false),
    (id: 'drive', label: 'Drive', era: DiscoveryEra.any, mood: 'Drive', weekly: false),
    (id: 'weekly', label: 'Weekly', era: DiscoveryEra.any, mood: null, weekly: true),
  ];

  String _subtitleFor(UnheardTunerQuery q, bool weeklyMode) {
    if (weeklyMode) {
      final lang = q.language == DiscoveryLanguage.any ? '' : ' · ${q.language.label}';
      return 'Weekly crate$lang';
    }
    if (q.seedArtists.isNotEmpty) {
      final prefix = q.artistScope == UnheardArtistScope.selectedArtists
          ? 'Unheard by'
          : 'Similar to';
      final shown = q.seedArtists.take(2).join(', ');
      final extra = q.seedArtists.length > 2 ? ' +${q.seedArtists.length - 2}' : '';
      return '$prefix $shown$extra';
    }
    final parts = <String>[];
    if (q.language != DiscoveryLanguage.any) parts.add(q.language.label);
    if (q.moods.isNotEmpty) parts.add(q.moods.first);
    if (parts.isEmpty) {
      return q.era == DiscoveryEra.deepCuts
          ? 'Deep unheard cuts · Instant'
          : 'Never played · Instant';
    }
    return 'Instant unheard picks · ${parts.join(' + ')}';
  }

  void _openInDig(
    BuildContext context,
    WidgetRef ref,
    List<DiscoveryTrackCandidate> candidates,
  ) {
    HapticFeedback.selectionClick();
    ref.read(digSeedCandidatesProvider.notifier).state =
        candidates.isEmpty ? null : candidates;
    ref.read(activeShellBranchIndexProvider.notifier).state = 1;
    context.go('/dig');
  }

  void _playAll(
    WidgetRef ref,
    List<DiscoveryTrackCandidate> items, {
    bool shuffle = false,
  }) {
    if (items.isEmpty) return;
    HapticFeedback.selectionClick();
    final tracks = items.map((e) => e.track).toList();
    if (shuffle && tracks.length > 1) {
      tracks.shuffle(math.Random());
    }
    unawaited(
      ref
          .read(audioHandlerProvider)
          .playQueueFromSource(
            tracks,
            initialIndex: 0,
            playSource: 'unheard_discovery',
          ),
    );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final query = ref.watch(unheardTunerQueryProvider);
    final weeklyMode = ref.watch(unheardWeeklyModeProvider);
    final resultsAsync = ref.watch(unheardHomeResultsProvider);
    final items = resultsAsync.valueOrNull ?? const <DiscoveryTrackCandidate>[];
    final isLoading = resultsAsync.isLoading;

    final previewItems = items.take(5).toList(growable: false);

    return Container(
      key: const Key('home_unheard_discovery_section'),
      margin: const EdgeInsets.symmetric(horizontal: 16),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: OledTokens.obsidianSurface,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: OledTheme.hairlineColor),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Header Row
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      'Unheard Discovery',
                      style: OledTokens.sectionHeader,
                    ),
                    const SizedBox(height: 2),
                    Text(
                      _subtitleFor(query, weeklyMode),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: OledTokens.microLabel,
                    ),
                  ],
                ),
              ),
              Material(
                color: Colors.white,
                shape: const StadiumBorder(),
                clipBehavior: Clip.antiAlias,
                child: InkWell(
                  key: const Key('unheard_open_dig_pill'),
                  onTap: () => _openInDig(context, ref, items),
                  child: const Padding(
                    padding: EdgeInsets.symmetric(horizontal: 11, vertical: 6),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.explore_rounded,
                          size: 14,
                          color: OledTokens.oledBlack,
                        ),
                        SizedBox(width: 4),
                        Text(
                          'Dig',
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w700,
                            color: OledTokens.oledBlack,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 2),
              IconButton(
                key: const Key('unheard_filters_button'),
                visualDensity: VisualDensity.compact,
                tooltip: 'Filters',
                icon: const Icon(
                  Icons.tune_rounded,
                  size: 19,
                  color: OledTokens.textSecondary,
                ),
                onPressed: () {
                  HapticFeedback.selectionClick();
                  unawaited(
                    showUnheardTunerSheet(
                      context,
                      initialLanguage: query.language,
                      initialEra: query.era,
                      initialArtistScope: query.artistScope,
                      initialMoods: query.moods,
                      initialSeedArtists: query.seedArtists,
                    ),
                  );
                },
              ),
              IconButton(
                key: const Key('unheard_refresh_button'),
                visualDensity: VisualDensity.compact,
                tooltip: 'Refresh',
                icon: isLoading
                    ? const SizedBox(
                        width: 15,
                        height: 15,
                        child: CircularProgressIndicator(
                          strokeWidth: 1.8,
                          color: Colors.white,
                        ),
                      )
                    : const Icon(
                        Icons.refresh_rounded,
                        size: 19,
                        color: OledTokens.textSecondary,
                      ),
                onPressed: isLoading
                    ? null
                    : () {
                        HapticFeedback.selectionClick();
                        ref.read(unheardRefreshNonceProvider.notifier).state++;
                      },
              ),
            ],
          ),
          const SizedBox(height: 10),

          // Row 1 — Live Language Filter Pills
          SizedBox(
            height: 30,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              itemCount: DiscoveryLanguage.values.length,
              separatorBuilder: (_, _) => const SizedBox(width: 6),
              itemBuilder: (context, index) {
                final lang = DiscoveryLanguage.values[index];
                final selected = query.language == lang;
                return _MonoPill(
                  label: lang.label,
                  selected: selected,
                  onTap: () {
                    HapticFeedback.selectionClick();
                    ref.read(unheardTunerQueryProvider.notifier).state =
                        query.copyWith(language: lang);
                  },
                );
              },
            ),
          ),
          const SizedBox(height: 8),

          // Row 2 — Live Quick Vibe / Era Pills
          SizedBox(
            height: 28,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              itemCount: _quickVibeChips.length,
              separatorBuilder: (_, _) => const SizedBox(width: 6),
              itemBuilder: (context, index) {
                final chip = _quickVibeChips[index];
                final selected = chip.weekly
                    ? weeklyMode
                    : (!weeklyMode &&
                          ((chip.mood != null &&
                                  query.moods.contains(chip.mood)) ||
                              (chip.mood == null &&
                                  chip.id == 'instant' &&
                                  query.moods.isEmpty &&
                                  query.era == DiscoveryEra.any) ||
                              (chip.mood == null &&
                                  chip.id != 'instant' &&
                                  query.era == chip.era &&
                                  query.moods.isEmpty)));
                return _MonoPill(
                  label: chip.label,
                  selected: selected,
                  compact: true,
                  onTap: () {
                    HapticFeedback.selectionClick();
                    if (chip.weekly) {
                      ref.read(unheardWeeklyModeProvider.notifier).state = true;
                      return;
                    }
                    ref.read(unheardWeeklyModeProvider.notifier).state = false;
                    ref.read(unheardTunerQueryProvider.notifier).state =
                        query.copyWith(
                          era: chip.era,
                          moods: chip.mood == null
                              ? const <String>[]
                              : <String>[chip.mood!],
                        );
                  },
                );
              },
            ),
          ),
          const SizedBox(height: 12),

          // Action Row
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              FilledButton.icon(
                onPressed: items.isEmpty ? null : () => _playAll(ref, items),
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
                onPressed: items.isEmpty
                    ? null
                    : () => _playAll(ref, items, shuffle: true),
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
                key: const Key('unheard_open_in_dig_button'),
                onPressed: () => _openInDig(context, ref, items),
                style: OutlinedButton.styleFrom(
                  foregroundColor: Colors.white,
                  side: BorderSide(color: OledTheme.hairlineColor),
                  visualDensity: VisualDensity.compact,
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(OledTokens.radiusPill),
                  ),
                ),
                icon: const Icon(Icons.swipe_vertical_rounded, size: 15),
                label: const Text(
                  'Open in Dig',
                  style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),

          // Live Preview Rows (5 visible)
          if (isLoading && previewItems.isEmpty)
            const _UnheardShimmerRows()
          else if (previewItems.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 10),
              child: Text(
                'No unheard picks matched those filters yet. Try switching Language or tapping Refresh.',
                style: OledTokens.microLabel.copyWith(
                  color: OledTokens.textSecondary,
                ),
              ),
            )
          else
            Column(
              children: [
                for (var i = 0; i < previewItems.length; i++)
                  _UnheardPreviewRow(
                    candidate: previewItems[i],
                    onTap: () {
                      final queue = items.map((e) => e.track).toList();
                      unawaited(
                        ref
                            .read(audioHandlerProvider)
                            .playQueueFromSource(
                              queue,
                              initialIndex: i,
                              playSource: 'unheard_discovery',
                            ),
                      );
                    },
                    onWrongLanguage: () async {
                      final target = previewItems[i];
                      HapticFeedback.lightImpact();
                      await ref
                          .read(discoveryDaoProvider)
                          .dismissTrack(target.track, reason: 'wrong_language');
                      ref.read(unheardRefreshNonceProvider.notifier).state++;
                      if (context.mounted) {
                        showMeloNotice(
                          ScaffoldMessenger.maybeOf(context),
                          'Hidden from Discovery',
                        );
                      }
                    },
                    onMore: () => unawaited(
                      showTrackOptionsSheet(context, ref, previewItems[i].track),
                    ),
                  ),
              ],
            ),
        ],
      ),
    );
  }
}

class _MonoPill extends StatelessWidget {
  const _MonoPill({
    required this.label,
    required this.selected,
    required this.onTap,
    this.compact = false,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 140),
        padding: EdgeInsets.symmetric(
          horizontal: compact ? 10 : 11,
          vertical: compact ? 4 : 5,
        ),
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: selected ? Colors.white : OledTokens.oledBlack,
          borderRadius: BorderRadius.circular(OledTokens.radiusPill),
          border: Border.all(
            color: selected ? Colors.white : OledTheme.hairlineColor,
          ),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: compact ? 11 : 11.5,
            fontWeight: FontWeight.w600,
            color: selected ? OledTokens.oledBlack : OledTokens.textSecondary,
          ),
        ),
      ),
    );
  }
}

class _UnheardPreviewRow extends StatelessWidget {
  const _UnheardPreviewRow({
    required this.candidate,
    required this.onTap,
    required this.onWrongLanguage,
    required this.onMore,
  });

  final DiscoveryTrackCandidate candidate;
  final VoidCallback onTap;
  final VoidCallback onWrongLanguage;
  final VoidCallback onMore;

  @override
  Widget build(BuildContext context) {
    final t = candidate.track;
    return InkWell(
      borderRadius: BorderRadius.circular(10),
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 5),
        child: Row(
          children: [
            TrackArtwork(
              trackId: t.id,
              title: t.title,
              artist: t.artist,
              artworkUrl: t.artworkUrl,
              size: 44,
              radius: 9,
              memCacheWidth: 140,
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    t.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: OledTokens.trackTitle.copyWith(fontSize: 13.5),
                  ),
                  Text(
                    '${t.artist} · ${candidate.reasonTag}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: OledTokens.microLabel,
                  ),
                ],
              ),
            ),
            PopupMenuButton<String>(
              color: OledTokens.obsidianElevated,
              padding: EdgeInsets.zero,
              icon: const Icon(
                Icons.more_vert_rounded,
                size: 18,
                color: OledTokens.textMuted,
              ),
              onSelected: (value) {
                if (value == 'wrong_lang') {
                  onWrongLanguage();
                } else if (value == 'options') {
                  onMore();
                }
              },
              itemBuilder: (_) => const [
                PopupMenuItem(
                  value: 'wrong_lang',
                  child: Text(
                    'Wrong Language / Hide',
                    style: OledTokens.trackTitle,
                  ),
                ),
                PopupMenuItem(
                  value: 'options',
                  child: Text('More options', style: OledTokens.trackTitle),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _UnheardShimmerRows extends StatefulWidget {
  const _UnheardShimmerRows();

  @override
  State<_UnheardShimmerRows> createState() => _UnheardShimmerRowsState();
}

class _UnheardShimmerRowsState extends State<_UnheardShimmerRows>
    with SingleTickerProviderStateMixin {
  late final AnimationController _pulse = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 950),
  )..repeat(reverse: true);

  @override
  void dispose() {
    _pulse.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _pulse,
      builder: (_, _) {
        final alpha = 0.05 + (_pulse.value * 0.06);
        final fill = Colors.white.withValues(alpha: alpha);
        return Column(
          children: [
            for (var i = 0; i < 4; i++)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 5),
                child: Row(
                  children: [
                    Container(
                      width: 44,
                      height: 44,
                      decoration: BoxDecoration(
                        color: fill,
                        borderRadius: BorderRadius.circular(9),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Container(
                            height: 11,
                            width: 150,
                            decoration: BoxDecoration(
                              color: fill,
                              borderRadius: BorderRadius.circular(4),
                            ),
                          ),
                          const SizedBox(height: 6),
                          Container(
                            height: 9,
                            width: 210,
                            decoration: BoxDecoration(
                              color: fill,
                              borderRadius: BorderRadius.circular(4),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
          ],
        );
      },
    );
  }
}
