import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:just_audio/just_audio.dart';
import 'package:material_ui/material_ui.dart';

import '../../audio/audio_providers.dart';
import '../../audio/melo_audio_handler.dart';
import '../../core/theme/oled_tokens.dart';
import '../../data/services/discovery_paradise_service.dart';
import '../../theme/oled_theme.dart';
import '../../widgets/melo_shell.dart';
import '../../widgets/track_artwork.dart';

/// Opens the full-screen swipeable **Crate Digging** 25-second hook feed.
Future<void> showCrateDiggingSheet(
  BuildContext context, {
  List<DiscoveryTrackCandidate>? candidates,
}) {
  return Navigator.of(context, rootNavigator: true).push<void>(
    MaterialPageRoute<void>(
      fullscreenDialog: true,
      builder: (_) => CrateDiggingScreen(initialCandidates: candidates),
    ),
  );
}

/// Swipeable monochrome OLED card stack with an isolated 25-second preview
/// `AudioPlayer` (pauses main `MeloAudioHandler` while open, releases cleanly
/// on `dispose()`).
class CrateDiggingScreen extends ConsumerStatefulWidget {
  const CrateDiggingScreen({
    super.key,
    this.initialCandidates,
  });

  final List<DiscoveryTrackCandidate>? initialCandidates;

  @override
  ConsumerState<CrateDiggingScreen> createState() => _CrateDiggingScreenState();
}

class _CrateDiggingScreenState extends ConsumerState<CrateDiggingScreen> {
  final AudioPlayer _previewPlayer = AudioPlayer();
  MeloAudioHandler? _audioHandler;
  CancelToken? _previewCancelToken;
  Timer? _hookTimer;
  Timer? _progressTimer;
  List<DiscoveryTrackCandidate> _deck = const <DiscoveryTrackCandidate>[];
  int _index = 0;
  double _dragDx = 0.0;
  double _previewProgress = 0.0;
  bool _loading = false;
  bool _wasMainPlaying = false;
  static const int _hookDurationMs = 25000;

  @override
  void initState() {
    super.initState();
    try {
      _audioHandler = ref.read(audioHandlerProvider);
      _wasMainPlaying = _audioHandler!.playbackState.valueOrNull?.playing ?? false;
      if (_wasMainPlaying) {
        unawaited(_audioHandler!.pause());
      }
    } catch (_) {}

    if (widget.initialCandidates != null && widget.initialCandidates!.isNotEmpty) {
      _deck = List<DiscoveryTrackCandidate>.from(widget.initialCandidates!);
      unawaited(_playPreviewForCurrent());
    } else {
      unawaited(_loadDeck());
    }
  }

  @override
  void dispose() {
    _previewCancelToken?.cancel('crate_digging_disposed');
    _previewCancelToken = null;
    _hookTimer?.cancel();
    _progressTimer?.cancel();
    final handler = _audioHandler;
    final resumeMain = _wasMainPlaying;
    unawaited(
      _previewPlayer.dispose().whenComplete(() {
        if (resumeMain && handler != null) {
          unawaited(handler.play());
        }
      }),
    );
    super.dispose();
  }

  Future<void> _loadDeck() async {
    setState(() => _loading = true);
    try {
      final items = await ref
          .read(discoveryParadiseServiceProvider)
          .getOrRefreshWeeklyFreshCrate();
      if (!mounted) return;
      setState(() {
        _deck = items;
        _index = 0;
      });
      await _playPreviewForCurrent();
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _playPreviewForCurrent() async {
    _previewCancelToken?.cancel('swiped_to_next_card');
    final token = CancelToken();
    _previewCancelToken = token;
    _hookTimer?.cancel();
    _progressTimer?.cancel();
    if (!mounted || _index >= _deck.length) return;
    setState(() => _previewProgress = 0.0);

    final candidate = _deck[_index];
    final currentIdx = _index;
    try {
      await _previewPlayer.stop();
      final preview = await ref
          .read(discoveryParadiseServiceProvider)
          .resolveCratePreview(candidate, cancelToken: token);
      if (!mounted || _index != currentIdx || token.isCancelled) return;

      if (preview != null) {
        await _previewPlayer.setUrl(preview.url);
        if (!mounted || _index != currentIdx || token.isCancelled) return;
        await _previewPlayer.play();
      } else {
        // Fallback: resolve full track via StreamResolver and seek to 35% chorus offset.
        final resolved = await ref
            .read(streamResolverProvider)
            .resolve(candidate.track, cancelToken: token)
            .timeout(const Duration(seconds: 5));
        if (resolved == null ||
            !mounted ||
            _index != currentIdx ||
            token.isCancelled) {
          return;
        }
        await _previewPlayer.setUrl(
          resolved.uri,
          headers: resolved.headers.isEmpty ? null : resolved.headers,
        );
        final durMs =
            _previewPlayer.duration?.inMilliseconds ??
            candidate.track.durationMs;
        if (durMs > 20000) {
          await _previewPlayer.seek(
            Duration(milliseconds: (durMs * 0.35).round()),
          );
        }
        if (!mounted || _index != currentIdx) return;
        await _previewPlayer.play();
      }

      final startMs = DateTime.now().millisecondsSinceEpoch;
      _progressTimer = Timer.periodic(const Duration(milliseconds: 200), (t) {
        if (!mounted || _index != currentIdx) {
          t.cancel();
          return;
        }
        final elapsed = DateTime.now().millisecondsSinceEpoch - startMs;
        setState(
          () => _previewProgress = (elapsed / _hookDurationMs).clamp(0.0, 1.0),
        );
      });
      _hookTimer = Timer(const Duration(milliseconds: _hookDurationMs), () {
        if (!mounted || _index != currentIdx) return;
        unawaited(_previewPlayer.pause());
      });
    } catch (_) {
      // Skip preview silently when offline or unreachable.
    }
  }

  void _advance() {
    if (!mounted) return;
    setState(() {
      _dragDx = 0.0;
      _index++;
      _previewProgress = 0.0;
    });
    unawaited(_playPreviewForCurrent());
  }

  Future<void> _likeAndQueueNext(DiscoveryTrackCandidate candidate) async {
    HapticFeedback.mediumImpact();
    await ref
        .read(libraryDaoProvider)
        .ensureTrackAndToggleFavorite(candidate.track);
    try {
      await ref.read(audioHandlerProvider).enqueueTrack(candidate.track);
    } catch (_) {}
    if (!mounted) return;
    showMeloNotice(ScaffoldMessenger.maybeOf(context), 'Queued & Liked');
    _advance();
  }

  Future<void> _dismissForever(DiscoveryTrackCandidate candidate) async {
    HapticFeedback.lightImpact();
    await ref
        .read(discoveryDaoProvider)
        .dismissTrack(candidate.track, reason: 'dismissed');
    if (!mounted) return;
    _advance();
  }

  Future<void> _markWrongLanguage(DiscoveryTrackCandidate candidate) async {
    HapticFeedback.lightImpact();
    await ref
        .read(discoveryDaoProvider)
        .dismissTrack(candidate.track, reason: 'wrong_language');
    if (!mounted) return;
    showMeloNotice(
      ScaffoldMessenger.maybeOf(context),
      'Hidden from Discovery',
    );
    _advance();
  }

  Future<void> _playFull(DiscoveryTrackCandidate candidate) async {
    _previewCancelToken?.cancel('playing_full');
    _hookTimer?.cancel();
    _progressTimer?.cancel();
    _wasMainPlaying = false;
    await _previewPlayer.stop();
    final handler = _audioHandler;
    if (!mounted) return;
    Navigator.of(context).pop();
    if (handler != null) {
      unawaited(handler.playTrack(candidate.track, enableAutoplayRadio: true));
    }
  }

  @override
  Widget build(BuildContext context) {
    final hasCurrent = _index < _deck.length;
    final current = hasCurrent ? _deck[_index] : null;
    return Scaffold(
      backgroundColor: OledTokens.oledBlack,
      body: SafeArea(
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
              child: Row(
                children: [
                  IconButton(
                    icon: const Icon(Icons.close_rounded, color: Colors.white),
                    onPressed: () => Navigator.of(context).pop(),
                  ),
                  const Expanded(
                    child: Text(
                      'Crate Digging',
                      textAlign: TextAlign.center,
                      style: OledTokens.sectionHeader,
                    ),
                  ),
                  if (current != null)
                    TextButton(
                      onPressed: () => unawaited(_markWrongLanguage(current)),
                      style: TextButton.styleFrom(
                        foregroundColor: OledTokens.textSecondary,
                        backgroundColor: OledTokens.obsidianSurface,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 4,
                        ),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(
                            OledTokens.radiusPill,
                          ),
                          side: BorderSide(color: OledTheme.hairlineColor),
                        ),
                      ),
                      child: const Text(
                        'Wrong Lang',
                        style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600),
                      ),
                    )
                  else
                    const SizedBox(width: 48),
                ],
              ),
            ),
            Expanded(
              child: _loading
                  ? const Center(
                      child: CircularProgressIndicator(color: Colors.white),
                    )
                  : current == null
                  ? Center(
                      child: Padding(
                        padding: const EdgeInsets.all(24),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const Text(
                              'You dug through this crate.',
                              style: OledTokens.sectionHeader,
                              textAlign: TextAlign.center,
                            ),
                            const SizedBox(height: 12),
                            FilledButton(
                              onPressed: _loadDeck,
                              style: FilledButton.styleFrom(
                                backgroundColor: Colors.white,
                                foregroundColor: OledTokens.oledBlack,
                              ),
                              child: const Text('Dig Again'),
                            ),
                          ],
                        ),
                      ),
                    )
                  : Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 20),
                      child: GestureDetector(
                        onHorizontalDragUpdate: (d) {
                          setState(() => _dragDx += d.delta.dx);
                        },
                        onHorizontalDragEnd: (_) {
                          if (_dragDx > 95) {
                            unawaited(_likeAndQueueNext(current));
                          } else if (_dragDx < -95) {
                            unawaited(_dismissForever(current));
                          } else {
                            setState(() => _dragDx = 0.0);
                          }
                        },
                        onTap: () => unawaited(_playFull(current)),
                        child: Transform.translate(
                          offset: Offset(_dragDx, 0),
                          child: Transform.rotate(
                            angle: (_dragDx / 1200.0).clamp(-0.14, 0.14),
                            child: Container(
                              padding: const EdgeInsets.all(20),
                              decoration: BoxDecoration(
                                color: OledTokens.obsidianSurface,
                                borderRadius: BorderRadius.circular(24),
                                border: Border.all(color: OledTheme.hairlineColor),
                              ),
                              child: Column(
                                mainAxisAlignment: MainAxisAlignment.center,
                                children: [
                                  TrackArtwork(
                                    trackId: current.track.id,
                                    title: current.track.title,
                                    artist: current.track.artist,
                                    artworkUrl: current.track.artworkUrl,
                                    size: 250,
                                    radius: 18,
                                    memCacheWidth: 640,
                                  ),
                                  const SizedBox(height: 20),
                                  Text(
                                    current.track.title,
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                    textAlign: TextAlign.center,
                                    style: OledTokens.displayTitle.copyWith(
                                      fontSize: 22,
                                    ),
                                  ),
                                  const SizedBox(height: 6),
                                  Text(
                                    current.track.artist,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: OledTokens.trackSubtitle.copyWith(
                                      fontSize: 15,
                                    ),
                                  ),
                                  const SizedBox(height: 10),
                                  Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 10,
                                      vertical: 5,
                                    ),
                                    decoration: BoxDecoration(
                                      color: OledTokens.obsidianElevated,
                                      borderRadius: BorderRadius.circular(
                                        OledTokens.radiusPill,
                                      ),
                                      border: Border.all(
                                        color: OledTheme.hairlineColor,
                                      ),
                                    ),
                                    child: Text(
                                      current.reasonTag,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: OledTokens.microLabel.copyWith(
                                        color: Colors.white,
                                      ),
                                    ),
                                  ),
                                  const SizedBox(height: 20),
                                  ClipRRect(
                                    borderRadius: BorderRadius.circular(2),
                                    child: LinearProgressIndicator(
                                      value: _previewProgress,
                                      minHeight: 3,
                                      backgroundColor: Colors.white.withValues(
                                        alpha: 0.14,
                                      ),
                                      color: Colors.white,
                                    ),
                                  ),
                                  const SizedBox(height: 6),
                                  Text(
                                    '25s preview · Tap to play full',
                                    style: OledTokens.microLabel,
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
            ),
            if (current != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(28, 16, 28, 28),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                  children: [
                    IconButton.outlined(
                      iconSize: 28,
                      style: IconButton.styleFrom(
                        foregroundColor: Colors.white,
                        side: BorderSide(color: OledTheme.hairlineColor),
                        padding: const EdgeInsets.all(14),
                      ),
                      tooltip: 'Skip forever',
                      icon: const Icon(Icons.close_rounded),
                      onPressed: () => unawaited(_dismissForever(current)),
                    ),
                    FilledButton.icon(
                      style: FilledButton.styleFrom(
                        backgroundColor: Colors.white,
                        foregroundColor: OledTokens.oledBlack,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 22,
                          vertical: 14,
                        ),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(
                            OledTokens.radiusPill,
                          ),
                        ),
                      ),
                      icon: const Icon(Icons.play_arrow_rounded),
                      label: const Text(
                        'Play Full',
                        style: TextStyle(fontWeight: FontWeight.w700),
                      ),
                      onPressed: () => unawaited(_playFull(current)),
                    ),
                    IconButton.outlined(
                      iconSize: 26,
                      style: IconButton.styleFrom(
                        foregroundColor: Colors.white,
                        side: BorderSide(color: OledTheme.hairlineColor),
                        padding: const EdgeInsets.all(14),
                      ),
                      tooltip: 'Like & Queue Next',
                      icon: const Icon(Icons.favorite_border_rounded),
                      onPressed: () => unawaited(_likeAndQueueNext(current)),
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
