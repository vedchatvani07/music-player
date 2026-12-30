import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../audio/audio_providers.dart';
import '../core/constants/app_constants.dart';
import '../core/services/artwork_upgrade_service.dart';
import '../core/services/wrapped_engine.dart';
import '../core/social/collab_blend_service.dart';
import '../core/theme/oled_tokens.dart';
import '../data/db/daos/library_dao.dart';
import '../data/models/track.dart';
import '../data/services/fresh_finds_service.dart';
import '../data/services/new_release_radar_service.dart';
import '../data/services/recommendation_service.dart';
import '../features/discovery/unheard_discovery_section.dart';
import '../features/jam/wavelength_sheet.dart';
import '../features/onboarding/onboarding_screen.dart';
import '../features/settings/settings_screen.dart';
import '../features/social/social_sheets.dart';
import '../features/stats/stats_and_wrapped_screen.dart';
import '../theme/oled_theme.dart';
import '../widgets/downloaded_badge.dart';
import '../widgets/melo_shell.dart';
import '../widgets/mini_equalizer.dart';
import '../widgets/offline_status_banner.dart';
import '../widgets/tactile_scale.dart';
import '../widgets/track_artwork.dart';
import '../widgets/track_options_sheet.dart';

/// Apple Music-inspired OLED Home screen powered by [RecommendationService].
/// Renders a muted ambient top wash, Featured Mix hero card, 2x3 Quick Resume
/// frosted pills, borderless Top Picks, contextual Artist shelf, Recently Played,
/// and circular Favorite/Starter Artist portraits.
class HomeScreen extends ConsumerStatefulWidget {
  const HomeScreen({super.key});

  @override
  ConsumerState<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends ConsumerState<HomeScreen> {
  bool _isRefreshing = false;
  String? _loadingReleaseId;

  Future<void> _handleReleaseTap(NewReleaseEntry rel) async {
    if (_loadingReleaseId != null) return;
    HapticFeedback.selectionClick();
    setState(() => _loadingReleaseId = rel.id);
    try {
      final radar = ref.read(newReleaseRadarServiceProvider);
      final playable = await radar.resolvePlayableTracksForRelease(rel);
      if (!mounted) return;
      if (playable.isEmpty) {
        showMeloNotice(
          ScaffoldMessenger.maybeOf(context),
          "Couldn't load this track right now",
        );
        return;
      }
      final handler = ref.read(audioHandlerProvider);
      if (playable.length == 1) {
        await handler.playTrack(playable.first);
      } else {
        await handler.playQueue(playable, initialIndex: 0);
      }
    } catch (_) {
      if (mounted) {
        showMeloNotice(
          ScaffoldMessenger.maybeOf(context),
          "Couldn't load this track right now",
        );
      }
    } finally {
      if (mounted) setState(() => _loadingReleaseId = null);
    }
  }

  String _greetingText(String username) {
    final hour = DateTime.now().hour;
    final prefix = hour < 12
        ? 'Good morning'
        : (hour < 17 ? 'Good afternoon' : 'Good evening');
    final clean = username.trim();
    return clean.isEmpty ? prefix : '$prefix, $clean';
  }

  Future<void> _onRefresh() async {
    if (_isRefreshing) return;
    setState(() => _isRefreshing = true);
    ref.read(recommendationServiceProvider).invalidateCache();
    ref.read(freshFindsServiceProvider).invalidateMemoryCache();
    ref.read(freshFindsRefreshNonceProvider.notifier).state++;
    ref.read(homeRefreshNonceProvider.notifier).state++;
    try {
      ref.invalidate(homeFeedProvider);
      await ref.read(homeFeedProvider.future);
    } catch (_) {
    } finally {
      if (mounted) {
        setState(() => _isRefreshing = false);
      }
    }
  }

  Future<void> _playMix(List<Track> tracks, {bool shuffle = false}) async {
    if (tracks.isEmpty) return;
    HapticFeedback.selectionClick();
    final queue = List<Track>.from(tracks);
    if (shuffle && queue.length > 1) {
      queue.shuffle(math.Random());
    }
    await ref.read(audioHandlerProvider).playQueue(queue, initialIndex: 0);
  }

  Future<void> _playArtistRadio(ArtistSpotlight artist) async {
    HapticFeedback.selectionClick();
    final messenger = ScaffoldMessenger.maybeOf(context);
    try {
      final results = await ref
          .read(streamResolverProvider)
          .searchAll('${artist.name} hits', limitPerProvider: 12);
      if (results.isNotEmpty) {
        await ref.read(audioHandlerProvider).playQueue(results, initialIndex: 0);
        return;
      }
      final fallback = RecommendationService.curatedStarterTracks
          .where(
            (t) => t.artist.toLowerCase().contains(artist.name.toLowerCase()),
          )
          .toList(growable: false);
      if (fallback.isNotEmpty) {
        await ref
            .read(audioHandlerProvider)
            .playQueue(fallback, initialIndex: 0);
        return;
      }
    } catch (_) {}

    if (messenger == null) return;
    showMeloNotice(
      messenger,
      'Couldn\'t start radio for ${artist.name}',
    );
  }

  void _openArtistPage(ArtistSpotlight artist) {
    final encodedId = Uri.encodeComponent(artist.name);
    final artParam = artist.artworkUrl != null && artist.artworkUrl!.isNotEmpty
        ? '&art=${Uri.encodeComponent(artist.artworkUrl!)}'
        : '';
    context.push(
      '/artist/$encodedId?name=${Uri.encodeComponent(artist.name)}$artParam',
    );
  }

  @override
  Widget build(BuildContext context) {
    final feedAsync = ref.watch(homeFeedProvider);
    final currentTrackId = ref.watch(
      currentTrackProvider.select((v) => v.valueOrNull?.id),
    );
    final isPlaying = ref.watch(
      playbackStateProvider.select((v) => v.valueOrNull?.playing ?? false),
    );
    final completedIds = ref.watch(completedDownloadIdsProvider);
    final selectedMood = ref.watch(homeMoodFilterProvider);
    final wavelength = ref.watch(wavelengthControllerProvider);
    final username = ref.watch(usernameProvider).valueOrNull ?? '';
    final isPrivateSession = ref.watch(privateSessionProvider);
    final bottomReserve = MediaQuery.paddingOf(context).bottom + 148;

    return Scaffold(
      backgroundColor: OledTokens.oledBlack,
      body: Stack(
        children: [
          Positioned(
            top: 0,
            left: 0,
            right: 0,
            height: 220,
            child: IgnorePointer(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [
                      const Color(0xFF101016).withValues(alpha: 0.40),
                      OledTokens.oledBlack,
                    ],
                  ),
                ),
              ),
            ),
          ),
          SafeArea(
            bottom: false,
            child: RefreshIndicator(
              color: Colors.white,
              backgroundColor: OledTokens.obsidianSurface,
              onRefresh: _onRefresh,
              child: CustomScrollView(
                physics: const BouncingScrollPhysics(
                  parent: AlwaysScrollableScrollPhysics(),
                ),
                slivers: [
                  SliverToBoxAdapter(
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(16, 12, 16, 10),
                      child: Row(
                        children: [
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                const Text(
                                  'Home',
                                  style: OledTokens.displayTitle,
                                ),
                                const SizedBox(height: 2),
                                Text(
                                  _greetingText(username),
                                  style: OledTokens.trackSubtitle.copyWith(
                                    color: OledTheme.secondaryTextColor,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          if (isPrivateSession) ...[
                            Material(
                              color: const Color(0xFFA78BFA).withValues(
                                alpha: 0.16,
                              ),
                              shape: StadiumBorder(
                                side: BorderSide(
                                  color: const Color(0xFFA78BFA).withValues(
                                    alpha: 0.45,
                                  ),
                                ),
                              ),
                              clipBehavior: Clip.antiAlias,
                              child: InkWell(
                                key: const Key('home_private_session_pill'),
                                onTap: () {
                                  HapticFeedback.selectionClick();
                                  setPrivateSessionEnabled(ref, false);
                                },
                                child: const Padding(
                                  padding: EdgeInsets.symmetric(
                                    horizontal: 10,
                                    vertical: 7,
                                  ),
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Icon(
                                        Icons.visibility_off_rounded,
                                        size: 14,
                                        color: Color(0xFFC4B5FD),
                                      ),
                                      SizedBox(width: 5),
                                      Text(
                                        'Private Session',
                                        style: TextStyle(
                                          fontSize: 11.5,
                                          fontWeight: FontWeight.w700,
                                          color: Color(0xFFE9D5FF),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                            const SizedBox(width: 8),
                          ],
                          Material(
                            color: OledTokens.obsidianSurface,
                            shape: CircleBorder(
                              side: BorderSide(color: OledTheme.hairlineColor),
                            ),
                            clipBehavior: Clip.antiAlias,
                            child: IconButton(
                              key: const Key('home_settings_button'),
                              tooltip: AppConstants.copySettings,
                              icon: const Icon(
                                Icons.settings_rounded,
                                color: Colors.white,
                              ),
                              onPressed: () =>
                                  unawaited(showSettingsScreen(context)),
                            ),
                          ),
                          const SizedBox(width: 8),
                          if (wavelength.isInRoom)
                            Material(
                              color: OledTokens.obsidianSurface,
                              shape: StadiumBorder(
                                side: BorderSide(
                                  color: OledTokens.statusSuccess.withValues(
                                    alpha: 0.48,
                                  ),
                                ),
                              ),
                              clipBehavior: Clip.antiAlias,
                              child: InkWell(
                                key: const Key('home_wavelength_button'),
                                onTap: () {
                                  HapticFeedback.selectionClick();
                                  unawaited(showWavelengthSheet(context, ref));
                                },
                                child: Padding(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 12,
                                    vertical: 10,
                                  ),
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Container(
                                        width: 8,
                                        height: 8,
                                        decoration: const BoxDecoration(
                                          color: OledTokens.statusSuccess,
                                          shape: BoxShape.circle,
                                        ),
                                      ),
                                      const SizedBox(width: 6),
                                      Text(
                                        'Wavelength · ${wavelength.members.length}',
                                        style: const TextStyle(
                                          fontSize: 12,
                                          fontWeight: FontWeight.w700,
                                          color: Colors.white,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            )
                          else
                            Material(
                              color: OledTokens.obsidianSurface,
                              shape: CircleBorder(
                                side: BorderSide(color: OledTheme.hairlineColor),
                              ),
                              clipBehavior: Clip.antiAlias,
                              child: IconButton(
                                key: const Key('home_wavelength_button'),
                                tooltip: 'Wavelength',
                                icon: const Icon(
                                  Icons.waves_rounded,
                                  color: Colors.white,
                                ),
                                onPressed: () {
                                  HapticFeedback.selectionClick();
                                  unawaited(showWavelengthSheet(context, ref));
                                },
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
                  SliverToBoxAdapter(
                    child: Padding(
                      padding: const EdgeInsets.only(bottom: 14),
                      child: _HomeMoodChipsBar(
                        selectedMood: selectedMood,
                        onSelected: (mood) {
                          HapticFeedback.selectionClick();
                          ref.read(homeMoodFilterProvider.notifier).state =
                              mood;
                        },
                      ),
                    ),
                  ),
                  const SliverToBoxAdapter(
                    child: OfflineStatusBanner(
                      margin: EdgeInsets.fromLTRB(16, 0, 16, 12),
                    ),
                  ),
                  ...feedAsync.when(
                    data: (feed) => _buildFeedSlivers(
                      feed,
                      currentTrackId: currentTrackId,
                      isPlaying: isPlaying,
                      completedIds: completedIds,
                    ),
                    loading: () => const [
                      SliverToBoxAdapter(child: _HomeShimmerSkeleton()),
                    ],
                    error: (_, _) => _buildFeedSlivers(
                      ref
                          .read(recommendationServiceProvider)
                          .assembleFeedFromInputs(
                            history: const [],
                            favorites: const [],
                            discoveryCandidates: const [],
                            feedback:
                                ref.read(hiddenFeedbackProvider).valueOrNull ??
                                const HiddenFeedbackSnapshot(),
                          ),
                      currentTrackId: currentTrackId,
                      isPlaying: isPlaying,
                      completedIds: completedIds,
                    ),
                  ),
                  SliverToBoxAdapter(child: SizedBox(height: bottomReserve)),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  List<Widget> _buildFeedSlivers(
    HomeFeedData rawFeed, {
    required String? currentTrackId,
    required bool isPlaying,
    required Set<String> completedIds,
  }) {
    final isOffline = ref.watch(downloadedOnlyModeProvider);
    List<Track> filterLocal(List<Track> list) {
      if (!isOffline) return list;
      return list
          .where((t) => t.source == 'local' || completedIds.contains(t.id))
          .toList(growable: false);
    }

    final filteredTopPicks = filterLocal(rawFeed.topPicks);
    final filteredQuickResume = filterLocal(rawFeed.quickResume);
    final filteredQuickPicks = filterLocal(rawFeed.quickPicks);
    final filteredFreshFinds = filterLocal(rawFeed.freshFinds);
    final filteredRecentlyPlayed = filterLocal(rawFeed.recentlyPlayed);
    final filteredHeavyRotation = filterLocal(rawFeed.heavyRotation);
    final filteredUnheard = filterLocal(rawFeed.unheardFromTaste);
    final filteredContextualTracks = filterLocal(rawFeed.contextualArtistTracks);
    final filteredDailyMixes = isOffline
        ? rawFeed.dailyMixes
              .map((m) {
                final tracks = filterLocal(m.tracks);
                return tracks.isEmpty
                    ? null
                    : HomeMix(
                        id: m.id,
                        title: m.title,
                        subtitle: m.subtitle,
                        tracks: tracks,
                        accentLabel: m.accentLabel,
                      );
              })
              .whereType<HomeMix>()
              .toList(growable: false)
        : rawFeed.dailyMixes;
    final filteredMoodMixes = isOffline
        ? rawFeed.moodMixes
              .map((m) {
                final tracks = filterLocal(m.tracks);
                return tracks.isEmpty
                    ? null
                    : HomeMix(
                        id: m.id,
                        title: m.title,
                        subtitle: m.subtitle,
                        tracks: tracks,
                        accentLabel: m.accentLabel,
                      );
              })
              .whereType<HomeMix>()
              .toList(growable: false)
        : rawFeed.moodMixes;
    final rawArtistShelves = rawFeed.artistShelves.isNotEmpty
        ? rawFeed.artistShelves
        : [
            if (rawFeed.contextualArtistName != null &&
                filteredContextualTracks.isNotEmpty)
              ArtistSeededShelf(
                artistName: rawFeed.contextualArtistName!,
                tracks: filteredContextualTracks,
              ),
          ];
    final effectiveArtistShelves = RecommendationService.deduplicateArtistShelves(
      isOffline
          ? rawArtistShelves
                .map((s) {
                  final tracks = filterLocal(s.tracks);
                  return tracks.isEmpty
                      ? null
                      : ArtistSeededShelf(
                          artistName: s.artistName,
                          tracks: tracks,
                        );
                })
                .whereType<ArtistSeededShelf>()
                .toList(growable: false)
          : rawArtistShelves,
    );

    final heroTrack = filteredTopPicks.isNotEmpty
        ? filteredTopPicks.first
        : (filteredQuickResume.isNotEmpty
              ? filteredQuickResume.first
              : (filteredQuickPicks.isNotEmpty ? filteredQuickPicks.first : null));
    final heroQueue = filteredTopPicks.isNotEmpty
        ? filteredTopPicks
        : (filteredQuickResume.isNotEmpty
              ? filteredQuickResume
              : filteredQuickPicks);

    final effectiveQuickPicks =
        filteredQuickPicks.isNotEmpty ? filteredQuickPicks : filteredTopPicks;
    final newReleases = isOffline
        ? const <NewReleaseEntry>[]
        : (ref.watch(newReleaseRadarProvider).valueOrNull ??
              const <NewReleaseEntry>[]);
    final friendBlends = isOffline
        ? const <FriendBlendModel>[]
        : (ref.watch(friendBlendsProvider).valueOrNull ??
              const <FriendBlendModel>[]);
    final seasonalWrapped = WrappedEngine.seasonalBannerEdition();

    final localArtistsLower = isOffline
        ? <String>{
            for (final t in <Track>[
              ...filteredTopPicks,
              ...filteredQuickResume,
              ...filteredQuickPicks,
              ...filteredRecentlyPlayed,
              ...filteredHeavyRotation,
            ])
              t.artist.trim().toLowerCase(),
          }
        : const <String>{};
    final visibleArtists = isOffline
        ? rawFeed.artists
              .where(
                (a) => localArtistsLower.any(
                  (name) => name.contains(a.name.trim().toLowerCase()),
                ),
              )
              .toList(growable: false)
        : rawFeed.artists;

    return [
      if (heroTrack != null)
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 28),
            child: _FeaturedHeroCard(
              track: heroTrack,
              eyebrow: rawFeed.isColdStart ? 'FOR YOU' : 'HEAVY ROTATION',
              onPlay: () => unawaited(_playMix(heroQueue)),
              onShuffle: () => unawaited(_playMix(heroQueue, shuffle: true)),
              onMore: () =>
                  unawaited(showTrackOptionsSheet(context, ref, heroTrack)),
            ),
          ),
        ),
      if (filteredQuickResume.isNotEmpty)
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 28),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('Quick Resume', style: OledTokens.sectionHeader),
                const SizedBox(height: 12),
                _QuickResumeGrid(
                  tracks: filteredQuickResume,
                  currentTrackId: currentTrackId,
                  isPlaying: isPlaying,
                  completedIds: completedIds,
                  onTap: (track) {
                    unawaited(ref.read(audioHandlerProvider).playTrack(track));
                  },
                  onMore: (track) {
                    unawaited(showTrackOptionsSheet(context, ref, track));
                  },
                ),
              ],
            ),
          ),
        ),
      if (!isOffline || filteredFreshFinds.isNotEmpty)
        _FreshFindsShelfSliver(
          feedFallbackTracks: filteredFreshFinds,
          currentTrackId: currentTrackId,
          isPlaying: isPlaying,
          completedIds: completedIds,
        ),
      if (filteredTopPicks.isNotEmpty)
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.only(bottom: 28),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Padding(
                  padding: EdgeInsets.symmetric(horizontal: 16),
                  child: Text(
                    'Top Picks for You',
                    style: OledTokens.sectionHeader,
                  ),
                ),
                const SizedBox(height: 12),
                RepaintBoundary(
                  child: SizedBox(
                    height: 214,
                    child: ListView.separated(
                      padding: const EdgeInsets.symmetric(horizontal: 16),
                      scrollDirection: Axis.horizontal,
                      physics: const BouncingScrollPhysics(),
                      itemCount: filteredTopPicks.length,
                      separatorBuilder: (_, _) => const SizedBox(width: 14),
                      itemBuilder: (context, index) {
                        final track = filteredTopPicks[index];
                        return _BorderlessArtworkCard(
                          track: track,
                          artSize: 160,
                          radius: 14,
                          isActivePlaying:
                              isPlaying && currentTrackId == track.id,
                          isDownloaded:
                              track.source == 'local' ||
                              completedIds.contains(track.id),
                          onTap: () {
                            unawaited(
                              ref.read(audioHandlerProvider).playQueue(
                                filteredTopPicks,
                                initialIndex: index,
                              ),
                            );
                          },
                          onMore: () {
                            unawaited(
                              showTrackOptionsSheet(context, ref, track),
                            );
                          },
                        );
                      },
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      if (effectiveQuickPicks.isNotEmpty)
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.only(bottom: 28),
            child: _QuickPicksSection(
              tracks: effectiveQuickPicks,
              currentTrackId: currentTrackId,
              isPlaying: isPlaying,
              completedIds: completedIds,
              isRefreshing: _isRefreshing,
              onRefresh: () => unawaited(_onRefresh()),
              onPlayAll: () => unawaited(_playMix(effectiveQuickPicks)),
              onTapTrack: (index) {
                unawaited(
                  ref.read(audioHandlerProvider).playQueue(
                    effectiveQuickPicks,
                    initialIndex: index,
                  ),
                );
              },
              onMoreTrack: (track) {
                unawaited(showTrackOptionsSheet(context, ref, track));
              },
            ),
          ),
        ),
      if (filteredDailyMixes.isNotEmpty)
        SliverToBoxAdapter(
          key: const Key('home_daily_mixes_section'),
          child: Padding(
            padding: const EdgeInsets.only(bottom: 28),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Padding(
                  padding: EdgeInsets.symmetric(horizontal: 16),
                  child: Text(
                    'Your Daily Mixes',
                    style: OledTokens.sectionHeader,
                  ),
                ),
                const SizedBox(height: 12),
                RepaintBoundary(
                  child: SizedBox(
                    height: 214,
                    child: ListView.separated(
                      padding: const EdgeInsets.symmetric(horizontal: 16),
                      scrollDirection: Axis.horizontal,
                      physics: const BouncingScrollPhysics(),
                      itemCount: filteredDailyMixes.length,
                      separatorBuilder: (_, _) => const SizedBox(width: 14),
                      itemBuilder: (context, index) {
                        final mix = filteredDailyMixes[index];
                        return _HomeMixCard(
                          mix: mix,
                          onOpen: () => unawaited(
                            _showHomeMixDetailSheet(
                              context,
                              ref,
                              mix,
                              completedIds: completedIds,
                            ),
                          ),
                          onPlay: () => unawaited(_playMix(mix.tracks)),
                        );
                      },
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      if (filteredMoodMixes.isNotEmpty)
        SliverToBoxAdapter(
          key: const Key('home_mood_mixes_section'),
          child: Padding(
            padding: const EdgeInsets.only(bottom: 28),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Padding(
                  padding: EdgeInsets.symmetric(horizontal: 16),
                  child: Text(
                    'Mood Mixes',
                    style: OledTokens.sectionHeader,
                  ),
                ),
                const SizedBox(height: 12),
                RepaintBoundary(
                  child: SizedBox(
                    height: 214,
                    child: ListView.separated(
                      padding: const EdgeInsets.symmetric(horizontal: 16),
                      scrollDirection: Axis.horizontal,
                      physics: const BouncingScrollPhysics(),
                      itemCount: filteredMoodMixes.length,
                      separatorBuilder: (_, _) => const SizedBox(width: 14),
                      itemBuilder: (context, index) {
                        final mix = filteredMoodMixes[index];
                        return _HomeMixCard(
                          mix: mix,
                          onOpen: () => unawaited(
                            _showHomeMixDetailSheet(
                              context,
                              ref,
                              mix,
                              completedIds: completedIds,
                            ),
                          ),
                          onPlay: () => unawaited(_playMix(mix.tracks)),
                        );
                      },
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      if (seasonalWrapped != null)
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 20),
            child: Material(
              color: const Color(0xFF18181B),
              borderRadius: BorderRadius.circular(18),
              child: InkWell(
                borderRadius: BorderRadius.circular(18),
                onTap: () => unawaited(
                  showWrappedStoryViewer(
                    context,
                    initialEditionKey: seasonalWrapped.key,
                  ),
                ),
                child: Container(
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(18),
                    border: Border.all(
                      color: const Color(0xFFFBBF24).withValues(alpha: 0.3),
                    ),
                  ),
                  padding: const EdgeInsets.all(16),
                  child: Row(
                    children: [
                      const Icon(
                        Icons.auto_awesome_rounded,
                        color: Color(0xFFFBBF24),
                        size: 28,
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              seasonalWrapped.playlistTitle,
                              style: OledTokens.trackTitle,
                            ),
                            const SizedBox(height: 2),
                            const Text(
                              'Your stories & custom soundtrack are ready',
                              style: OledTokens.microLabel,
                            ),
                          ],
                        ),
                      ),
                      const Icon(Icons.chevron_right_rounded, color: Colors.white),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      if (!rawFeed.isColdStart && newReleases.isNotEmpty)
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.only(bottom: 24),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Padding(
                  padding: EdgeInsets.symmetric(horizontal: 16),
                  child: Text(
                    'New Release Radar',
                    style: OledTokens.sectionHeader,
                  ),
                ),
                const SizedBox(height: 12),
                SizedBox(
                  height: 210,
                  child: ListView.separated(
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    scrollDirection: Axis.horizontal,
                    itemCount: newReleases.length,
                    separatorBuilder: (_, _) => const SizedBox(width: 12),
                    itemBuilder: (context, index) {
                      final rel = newReleases[index];
                      final isLoading = _loadingReleaseId == rel.id;
                      return SizedBox(
                        width: 146,
                        child: InkWell(
                          key: Key('new_release_card_${rel.collectionId}'),
                          borderRadius: BorderRadius.circular(14),
                          onTap: _loadingReleaseId != null
                              ? null
                              : () => unawaited(_handleReleaseTap(rel)),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Stack(
                                alignment: Alignment.center,
                                children: [
                                  TrackArtwork(
                                    artworkUrl: rel.artworkUrl,
                                    size: 146,
                                    radius: 14,
                                  ),
                                  if (isLoading)
                                    Container(
                                      width: 146,
                                      height: 146,
                                      decoration: BoxDecoration(
                                        color: Colors.black54,
                                        borderRadius: BorderRadius.circular(14),
                                      ),
                                      child: const Center(
                                        child: SizedBox(
                                          width: 24,
                                          height: 24,
                                          child: CircularProgressIndicator(
                                            strokeWidth: 2.2,
                                            color: Colors.white,
                                          ),
                                        ),
                                      ),
                                    ),
                                ],
                              ),
                              const SizedBox(height: 7),
                              Text(
                                rel.title,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: OledTokens.trackTitle,
                              ),
                              Text(
                                '${rel.kind} · ${rel.artist}',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: OledTokens.microLabel,
                              ),
                            ],
                          ),
                        ),
                      );
                    },
                  ),
                ),
              ],
            ),
          ),
        ),
      if (friendBlends.isNotEmpty)
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.only(bottom: 24),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Padding(
                  padding: EdgeInsets.symmetric(horizontal: 16),
                  child: Text(
                    'Friend Blends',
                    style: OledTokens.sectionHeader,
                  ),
                ),
                const SizedBox(height: 10),
                SizedBox(
                  height: 92,
                  child: ListView.separated(
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    scrollDirection: Axis.horizontal,
                    itemCount: friendBlends.length,
                    separatorBuilder: (_, _) => const SizedBox(width: 10),
                    itemBuilder: (context, index) {
                      final b = friendBlends[index];
                      return Material(
                        color: OledTokens.obsidianElevated,
                        borderRadius: BorderRadius.circular(16),
                        child: InkWell(
                          borderRadius: BorderRadius.circular(16),
                          onTap: () => unawaited(
                            showBlendDetailSheet(context, ref, b),
                          ),
                          child: Container(
                            width: 220,
                            padding: const EdgeInsets.all(14),
                            decoration: BoxDecoration(
                              borderRadius: BorderRadius.circular(16),
                              border: Border.all(color: OledTheme.hairlineColor),
                            ),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                Text(
                                  b.displayTitle,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: OledTokens.trackTitle,
                                ),
                                const SizedBox(height: 4),
                                Text(
                                  b.isPending
                                      ? 'Code: ${b.inviteCode}'
                                      : '${b.matchPercent}% Match · ${b.sharedVibeLabel}',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: OledTokens.microLabel,
                                ),
                              ],
                            ),
                          ),
                        ),
                      );
                    },
                  ),
                ),
              ],
            ),
          ),
        ),
      if (filteredUnheard.isNotEmpty)
        SliverToBoxAdapter(
          key: const Key('home_unheard_section'),
          child: Padding(
            padding: const EdgeInsets.only(bottom: 28),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Padding(
                  padding: EdgeInsets.symmetric(horizontal: 16),
                  child: Text(
                    'Unheard From Your Taste',
                    style: OledTokens.sectionHeader,
                  ),
                ),
                const SizedBox(height: 12),
                RepaintBoundary(
                  child: SizedBox(
                    height: 198,
                    child: ListView.separated(
                      padding: const EdgeInsets.symmetric(horizontal: 16),
                      scrollDirection: Axis.horizontal,
                      physics: const BouncingScrollPhysics(),
                      itemCount: filteredUnheard.length,
                      separatorBuilder: (_, _) => const SizedBox(width: 14),
                      itemBuilder: (context, index) {
                        final track = filteredUnheard[index];
                        return _BorderlessArtworkCard(
                          track: track,
                          artSize: 144,
                          radius: 14,
                          isActivePlaying:
                              isPlaying && currentTrackId == track.id,
                          isDownloaded:
                              track.source == 'local' ||
                              completedIds.contains(track.id),
                          onTap: () {
                            unawaited(
                              ref.read(audioHandlerProvider).playQueue(
                                filteredUnheard,
                                initialIndex: index,
                              ),
                            );
                          },
                          onMore: () {
                            unawaited(
                              showTrackOptionsSheet(context, ref, track),
                            );
                          },
                        );
                      },
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      if (!isOffline)
        const SliverToBoxAdapter(
          child: Padding(
            padding: EdgeInsets.only(bottom: 24),
            child: UnheardDiscoverySection(),
          ),
        ),
      for (final shelf in effectiveArtistShelves)
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.only(bottom: 28),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: Text(
                    'Because You Listened to ${shelf.artistName}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: OledTokens.sectionHeader,
                  ),
                ),
                const SizedBox(height: 12),
                RepaintBoundary(
                  child: SizedBox(
                    height: 198,
                    child: ListView.separated(
                      padding: const EdgeInsets.symmetric(horizontal: 16),
                      scrollDirection: Axis.horizontal,
                      physics: const BouncingScrollPhysics(),
                      itemCount: shelf.tracks.length,
                      separatorBuilder: (_, _) => const SizedBox(width: 14),
                      itemBuilder: (context, index) {
                        final track = shelf.tracks[index];
                        return _BorderlessArtworkCard(
                          track: track,
                          artSize: 144,
                          radius: 14,
                          isActivePlaying:
                              isPlaying && currentTrackId == track.id,
                          isDownloaded:
                              track.source == 'local' ||
                              completedIds.contains(track.id),
                          onTap: () {
                            unawaited(
                              ref.read(audioHandlerProvider).playQueue(
                                shelf.tracks,
                                initialIndex: index,
                              ),
                            );
                          },
                          onMore: () {
                            unawaited(
                              showTrackOptionsSheet(context, ref, track),
                            );
                          },
                        );
                      },
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      if (filteredRecentlyPlayed.isNotEmpty)
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.only(bottom: 28),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Padding(
                  padding: EdgeInsets.symmetric(horizontal: 16),
                  child: Text(
                    'Recently Played',
                    style: OledTokens.sectionHeader,
                  ),
                ),
                const SizedBox(height: 12),
                RepaintBoundary(
                  child: SizedBox(
                    height: 182,
                    child: ListView.separated(
                      padding: const EdgeInsets.symmetric(horizontal: 16),
                      scrollDirection: Axis.horizontal,
                      physics: const BouncingScrollPhysics(),
                      itemCount: filteredRecentlyPlayed.length,
                      separatorBuilder: (_, _) => const SizedBox(width: 12),
                      itemBuilder: (context, index) {
                        final track = filteredRecentlyPlayed[index];
                        return _BorderlessArtworkCard(
                          track: track,
                          artSize: 128,
                          radius: 12,
                          isActivePlaying:
                              isPlaying && currentTrackId == track.id,
                          isDownloaded:
                              track.source == 'local' ||
                              completedIds.contains(track.id),
                          onTap: () {
                            unawaited(
                              ref.read(audioHandlerProvider).playQueue(
                                filteredRecentlyPlayed,
                                initialIndex: index,
                              ),
                            );
                          },
                          onMore: () {
                            unawaited(
                              showTrackOptionsSheet(context, ref, track),
                            );
                          },
                        );
                      },
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      if (filteredHeavyRotation.isNotEmpty)
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.only(bottom: 28),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Padding(
                  padding: EdgeInsets.symmetric(horizontal: 16),
                  child: Text(
                    'Heavy Rotation',
                    style: OledTokens.sectionHeader,
                  ),
                ),
                const SizedBox(height: 12),
                RepaintBoundary(
                  child: SizedBox(
                    height: 198,
                    child: ListView.separated(
                      padding: const EdgeInsets.symmetric(horizontal: 16),
                      scrollDirection: Axis.horizontal,
                      physics: const BouncingScrollPhysics(),
                      itemCount: filteredHeavyRotation.length,
                      separatorBuilder: (_, _) => const SizedBox(width: 14),
                      itemBuilder: (context, index) {
                        final track = filteredHeavyRotation[index];
                        return _BorderlessArtworkCard(
                          track: track,
                          artSize: 144,
                          radius: 14,
                          isActivePlaying:
                              isPlaying && currentTrackId == track.id,
                          isDownloaded:
                              track.source == 'local' ||
                              completedIds.contains(track.id),
                          onTap: () {
                            unawaited(
                              ref.read(audioHandlerProvider).playQueue(
                                filteredHeavyRotation,
                                initialIndex: index,
                              ),
                            );
                          },
                          onMore: () {
                            unawaited(
                              showTrackOptionsSheet(context, ref, track),
                            );
                          },
                        );
                      },
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      if (visibleArtists.isNotEmpty)
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: Text(
                    visibleArtists.first.isStarter
                        ? 'Starter Artists'
                        : 'Favorite Artists',
                    style: OledTokens.sectionHeader,
                  ),
                ),
                const SizedBox(height: 12),
                RepaintBoundary(
                  child: SizedBox(
                    height: 124,
                    child: ListView.separated(
                      padding: const EdgeInsets.symmetric(horizontal: 16),
                      scrollDirection: Axis.horizontal,
                      physics: const BouncingScrollPhysics(),
                      itemCount: visibleArtists.length,
                      separatorBuilder: (_, _) => const SizedBox(width: 16),
                      itemBuilder: (context, index) {
                        final artist = visibleArtists[index];
                        return _ArtistAvatarTile(
                          artist: artist,
                          onTap: () => _openArtistPage(artist),
                          onQuickPlay: () =>
                              unawaited(_playArtistRadio(artist)),
                        );
                      },
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
    ];
  }
}

class _FeaturedHeroCard extends StatelessWidget {
  const _FeaturedHeroCard({
    required this.track,
    required this.eyebrow,
    required this.onPlay,
    required this.onShuffle,
    required this.onMore,
  });

  final Track track;
  final String eyebrow;
  final VoidCallback onPlay;
  final VoidCallback onShuffle;
  final VoidCallback onMore;

  @override
  Widget build(BuildContext context) {
    return TactileScale(
      onTap: onPlay,
      onLongPress: onMore,
      child: RepaintBoundary(
        child: Container(
          height: 168,
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: OledTokens.obsidianSurface,
            borderRadius: BorderRadius.circular(18),
            border: Border.all(
              color: Colors.white.withValues(alpha: 0.09),
              width: 0.75,
            ),
          ),
        child: Row(
          children: [
            AnimatedSwitcher(
              duration: const Duration(milliseconds: 200),
              child: _HomeSquareTrackArtwork(
                key: ValueKey(track.id),
                track: track,
                size: 132,
                radius: 14,
              ),
            ),
            const SizedBox(width: 16),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    eyebrow,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                      letterSpacing: 1.1,
                      color: OledTheme.mutedTextColor,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    track.title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 17,
                      fontWeight: FontWeight.w700,
                      color: Colors.white,
                      height: 1.18,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    track.artist,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 13,
                      color: OledTheme.secondaryTextColor,
                    ),
                  ),
                  const Spacer(),
                  Row(
                    children: [
                      FilledButton.icon(
                        onPressed: onPlay,
                        style: FilledButton.styleFrom(
                          backgroundColor: Colors.white,
                          foregroundColor: OledTokens.oledBlack,
                          padding: const EdgeInsets.symmetric(
                            horizontal: 14,
                            vertical: 8,
                          ),
                          minimumSize: const Size(0, 34),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(
                              OledTokens.radiusPill,
                            ),
                          ),
                        ),
                        icon: const Icon(Icons.play_arrow_rounded, size: 18),
                        label: const Text(
                          'Play',
                          style: TextStyle(
                            fontWeight: FontWeight.w700,
                            fontSize: 13,
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Material(
                        color: Colors.white.withValues(alpha: 0.10),
                        shape: const CircleBorder(),
                        clipBehavior: Clip.antiAlias,
                        child: IconButton(
                          tooltip: 'Shuffle',
                          padding: EdgeInsets.zero,
                          constraints: const BoxConstraints(
                            minWidth: 34,
                            minHeight: 34,
                          ),
                          icon: const Icon(
                            Icons.shuffle_rounded,
                            size: 17,
                            color: Colors.white,
                          ),
                          onPressed: onShuffle,
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
        ),
      ),
    );
  }
}

class _QuickResumeGrid extends StatelessWidget {
  const _QuickResumeGrid({
    required this.tracks,
    required this.currentTrackId,
    required this.isPlaying,
    required this.completedIds,
    required this.onTap,
    required this.onMore,
  });

  final List<Track> tracks;
  final String? currentTrackId;
  final bool isPlaying;
  final Set<String> completedIds;
  final ValueChanged<Track> onTap;
  final ValueChanged<Track> onMore;

  @override
  Widget build(BuildContext context) {
    final visible = tracks.take(6).toList(growable: false);
    return LayoutBuilder(
      builder: (context, constraints) {
        const spacing = 10.0;
        final itemWidth = (constraints.maxWidth - spacing) / 2;
        return Wrap(
          spacing: spacing,
          runSpacing: spacing,
          children: visible.map((track) {
            return SizedBox(
              width: itemWidth,
              height: 54,
              child: _QuickResumePill(
                track: track,
                isActivePlaying: isPlaying && currentTrackId == track.id,
                isDownloaded:
                    track.source == 'local' ||
                    completedIds.contains(track.id),
                onTap: () => onTap(track),
                onMore: () => onMore(track),
              ),
            );
          }).toList(growable: false),
        );
      },
    );
  }
}

class _QuickResumePill extends StatelessWidget {
  const _QuickResumePill({
    required this.track,
    required this.isActivePlaying,
    required this.isDownloaded,
    required this.onTap,
    required this.onMore,
  });

  final Track track;
  final bool isActivePlaying;
  final bool isDownloaded;
  final VoidCallback onTap;
  final VoidCallback onMore;

  @override
  Widget build(BuildContext context) {
    return TactileScale(
      onTap: onTap,
      onLongPress: onMore,
      child: RepaintBoundary(
        child: Material(
          color: OledTokens.obsidianSurface,
          clipBehavior: Clip.antiAlias,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
            side: BorderSide(
              color: Colors.white.withValues(alpha: 0.08),
              width: 0.75,
            ),
          ),
        child: Row(
          children: [
            _HomeSquareTrackArtwork(
              track: track,
              size: 54,
              radius: 10,
            ),
            const SizedBox(width: 9),
            Expanded(
              child: Text(
                track.title,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: OledTokens.trackTitle.copyWith(
                  fontSize: 12.5,
                  height: 1.2,
                ),
              ),
            ),
            if (isDownloaded)
              const Padding(
                padding: EdgeInsets.only(left: 4),
                child: DownloadedBadge(size: 13),
              ),
            if (isActivePlaying)
              const Padding(
                padding: EdgeInsets.only(left: 4, right: 2),
                child: MiniEqualizer(isPlaying: true, size: 12),
              ),
            IconButton(
              icon: const Icon(
                Icons.more_vert_rounded,
                size: 16,
                color: OledTokens.textMuted,
              ),
              padding: EdgeInsets.zero,
              constraints: const BoxConstraints(minWidth: 26, minHeight: 36),
              tooltip: 'More options',
              onPressed: onMore,
            ),
          ],
        ),
      ),
      ),
    );
  }
}

class _BorderlessArtworkCard extends StatelessWidget {
  const _BorderlessArtworkCard({
    required this.track,
    required this.artSize,
    required this.radius,
    required this.isActivePlaying,
    required this.isDownloaded,
    required this.onTap,
    required this.onMore,
  });

  final Track track;
  final double artSize;
  final double radius;
  final bool isActivePlaying;
  final bool isDownloaded;
  final VoidCallback onTap;
  final VoidCallback onMore;

  @override
  Widget build(BuildContext context) {
    return TactileScale(
      onTap: onTap,
      onLongPress: onMore,
      child: RepaintBoundary(
        child: SizedBox(
          width: artSize,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Container(
              width: artSize,
              height: artSize,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(radius),
                border: Border.all(
                  color: Colors.white.withValues(alpha: 0.08),
                  width: 1,
                ),
              ),
              clipBehavior: Clip.antiAlias,
              child: Stack(
                children: [
                  _HomeSquareTrackArtwork(
                    track: track,
                    size: artSize,
                    radius: radius,
                  ),
                  if (isActivePlaying)
                    Positioned(
                      bottom: 8,
                      left: 8,
                      child: Container(
                        padding: const EdgeInsets.all(5),
                        decoration: BoxDecoration(
                          color: Colors.black.withValues(alpha: 0.65),
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: const MiniEqualizer(isPlaying: true, size: 12),
                      ),
                    ),
                  Positioned(
                    top: 6,
                    right: 6,
                    child: Material(
                      color: Colors.black.withValues(alpha: 0.55),
                      shape: const CircleBorder(),
                      clipBehavior: Clip.antiAlias,
                      child: InkWell(
                        onTap: onMore,
                        child: const Padding(
                          padding: EdgeInsets.all(5),
                          child: Icon(
                            Icons.more_vert_rounded,
                            size: 16,
                            color: Colors.white,
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 8),
            Text(
              track.title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: OledTokens.trackTitle,
            ),
            const SizedBox(height: 2),
            Row(
              children: [
                Expanded(
                  child: Text(
                    track.artist,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: OledTokens.trackSubtitle,
                  ),
                ),
                if (isDownloaded) ...[
                  const SizedBox(width: 4),
                  const DownloadedBadge(size: 12.5),
                ],
              ],
            ),
          ],
        ),
      ),
      ),
    );
  }
}

class _ArtistAvatarTile extends ConsumerWidget {
  const _ArtistAvatarTile({
    required this.artist,
    required this.onTap,
    required this.onQuickPlay,
  });

  final ArtistSpotlight artist;
  final VoidCallback onTap;
  final VoidCallback onQuickPlay;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final hasArtwork = ArtworkUpgradeService.isOfficialSquareArtwork(
      artist.artworkUrl,
    );
    final resolvedPortrait = hasArtwork
        ? artist.artworkUrl
        : ref.watch(artistPortraitUrlProvider(artist.name)).valueOrNull;

    return TactileScale(
      onTap: onTap,
      child: RepaintBoundary(
        child: SizedBox(
          width: 92,
        child: Column(
          children: [
            Stack(
              clipBehavior: Clip.none,
              children: [
                Container(
                  width: 88,
                  height: 88,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    border: Border.all(
                      color: Colors.white.withValues(alpha: 0.12),
                      width: 1,
                    ),
                  ),
                  child: TrackArtwork(
                    artworkUrl: resolvedPortrait ?? artist.artworkUrl,
                    size: 88,
                    radius: 44,
                    isCircular: true,
                    requireSquareArtwork: true,
                    fallbackIcon: Icons.person_rounded,
                    placeholderText: artist.name,
                  ),
                ),
                Positioned(
                  bottom: 0,
                  right: 0,
                  child: Material(
                    color: Colors.black.withValues(alpha: 0.72),
                    shape: CircleBorder(
                      side: BorderSide(
                        color: Colors.white.withValues(alpha: 0.16),
                      ),
                    ),
                    clipBehavior: Clip.antiAlias,
                    child: InkWell(
                      onTap: onQuickPlay,
                      child: const Padding(
                        padding: EdgeInsets.all(5),
                        child: Icon(
                          Icons.play_arrow_rounded,
                          size: 14,
                          color: Colors.white,
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Text(
              artist.name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              textAlign: TextAlign.center,
              style: OledTokens.trackSubtitle.copyWith(
                color: Colors.white,
                fontWeight: FontWeight.w500,
              ),
            ),
          ],
        ),
      ),
      ),
    );
  }
}

/// Desktop-style Quick Picks section: 4-track columns inside a manual
/// horizontal swipeable pager with Play All, active-only Refresh, crisp
/// square covers, Downloaded badges, and three-dots menu support.
class _QuickPicksSection extends StatefulWidget {
  const _QuickPicksSection({
    required this.tracks,
    required this.currentTrackId,
    required this.isPlaying,
    required this.completedIds,
    required this.isRefreshing,
    required this.onRefresh,
    required this.onPlayAll,
    required this.onTapTrack,
    required this.onMoreTrack,
  });

  final List<Track> tracks;
  final String? currentTrackId;
  final bool isPlaying;
  final Set<String> completedIds;
  final bool isRefreshing;
  final VoidCallback onRefresh;
  final VoidCallback onPlayAll;
  final ValueChanged<int> onTapTrack;
  final ValueChanged<Track> onMoreTrack;

  @override
  State<_QuickPicksSection> createState() => _QuickPicksSectionState();
}

class _QuickPicksSectionState extends State<_QuickPicksSection>
    with SingleTickerProviderStateMixin {
  late final PageController _pageController = PageController(
    viewportFraction: 0.90,
  );
  late final AnimationController _spinController = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 800),
  );

  @override
  void initState() {
    super.initState();
    if (widget.isRefreshing) {
      _spinController.repeat();
    }
  }

  @override
  void didUpdateWidget(covariant _QuickPicksSection oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.isRefreshing && !oldWidget.isRefreshing) {
      _spinController.repeat();
    } else if (!widget.isRefreshing && oldWidget.isRefreshing) {
      _spinController.stop();
      _spinController.reset();
    }
  }

  @override
  void dispose() {
    _pageController.dispose();
    _spinController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final visible = widget.tracks.take(20).toList(growable: false);
    if (visible.isEmpty) return const SizedBox.shrink();

    const rowsPerColumn = 4;
    final columnCount = (visible.length / rowsPerColumn).ceil();
    final maxRowsInFirstCol = math.min(rowsPerColumn, visible.length);
    final pagerHeight = (maxRowsInFirstCol * 64.0) + 4;

    return Column(
      key: const Key('home_quick_picks_section'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: Row(
            children: [
              const Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('Quick Picks', style: OledTokens.sectionHeader),
                    SizedBox(height: 2),
                    Text(
                      'Start listening from a song',
                      style: OledTokens.microLabel,
                    ),
                  ],
                ),
              ),
              IconButton(
                key: const Key('quick_picks_refresh_button'),
                tooltip: 'Refresh picks',
                onPressed: widget.onRefresh,
                icon: RotationTransition(
                  turns: _spinController,
                  child: Icon(
                    Icons.refresh_rounded,
                    size: 20,
                    color: Colors.white.withValues(alpha: 0.78),
                  ),
                ),
              ),
              const SizedBox(width: 4),
              OutlinedButton(
                key: const Key('quick_picks_play_all_button'),
                onPressed: widget.onPlayAll,
                style: OutlinedButton.styleFrom(
                  foregroundColor: Colors.white,
                  side: BorderSide(
                    color: Colors.white.withValues(alpha: 0.22),
                  ),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 6,
                  ),
                  minimumSize: const Size(0, 32),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(OledTokens.radiusPill),
                  ),
                ),
                child: const Text(
                  'Play all',
                  style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 10),
        RepaintBoundary(
          child: SizedBox(
            height: pagerHeight,
            child: PageView.builder(
              controller: _pageController,
              padEnds: false,
              physics: const BouncingScrollPhysics(),
              itemCount: columnCount,
              itemBuilder: (context, colIndex) {
                final start = colIndex * rowsPerColumn;
                final end = math.min(start + rowsPerColumn, visible.length);
                return Padding(
                  padding: EdgeInsets.only(
                    left: colIndex == 0 ? 16 : 6,
                    right: colIndex == columnCount - 1 ? 16 : 6,
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      for (var i = start; i < end; i++)
                        _QuickPickRowTile(
                          track: visible[i],
                          isActive: widget.currentTrackId == visible[i].id,
                          isActivePlaying:
                              widget.isPlaying &&
                              widget.currentTrackId == visible[i].id,
                          isDownloaded:
                              visible[i].source == 'local' ||
                              widget.completedIds.contains(visible[i].id),
                          onTap: () => widget.onTapTrack(i),
                          onMore: () => widget.onMoreTrack(visible[i]),
                        ),
                    ],
                  ),
                );
              },
            ),
          ),
        ),
      ],
    );
  }
}

class _QuickPickRowTile extends StatelessWidget {
  const _QuickPickRowTile({
    required this.track,
    required this.isActive,
    required this.isActivePlaying,
    required this.isDownloaded,
    required this.onTap,
    required this.onMore,
  });

  final Track track;
  final bool isActive;
  final bool isActivePlaying;
  final bool isDownloaded;
  final VoidCallback onTap;
  final VoidCallback onMore;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: 64,
      child: Material(
        color: isActive
            ? Colors.white.withValues(alpha: 0.08)
            : Colors.transparent,
        borderRadius: BorderRadius.circular(12),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          onLongPress: () {
            HapticFeedback.mediumImpact();
            onMore();
          },
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 6),
            child: Row(
              children: [
                Stack(
                  alignment: Alignment.center,
                  children: [
                    _HomeSquareTrackArtwork(
                      track: track,
                      size: 48,
                      radius: 10,
                      memCacheWidth: 160,
                    ),
                    if (isActivePlaying)
                      Container(
                        width: 48,
                        height: 48,
                        decoration: BoxDecoration(
                          color: Colors.black.withValues(alpha: 0.45),
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: const Center(
                          child: MiniEqualizer(isPlaying: true, size: 15),
                        ),
                      ),
                  ],
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        track.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: OledTokens.trackTitle.copyWith(
                          fontWeight:
                              isActive ? FontWeight.w700 : FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Row(
                        children: [
                          if (isDownloaded) ...[
                            const DownloadedBadge(size: 12),
                            const SizedBox(width: 5),
                          ],
                          Expanded(
                            child: Text(
                              track.artist,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: OledTokens.trackSubtitle,
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
                IconButton(
                  key: Key('quick_pick_more_${track.id}'),
                  tooltip: 'More options',
                  onPressed: onMore,
                  icon: Icon(
                    Icons.more_vert_rounded,
                    size: 18,
                    color: Colors.white.withValues(alpha: 0.65),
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

class _HomeSquareTrackArtwork extends ConsumerWidget {
  const _HomeSquareTrackArtwork({
    super.key,
    required this.track,
    required this.size,
    required this.radius,
    this.memCacheWidth,
  });

  final Track track;
  final double size;
  final double radius;
  final int? memCacheWidth;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final hasSquare = ArtworkUpgradeService.isOfficialSquareArtwork(
      track.artworkUrl,
    );
    final upgraded = hasSquare
        ? track.artworkUrl
        : ref.watch(upgradedTrackArtworkProvider(track)).valueOrNull;
    return TrackArtwork(
      artworkUrl: upgraded ?? track.artworkUrl,
      size: size,
      radius: radius,
      memCacheWidth: memCacheWidth,
      requireSquareArtwork: true,
    );
  }
}

class _HomeMoodChipsBar extends StatelessWidget {
  const _HomeMoodChipsBar({
    required this.selectedMood,
    required this.onSelected,
  });

  final HomeMoodFilter selectedMood;
  final ValueChanged<HomeMoodFilter> onSelected;

  @override
  Widget build(BuildContext context) {
    return RepaintBoundary(
      child: SizedBox(
        key: const Key('home_mood_chips_bar'),
        height: 36,
        child: ListView.separated(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          scrollDirection: Axis.horizontal,
          physics: const BouncingScrollPhysics(),
          itemCount: HomeMoodFilter.values.length,
          separatorBuilder: (_, _) => const SizedBox(width: 8),
          itemBuilder: (context, index) {
            final mood = HomeMoodFilter.values[index];
            final active = mood == selectedMood;
            return TactileScale(
              onTap: () => onSelected(mood),
              child: Container(
                key: Key('home_mood_chip_${mood.name}'),
                padding: const EdgeInsets.symmetric(horizontal: 14),
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: active
                      ? Colors.white
                      : OledTokens.obsidianSurface,
                  borderRadius: BorderRadius.circular(18),
                  border: Border.all(
                    color: active ? Colors.white : OledTheme.hairlineColor,
                  ),
                ),
                child: Text(
                  mood.label,
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: active ? FontWeight.w700 : FontWeight.w600,
                    color: active
                        ? OledTokens.oledBlack
                        : Colors.white.withValues(alpha: 0.88),
                  ),
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}

class _HomeShimmerSkeleton extends StatefulWidget {
  const _HomeShimmerSkeleton();

  @override
  State<_HomeShimmerSkeleton> createState() => _HomeShimmerSkeletonState();
}

class _HomeShimmerSkeletonState extends State<_HomeShimmerSkeleton>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1100),
  )..repeat(reverse: true);

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return RepaintBoundary(
      child: AnimatedBuilder(
        animation: _controller,
        builder: (context, _) {
          final pulse = Color.lerp(
            const Color(0xFF101014),
            const Color(0xFF1B1B22),
            _controller.value,
          )!;
          Widget box(double w, double h, {double radius = 12}) => Container(
                width: w,
                height: h,
                decoration: BoxDecoration(
                  color: pulse,
                  borderRadius: BorderRadius.circular(radius),
                ),
              );

          return Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                box(double.infinity, 176, radius: 18),
                const SizedBox(height: 24),
                box(156, 18, radius: 8),
                const SizedBox(height: 12),
                Row(
                  children: [
                    box(156, 156, radius: 14),
                    const SizedBox(width: 14),
                    box(156, 156, radius: 14),
                  ],
                ),
                const SizedBox(height: 24),
                box(130, 18, radius: 8),
                const SizedBox(height: 12),
                for (var i = 0; i < 4; i++) ...[
                  box(double.infinity, 54, radius: 12),
                  const SizedBox(height: 10),
                ],
              ],
            ),
          );
        },
      ),
    );
  }
}

class _HomeMixCard extends StatelessWidget {
  const _HomeMixCard({
    required this.mix,
    required this.onOpen,
    required this.onPlay,
  });

  final HomeMix mix;
  final VoidCallback onOpen;
  final VoidCallback onPlay;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: 158,
      child: GestureDetector(
        key: Key('home_mix_card_${mix.id}'),
        onTap: onOpen,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Stack(
              children: [
                _MixCollageArtwork(tracks: mix.tracks, size: 158, radius: 14),
                Positioned(
                  left: 8,
                  bottom: 8,
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 3,
                    ),
                    decoration: BoxDecoration(
                      color: Colors.black.withValues(alpha: 0.72),
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(
                        color: Colors.white.withValues(alpha: 0.16),
                      ),
                    ),
                    child: Text(
                      '${mix.tracks.length} songs',
                      style: const TextStyle(
                        fontSize: 10.5,
                        fontWeight: FontWeight.w600,
                        color: Colors.white,
                      ),
                    ),
                  ),
                ),
                Positioned(
                  right: 8,
                  bottom: 8,
                  child: TactileScale(
                    onTap: onPlay,
                    child: Container(
                      key: Key('home_mix_play_${mix.id}'),
                      width: 34,
                      height: 34,
                      decoration: BoxDecoration(
                        color: Colors.white,
                        shape: BoxShape.circle,
                        boxShadow: [
                          BoxShadow(
                            color: Colors.black.withValues(alpha: 0.45),
                            blurRadius: 8,
                          ),
                        ],
                      ),
                      child: const Icon(
                        Icons.play_arrow_rounded,
                        color: OledTokens.oledBlack,
                        size: 20,
                      ),
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Text(
              mix.title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: OledTokens.trackTitle.copyWith(fontWeight: FontWeight.w700),
            ),
            const SizedBox(height: 2),
            Text(
              mix.subtitle,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: OledTokens.trackSubtitle,
            ),
          ],
        ),
      ),
    );
  }
}

class _MixCollageArtwork extends StatelessWidget {
  const _MixCollageArtwork({
    required this.tracks,
    required this.size,
    required this.radius,
  });

  final List<Track> tracks;
  final double size;
  final double radius;

  @override
  Widget build(BuildContext context) {
    final arts = <String?>[];
    final seen = <String>{};
    for (final t in tracks) {
      final art = t.artworkUrl?.trim();
      if (art != null && art.isNotEmpty && seen.add(art)) {
        arts.add(art);
        if (arts.length >= 4) break;
      }
    }
    if (arts.length < 4) {
      final fallback = tracks.isNotEmpty ? tracks.first.artworkUrl : null;
      return TrackArtwork(
        artworkUrl: arts.isNotEmpty ? arts.first : fallback,
        size: size,
        radius: radius,
        memCacheWidth: (size * 2).round(),
        requireSquareArtwork: true,
      );
    }
    final half = size / 2;
    return ClipRRect(
      borderRadius: BorderRadius.circular(radius),
      child: SizedBox(
        width: size,
        height: size,
        child: Column(
          children: [
            Row(
              children: [
                TrackArtwork(
                  artworkUrl: arts[0],
                  size: half,
                  radius: 0,
                  memCacheWidth: (half * 2).round(),
                  requireSquareArtwork: true,
                ),
                TrackArtwork(
                  artworkUrl: arts[1],
                  size: half,
                  radius: 0,
                  memCacheWidth: (half * 2).round(),
                  requireSquareArtwork: true,
                ),
              ],
            ),
            Row(
              children: [
                TrackArtwork(
                  artworkUrl: arts[2],
                  size: half,
                  radius: 0,
                  memCacheWidth: (half * 2).round(),
                  requireSquareArtwork: true,
                ),
                TrackArtwork(
                  artworkUrl: arts[3],
                  size: half,
                  radius: 0,
                  memCacheWidth: (half * 2).round(),
                  requireSquareArtwork: true,
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

Future<void> _showHomeMixDetailSheet(
  BuildContext context,
  WidgetRef ref,
  HomeMix mix, {
  required Set<String> completedIds,
}) async {
  await showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: const Color(0xFF0A0A0D),
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
    ),
    builder: (sheetCtx) {
      return DraggableScrollableSheet(
        expand: false,
        initialChildSize: 0.82,
        minChildSize: 0.48,
        maxChildSize: 0.94,
        builder: (context, scrollController) {
          return Column(
            children: [
              const SizedBox(height: 10),
              Container(
                width: 40,
                height: 4,
                decoration: BoxDecoration(
                  color: Colors.white.withValues(alpha: 0.24),
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 16, 20, 12),
                child: Row(
                  children: [
                    _MixCollageArtwork(
                      tracks: mix.tracks,
                      size: 86,
                      radius: 14,
                    ),
                    const SizedBox(width: 14),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            mix.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: 20,
                              fontWeight: FontWeight.w700,
                              color: Colors.white,
                            ),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            mix.subtitle,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: OledTokens.trackSubtitle,
                          ),
                          const SizedBox(height: 4),
                          Text(
                            '${mix.tracks.length} songs',
                            style: OledTokens.trackSubtitle.copyWith(
                              fontSize: 11.5,
                              color: Colors.white.withValues(alpha: 0.56),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
                child: Row(
                  children: [
                    Expanded(
                      child: FilledButton.icon(
                        style: FilledButton.styleFrom(
                          backgroundColor: Colors.white,
                          foregroundColor: OledTokens.oledBlack,
                        ),
                        onPressed: () {
                          Navigator.of(sheetCtx).pop();
                          unawaited(
                            ref.read(audioHandlerProvider).playQueue(
                              mix.tracks,
                              initialIndex: 0,
                            ),
                          );
                        },
                        icon: const Icon(Icons.play_arrow_rounded),
                        label: const Text('Play All'),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: OutlinedButton.icon(
                        style: OutlinedButton.styleFrom(
                          foregroundColor: Colors.white,
                          side: BorderSide(color: OledTheme.hairlineColor),
                        ),
                        onPressed: () {
                          final shuffled = List<Track>.from(mix.tracks)
                            ..shuffle();
                          Navigator.of(sheetCtx).pop();
                          unawaited(
                            ref.read(audioHandlerProvider).playQueue(
                              shuffled,
                              initialIndex: 0,
                            ),
                          );
                        },
                        icon: const Icon(Icons.shuffle_rounded, size: 18),
                        label: const Text('Shuffle'),
                      ),
                    ),
                  ],
                ),
              ),
              const Divider(height: 1, color: Color(0xFF1A1A20)),
              Expanded(
                child: ListView.builder(
                  controller: scrollController,
                  itemCount: mix.tracks.length,
                  itemBuilder: (context, index) {
                    final track = mix.tracks[index];
                    final isDl =
                        track.source == 'local' ||
                        completedIds.contains(track.id);
                    return ListTile(
                      contentPadding: const EdgeInsets.symmetric(
                        horizontal: 20,
                        vertical: 2,
                      ),
                      leading: TrackArtwork(
                        artworkUrl: track.artworkUrl,
                        size: 46,
                        radius: 10,
                        memCacheWidth: 96,
                        requireSquareArtwork: true,
                      ),
                      title: Text(
                        track.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: OledTokens.trackTitle,
                      ),
                      subtitle: Row(
                        children: [
                          if (isDl) ...[
                            const DownloadedBadge(size: 12),
                            const SizedBox(width: 5),
                          ],
                          Expanded(
                            child: Text(
                              track.artist,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: OledTokens.trackSubtitle,
                            ),
                          ),
                        ],
                      ),
                      trailing: IconButton(
                        tooltip: 'More options',
                        icon: Icon(
                          Icons.more_vert_rounded,
                          color: Colors.white.withValues(alpha: 0.65),
                          size: 18,
                        ),
                        onPressed: () => unawaited(
                          showTrackOptionsSheet(context, ref, track),
                        ),
                      ),
                      onTap: () {
                        Navigator.of(sheetCtx).pop();
                        unawaited(
                          ref.read(audioHandlerProvider).playQueue(
                            mix.tracks,
                            initialIndex: index,
                          ),
                        );
                      },
                      onLongPress: () {
                        HapticFeedback.mediumImpact();
                        unawaited(showTrackOptionsSheet(context, ref, track));
                      },
                    );
                  },
                ),
              ),
            ],
          );
        },
      );
    },
  );
}

class _FreshFindsShelfSliver extends ConsumerWidget {
  const _FreshFindsShelfSliver({
    required this.feedFallbackTracks,
    required this.currentTrackId,
    required this.isPlaying,
    required this.completedIds,
  });

  final List<Track> feedFallbackTracks;
  final String? currentTrackId;
  final bool isPlaying;
  final Set<String> completedIds;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final freshAsync = ref.watch(freshFindsProvider);
    ref.listen<AsyncValue<FreshFindsStateResult>>(freshFindsProvider, (
      previous,
      next,
    ) {
      final isStale = next.valueOrNull?.usedStaleFallback ?? false;
      final wasStale = previous?.valueOrNull?.usedStaleFallback ?? false;
      if (isStale && !wasStale) {
        showMeloNotice(
          ScaffoldMessenger.maybeOf(context),
          'Showing saved Fresh Finds — could not refresh right now.',
        );
      }
    });
    final selectedLangPref = ref.watch(freshFindsSelectedLanguageProvider);
    final selectedGenrePref = ref.watch(freshFindsSelectedGenreProvider);
    final data = freshAsync.valueOrNull;

    final onboardingLangs =
        data?.onboardingLanguages ?? const <String>['English'];
    final languagePills =
        data?.languagePills ??
        FreshFindsService.buildLanguagePills(onboardingLangs);
    final activeLanguage =
        (selectedLangPref != null && languagePills.contains(selectedLangPref))
            ? selectedLangPref
            : (data?.activeLanguage ?? languagePills.first);
    final availableGenres = FreshFindsService.genresForSelection(
      activeLanguage: activeLanguage,
      onboardingLanguages: onboardingLangs,
    );
    final activeGenre = availableGenres.contains(selectedGenrePref)
        ? selectedGenrePref
        : FreshFindsGenre.mix;

    final rawTracks = (data != null && data.tracks.isNotEmpty)
        ? data.tracks
        : (selectedLangPref == null && selectedGenrePref == FreshFindsGenre.mix
              ? feedFallbackTracks
              : const <Track>[]);

    // Immediate reactive safety prune against current favorites/downloads.
    final favTracks =
        ref.watch(favoritesStreamProvider).valueOrNull ?? const <Track>[];
    final favIds = <String>{for (final f in favTracks) f.id};
    final favFingerprints = <String>{
      for (final f in favTracks)
        FreshFindsService.normalizeFingerprint(f.title, f.artist),
    };
    final tracks = rawTracks
        .where((t) {
          if (favIds.contains(t.id) || completedIds.contains(t.id)) {
            return false;
          }
          final fp = FreshFindsService.normalizeFingerprint(t.title, t.artist);
          return fp.isEmpty || !favFingerprints.contains(fp);
        })
        .toList(growable: false);

    final isLoading = freshAsync.isLoading;

    return SliverToBoxAdapter(
      child: Padding(
        padding: const EdgeInsets.only(bottom: 28),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Row(
                children: [
                  const Text('Fresh Finds', style: OledTokens.sectionHeader),
                  if (isLoading) ...[
                    const SizedBox(width: 8),
                    const SizedBox(
                      width: 13,
                      height: 13,
                      child: CircularProgressIndicator(
                        strokeWidth: 1.8,
                        color: Colors.white70,
                      ),
                    ),
                  ],
                  const Spacer(),
                  InkWell(
                    key: const Key('fresh_finds_refresh_button'),
                    borderRadius: BorderRadius.circular(999),
                    onTap: () {
                      HapticFeedback.selectionClick();
                      ref.read(freshFindsServiceProvider).invalidateMemoryCache();
                      ref.read(freshFindsRefreshNonceProvider.notifier).state++;
                    },
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 5,
                      ),
                      decoration: BoxDecoration(
                        color: const Color(0xFF18181B),
                        borderRadius: BorderRadius.circular(999),
                        border: Border.all(
                          color: Colors.white.withValues(alpha: 0.12),
                        ),
                      ),
                      child: const Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.refresh_rounded,
                            size: 14,
                            color: Colors.white70,
                          ),
                          SizedBox(width: 4),
                          Text(
                            'Refresh',
                            style: TextStyle(
                              fontSize: 11.5,
                              fontWeight: FontWeight.w600,
                              color: Colors.white70,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 10),
            // Language Pills Row + Edit Languages
            SizedBox(
              key: const Key('fresh_finds_language_row'),
              height: 32,
              child: ListView(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(horizontal: 16),
                physics: const BouncingScrollPhysics(),
                children: [
                  for (final lang in languagePills) ...[
                    _FreshFilterPill(
                      key: Key('fresh_finds_lang_$lang'),
                      label: lang,
                      selected: activeLanguage == lang,
                      onTap: () {
                        HapticFeedback.selectionClick();
                        ref
                            .read(freshFindsSelectedLanguageProvider.notifier)
                            .state = lang;
                        if (lang != 'All' &&
                            !FreshFindsService.isIndianLanguage(lang) &&
                            ref.read(freshFindsSelectedGenreProvider) ==
                                FreshFindsGenre.dhh) {
                          ref
                              .read(freshFindsSelectedGenreProvider.notifier)
                              .state = FreshFindsGenre.mix;
                        }
                      },
                    ),
                    const SizedBox(width: 8),
                  ],
                  _FreshFilterPill(
                    key: const Key('fresh_finds_edit_languages_button'),
                    label: '+ Edit Languages',
                    selected: false,
                    onTap: () async {
                      HapticFeedback.selectionClick();
                      await showEditMusicTasteSheet(context);
                      if (!context.mounted) return;
                      ref.read(freshFindsServiceProvider).invalidateMemoryCache();
                      ref.invalidate(freshFindsProvider);
                    },
                  ),
                ],
              ),
            ),
            const SizedBox(height: 8),
            // Context-Aware Genre / Mood Pills Row
            SizedBox(
              key: const Key('fresh_finds_genre_row'),
              height: 30,
              child: ListView(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(horizontal: 16),
                physics: const BouncingScrollPhysics(),
                children: [
                  for (final genre in availableGenres) ...[
                    _FreshFilterPill(
                      key: Key('fresh_finds_genre_${genre.name}'),
                      label: genre.label,
                      selected: activeGenre == genre,
                      compact: true,
                      onTap: () {
                        HapticFeedback.selectionClick();
                        ref
                            .read(freshFindsSelectedGenreProvider.notifier)
                            .state = genre;
                      },
                    ),
                    const SizedBox(width: 7),
                  ],
                ],
              ),
            ),
            const SizedBox(height: 12),
            if (tracks.isNotEmpty)
              RepaintBoundary(
                child: SizedBox(
                  height: 198,
                  child: ListView.separated(
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    scrollDirection: Axis.horizontal,
                    physics: const BouncingScrollPhysics(),
                    itemCount: tracks.length,
                    separatorBuilder: (_, _) => const SizedBox(width: 14),
                    itemBuilder: (context, index) {
                      final track = tracks[index];
                      return _BorderlessArtworkCard(
                        track: track,
                        artSize: 144,
                        radius: 14,
                        isActivePlaying:
                            isPlaying && currentTrackId == track.id,
                        isDownloaded:
                            track.source == 'local' ||
                            completedIds.contains(track.id),
                        onTap: () {
                          unawaited(
                            ref.read(audioHandlerProvider).playQueue(
                              tracks,
                              initialIndex: index,
                            ),
                          );
                        },
                        onMore: () {
                          unawaited(
                            showTrackOptionsSheet(context, ref, track),
                          );
                        },
                      );
                    },
                  ),
                ),
              )
            else if (isLoading)
              SizedBox(
                height: 198,
                child: ListView.separated(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  scrollDirection: Axis.horizontal,
                  physics: const NeverScrollableScrollPhysics(),
                  itemCount: 3,
                  separatorBuilder: (_, _) => const SizedBox(width: 14),
                  itemBuilder: (_, _) => Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Container(
                        width: 144,
                        height: 144,
                        decoration: BoxDecoration(
                          color: const Color(0xFF18181B),
                          borderRadius: BorderRadius.circular(14),
                        ),
                      ),
                      const SizedBox(height: 8),
                      Container(
                        width: 108,
                        height: 12,
                        decoration: BoxDecoration(
                          color: const Color(0xFF18181B),
                          borderRadius: BorderRadius.circular(6),
                        ),
                      ),
                    ],
                  ),
                ),
              )
            else
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 16,
                  ),
                  decoration: BoxDecoration(
                    color: const Color(0xFF09090B),
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(
                      color: Colors.white.withValues(alpha: 0.08),
                    ),
                  ),
                  child: Row(
                    children: [
                      const Expanded(
                        child: Text(
                          'No new picks matched this mix yet — tap Refresh or switch filters.',
                          style: OledTokens.trackSubtitle,
                        ),
                      ),
                      const SizedBox(width: 10),
                      TextButton(
                        key: const Key('fresh_finds_empty_refresh_button'),
                        onPressed: () {
                          ref
                              .read(freshFindsServiceProvider)
                              .invalidateMemoryCache();
                          ref
                              .read(freshFindsRefreshNonceProvider.notifier)
                              .state++;
                        },
                        child: const Text(
                          'Refresh',
                          style: TextStyle(color: Colors.white),
                        ),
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

class _FreshFilterPill extends StatelessWidget {
  const _FreshFilterPill({
    super.key,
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
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final inactiveFill = isDark
        ? Colors.white.withValues(alpha: 0.06)
        : Colors.black.withValues(alpha: 0.05);
    final inactiveBorder = isDark
        ? Colors.white.withValues(alpha: 0.11)
        : Colors.black.withValues(alpha: 0.12);
    final activeFill = isDark
        ? const Color(0xFFF2F2F2)
        : const Color(0xFF18181B);
    final activeText = isDark ? OledTokens.oledBlack : Colors.white;
    final inactiveText = (isDark ? Colors.white : Colors.black).withValues(
      alpha: 0.72,
    );
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: EdgeInsets.symmetric(
          horizontal: compact ? 11 : 12,
          vertical: compact ? 5 : 6,
        ),
        decoration: BoxDecoration(
          color: selected ? activeFill : inactiveFill,
          borderRadius: BorderRadius.circular(999),
          border: Border.all(
            color: selected ? activeFill : inactiveBorder,
          ),
        ),
        child: Center(
          child: Text(
            label,
            style: TextStyle(
              fontSize: compact ? 11.5 : 12,
              fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
              color: selected ? activeText : inactiveText,
            ),
          ),
        ),
      ),
    );
  }
}
