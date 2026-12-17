import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';

import '../../audio/audio_providers.dart';
import '../../core/services/hardcore_stats_engine.dart';
import '../../core/services/wrapped_engine.dart';
import '../../core/theme/oled_tokens.dart';
import '../../theme/oled_theme.dart';
import '../../widgets/track_artwork.dart';

final hardcoreStatsProvider =
    FutureProvider.family<HardcoreStatsReport, StatsTimeframe>((ref, tf) async {
      final db = ref.watch(appDatabaseProvider);
      return HardcoreStatsEngine.computeFromDb(db, timeframe: tf);
    });

Future<void> showWrappedStoryViewer(
  BuildContext context, {
  String? initialEditionKey,
}) {
  return Navigator.of(context, rootNavigator: true).push<void>(
    MaterialPageRoute<void>(
      fullscreenDialog: true,
      builder: (_) =>
          WrappedStoryViewerScreen(initialEditionKey: initialEditionKey),
    ),
  );
}

class StatsAndWrappedScreen extends ConsumerStatefulWidget {
  const StatsAndWrappedScreen({super.key});

  @override
  ConsumerState<StatsAndWrappedScreen> createState() =>
      _StatsAndWrappedScreenState();
}

class _StatsAndWrappedScreenState extends ConsumerState<StatsAndWrappedScreen> {
  late String _selectedKey;
  StatsTimeframe _timeframe = StatsTimeframe.d30;
  bool _sortByMinutes = true;
  int _leaderboardTab = 0; // 0 = Top 50 Songs, 1 = Top 25 Artists
  HeatmapDayCell? _selectedHeatmapCell;
  bool _showAllLeaderboard = false;

  static const Color _bgCard = Color(0xFF18181B);
  static const Color _bgDeep = Color(0xFF09090B);
  static const Color _amber = Color(0xFFFBBF24);
  static const Color _emerald = Color(0xFF34D399);

  @override
  void initState() {
    super.initState();
    _selectedKey = WrappedEngine.currentActiveEdition().key;
  }

  String _fmtMins(double mins) {
    if (mins >= 60) {
      final h = mins ~/ 60;
      final m = (mins % 60).round();
      return '${h}h ${m}m';
    }
    if (mins >= 10) return '${mins.round()}m';
    return '${mins.toStringAsFixed(1)}m';
  }

  String _fmtHour(int h) {
    final normalized = h % 24;
    if (normalized == 0) return '12 AM';
    if (normalized == 12) return '12 PM';
    if (normalized < 12) return '$normalized AM';
    return '${normalized - 12} PM';
  }

  String _fmtDate(DateTime d) {
    const months = [
      'Jan',
      'Feb',
      'Mar',
      'Apr',
      'May',
      'Jun',
      'Jul',
      'Aug',
      'Sep',
      'Oct',
      'Nov',
      'Dec',
    ];
    return '${months[d.month - 1]} ${d.day}, ${d.year}';
  }

  void _openArtistDossier(ArtistLeaderboardEntry artist) {
    unawaited(
      showModalBottomSheet<void>(
        context: context,
        useRootNavigator: true,
        isScrollControlled: true,
        backgroundColor: _bgCard,
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
        ),
        builder: (ctx) {
          return SafeArea(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(20, 20, 20, 24),
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        TrackArtwork(
                          artworkUrl: artist.artworkUrl,
                          size: 56,
                          radius: 28,
                          isCircular: true,
                          fallbackIcon: Icons.person_rounded,
                        ),
                        const SizedBox(width: 14),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                artist.artist,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: OledTokens.sectionHeader,
                              ),
                              const SizedBox(height: 3),
                              Text(
                                'First heard ${_fmtDate(artist.firstDiscovered)}',
                                style: OledTokens.microLabel,
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 16),
                    Row(
                      children: [
                        Expanded(
                          child: _CompactMetricBox(
                            label: 'Time',
                            value: _fmtMins(artist.minutes),
                            accent: _amber,
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: _CompactMetricBox(
                            label: 'Plays',
                            value: '${artist.plays}',
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: _CompactMetricBox(
                            label: 'Share',
                            value: '${artist.sharePercent.toStringAsFixed(1)}%',
                            accent: _emerald,
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: _CompactMetricBox(
                            label: 'Days',
                            value: '${artist.activeDays}',
                          ),
                        ),
                      ],
                    ),
                    if (artist.topTracks.isNotEmpty) ...[
                      const SizedBox(height: 18),
                      const Text(
                        'Top Songs by Artist',
                        style: OledTokens.microLabel,
                      ),
                      const SizedBox(height: 8),
                      for (var i = 0; i < artist.topTracks.length; i++)
                        ListTile(
                          dense: true,
                          contentPadding: EdgeInsets.zero,
                          leading: TrackArtwork(
                            artworkUrl: artist.topTracks[i].artworkUrl,
                            size: 42,
                            radius: 10,
                          ),
                          title: Text(
                            artist.topTracks[i].title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: OledTokens.trackTitle,
                          ),
                          trailing: Text(
                            '${artist.topTracks[i].plays}x · ${_fmtMins(artist.topTracks[i].minutes)}',
                            style: OledTokens.microLabel.copyWith(
                              fontFeatures: const [FontFeature.tabularFigures()],
                            ),
                          ),
                        ),
                    ],
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final earnedAsync = ref.watch(wrappedEditionsProvider);
    final editions = earnedAsync.valueOrNull ?? const <WrappedEdition>[];
    final activeKey = editions.any((e) => e.key == _selectedKey)
        ? _selectedKey
        : (editions.isNotEmpty ? editions.first.key : _selectedKey);
    final statsAsync = ref.watch(hardcoreStatsProvider(_timeframe));
    final username = ref.watch(usernameProvider).valueOrNull ?? '';

    return Scaffold(
      backgroundColor: OledTokens.oledBlack,
      appBar: AppBar(
        backgroundColor: OledTokens.oledBlack,
        foregroundColor: Colors.white,
        elevation: 0,
        title: Text(
          username.isEmpty ? 'Audio Stats & Wrapped' : '$username · Audio Stats',
          style: OledTokens.sectionHeader,
        ),
        actions: [
          TextButton.icon(
            onPressed: () => unawaited(
              showWrappedStoryViewer(
                context,
                initialEditionKey: WrappedEngine.currentActiveEdition().key,
              ),
            ),
            icon: const Icon(
              Icons.auto_awesome_rounded,
              size: 17,
              color: _amber,
            ),
            label: const Text(
              'Wrapped',
              style: TextStyle(color: _amber, fontWeight: FontWeight.w700),
            ),
          ),
        ],
      ),
      body: statsAsync.when(
        loading: () => const Center(
          child: CircularProgressIndicator(color: Colors.white),
        ),
        error: (_, _) => const Center(
          child: Text('Unable to load listening stats right now.'),
        ),
        data: (stats) {
          final songs = _sortByMinutes
              ? stats.topSongsByMinutes
              : stats.topSongsByPlays;
          final artists = _sortByMinutes
              ? stats.topArtistsByMinutes
              : stats.topArtistsByPlays;
          final visibleCount = _showAllLeaderboard
              ? (_leaderboardTab == 0 ? songs.length : artists.length)
              : math.min(10, _leaderboardTab == 0 ? songs.length : artists.length);
          const weekdayNames = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
          final maxWeekdayMin = stats.weekdayMinutes.isEmpty
              ? 1.0
              : math.max(1.0, stats.weekdayMinutes.reduce(math.max));

          return ListView(
            padding: const EdgeInsets.fromLTRB(16, 10, 16, 56),
            children: [
              // ── Wrapped Vault (Earned Only) ──
              const Text('MELØ Wrapped Vault', style: OledTokens.sectionHeader),
              const SizedBox(height: 4),
              const Text(
                'Semi-annual Mid-Year and Year-End editions, unlocked as you listen.',
                style: OledTokens.microLabel,
              ),
              const SizedBox(height: 10),
              if (editions.isEmpty)
                Container(
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    color: _bgCard,
                    borderRadius: BorderRadius.circular(16),
                    border: Border.all(color: OledTheme.hairlineColor),
                  ),
                  child: Row(
                    children: [
                      const Icon(
                        Icons.auto_awesome_rounded,
                        color: _amber,
                        size: 20,
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Text(
                          'Earned Wrapped editions appear here after 5+ finished tracks — tap Wrapped above anytime.',
                          style: OledTokens.microLabel.copyWith(
                            color: Colors.white70,
                          ),
                        ),
                      ),
                    ],
                  ),
                )
              else
                SizedBox(
                  height: 100,
                  child: ListView.separated(
                    scrollDirection: Axis.horizontal,
                    itemCount: editions.length,
                    separatorBuilder: (_, _) => const SizedBox(width: 10),
                    itemBuilder: (context, index) {
                      final ed = editions[index];
                      final selected = ed.key == activeKey;
                      return Material(
                        color: _bgCard,
                        borderRadius: BorderRadius.circular(16),
                        child: InkWell(
                          borderRadius: BorderRadius.circular(16),
                          onTap: () {
                            setState(() => _selectedKey = ed.key);
                            unawaited(
                              showWrappedStoryViewer(
                                context,
                                initialEditionKey: ed.key,
                              ),
                            );
                          },
                          child: Container(
                            width: 168,
                            padding: const EdgeInsets.all(12),
                            decoration: BoxDecoration(
                              borderRadius: BorderRadius.circular(16),
                              border: Border.all(
                                color: selected
                                    ? _amber.withValues(alpha: 0.7)
                                    : OledTheme.hairlineColor,
                              ),
                            ),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              mainAxisAlignment: MainAxisAlignment.spaceBetween,
                              children: [
                                Icon(
                                  Icons.auto_awesome_rounded,
                                  color: selected ? _amber : _emerald,
                                  size: 18,
                                ),
                                Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      ed.shortLabel,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: OledTokens.trackTitle,
                                    ),
                                    Text(
                                      ed.label,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: OledTokens.microLabel,
                                    ),
                                  ],
                                ),
                              ],
                            ),
                          ),
                        ),
                      );
                    },
                  ),
                ),

              const SizedBox(height: 18),

              // ── Global Timeframe Filter ──
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  children: [
                    for (final tf in StatsTimeframe.values) ...[
                      ChoiceChip(
                        label: Text(tf.shortLabel),
                        selected: _timeframe == tf,
                        selectedColor: Colors.white,
                        backgroundColor: _bgCard,
                        labelStyle: TextStyle(
                          color: _timeframe == tf ? _bgDeep : Colors.white70,
                          fontWeight: FontWeight.w700,
                          fontSize: 12,
                        ),
                        onSelected: (_) => setState(() {
                          _timeframe = tf;
                          _selectedHeatmapCell = null;
                        }),
                      ),
                      const SizedBox(width: 8),
                    ],
                  ],
                ),
              ),

              const SizedBox(height: 18),

              // ── 1. Core Telemetry Strip ──
              const _SectionHeader(
                title: 'Core Telemetry',
                subtitle: '100% local listening log',
              ),
              const SizedBox(height: 10),
              GridView.count(
                shrinkWrap: true,
                physics: const NeverScrollableScrollPhysics(),
                crossAxisCount: 2,
                mainAxisSpacing: 10,
                crossAxisSpacing: 10,
                childAspectRatio: 1.75,
                children: [
                  _MetricTile(
                    label: 'Listening Time',
                    value: _fmtMins(stats.totalMinutes),
                    sub:
                        '${stats.hoursPerDayAvg.toStringAsFixed(1)}h/day avg · ${stats.totalPlays} plays',
                    deltaPercent: stats.minutesDeltaPercent,
                  ),
                  _MetricTile(
                    label: 'Unique Catalog',
                    value: '${stats.uniqueSongs} songs',
                    sub:
                        '${stats.uniqueArtists} artists · ${stats.uniqueAlbums} albums',
                  ),
                  _MetricTile(
                    label: 'Longest Session',
                    value: _fmtMins(stats.longestSessionMinutes),
                    sub:
                        '${stats.longestSessionTrackCount} tracks · Avg ${_fmtMins(stats.avgSessionMinutes)}',
                  ),
                  _MetricTile(
                    label: 'Consistency & Language',
                    value:
                        '${stats.activeDaysCount} / ${stats.windowDaysCount}d',
                    sub:
                        'Streak ${stats.activeStreakDays}d · Best ${stats.longestStreakDays}d',
                    badgeText: stats.topLanguage,
                  ),
                ],
              ),

              const SizedBox(height: 22),

              // ── 2. Consistency Streaks & 84-Day Heatmap ──
              const _SectionHeader(
                title: '84-Day Consistency Matrix',
                subtitle: 'Tap any day cell for exact totals',
              ),
              const SizedBox(height: 10),
              _DarkGlassPanel(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: _InlineStatBadge(
                            label: 'Active Streak',
                            value: '${stats.activeStreakDays}d',
                            color: _emerald,
                          ),
                        ),
                        Expanded(
                          child: _InlineStatBadge(
                            label: 'All-Time Best',
                            value: '${stats.longestStreakDays}d',
                            color: _amber,
                          ),
                        ),
                        Expanded(
                          child: _InlineStatBadge(
                            label: 'Longest Gap',
                            value: '${stats.longestGapDays}d',
                            color: Colors.white70,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 14),
                    _Heatmap84Grid(
                      cells: stats.heatmapCells,
                      selectedDayKey: _selectedHeatmapCell?.dayKey,
                      onSelect: (cell) =>
                          setState(() => _selectedHeatmapCell = cell),
                    ),
                    if (_selectedHeatmapCell != null) ...[
                      const SizedBox(height: 10),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 8,
                        ),
                        decoration: BoxDecoration(
                          color: _bgDeep,
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(color: OledTheme.hairlineColor),
                        ),
                        child: Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            Text(
                              _fmtDate(_selectedHeatmapCell!.date),
                              style: OledTokens.trackTitle,
                            ),
                            Text(
                              '${_selectedHeatmapCell!.plays} plays · ${_fmtMins(_selectedHeatmapCell!.minutes)}',
                              style: const TextStyle(
                                color: _emerald,
                                fontWeight: FontWeight.w700,
                                fontSize: 12.5,
                                fontFeatures: [FontFeature.tabularFigures()],
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ],
                ),
              ),

              const SizedBox(height: 22),

              // ── 3. 24-Hour Circadian Rhythm & Day-of-Week ──
              const _SectionHeader(
                title: 'Circadian Rhythm',
                subtitle: 'Peak listening hours & weekly cadence',
              ),
              const SizedBox(height: 10),
              _DarkGlassPanel(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        SizedBox(
                          width: 146,
                          height: 146,
                          child: CustomPaint(
                            painter: _CircadianClockPainter(
                              hourlyMinutes: stats.hourlyMinutes,
                              peakHour: stats.peakHour,
                            ),
                          ),
                        ),
                        const SizedBox(width: 16),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              _InlineStatBadge(
                                label: 'Peak Hour',
                                value: _fmtHour(stats.peakHour),
                                color: _amber,
                              ),
                              const SizedBox(height: 10),
                              _InlineStatBadge(
                                label: 'Peak Day',
                                value: weekdayNames[stats.peakWeekdayIndex],
                                color: Colors.white,
                              ),
                              const SizedBox(height: 10),
                              _InlineStatBadge(
                                label: 'Night Owl (12–5 AM)',
                                value:
                                    '${stats.nightOwlPercent.toStringAsFixed(1)}%',
                                color: _emerald,
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 16),
                    for (var i = 0; i < 7; i++) ...[
                      Row(
                        children: [
                          SizedBox(
                            width: 34,
                            child: Text(
                              weekdayNames[i],
                              style: OledTokens.microLabel,
                            ),
                          ),
                          Expanded(
                            child: ClipRRect(
                              borderRadius: BorderRadius.circular(99),
                              child: LinearProgressIndicator(
                                minHeight: 7,
                                value: (stats.weekdayMinutes[i] / maxWeekdayMin)
                                    .clamp(0.0, 1.0),
                                backgroundColor: _bgDeep,
                                valueColor: AlwaysStoppedAnimation<Color>(
                                  i == stats.peakWeekdayIndex ? _amber : _emerald,
                                ),
                              ),
                            ),
                          ),
                          const SizedBox(width: 10),
                          SizedBox(
                            width: 52,
                            child: Text(
                              _fmtMins(stats.weekdayMinutes[i]),
                              textAlign: TextAlign.right,
                              style: OledTokens.microLabel.copyWith(
                                fontFeatures: const [
                                  FontFeature.tabularFigures(),
                                ],
                              ),
                            ),
                          ),
                        ],
                      ),
                      if (i < 6) const SizedBox(height: 6),
                    ],
                  ],
                ),
              ),

              const SizedBox(height: 22),

              // ── 4. Engagement & Obsession Telemetry ──
              const _SectionHeader(
                title: 'Engagement & Obsession',
                subtitle: 'Completion precision & replay behavior',
              ),
              const SizedBox(height: 10),
              GridView.count(
                shrinkWrap: true,
                physics: const NeverScrollableScrollPhysics(),
                crossAxisCount: 2,
                mainAxisSpacing: 10,
                crossAxisSpacing: 10,
                childAspectRatio: 1.9,
                children: [
                  _MetricTile(
                    label: 'Completion Rate',
                    value: stats.hasTelemetrySample
                        ? '${stats.completionRatePercent.toStringAsFixed(1)}%'
                        : 'Pending',
                    sub: stats.hasTelemetrySample
                        ? 'Finished >= 80% of track'
                        : 'Listen to new tracks to log',
                  ),
                  _MetricTile(
                    label: 'Skip Rate & Timing',
                    value: stats.hasTelemetrySample
                        ? '${stats.skipRatePercent.toStringAsFixed(1)}%'
                        : 'Pending',
                    sub: stats.hasTelemetrySample
                        ? 'Avg skip at ${stats.avgTimeToSkipSeconds.toStringAsFixed(0)}s'
                        : 'Skip tracking active',
                  ),
                  _MetricTile(
                    label: 'Obsession Index',
                    value: '${stats.trackObsessionIndex.toStringAsFixed(2)}x',
                    sub: 'Avg plays per unique song',
                  ),
                  _MetricTile(
                    label: '7-Day Peak Burst',
                    value: stats.peakObsessionBurst == null
                        ? '—'
                        : '${stats.peakObsessionBurst!.playsIn7Days}x',
                    sub: stats.peakObsessionBurst == null
                        ? 'No 7-day burst yet'
                        : '${stats.peakObsessionBurst!.title} (${stats.peakObsessionBurst!.windowLabel})',
                  ),
                ],
              ),
              if (stats.zeroSkipClub.isNotEmpty) ...[
                const SizedBox(height: 10),
                _DarkGlassPanel(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text(
                        'Zero-Skip Club (3+ plays, 0 skips)',
                        style: OledTokens.microLabel,
                      ),
                      const SizedBox(height: 8),
                      Wrap(
                        spacing: 6,
                        runSpacing: 6,
                        children: [
                          for (final z in stats.zeroSkipClub)
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 10,
                                vertical: 5,
                              ),
                              decoration: BoxDecoration(
                                color: _bgDeep,
                                borderRadius: BorderRadius.circular(99),
                                border: Border.all(
                                  color: _emerald.withValues(alpha: 0.35),
                                ),
                              ),
                              child: Text(
                                '${z.title} (${z.plays}x)',
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontSize: 11.5,
                                  fontWeight: FontWeight.w600,
                                  fontFeatures: [FontFeature.tabularFigures()],
                                ),
                              ),
                            ),
                        ],
                      ),
                    ],
                  ),
                ),
              ],

              const SizedBox(height: 22),

              // ── 5. Discovery, Diversity & Language Matrix ──
              const _SectionHeader(
                title: 'Discovery & Diversity',
                subtitle: 'Exploration score, funnel & language mix',
              ),
              const SizedBox(height: 10),
              _DarkGlassPanel(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const Text(
                              'Artist Diversity Index',
                              style: OledTokens.microLabel,
                            ),
                            const SizedBox(height: 2),
                            Text(
                              '${stats.diversityScore} / 100 · ${stats.diversityLabel}',
                              style: const TextStyle(
                                color: _amber,
                                fontSize: 16,
                                fontWeight: FontWeight.w800,
                                fontFeatures: [FontFeature.tabularFigures()],
                              ),
                            ),
                          ],
                        ),
                        Text(
                          'Top 3: ${stats.top3ArtistSharePercent.toStringAsFixed(0)}%',
                          style: OledTokens.microLabel,
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    _LabeledProgressBar(
                      label: 'Discovery vs. Replays',
                      leftLabel:
                          'New ${stats.discoveryPercent.toStringAsFixed(0)}%',
                      rightLabel:
                          'Replays ${stats.replayPercent.toStringAsFixed(0)}%',
                      ratio: (stats.discoveryPercent / 100.0).clamp(0.0, 1.0),
                      leftColor: _emerald,
                      rightColor: _amber,
                    ),
                    const SizedBox(height: 14),
                    const Text(
                      'Discovery-to-Favorite Funnel',
                      style: OledTokens.microLabel,
                    ),
                    const SizedBox(height: 8),
                    _FunnelRow(
                      label: 'Heard',
                      count: stats.funnel.discoveredCount,
                      max: math.max(1, stats.funnel.discoveredCount),
                      color: Colors.white,
                    ),
                    const SizedBox(height: 5),
                    _FunnelRow(
                      label: 'Replayed 2+',
                      count: stats.funnel.replayedCount,
                      max: math.max(1, stats.funnel.discoveredCount),
                      color: _amber,
                    ),
                    const SizedBox(height: 5),
                    _FunnelRow(
                      label: 'Liked',
                      count: stats.funnel.likedCount,
                      max: math.max(1, stats.funnel.discoveredCount),
                      color: const Color(0xFFF472B6),
                    ),
                    const SizedBox(height: 5),
                    _FunnelRow(
                      label: 'Saved / DL',
                      count: stats.funnel.savedToCollectionCount,
                      max: math.max(1, stats.funnel.discoveredCount),
                      color: _emerald,
                    ),
                    if (stats.languages.isNotEmpty) ...[
                      const SizedBox(height: 14),
                      const Text(
                        'Language Cohort Matrix',
                        style: OledTokens.microLabel,
                      ),
                      const SizedBox(height: 6),
                      for (final lang in stats.languages)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 4),
                          child: Row(
                            children: [
                              Expanded(
                                child: Text(
                                  lang.label,
                                  style: OledTokens.trackTitle,
                                ),
                              ),
                              if (lang.deltaPercent != null)
                                Padding(
                                  padding: const EdgeInsets.only(right: 10),
                                  child: Text(
                                    '${lang.deltaPercent! >= 0 ? '▲ +' : '▼ '}${lang.deltaPercent!.toStringAsFixed(0)}%',
                                    style: TextStyle(
                                      fontSize: 11,
                                      fontWeight: FontWeight.w700,
                                      color: lang.deltaPercent! >= 0
                                          ? _emerald
                                          : Colors.redAccent,
                                      fontFeatures: const [
                                        FontFeature.tabularFigures(),
                                      ],
                                    ),
                                  ),
                                ),
                              Text(
                                '${lang.sharePercent.toStringAsFixed(0)}% · ${_fmtMins(lang.minutes)}',
                                style: OledTokens.microLabel.copyWith(
                                  fontFeatures: const [
                                    FontFeature.tabularFigures(),
                                  ],
                                ),
                              ),
                            ],
                          ),
                        ),
                    ],
                  ],
                ),
              ),

              const SizedBox(height: 22),

              // ── 6. Playback Context & Offline Telemetry ──
              const _SectionHeader(
                title: 'Context & Delivery',
                subtitle: 'Offline downloads vs streaming & queue origins',
              ),
              const SizedBox(height: 10),
              _DarkGlassPanel(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    _LabeledProgressBar(
                      label: 'Offline Vault vs Streamed',
                      leftLabel:
                          'Offline ${stats.offlinePercent.toStringAsFixed(0)}%',
                      rightLabel:
                          'Streamed ${stats.streamedPercent.toStringAsFixed(0)}%',
                      ratio: (stats.offlinePercent / 100.0).clamp(0.0, 1.0),
                      leftColor: _emerald,
                      rightColor: Colors.white54,
                    ),
                    if (stats.sourceBreakdown.isNotEmpty) ...[
                      const SizedBox(height: 12),
                      const Text('Queue Origins', style: OledTokens.microLabel),
                      const SizedBox(height: 6),
                      Wrap(
                        spacing: 8,
                        runSpacing: 6,
                        children: [
                          for (final e in stats.sourceBreakdown.entries)
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 10,
                                vertical: 5,
                              ),
                              decoration: BoxDecoration(
                                color: _bgDeep,
                                borderRadius: BorderRadius.circular(10),
                                border: Border.all(
                                  color: OledTheme.hairlineColor,
                                ),
                              ),
                              child: Text(
                                '${e.key} · ${e.value.toStringAsFixed(0)}%',
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontSize: 11.5,
                                  fontWeight: FontWeight.w600,
                                  fontFeatures: [FontFeature.tabularFigures()],
                                ),
                              ),
                            ),
                        ],
                      ),
                    ],
                  ],
                ),
              ),

              const SizedBox(height: 22),

              // ── 7. Deep Leaderboards (Top 50 Songs / Top 25 Artists) ──
              Row(
                children: [
                  const Expanded(
                    child: Text(
                      'Deep Leaderboards',
                      style: OledTokens.sectionHeader,
                    ),
                  ),
                  SegmentedButton<bool>(
                    segments: const [
                      ButtonSegment<bool>(
                        value: true,
                        label: Text('Minutes', style: TextStyle(fontSize: 11.5)),
                      ),
                      ButtonSegment<bool>(
                        value: false,
                        label: Text('Plays', style: TextStyle(fontSize: 11.5)),
                      ),
                    ],
                    selected: <bool>{_sortByMinutes},
                    onSelectionChanged: (val) =>
                        setState(() => _sortByMinutes = val.first),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(
                    child: ChoiceChip(
                      label: Center(child: Text('Top ${songs.length} Songs')),
                      selected: _leaderboardTab == 0,
                      onSelected: (_) => setState(() => _leaderboardTab = 0),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: ChoiceChip(
                      label: Center(
                        child: Text('Top ${artists.length} Artists'),
                      ),
                      selected: _leaderboardTab == 1,
                      onSelected: (_) => setState(() => _leaderboardTab = 1),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              if (_leaderboardTab == 0)
                for (var i = 0; i < visibleCount; i++)
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        SizedBox(
                          width: 28,
                          child: Text(
                            '#${i + 1}',
                            style: TextStyle(
                              color: i < 3 ? _amber : Colors.white70,
                              fontWeight: FontWeight.w800,
                              fontFeatures: const [
                                FontFeature.tabularFigures(),
                              ],
                            ),
                          ),
                        ),
                        TrackArtwork(
                          artworkUrl: songs[i].artworkUrl,
                          size: 46,
                          radius: 10,
                        ),
                      ],
                    ),
                    title: Text(
                      songs[i].title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: OledTokens.trackTitle,
                    ),
                    subtitle: Text(
                      songs[i].artist,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: OledTokens.microLabel,
                    ),
                    trailing: Text(
                      '${_fmtMins(songs[i].minutes)} · ${songs[i].plays}x',
                      style: OledTokens.microLabel.copyWith(
                        color: Colors.white,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                  )
              else
                for (var i = 0; i < visibleCount; i++)
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    onTap: () => _openArtistDossier(artists[i]),
                    leading: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        SizedBox(
                          width: 28,
                          child: Text(
                            '#${i + 1}',
                            style: TextStyle(
                              color: i < 3 ? _amber : Colors.white70,
                              fontWeight: FontWeight.w800,
                              fontFeatures: const [
                                FontFeature.tabularFigures(),
                              ],
                            ),
                          ),
                        ),
                        TrackArtwork(
                          artworkUrl: artists[i].artworkUrl,
                          size: 46,
                          radius: 23,
                          isCircular: true,
                          fallbackIcon: Icons.person_rounded,
                        ),
                      ],
                    ),
                    title: Text(
                      artists[i].artist,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: OledTokens.trackTitle,
                    ),
                    subtitle: Text(
                      '${artists[i].uniqueTracks} tracks · ${artists[i].activeDays} active days',
                      style: OledTokens.microLabel,
                    ),
                    trailing: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          '${_fmtMins(artists[i].minutes)} · ${artists[i].plays}x',
                          style: OledTokens.microLabel.copyWith(
                            color: _emerald,
                            fontFeatures: const [FontFeature.tabularFigures()],
                          ),
                        ),
                        const SizedBox(width: 4),
                        const Icon(
                          Icons.chevron_right_rounded,
                          color: Colors.white38,
                          size: 18,
                        ),
                      ],
                    ),
                  ),
              if ((_leaderboardTab == 0 ? songs.length : artists.length) > 10)
                Center(
                  child: TextButton(
                    onPressed: () => setState(
                      () => _showAllLeaderboard = !_showAllLeaderboard,
                    ),
                    child: Text(
                      _showAllLeaderboard
                          ? 'Show Top 10'
                          : 'Show All (${_leaderboardTab == 0 ? songs.length : artists.length})',
                      style: const TextStyle(
                        color: _amber,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ),
            ],
          );
        },
      ),
    );
  }
}

class _SectionHeader extends StatelessWidget {
  const _SectionHeader({required this.title, required this.subtitle});

  final String title;
  final String subtitle;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(title, style: OledTokens.sectionHeader),
        const SizedBox(height: 2),
        Text(subtitle, style: OledTokens.microLabel),
      ],
    );
  }
}

class _DarkGlassPanel extends StatelessWidget {
  const _DarkGlassPanel({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: const Color(0xFF18181B),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: OledTheme.hairlineColor),
      ),
      child: child,
    );
  }
}

class _MetricTile extends StatelessWidget {
  const _MetricTile({
    required this.label,
    required this.value,
    this.sub,
    this.deltaPercent,
    this.badgeText,
  });

  final String label;
  final String value;
  final String? sub;
  final double? deltaPercent;
  final String? badgeText;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: const Color(0xFF18181B),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: OledTheme.hairlineColor),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: OledTokens.microLabel,
                ),
              ),
              if (badgeText != null && badgeText!.isNotEmpty)
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 6,
                    vertical: 2,
                  ),
                  decoration: BoxDecoration(
                    color: const Color(0xFF09090B),
                    borderRadius: BorderRadius.circular(99),
                    border: Border.all(color: OledTheme.hairlineColor),
                  ),
                  child: Text(
                    badgeText!,
                    style: const TextStyle(
                      fontSize: 10,
                      fontWeight: FontWeight.w700,
                      color: Color(0xFFFBBF24),
                    ),
                  ),
                ),
              if (deltaPercent != null)
                Text(
                  '${deltaPercent! >= 0 ? '▲ +' : '▼ '}${deltaPercent!.toStringAsFixed(0)}%',
                  style: TextStyle(
                    fontSize: 10.5,
                    fontWeight: FontWeight.w700,
                    color: deltaPercent! >= 0
                        ? const Color(0xFF34D399)
                        : Colors.redAccent,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            value,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
              color: Colors.white,
              fontSize: 18,
              fontWeight: FontWeight.w800,
              fontFeatures: [FontFeature.tabularFigures()],
            ),
          ),
          if (sub != null) ...[
            const SizedBox(height: 2),
            Text(
              sub!,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: OledTokens.microLabel.copyWith(fontSize: 10.5),
            ),
          ],
        ],
      ),
    );
  }
}

class _CompactMetricBox extends StatelessWidget {
  const _CompactMetricBox({
    required this.label,
    required this.value,
    this.accent = Colors.white,
  });

  final String label;
  final String value;
  final Color accent;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: const Color(0xFF09090B),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: OledTheme.hairlineColor),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label, style: OledTokens.microLabel.copyWith(fontSize: 10)),
          const SizedBox(height: 2),
          Text(
            value,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: accent,
              fontWeight: FontWeight.w800,
              fontSize: 14,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        ],
      ),
    );
  }
}

class _InlineStatBadge extends StatelessWidget {
  const _InlineStatBadge({
    required this.label,
    required this.value,
    required this.color,
  });

  final String label;
  final String value;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label, style: OledTokens.microLabel.copyWith(fontSize: 11)),
        const SizedBox(height: 2),
        Text(
          value,
          style: TextStyle(
            color: color,
            fontSize: 16,
            fontWeight: FontWeight.w800,
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        ),
      ],
    );
  }
}

class _LabeledProgressBar extends StatelessWidget {
  const _LabeledProgressBar({
    required this.label,
    required this.leftLabel,
    required this.rightLabel,
    required this.ratio,
    required this.leftColor,
    required this.rightColor,
  });

  final String label;
  final String leftLabel;
  final String rightLabel;
  final double ratio;
  final Color leftColor;
  final Color rightColor;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text(leftLabel, style: TextStyle(color: leftColor, fontSize: 11.5, fontWeight: FontWeight.w700)),
            Text(rightLabel, style: TextStyle(color: rightColor, fontSize: 11.5, fontWeight: FontWeight.w700)),
          ],
        ),
        const SizedBox(height: 5),
        ClipRRect(
          borderRadius: BorderRadius.circular(99),
          child: SizedBox(
            height: 8,
            child: Row(
              children: [
                if (ratio > 0)
                  Expanded(
                    flex: (ratio * 100).round().clamp(1, 100),
                    child: Container(color: leftColor),
                  ),
                if (ratio < 1)
                  Expanded(
                    flex: ((1 - ratio) * 100).round().clamp(1, 100),
                    child: Container(color: rightColor.withValues(alpha: 0.35)),
                  ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

class _FunnelRow extends StatelessWidget {
  const _FunnelRow({
    required this.label,
    required this.count,
    required this.max,
    required this.color,
  });

  final String label;
  final int count;
  final int max;
  final Color color;

  @override
  Widget build(BuildContext context) {
    final pct = max > 0 ? (count / max).clamp(0.0, 1.0) : 0.0;
    return Row(
      children: [
        SizedBox(
          width: 78,
          child: Text(label, style: OledTokens.microLabel.copyWith(fontSize: 11)),
        ),
        Expanded(
          child: ClipRRect(
            borderRadius: BorderRadius.circular(99),
            child: LinearProgressIndicator(
              minHeight: 7,
              value: pct,
              backgroundColor: const Color(0xFF09090B),
              valueColor: AlwaysStoppedAnimation<Color>(color),
            ),
          ),
        ),
        const SizedBox(width: 8),
        SizedBox(
          width: 34,
          child: Text(
            '$count',
            textAlign: TextAlign.right,
            style: OledTokens.microLabel.copyWith(
              color: Colors.white,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        ),
      ],
    );
  }
}

class _Heatmap84Grid extends StatelessWidget {
  const _Heatmap84Grid({
    required this.cells,
    this.selectedDayKey,
    required this.onSelect,
  });

  final List<HeatmapDayCell> cells;
  final String? selectedDayKey;
  final ValueChanged<HeatmapDayCell> onSelect;

  @override
  Widget build(BuildContext context) {
    if (cells.isEmpty) return const SizedBox.shrink();
    const cols = 12;
    const rows = 7;
    return Column(
      children: [
        for (var r = 0; r < rows; r++) ...[
          Row(
            children: [
              for (var c = 0; c < cols; c++) ...[
                Expanded(
                  child: Builder(
                    builder: (context) {
                      final idx = c * rows + r;
                      if (idx >= cells.length) return const SizedBox.shrink();
                      final cell = cells[idx];
                      final isSel = cell.dayKey == selectedDayKey;
                      final color = cell.plays == 0
                          ? const Color(0xFF09090B)
                          : Color.lerp(
                              const Color(0xFF064E3B),
                              const Color(0xFF34D399),
                              cell.intensity.clamp(0.25, 1.0),
                            )!;
                      return GestureDetector(
                        onTap: () => onSelect(cell),
                        child: AspectRatio(
                          aspectRatio: 1,
                          child: Container(
                            margin: const EdgeInsets.all(2),
                            decoration: BoxDecoration(
                              color: color,
                              borderRadius: BorderRadius.circular(3.5),
                              border: Border.all(
                                color: isSel
                                    ? const Color(0xFFFBBF24)
                                    : Colors.white.withValues(alpha: 0.06),
                                width: isSel ? 1.5 : 0.6,
                              ),
                            ),
                          ),
                        ),
                      );
                    },
                  ),
                ),
              ],
            ],
          ),
        ],
      ],
    );
  }
}

class _CircadianClockPainter extends CustomPainter {
  const _CircadianClockPainter({
    required this.hourlyMinutes,
    required this.peakHour,
  });

  final List<double> hourlyMinutes;
  final int peakHour;

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    final outerRadius = math.min(size.width, size.height) / 2 - 12;
    final innerRadius = outerRadius * 0.36;

    final maxVal = hourlyMinutes.isEmpty
        ? 1.0
        : math.max(1.0, hourlyMinutes.reduce(math.max));

    final bgRing = Paint()
      ..color = Colors.white.withValues(alpha: 0.08)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1;
    canvas.drawCircle(center, outerRadius, bgRing);
    canvas.drawCircle(center, innerRadius, bgRing);

    for (var h = 0; h < 24; h++) {
      final angle = -math.pi / 2 + (h / 24.0) * 2 * math.pi;
      final ratio = h < hourlyMinutes.length
          ? (hourlyMinutes[h] / maxVal).clamp(0.0, 1.0)
          : 0.0;
      final rEnd = innerRadius + (outerRadius - innerRadius) * math.max(0.08, ratio);
      final p = Paint()
        ..color = h == peakHour
            ? const Color(0xFFFBBF24)
            : (ratio > 0
                  ? const Color(0xFF34D399).withValues(
                      alpha: 0.35 + 0.65 * ratio,
                    )
                  : Colors.white.withValues(alpha: 0.09))
        ..strokeCap = StrokeCap.round
        ..strokeWidth = 4.2;
      canvas.drawLine(
        Offset(
          center.dx + math.cos(angle) * innerRadius,
          center.dy + math.sin(angle) * innerRadius,
        ),
        Offset(
          center.dx + math.cos(angle) * rEnd,
          center.dy + math.sin(angle) * rEnd,
        ),
        p,
      );
    }

    const labelHours = [0, 6, 12, 18];
    for (final h in labelHours) {
      final angle = -math.pi / 2 + (h / 24.0) * 2 * math.pi;
      final tp = TextPainter(
        text: TextSpan(
          text: h.toString().padLeft(2, '0'),
          style: const TextStyle(
            color: Colors.white54,
            fontSize: 9.5,
            fontWeight: FontWeight.w700,
          ),
        ),
        textDirection: ui.TextDirection.ltr,
      )..layout();
      final pos = Offset(
        center.dx + math.cos(angle) * (outerRadius + 8) - tp.width / 2,
        center.dy + math.sin(angle) * (outerRadius + 8) - tp.height / 2,
      );
      tp.paint(canvas, pos);
    }
  }

  @override
  bool shouldRepaint(covariant _CircadianClockPainter oldDelegate) =>
      oldDelegate.peakHour != peakHour ||
      oldDelegate.hourlyMinutes != hourlyMinutes;
}


class WrappedStoryViewerScreen extends ConsumerStatefulWidget {
  const WrappedStoryViewerScreen({super.key, this.initialEditionKey});

  final String? initialEditionKey;

  @override
  ConsumerState<WrappedStoryViewerScreen> createState() =>
      _WrappedStoryViewerScreenState();
}

class _WrappedStoryViewerScreenState
    extends ConsumerState<WrappedStoryViewerScreen> {
  final GlobalKey _posterKey = GlobalKey();
  late String _editionKey;
  int _slideIndex = 0;
  bool _savingPlaylist = false;
  bool _savedPlaylist = false;
  bool _exportingCard = false;

  static const int _totalSlides = 6;

  @override
  void initState() {
    super.initState();
    _editionKey =
        widget.initialEditionKey ?? WrappedEngine.currentActiveEdition().key;
  }

  void _next() {
    if (_slideIndex < _totalSlides - 1) {
      setState(() => _slideIndex += 1);
    } else {
      Navigator.of(context).maybePop();
    }
  }

  void _prev() {
    if (_slideIndex > 0) {
      setState(() => _slideIndex -= 1);
    }
  }

  Future<void> _savePlaylist(WrappedReport report) async {
    if (_savingPlaylist || _savedPlaylist || report.wrappedPlaylist.isEmpty) {
      return;
    }
    setState(() => _savingPlaylist = true);
    try {
      final dao = ref.read(libraryDaoProvider);
      final tracksDao = ref.read(tracksDaoProvider);
      final playlistId = 'wrapped_${report.edition.key}';
      await tracksDao.upsertTracks(report.wrappedPlaylist);
      await dao.upsertPlaylist(
        id: playlistId,
        name: report.edition.playlistTitle,
        description: 'Your ${report.edition.shortLabel} anthems',
        artworkUrl: report.wrappedPlaylist.first.artworkUrl,
      );
      await dao.replacePlaylistTracks(
        playlistId: playlistId,
        trackIds: report.wrappedPlaylist.map((t) => t.id).toList(),
      );
      ref.invalidate(playlistsStreamProvider);
      if (mounted) {
        setState(() => _savedPlaylist = true);
        ScaffoldMessenger.maybeOf(context)?.showSnackBar(
          SnackBar(content: Text('Saved "${report.edition.playlistTitle}"')),
        );
      }
    } finally {
      if (mounted) setState(() => _savingPlaylist = false);
    }
  }

  Future<void> _exportPoster() async {
    if (_exportingCard) return;
    setState(() => _exportingCard = true);
    try {
      final boundary =
          _posterKey.currentContext?.findRenderObject()
              as RenderRepaintBoundary?;
      if (boundary == null) return;
      final image = await boundary.toImage(pixelRatio: 3.0);
      final byteData = await image.toByteData(format: ui.ImageByteFormat.png);
      image.dispose();
      if (byteData == null) return;

      final tmp = await getTemporaryDirectory();
      final dir = Directory(p.join(tmp.path, 'share_cards'));
      if (!await dir.exists()) await dir.create(recursive: true);
      final file = File(
        p.join(dir.path, 'melo_wrapped_$_editionKey.png'),
      );
      await file.writeAsBytes(byteData.buffer.asUint8List(), flush: true);

      await SharePlus.instance.share(
        ShareParams(
          files: [XFile(file.path)],
          fileNameOverrides: const ['melo-wrapped.png'],
        ),
      );
    } catch (_) {
    } finally {
      if (mounted) setState(() => _exportingCard = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final reportAsync = ref.watch(wrappedReportProvider(_editionKey));
    final username = ref.watch(usernameProvider).valueOrNull ?? 'You';

    return Scaffold(
      backgroundColor: const Color(0xFF09090B),
      body: SafeArea(
        child: reportAsync.when(
          loading: () => const Center(
            child: CircularProgressIndicator(color: Colors.white),
          ),
          error: (_, _) => const Center(
            child: Text('Could not open Wrapped right now.'),
          ),
          data: (report) {
            return GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTapUp: (details) {
                if (_slideIndex >= 4) return;
                final width = MediaQuery.sizeOf(context).width;
                if (details.localPosition.dx < width * 0.35) {
                  _prev();
                } else {
                  _next();
                }
              },
              child: Container(
                decoration: const BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                    colors: [
                      Color(0xFF18181B),
                      Color(0xFF0F1715),
                      Color(0xFF09090B),
                    ],
                  ),
                ),
                child: Column(
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(14, 10, 14, 6),
                      child: Column(
                        children: [
                          Row(
                            children: [
                              for (var i = 0; i < _totalSlides; i++)
                                Expanded(
                                  child: Container(
                                    height: 3,
                                    margin: const EdgeInsets.symmetric(
                                      horizontal: 2,
                                    ),
                                    decoration: BoxDecoration(
                                      color: i <= _slideIndex
                                          ? Colors.white
                                          : Colors.white24,
                                      borderRadius: BorderRadius.circular(4),
                                    ),
                                  ),
                                ),
                            ],
                          ),
                          const SizedBox(height: 10),
                          Row(
                            children: [
                              Text(
                                report.edition.playlistTitle,
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontWeight: FontWeight.w800,
                                  fontSize: 13,
                                ),
                              ),
                              const Spacer(),
                              IconButton(
                                icon: const Icon(
                                  Icons.close_rounded,
                                  color: Colors.white,
                                ),
                                onPressed: () => Navigator.of(context).maybePop(),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                    Expanded(
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 24),
                        child: Center(
                          child: _buildSlideContent(report, username),
                        ),
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(20, 8, 20, 18),
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          IconButton(
                            onPressed: _slideIndex > 0 ? _prev : null,
                            icon: const Icon(Icons.chevron_left_rounded),
                            color: Colors.white,
                          ),
                          Text(
                            '${_slideIndex + 1} / $_totalSlides',
                            style: const TextStyle(
                              color: Colors.white70,
                              fontSize: 12,
                              fontFeatures: [FontFeature.tabularFigures()],
                            ),
                          ),
                          IconButton(
                            onPressed: _next,
                            icon: const Icon(Icons.chevron_right_rounded),
                            color: Colors.white,
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            );
          },
        ),
      ),
    );
  }

  Widget _buildSlideContent(WrappedReport report, String username) {
    switch (_slideIndex) {
      case 0:
        return Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.access_time_filled_rounded, size: 52, color: Colors.white),
            const SizedBox(height: 16),
            Text(report.edition.label, style: const TextStyle(color: Color(0xFFFBBF24), fontWeight: FontWeight.w700)),
            const SizedBox(height: 12),
            Text(
              '${report.totalMinutes} mins',
              style: const TextStyle(color: Colors.white, fontSize: 44, fontWeight: FontWeight.w900),
            ),
            const SizedBox(height: 8),
            Text(
              '${report.totalHours} hours · ${report.longestStreakDays}-day longest streak',
              style: const TextStyle(color: Colors.white70, fontSize: 15),
            ),
          ],
        );
      case 1:
        final top = report.topArtists.isNotEmpty ? report.topArtists.first : null;
        return Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text('TOP ARTISTS', style: TextStyle(color: Color(0xFF34D399), fontWeight: FontWeight.w800, letterSpacing: 1.5)),
            const SizedBox(height: 14),
            Text(
              top?.name ?? 'Your Favorite Artists',
              textAlign: TextAlign.center,
              style: const TextStyle(color: Colors.white, fontSize: 30, fontWeight: FontWeight.w900),
            ),
            const SizedBox(height: 18),
            for (var i = 0; i < report.topArtists.length; i++)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Row(
                  children: [
                    Text('#${i + 1} ', style: const TextStyle(color: Colors.white70, fontWeight: FontWeight.w700)),
                    Expanded(
                      child: Text(report.topArtists[i].name, style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w700)),
                    ),
                    Text('${report.topArtists[i].minutesStreamed}m', style: const TextStyle(color: Color(0xFF34D399), fontWeight: FontWeight.w600)),
                  ],
                ),
              ),
          ],
        );
      case 2:
        final anthem = report.topTracks.isNotEmpty ? report.topTracks.first : null;
        return Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text('#1 ANTHEM', style: TextStyle(color: Color(0xFFFBBF24), fontWeight: FontWeight.w800, letterSpacing: 1.5)),
            const SizedBox(height: 14),
            if (anthem != null) ...[
              TrackArtwork(artworkUrl: anthem.track.artworkUrl, size: 120, radius: 20),
              const SizedBox(height: 14),
              Text(anthem.track.title, textAlign: TextAlign.center, style: const TextStyle(color: Colors.white, fontSize: 22, fontWeight: FontWeight.w900)),
              Text(anthem.track.artist, style: const TextStyle(color: Colors.white70, fontSize: 14)),
            ],
            if (report.biggestObsession != null) ...[
              const SizedBox(height: 18),
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: Colors.white.withValues(alpha: 0.08),
                  borderRadius: BorderRadius.circular(14),
                ),
                child: Text(
                  'Biggest 7-Day Obsession: ${report.biggestObsession!.track.title} (${report.biggestObsession!.playsInSevenDays}x)',
                  textAlign: TextAlign.center,
                  style: const TextStyle(color: Colors.white, fontSize: 13, fontWeight: FontWeight.w600),
                ),
              ),
            ],
          ],
        );
      case 3:
        return Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(report.personaTitle, textAlign: TextAlign.center, style: const TextStyle(color: Colors.white, fontSize: 28, fontWeight: FontWeight.w900)),
            const SizedBox(height: 10),
            Text(report.personaDescription, textAlign: TextAlign.center, style: const TextStyle(color: Colors.white70, fontSize: 14)),
            const SizedBox(height: 20),
            Text('Top Language: ${report.topLanguage}', style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w700)),
            const SizedBox(height: 6),
            Text('Peak Window: ${report.peakWindow}', style: const TextStyle(color: Colors.white70)),
            const SizedBox(height: 6),
            Text('Offline Library: ${report.offlineSharePercent}%', style: const TextStyle(color: Colors.white70)),
            if (report.wavelengthSessions > 0) ...[
              const SizedBox(height: 6),
              Text('Wavelength Sessions: ${report.wavelengthSessions}', style: const TextStyle(color: Color(0xFF34D399))),
            ],
          ],
        );
      case 4:
        return Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(report.edition.playlistTitle, textAlign: TextAlign.center, style: const TextStyle(color: Colors.white, fontSize: 22, fontWeight: FontWeight.w900)),
            const SizedBox(height: 6),
            Text('${report.wrappedPlaylist.length} songs ready to replay', style: const TextStyle(color: Colors.white70)),
            const SizedBox(height: 16),
            Row(
              children: [
                Expanded(
                  child: FilledButton.icon(
                    onPressed: report.wrappedPlaylist.isEmpty
                        ? null
                        : () => unawaited(
                              ref.read(audioHandlerProvider).playQueue(
                                report.wrappedPlaylist,
                                initialIndex: 0,
                              ),
                            ),
                    style: FilledButton.styleFrom(backgroundColor: Colors.white, foregroundColor: Colors.black),
                    icon: const Icon(Icons.play_arrow_rounded),
                    label: const Text('Play All'),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: () => unawaited(_savePlaylist(report)),
                    style: OutlinedButton.styleFrom(foregroundColor: Colors.white, side: const BorderSide(color: Colors.white38)),
                    icon: Icon(_savedPlaylist ? Icons.check_rounded : Icons.bookmark_add_outlined),
                    label: Text(_savedPlaylist ? 'Saved' : 'Save'),
                  ),
                ),
              ],
            ),
          ],
        );
      default:
        final topTrack = report.topTracks.isNotEmpty ? report.topTracks.first.track : null;
        final topArtist = report.topArtists.isNotEmpty ? report.topArtists.first.name : 'Various Artists';
        return Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            RepaintBoundary(
              key: _posterKey,
              child: Container(
                width: 300,
                padding: const EdgeInsets.all(22),
                decoration: BoxDecoration(
                  gradient: const LinearGradient(
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                    colors: [Color(0xFF18181B), Color(0xFF09090B)],
                  ),
                  borderRadius: BorderRadius.circular(24),
                  border: Border.all(
                    color: const Color(0xFFFBBF24).withValues(alpha: 0.35),
                  ),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(report.edition.playlistTitle.toUpperCase(), style: const TextStyle(color: Color(0xFF34D399), fontSize: 11, fontWeight: FontWeight.w800, letterSpacing: 1.2)),
                    const SizedBox(height: 4),
                    Text('$username\'s Era', style: const TextStyle(color: Colors.white, fontSize: 22, fontWeight: FontWeight.w900)),
                    const SizedBox(height: 16),
                    Text('${report.totalMinutes} mins · ${report.longestStreakDays}d streak', style: const TextStyle(color: Colors.white, fontSize: 16, fontWeight: FontWeight.w800)),
                    const SizedBox(height: 12),
                    Text('#1 Anthem: ${topTrack?.title ?? 'Top Song'}', maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: Colors.white70, fontSize: 13)),
                    Text('#1 Artist: $topArtist', maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: Colors.white70, fontSize: 13)),
                    const SizedBox(height: 12),
                    Text(report.personaTitle, style: const TextStyle(color: Color(0xFFFBBF24), fontWeight: FontWeight.w800)),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 16),
            FilledButton.icon(
              onPressed: _exportingCard ? null : () => unawaited(_exportPoster()),
              style: FilledButton.styleFrom(backgroundColor: Colors.white, foregroundColor: Colors.black),
              icon: const Icon(Icons.ios_share_rounded),
              label: Text(_exportingCard ? 'Preparing...' : 'Share Story Card'),
            ),
          ],
        );
    }
  }
}
