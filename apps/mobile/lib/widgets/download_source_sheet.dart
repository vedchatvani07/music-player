import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../audio/audio_providers.dart';
import '../core/audio/audio_source_preference.dart';
import '../core/theme/oled_tokens.dart';
import '../core/utils/formatters.dart';
import '../data/models/download_source_option.dart';
import '../data/models/track.dart';
import 'track_artwork.dart';

/// Opens the reusable OLED Source & Quality Picker bottom sheet in **batch mode**
/// for a Playlist or Album download, queueing all remaining tracks in one atomic
/// SQLite transaction with graceful per-track fallback.
Future<void> showBatchDownloadSourceSheet(
  BuildContext context,
  WidgetRef ref, {
  required List<Track> tracks,
  required int remainingCount,
  required String collectionTitle,
}) async {
  final messenger = ScaffoldMessenger.maybeOf(context);
  final choices = <({
    String title,
    String subtitle,
    AudioSourcePreference? source,
    AudioQualityPreset? quality,
  })>[
    (
      title: 'YouTube Music (Opus)',
      subtitle: 'Fast downloads with reliable studio audio',
      source: AudioSourcePreference.youtubeMusic,
      quality: AudioQualityPreset.high,
    ),
    (
      title: 'Lossless Addons / FLAC',
      subtitle: 'Tries configured lossless servers first, falls back per track',
      source: AudioSourcePreference.custom,
      quality: AudioQualityPreset.lossless,
    ),
    (
      title: 'JioSaavn (AAC 320)',
      subtitle: 'High-bitrate AAC with smooth fallback per track',
      source: AudioSourcePreference.jiosaavn,
      quality: AudioQualityPreset.high,
    ),
    (
      title: 'Auto (Recommended)',
      subtitle: 'Uses your best available source automatically',
      source: null,
      quality: null,
    ),
  ];

  final header = remainingCount > 0 && remainingCount < tracks.length
      ? 'Download $remainingCount songs from…'
      : 'Download all ${remainingCount > 0 ? remainingCount : tracks.length} songs from…';

  return showModalBottomSheet<void>(
    context: context,
    useRootNavigator: true,
    backgroundColor: Colors.transparent,
    builder: (sheetCtx) {
      return Container(
        decoration: const BoxDecoration(
          color: OledTokens.obsidianSurface,
          borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
          border: Border(
            top: BorderSide(color: OledTokens.hairlineBorder, width: 1),
          ),
        ),
        child: SafeArea(
          top: false,
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Center(
                  child: Container(
                    width: 36,
                    height: 4,
                    margin: const EdgeInsets.only(bottom: 14),
                    decoration: BoxDecoration(
                      color: OledTokens.hairlineBorder,
                      borderRadius: BorderRadius.circular(OledTokens.radiusPill),
                    ),
                  ),
                ),
                Text(header, style: OledTokens.sectionHeader),
                const SizedBox(height: 4),
                Text(
                  collectionTitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: OledTokens.trackSubtitle,
                ),
                const SizedBox(height: 12),
                for (final choice in choices) ...[
                  Material(
                    color: OledTokens.obsidianElevated,
                    clipBehavior: Clip.antiAlias,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(OledTokens.radiusCard),
                      side: const BorderSide(color: OledTokens.hairlineBorder),
                    ),
                    child: ListTile(
                      title: Text(choice.title, style: OledTokens.trackTitle),
                      subtitle: Text(
                        choice.subtitle,
                        style: OledTokens.microLabel,
                      ),
                      trailing: const Icon(
                        Icons.download_outlined,
                        color: Colors.white,
                        size: 20,
                      ),
                      onTap: () async {
                        final cache = ref.read(cacheManagerProvider);
                        Navigator.of(sheetCtx).pop();
                        final count = await cache.enqueueBatchDownloads(
                          tracks,
                          preferredSource: choice.source,
                          quality: choice.quality,
                        );
                        if (messenger == null) return;
                        messenger
                          ..hideCurrentSnackBar()
                          ..showSnackBar(
                            SnackBar(
                              content: Text(
                                count > 0
                                    ? 'Downloading $count songs from ${choice.title}...'
                                    : 'All songs are already saved offline',
                              ),
                            ),
                          );
                      },
                    ),
                  ),
                  const SizedBox(height: 8),
                ],
              ],
            ),
          ),
        ),
      );
    },
  );
}

/// Opens the reusable OLED Download Source Picker bottom sheet for [track],
/// concurrently probing reachable sources and downloading directly from the
/// user's chosen source.
Future<void> showDownloadSourceSheet(
  BuildContext context,
  WidgetRef ref,
  Track track,
) {
  final messenger = ScaffoldMessenger.maybeOf(context);
  return showModalBottomSheet<void>(
    context: context,
    useRootNavigator: true,
    backgroundColor: Colors.transparent,
    isScrollControlled: true,
    builder: (sheetContext) {
      return Consumer(
        builder: (_, sheetRef, _) {
          return DownloadSourceSheet(
            track: track,
            onSelect: (option) async {
              final cache = sheetRef.read(cacheManagerProvider);
              Navigator.of(sheetContext).pop();
              final result = await cache.enqueueDownload(
                track,
                preferredStream: option.stream,
              );
              if (messenger == null) return;
              final text = result.notice ??
                  (result.alreadyCompleted
                      ? 'Already saved offline'
                      : 'Downloading from ${option.displayName}...');
              messenger
                ..hideCurrentSnackBar()
                ..showSnackBar(SnackBar(content: Text(text)));
            },
          );
        },
      );
    },
  );
}

/// Reusable OLED bottom sheet that probes all configured audio sources in
/// parallel and renders verified downloadable options sorted by quality.
class DownloadSourceSheet extends ConsumerStatefulWidget {
  const DownloadSourceSheet({
    super.key,
    required this.track,
    required this.onSelect,
  });

  final Track track;
  final Future<void> Function(DownloadSourceOption option) onSelect;

  @override
  ConsumerState<DownloadSourceSheet> createState() =>
      _DownloadSourceSheetState();
}

class _DownloadSourceSheetState extends ConsumerState<DownloadSourceSheet> {
  final CancelToken _cancelToken = CancelToken();
  final List<DownloadSourceOption> _options = [];
  StreamSubscription<DownloadSourceOption>? _probeSub;
  bool _probing = true;

  @override
  void initState() {
    super.initState();
    _startProbing();
  }

  void _startProbing() {
    final stream = ref
        .read(streamResolverProvider)
        .probeDownloadSources(widget.track, cancelToken: _cancelToken);

    _probeSub = stream.listen(
      (option) {
        if (!mounted) return;
        setState(() {
          _options.removeWhere((o) => o.sourceId == option.sourceId);
          _options.add(option);
          _options.sort((a, b) => b.sortPriority.compareTo(a.sortPriority));
        });
      },
      onError: (_) {
        if (!mounted) return;
        setState(() => _probing = false);
      },
      onDone: () {
        if (!mounted) return;
        setState(() => _probing = false);
      },
    );
  }

  @override
  void dispose() {
    if (!_cancelToken.isCancelled) {
      _cancelToken.cancel('Download source sheet closed');
    }
    unawaited(_probeSub?.cancel());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: const BoxDecoration(
        color: OledTokens.obsidianSurface,
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
        border: Border(
          top: BorderSide(color: OledTokens.hairlineBorder, width: 1),
        ),
      ),
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Center(
                child: Container(
                  width: 36,
                  height: 4,
                  margin: const EdgeInsets.only(bottom: 14),
                  decoration: BoxDecoration(
                    color: OledTokens.hairlineBorder,
                    borderRadius: BorderRadius.circular(OledTokens.radiusPill),
                  ),
                ),
              ),
              Row(
                children: [
                  _SheetTrackArtwork(artworkUrl: widget.track.artworkUrl),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          widget.track.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: OledTokens.trackTitle,
                        ),
                        const SizedBox(height: 2),
                        Text(
                          widget.track.artist,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: OledTokens.trackSubtitle,
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 16),
              const Text(
                'Choose download source',
                style: OledTokens.sectionHeader,
              ),
              if (_probing) ...[
                const SizedBox(height: 10),
                const Row(
                  children: [
                    SizedBox(
                      width: 14,
                      height: 14,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: OledTokens.defaultAccentPrimary,
                      ),
                    ),
                    SizedBox(width: 8),
                    Text(
                      'Checking available sources...',
                      style: OledTokens.trackSubtitle,
                    ),
                  ],
                ),
              ],
              const SizedBox(height: 12),
              if (_options.isEmpty && !_probing)
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 18),
                  child: Center(
                    child: Text(
                      'No downloadable sources found for this track',
                      style: OledTokens.trackSubtitle,
                      textAlign: TextAlign.center,
                    ),
                  ),
                )
              else if (_options.isNotEmpty)
                ConstrainedBox(
                  constraints: const BoxConstraints(maxHeight: 320),
                  child: ListView.separated(
                    shrinkWrap: true,
                    itemCount: _options.length,
                    separatorBuilder: (_, _) => const SizedBox(height: 8),
                    itemBuilder: (_, index) {
                      final option = _options[index];
                      return _DownloadSourceRow(
                        option: option,
                        onTap: () => unawaited(widget.onSelect(option)),
                      );
                    },
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _DownloadSourceRow extends StatelessWidget {
  const _DownloadSourceRow({
    required this.option,
    required this.onTap,
  });

  final DownloadSourceOption option;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final sizeText =
        option.sizeBytes != null && option.sizeBytes! > 0
            ? MeloFormatters.formatBytes(option.sizeBytes!)
            : null;

    return Material(
      color: OledTokens.obsidianElevated,
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(OledTokens.radiusCard),
        side: const BorderSide(color: OledTokens.hairlineBorder),
      ),
      child: ListTile(
        onTap: onTap,
        title: Text(option.displayName, style: OledTokens.trackTitle),
        subtitle: Padding(
          padding: const EdgeInsets.only(top: 4),
          child: Align(
            alignment: Alignment.centerLeft,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
              decoration: BoxDecoration(
                color: OledTokens.obsidianSurface,
                borderRadius: BorderRadius.circular(OledTokens.radiusPill),
                border: Border.all(color: OledTokens.hairlineBorder),
              ),
              child: Text(
                option.qualityLabel,
                style: OledTokens.microLabel.copyWith(
                  color: OledTokens.textSecondary,
                ),
              ),
            ),
          ),
        ),
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (sizeText != null) ...[
              Text(sizeText, style: OledTokens.tabularTimestamp),
              const SizedBox(width: 8),
            ],
            const Icon(
              Icons.download_outlined,
              color: OledTokens.defaultAccentPrimary,
              size: 20,
            ),
          ],
        ),
      ),
    );
  }
}

class _SheetTrackArtwork extends StatelessWidget {
  const _SheetTrackArtwork({required this.artworkUrl});

  final String? artworkUrl;

  @override
  Widget build(BuildContext context) {
    return TrackArtwork(
      artworkUrl: artworkUrl,
      size: 44,
      radius: OledTokens.radiusThumb,
    );
  }
}
