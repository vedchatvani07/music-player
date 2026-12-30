import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';

import '../../audio/audio_providers.dart';
import '../../audio/solstice_engine.dart';
import '../../core/audio/osmosis_transition_engine.dart';
import '../../core/theme/oled_tokens.dart';
import '../../core/utils/formatters.dart';
import '../../data/services/listening_insights_service.dart';
import '../../theme/oled_theme.dart';

class ListeningInsightsScreen extends ConsumerStatefulWidget {
  const ListeningInsightsScreen({super.key});

  @override
  ConsumerState<ListeningInsightsScreen> createState() =>
      _ListeningInsightsScreenState();
}

class _ListeningInsightsScreenState
    extends ConsumerState<ListeningInsightsScreen> {
  InsightsTimeframe _timeframe = InsightsTimeframe.d30;
  Future<ListeningInsightsSnapshot>? _future;

  @override
  void initState() {
    super.initState();
    _reload();
  }

  void _reload() {
    final db = ref.read(appDatabaseProvider);
    _future = ListeningInsightsService(
      db,
    ).compute(timeframe: _timeframe);
  }

  void _selectTimeframe(InsightsTimeframe tf) {
    if (tf == _timeframe) return;
    HapticFeedback.selectionClick();
    setState(() {
      _timeframe = tf;
      _reload();
    });
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      key: const Key('listening_insights_screen'),
      backgroundColor: OledTokens.oledBlack,
      body: SafeArea(
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(8, 8, 16, 6),
              child: Row(
                children: [
                  IconButton(
                    key: const Key('insights_back_button'),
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
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Listening Insights',
                          style: OledTokens.displayTitle,
                        ),
                        Text(
                          'Local listening stats · stored only on this device',
                          style: OledTokens.microLabel,
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            Divider(color: OledTheme.hairlineColor, height: 1),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
              child: Row(
                children: InsightsTimeframe.values.map((tf) {
                  final selected = tf == _timeframe;
                  return Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: _NeutralPill(
                      key: Key('insights_tf_${tf.name}'),
                      label: tf.label,
                      selected: selected,
                      onTap: () => _selectTimeframe(tf),
                    ),
                  );
                }).toList(),
              ),
            ),
            Expanded(
              child: FutureBuilder<ListeningInsightsSnapshot>(
                future: _future,
                builder: (context, snap) {
                  if (snap.connectionState == ConnectionState.waiting) {
                    return const Center(
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: Colors.white,
                      ),
                    );
                  }
                  if (snap.hasError || snap.data == null) {
                    return const Center(
                      child: Text(
                        'Could not compute listening insights right now.',
                        style: OledTokens.trackSubtitle,
                      ),
                    );
                  }
                  return _InsightsBody(
                    snapshot: snap.data!,
                    onShare: (title, lines) => unawaited(
                      showInsightsShareCard(
                        context,
                        title: title,
                        lines: lines,
                        timeframeLabel: _timeframe.label,
                      ),
                    ),
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _NeutralPill extends StatelessWidget {
  const _NeutralPill({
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
    return TapRegion(
      onTapOutside: (_) {},
      child: GestureDetector(
        onTap: onTap,
        behavior: HitTestBehavior.opaque,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 7),
          decoration: BoxDecoration(
            color: selected
                ? const Color(0xFFF2F2F2)
                : Colors.white.withValues(alpha: 0.06),
            borderRadius: BorderRadius.circular(OledTokens.radiusPill),
            border: Border.all(
              color: selected
                  ? const Color(0xFFF2F2F2)
                  : Colors.white.withValues(alpha: 0.11),
            ),
          ),
          child: Text(
            label,
            style: TextStyle(
              fontSize: 12,
              fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
              color: selected
                  ? OledTokens.oledBlack
                  : Colors.white.withValues(alpha: 0.72),
              fontFeatures: [const FontFeature.tabularFigures()],
            ),
          ),
        ),
      ),
    );
  }
}

class _InsightsBody extends ConsumerWidget {
  const _InsightsBody({required this.snapshot, required this.onShare});

  final ListeningInsightsSnapshot snapshot;
  final void Function(String title, List<String> lines) onShare;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = snapshot;
    final hours = s.totalMs / 3600000.0;
    final tPrefs = ref.watch(transitionControllerProvider);
    final solsticeStatus = ref.watch(solsticeStatusProvider).valueOrNull;
    return ListView(
      physics: const BouncingScrollPhysics(),
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 40),
      children: [
        if (tPrefs.mode == TransitionMode.solstice) ...[
          Container(
            key: const Key('insights_solstice_status_card'),
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            decoration: _cardDecoration(),
            child: Row(
              children: [
                const Icon(
                  Icons.blur_on_rounded,
                  size: 16,
                  color: Colors.white70,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    (solsticeStatus ??
                            const SolsticeTransitionStatus.analyzing())
                        .displayLabel,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: OledTokens.microLabel.copyWith(
                      color: Colors.white.withValues(alpha: 0.85),
                      fontWeight: FontWeight.w600,
                      letterSpacing: 0.35,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),
        ],
        // Hero strip
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 16),
          decoration: _cardDecoration(),
          child: Row(
            children: [
              Expanded(
                child: _HeroMetric(
                  label: 'Total Hours',
                  value: hours >= 10
                      ? hours.toStringAsFixed(1)
                      : hours.toStringAsFixed(2),
                  keyValue: const Key('insights_hero_hours'),
                ),
              ),
              _verticalDivider(),
              Expanded(
                child: _HeroMetric(
                  label: 'Full Listens',
                  value: '${s.fullListenPct.round()}%',
                  keyValue: const Key('insights_hero_full_listens'),
                ),
              ),
              _verticalDivider(),
              Expanded(
                child: _HeroMetric(
                  label: 'Daily Streak',
                  value: '${s.dailyStreak}d',
                  keyValue: const Key('insights_hero_streak'),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 14),

        // 1. Taste Range
        _InsightCard(
          title: 'Taste Range',
          subtitle: 'How widely you spread your plays across different artists.',
          share: () => onShare('Taste Range', [
            '${s.tasteTier} · ${s.tasteRangeScore.round()}/100',
            '${s.uniqueArtists} different artists',
          ]),
          child: s.tasteUnlock.unlocked
              ? Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.end,
                      children: [
                        Text(
                          '${s.tasteRangeScore.round()}',
                          key: const Key('insights_taste_score'),
                          style: _bigNumber(),
                        ),
                        const SizedBox(width: 8),
                        Padding(
                          padding: const EdgeInsets.only(bottom: 6),
                          child: Text(
                            '/ 100 · ${s.tasteTier}',
                            style: OledTokens.trackSubtitle,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    Text(
                      '${s.uniqueArtists} different artists',
                      style: OledTokens.microLabel,
                    ),
                  ],
                )
              : _UnlockState(message: s.tasteUnlock.message),
        ),
        const SizedBox(height: 12),

        // 2. Inner Circle
        _InsightCard(
          title: 'Inner Circle',
          subtitle: 'How much of your listening goes to your core favorites.',
          share: () => onShare('Inner Circle', [
            s.paretoLabel,
            'Gini concentration ${(s.gini * 100).round()}%',
          ]),
          child: s.innerCircleUnlock.unlocked
              ? Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      s.paretoLabel,
                      key: const Key('insights_pareto_label'),
                      style: OledTokens.trackTitle,
                    ),
                    const SizedBox(height: 4),
                    Text(
                      'Gini concentration ${(s.gini * 100).round()}%',
                      style: OledTokens.microLabel,
                    ),
                    const SizedBox(height: 12),
                    RepaintBoundary(
                      child: SizedBox(
                        height: 120,
                        width: double.infinity,
                        child: CustomPaint(
                          key: const Key('insights_lorenz_curve'),
                          painter: _LorenzPainter(s.lorenzPoints),
                        ),
                      ),
                    ),
                  ],
                )
              : _UnlockState(message: s.innerCircleUnlock.message),
        ),
        const SizedBox(height: 12),

        // 3. Full Listens
        _InsightCard(
          title: 'Full Listens',
          subtitle: 'How often you finish songs and where you skip.',
          share: () => onShare('Full Listens', [
            '${s.weightedCompletionPct.round()}% average completion',
            s.medianSkipMs == null
                ? 'No skips in this window'
                : 'Median skip at ${MeloFormatters.formatDurationMs(s.medianSkipMs!)}',
          ]),
          child: s.fullListensUnlock.unlocked
              ? Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '${s.weightedCompletionPct.round()}% average completion',
                      key: const Key('insights_completion_pct'),
                      style: OledTokens.trackTitle,
                    ),
                    const SizedBox(height: 4),
                    Text(
                      s.medianSkipMs == null
                          ? 'No skips in this window'
                          : 'Avg skip at ${MeloFormatters.formatDurationMs(s.medianSkipMs!)}',
                      key: const Key('insights_median_skip'),
                      style: OledTokens.microLabel,
                    ),
                    if (s.neverSkipped.isNotEmpty) ...[
                      const SizedBox(height: 12),
                      const Text('Never Skipped', style: _miniHeading),
                      const SizedBox(height: 4),
                      ...s.neverSkipped.map(
                        (t) => _MiniRow(
                          title: t.title,
                          trailing: '${t.plays} plays',
                        ),
                      ),
                    ],
                    if (s.quickSkips.isNotEmpty) ...[
                      const SizedBox(height: 10),
                      const Text('Quick Skips', style: _miniHeading),
                      const SizedBox(height: 4),
                      ...s.quickSkips.map(
                        (t) => _MiniRow(
                          title: t.title,
                          trailing:
                              '${MeloFormatters.formatDurationMs(t.medianSkipMs)} · ${t.skips} skips',
                        ),
                      ),
                    ],
                  ],
                )
              : _UnlockState(message: s.fullListensUnlock.message),
        ),
        const SizedBox(height: 12),

        // 4. Phase vs Forever
        _InsightCard(
          title: 'Phase vs. Forever',
          subtitle: 'Songs that burned bright briefly, and songs that stayed.',
          share: () => onShare('Phase vs. Forever', [
            'Flash Obsessions: ${s.flashObsessions.length}',
            'Always in Rotation: ${s.alwaysInRotation.length}',
          ]),
          child: s.phaseUnlock.unlocked
              ? Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text('Flash Obsessions', style: _miniHeading),
                    const SizedBox(height: 4),
                    if (s.flashObsessions.isEmpty)
                      const Text('None yet', style: OledTokens.microLabel)
                    else
                      ...s.flashObsessions.map(
                        (t) => _MiniRow(title: t, trailing: 'Burst'),
                      ),
                    const SizedBox(height: 10),
                    const Text('Always in Rotation', style: _miniHeading),
                    const SizedBox(height: 4),
                    if (s.alwaysInRotation.isEmpty)
                      const Text('None yet', style: OledTokens.microLabel)
                    else
                      ...s.alwaysInRotation.map(
                        (t) => _MiniRow(title: t, trailing: 'Steady'),
                      ),
                  ],
                )
              : _UnlockState(message: s.phaseUnlock.message),
        ),
        const SizedBox(height: 12),

        // 5. Keeper Rate
        _InsightCard(
          title: 'Keeper Rate',
          subtitle: 'First-time plays that stuck around.',
          share: () => onShare('Keeper Rate', [
            '${s.keeperRatePct.round()}% reached 2+ plays',
            '${s.keeperFiveRatePct.round()}% reached 5+ plays',
          ]),
          child: s.keeperUnlock.unlocked
              ? Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '${s.keeperRatePct.round()}% stuck around',
                      key: const Key('insights_keeper_rate'),
                      style: OledTokens.trackTitle,
                    ),
                    const SizedBox(height: 4),
                    Text(
                      '${s.keeperCohortSize} new tracks · ${s.keeperFiveRatePct.round()}% reached 5+ plays',
                      style: OledTokens.microLabel,
                    ),
                  ],
                )
              : _UnlockState(message: s.keeperUnlock.message),
        ),
        const SizedBox(height: 12),

        // 6. Listening Clock
        _InsightCard(
          title: 'Listening Clock',
          subtitle: 'When you listen across the week.',
          share: () => onShare('Listening Clock', [
            'Peak window: ${s.peakWindowLabel}',
            'Longest run: ${MeloFormatters.formatDurationMs(s.longestRunMs)}',
            'Avg session: ${s.avgSessionTracks.toStringAsFixed(1)} tracks',
          ]),
          child: s.clockUnlock.unlocked
              ? Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: _SmallMetric(
                            label: 'Peak Window',
                            value: s.peakWindowLabel,
                            valueKey: const Key('insights_peak_window'),
                          ),
                        ),
                        Expanded(
                          child: _SmallMetric(
                            label: 'Longest Run',
                            value: MeloFormatters.formatDurationMs(
                              s.longestRunMs,
                            ),
                            valueKey: const Key('insights_longest_run'),
                          ),
                        ),
                        Expanded(
                          child: _SmallMetric(
                            label: 'Avg Session',
                            value:
                                '${s.avgSessionTracks.toStringAsFixed(1)} tracks',
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    RepaintBoundary(
                      child: SizedBox(
                        height: 150,
                        width: double.infinity,
                        child: CustomPaint(
                          key: const Key('insights_clock_matrix'),
                          painter: _ClockPainter(s.clockMatrix),
                        ),
                      ),
                    ),
                  ],
                )
              : _UnlockState(message: s.clockUnlock.message),
        ),
        const SizedBox(height: 12),

        // 7. On the Rise
        _InsightCard(
          title: 'On the Rise',
          subtitle: 'Artist momentum this period vs. the period before.',
          share: () => onShare('On the Rise', [
            ...s.risingArtists
                .take(3)
                .map((a) => '${a.artist}  ▲ +${a.deltaPct.round()}%'),
            ...s.coolingArtists
                .take(2)
                .map((a) => '${a.artist}  ▼ ${a.deltaPct.round()}%'),
          ]),
          child: s.riseUnlock.unlocked
              ? Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (s.risingArtists.isEmpty && s.coolingArtists.isEmpty)
                      const Text(
                        'Not enough change between periods yet.',
                        style: OledTokens.microLabel,
                      ),
                    ...s.risingArtists.map(
                      (a) => _MomentumRow(
                        artist: a.artist,
                        label: '▲ +${a.deltaPct.round()}%',
                        sparkline: a.sparkline,
                        keyValue: Key('insights_rise_${a.artist}'),
                      ),
                    ),
                    ...s.coolingArtists.map(
                      (a) => _MomentumRow(
                        artist: a.artist,
                        label: '▼ ${a.deltaPct.round()}%',
                        sparkline: a.sparkline,
                      ),
                    ),
                  ],
                )
              : _UnlockState(message: s.riseUnlock.message),
        ),
        const SizedBox(height: 12),

        // 8. Your Eras
        _InsightCard(
          title: 'Your Eras',
          subtitle: 'Release decades across your listening.',
          share: () => onShare('Your Eras', [
            for (final e in s.eraCounts.entries)
              if (e.value > 0) '${e.key}: ${e.value} plays',
          ]),
          child: s.eraUnlock.unlocked
              ? Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: s.eraCounts.entries.map((e) {
                    final total = s.eraCounts.values.fold<int>(
                      0,
                      (a, b) => a + b,
                    );
                    final ratio = total <= 0 ? 0.0 : e.value / total;
                    return Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      child: Row(
                        children: [
                          SizedBox(
                            width: 52,
                            child: Text(
                              e.key,
                              style: const TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w600,
                                color: Colors.white,
                                fontFeatures: [
                                  FontFeature.tabularFigures(),
                                ],
                              ),
                            ),
                          ),
                          Expanded(
                            child: ClipRRect(
                              borderRadius: BorderRadius.circular(2),
                              child: LinearProgressIndicator(
                                value: ratio,
                                minHeight: 4,
                                backgroundColor: Colors.white.withValues(
                                  alpha: 0.08,
                                ),
                                valueColor: const AlwaysStoppedAnimation<Color>(
                                  Color(0xFFF2F2F2),
                                ),
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          SizedBox(
                            width: 28,
                            child: Text(
                              '${e.value}',
                              textAlign: TextAlign.right,
                              style: OledTokens.microLabel.copyWith(
                                fontFeatures: [
                                  const FontFeature.tabularFigures(),
                                ],
                              ),
                            ),
                          ),
                        ],
                      ),
                    );
                  }).toList(),
                )
              : _UnlockState(message: s.eraUnlock.message),
        ),
      ],
    );
  }

  Widget _verticalDivider() => Container(
    width: 1,
    height: 36,
    margin: const EdgeInsets.symmetric(horizontal: 8),
    color: OledTheme.hairlineColor,
  );
}

BoxDecoration _cardDecoration() => BoxDecoration(
  color: OledTokens.obsidianSurface,
  borderRadius: BorderRadius.circular(OledTokens.radiusCard),
  border: Border.all(color: OledTheme.hairlineColor),
);

TextStyle _bigNumber() => const TextStyle(
  fontFamily: 'Satoshi',
  fontSize: 30,
  fontWeight: FontWeight.w700,
  color: Colors.white,
  height: 1.0,
  fontFeatures: [FontFeature.tabularFigures()],
);

const TextStyle _miniHeading = TextStyle(
  fontSize: 11,
  fontWeight: FontWeight.w700,
  letterSpacing: 0.6,
  color: Colors.white70,
);

class _InsightCard extends StatelessWidget {
  const _InsightCard({
    required this.title,
    required this.subtitle,
    required this.child,
    required this.share,
  });

  final String title;
  final String subtitle;
  final Widget child;
  final VoidCallback share;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: _cardDecoration(),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(title, style: OledTokens.trackTitle),
              ),
              IconButton(
                key: Key('insights_share_${title.toLowerCase().replaceAll(' ', '_')}'),
                tooltip: 'Share $title',
                visualDensity: VisualDensity.compact,
                icon: const Icon(
                  Icons.ios_share_rounded,
                  size: 17,
                  color: Colors.white70,
                ),
                onPressed: () {
                  HapticFeedback.selectionClick();
                  share();
                },
              ),
            ],
          ),
          Text(subtitle, style: OledTokens.microLabel),
          const SizedBox(height: 10),
          child,
        ],
      ),
    );
  }
}

class _HeroMetric extends StatelessWidget {
  const _HeroMetric({
    required this.label,
    required this.value,
    required this.keyValue,
  });

  final String label;
  final String value;
  final Key keyValue;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          style: OledTokens.microLabel,
        ),
        const SizedBox(height: 4),
        Text(
          value,
          key: keyValue,
          style: const TextStyle(
            fontSize: 20,
            fontWeight: FontWeight.w700,
            color: Colors.white,
            fontFeatures: [FontFeature.tabularFigures()],
          ),
        ),
      ],
    );
  }
}

class _SmallMetric extends StatelessWidget {
  const _SmallMetric({
    required this.label,
    required this.value,
    this.valueKey,
  });

  final String label;
  final String value;
  final Key? valueKey;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label, style: OledTokens.microLabel),
        const SizedBox(height: 3),
        Text(
          value,
          key: valueKey,
          style: const TextStyle(
            fontSize: 13,
            fontWeight: FontWeight.w700,
            color: Colors.white,
            fontFeatures: [FontFeature.tabularFigures()],
          ),
        ),
      ],
    );
  }
}

class _MiniRow extends StatelessWidget {
  const _MiniRow({required this.title, required this.trailing});
  final String title;
  final String trailing;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(
        children: [
          Expanded(
            child: Text(
              title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: OledTokens.trackSubtitle.copyWith(color: Colors.white),
            ),
          ),
          const SizedBox(width: 8),
          Text(
            trailing,
            style: OledTokens.microLabel.copyWith(
              fontFeatures: [const FontFeature.tabularFigures()],
            ),
          ),
        ],
      ),
    );
  }
}

class _MomentumRow extends StatelessWidget {
  const _MomentumRow({
    required this.artist,
    required this.label,
    required this.sparkline,
    this.keyValue,
  });

  final String artist;
  final String label;
  final List<int> sparkline;
  final Key? keyValue;

  @override
  Widget build(BuildContext context) {
    return Padding(
      key: keyValue,
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        children: [
          Expanded(
            child: Text(
              artist,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: OledTokens.trackSubtitle.copyWith(color: Colors.white),
            ),
          ),
          SizedBox(
            width: 44,
            height: 16,
            child: CustomPaint(painter: _SparklinePainter(sparkline)),
          ),
          const SizedBox(width: 8),
          Text(
            label,
            style: const TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w700,
              color: Colors.white,
              fontFeatures: [FontFeature.tabularFigures()],
            ),
          ),
        ],
      ),
    );
  }
}

class _UnlockState extends StatelessWidget {
  const _UnlockState({required this.message});
  final String message;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.04),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Row(
        children: [
          const Icon(Icons.lock_outline_rounded, size: 16, color: Colors.white54),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              message,
              style: OledTokens.microLabel,
            ),
          ),
        ],
      ),
    );
  }
}

class _LorenzPainter extends CustomPainter {
  _LorenzPainter(this.points);
  final List<LorenzPoint> points;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    final border = Paint()
      ..color = Colors.white.withValues(alpha: 0.14)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1;
    canvas.drawRect(rect, border);

    final diag = Paint()
      ..color = Colors.white.withValues(alpha: 0.16)
      ..strokeWidth = 1;
    canvas.drawLine(rect.bottomLeft, rect.topRight, diag);

    if (points.isEmpty) return;
    final path = Path();
    for (var i = 0; i < points.length; i++) {
      final x = rect.left + points[i].x * rect.width;
      final y = rect.bottom - points[i].y * rect.height;
      if (i == 0) {
        path.moveTo(x, y);
      } else {
        path.lineTo(x, y);
      }
    }
    final curve = Paint()
      ..color = const Color(0xFFF2F2F2)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2
      ..strokeCap = StrokeCap.round;
    canvas.drawPath(path, curve);
  }

  @override
  bool shouldRepaint(covariant _LorenzPainter oldDelegate) =>
      oldDelegate.points != points;
}

class _ClockPainter extends CustomPainter {
  _ClockPainter(this.matrix);
  final List<List<int>> matrix;

  @override
  void paint(Canvas canvas, Size size) {
    if (matrix.isEmpty) return;
    final rows = matrix.length;
    final cols = matrix.first.length;
    if (rows == 0 || cols == 0) return;
    var maxVal = 1;
    for (final row in matrix) {
      for (final v in row) {
        if (v > maxVal) maxVal = v;
      }
    }
    final cellW = size.width / cols;
    final cellH = size.height / rows;
    final radius = (cellW < cellH ? cellW : cellH) * 0.32;
    final paint = Paint();
    for (var r = 0; r < rows; r++) {
      for (var c = 0; c < cols; c++) {
        final v = matrix[r][c];
        final alpha = v <= 0 ? 0.08 : (0.25 + 0.7 * (v / maxVal)).clamp(0.25, 0.95);
        paint.color = Colors.white.withValues(alpha: alpha);
        final center = Offset(
          cellW * c + cellW / 2,
          cellH * r + cellH / 2,
        );
        canvas.drawCircle(center, v <= 0 ? radius * 0.45 : radius, paint);
      }
    }
  }

  @override
  bool shouldRepaint(covariant _ClockPainter oldDelegate) =>
      oldDelegate.matrix != matrix;
}

class _SparklinePainter extends CustomPainter {
  _SparklinePainter(this.values);
  final List<int> values;

  @override
  void paint(Canvas canvas, Size size) {
    if (values.length < 2) return;
    final maxVal = values.reduce((a, b) => a > b ? a : b);
    if (maxVal <= 0) return;
    final path = Path();
    for (var i = 0; i < values.length; i++) {
      final x = size.width * i / (values.length - 1);
      final y = size.height - (values[i] / maxVal) * size.height;
      if (i == 0) {
        path.moveTo(x, y);
      } else {
        path.lineTo(x, y);
      }
    }
    final paint = Paint()
      ..color = Colors.white.withValues(alpha: 0.72)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.4
      ..strokeCap = StrokeCap.round;
    canvas.drawPath(path, paint);
  }

  @override
  bool shouldRepaint(covariant _SparklinePainter oldDelegate) =>
      oldDelegate.values != values;
}

/// Renders a clean vertical monochrome Listening Insights card and opens the
/// existing native share flow.
Future<void> showInsightsShareCard(
  BuildContext context, {
  required String title,
  required List<String> lines,
  required String timeframeLabel,
  ShareCardFileHandler? onShareFileOverride,
}) {
  return showDialog<void>(
    context: context,
    builder: (_) => _InsightsShareDialog(
      title: title,
      lines: lines,
      timeframeLabel: timeframeLabel,
      onShareFileOverride: onShareFileOverride,
    ),
  );
}

typedef ShareCardFileHandler = Future<void> Function(File file);

class _InsightsShareDialog extends StatefulWidget {
  const _InsightsShareDialog({
    required this.title,
    required this.lines,
    required this.timeframeLabel,
    this.onShareFileOverride,
  });

  final String title;
  final List<String> lines;
  final String timeframeLabel;
  final ShareCardFileHandler? onShareFileOverride;

  @override
  State<_InsightsShareDialog> createState() => _InsightsShareDialogState();
}

class _InsightsShareDialogState extends State<_InsightsShareDialog> {
  final GlobalKey _boundaryKey = GlobalKey();
  bool _sharing = false;

  Future<void> _share() async {
    if (_sharing) return;
    setState(() => _sharing = true);
    try {
      final boundary =
          _boundaryKey.currentContext?.findRenderObject()
              as RenderRepaintBoundary?;
      if (boundary == null) return;
      final image = await boundary.toImage(pixelRatio: 2.0);
      final byteData = await image.toByteData(format: ui.ImageByteFormat.png);
      image.dispose();
      if (byteData == null) return;
      final tmp = await getTemporaryDirectory();
      final dir = Directory(p.join(tmp.path, 'share_cards'));
      if (!await dir.exists()) await dir.create(recursive: true);
      final file = File(
        p.join(
          dir.path,
          'melo_insights_${DateTime.now().millisecondsSinceEpoch}.png',
        ),
      );
      await file.writeAsBytes(byteData.buffer.asUint8List(), flush: true);
      if (widget.onShareFileOverride != null) {
        await widget.onShareFileOverride!(file);
      } else {
        await SharePlus.instance.share(
          ShareParams(
            files: [XFile(file.path)],
            fileNameOverrides: const ['melo-listening-insights.png'],
          ),
        );
      }
      if (mounted) Navigator.of(context).pop();
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.maybeOf(context)
          ?..hideCurrentSnackBar()
          ..showSnackBar(
            const SnackBar(content: Text("Couldn't prepare share card now")),
          );
      }
    } finally {
      if (mounted) setState(() => _sharing = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Dialog(
      backgroundColor: Colors.transparent,
      insetPadding: const EdgeInsets.all(20),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          RepaintBoundary(
            key: _boundaryKey,
            child: Container(
              width: 320,
              padding: const EdgeInsets.all(24),
              decoration: BoxDecoration(
                color: OledTokens.oledBlack,
                borderRadius: BorderRadius.circular(18),
                border: Border.all(color: OledTheme.hairlineColor),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    'MELØ · LISTENING INSIGHTS',
                    style: TextStyle(
                      fontSize: 10,
                      fontWeight: FontWeight.w700,
                      letterSpacing: 1.6,
                      color: Colors.white54,
                    ),
                  ),
                  const SizedBox(height: 18),
                  Text(
                    widget.title,
                    style: const TextStyle(
                      fontSize: 24,
                      fontWeight: FontWeight.w700,
                      color: Colors.white,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    widget.timeframeLabel,
                    style: const TextStyle(
                      fontSize: 11,
                      color: Colors.white54,
                      fontFeatures: [FontFeature.tabularFigures()],
                    ),
                  ),
                  const SizedBox(height: 16),
                  ...widget.lines.map(
                    (line) => Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      child: Text(
                        line,
                        style: const TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w500,
                          color: Colors.white,
                          fontFeatures: [FontFeature.tabularFigures()],
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(height: 12),
                  Container(height: 1, color: OledTheme.hairlineColor),
                  const SizedBox(height: 12),
                  const Text(
                    'Private stats · computed on your device',
                    style: TextStyle(fontSize: 10, color: Colors.white38),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 14),
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              TextButton(
                onPressed: () => Navigator.of(context).pop(),
                child: const Text('Close'),
              ),
              const SizedBox(width: 8),
              FilledButton(
                key: const Key('insights_share_confirm'),
                onPressed: _sharing ? null : _share,
                style: FilledButton.styleFrom(
                  backgroundColor: const Color(0xFFF2F2F2),
                  foregroundColor: OledTokens.oledBlack,
                ),
                child: Text(_sharing ? 'Preparing...' : 'Share Card'),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
