import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../audio/audio_providers.dart';
import '../../core/jam/wavelength_controller.dart';
import '../../core/jam/wavelength_models.dart';
import '../../core/theme/oled_tokens.dart';
import '../../theme/oled_theme.dart';
import '../../widgets/qr_code_card.dart';
import '../../widgets/track_artwork.dart';

/// Opens MELØ's cross-platform OLED Wavelength session bottom sheet.
Future<void> showWavelengthSheet(BuildContext context, WidgetRef ref) {
  return showModalBottomSheet<void>(
    context: context,
    useRootNavigator: true,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    builder: (_) => const WavelengthSheet(),
  );
}

class WavelengthSheet extends ConsumerStatefulWidget {
  const WavelengthSheet({super.key});

  @override
  ConsumerState<WavelengthSheet> createState() => _WavelengthSheetState();
}

class _WavelengthSheetState extends ConsumerState<WavelengthSheet> {
  final TextEditingController _nameController = TextEditingController();
  final TextEditingController _codeController = TextEditingController();
  int _tabIndex = 0; // 0 = Start, 1 = Join
  bool _allowFriendsControl = true;
  bool _busy = false;
  bool _copied = false;
  String? _inlineError;

  static const List<String> _reactionEmojis = <String>[
    '🔥',
    '❤️',
    '⚡',
    '🎧',
    '✨',
  ];

  @override
  void initState() {
    super.initState();
    final currentName = ref.read(wavelengthControllerProvider).userName;
    if (currentName.isNotEmpty) {
      _nameController.text = currentName;
    }
  }

  @override
  void dispose() {
    _nameController.dispose();
    _codeController.dispose();
    super.dispose();
  }

  void _showSnackBar(String text) {
    if (!mounted) return;
    ScaffoldMessenger.maybeOf(context)
      ?..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(text)));
  }

  Future<void> _startRoom() async {
    if (_busy) return;
    HapticFeedback.mediumImpact();
    setState(() {
      _busy = true;
      _inlineError = null;
    });
    try {
      final controller = ref.read(wavelengthControllerProvider.notifier);
      final code = await controller.startRoom(
        hostName: _nameController.text.trim().isEmpty
            ? 'Listener'
            : _nameController.text.trim(),
        allowGuestControl: _allowFriendsControl,
      );
      if (mounted && code != null) {
        _showSnackBar('Wavelength started · Code $code');
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _joinRoom() async {
    if (_busy) return;
    final cleanCode = _codeController.text
        .trim()
        .toUpperCase()
        .replaceAll(RegExp(r'[^A-Z0-9]'), '');
    if (!wavelengthRoomCodeRegex.hasMatch(cleanCode)) {
      setState(() => _inlineError = 'Enter a 6-character code');
      return;
    }
    HapticFeedback.mediumImpact();
    setState(() {
      _busy = true;
      _inlineError = null;
    });
    try {
      final controller = ref.read(wavelengthControllerProvider.notifier);
      final ok = await controller.joinRoom(
        roomCode: cleanCode,
        displayName: _nameController.text.trim().isEmpty
            ? 'Listener'
            : _nameController.text.trim(),
      );
      if (!ok && mounted) {
        setState(() => _inlineError = 'Couldn\'t join room $cleanCode');
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _copyCode(String code) async {
    HapticFeedback.selectionClick();
    await Clipboard.setData(ClipboardData(text: code));
    if (!mounted) return;
    setState(() => _copied = true);
    _showSnackBar('Room code $code copied');
    unawaited(
      Future<void>.delayed(const Duration(seconds: 2)).then((_) {
        if (mounted) setState(() => _copied = false);
      }),
    );
  }

  @override
  Widget build(BuildContext context) {
    final jam = ref.watch(wavelengthControllerProvider);
    final controller = ref.read(wavelengthControllerProvider.notifier);
    final currentTrack = ref.watch(currentTrackProvider).valueOrNull;
    final isPlaying = ref.watch(
      playbackStateProvider.select((v) => v.valueOrNull?.playing ?? false),
    );
    final bottomInset = MediaQuery.viewInsetsOf(context).bottom;
    final safeBottom = MediaQuery.paddingOf(context).bottom;

    return Padding(
      padding: EdgeInsets.only(bottom: bottomInset),
      child: Container(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(context).height * 0.88,
        ),
        decoration: BoxDecoration(
          color: OledTokens.obsidianSurface,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
          border: Border.all(color: OledTheme.hairlineColor),
        ),
        child: SafeArea(
          top: false,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const SizedBox(height: 10),
              Container(
                width: 38,
                height: 4,
                decoration: BoxDecoration(
                  color: Colors.white24,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 14, 14, 10),
                child: Row(
                  children: [
                    Container(
                      width: 34,
                      height: 34,
                      decoration: BoxDecoration(
                        color: jam.isInRoom
                            ? OledTokens.statusSuccess.withValues(alpha: 0.16)
                            : Colors.white.withValues(alpha: 0.08),
                        shape: BoxShape.circle,
                        border: Border.all(
                          color: jam.isInRoom
                              ? OledTokens.statusSuccess.withValues(alpha: 0.45)
                              : OledTheme.hairlineColor,
                        ),
                      ),
                      child: Icon(
                        Icons.waves_rounded,
                        size: 18,
                        color: jam.isInRoom
                            ? OledTokens.statusSuccess
                            : Colors.white,
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Text(
                            'Wavelength',
                            style: OledTokens.sectionHeader,
                          ),
                          Text(
                            jam.isInRoom
                                ? 'Live · ${jam.members.length} listening'
                                : 'Listen in real time with friends',
                            style: OledTokens.microLabel,
                          ),
                        ],
                      ),
                    ),
                    IconButton(
                      tooltip: 'Close',
                      onPressed: () => Navigator.of(context).pop(),
                      icon: const Icon(
                        Icons.close_rounded,
                        color: OledTokens.textSecondary,
                      ),
                    ),
                  ],
                ),
              ),
              Divider(color: OledTheme.hairlineColor, height: 1),
              Flexible(
                child: SingleChildScrollView(
                  padding: EdgeInsets.fromLTRB(20, 16, 20, 20 + safeBottom),
                  child: jam.isInRoom
                      ? _buildActiveRoom(
                          context,
                          jam: jam,
                          controller: controller,
                          liveTrackTitle:
                              currentTrack?.title ??
                              jam.currentTrack?.title ??
                              'Waiting for music',
                          liveTrackArtist:
                              currentTrack?.artist ??
                              jam.currentTrack?.artist ??
                              'Start any song to sync',
                          liveArtworkUrl:
                              currentTrack?.artworkUrl ??
                              jam.currentTrack?.albumArt,
                          isPlaying: isPlaying,
                        )
                      : _buildLobby(context),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildLobby(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const Text('Your Name', style: OledTokens.microLabel),
        const SizedBox(height: 8),
        TextField(
          key: const Key('wavelength_name_field'),
          controller: _nameController,
          textCapitalization: TextCapitalization.words,
          style: OledTokens.trackTitle,
          cursorColor: Colors.white,
          decoration: InputDecoration(
            isDense: true,
            filled: true,
            fillColor: OledTokens.oledBlack,
            hintText: 'Listener',
            hintStyle: OledTokens.trackSubtitle,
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
              borderSide: const BorderSide(color: Colors.white54),
            ),
          ),
        ),
        const SizedBox(height: 16),
        Row(
          children: [
            Expanded(
              child: _ModeTabButton(
                key: const Key('wavelength_tab_start'),
                label: 'Start Wavelength',
                selected: _tabIndex == 0,
                onTap: () => setState(() {
                  _tabIndex = 0;
                  _inlineError = null;
                }),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: _ModeTabButton(
                key: const Key('wavelength_tab_join'),
                label: 'Join with Code',
                selected: _tabIndex == 1,
                onTap: () => setState(() {
                  _tabIndex = 1;
                  _inlineError = null;
                }),
              ),
            ),
          ],
        ),
        const SizedBox(height: 16),
        if (_tabIndex == 0) ...[
          Material(
            color: OledTokens.oledBlack,
            clipBehavior: Clip.antiAlias,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(14),
              side: BorderSide(color: OledTheme.hairlineColor),
            ),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
              child: SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text(
                  'Let friends control playback & queue',
                  style: OledTokens.trackTitle,
                ),
                subtitle: const Text(
                  'Anyone in your Wavelength can skip or queue songs',
                  style: OledTokens.microLabel,
                ),
                value: _allowFriendsControl,
                activeThumbColor: Colors.white,
                onChanged: (v) => setState(() => _allowFriendsControl = v),
              ),
            ),
          ),
          const SizedBox(height: 16),
          FilledButton.icon(
            key: const Key('wavelength_start_button'),
            onPressed: _busy ? null : _startRoom,
            style: FilledButton.styleFrom(
              backgroundColor: Colors.white,
              foregroundColor: OledTokens.oledBlack,
              padding: const EdgeInsets.symmetric(vertical: 14),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(OledTokens.radiusPill),
              ),
            ),
            icon: _busy
                ? const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: OledTokens.oledBlack,
                    ),
                  )
                : const Icon(Icons.waves_rounded),
            label: Text(
              _busy ? 'Starting...' : 'Start Wavelength',
              style: const TextStyle(fontWeight: FontWeight.w700),
            ),
          ),
        ] else ...[
          TextField(
            key: const Key('wavelength_code_field'),
            controller: _codeController,
            textCapitalization: TextCapitalization.characters,
            maxLength: 6,
            textAlign: TextAlign.center,
            style: const TextStyle(
              fontSize: 22,
              fontWeight: FontWeight.w800,
              letterSpacing: 6,
              color: Colors.white,
            ),
            cursorColor: Colors.white,
            onChanged: (_) {
              if (_inlineError != null) {
                setState(() => _inlineError = null);
              }
            },
            decoration: InputDecoration(
              counterText: '',
              filled: true,
              fillColor: OledTokens.oledBlack,
              hintText: 'K7M9P2',
              hintStyle: const TextStyle(
                color: Colors.white24,
                letterSpacing: 6,
              ),
              contentPadding: const EdgeInsets.symmetric(
                horizontal: 14,
                vertical: 14,
              ),
              enabledBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(14),
                borderSide: BorderSide(color: OledTheme.hairlineColor),
              ),
              focusedBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(14),
                borderSide: const BorderSide(color: Colors.white54),
              ),
            ),
          ),
          if (_inlineError != null) ...[
            const SizedBox(height: 8),
            Text(
              _inlineError!,
              textAlign: TextAlign.center,
              style: OledTokens.microLabel.copyWith(
                color: OledTokens.statusDanger,
              ),
            ),
          ],
          const SizedBox(height: 16),
          FilledButton.icon(
            key: const Key('wavelength_join_button'),
            onPressed: _busy ? null : _joinRoom,
            style: FilledButton.styleFrom(
              backgroundColor: Colors.white,
              foregroundColor: OledTokens.oledBlack,
              padding: const EdgeInsets.symmetric(vertical: 14),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(OledTokens.radiusPill),
              ),
            ),
            icon: _busy
                ? const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: OledTokens.oledBlack,
                    ),
                  )
                : const Icon(Icons.group_add_rounded),
            label: Text(
              _busy ? 'Joining...' : 'Join Wavelength',
              style: const TextStyle(fontWeight: FontWeight.w700),
            ),
          ),
        ],
      ],
    );
  }

  Widget _buildActiveRoom(
    BuildContext context, {
    required WavelengthSessionState jam,
    required WavelengthController controller,
    required String liveTrackTitle,
    required String liveTrackArtist,
    required String? liveArtworkUrl,
    required bool isPlaying,
  }) {
    final roomCode = jam.roomCode ?? '------';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // Room Code Banner
        Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: OledTokens.oledBlack,
            borderRadius: BorderRadius.circular(16),
            border: Border.all(
              color: jam.isConnected
                  ? OledTokens.statusSuccess.withValues(alpha: 0.45)
                  : OledTheme.hairlineColor,
            ),
          ),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Container(
                          width: 8,
                          height: 8,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: jam.isConnected
                                ? OledTokens.statusSuccess
                                : OledTokens.textMuted,
                          ),
                        ),
                        const SizedBox(width: 6),
                        Text(
                          jam.isConnecting
                              ? 'Connecting...'
                              : jam.isHost
                                  ? 'Hosting Wavelength'
                                  : 'Connected to Wavelength',
                          style: OledTokens.microLabel,
                        ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    Text(
                      roomCode,
                      key: const Key('wavelength_room_code_text'),
                      style: const TextStyle(
                        fontSize: 24,
                        fontWeight: FontWeight.w800,
                        letterSpacing: 4,
                        color: Colors.white,
                      ),
                    ),
                  ],
                ),
              ),
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  IconButton(
                    tooltip: 'Show QR Code',
                    onPressed: () => unawaited(
                      showQrShareSheet(
                        context,
                        title: 'Wavelength QR',
                        subtitle: 'Scan or copy the link to join room $roomCode',
                        payload: 'melo://wavelength/$roomCode',
                        badgeText: roomCode,
                      ),
                    ),
                    icon: const Icon(
                      Icons.qr_code_2_rounded,
                      color: Colors.white,
                      size: 20,
                    ),
                  ),
                  OutlinedButton.icon(
                    onPressed: () => unawaited(_copyCode(roomCode)),
                    style: OutlinedButton.styleFrom(
                      foregroundColor: Colors.white,
                      side: BorderSide(color: OledTheme.hairlineColor),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(OledTokens.radiusPill),
                      ),
                    ),
                    icon: Icon(
                      _copied ? Icons.check_rounded : Icons.copy_rounded,
                      size: 16,
                    ),
                    label: Text(_copied ? 'Copied' : 'Copy'),
                  ),
                ],
              ),
            ],
          ),
        ),
        const SizedBox(height: 14),

        // Now Playing Sync Card
        Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: OledTokens.oledBlack,
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: OledTheme.hairlineColor),
          ),
          child: Column(
            children: [
              Row(
                children: [
                  TrackArtwork(
                    artworkUrl: liveArtworkUrl,
                    size: 52,
                    radius: 10,
                    memCacheWidth: 160,
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          liveTrackTitle,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: OledTokens.trackTitle,
                        ),
                        const SizedBox(height: 2),
                        Text(
                          liveTrackArtist,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: OledTokens.trackSubtitle,
                        ),
                      ],
                    ),
                  ),
                  if (jam.canControlRoom) ...[
                    IconButton(
                      tooltip: isPlaying ? 'Pause' : 'Play',
                      onPressed: () => unawaited(controller.togglePlayPause()),
                      icon: Icon(
                        isPlaying
                            ? Icons.pause_circle_filled_rounded
                            : Icons.play_circle_filled_rounded,
                        size: 36,
                        color: Colors.white,
                      ),
                    ),
                    IconButton(
                      tooltip: 'Next',
                      onPressed: () => unawaited(controller.skipNext()),
                      icon: const Icon(
                        Icons.skip_next_rounded,
                        color: Colors.white,
                      ),
                    ),
                  ],
                ],
              ),
              const SizedBox(height: 10),
              // Live Reactions Bar
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                children: _reactionEmojis
                    .map(
                      (emoji) => InkWell(
                        borderRadius: BorderRadius.circular(18),
                        onTap: () {
                          HapticFeedback.selectionClick();
                          controller.sendReaction(emoji);
                        },
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 6,
                          ),
                          decoration: BoxDecoration(
                            color: Colors.white.withValues(alpha: 0.06),
                            borderRadius: BorderRadius.circular(18),
                          ),
                          child: Text(emoji, style: const TextStyle(fontSize: 18)),
                        ),
                      ),
                    )
                    .toList(growable: false),
              ),
              if (jam.reactions.isNotEmpty) ...[
                const SizedBox(height: 8),
                Text(
                  '${jam.reactions.last.sender} reacted ${jam.reactions.last.emoji}',
                  style: OledTokens.microLabel,
                ),
              ],
            ],
          ),
        ),
        const SizedBox(height: 14),

        // Participants List
        const Text('Listeners', style: OledTokens.sectionHeader),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: jam.members
              .map(
                (m) => Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 7,
                  ),
                  decoration: BoxDecoration(
                    color: OledTokens.oledBlack,
                    borderRadius: BorderRadius.circular(OledTokens.radiusPill),
                    border: Border.all(color: OledTheme.hairlineColor),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        m.isHost
                            ? Icons.workspace_premium_rounded
                            : Icons.person_rounded,
                        size: 14,
                        color: m.isHost
                            ? const Color(0xFFFBBF24)
                            : OledTokens.textSecondary,
                      ),
                      const SizedBox(width: 6),
                      Text(
                        m.name,
                        style: const TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          color: Colors.white,
                        ),
                      ),
                      if (m.platform == 'desktop' || m.platform == 'mobile') ...[
                        const SizedBox(width: 5),
                        Text(
                          m.platform == 'desktop' ? '· Desktop' : '· Phone',
                          style: OledTokens.microLabel,
                        ),
                      ],
                    ],
                  ),
                ),
              )
              .toList(growable: false),
        ),

        if (jam.isHost) ...[
          const SizedBox(height: 14),
          Material(
            color: OledTokens.oledBlack,
            clipBehavior: Clip.antiAlias,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(14),
              side: BorderSide(color: OledTheme.hairlineColor),
            ),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
              child: Column(
                children: [
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text(
                      'Shared Controls',
                      style: OledTokens.trackTitle,
                    ),
                    subtitle: const Text(
                      'Let guests pause, skip, and add tracks',
                      style: OledTokens.microLabel,
                    ),
                    value: jam.allowGuestControl,
                    activeThumbColor: Colors.white,
                    onChanged: controller.setAllowGuestControl,
                  ),
                  Divider(color: OledTheme.hairlineColor, height: 1),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text(
                      'Keep Music Playing',
                      style: OledTokens.trackTitle,
                    ),
                    subtitle: const Text(
                      'Continue similar songs when the queue ends',
                      style: OledTokens.microLabel,
                    ),
                    value: jam.autoplayEnabled,
                    activeThumbColor: Colors.white,
                    onChanged: controller.setAutoplayEnabled,
                  ),
                ],
              ),
            ),
          ),
        ],

        if (jam.queue.isNotEmpty) ...[
          const SizedBox(height: 14),
          Text(
            'Up Next in Wavelength (${jam.queue.length})',
            style: OledTokens.sectionHeader,
          ),
          const SizedBox(height: 8),
          for (var i = 0; i < jam.queue.length; i++)
            Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: Material(
                color: OledTokens.oledBlack,
                clipBehavior: Clip.antiAlias,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                  side: BorderSide(color: OledTheme.hairlineColor),
                ),
                child: ListTile(
                dense: true,
                onTap: jam.canControlRoom
                    ? () => unawaited(controller.playFromQueue(i))
                    : null,
                leading: TrackArtwork(
                  artworkUrl: jam.queue[i].track.albumArt,
                  size: 40,
                  radius: 8,
                  memCacheWidth: 120,
                ),
                title: Text(
                  jam.queue[i].track.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: OledTokens.trackTitle,
                ),
                subtitle: Text(
                  '${jam.queue[i].track.artist} · Added by ${jam.queue[i].addedByName}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: OledTokens.microLabel,
                ),
                trailing: jam.canControlRoom
                    ? IconButton(
                        tooltip: 'Remove',
                        icon: const Icon(
                          Icons.close_rounded,
                          size: 18,
                          color: OledTokens.textSecondary,
                        ),
                        onPressed: () =>
                            controller.removeFromQueue(jam.queue[i].queueItemId),
                      )
                    : null,
                ),
              ),
            ),
        ],

        const SizedBox(height: 18),
        OutlinedButton.icon(
          key: const Key('wavelength_leave_button'),
          onPressed: () {
            HapticFeedback.mediumImpact();
            unawaited(controller.leaveRoom());
            Navigator.of(context).pop();
          },
          style: OutlinedButton.styleFrom(
            foregroundColor: OledTokens.statusDanger,
            backgroundColor: OledTokens.statusDanger.withValues(alpha: 0.1),
            side: BorderSide(
              color: OledTokens.statusDanger.withValues(alpha: 0.35),
            ),
            padding: const EdgeInsets.symmetric(vertical: 13),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(OledTokens.radiusPill),
            ),
          ),
          icon: const Icon(Icons.logout_rounded, size: 18),
          label: const Text(
            'Leave Wavelength',
            style: TextStyle(fontWeight: FontWeight.w700),
          ),
        ),
      ],
    );
  }
}

class _ModeTabButton extends StatelessWidget {
  const _ModeTabButton({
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
    return InkWell(
      borderRadius: BorderRadius.circular(OledTokens.radiusPill),
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 160),
        padding: const EdgeInsets.symmetric(vertical: 11),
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
            fontSize: 13,
            fontWeight: FontWeight.w700,
            color: selected ? OledTokens.oledBlack : Colors.white,
          ),
        ),
      ),
    );
  }
}
