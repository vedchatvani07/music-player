import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../audio/audio_providers.dart';
import '../../audio/solstice_planner.dart';
import '../../core/theme/oled_tokens.dart';
import '../../data/models/lyric_models.dart';
import '../../data/models/track.dart';
import '../../data/services/discovery_language_guard.dart';
import '../../data/services/discovery_paradise_service.dart';
import '../../theme/oled_theme.dart';
import '../../widgets/melo_shell.dart';
import '../../widgets/track_artwork.dart';
import '../../widgets/track_options_sheet.dart';
import '../lyrics/lyric_style_id.dart';
import '../player/now_playing_screen.dart';
import '../visualizer/living_cover/living_cover_view.dart';
import 'dig_feed_controller.dart';
import 'unheard_tuner_bar.dart';

/// Clean typography-focused lyric motion mode mapped from the user's active
/// [LyricStyleId], excluding heavy full-scene styles such as `ship`.
enum _DigLyricMotion {
  kineticGlow,
  editorialMinimal,
  wordSlide,
  softFocus,
}

_DigLyricMotion _resolveDigLyricMotion(LyricStyleId style) {
  return switch (style) {
    LyricStyleId.nativeDesign || LyricStyleId.redacted => _DigLyricMotion.editorialMinimal,
    LyricStyleId.splitFlap || LyricStyleId.gravityDrop || LyricStyleId.codestyle => _DigLyricMotion.wordSlide,
    LyricStyleId.glassLens || LyricStyleId.visual => _DigLyricMotion.softFocus,
    // Heavy scene styles (ship, branches, web, constellation, hyperspace, codestyleVisual)
    // fall back to crisp monochrome Kinetic Word-Glow tailored for Reels.
    _ => _DigLyricMotion.kineticGlow,
  };
}

/// Full-screen vertical Reels discovery tab (`Dig`, branch `1`).
///
/// Features:
/// - Instant single-tap pause/resume (`0ms`) + `230ms` double-tap revert & isolated
///   120fps heart burst / play-pause pulse widgets (zero card `setState` on tap).
/// - Single-source `showAddToPlaylistSheet` & `showTrackOptionsSheet` actions
///   (zero clipped popup menus).
/// - Clean animated lyrics synced strictly on full streams; hides the Lyrics
///   button completely when a song has no lyrics.
/// - Auto-Scroll pill toggle with smooth `360ms` `Curves.easeOutCubic` advance.
/// - Pauses `LivingCoverView` while dragging for stutter-free 120fps scrolling.
class DigReelsScreen extends ConsumerStatefulWidget {
  const DigReelsScreen({super.key});

  @override
  ConsumerState<DigReelsScreen> createState() => _DigReelsScreenState();
}

class _DigReelsScreenState extends ConsumerState<DigReelsScreen>
    with WidgetsBindingObserver {
  late final PageController _pageController = PageController();
  late final DigFeedController _controller;
  final Set<String> _precachedUrls = <String>{};
  final ValueNotifier<bool> _isDraggingNotifier = ValueNotifier<bool>(false);
  bool _lastBranchActive = false;
  bool _pendingAutoAdvance = false;

  static const List<({String label, UnheardTunerQuery query})> _vibeChips = [
    (
      label: 'For You',
      query: UnheardTunerQuery(
        language: DiscoveryLanguage.any,
        era: DiscoveryEra.any,
        limit: 12,
      ),
    ),
    (
      label: 'Hindi + Indie',
      query: UnheardTunerQuery(
        language: DiscoveryLanguage.hindi,
        moods: <String>['Indie'],
        era: DiscoveryEra.any,
        limit: 12,
      ),
    ),
    (
      label: 'English',
      query: UnheardTunerQuery(
        language: DiscoveryLanguage.english,
        era: DiscoveryEra.any,
        limit: 12,
      ),
    ),
    (
      label: 'Punjabi',
      query: UnheardTunerQuery(
        language: DiscoveryLanguage.punjabi,
        era: DiscoveryEra.any,
        limit: 12,
      ),
    ),
    (
      label: 'Deep Cuts',
      query: UnheardTunerQuery(
        language: DiscoveryLanguage.any,
        era: DiscoveryEra.deepCuts,
        limit: 12,
      ),
    ),
  ];

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _controller = ref.read(digFeedControllerProvider.notifier);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final branch = ref.read(activeShellBranchIndexProvider);
      _syncBranchActive(branch == 1);
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _isDraggingNotifier.dispose();
    _pageController.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.inactive ||
        state == AppLifecycleState.detached) {
      unawaited(_controller.pauseAndStopAll());
    } else if (state == AppLifecycleState.resumed && _lastBranchActive) {
      unawaited(_controller.setTabActive(true));
    }
  }

  void _syncBranchActive(bool isActive) {
    final seeded = isActive ? ref.read(digSeedCandidatesProvider) : null;
    final tunedQuery = ref.read(unheardTunerQueryProvider);
    final activeKey = ref.read(digFeedControllerProvider).activeQuery.cacheProfileKey;
    final queryDiffers = tunedQuery.cacheProfileKey != activeKey;

    if (isActive == _lastBranchActive && seeded == null && !queryDiffers) {
      return;
    }
    _lastBranchActive = isActive;
    if (isActive) {
      if (seeded != null) {
        ref.read(digSeedCandidatesProvider.notifier).state = null;
      }
      unawaited(
        _controller.setTabActive(
          true,
          seededCandidates: seeded,
          seededQuery: (seeded != null || queryDiffers) ? tunedQuery : null,
        ),
      );
      if ((seeded != null || queryDiffers) && _pageController.hasClients) {
        _pageController.jumpToPage(0);
      }
    } else {
      unawaited(_controller.setTabActive(false));
    }
  }

  void _precacheUpcomingArt(
    List<DiscoveryTrackCandidate> deck,
    int currentIndex,
  ) {
    for (final offset in const [1, 2]) {
      final idx = currentIndex + offset;
      if (idx < 0 || idx >= deck.length) continue;
      final url = deck[idx].track.artworkUrl?.trim();
      if (url == null || url.isEmpty || !_precachedUrls.add(url)) continue;
      unawaited(precacheImage(NetworkImage(url), context).catchError((_) {}));
    }
  }

  Future<void> _openTunerSheet() async {
    final activeQuery = ref.read(digFeedControllerProvider).activeQuery;
    await showUnheardTunerSheet(
      context,
      initialLanguage: activeQuery.language,
      initialEra: activeQuery.era,
      initialArtistScope: activeQuery.artistScope,
      initialMoods: activeQuery.moods,
      initialSeedArtists: activeQuery.seedArtists,
    );
  }

  Future<void> _handlePlayFull(DiscoveryTrackCandidate candidate) async {
    HapticFeedback.mediumImpact();
    await _controller.playFullTrack(candidate);
    if (!mounted) return;
    unawaited(showNowPlayingScreen(context));
  }

  Future<void> _handleToggleLike(
    DiscoveryTrackCandidate candidate, {
    required bool onlyIfNotLiked,
  }) async {
    final favIds = ref.read(favoriteTrackIdsProvider);
    final isAlreadyLiked = favIds.contains(candidate.track.id);
    if (onlyIfNotLiked && isAlreadyLiked) {
      _controller.recordPositiveSignal(candidate.track);
      return;
    }
    final liked = await ref
        .read(libraryDaoProvider)
        .ensureTrackAndToggleFavorite(candidate.track);
    if (liked) {
      _controller.recordPositiveSignal(candidate.track);
    }
  }

  void _handleOpenArtist(Track track) {
    final cleanName = track.artist.trim();
    if (cleanName.isEmpty) return;
    unawaited(_controller.pauseAndStopAll());
    final encoded = Uri.encodeComponent(cleanName);
    context.push(
      '/artist/$encoded?name=$encoded',
      extra: <String, dynamic>{
        'name': cleanName,
        if (track.artworkUrl != null) 'artworkUrl': track.artworkUrl,
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    ref.listen<int>(activeShellBranchIndexProvider, (_, next) {
      _syncBranchActive(next == 1);
    });
    ref.listen<List<DiscoveryTrackCandidate>?>(digSeedCandidatesProvider, (
      _,
      next,
    ) {
      if (next != null &&
          next.isNotEmpty &&
          ref.read(activeShellBranchIndexProvider) == 1) {
        ref.read(digSeedCandidatesProvider.notifier).state = null;
        final tuned = ref.read(unheardTunerQueryProvider);
        unawaited(_controller.applySeededDeck(next, query: tuned));
        if (_pageController.hasClients) {
          _pageController.jumpToPage(0);
        }
      }
    });
    ref.listen<UnheardTunerQuery>(unheardTunerQueryProvider, (prev, next) {
      if (prev?.cacheProfileKey == next.cacheProfileKey) return;
      final scaled = next.copyWith(limit: 12);
      if (ref.read(digFeedControllerProvider).activeQuery.cacheProfileKey ==
          scaled.cacheProfileKey) {
        return;
      }
      unawaited(
        _controller.applyQuery(
          scaled,
          vibeLabel: DigFeedController.labelForQuery(scaled),
        ),
      );
      if (_pageController.hasClients) {
        _pageController.jumpToPage(0);
      }
    });
    ref.listen<int>(
      digFeedControllerProvider.select((s) => s.autoAdvanceNonce),
      (prev, next) {
        if (prev == next || !_pageController.hasClients) return;
        final feed = ref.read(digFeedControllerProvider);
        final nextIdx = feed.currentIndex + 1;
        if (nextIdx >= feed.deck.length) return;
        _pendingAutoAdvance = true;
        unawaited(
          _pageController.animateToPage(
            nextIdx,
            duration: const Duration(milliseconds: 360),
            curve: Curves.easeOutCubic,
          ),
        );
      },
    );

    final feed = ref.watch(digFeedControllerProvider);
    final lyricPrefs = ref.watch(lyricStyleControllerProvider);
    final lyricMotion = lyricPrefs.selectionMode == LyricSelectionMode.fixed
        ? _resolveDigLyricMotion(lyricPrefs.fixedStyle)
        : _DigLyricMotion.kineticGlow;
    final isOffline = ref.watch(downloadedOnlyModeProvider);
    final favIds = ref.watch(favoriteTrackIdsProvider);
    final bottomNavClearance = MediaQuery.paddingOf(context).bottom + 82;
    if (feed.deck.isNotEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        _precacheUpcomingArt(feed.deck, feed.currentIndex);
      });
    }

    Map<String, SolsticeTrackProfile> solsticeProfiles = const {};
    try {
      solsticeProfiles =
          ref.read(audioHandlerProvider).cachedSolsticeProfilesSnapshot();
    } catch (_) {}

    return Scaffold(
      backgroundColor: OledTokens.oledBlack,
      body: Stack(
        children: [
          if (isOffline && feed.deck.isEmpty)
            _DigOfflineView(onGoDownloads: () => context.go('/library'))
          else if (feed.isInitialLoading && feed.deck.isEmpty)
            const _DigLoadingView()
          else if (feed.deck.isEmpty)
            _DigEmptyView(
              onRetry: () => unawaited(_controller.bootstrapInitialDeck()),
            )
          else
            NotificationListener<ScrollNotification>(
              onNotification: (notification) {
                if (notification is ScrollStartNotification &&
                    !_isDraggingNotifier.value) {
                  _isDraggingNotifier.value = true;
                } else if (notification is ScrollEndNotification &&
                    _isDraggingNotifier.value) {
                  _isDraggingNotifier.value = false;
                }
                return false;
              },
              child: PageView.builder(
                controller: _pageController,
                scrollDirection: Axis.vertical,
                physics: const BouncingScrollPhysics(
                  parent: AlwaysScrollableScrollPhysics(),
                ),
                itemCount: feed.deck.length,
                onPageChanged: (index) {
                  final auto = _pendingAutoAdvance;
                  _pendingAutoAdvance = false;
                  unawaited(
                    _controller.onPageChanged(index, isAutoAdvance: auto),
                  );
                },
                itemBuilder: (context, index) {
                  final candidate = feed.deck[index];
                  final isCurrent = index == feed.currentIndex;
                  final meta = feed.metaByTrackId[candidate.track.id];
                  final isLiked = favIds.contains(candidate.track.id);
                  return _DigReelCard(
                    candidate: candidate,
                    meta: meta,
                    lyricMotion: lyricMotion,
                    solsticeProfile: solsticeProfiles[candidate.track.id],
                    isCurrent: isCurrent,
                    isPlaying: isCurrent && feed.isPlaying,
                    isDraggingListenable: _isDraggingNotifier,
                    lyricsEnabled: feed.lyricsEnabled,
                    positionMs: isCurrent ? feed.activePositionMs : 0,
                    hookProgress: isCurrent ? feed.hookProgress : 0.0,
                    isLiked: isLiked,
                    bottomClearance: bottomNavClearance,
                    onToggleSingleTapPause: () => _controller.toggleUserPause(),
                    onDoubleTapLike: () => unawaited(
                      _handleToggleLike(candidate, onlyIfNotLiked: true),
                    ),
                    onTapLike: () {
                      HapticFeedback.lightImpact();
                      unawaited(
                        _handleToggleLike(candidate, onlyIfNotLiked: false),
                      );
                    },
                    onTapQueue: () {
                      HapticFeedback.selectionClick();
                      _controller.recordPositiveSignal(candidate.track);
                      unawaited(
                        ref
                            .read(audioHandlerProvider)
                            .enqueueTrack(candidate.track),
                      );
                      showMeloNotice(
                        ScaffoldMessenger.maybeOf(context),
                        'Added to queue',
                      );
                    },
                    onTapSaveToPlaylist: () {
                      HapticFeedback.selectionClick();
                      _controller.recordPositiveSignal(candidate.track);
                      unawaited(
                        showAddToPlaylistSheet(
                          context,
                          ref,
                          candidate.track,
                          messenger: ScaffoldMessenger.maybeOf(context),
                        ),
                      );
                    },
                    onTapPlayFull: () => unawaited(_handlePlayFull(candidate)),
                    onTapToggleLyrics: () {
                      HapticFeedback.selectionClick();
                      _controller.toggleLyrics();
                    },
                    onTapMore: () {
                      HapticFeedback.selectionClick();
                      unawaited(
                        showTrackOptionsSheet(
                          context,
                          ref,
                          candidate.track,
                          onWrongLanguage: () async {
                            await _controller.dismissAndRemoveCurrent(
                              'wrong_language',
                            );
                            if (!mounted) return;
                            _syncPageControllerAfterDismiss();
                            if (context.mounted) {
                              showMeloNotice(
                                ScaffoldMessenger.maybeOf(context),
                                'Hidden from Discovery',
                              );
                            }
                          },
                          onDiscoveryNotInterested: () async {
                            await _controller.dismissAndRemoveCurrent(
                              'not_interested',
                            );
                            if (!mounted) return;
                            _syncPageControllerAfterDismiss();
                            if (context.mounted) {
                              showMeloNotice(
                                ScaffoldMessenger.maybeOf(context),
                                'Noted — tuning away',
                              );
                            }
                          },
                        ),
                      );
                    },
                    onTapArtist: () => _handleOpenArtist(candidate.track),
                  );
                },
              ),
            ),

          // Top Floating Vibe Chips + Auto Pill + Tune Button
          Positioned(
            top: 0,
            left: 0,
            right: 0,
            child: SafeArea(
              bottom: false,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
                child: Row(
                  children: [
                    Expanded(
                      child: SizedBox(
                        height: 34,
                        child: ListView.separated(
                          scrollDirection: Axis.horizontal,
                          itemCount: _vibeChips.length,
                          separatorBuilder: (_, _) => const SizedBox(width: 6),
                          itemBuilder: (context, idx) {
                            final chip = _vibeChips[idx];
                            final selected = feed.activeVibeLabel == chip.label;
                            return GestureDetector(
                              onTap: () {
                                HapticFeedback.selectionClick();
                                final isSame =
                                    ref
                                        .read(unheardTunerQueryProvider)
                                        .cacheProfileKey ==
                                    chip.query.cacheProfileKey;
                                if (!isSame) {
                                  ref
                                      .read(unheardTunerQueryProvider.notifier)
                                      .state = chip.query;
                                } else {
                                  unawaited(
                                    _controller.applyQuery(
                                      chip.query,
                                      vibeLabel: chip.label,
                                    ),
                                  );
                                  if (_pageController.hasClients) {
                                    _pageController.jumpToPage(0);
                                  }
                                }
                              },
                              child: Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 12,
                                  vertical: 6,
                                ),
                                alignment: Alignment.center,
                                decoration: BoxDecoration(
                                  color: selected
                                      ? Colors.white
                                      : const Color(0x990A0A0C),
                                  borderRadius: BorderRadius.circular(999),
                                  border: Border.all(
                                    color: selected
                                        ? Colors.white
                                        : Colors.white.withValues(alpha: 0.16),
                                  ),
                                ),
                                child: Text(
                                  chip.label,
                                  style: TextStyle(
                                    fontSize: 12,
                                    fontWeight: FontWeight.w600,
                                    color: selected
                                        ? OledTokens.oledBlack
                                        : Colors.white,
                                  ),
                                ),
                              ),
                            );
                          },
                        ),
                      ),
                    ),
                    const SizedBox(width: 6),
                    GestureDetector(
                      onTap: () {
                        HapticFeedback.selectionClick();
                        unawaited(_controller.toggleAutoScroll());
                      },
                      child: Container(
                        height: 34,
                        padding: const EdgeInsets.symmetric(horizontal: 10),
                        alignment: Alignment.center,
                        decoration: BoxDecoration(
                          color: feed.autoScrollEnabled
                              ? Colors.white
                              : const Color(0x990A0A0C),
                          borderRadius: BorderRadius.circular(999),
                          border: Border.all(
                            color: feed.autoScrollEnabled
                                ? Colors.white
                                : Colors.white.withValues(alpha: 0.16),
                          ),
                        ),
                        child: Text(
                          'Auto',
                          style: TextStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w700,
                            color: feed.autoScrollEnabled
                                ? OledTokens.oledBlack
                                : Colors.white,
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 6),
                    Material(
                      color: const Color(0x990A0A0C),
                      shape: CircleBorder(
                        side: BorderSide(
                          color: Colors.white.withValues(alpha: 0.16),
                        ),
                      ),
                      clipBehavior: Clip.antiAlias,
                      child: IconButton(
                        tooltip: 'Tune',
                        visualDensity: VisualDensity.compact,
                        icon: const Icon(
                          Icons.tune_rounded,
                          size: 18,
                          color: Colors.white,
                        ),
                        onPressed: () => unawaited(_openTunerSheet()),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  void _syncPageControllerAfterDismiss() {
    if (!_pageController.hasClients) return;
    final newIdx = ref.read(digFeedControllerProvider).currentIndex;
    if (_pageController.page?.round() != newIdx) {
      _pageController.jumpToPage(newIdx);
    }
  }
}

class _DigReelCard extends StatefulWidget {
  const _DigReelCard({
    required this.candidate,
    required this.meta,
    required this.lyricMotion,
    required this.solsticeProfile,
    required this.isCurrent,
    required this.isPlaying,
    required this.isDraggingListenable,
    required this.lyricsEnabled,
    required this.positionMs,
    required this.hookProgress,
    required this.isLiked,
    required this.bottomClearance,
    required this.onToggleSingleTapPause,
    required this.onDoubleTapLike,
    required this.onTapLike,
    required this.onTapQueue,
    required this.onTapSaveToPlaylist,
    required this.onTapPlayFull,
    required this.onTapToggleLyrics,
    required this.onTapMore,
    required this.onTapArtist,
  });

  final DiscoveryTrackCandidate candidate;
  final DigReelMeta? meta;
  final _DigLyricMotion lyricMotion;
  final SolsticeTrackProfile? solsticeProfile;
  final bool isCurrent;
  final bool isPlaying;
  final ValueListenable<bool> isDraggingListenable;
  final bool lyricsEnabled;
  final int positionMs;
  final double hookProgress;
  final bool isLiked;
  final double bottomClearance;
  final bool Function() onToggleSingleTapPause;
  final VoidCallback onDoubleTapLike;
  final VoidCallback onTapLike;
  final VoidCallback onTapQueue;
  final VoidCallback onTapSaveToPlaylist;
  final VoidCallback onTapPlayFull;
  final VoidCallback onTapToggleLyrics;
  final VoidCallback onTapMore;
  final VoidCallback onTapArtist;

  @override
  State<_DigReelCard> createState() => _DigReelCardState();
}

class _DigReelCardState extends State<_DigReelCard>
    with SingleTickerProviderStateMixin {
  final ValueNotifier<int> _heartBurstNonce = ValueNotifier<int>(0);
  final ValueNotifier<({int nonce, bool playing})> _playPulseNotifier =
      ValueNotifier<({int nonce, bool playing})>((nonce: 0, playing: true));
  int _lastTapEpochMs = 0;
  bool _lastTapWasSingleToggle = false;
  late final AnimationController _vinylSpin = AnimationController(
    vsync: this,
    duration: const Duration(seconds: 12),
  );

  @override
  void initState() {
    super.initState();
    if (widget.isPlaying) {
      _vinylSpin.repeat();
    }
  }

  @override
  void didUpdateWidget(covariant _DigReelCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.isPlaying && !_vinylSpin.isAnimating) {
      _vinylSpin.repeat();
    } else if (!widget.isPlaying && _vinylSpin.isAnimating) {
      _vinylSpin.stop();
    }
  }

  @override
  void dispose() {
    _heartBurstNonce.dispose();
    _playPulseNotifier.dispose();
    _vinylSpin.dispose();
    super.dispose();
  }

  void _handleInstantTap() {
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    final delta = nowMs - _lastTapEpochMs;
    if (delta <= 230 && _lastTapWasSingleToggle) {
      // Revert tap-1 pause toggle immediately so double-tap like never interrupts playback!
      _lastTapWasSingleToggle = false;
      _lastTapEpochMs = 0;
      widget.onToggleSingleTapPause();
      widget.onDoubleTapLike();
      HapticFeedback.mediumImpact();
      _heartBurstNonce.value++;
      return;
    }

    _lastTapEpochMs = nowMs;
    _lastTapWasSingleToggle = true;
    final isNowPlaying = widget.onToggleSingleTapPause();
    HapticFeedback.selectionClick();
    _playPulseNotifier.value = (
      nonce: _playPulseNotifier.value.nonce + 1,
      playing: isNowPlaying,
    );
  }

  String _editorialBadge() {
    final parts = <String>[];
    final cls = widget.candidate.languageVerdict.languageClass;
    if (cls == TrackLanguageClass.hinglish) {
      parts.add('Hinglish');
    } else if (cls == TrackLanguageClass.hindi) {
      parts.add('Hindi');
    } else if (cls == TrackLanguageClass.punjabi ||
        cls == TrackLanguageClass.punjabiMixed) {
      parts.add('Punjabi');
    } else if (cls == TrackLanguageClass.instrumental) {
      parts.add('Instrumental');
    }
    if (widget.candidate.track.releaseYear != null) {
      parts.add('${widget.candidate.track.releaseYear}');
    } else if (widget.candidate.hopDistance >= 2) {
      parts.add('Deep Cut');
    }
    final sp = widget.solsticeProfile;
    if (sp != null && sp.bpm > 0) {
      final bpmStr = '${sp.bpm.round()} BPM';
      parts.add(
        sp.camelotCode != null && sp.camelotCode!.isNotEmpty
            ? '$bpmStr · ${sp.camelotCode}'
            : bpmStr,
      );
    }
    if (parts.isEmpty) return widget.candidate.reasonTag;
    return parts.take(3).join(' · ');
  }

  @override
  Widget build(BuildContext context) {
    final track = widget.candidate.track;
    final meta = widget.meta;
    final palette = meta?.palette;
    final glowColor =
        palette != null ? palette.accent : const Color(0xFF27272A);

    final hasSynced = meta?.isSyncedFullStream ?? false;
    final hasPlain = meta?.plainExcerpt.isNotEmpty ?? false;
    final hasAnyLyrics = hasSynced || hasPlain;

    final showTier1 = widget.lyricsEnabled && hasSynced;
    final showTier2 = !showTier1 && widget.lyricsEnabled && hasPlain;

    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: _handleInstantTap,
      child: Stack(
        fit: StackFit.expand,
        children: [
          // 1. Full-bleed Living Cover backdrop isolated in RepaintBoundary;
          // pauses automatically while dragging for locked 120fps scrolling.
          RepaintBoundary(
            child: ValueListenableBuilder<bool>(
              valueListenable: widget.isDraggingListenable,
              builder: (_, isDragging, _) {
                return LivingCoverView(
                  artworkUrlOverride: track.artworkUrl,
                  isPlayingOverride: widget.isPlaying,
                  paletteOverride: palette,
                  paused: !widget.isCurrent || isDragging || !widget.isPlaying,
                );
              },
            ),
          ),

          // Ambient palette radial glow (30% lighter so album art pops cleanly)
          IgnorePointer(
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: RadialGradient(
                  center: const Alignment(0, -0.1),
                  radius: 0.95,
                  colors: [
                    glowColor.withValues(
                      alpha: showTier1 || showTier2 ? 0.12 : 0.07,
                    ),
                    Colors.transparent,
                  ],
                ),
              ),
            ),
          ),

          // Subtle OLED top/bottom scrims (~30% clearer cover art)
          IgnorePointer(
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [
                    Colors.black.withValues(alpha: 0.38),
                    Colors.black.withValues(
                      alpha: showTier1 || showTier2 ? 0.20 : 0.06,
                    ),
                    Colors.black.withValues(alpha: 0.68),
                  ],
                  stops: const [0.0, 0.48, 1.0],
                ),
              ),
            ),
          ),

          // 2. Center Stage — 3-Tier Visual Display
          Center(
            child: Padding(
              padding: EdgeInsets.fromLTRB(
                28,
                84,
                76,
                widget.bottomClearance + 88,
              ),
              child: showTier1
                  ? _Tier1SyncedLyrics(
                      lines: meta!.lyrics!.lines,
                      positionMs: widget.positionMs,
                      motion: widget.lyricMotion,
                    )
                  : showTier2
                  ? _Tier2ChorusQuoteCard(lines: meta!.plainExcerpt)
                  : _Tier3CinematicVinyl(
                      track: track,
                      spinAnimation: _vinylSpin,
                      isPlaying: widget.isPlaying,
                      badgeText: _editorialBadge(),
                    ),
            ),
          ),

          // Isolated 120fps double-tap heart burst (zero _DigReelCardState rebuild)
          IgnorePointer(
            child: Center(
              child: _HeartBurstOverlay(nonceListenable: _heartBurstNonce),
            ),
          ),

          // Isolated 120fps single-tap play/pause icon pulse
          IgnorePointer(
            child: Center(
              child: _PlayPausePulseOverlay(
                pulseListenable: _playPulseNotifier,
                cancelListenable: _heartBurstNonce,
              ),
            ),
          ),

          // 3. Right-Side Vertical Action Rail (single-source actions, zero clipped popups)
          Positioned(
            right: 12,
            bottom: widget.bottomClearance + 16,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                _RailIconButton(
                  icon: widget.isLiked
                      ? Icons.favorite_rounded
                      : Icons.favorite_border_rounded,
                  label: widget.isLiked ? 'Liked' : 'Like',
                  onTap: widget.onTapLike,
                ),
                const SizedBox(height: 12),
                _RailIconButton(
                  icon: Icons.queue_music_rounded,
                  label: 'Queue',
                  onTap: widget.onTapQueue,
                ),
                const SizedBox(height: 12),
                _RailIconButton(
                  icon: Icons.playlist_add_rounded,
                  label: 'Save',
                  onTap: widget.onTapSaveToPlaylist,
                ),
                const SizedBox(height: 14),
                Material(
                  color: Colors.white,
                  shape: const CircleBorder(),
                  clipBehavior: Clip.antiAlias,
                  child: InkWell(
                    onTap: widget.onTapPlayFull,
                    child: const SizedBox(
                      width: 48,
                      height: 48,
                      child: Icon(
                        Icons.play_arrow_rounded,
                        size: 28,
                        color: OledTokens.oledBlack,
                      ),
                    ),
                  ),
                ),
                if (hasAnyLyrics) ...[
                  const SizedBox(height: 14),
                  _RailIconButton(
                    icon: widget.lyricsEnabled
                        ? Icons.lyrics_rounded
                        : Icons.lyrics_outlined,
                    label: widget.lyricsEnabled ? 'Lyrics' : 'Vinyl',
                    onTap: widget.onTapToggleLyrics,
                  ),
                ],
                const SizedBox(height: 10),
                Material(
                  color: Colors.black.withValues(alpha: 0.42),
                  shape: CircleBorder(
                    side: BorderSide(
                      color: Colors.white.withValues(alpha: 0.14),
                    ),
                  ),
                  clipBehavior: Clip.antiAlias,
                  child: IconButton(
                    tooltip: 'More options',
                    visualDensity: VisualDensity.compact,
                    onPressed: widget.onTapMore,
                    icon: const Icon(
                      Icons.more_vert_rounded,
                      size: 20,
                      color: Colors.white,
                    ),
                  ),
                ),
              ],
            ),
          ),

          // 4. Bottom Info Overlay + Slim 2.5px Hook Progress Bar
          Positioned(
            left: 16,
            right: 76,
            bottom: widget.bottomClearance + 14,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  track.title,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.w700,
                    color: Colors.white,
                    height: 1.2,
                    shadows: [
                      Shadow(
                        color: Color(0xCC000000),
                        blurRadius: 10,
                        offset: Offset(0, 2),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 4),
                GestureDetector(
                  onTap: widget.onTapArtist,
                  child: Text(
                    track.artist,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w500,
                      color: Color(0xFFE4E4E7),
                      shadows: [
                        Shadow(
                          color: Color(0xCC000000),
                          blurRadius: 8,
                          offset: Offset(0, 1),
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 8),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 9,
                    vertical: 4,
                  ),
                  decoration: BoxDecoration(
                    color: Colors.black.withValues(alpha: 0.44),
                    borderRadius: BorderRadius.circular(999),
                    border: Border.all(
                      color: Colors.white.withValues(alpha: 0.14),
                    ),
                  ),
                  child: Text(
                    widget.candidate.reasonTag,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w500,
                      color: Color(0xFFE4E4E7),
                    ),
                  ),
                ),
                const SizedBox(height: 10),
                ClipRRect(
                  borderRadius: BorderRadius.circular(999),
                  child: Container(
                    height: 2.5,
                    color: Colors.white.withValues(alpha: 0.22),
                    alignment: Alignment.centerLeft,
                    child: FractionallySizedBox(
                      widthFactor: widget.hookProgress.clamp(0.0, 1.0),
                      child: Container(color: Colors.white),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _HeartBurstOverlay extends StatefulWidget {
  const _HeartBurstOverlay({required this.nonceListenable});

  final ValueListenable<int> nonceListenable;

  @override
  State<_HeartBurstOverlay> createState() => _HeartBurstOverlayState();
}

class _HeartBurstOverlayState extends State<_HeartBurstOverlay>
    with SingleTickerProviderStateMixin {
  late final AnimationController _ctrl = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 450),
  );
  late final Animation<double> _scale = TweenSequence<double>([
    TweenSequenceItem(
      tween: Tween(begin: 0.55, end: 1.18).chain(CurveTween(curve: Curves.easeOutBack)),
      weight: 45,
    ),
    TweenSequenceItem(
      tween: Tween(begin: 1.18, end: 1.0),
      weight: 55,
    ),
  ]).animate(_ctrl);
  late final Animation<double> _opacity = TweenSequence<double>([
    TweenSequenceItem(tween: Tween(begin: 0.0, end: 0.96), weight: 20),
    TweenSequenceItem(tween: ConstantTween(0.96), weight: 40),
    TweenSequenceItem(tween: Tween(begin: 0.96, end: 0.0), weight: 40),
  ]).animate(_ctrl);

  @override
  void initState() {
    super.initState();
    widget.nonceListenable.addListener(_trigger);
  }

  @override
  void dispose() {
    widget.nonceListenable.removeListener(_trigger);
    _ctrl.dispose();
    super.dispose();
  }

  void _trigger() {
    if (widget.nonceListenable.value == 0) return;
    _ctrl.forward(from: 0.0);
  }

  @override
  Widget build(BuildContext context) {
    return RepaintBoundary(
      child: FadeTransition(
        opacity: _opacity,
        child: ScaleTransition(
          scale: _scale,
          child: const Icon(
            Icons.favorite_rounded,
            size: 92,
            color: Colors.white,
            shadows: [
              Shadow(color: Color(0xAA000000), blurRadius: 16),
            ],
          ),
        ),
      ),
    );
  }
}

class _PlayPausePulseOverlay extends StatefulWidget {
  const _PlayPausePulseOverlay({
    required this.pulseListenable,
    required this.cancelListenable,
  });

  final ValueListenable<({int nonce, bool playing})> pulseListenable;
  final ValueListenable<int> cancelListenable;

  @override
  State<_PlayPausePulseOverlay> createState() => _PlayPausePulseOverlayState();
}

class _PlayPausePulseOverlayState extends State<_PlayPausePulseOverlay>
    with SingleTickerProviderStateMixin {
  late final AnimationController _ctrl = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 360),
  );
  late final Animation<double> _scale = Tween<double>(begin: 0.72, end: 1.08)
      .animate(CurvedAnimation(parent: _ctrl, curve: Curves.easeOutCubic));
  late final Animation<double> _opacity = TweenSequence<double>([
    TweenSequenceItem(tween: Tween(begin: 0.0, end: 0.92), weight: 25),
    TweenSequenceItem(tween: Tween(begin: 0.92, end: 0.0), weight: 75),
  ]).animate(_ctrl);

  @override
  void initState() {
    super.initState();
    widget.pulseListenable.addListener(_trigger);
    widget.cancelListenable.addListener(_cancel);
  }

  @override
  void dispose() {
    widget.pulseListenable.removeListener(_trigger);
    widget.cancelListenable.removeListener(_cancel);
    _ctrl.dispose();
    super.dispose();
  }

  void _trigger() {
    if (widget.pulseListenable.value.nonce == 0) return;
    _ctrl.forward(from: 0.0);
  }

  void _cancel() {
    if (widget.cancelListenable.value == 0) return;
    _ctrl.stop();
    _ctrl.value = 0.0;
  }

  @override
  Widget build(BuildContext context) {
    return RepaintBoundary(
      child: ValueListenableBuilder<({int nonce, bool playing})>(
        valueListenable: widget.pulseListenable,
        builder: (_, state, _) {
          return FadeTransition(
            opacity: _opacity,
            child: ScaleTransition(
              scale: _scale,
              child: Container(
                width: 68,
                height: 68,
                decoration: BoxDecoration(
                  color: Colors.black.withValues(alpha: 0.50),
                  shape: BoxShape.circle,
                  border: Border.all(
                    color: Colors.white.withValues(alpha: 0.20),
                  ),
                ),
                child: Icon(
                  state.playing
                      ? Icons.play_arrow_rounded
                      : Icons.pause_rounded,
                  size: 38,
                  color: Colors.white,
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}

class _Tier1SyncedLyrics extends StatelessWidget {
  const _Tier1SyncedLyrics({
    required this.lines,
    required this.positionMs,
    required this.motion,
  });

  final List<LyricLine> lines;
  final int positionMs;
  final _DigLyricMotion motion;

  static const List<Shadow> _textShadows = [
    Shadow(color: Color(0xCC000000), blurRadius: 10, offset: Offset(0, 2)),
  ];

  @override
  Widget build(BuildContext context) {
    final activeLines = lines
        .where((l) => !l.isGap && l.text.trim().isNotEmpty)
        .toList(growable: false);
    if (activeLines.isEmpty) return const SizedBox.shrink();

    var activeIdx = 0;
    for (var i = 0; i < activeLines.length; i++) {
      if (activeLines[i].startMs <= positionMs + 80) {
        activeIdx = i;
      } else {
        break;
      }
    }

    final prevText = activeIdx > 0 ? activeLines[activeIdx - 1].text : '';
    final currLine = activeLines[activeIdx];
    final nextText = activeIdx + 1 < activeLines.length
        ? activeLines[activeIdx + 1].text
        : '';

    final lineDuration = math.max(600, currLine.endMs - currLine.startMs);
    final lineProgress =
        ((positionMs - currLine.startMs) / lineDuration).clamp(0.0, 1.0);

    final activeFontSize = motion == _DigLyricMotion.editorialMinimal
        ? 23.0
        : (motion == _DigLyricMotion.wordSlide ? 21.5 : 22.0);
    final activeFontWeight = motion == _DigLyricMotion.editorialMinimal
        ? FontWeight.w800
        : FontWeight.w700;

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        AnimatedOpacity(
          duration: const Duration(milliseconds: 240),
          opacity: prevText.isEmpty ? 0.0 : 0.44,
          child: Text(
            prevText,
            textAlign: TextAlign.center,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
              fontSize: 16,
              fontWeight: FontWeight.w500,
              color: Colors.white,
              height: 1.35,
              shadows: _textShadows,
            ),
          ),
        ),
        const SizedBox(height: 14),
        AnimatedSwitcher(
          duration: const Duration(milliseconds: 260),
          transitionBuilder: (child, anim) {
            final offsetTween = motion == _DigLyricMotion.wordSlide
                ? Tween<Offset>(
                    begin: const Offset(0, 0.22),
                    end: Offset.zero,
                  )
                : Tween<Offset>(
                    begin: const Offset(0, 0.12),
                    end: Offset.zero,
                  );
            return FadeTransition(
              opacity: anim,
              child: SlideTransition(
                position: anim.drive(
                  offsetTween.chain(CurveTween(curve: Curves.easeOutCubic)),
                ),
                child: child,
              ),
            );
          },
          child: Container(
            key: ValueKey('dig_lyric_${currLine.startMs}_$activeIdx'),
            alignment: Alignment.center,
            child: _buildActiveLine(
              currLine,
              lineProgress: lineProgress,
              fontSize: activeFontSize,
              fontWeight: activeFontWeight,
            ),
          ),
        ),
        const SizedBox(height: 14),
        AnimatedOpacity(
          duration: const Duration(milliseconds: 240),
          opacity: nextText.isEmpty ? 0.0 : 0.56,
          child: Text(
            nextText,
            textAlign: TextAlign.center,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
              fontSize: 16,
              fontWeight: FontWeight.w500,
              color: Colors.white,
              height: 1.35,
              shadows: _textShadows,
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildActiveLine(
    LyricLine line, {
    required double lineProgress,
    required double fontSize,
    required FontWeight fontWeight,
  }) {
    if (line.words.isNotEmpty && motion == _DigLyricMotion.kineticGlow) {
      return Wrap(
        alignment: WrapAlignment.center,
        spacing: 5,
        runSpacing: 2,
        children: [
          for (final w in line.words)
            AnimatedDefaultTextStyle(
              duration: const Duration(milliseconds: 140),
              style: TextStyle(
                fontSize: fontSize,
                fontWeight: fontWeight,
                height: 1.3,
                color: positionMs >= w.startMs - 40
                    ? Colors.white
                    : Colors.white.withValues(alpha: 0.45),
                shadows: positionMs >= w.startMs - 40
                    ? const [
                        Shadow(
                          color: Color(0xCC000000),
                          blurRadius: 10,
                          offset: Offset(0, 2),
                        ),
                        Shadow(
                          color: Color(0x55FFFFFF),
                          blurRadius: 12,
                        ),
                      ]
                    : _textShadows,
              ),
              child: Text(w.text),
            ),
        ],
      );
    }

    final words = line.text.trim().split(RegExp(r'\s+'));
    if (motion == _DigLyricMotion.kineticGlow && words.length >= 2) {
      final litCount = (lineProgress * words.length).ceil().clamp(1, words.length);
      return Wrap(
        alignment: WrapAlignment.center,
        spacing: 5,
        runSpacing: 2,
        children: [
          for (var i = 0; i < words.length; i++)
            Text(
              words[i],
              style: TextStyle(
                fontSize: fontSize,
                fontWeight: fontWeight,
                height: 1.3,
                color: i < litCount
                    ? Colors.white
                    : Colors.white.withValues(alpha: 0.50),
                shadows: i < litCount
                    ? const [
                        Shadow(
                          color: Color(0xCC000000),
                          blurRadius: 10,
                          offset: Offset(0, 2),
                        ),
                        Shadow(
                          color: Color(0x44FFFFFF),
                          blurRadius: 10,
                        ),
                      ]
                    : _textShadows,
              ),
            ),
        ],
      );
    }

    return AnimatedScale(
      scale: motion == _DigLyricMotion.softFocus ? 1.05 : 1.03,
      duration: const Duration(milliseconds: 220),
      child: Text(
        line.text,
        textAlign: TextAlign.center,
        maxLines: 3,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          fontSize: fontSize,
          fontWeight: fontWeight,
          color: Colors.white,
          height: 1.3,
          shadows: const [
            Shadow(color: Color(0xCC000000), blurRadius: 10, offset: Offset(0, 2)),
            Shadow(color: Color(0x38FFFFFF), blurRadius: 10),
          ],
        ),
      ),
    );
  }
}

class _Tier2ChorusQuoteCard extends StatelessWidget {
  const _Tier2ChorusQuoteCard({required this.lines});

  final List<String> lines;

  @override
  Widget build(BuildContext context) {
    return TweenAnimationBuilder<double>(
      tween: Tween<double>(begin: 0.0, end: 1.0),
      duration: const Duration(milliseconds: 300),
      builder: (_, opacity, child) => Opacity(opacity: opacity, child: child),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 18),
        decoration: BoxDecoration(
          color: const Color(0x880D0D10),
          borderRadius: BorderRadius.circular(18),
          border: Border.all(color: Colors.white.withValues(alpha: 0.16)),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (var i = 0; i < lines.length; i++)
              Padding(
                padding: EdgeInsets.only(bottom: i == lines.length - 1 ? 0 : 8),
                child: Text(
                  lines[i],
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.w500,
                    color: Colors.white,
                    height: 1.35,
                    shadows: [
                      Shadow(
                        color: Color(0xCC000000),
                        blurRadius: 8,
                        offset: Offset(0, 1),
                      ),
                    ],
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _Tier3CinematicVinyl extends StatelessWidget {
  const _Tier3CinematicVinyl({
    required this.track,
    required this.spinAnimation,
    required this.isPlaying,
    required this.badgeText,
  });

  final Track track;
  final Animation<double> spinAnimation;
  final bool isPlaying;
  final String badgeText;

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        RotationTransition(
          turns: spinAnimation,
          child: Container(
            width: 132,
            height: 132,
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: const Color(0xCC0C0C0F),
              border: Border.all(color: Colors.white.withValues(alpha: 0.18)),
              boxShadow: const [
                BoxShadow(
                  color: Color(0x88000000),
                  blurRadius: 24,
                  offset: Offset(0, 10),
                ),
              ],
            ),
            child: ClipOval(
              child: TrackArtwork(
                trackId: track.id,
                title: track.title,
                artist: track.artist,
                artworkUrl: track.artworkUrl,
                size: 112,
                radius: 56,
                memCacheWidth: 320,
              ),
            ),
          ),
        ),
        const SizedBox(height: 18),
        _FiveBarMonochromeWave(isPlaying: isPlaying),
        const SizedBox(height: 14),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
          decoration: BoxDecoration(
            color: const Color(0x990C0C0F),
            borderRadius: BorderRadius.circular(999),
            border: Border.all(color: Colors.white.withValues(alpha: 0.14)),
          ),
          child: Text(
            badgeText,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
              fontSize: 11.5,
              fontWeight: FontWeight.w600,
              color: Colors.white,
            ),
          ),
        ),
      ],
    );
  }
}

class _FiveBarMonochromeWave extends StatefulWidget {
  const _FiveBarMonochromeWave({required this.isPlaying});

  final bool isPlaying;

  @override
  State<_FiveBarMonochromeWave> createState() => _FiveBarMonochromeWaveState();
}

class _FiveBarMonochromeWaveState extends State<_FiveBarMonochromeWave>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1100),
  );

  @override
  void initState() {
    super.initState();
    if (widget.isPlaying) _controller.repeat();
  }

  @override
  void didUpdateWidget(covariant _FiveBarMonochromeWave oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.isPlaying && !_controller.isAnimating) {
      _controller.repeat();
    } else if (!widget.isPlaying && _controller.isAnimating) {
      _controller.stop();
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _controller,
      builder: (_, _) {
        final t = _controller.value * 2 * math.pi;
        return Row(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.center,
          children: List.generate(5, (i) {
            final wave = widget.isPlaying
                ? 0.35 + 0.65 * (0.5 + 0.5 * math.sin(t + i * 0.9))
                : 0.32;
            return Container(
              width: 3,
              height: 6 + 18 * wave,
              margin: const EdgeInsets.symmetric(horizontal: 2.5),
              decoration: BoxDecoration(
                color: Colors.white.withValues(alpha: 0.85),
                borderRadius: BorderRadius.circular(2),
              ),
            );
          }),
        );
      },
    );
  }
}

class _RailIconButton extends StatelessWidget {
  const _RailIconButton({
    required this.icon,
    required this.label,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 40,
            height: 40,
            decoration: BoxDecoration(
              color: Colors.black.withValues(alpha: 0.42),
              shape: BoxShape.circle,
              border: Border.all(color: Colors.white.withValues(alpha: 0.14)),
            ),
            child: Icon(icon, size: 20, color: Colors.white),
          ),
          const SizedBox(height: 3),
          Text(
            label,
            style: const TextStyle(
              fontSize: 10.5,
              fontWeight: FontWeight.w500,
              color: Color(0xFFE4E4E7),
              shadows: [
                Shadow(
                  color: Color(0xCC000000),
                  blurRadius: 8,
                  offset: Offset(0, 1),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _DigLoadingView extends StatelessWidget {
  const _DigLoadingView();

  @override
  Widget build(BuildContext context) {
    return const Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          SizedBox(
            width: 24,
            height: 24,
            child: CircularProgressIndicator(
              strokeWidth: 2,
              color: Colors.white,
            ),
          ),
          SizedBox(height: 12),
          Text('Tuning unheard picks...', style: OledTokens.trackSubtitle),
        ],
      ),
    );
  }
}

class _DigEmptyView extends StatelessWidget {
  const _DigEmptyView({required this.onRetry});

  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(
              Icons.explore_outlined,
              size: 40,
              color: OledTokens.textMuted,
            ),
            const SizedBox(height: 12),
            const Text(
              'No unheard reels ready yet. Try another vibe or refresh.',
              style: OledTokens.trackSubtitle,
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 14),
            OutlinedButton(
              onPressed: onRetry,
              style: OutlinedButton.styleFrom(
                foregroundColor: Colors.white,
                side: BorderSide(color: OledTheme.hairlineColor),
              ),
              child: const Text('Retry'),
            ),
          ],
        ),
      ),
    );
  }
}

class _DigOfflineView extends StatelessWidget {
  const _DigOfflineView({required this.onGoDownloads});

  final VoidCallback onGoDownloads;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(
              Icons.wifi_off_rounded,
              size: 40,
              color: OledTokens.textMuted,
            ),
            const SizedBox(height: 12),
            const Text(
              'Dig needs a connection for new previews. Your downloads are ready offline.',
              style: OledTokens.trackSubtitle,
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 14),
            FilledButton(
              onPressed: onGoDownloads,
              style: FilledButton.styleFrom(
                backgroundColor: Colors.white,
                foregroundColor: OledTokens.oledBlack,
              ),
              child: const Text('Open Downloads'),
            ),
          ],
        ),
      ),
    );
  }
}
