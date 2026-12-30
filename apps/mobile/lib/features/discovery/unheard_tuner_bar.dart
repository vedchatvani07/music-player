import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../audio/audio_providers.dart';
import '../../core/theme/oled_tokens.dart';
import '../../core/utils/track_normalization.dart';
import '../../data/services/artist_album_service.dart';
import '../../core/services/artwork_upgrade_service.dart';
import '../../data/services/discovery_language_guard.dart';
import '../../data/services/discovery_paradise_service.dart';
import '../../theme/oled_theme.dart';
import '../../widgets/melo_shell.dart';
import '../../widgets/track_artwork.dart';
import '../../widgets/track_options_sheet.dart';

/// Compact monochrome OLED **Unheard Tuner** with onboarding-style live
/// debounced artist search, circular portrait chips, single-line dial rows,
/// and an auto-collapsing filter header so results fill the sheet cleanly.
class UnheardTunerSheet extends ConsumerStatefulWidget {
  const UnheardTunerSheet({
    super.key,
    this.initialLanguage = DiscoveryLanguage.any,
    this.initialEra = DiscoveryEra.any,
    this.initialArtistScope = UnheardArtistScope.selectedArtists,
    this.initialMoods = const <String>[],
    this.initialSeedArtists = const <String>[],
  });

  final DiscoveryLanguage initialLanguage;
  final DiscoveryEra initialEra;
  final UnheardArtistScope initialArtistScope;
  final List<String> initialMoods;
  final List<String> initialSeedArtists;

  @override
  ConsumerState<UnheardTunerSheet> createState() => _UnheardTunerSheetState();
}

Future<void> showUnheardTunerSheet(
  BuildContext context, {
  DiscoveryLanguage initialLanguage = DiscoveryLanguage.any,
  DiscoveryEra initialEra = DiscoveryEra.any,
  UnheardArtistScope initialArtistScope = UnheardArtistScope.selectedArtists,
  List<String> initialMoods = const <String>[],
  List<String> initialSeedArtists = const <String>[],
}) {
  return showModalBottomSheet<void>(
    context: context,
    useRootNavigator: true,
    useSafeArea: true,
    isDismissible: true,
    enableDrag: true,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    builder: (_) => UnheardTunerSheet(
      initialLanguage: initialLanguage,
      initialEra: initialEra,
      initialArtistScope: initialArtistScope,
      initialMoods: initialMoods,
      initialSeedArtists: initialSeedArtists,
    ),
  );
}

class _UnheardTunerSheetState extends ConsumerState<UnheardTunerSheet> {
  final TextEditingController _artistController = TextEditingController();
  Timer? _searchDebounce;
  CancelToken? _searchCancelToken;
  int _searchGeneration = 0;

  late DiscoveryLanguage _language = widget.initialLanguage;
  late DiscoveryEra _era = widget.initialEra;
  late UnheardArtistScope _artistScope = widget.initialArtistScope;
  late final Set<String> _selectedMoods = Set<String>.from(widget.initialMoods);
  late final List<String> _seedArtists = List<String>.from(
    widget.initialSeedArtists.take(3),
  );

  final Map<String, String> _artistArtworkByKey = <String, String>{};
  List<String> _libraryArtists = const <String>[];
  List<ArtistSearchHit> _searchSuggestions = const <ArtistSearchHit>[];
  bool _searchingArtists = false;
  List<DiscoveryTrackCandidate> _results = const <DiscoveryTrackCandidate>[];
  bool _loading = false;
  bool _hasSearched = false;
  bool _filtersExpanded = true;

  @override
  void initState() {
    super.initState();
    unawaited(_loadLibraryArtists());
    unawaited(_runTune(syncToHome: false, collapseOnSuccess: false));
  }

  @override
  void dispose() {
    _searchDebounce?.cancel();
    _searchCancelToken?.cancel();
    _artistController.dispose();
    super.dispose();
  }

  Future<void> _loadLibraryArtists() async {
    final top = await ref
        .read(discoveryDaoProvider)
        .getTopListenedArtists(limit: 10);
    if (!mounted) return;
    setState(() => _libraryArtists = top);
  }

  void _onArtistQueryChanged(String raw) {
    _searchDebounce?.cancel();
    _searchCancelToken?.cancel();
    _searchCancelToken = null;
    final query = raw.trim();
    if (query.isEmpty) {
      _searchGeneration++;
      setState(() {
        _searchingArtists = false;
        _searchSuggestions = const <ArtistSearchHit>[];
      });
      return;
    }

    setState(() => _searchingArtists = true);
    final gen = ++_searchGeneration;
    _searchDebounce = Timer(const Duration(milliseconds: 250), () {
      unawaited(_fetchArtistSuggestions(query, gen));
    });
  }

  Future<void> _fetchArtistSuggestions(String query, int gen) async {
    final token = CancelToken();
    _searchCancelToken = token;
    try {
      final rich = await ref
          .read(artistAlbumServiceProvider)
          .searchArtistsAndAlbums(query, cancelToken: token);
      if (!mounted || gen != _searchGeneration || token.isCancelled) return;
      final deduped = deduplicateArtistEntries<ArtistSearchHit>(
        rich.artists,
        nameOf: (a) => a.name,
        artworkOf: (a) => a.artworkUrl,
      ).take(6).toList(growable: false);
      for (final hit in deduped) {
        final url = hit.artworkUrl?.trim();
        if (url != null && url.isNotEmpty) {
          _artistArtworkByKey[canonicalArtistKey(hit.name)] = url;
        }
      }
      setState(() {
        _searchSuggestions = deduped;
        _searchingArtists = false;
      });
    } on DioException catch (e) {
      if (CancelToken.isCancel(e)) return;
      if (!mounted || gen != _searchGeneration) return;
      setState(() {
        _searchSuggestions = const <ArtistSearchHit>[];
        _searchingArtists = false;
      });
    } catch (_) {
      if (!mounted || gen != _searchGeneration) return;
      setState(() {
        _searchSuggestions = const <ArtistSearchHit>[];
        _searchingArtists = false;
      });
    }
  }

  void _selectArtistSuggestion(ArtistSearchHit hit) {
    final cleanName = hit.name.trim();
    if (cleanName.isEmpty) return;
    final art = hit.artworkUrl?.trim();
    if (art != null && art.isNotEmpty) {
      _artistArtworkByKey[canonicalArtistKey(cleanName)] = art;
    }
    _searchDebounce?.cancel();
    _searchCancelToken?.cancel();
    _searchCancelToken = null;
    _searchGeneration++;
    _artistController.clear();
    _addOrToggleSeedArtist(cleanName, forceAdd: true);
    setState(() {
      _searchSuggestions = const <ArtistSearchHit>[];
      _searchingArtists = false;
    });
  }

  void _onArtistSubmitted(String raw) {
    // Allow raw text submit only when offline or when live search yielded zero hits.
    if (_searchingArtists || _searchSuggestions.isNotEmpty) return;
    final clean = raw.trim();
    if (clean.isEmpty) return;
    _artistController.clear();
    _addOrToggleSeedArtist(clean, forceAdd: true);
    setState(() => _searchSuggestions = const <ArtistSearchHit>[]);
  }

  void _addOrToggleSeedArtist(String name, {bool forceAdd = false}) {
    final clean = name.trim();
    if (clean.isEmpty) return;
    final key = canonicalArtistKey(clean);
    HapticFeedback.selectionClick();
    setState(() {
      final idx = _seedArtists.indexWhere(
        (a) => canonicalArtistKey(a) == key ||
            a.toLowerCase() == clean.toLowerCase(),
      );
      if (idx >= 0) {
        if (!forceAdd) {
          _seedArtists.removeAt(idx);
        }
        return;
      }
      if (_seedArtists.length < 3) {
        _seedArtists.add(clean);
      } else {
        _seedArtists
          ..removeAt(0)
          ..add(clean);
      }
    });
  }

  bool _isSeedSelected(String name) {
    final key = canonicalArtistKey(name);
    return _seedArtists.any(
      (s) =>
          canonicalArtistKey(s) == key ||
          s.toLowerCase() == name.toLowerCase(),
    );
  }

  String _summaryLabel() {
    final parts = <String>[];
    if (_seedArtists.isNotEmpty) {
      parts.add(_seedArtists.join(', '));
      parts.add(_artistScope.label);
    }
    if (_language != DiscoveryLanguage.any) {
      parts.add(_language.label);
    } else if (_seedArtists.isEmpty) {
      parts.add('Any');
    }
    if (_era != DiscoveryEra.any) {
      parts.add(_era.label);
    }
    if (_selectedMoods.isNotEmpty) {
      parts.add(_selectedMoods.take(2).join(', '));
    }
    return parts.isEmpty ? 'Any · Any Era' : parts.join(' · ');
  }

  Future<void> _runTune({
    bool syncToHome = true,
    bool collapseOnSuccess = true,
  }) async {
    if (_loading) return;
    final tunedQuery = UnheardTunerQuery(
      moods: _selectedMoods.toList(growable: false),
      seedArtists: List<String>.unmodifiable(_seedArtists),
      language: _language,
      era: _era,
      artistScope: _artistScope,
      limit: 25,
    );
    if (syncToHome) {
      ref.read(unheardWeeklyModeProvider.notifier).state = false;
      ref.read(unheardTunerQueryProvider.notifier).state =
          tunedQuery.copyWith(limit: 20);
    }
    setState(() {
      _loading = true;
      _hasSearched = true;
      _searchSuggestions = const <ArtistSearchHit>[];
    });
    try {
      final list = await ref
          .read(discoveryParadiseServiceProvider)
          .runUnheardTuner(tunedQuery);
      if (!mounted) return;
      setState(() {
        _results = list;
        if (collapseOnSuccess && list.isNotEmpty) {
          _filtersExpanded = false;
        }
      });
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _suppressWrongLanguage(DiscoveryTrackCandidate candidate) async {
    HapticFeedback.lightImpact();
    await ref
        .read(discoveryDaoProvider)
        .dismissTrack(candidate.track, reason: 'wrong_language');
    if (!mounted) return;
    setState(() {
      _results = _results
          .where((r) => r.track.id != candidate.track.id)
          .toList(growable: false);
    });
    showMeloNotice(
      ScaffoldMessenger.maybeOf(context),
      'Hidden from Discovery',
    );
  }

  void _playFromIndex(int index) {
    final tracks = _results.map((r) => r.track).toList(growable: false);
    unawaited(
      ref.read(audioHandlerProvider).playQueueFromSource(
        tracks,
        initialIndex: index,
        playSource: 'unheard_tuner',
      ),
    );
    Navigator.of(context).pop();
  }

  void _openInDig() {
    final router = GoRouter.maybeOf(context);
    final candidates = _results;
    ref.read(digSeedCandidatesProvider.notifier).state = candidates;
    ref.read(activeShellBranchIndexProvider.notifier).state = 1;
    Navigator.of(context).pop();
    router?.go('/dig');
  }

  List<String> _orderedChipArtists() {
    final seen = <String>{};
    final ordered = <String>[];
    for (final artist in _seedArtists) {
      final key = canonicalArtistKey(artist);
      if (key.isEmpty || seen.add(key)) {
        ordered.add(artist);
      }
    }
    for (final artist in _libraryArtists) {
      final key = canonicalArtistKey(artist);
      if (key.isEmpty || seen.add(key)) {
        ordered.add(artist);
      }
    }
    return ordered;
  }

  @override
  Widget build(BuildContext context) {
    final chipArtists = _orderedChipArtists();

    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: DraggableScrollableSheet(
        expand: false,
        initialChildSize: 0.85,
        minChildSize: 0.40,
        maxChildSize: 0.94,
        snap: true,
        snapSizes: const [0.85],
        shouldCloseOnMinExtent: true,
        builder: (context, scrollController) {
        return Container(
          decoration: BoxDecoration(
            color: OledTokens.oledBlack,
            borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
            border: Border(top: BorderSide(color: OledTheme.hairlineColor)),
          ),
          child: SafeArea(
            top: false,
            child: Column(
              children: [
                const SizedBox(height: 10),
                Container(
                  width: 36,
                  height: 4,
                  decoration: BoxDecoration(
                    color: Colors.white.withValues(alpha: 0.22),
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 10, 8, 6),
                  child: Row(
                    children: [
                      const Text(
                        'Unheard Tuner',
                        style: OledTokens.sectionHeader,
                      ),
                      const Spacer(),
                      IconButton(
                        visualDensity: VisualDensity.compact,
                        icon: const Icon(
                          Icons.close_rounded,
                          color: OledTokens.textSecondary,
                        ),
                        onPressed: () => Navigator.of(context).pop(),
                      ),
                    ],
                  ),
                ),
                Expanded(
                  child: CustomScrollView(
                    controller: scrollController,
                    physics: const ClampingScrollPhysics(),
                    slivers: [
                      SliverPadding(
                        padding: const EdgeInsets.fromLTRB(16, 0, 16, 0),
                        sliver: SliverToBoxAdapter(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              AnimatedSize(
                                duration: const Duration(milliseconds: 220),
                                curve: Curves.easeOutCubic,
                                alignment: Alignment.topCenter,
                                child: AnimatedCrossFade(
                                  duration: const Duration(milliseconds: 200),
                                  crossFadeState: _filtersExpanded
                                      ? CrossFadeState.showFirst
                                      : CrossFadeState.showSecond,
                                  firstChild: _buildExpandedFilters(chipArtists),
                                  secondChild: _buildCollapsedSummaryBar(),
                                ),
                              ),
                              const SizedBox(height: 10),
                              _buildActionStrip(),
                              const SizedBox(height: 12),
                            ],
                          ),
                        ),
                      ),
                      if (_results.isEmpty && !_loading && _hasSearched)
                        SliverPadding(
                          padding: const EdgeInsets.fromLTRB(16, 0, 16, 20),
                          sliver: SliverToBoxAdapter(
                            child: Container(
                              padding: const EdgeInsets.all(20),
                              decoration: BoxDecoration(
                                color: OledTokens.obsidianSurface,
                                borderRadius: BorderRadius.circular(
                                  OledTokens.radiusCard,
                                ),
                                border: Border.all(
                                  color: OledTheme.hairlineColor,
                                ),
                              ),
                              child: const Text(
                                'No unheard tracks matched those exact dials yet. Try loosening Era or Language.',
                                style: OledTokens.trackSubtitle,
                                textAlign: TextAlign.center,
                              ),
                            ),
                          ),
                        )
                      else if (_loading && _results.isEmpty)
                        const SliverPadding(
                          padding: EdgeInsets.symmetric(vertical: 36),
                          sliver: SliverToBoxAdapter(
                            child: Center(
                              child: SizedBox(
                                width: 22,
                                height: 22,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                  color: Colors.white,
                                ),
                              ),
                            ),
                          ),
                        )
                      else
                        SliverPadding(
                          padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
                          sliver: SliverList.builder(
                            itemCount: _results.length,
                            itemBuilder: (context, i) => _DiscoveryTrackRow(
                              candidate: _results[i],
                              onTap: () => _playFromIndex(i),
                              onWrongLanguage: () => unawaited(
                                _suppressWrongLanguage(_results[i]),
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
      },
      ),
    );
  }

  Widget _buildCollapsedSummaryBar() {
    return GestureDetector(
      onTap: () {
        HapticFeedback.selectionClick();
        setState(() => _filtersExpanded = true);
      },
      child: Container(
        padding: const EdgeInsets.fromLTRB(14, 9, 10, 9),
        decoration: BoxDecoration(
          color: OledTokens.obsidianSurface,
          borderRadius: BorderRadius.circular(OledTokens.radiusPill),
          border: Border.all(color: OledTheme.hairlineColor),
        ),
        child: Row(
          children: [
            Expanded(
              child: Text(
                _summaryLabel(),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: OledTokens.trackSubtitle.copyWith(
                  color: Colors.white,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            const SizedBox(width: 10),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
              decoration: BoxDecoration(
                color: OledTokens.obsidianElevated,
                borderRadius: BorderRadius.circular(OledTokens.radiusPill),
                border: Border.all(color: OledTheme.hairlineColor),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(
                    Icons.tune_rounded,
                    size: 13,
                    color: Colors.white,
                  ),
                  const SizedBox(width: 4),
                  const Text(
                    'Filters',
                    style: TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w600,
                      color: Colors.white,
                    ),
                  ),
                  const SizedBox(width: 2),
                  Icon(
                    Icons.keyboard_arrow_down_rounded,
                    size: 15,
                    color: Colors.white.withValues(alpha: 0.72),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildExpandedFilters(List<String> chipArtists) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // Row 1 — Language (single horizontal line)
        SizedBox(
          height: 32,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            itemCount: DiscoveryLanguage.values.length,
            separatorBuilder: (_, _) => const SizedBox(width: 6),
            itemBuilder: (_, i) {
              final lang = DiscoveryLanguage.values[i];
              return _TunerPill(
                label: lang.label,
                selected: _language == lang,
                onTap: () {
                  HapticFeedback.selectionClick();
                  setState(() => _language = lang);
                },
              );
            },
          ),
        ),
        const SizedBox(height: 8),

        // Row 2 — Era & Scope combined on one horizontal line
        SizedBox(
          height: 32,
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                for (var i = 0; i < DiscoveryEra.values.length; i++) ...[
                  if (i > 0) const SizedBox(width: 6),
                  _TunerPill(
                    label: DiscoveryEra.values[i].label,
                    selected: _era == DiscoveryEra.values[i],
                    onTap: () {
                      HapticFeedback.selectionClick();
                      setState(() => _era = DiscoveryEra.values[i]);
                    },
                  ),
                ],
                if (_seedArtists.isNotEmpty) ...[
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                    child: Container(
                      width: 1,
                      height: 18,
                      color: OledTheme.hairlineColor,
                    ),
                  ),
                  for (var i = 0; i < UnheardArtistScope.values.length; i++) ...[
                    if (i > 0) const SizedBox(width: 6),
                    _TunerPill(
                      label: UnheardArtistScope.values[i].label,
                      selected: _artistScope == UnheardArtistScope.values[i],
                      onTap: () {
                        HapticFeedback.selectionClick();
                        setState(
                          () => _artistScope = UnheardArtistScope.values[i],
                        );
                      },
                    ),
                  ],
                ],
              ],
            ),
          ),
        ),
        const SizedBox(height: 8),

        // Row 3 — Moods (single 32px horizontal scrollable row)
        SizedBox(
          height: 32,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            itemCount: DiscoveryParadiseService.availableMoods.length,
            separatorBuilder: (_, _) => const SizedBox(width: 6),
            itemBuilder: (_, i) {
              final mood = DiscoveryParadiseService.availableMoods[i];
              return _TunerPill(
                label: mood,
                selected: _selectedMoods.contains(mood),
                onTap: () {
                  HapticFeedback.selectionClick();
                  setState(() {
                    if (!_selectedMoods.add(mood)) {
                      _selectedMoods.remove(mood);
                    }
                  });
                },
              );
            },
          ),
        ),
        const SizedBox(height: 10),

        // Row 4 — Onboarding-style live debounced artist search bar (no + button)
        TextField(
          key: const Key('unheard_tuner_artist_search_field'),
          controller: _artistController,
          style: OledTokens.trackTitle,
          textInputAction: TextInputAction.search,
          onChanged: _onArtistQueryChanged,
          onSubmitted: _onArtistSubmitted,
          decoration: InputDecoration(
            hintText: 'Search artists...',
            hintStyle: OledTokens.microLabel,
            prefixIcon: Icon(
              Icons.search_rounded,
              color: Colors.white.withValues(alpha: 0.65),
              size: 19,
            ),
            suffixIcon: _searchingArtists
                ? const Padding(
                    padding: EdgeInsets.all(12),
                    child: SizedBox(
                      width: 15,
                      height: 15,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: Colors.white,
                      ),
                    ),
                  )
                : (_artistController.text.isNotEmpty
                    ? IconButton(
                        visualDensity: VisualDensity.compact,
                        icon: const Icon(
                          Icons.close_rounded,
                          size: 17,
                          color: OledTokens.textSecondary,
                        ),
                        onPressed: () {
                          _artistController.clear();
                          _onArtistQueryChanged('');
                        },
                      )
                    : null),
            filled: true,
            fillColor: OledTokens.obsidianElevated,
            isDense: true,
            contentPadding: const EdgeInsets.symmetric(
              horizontal: 14,
              vertical: 11,
            ),
            border: OutlineInputBorder(
              borderRadius: BorderRadius.circular(14),
              borderSide: BorderSide(color: OledTheme.hairlineColor),
            ),
            enabledBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(14),
              borderSide: BorderSide(color: OledTheme.hairlineColor),
            ),
            focusedBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(14),
              borderSide: const BorderSide(color: Colors.white, width: 1.1),
            ),
          ),
        ),

        // Inline suggestion card directly beneath the search bar
        if (_searchSuggestions.isNotEmpty) ...[
          const SizedBox(height: 6),
          Container(
            decoration: BoxDecoration(
              color: OledTokens.obsidianElevated,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: OledTheme.hairlineColor),
            ),
            clipBehavior: Clip.antiAlias,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (var i = 0; i < _searchSuggestions.length; i++) ...[
                  if (i > 0)
                    Divider(
                      height: 1,
                      thickness: 0.6,
                      color: OledTheme.hairlineColor,
                    ),
                  _ArtistSuggestionTile(
                    hit: _searchSuggestions[i],
                    selected: _isSeedSelected(_searchSuggestions[i].name),
                    onTap: () =>
                        _selectArtistSuggestion(_searchSuggestions[i]),
                  ),
                ],
              ],
            ),
          ),
        ],

        // Single 44px horizontal row of circular portrait artist chips
        if (chipArtists.isNotEmpty) ...[
          const SizedBox(height: 8),
          SizedBox(
            height: 44,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              itemCount: chipArtists.length,
              separatorBuilder: (_, _) => const SizedBox(width: 8),
              itemBuilder: (_, i) {
                final artist = chipArtists[i];
                final selected = _isSeedSelected(artist);
                final cachedArt =
                    _artistArtworkByKey[canonicalArtistKey(artist)];
                return _ArtistPortraitChip(
                  artistName: artist,
                  artworkUrl: cachedArt,
                  selected: selected,
                  onTap: () => _addOrToggleSeedArtist(artist),
                );
              },
            ),
          ),
        ],
      ],
    );
  }

  Widget _buildActionStrip() {
    if (_filtersExpanded) {
      return Row(
        children: [
          Expanded(
            child: SizedBox(
              height: 42,
              child: FilledButton(
                onPressed: _loading
                    ? null
                    : () => unawaited(
                        _runTune(syncToHome: true, collapseOnSuccess: true),
                      ),
                style: FilledButton.styleFrom(
                  backgroundColor: Colors.white,
                  foregroundColor: OledTokens.oledBlack,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(OledTokens.radiusPill),
                  ),
                ),
                child: _loading
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: OledTokens.oledBlack,
                        ),
                      )
                    : const Text(
                        'Tune Unheard',
                        style: TextStyle(fontWeight: FontWeight.w700),
                      ),
              ),
            ),
          ),
          if (_results.isNotEmpty) ...[
            const SizedBox(width: 8),
            SizedBox(
              height: 42,
              child: OutlinedButton(
                onPressed: () => _playFromIndex(0),
                style: OutlinedButton.styleFrom(
                  foregroundColor: Colors.white,
                  side: BorderSide(color: OledTheme.hairlineColor),
                  padding: const EdgeInsets.symmetric(horizontal: 14),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(OledTokens.radiusPill),
                  ),
                ),
                child: const Text(
                  'Play All',
                  style: TextStyle(fontWeight: FontWeight.w600),
                ),
              ),
            ),
            const SizedBox(width: 6),
            IconButton(
              tooltip: 'Open in Dig',
              style: IconButton.styleFrom(
                backgroundColor: OledTokens.obsidianSurface,
                side: BorderSide(color: OledTheme.hairlineColor),
              ),
              icon: const Icon(
                Icons.explore_rounded,
                size: 18,
                color: Colors.white,
              ),
              onPressed: _openInDig,
            ),
          ],
        ],
      );
    }

    // Collapsed mode: ultra-clean action strip leaving maximum room for rows.
    return Row(
      children: [
        Text(
          '${_results.length} unheard',
          style: OledTokens.microLabel.copyWith(
            color: OledTokens.textSecondary,
            fontWeight: FontWeight.w600,
          ),
        ),
        const Spacer(),
        if (_results.isNotEmpty) ...[
          OutlinedButton.icon(
            onPressed: _openInDig,
            style: OutlinedButton.styleFrom(
              foregroundColor: Colors.white,
              side: BorderSide(color: OledTheme.hairlineColor),
              visualDensity: VisualDensity.compact,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(OledTokens.radiusPill),
              ),
            ),
            icon: const Icon(Icons.explore_rounded, size: 14),
            label: const Text(
              'Open in Dig',
              style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
            ),
          ),
          const SizedBox(width: 8),
          FilledButton.icon(
            onPressed: () => _playFromIndex(0),
            style: FilledButton.styleFrom(
              backgroundColor: Colors.white,
              foregroundColor: OledTokens.oledBlack,
              visualDensity: VisualDensity.compact,
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(OledTokens.radiusPill),
              ),
            ),
            icon: const Icon(Icons.play_arrow_rounded, size: 16),
            label: const Text(
              'Play All',
              style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700),
            ),
          ),
        ],
      ],
    );
  }
}

class _ArtistSuggestionTile extends StatelessWidget {
  const _ArtistSuggestionTile({
    required this.hit,
    required this.selected,
    required this.onTap,
  });

  final ArtistSearchHit hit;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
        child: Row(
          children: [
            _TunerArtistAvatar(
              artistName: hit.name,
              initialArtworkUrl: hit.artworkUrl,
              size: 34,
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                hit.name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: OledTokens.trackTitle,
              ),
            ),
            const SizedBox(width: 8),
            Icon(
              selected ? Icons.check_circle_rounded : Icons.add_circle_outline_rounded,
              size: 18,
              color: selected ? Colors.white : OledTokens.textSecondary,
            ),
          ],
        ),
      ),
    );
  }
}

class _ArtistPortraitChip extends StatelessWidget {
  const _ArtistPortraitChip({
    required this.artistName,
    required this.artworkUrl,
    required this.selected,
    required this.onTap,
  });

  final String artistName;
  final String? artworkUrl;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        height: 40,
        padding: EdgeInsets.fromLTRB(5, 4, selected ? 8 : 11, 4),
        decoration: BoxDecoration(
          color: selected ? Colors.white : OledTokens.obsidianSurface,
          borderRadius: BorderRadius.circular(OledTokens.radiusPill),
          border: Border.all(
            color: selected ? Colors.white : OledTheme.hairlineColor,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            _TunerArtistAvatar(
              artistName: artistName,
              initialArtworkUrl: artworkUrl,
              size: 26,
            ),
            const SizedBox(width: 7),
            Text(
              artistName,
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                color: selected
                    ? OledTokens.oledBlack
                    : OledTokens.textSecondary,
              ),
            ),
            if (selected) ...[
              const SizedBox(width: 4),
              const Icon(
                Icons.close_rounded,
                size: 14,
                color: OledTokens.oledBlack,
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _TunerArtistAvatar extends ConsumerWidget {
  const _TunerArtistAvatar({
    required this.artistName,
    required this.initialArtworkUrl,
    required this.size,
  });

  final String artistName;
  final String? initialArtworkUrl;
  final double size;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final trimmed = initialArtworkUrl?.trim() ?? '';
    final hasValid = ArtworkUpgradeService.isOfficialSquareArtwork(trimmed);
    final resolved = hasValid
        ? trimmed
        : ref.watch(artistPortraitUrlProvider(artistName)).valueOrNull;

    return TrackArtwork(
      artworkUrl: resolved ?? (trimmed.isNotEmpty ? trimmed : null),
      size: size,
      radius: size / 2,
      isCircular: true,
      requireSquareArtwork: true,
      memCacheWidth: (size * 3).round(),
      fallbackIcon: Icons.person_rounded,
      placeholderText: artistName,
    );
  }
}

class _TunerPill extends StatelessWidget {
  const _TunerPill({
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
      onTap: onTap,
      child: Container(
        alignment: Alignment.center,
        padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 5),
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
            color: selected ? OledTokens.oledBlack : OledTokens.textSecondary,
          ),
        ),
      ),
    );
  }
}

class _DiscoveryTrackRow extends ConsumerWidget {
  const _DiscoveryTrackRow({
    required this.candidate,
    required this.onTap,
    required this.onWrongLanguage,
  });

  final DiscoveryTrackCandidate candidate;
  final VoidCallback onTap;
  final VoidCallback onWrongLanguage;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = candidate.track;
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Material(
        color: OledTokens.obsidianSurface,
        clipBehavior: Clip.antiAlias,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(OledTokens.radiusCard),
          side: BorderSide(color: OledTheme.hairlineColor),
        ),
        child: ListTile(
          onTap: onTap,
          dense: true,
          contentPadding: const EdgeInsets.fromLTRB(10, 2, 4, 2),
          leading: TrackArtwork(
            trackId: t.id,
            title: t.title,
            artist: t.artist,
            artworkUrl: t.artworkUrl,
            size: 44,
            radius: 10,
            memCacheWidth: 160,
          ),
          title: Text(
            t.title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: OledTokens.trackTitle,
          ),
          subtitle: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                t.artist,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: OledTokens.trackSubtitle,
              ),
              const SizedBox(height: 1),
              Text(
                candidate.reasonTag,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: OledTokens.microLabel.copyWith(
                  color: OledTokens.textSecondary,
                ),
              ),
            ],
          ),
          trailing: IconButton(
            visualDensity: VisualDensity.compact,
            padding: EdgeInsets.zero,
            icon: const Icon(
              Icons.more_vert_rounded,
              size: 18,
              color: OledTokens.textMuted,
            ),
            onPressed: () => unawaited(
              showTrackOptionsSheet(
                context,
                ref,
                t,
                onWrongLanguage: onWrongLanguage,
              ),
            ),
          ),
        ),
      ),
    );
  }
}
