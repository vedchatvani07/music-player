import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../audio/audio_providers.dart';
import '../core/theme/oled_tokens.dart';
import '../core/utils/formatters.dart';
import '../core/utils/track_normalization.dart';
import '../data/db/app_database.dart';
import '../data/models/download_item.dart';
import '../data/models/track.dart';
import '../data/services/artist_album_service.dart';
import '../data/services/playlist_import_service.dart';
import '../data/services/search_suggestions_service.dart';
import '../features/discovery/unheard_tuner_bar.dart';
import '../theme/oled_theme.dart';
import '../widgets/download_source_sheet.dart';
import '../widgets/mini_equalizer.dart';
import '../widgets/offline_status_banner.dart';
import '../widgets/spotify_import_sheet.dart';
import '../widgets/swipeable_track_tile.dart';
import '../widgets/tactile_scale.dart';
import '../widgets/downloaded_badge.dart';
import '../widgets/track_artwork.dart';
import '../widgets/track_options_sheet.dart';

enum SearchCategoryFilter { all, songs, artists, albums }

/// Apple Music-inspired OLED Search screen with frosted header, 300ms
/// debounced live search, multi-source playlist URL detection, category filter
/// pills (`All | Songs | Artists | Albums`), and Recent Searches persistence.
class SearchScreen extends ConsumerStatefulWidget {
  const SearchScreen({super.key});

  @override
  ConsumerState<SearchScreen> createState() => _SearchScreenState();
}

class _SearchScreenState extends ConsumerState<SearchScreen> {
  final TextEditingController _searchController = TextEditingController();
  final FocusNode _searchFocusNode = FocusNode();
  final ValueNotifier<bool> _hasQueryNotifier = ValueNotifier<bool>(false);
  Timer? _debounceTimer;
  Timer? _suggestionDebounceTimer;
  CancelToken? _searchCancelToken;
  CancelToken? _suggestionCancelToken;
  int _suggestionRequestId = 0;

  List<Track> _songResults = const [];
  List<ArtistSearchHit> _artistResults = const [];
  List<AlbumSearchHit> _albumResults = const [];
  List<SearchSuggestion> _suggestions = const [];
  bool _showSuggestions = false;
  SearchCategoryFilter _activeCategory = SearchCategoryFilter.all;
  bool _searching = false;
  String? _statusMessage;
  String? _lastAutoTriggeredImportUrl;

  @override
  void initState() {
    super.initState();
    _searchFocusNode.addListener(_handleFocusChange);
  }

  void _handleFocusChange() {
    if (!mounted) return;
    if (_searchFocusNode.hasFocus && _searchController.text.trim().isNotEmpty) {
      _requestSuggestions(_searchController.text.trim());
    } else if (!_searchFocusNode.hasFocus && _showSuggestions) {
      setState(() => _showSuggestions = false);
    }
  }

  @override
  void dispose() {
    _searchFocusNode.removeListener(_handleFocusChange);
    _searchFocusNode.dispose();
    _debounceTimer?.cancel();
    _suggestionDebounceTimer?.cancel();
    _searchCancelToken?.cancel();
    _suggestionCancelToken?.cancel();
    _searchController.dispose();
    _hasQueryNotifier.dispose();
    super.dispose();
  }

  void _dismissSuggestions({bool clearList = false}) {
    _suggestionDebounceTimer?.cancel();
    _suggestionCancelToken?.cancel();
    _suggestionRequestId++;
    if (!mounted) return;
    if (_showSuggestions || (clearList && _suggestions.isNotEmpty)) {
      setState(() {
        _showSuggestions = false;
        if (clearList) _suggestions = const [];
      });
    }
  }

  void _requestSuggestions(String trimmed) {
    _suggestionDebounceTimer?.cancel();
    _suggestionCancelToken?.cancel();
    final reqId = ++_suggestionRequestId;
    final svc = ref.read(searchSuggestionsServiceProvider);

    unawaited(() async {
      final local = await svc.fetchLocalSuggestions(trimmed, limit: 3);
      if (!mounted ||
          reqId != _suggestionRequestId ||
          _searchController.text.trim() != trimmed ||
          !_searchFocusNode.hasFocus) {
        return;
      }
      if (local.isNotEmpty) {
        setState(() {
          _suggestions = local;
          _showSuggestions = true;
        });
      }
    }());

    _suggestionDebounceTimer = Timer(const Duration(milliseconds: 180), () {
      if (!mounted || reqId != _suggestionRequestId) return;
      final token = CancelToken();
      _suggestionCancelToken = token;
      unawaited(() async {
        final merged = await svc.fetchSuggestions(trimmed, cancelToken: token);
        if (!mounted ||
            token.isCancelled ||
            reqId != _suggestionRequestId ||
            _searchController.text.trim() != trimmed ||
            !_searchFocusNode.hasFocus) {
          return;
        }
        setState(() {
          _suggestions = merged;
          _showSuggestions = merged.isNotEmpty;
        });
      }());
    });
  }

  void _onQueryChanged(String value) {
    final trimmed = value.trim();
    _hasQueryNotifier.value = trimmed.isNotEmpty;

    if (PlaylistImportService.isSupportedPlaylistUrl(trimmed)) {
      _debounceTimer?.cancel();
      _dismissSuggestions(clearList: true);
      if (_lastAutoTriggeredImportUrl != trimmed) {
        _lastAutoTriggeredImportUrl = trimmed;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) {
            unawaited(
              showImportPlaylistSheet(context, ref, initialUrl: trimmed),
            );
          }
        });
      }
      return;
    }

    _lastAutoTriggeredImportUrl = null;
    _debounceTimer?.cancel();

    if (trimmed.isEmpty) {
      _searchCancelToken?.cancel();
      _dismissSuggestions(clearList: true);
      setState(() {
        _songResults = const [];
        _artistResults = const [];
        _albumResults = const [];
        _searching = false;
        _statusMessage = null;
        _activeCategory = SearchCategoryFilter.all;
      });
      return;
    }

    if (_searchFocusNode.hasFocus) {
      _requestSuggestions(trimmed);
    }

    _debounceTimer = Timer(const Duration(milliseconds: 300), () {
      if (mounted) {
        unawaited(_runSearch(recordHistory: false));
      }
    });
  }

  Future<void> _runSearch({bool recordHistory = true}) async {
    final query = _searchController.text.trim();
    _hasQueryNotifier.value = query.isNotEmpty;
    if (query.isEmpty) return;

    if (recordHistory) {
      _dismissSuggestions();
      FocusScope.of(context).unfocus();
      unawaited(ref.read(libraryDaoProvider).addRecentSearch(query));
    }

    if (PlaylistImportService.isSupportedPlaylistUrl(query)) {
      _dismissSuggestions(clearList: true);
      FocusScope.of(context).unfocus();
      await showImportPlaylistSheet(context, ref, initialUrl: query);
      return;
    }

    _searchCancelToken?.cancel();
    final token = CancelToken();
    _searchCancelToken = token;

    setState(() {
      _searching = true;
      _statusMessage = null;
    });

    try {
      final isOffline = ref.read(downloadedOnlyModeProvider);
      final resultsFuture = ref
          .read(streamResolverProvider)
          .searchAll(query, cancelToken: token);
      final richFuture = isOffline
          ? Future<RichSearchResult>.value(const RichSearchResult())
          : ref
                .read(artistAlbumServiceProvider)
                .searchArtistsAndAlbums(query, cancelToken: token)
                .catchError((_) => const RichSearchResult());

      final songs = await resultsFuture;
      final rich = await richFuture;
      if (!mounted || token.isCancelled) return;

      final dedupArtists = deduplicateArtistEntries<ArtistSearchHit>(
        rich.artists,
        nameOf: (a) => a.name,
        artworkOf: (a) => a.artworkUrl,
        onMerge: (winner, loser) {
          final hasArt =
              winner.artworkUrl != null && winner.artworkUrl!.trim().isNotEmpty;
          return ArtistSearchHit(
            id: winner.id,
            name: cleanDisplayArtistName(winner.name),
            artworkUrl: hasArt ? winner.artworkUrl : loser.artworkUrl,
          );
        },
      );

      setState(() {
        _songResults = songs;
        _artistResults = dedupArtists;
        _albumResults = rich.albums;
        _searching = false;
        _statusMessage =
            (songs.isEmpty && dedupArtists.isEmpty && rich.albums.isEmpty)
                ? 'No matching songs found'
                : null;
      });
    } catch (_) {
      if (!mounted || token.isCancelled) return;
      setState(() {
        _searching = false;
        _statusMessage = 'Unable to search right now';
      });
    }
  }

  void _openArtist(ArtistSearchHit hit) {
    _searchCancelToken?.cancel();
    final artParam = hit.artworkUrl != null && hit.artworkUrl!.isNotEmpty
        ? '&art=${Uri.encodeComponent(hit.artworkUrl!)}'
        : '';
    context.push(
      '/artist/${Uri.encodeComponent(hit.id)}?name=${Uri.encodeComponent(hit.name)}$artParam',
      extra: <String, String?>{
        'name': hit.name,
        'artworkUrl': hit.artworkUrl,
      },
    );
  }

  void _openAlbum(AlbumSearchHit hit) {
    final artParam = hit.artworkUrl != null && hit.artworkUrl!.isNotEmpty
        ? '&art=${Uri.encodeComponent(hit.artworkUrl!)}'
        : '';
    context.push(
      '/album/${Uri.encodeComponent(hit.id)}?title=${Uri.encodeComponent(hit.title)}&artist=${Uri.encodeComponent(hit.artist)}$artParam',
      extra: <String, String?>{
        'title': hit.title,
        'artist': hit.artist,
        'artworkUrl': hit.artworkUrl,
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final downloadsList = ref.watch(downloadsListProvider).valueOrNull ?? const [];
    final downloadsMap = {for (final d in downloadsList) d.trackId: d};
    final currentTrackId = ref.watch(
      currentTrackProvider.select((v) => v.valueOrNull?.id),
    );
    final isPlaying = ref.watch(
      playbackStateProvider.select((v) => v.valueOrNull?.playing ?? false),
    );
    final libraryDao = ref.watch(libraryDaoProvider);
    final downloadedOnly = ref.watch(downloadedOnlyModeProvider);
    final completedIds = ref.watch(completedDownloadIdsProvider);
    final bottomReserve = MediaQuery.paddingOf(context).bottom + 148;

    final visibleSongs = downloadedOnly
        ? _songResults
            .where((t) => t.source == 'local' || completedIds.contains(t.id))
            .toList(growable: false)
        : _songResults;
    final visibleArtists =
        downloadedOnly ? const <ArtistSearchHit>[] : _artistResults;
    final visibleAlbums =
        downloadedOnly ? const <AlbumSearchHit>[] : _albumResults;

    final hasAnyResults =
        visibleSongs.isNotEmpty ||
        visibleArtists.isNotEmpty ||
        visibleAlbums.isNotEmpty;

    return Scaffold(
      backgroundColor: OledTokens.oledBlack,
      body: SafeArea(
        bottom: false,
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 14, 16, 10),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text('Search', style: OledTokens.displayTitle),
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      Expanded(
                        child: Container(
                          decoration: BoxDecoration(
                            color: const Color(0xFF141418).withValues(alpha: 0.72),
                            borderRadius: BorderRadius.circular(14),
                            border: Border.all(
                              color: Colors.white.withValues(alpha: 0.10),
                              width: 1,
                            ),
                          ),
                          child: TapRegion(
                            groupId: 'search_autocomplete_group',
                            onTapOutside: (_) {
                              if (_showSuggestions) {
                                _dismissSuggestions();
                              }
                            },
                            child: TextField(
                              controller: _searchController,
                              focusNode: _searchFocusNode,
                              style: OledTokens.trackTitle,
                              textInputAction: TextInputAction.search,
                              onChanged: _onQueryChanged,
                              onSubmitted: (_) => unawaited(_runSearch()),
                              decoration: InputDecoration(
                                hintText: 'Songs, artists, albums, or playlist link',
                                hintStyle: OledTokens.trackSubtitle,
                                prefixIcon: const Icon(
                                  Icons.search_rounded,
                                  color: OledTokens.textSecondary,
                                ),
                                suffixIcon: ValueListenableBuilder<bool>(
                                  valueListenable: _hasQueryNotifier,
                                  builder: (context, hasQuery, _) {
                                    if (!hasQuery) return const SizedBox.shrink();
                                    return IconButton(
                                      tooltip: 'Clear search',
                                      icon: const Icon(
                                        Icons.close_rounded,
                                        size: 18,
                                        color: OledTokens.textSecondary,
                                      ),
                                      onPressed: () {
                                        _searchController.clear();
                                        _onQueryChanged('');
                                      },
                                    );
                                  },
                                ),
                                border: InputBorder.none,
                                contentPadding: const EdgeInsets.symmetric(
                                  horizontal: 14,
                                  vertical: 13,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      FilledButton(
                        onPressed: _searching
                            ? null
                            : () => unawaited(_runSearch()),
                        style: FilledButton.styleFrom(
                          backgroundColor: Colors.white,
                          foregroundColor: OledTokens.oledBlack,
                          padding: const EdgeInsets.symmetric(
                            horizontal: 16,
                            vertical: 14,
                          ),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(14),
                          ),
                        ),
                        child: _searching
                            ? const SizedBox(
                                width: 18,
                                height: 18,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                  color: OledTokens.oledBlack,
                                ),
                              )
                            : const Text(
                                'Go',
                                style: TextStyle(fontWeight: FontWeight.w700),
                              ),
                      ),
                    ],
                  ),
                  if (hasAnyResults) ...[
                    const SizedBox(height: 10),
                    SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      child: Row(
                        children: [
                          _FilterPill(
                            label: 'All',
                            selected:
                                _activeCategory == SearchCategoryFilter.all,
                            onTap: () => setState(
                              () =>
                                  _activeCategory = SearchCategoryFilter.all,
                            ),
                          ),
                          const SizedBox(width: 8),
                          _FilterPill(
                            label: 'Songs',
                            selected:
                                _activeCategory == SearchCategoryFilter.songs,
                            onTap: () => setState(
                              () =>
                                  _activeCategory = SearchCategoryFilter.songs,
                            ),
                          ),
                          const SizedBox(width: 8),
                          _FilterPill(
                            label: 'Artists',
                            selected:
                                _activeCategory == SearchCategoryFilter.artists,
                            onTap: () => setState(
                              () => _activeCategory =
                                  SearchCategoryFilter.artists,
                            ),
                          ),
                          const SizedBox(width: 8),
                          _FilterPill(
                            label: 'Albums',
                            selected:
                                _activeCategory == SearchCategoryFilter.albums,
                            onTap: () => setState(
                              () => _activeCategory =
                                  SearchCategoryFilter.albums,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                  const OfflineStatusBanner(margin: EdgeInsets.only(top: 10)),
                ],
              ),
            ),
            Expanded(
              child: Stack(
                children: [
                  NotificationListener<ScrollStartNotification>(
                    onNotification: (_) {
                      if (_showSuggestions || _searchFocusNode.hasFocus) {
                        _dismissSuggestions();
                        _searchFocusNode.unfocus();
                      }
                      return false;
                    },
                    child: ListView(
                      padding: EdgeInsets.fromLTRB(16, 4, 16, bottomReserve),
                      physics: const BouncingScrollPhysics(
                        parent: AlwaysScrollableScrollPhysics(),
                      ),
                      children: [
                  if (_statusMessage != null)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 28),
                      child: Center(
                        child: Text(
                          _statusMessage!,
                          style: OledTokens.trackSubtitle,
                        ),
                      ),
                    )
                  else if (!hasAnyResults) ...[
                    Padding(
                      padding: const EdgeInsets.only(top: 6, bottom: 16),
                      child: Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          OutlinedButton.icon(
                            onPressed: () =>
                                unawaited(showUnheardTunerSheet(context)),
                            style: OutlinedButton.styleFrom(
                              foregroundColor: Colors.white,
                              backgroundColor: OledTokens.obsidianSurface,
                              side: BorderSide(color: OledTheme.hairlineColor),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(
                                  OledTokens.radiusPill,
                                ),
                              ),
                            ),
                            icon: const Icon(Icons.tune_rounded, size: 16),
                            label: const Text(
                              'Unheard Tuner',
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                          OutlinedButton.icon(
                            onPressed: () {
                              HapticFeedback.selectionClick();
                              ref
                                  .read(activeShellBranchIndexProvider.notifier)
                                  .state = 1;
                              context.go('/dig');
                            },
                            style: OutlinedButton.styleFrom(
                              foregroundColor: Colors.white,
                              backgroundColor: OledTokens.obsidianSurface,
                              side: BorderSide(color: OledTheme.hairlineColor),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(
                                  OledTokens.radiusPill,
                                ),
                              ),
                            ),
                            icon: const Icon(Icons.swipe_rounded, size: 16),
                            label: const Text(
                              'Crate Digging',
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                    StreamBuilder<List<RecentSearchRow>>(
                      stream: libraryDao.watchRecentSearches(limit: 10),
                      builder: (context, snapshot) {
                        final recents =
                            snapshot.data ?? const <RecentSearchRow>[];
                        if (recents.isEmpty) {
                          return const Padding(
                            padding: EdgeInsets.symmetric(vertical: 28),
                            child: Center(
                              child: Text(
                                'Search for songs, artists, albums, or paste a playlist link',
                                style: OledTokens.trackSubtitle,
                                textAlign: TextAlign.center,
                              ),
                            ),
                          );
                        }
                        return Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                const Expanded(
                                  child: Text(
                                    'Recent Searches',
                                    style: OledTokens.sectionHeader,
                                  ),
                                ),
                                TextButton(
                                  onPressed: () => unawaited(
                                    libraryDao.clearRecentSearches(),
                                  ),
                                  child: Text(
                                    'Clear',
                                    style: OledTokens.trackSubtitle.copyWith(
                                      color: Colors.white,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 6),
                            ...recents.map((row) {
                              return Material(
                                type: MaterialType.transparency,
                                child: ListTile(
                                  contentPadding: EdgeInsets.zero,
                                  leading: const Icon(
                                    Icons.history_rounded,
                                    color: OledTokens.textSecondary,
                                    size: 20,
                                  ),
                                  title: Text(
                                    row.query,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: OledTokens.trackTitle,
                                  ),
                                  trailing: IconButton(
                                    tooltip: 'Remove search',
                                    icon: const Icon(
                                      Icons.close_rounded,
                                      size: 18,
                                      color: OledTokens.textMuted,
                                    ),
                                    onPressed: () => unawaited(
                                      libraryDao.deleteRecentSearch(row.query),
                                    ),
                                  ),
                                  onTap: () {
                                    _searchController.text = row.query;
                                    unawaited(_runSearch());
                                  },
                                ),
                              );
                            }),
                          ],
                        );
                      },
                    ),
                  ]
                  else if (_activeCategory == SearchCategoryFilter.all) ...[
                    if (visibleArtists.isNotEmpty) ...[
                      const Text('Artists', style: OledTokens.sectionHeader),
                      const SizedBox(height: 10),
                      RepaintBoundary(
                        child: SizedBox(
                          height: 104,
                          child: ListView.separated(
                            scrollDirection: Axis.horizontal,
                            physics: const BouncingScrollPhysics(),
                            itemCount: visibleArtists.length,
                            separatorBuilder: (_, _) =>
                                const SizedBox(width: 14),
                            itemBuilder: (context, index) {
                              final hit = visibleArtists[index];
                              return TactileScale(
                                onTap: () => _openArtist(hit),
                                child: SizedBox(
                                  width: 78,
                                  child: Column(
                                    children: [
                                      TrackArtwork(
                                        artworkUrl: hit.artworkUrl,
                                        size: 68,
                                        radius: 34,
                                        isCircular: true,
                                        fallbackIcon: Icons.person_rounded,
                                      ),
                                      const SizedBox(height: 6),
                                      Text(
                                        hit.name,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        textAlign: TextAlign.center,
                                        style: OledTokens.microLabel.copyWith(
                                          color: Colors.white,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              );
                            },
                          ),
                        ),
                      ),
                      const SizedBox(height: 16),
                    ],
                    if (visibleAlbums.isNotEmpty) ...[
                      const Text('Albums', style: OledTokens.sectionHeader),
                      const SizedBox(height: 10),
                      RepaintBoundary(
                        child: SizedBox(
                          height: 158,
                          child: ListView.separated(
                            scrollDirection: Axis.horizontal,
                            physics: const BouncingScrollPhysics(),
                            itemCount: visibleAlbums.length,
                            separatorBuilder: (_, _) =>
                                const SizedBox(width: 12),
                            itemBuilder: (context, index) {
                              final album = visibleAlbums[index];
                              return TactileScale(
                                onTap: () => _openAlbum(album),
                                child: SizedBox(
                                  width: 112,
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      TrackArtwork(
                                        artworkUrl: album.artworkUrl,
                                        size: 112,
                                        radius: 12,
                                        fallbackIcon: Icons.album_rounded,
                                      ),
                                      const SizedBox(height: 6),
                                      Text(
                                        album.title,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: OledTokens.trackTitle.copyWith(
                                          fontSize: 13,
                                        ),
                                      ),
                                      Text(
                                        'Album · ${album.artist}',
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
                      ),
                      const SizedBox(height: 18),
                    ],
                    if (visibleSongs.isNotEmpty) ...[
                      const Text('Songs', style: OledTokens.sectionHeader),
                      const SizedBox(height: 10),
                      ...visibleSongs.take(25).map((track) {
                        return SwipeableTrackTile(
                          onPlayNext: () => unawaited(
                            ref.read(audioHandlerProvider).playNext(track),
                          ),
                          onEnqueue: () => unawaited(
                            ref.read(audioHandlerProvider).enqueueTrack(track),
                          ),
                          child: _SearchTrackRow(
                            track: track,
                            downloadItem: downloadsMap[track.id],
                            isActivePlaying:
                                isPlaying && currentTrackId == track.id,
                            onPlay: () {
                              HapticFeedback.selectionClick();
                              unawaited(
                                ref
                                    .read(audioHandlerProvider)
                                    .playTrackFromSource(
                                      track,
                                      playSource: 'search',
                                    ),
                              );
                            },
                            onDownload: () => unawaited(
                              showDownloadSourceSheet(context, ref, track),
                            ),
                            onMore: () => unawaited(
                              showTrackOptionsSheet(context, ref, track),
                            ),
                          ),
                        );
                      }),
                    ],
                  ] else if (_activeCategory == SearchCategoryFilter.songs) ...[
                    if (visibleSongs.isNotEmpty) ...[
                      const Text('Songs', style: OledTokens.sectionHeader),
                      const SizedBox(height: 10),
                      ...visibleSongs.map((track) {
                        return SwipeableTrackTile(
                          onPlayNext: () => unawaited(
                            ref.read(audioHandlerProvider).playNext(track),
                          ),
                          onEnqueue: () => unawaited(
                            ref.read(audioHandlerProvider).enqueueTrack(track),
                          ),
                          child: _SearchTrackRow(
                            track: track,
                            downloadItem: downloadsMap[track.id],
                            isActivePlaying:
                                isPlaying && currentTrackId == track.id,
                            onPlay: () {
                              HapticFeedback.selectionClick();
                              unawaited(
                                ref
                                    .read(audioHandlerProvider)
                                    .playTrackFromSource(
                                      track,
                                      playSource: 'search',
                                    ),
                              );
                            },
                            onDownload: () => unawaited(
                              showDownloadSourceSheet(context, ref, track),
                            ),
                            onMore: () => unawaited(
                              showTrackOptionsSheet(context, ref, track),
                            ),
                          ),
                        );
                      }),
                    ] else
                      const Padding(
                        padding: EdgeInsets.symmetric(vertical: 20),
                        child: Center(
                          child: Text(
                            'No matching songs found',
                            style: OledTokens.trackSubtitle,
                          ),
                        ),
                      ),
                  ] else if (_activeCategory == SearchCategoryFilter.artists) ...[
                    if (visibleArtists.isNotEmpty) ...[
                      const Text('Artists', style: OledTokens.sectionHeader),
                      const SizedBox(height: 10),
                      ...visibleArtists.map((hit) {
                        return Padding(
                          padding: const EdgeInsets.only(bottom: 8),
                          child: TactileScale(
                            onTap: () => _openArtist(hit),
                            child: Material(
                              color: OledTokens.obsidianSurface,
                              clipBehavior: Clip.antiAlias,
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(
                                  OledTokens.radiusCard,
                                ),
                                side: BorderSide(color: OledTheme.hairlineColor),
                              ),
                              child: ListTile(
                                onTap: () => _openArtist(hit),
                                leading: TrackArtwork(
                                  artworkUrl: hit.artworkUrl,
                                  size: 52,
                                  radius: 26,
                                  isCircular: true,
                                  fallbackIcon: Icons.person_rounded,
                                ),
                                title: Text(
                                  hit.name,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: OledTokens.trackTitle,
                                ),
                                subtitle: const Text(
                                  'Artist',
                                  style: OledTokens.trackSubtitle,
                                ),
                                trailing: const Icon(
                                  Icons.chevron_right_rounded,
                                  color: OledTokens.textMuted,
                                ),
                              ),
                            ),
                          ),
                        );
                      }),
                    ] else
                      const Padding(
                        padding: EdgeInsets.symmetric(vertical: 20),
                        child: Center(
                          child: Text(
                            'No matching artists found',
                            style: OledTokens.trackSubtitle,
                          ),
                        ),
                      ),
                  ] else if (_activeCategory == SearchCategoryFilter.albums) ...[
                    if (visibleAlbums.isNotEmpty) ...[
                      const Text('Albums', style: OledTokens.sectionHeader),
                      const SizedBox(height: 12),
                      GridView.builder(
                        shrinkWrap: true,
                        physics: const NeverScrollableScrollPhysics(),
                        itemCount: visibleAlbums.length,
                        gridDelegate:
                            const SliverGridDelegateWithFixedCrossAxisCount(
                          crossAxisCount: 2,
                          crossAxisSpacing: 14,
                          mainAxisSpacing: 14,
                          childAspectRatio: 0.74,
                        ),
                        itemBuilder: (context, index) {
                          final album = visibleAlbums[index];
                          final subtitle = [
                            album.artist,
                            if (album.year != null && album.year!.isNotEmpty)
                              album.year!,
                          ].join(' · ');
                          return LayoutBuilder(
                            builder: (context, constraints) {
                              final artSize = constraints.maxWidth;
                              return TactileScale(
                                onTap: () => _openAlbum(album),
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    TrackArtwork(
                                      artworkUrl: album.artworkUrl,
                                      size: artSize,
                                      radius: 14,
                                      fallbackIcon: Icons.album_rounded,
                                    ),
                                    const SizedBox(height: 8),
                                    Text(
                                      album.title,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: OledTokens.trackTitle,
                                    ),
                                    const SizedBox(height: 2),
                                    Text(
                                      subtitle,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: OledTokens.microLabel,
                                    ),
                                  ],
                                ),
                              );
                            },
                          );
                        },
                      ),
                    ] else
                      const Padding(
                        padding: EdgeInsets.symmetric(vertical: 20),
                        child: Center(
                          child: Text(
                            'No matching albums found',
                            style: OledTokens.trackSubtitle,
                          ),
                        ),
                      ),
                  ],
                ],
              ),
            ),
                  if (_showSuggestions && _suggestions.isNotEmpty)
                    Positioned(
                      top: 0,
                      left: 16,
                      right: 16,
                      child: TapRegion(
                        groupId: 'search_autocomplete_group',
                        child: Material(
                          color: const Color(0xFF18181B).withValues(alpha: 0.96),
                          elevation: 10,
                          shadowColor: Colors.black.withValues(alpha: 0.65),
                          clipBehavior: Clip.antiAlias,
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(14),
                            side: BorderSide(
                              color: Colors.white.withValues(alpha: 0.12),
                            ),
                          ),
                          child: ConstrainedBox(
                            constraints: const BoxConstraints(maxHeight: 336),
                            child: ListView.separated(
                              shrinkWrap: true,
                              padding: const EdgeInsets.symmetric(vertical: 4),
                              itemCount: _suggestions.length,
                              separatorBuilder: (_, _) => Divider(
                                height: 1,
                                color: Colors.white.withValues(alpha: 0.06),
                              ),
                              itemBuilder: (context, index) {
                                final s = _suggestions[index];
                                final isLocal =
                                    s.source == SearchSuggestionSource.local;
                                return InkWell(
                                  onTap: () {
                                    HapticFeedback.selectionClick();
                                    _searchController.value = TextEditingValue(
                                      text: s.text,
                                      selection: TextSelection.collapsed(
                                        offset: s.text.length,
                                      ),
                                    );
                                    _hasQueryNotifier.value =
                                        s.text.trim().isNotEmpty;
                                    _dismissSuggestions();
                                    unawaited(_runSearch(recordHistory: true));
                                  },
                                  child: Padding(
                                    padding: const EdgeInsets.fromLTRB(
                                      14,
                                      9,
                                      6,
                                      9,
                                    ),
                                    child: Row(
                                      children: [
                                        Icon(
                                          isLocal
                                              ? Icons.history_rounded
                                              : Icons.search_rounded,
                                          size: 18,
                                          color: isLocal
                                              ? const Color(0xFFFBBF24)
                                              : OledTokens.textSecondary,
                                        ),
                                        const SizedBox(width: 12),
                                        Expanded(
                                          child: Text(
                                            s.text,
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: OledTokens.trackTitle,
                                          ),
                                        ),
                                        if (s.subtitle != null &&
                                            s.subtitle!.isNotEmpty) ...[
                                          const SizedBox(width: 6),
                                          Text(
                                            s.subtitle!,
                                            style: OledTokens.microLabel
                                                .copyWith(fontSize: 11),
                                          ),
                                        ],
                                        IconButton(
                                          tooltip: 'Fill search box',
                                          visualDensity: VisualDensity.compact,
                                          icon: const Icon(
                                            Icons.north_west_rounded,
                                            size: 16,
                                            color: OledTokens.textMuted,
                                          ),
                                          onPressed: () {
                                            _searchController.value =
                                                TextEditingValue(
                                                  text: s.text,
                                                  selection:
                                                      TextSelection.collapsed(
                                                        offset: s.text.length,
                                                      ),
                                                );
                                            _hasQueryNotifier.value =
                                                s.text.trim().isNotEmpty;
                                            _searchFocusNode.requestFocus();
                                            _requestSuggestions(s.text.trim());
                                          },
                                        ),
                                      ],
                                    ),
                                  ),
                                );
                              },
                            ),
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _FilterPill extends StatelessWidget {
  const _FilterPill({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: () {
        HapticFeedback.selectionClick();
        onTap();
      },
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 160),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
        decoration: BoxDecoration(
          color: selected ? Colors.white : OledTokens.obsidianSurface,
          borderRadius: BorderRadius.circular(OledTokens.radiusPill),
          border: Border.all(
            color: selected ? Colors.white : OledTheme.hairlineColor,
          ),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 12,
            fontWeight: FontWeight.w600,
            color: selected ? OledTokens.oledBlack : Colors.white,
          ),
        ),
      ),
    );
  }
}

String _sourceDisplayName(String source) {
  switch (source) {
    case 'youtube':
      return 'YouTube';
    case 'jiosaavn':
      return 'JioSaavn';
    case 'soundcloud':
      return 'SoundCloud';
    case 'bandcamp':
      return 'Bandcamp';
    case 'local':
      return 'Local';
    case 'addon':
    case 'lossless_addon':
      return 'Lossless';
    default:
      return 'Audio';
  }
}

class _SearchTrackRow extends StatelessWidget {
  const _SearchTrackRow({
    required this.track,
    required this.downloadItem,
    required this.isActivePlaying,
    required this.onPlay,
    required this.onDownload,
    required this.onMore,
  });

  final Track track;
  final DownloadItem? downloadItem;
  final bool isActivePlaying;
  final VoidCallback onPlay;
  final VoidCallback onDownload;
  final VoidCallback onMore;

  @override
  Widget build(BuildContext context) {
    final isCompleted = downloadItem?.status == DownloadStatus.completed;
    final isDownloading =
        downloadItem?.status == DownloadStatus.downloading ||
        downloadItem?.status == DownloadStatus.queued;

    return RepaintBoundary(
      child: Padding(
        padding: const EdgeInsets.only(bottom: 8),
      child: Material(
        color: OledTokens.obsidianSurface,
        clipBehavior: Clip.antiAlias,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(OledTokens.radiusCard),
          side: BorderSide(color: OledTheme.hairlineColor),
        ),
        child: ListTile(
          onTap: onPlay,
          onLongPress: () {
            HapticFeedback.mediumImpact();
            onMore();
          },
          leading: Stack(
            alignment: Alignment.center,
            children: [
              TrackArtwork(
                trackId: track.id,
                artworkUrl: track.artworkUrl,
                size: 52,
                radius: 10,
                memCacheWidth: 160,
              ),
              if (isActivePlaying)
                Container(
                  width: 52,
                  height: 52,
                  decoration: BoxDecoration(
                    color: Colors.black.withValues(alpha: 0.55),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: const Center(
                    child: MiniEqualizer(isPlaying: true, size: 16),
                  ),
                ),
            ],
          ),
          title: Text(
            track.title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: OledTokens.trackTitle,
          ),
          subtitle: Row(
            children: [
              Expanded(
                child: Text(
                  MeloFormatters.formatArtistSubtitle(
                    track.artist,
                    track.durationMs,
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: OledTokens.trackSubtitle,
                ),
              ),
              if (isCompleted || track.source == 'local') ...[
                const SizedBox(width: 2),
                DownloadedBadge(
                  size: 14,
                  track: track,
                  interactive: isCompleted,
                ),
              ],
              const SizedBox(width: 6),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                decoration: BoxDecoration(
                  color: OledTokens.obsidianElevated,
                  borderRadius: BorderRadius.circular(4),
                  border: Border.all(color: OledTheme.hairlineColor),
                ),
                child: Text(
                  _sourceDisplayName(track.source),
                  style: const TextStyle(
                    color: OledTokens.textMuted,
                    fontSize: 10,
                    fontWeight: FontWeight.w600,
                    height: 1.1,
                  ),
                ),
              ),
            ],
          ),
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (isDownloading)
                SizedBox(
                  width: 34,
                  height: 36,
                  child: Center(
                    child: SizedBox(
                      width: 20,
                      height: 20,
                      child: CircularProgressIndicator(
                        value: (downloadItem?.progress ?? 0) > 0
                            ? downloadItem!.progress
                            : null,
                        strokeWidth: 2,
                      ),
                    ),
                  ),
                )
              else
                IconButton(
                  tooltip: isCompleted ? 'Saved offline' : 'Download',
                  padding: EdgeInsets.zero,
                  constraints: const BoxConstraints(
                    minWidth: 34,
                    minHeight: 36,
                  ),
                  icon: Icon(
                    isCompleted
                        ? Icons.download_done_rounded
                        : Icons.download_outlined,
                    size: 20,
                    color: isCompleted
                        ? OledTokens.statusSuccess
                        : OledTokens.textSecondary,
                  ),
                  onPressed: isCompleted ? null : onDownload,
                ),
              IconButton(
                tooltip: 'More options',
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints(
                  minWidth: 34,
                  minHeight: 36,
                ),
                icon: const Icon(
                  Icons.more_vert_rounded,
                  size: 20,
                  color: OledTokens.textSecondary,
                ),
                onPressed: onMore,
              ),
            ],
          ),
        ),
      ),
    ),
    );
  }
}
