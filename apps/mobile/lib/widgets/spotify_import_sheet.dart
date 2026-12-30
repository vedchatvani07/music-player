import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../audio/audio_providers.dart';
import '../core/theme/oled_tokens.dart';
import '../data/db/app_database.dart';
import '../data/services/playlist_import_service.dart';
import '../theme/oled_theme.dart';
import 'track_artwork.dart';

/// Opens the unified OLED credential-free Import Playlist sheet supporting
/// **YouTube Music / YouTube**, **Spotify**, and **Apple Music** links.
Future<void> showImportPlaylistSheet(
  BuildContext context,
  WidgetRef ref, {
  String? initialUrl,
  String? targetPlaylistId,
  String? targetPlaylistName,
}) {
  return showModalBottomSheet<void>(
    context: context,
    useRootNavigator: true,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    builder: (_) => ImportPlaylistSheet(
      initialUrl: initialUrl,
      targetPlaylistId: targetPlaylistId,
      targetPlaylistName: targetPlaylistName,
      hostContext: context,
    ),
  );
}

/// Backward-compatible alias for [showImportPlaylistSheet].
Future<void> showSpotifyImportSheet(
  BuildContext context,
  WidgetRef ref, {
  String? initialUrl,
  String? targetPlaylistId,
  String? targetPlaylistName,
}) {
  return showImportPlaylistSheet(
    context,
    ref,
    initialUrl: initialUrl,
    targetPlaylistId: targetPlaylistId,
    targetPlaylistName: targetPlaylistName,
  );
}

typedef SpotifyImportSheet = ImportPlaylistSheet;

class ImportPlaylistSheet extends ConsumerStatefulWidget {
  const ImportPlaylistSheet({
    super.key,
    required this.hostContext,
    this.initialUrl,
    this.targetPlaylistId,
    this.targetPlaylistName,
  });

  final BuildContext hostContext;
  final String? initialUrl;
  final String? targetPlaylistId;
  final String? targetPlaylistName;

  @override
  ConsumerState<ImportPlaylistSheet> createState() =>
      _ImportPlaylistSheetState();
}

class _ImportPlaylistSheetState extends ConsumerState<ImportPlaylistSheet> {
  static const String _newPlaylistValue = '__new__';

  late final TextEditingController _urlController;
  late final TextEditingController _nameController;
  late String _selectedDestination;
  bool _addNewOnly = true;
  PlaylistImportSource? _detectedSource;
  CancelToken? _cancelToken;
  bool _importing = false;
  int _completed = 0;
  int _total = 0;
  String? _errorText;
  PlaylistImportOutcome? _outcome;

  @override
  void initState() {
    super.initState();
    final initial = widget.initialUrl ?? '';
    _urlController = TextEditingController(text: initial);
    _nameController = TextEditingController();
    _selectedDestination = widget.targetPlaylistId ?? _newPlaylistValue;
    _detectedSource = PlaylistImportService.detectSource(initial);

    if (initial.isNotEmpty && _detectedSource != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) unawaited(_startImport());
      });
    }
  }

  @override
  void dispose() {
    _cancelToken?.cancel('Sheet closed');
    _urlController.dispose();
    _nameController.dispose();
    super.dispose();
  }

  void _onUrlChanged(String value) {
    final nextSource = PlaylistImportService.detectSource(value);
    if (nextSource != _detectedSource || _errorText != null) {
      setState(() {
        _detectedSource = nextSource;
        _errorText = null;
      });
    }
  }

  Future<void> _pasteFromClipboard() async {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    final text = data?.text?.trim() ?? '';
    if (!mounted || text.isEmpty) return;
    setState(() {
      _urlController.text = text;
      _detectedSource = PlaylistImportService.detectSource(text);
      _errorText = null;
    });
  }

  Future<void> _startImport() async {
    final url = _urlController.text.trim();
    if (url.isEmpty) {
      setState(
        () => _errorText = 'Paste a YouTube Music, Spotify, or Apple Music link',
      );
      return;
    }
    FocusScope.of(context).unfocus();
    _cancelToken?.cancel();
    final token = CancelToken();
    _cancelToken = token;

    setState(() {
      _importing = true;
      _completed = 0;
      _total = 0;
      _errorText = null;
      _outcome = null;
      _detectedSource = PlaylistImportService.detectSource(url);
    });

    final destId =
        _selectedDestination == _newPlaylistValue ? null : _selectedDestination;
    final customName = _nameController.text.trim();

    try {
      final result = await ref
          .read(playlistImportServiceProvider)
          .importFromUrl(
            url,
            targetPlaylistId: destId,
            newPlaylistName: customName.isNotEmpty ? customName : null,
            addNewOnly: _addNewOnly,
            cancelToken: token,
            onProgress: (done, total) {
              if (!mounted) return;
              setState(() {
                _completed = done;
                _total = total;
              });
            },
          );
      if (!mounted) return;
      setState(() {
        _importing = false;
        _outcome = result;
        if (result.isNewPlaylist && _nameController.text.trim().isEmpty) {
          _nameController.text = result.title;
        }
      });
    } on PlaylistImportException catch (e) {
      if (!mounted) return;
      setState(() {
        _importing = false;
        _errorText = e.message;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _importing = false;
        _errorText = 'Unable to import this link right now';
      });
    }
  }

  Future<void> _handleCompletionAction() async {
    final outcome = _outcome;
    if (outcome == null) return;
    if (outcome.isSingleTrack && outcome.tracks.isNotEmpty) {
      unawaited(
        ref.read(audioHandlerProvider).playQueue(outcome.tracks, initialIndex: 0),
      );
      Navigator.of(context).pop();
      return;
    }

    final pid = outcome.playlistId;
    Navigator.of(context).pop();
    if (!widget.hostContext.mounted) return;

    if (pid != null && pid.isNotEmpty) {
      widget.hostContext.push(
        '/playlist/${Uri.encodeComponent(pid)}?title=${Uri.encodeComponent(outcome.title)}',
        extra: <String, String?>{'title': outcome.title},
      );
      return;
    }

    final shell = StatefulNavigationShell.maybeOf(widget.hostContext);
    if (shell != null) {
      shell.goBranch(2);
    } else {
      widget.hostContext.go('/library');
    }
  }

  @override
  Widget build(BuildContext context) {
    final bottomInset = MediaQuery.viewInsetsOf(context).bottom;
    final progressValue =
        _total > 0 ? (_completed / _total).clamp(0.0, 1.0) : null;
    final playlists =
        ref.watch(playlistsStreamProvider).valueOrNull ?? const <PlaylistRow>[];

    // Ensure selected destination stays valid if playlists changed.
    final validPlaylistIds = playlists.map((p) => p.id).toSet();
    final safeDestination =
        _selectedDestination == _newPlaylistValue ||
                validPlaylistIds.contains(_selectedDestination) ||
                _selectedDestination == widget.targetPlaylistId
            ? _selectedDestination
            : _newPlaylistValue;

    return Container(
      decoration: BoxDecoration(
        color: OledTokens.obsidianSurface,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
        border: Border(
          top: BorderSide(
            color: Colors.white.withValues(alpha: 0.10),
            width: 1,
          ),
        ),
      ),
      child: SafeArea(
        top: false,
        child: SingleChildScrollView(
          padding: EdgeInsets.fromLTRB(16, 12, 16, bottomInset + 20),
          child: Material(
            type: MaterialType.transparency,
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
                      color: Colors.white.withValues(alpha: 0.16),
                      borderRadius: BorderRadius.circular(OledTokens.radiusPill),
                    ),
                  ),
                ),
                Row(
                  children: [
                    const Expanded(
                      child: Text(
                        'Import Playlist',
                        style: OledTokens.sectionHeader,
                      ),
                    ),
                    if (_detectedSource != null)
                      Container(
                        key: const Key('import_source_pill'),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 4,
                        ),
                        decoration: BoxDecoration(
                          color: Colors.white.withValues(alpha: 0.12),
                          borderRadius: BorderRadius.circular(
                            OledTokens.radiusPill,
                          ),
                          border: Border.all(color: OledTheme.hairlineColor),
                        ),
                        child: Text(
                          _detectedSource!.displayLabel,
                          style: OledTokens.microLabel.copyWith(
                            color: Colors.white,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 6),
                Text(
                  'Paste a public playlist, album, or track link',
                  style: OledTokens.trackSubtitle.copyWith(
                    color: OledTheme.secondaryTextColor,
                  ),
                ),
                const SizedBox(height: 14),
                TextField(
                  controller: _urlController,
                  style: OledTokens.trackTitle,
                  enabled: !_importing,
                  onChanged: _onUrlChanged,
                  onSubmitted: (_) => unawaited(_startImport()),
                  decoration: InputDecoration(
                    hintText: 'YouTube Music, Spotify, or Apple Music link',
                    hintStyle: OledTokens.microLabel,
                    filled: true,
                    fillColor: OledTokens.obsidianElevated,
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 12,
                    ),
                    enabledBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(14),
                      borderSide: BorderSide(color: OledTheme.hairlineColor),
                    ),
                    focusedBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(14),
                      borderSide: const BorderSide(color: Colors.white),
                    ),
                  ),
                ),
                const SizedBox(height: 12),
                Text(
                  'Destination Playlist',
                  style: OledTokens.microLabel.copyWith(
                    color: OledTheme.secondaryTextColor,
                  ),
                ),
                const SizedBox(height: 6),
                DropdownButtonFormField<String>(
                  initialValue: safeDestination,
                  dropdownColor: OledTokens.obsidianElevated,
                  style: OledTokens.trackTitle,
                  decoration: InputDecoration(
                    filled: true,
                    fillColor: OledTokens.obsidianElevated,
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 10,
                    ),
                    enabledBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(14),
                      borderSide: BorderSide(color: OledTheme.hairlineColor),
                    ),
                    focusedBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(14),
                      borderSide: const BorderSide(color: Colors.white),
                    ),
                  ),
                  items: [
                    const DropdownMenuItem(
                      value: _newPlaylistValue,
                      child: Text('New Playlist'),
                    ),
                    if (widget.targetPlaylistId != null &&
                        !validPlaylistIds.contains(widget.targetPlaylistId))
                      DropdownMenuItem(
                        value: widget.targetPlaylistId,
                        child: Text(
                          widget.targetPlaylistName ?? 'Current Playlist',
                        ),
                      ),
                    for (final pl in playlists)
                      DropdownMenuItem(
                        value: pl.id,
                        child: Text(
                          pl.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                  ],
                  onChanged: _importing
                      ? null
                      : (val) {
                          if (val == null) return;
                          setState(() => _selectedDestination = val);
                        },
                ),
                if (safeDestination == _newPlaylistValue) ...[
                  const SizedBox(height: 10),
                  TextField(
                    controller: _nameController,
                    style: OledTokens.trackTitle,
                    enabled: !_importing,
                    decoration: InputDecoration(
                      hintText: 'Playlist name (optional)',
                      hintStyle: OledTokens.microLabel,
                      filled: true,
                      fillColor: OledTokens.obsidianElevated,
                      contentPadding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 10,
                      ),
                      enabledBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(14),
                        borderSide: BorderSide(color: OledTheme.hairlineColor),
                      ),
                      focusedBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(14),
                        borderSide: const BorderSide(color: Colors.white),
                      ),
                    ),
                  ),
                ],
                if (safeDestination != _newPlaylistValue) ...[
                  const SizedBox(height: 8),
                  SwitchListTile.adaptive(
                    contentPadding: EdgeInsets.zero,
                    dense: true,
                    activeTrackColor: Colors.white,
                    activeThumbColor: OledTokens.oledBlack,
                    title: const Text(
                      'Add new tracks only',
                      style: OledTokens.trackTitle,
                    ),
                    subtitle: const Text(
                      'Skip songs already in this playlist',
                      style: OledTokens.microLabel,
                    ),
                    value: _addNewOnly,
                    onChanged: _importing
                        ? null
                        : (v) => setState(() => _addNewOnly = v),
                  ),
                ],
                const SizedBox(height: 10),
                Row(
                  children: [
                    OutlinedButton.icon(
                      onPressed: _importing ? null : _pasteFromClipboard,
                      style: OutlinedButton.styleFrom(
                        foregroundColor: Colors.white,
                        side: BorderSide(color: OledTheme.hairlineColor),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(
                            OledTokens.radiusPill,
                          ),
                        ),
                      ),
                      icon: const Icon(Icons.content_paste_rounded, size: 16),
                      label: const Text('Paste'),
                    ),
                    const Spacer(),
                    FilledButton(
                      onPressed: _importing ? null : _startImport,
                      style: FilledButton.styleFrom(
                        backgroundColor: Colors.white,
                        foregroundColor: OledTokens.oledBlack,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(
                            OledTokens.radiusPill,
                          ),
                        ),
                      ),
                      child: Text(
                        _importing ? 'Importing...' : 'Import',
                        style: const TextStyle(fontWeight: FontWeight.w700),
                      ),
                    ),
                  ],
                ),
                if (_errorText != null) ...[
                  const SizedBox(height: 12),
                  Text(
                    _errorText!,
                    style: OledTokens.trackSubtitle.copyWith(
                      color: OledTokens.statusDanger,
                    ),
                  ),
                ],
                if (_importing) ...[
                  const SizedBox(height: 16),
                  ClipRRect(
                    borderRadius: BorderRadius.circular(4),
                    child: LinearProgressIndicator(
                      value: progressValue,
                      minHeight: 4,
                      backgroundColor: Colors.white.withValues(alpha: 0.12),
                      valueColor: const AlwaysStoppedAnimation<Color>(
                        Colors.white,
                      ),
                    ),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    _total > 0
                        ? 'Found $_total tracks · Matching $_completed / $_total...'
                        : 'Finding tracks...',
                    style: OledTokens.trackSubtitle,
                  ),
                ],
                if (_outcome != null) ...[
                  const SizedBox(height: 16),
                  Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: OledTokens.obsidianElevated,
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(color: OledTheme.hairlineColor),
                    ),
                    child: Row(
                      children: [
                        TrackArtwork(
                          artworkUrl: _outcome!.artworkUrl,
                          size: 52,
                          radius: 10,
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                _outcome!.title,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: OledTokens.trackTitle,
                              ),
                              const SizedBox(height: 2),
                              Text(
                                _outcome!.defaultSummary,
                                style: OledTokens.trackSubtitle,
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(width: 8),
                        FilledButton(
                          onPressed: _handleCompletionAction,
                          style: FilledButton.styleFrom(
                            backgroundColor: Colors.white,
                            foregroundColor: OledTokens.oledBlack,
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(
                                OledTokens.radiusPill,
                              ),
                            ),
                          ),
                          child: Text(
                            _outcome!.isSingleTrack
                                ? 'Play Now'
                                : 'Open Playlist',
                            style: const TextStyle(fontWeight: FontWeight.w700),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}
